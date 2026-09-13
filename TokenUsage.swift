import Foundation
import SQLite3

struct ModelTokens {
    let name: String
    var total: Int64 = 0
    var cached: Int64 = 0
    var cacheWrite: Int64 = 0
    var cost: Double?
    var incompletePrice = false
    var day: Date?
    // Inclusive prompt input: uncached + cache reads + cache writes.
    // Nil means the source only recorded a total, not a known zero.
    var input: Int64?
    var output: Int64?
    var rates: ModelRate?
}

// USD / million tokens. Unknown models deliberately have no guessed price.
private func standardRates(model: String) -> ModelRate? {
    let rates: (Double, Double, Double)?
    switch model {
    case "gpt-5", "gpt-5-codex", "gpt-5.1", "gpt-5.1-codex", "gpt-5.1-codex-max": rates = (1.25, 10, 0.125)
    case "gpt-5-mini": rates = (0.25, 2, 0.025)
    case "gpt-5-nano": rates = (0.05, 0.4, 0.005)
    case "gpt-5.2", "gpt-5.2-codex": rates = (1.75, 14, 0.175)
    default:
        if model.hasPrefix("claude-sonnet-4") { rates = (3, 15, 0.3) }
        else if model.hasPrefix("claude-opus-4-5") || model.hasPrefix("claude-opus-4-6") { rates = (5, 25, 0.5) }
        else if model.hasPrefix("claude-opus-4-") || model == "claude-opus-4" { rates = (15, 75, 1.5) }
        else if model.hasPrefix("claude-haiku-4-5") { rates = (1, 5, 0.1) }
        else { rates = nil }
    }
    guard let (i, o, c) = rates else { return nil }
    return ModelRate(source: "Built-in standard rates", input: i, output: o, cacheRead: c, cacheWrite: i * 1.25, cacheWrite1h: i * 2)
}

struct ToolTokens {
    let name: String
    let provider: String
    var total: Int64 = 0
    var note: String = "No local usage found"
    var models: [ModelTokens] = []
    var daily: [ModelTokens] = []
    var pricingStatus = ""
    func scoped(from start: Date, to end: Date) -> ToolTokens {
        var result = ToolTokens(name: name, provider: provider, note: note)
        result.apply(Dictionary(uniqueKeysWithValues: daily.enumerated().filter {
            guard let day = $0.element.day else { return false }; return day >= start && day < end
        }.map { (String($0.offset), $0.element) }))
        return result
    }
    var input: Int64 { models.compactMap(\.input).reduce(0, +) }
    var output: Int64 { models.compactMap(\.output).reduce(0, +) }
    var incompleteSplit: Bool { models.contains { $0.total > 0 && ($0.input == nil || $0.output == nil) } }
    var cached: Int64 { models.reduce(0) { $0 + $1.cached } }
    var cacheWrite: Int64 { models.reduce(0) { $0 + $1.cacheWrite } }
    var cost: Double { models.compactMap(\.cost).reduce(0, +) }
    var unpriced: Bool { models.contains { $0.cost == nil || $0.incompletePrice } }
    var display: String { total.formatted(.number.notation(.compactName)) }
    mutating func apply(_ records: [String: ModelTokens]) {
        var grouped: [String: ModelTokens] = [:]
        for record in records.values {
            if var existing = grouped[record.name] {
                existing.total += record.total
                existing.input = existing.input.flatMap { a in record.input.map { a + $0 } }
                existing.output = existing.output.flatMap { a in record.output.map { a + $0 } }
                existing.cached += record.cached
                existing.cacheWrite += record.cacheWrite
                existing.incompletePrice = existing.incompletePrice || record.incompletePrice || existing.cost == nil || record.cost == nil
                if existing.cost != nil || record.cost != nil { existing.cost = (existing.cost ?? 0) + (record.cost ?? 0) }
                grouped[record.name] = existing
            } else { grouped[record.name] = record }
        }
        var byDay: [String: ModelTokens] = [:]
        for record in records.values {
            let key = "\(record.name):\(record.day?.timeIntervalSince1970 ?? -1)"
            if var old = byDay[key] {
                old.total += record.total; old.cached += record.cached; old.cacheWrite += record.cacheWrite
                old.input = old.input.flatMap { a in record.input.map { a + $0 } }
                old.output = old.output.flatMap { a in record.output.map { a + $0 } }
                old.incompletePrice = old.incompletePrice || record.incompletePrice || old.cost == nil || record.cost == nil
                if old.cost != nil || record.cost != nil { old.cost = (old.cost ?? 0) + (record.cost ?? 0) }
                byDay[key] = old
            } else { byDay[key] = record }
        }
        daily = Array(byDay.values)
        models = grouped.values.sorted { $0.total > $1.total }
        total = models.reduce(0) { $0 + $1.total }
    }
}

// Only aggregate counters are retained; session text is never persisted or transmitted.
actor TokenUsageClient {
    private let home: URL
    private var prices: [String: [String: Double]] = [:]
    private var catalog: PricingCatalog
    private let livePricing: Bool
    private let iso = ISO8601DateFormatter()
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, livePricing: Bool = true) {
        self.home = home; self.livePricing = livePricing; self.catalog = PricingCatalog(home: home)
    }
    private func day(_ value: Any?) -> Date? {
        let date: Date?
        if let n = value as? NSNumber {
            let seconds = n.doubleValue
            date = Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1000 : seconds)
        } else if let text = value as? String {
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fractional = iso.date(from: text)
            iso.formatOptions = [.withInternetDateTime]
            date = fractional ?? iso.date(from: text)
        } else { date = nil }
        return date.map { Calendar.current.startOfDay(for: $0) }
    }
    private func customRates(model: String) -> ModelRate? {
        if let rate = prices[model], let i = rate["input"], let o = rate["output"], let c = rate["cacheRead"],
           [i, o, c].allSatisfy({ $0.isFinite && $0 >= 0 }) {
            let w = rate["cacheWrite"] ?? i * 1.25
            let h = rate["cacheWrite1h"] ?? i * 2
            guard w.isFinite, h.isFinite, w >= 0, h >= 0 else { return nil }
            return ModelRate(source: "Custom rates", input: i, output: o, cacheRead: c, cacheWrite: w, cacheWrite1h: h)
        }
        return nil
    }
    private func estimatedCost(model: String, input: Int64, output: Int64, cached: Int64, write: Int64 = 0, longWrite: Int64 = 0) -> Double? {
        customRates(model: model)?.cost(input: input, output: output, cached: cached, write: write, longWrite: longWrite)
            ?? catalog.cost(model: model, input: input, output: output, cached: cached, write: write, longWrite: longWrite)
            ?? standardRates(model: model)?.cost(input: input, output: output, cached: cached, write: write, longWrite: longWrite)
    }
    private typealias JSON = [String: Any]
    private func number(_ json: JSON, _ key: String) -> Int64 {
        max(0, (json[key] as? NSNumber)?.int64Value ?? 0)
    }
    private func sum(_ json: JSON, _ keys: [String]) -> Int64 {
        keys.reduce(0) { $0 + number(json, $1) }
    }
    private func files(_ path: String, ext: String) -> [URL] {
        let root = home.appendingPathComponent(path)
        guard let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return items.compactMap { $0 as? URL }.filter { $0.pathExtension == ext }.sorted { $0.path < $1.path }
    }
    private func lines(_ url: URL, visit: (JSON) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var pending = Data()
        while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                let line = pending[..<end]
                if let json = (try? JSONSerialization.jsonObject(with: line)) as? JSON { visit(json) }
                pending.removeSubrange(...end)
            }
        }
        // An unfinished last line is picked up on the next refresh.
    }
    private func database(_ path: String, query: String, visit: (OpaquePointer) -> Void) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            throw UsageError.message("Cannot read local database")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw UsageError.message("Unsupported local database schema")
        }
        defer { sqlite3_finalize(stmt) }
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW { visit(stmt); status = sqlite3_step(stmt) }
        guard status == SQLITE_DONE else { throw UsageError.message("Local database read failed") }
    }
    func fetch() async -> [ToolTokens] {
        if livePricing {
            var refreshed = catalog
            await refreshed.refresh()
            catalog = refreshed
        }
        return scan()
    }
    private func scan() -> [ToolTokens] {
        prices = (try? Data(contentsOf: home.appendingPathComponent(".config/low-signal-usage/prices.json")))
            .flatMap { try? JSONDecoder().decode([String: [String: Double]].self, from: $0) } ?? [:]
        var pi = ToolTokens(name: "Pi", provider: "Codex")
        var claude = ToolTokens(name: "Claude Code", provider: "Claude")
        var codex = ToolTokens(name: "Codex", provider: "Codex")
        var open = ToolTokens(name: "OpenCode", provider: "Codex")
        for (path, isPi) in [(".pi/agent/sessions", true), (".claude/projects", false)] {
            var counts: [String: ModelTokens] = [:]
            var failed = false
            for url in files(path, ext: "jsonl") {
                var provider = ""
                var model = "Unknown model"
                do {
                    try lines(url) { row in
                        let type = row["type"] as? String ?? ""
                        if type == "model_change" {
                            provider = row["provider"] as? String ?? ""
                            model = row["modelId"] as? String ?? model
                        }
                        let message = row["message"] as? JSON ?? [:]
                        let summary = isPi && ["compaction", "branch_summary"].contains(type)
                        guard summary || message["role"] as? String == "assistant" else { return }
                        let source = summary ? row : message
                        guard let usage = source["usage"] as? JSON else { return }
                        let key: String
                        let total: Int64
                        let cached: Int64
                        let write: Int64
                        let cost: Double?
                        model = message["model"] as? String ?? model
                        if isPi {
                            let current = message["provider"] as? String ?? provider
                            if !current.isEmpty { provider = current }
                            guard current == "openai-codex" else { return }
                            key = (message["responseId"] as? String) ?? "\(row["id"] ?? ""):\(row["timestamp"] ?? "")"
                            total = sum(usage, ["input", "output", "cacheRead", "cacheWrite"])
                            cached = number(usage, "cacheRead")
                            write = number(usage, "cacheWrite")
                            let recorded = (usage["cost"] as? JSON)?["total"] as? Double
                            cost = estimatedCost(model: model, input: number(usage, "input"), output: number(usage, "output"), cached: cached, write: write)
                                ?? recorded.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
                        } else {
                            guard (message["model"] as? String ?? "").hasPrefix("claude-") else { return }
                            key = "\(row["requestId"] ?? ""):\(message["id"] ?? row["uuid"] ?? "")"
                            total = sum(usage, ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"])
                            cached = number(usage, "cache_read_input_tokens")
                            write = number(usage, "cache_creation_input_tokens")
                            cost = estimatedCost(model: model, input: number(usage, "input_tokens"), output: number(usage, "output_tokens"), cached: cached, write: write,
                                                 longWrite: number(usage["cache_creation"] as? JSON ?? [:], "ephemeral_1h_input_tokens"))
                        }
                        // Streaming snapshots and copied branch messages are not new requests.
                        if total >= (counts[key]?.total ?? 0) {
                            counts[key] = ModelTokens(name: model, total: total, cached: cached, cacheWrite: write, cost: cost, day: day(row["timestamp"] ?? message["timestamp"]),
                                input: isPi ? sum(usage, ["input", "cacheRead", "cacheWrite"]) : sum(usage, ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]),
                                output: number(usage, isPi ? "output" : "output_tokens"))
                        }
                    }
                } catch { failed = true }
            }
            let note = failed ? "Partial: some session files could not be read" : "All retained local sessions · includes cache tokens"
            if isPi { pi.apply(counts); pi.note = counts.isEmpty && !failed ? pi.note : note }
            else { claude.apply(counts); claude.note = counts.isEmpty && !failed ? claude.note : note }
        }
        var sessions: [String: ModelTokens] = [:]
        var sessionIDs = Set<String>()
        for url in files(".codex/sessions", ext: "jsonl") + files(".codex/archived_sessions", ext: "jsonl") {
            var id = url.lastPathComponent
            var model = "Unknown model"
            var previous: JSON = [:]
            do {
                try lines(url) { row in
                    let payload = row["payload"] as? JSON ?? [:]
                    if row["type"] as? String == "session_meta" { id = payload["id"] as? String ?? id }
                    if row["type"] as? String == "turn_context" { model = payload["model"] as? String ?? model }
                    guard payload["type"] as? String == "token_count",
                          let info = payload["info"] as? JSON,
                          let usage = info["total_token_usage"] as? JSON else { return }
                    // Cumulative counters: do not sum repeated events. Cached input and
                    // reasoning output are already included in input/output totals.
                    let total = number(usage, "total_tokens")
                    let oldTotal = number(previous, "total_tokens")
                    guard total > oldTotal else { return }
                    let cached = max(0, number(usage, "cached_input_tokens") - number(previous, "cached_input_tokens"))
                    let input = max(0, number(usage, "input_tokens") - number(previous, "input_tokens") - cached)
                    let output = max(0, number(usage, "output_tokens") - number(previous, "output_tokens"))
                    // Attribute cumulative deltas to the turn's model; repeated events and
                    // archived copies share a key. Reasoning is already in output.
                    sessions["\(id):\(total)"] = ModelTokens(name: model, total: total - oldTotal, cached: cached,
                        cost: estimatedCost(model: model, input: input, output: output, cached: cached), day: day(row["timestamp"]), input: input + cached, output: output)
                    sessionIDs.insert(id)
                    previous = usage
                }
            } catch { codex.note = "Partial: some session files could not be read" }
        }
        let state = home.appendingPathComponent(".codex/state_5.sqlite").path
        if FileManager.default.fileExists(atPath: state) {
            do {
                try database(state, query: "SELECT id, tokens_used FROM threads WHERE model_provider = 'openai'") { stmt in
                    guard let text = sqlite3_column_text(stmt, 0) else { return }
                    let id = String(cString: text)
                    if !sessionIDs.contains(id) { sessions[id] = ModelTokens(name: "Unknown model (database total; cache unavailable)", total: max(0, sqlite3_column_int64(stmt, 1))) }
                }
            } catch { codex.note = error.localizedDescription }
        }
        codex.apply(sessions)
        if !sessions.isEmpty && codex.note == "No local usage found" { codex.note = "All retained local sessions · includes cache tokens" }

        var messages: [String: ModelTokens] = [:]
        func accept(_ row: JSON, fallback: String) {
            guard row["role"] as? String == "assistant",
                  ["openai", "openai-codex"].contains(row["providerID"] as? String ?? ""),
                  let tokens = row["tokens"] as? JSON else { return }
            let cache = tokens["cache"] as? JSON ?? [:]
            let total = sum(tokens, ["input", "output"]) + sum(cache, ["read", "write"])
            let id = row["id"] as? String ?? fallback
            let model = row["modelID"] as? String ?? "Unknown model"
            let cached = number(cache, "read")
            let write = number(cache, "write")
            let recorded = row["cost"] as? Double
            let cost = estimatedCost(model: model, input: number(tokens, "input"), output: number(tokens, "output"), cached: cached, write: write)
                ?? recorded.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
            if total >= (messages[id]?.total ?? 0) {
                messages[id] = ModelTokens(name: model, total: total, cached: cached, cacheWrite: write, cost: cost, day: day((row["time"] as? JSON)?["created"]),
                    input: number(tokens, "input") + cached + write, output: number(tokens, "output"))
            }
        }
        let dataHome = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".local/share")
        let root = dataHome.appendingPathComponent("opencode")
        let db = root.appendingPathComponent("opencode.db").path
        if FileManager.default.fileExists(atPath: db) {
            do {
                try database(db, query: "SELECT id, data FROM message") { stmt in
                    guard let id = sqlite3_column_text(stmt, 0), let text = sqlite3_column_text(stmt, 1),
                          let row = (try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8))) as? JSON else { return }
                    accept(row, fallback: String(cString: id))
                }
            } catch { open.note = error.localizedDescription }
        } else if let items = FileManager.default.enumerator(at: root.appendingPathComponent("storage/message"), includingPropertiesForKeys: nil) {
            for case let url as URL in items where url.pathExtension == "json" {
                do {
                    let data = try Data(contentsOf: url)
                    if let row = try JSONSerialization.jsonObject(with: data) as? JSON { accept(row, fallback: url.lastPathComponent) }
                } catch { open.note = "Partial: some message files could not be read" }
            }
        }
        open.apply(messages)
        if !messages.isEmpty && open.note == "No local usage found" { open.note = "All retained OpenAI sessions · includes cache tokens; API and subscription usage cannot be distinguished" }
        var nexus = ToolTokens(name: "Nexus Chat", provider: "Codex")
        let nexusPaths = [home.appendingPathComponent("Library/Application Support/nexus-chat/nexus.db"),
                          dataHome.appendingPathComponent("nexus-chat/nexus.db")]
        if let path = nexusPaths.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            var records: [String: ModelTokens] = [:]
            do {
                // Select counters only. Codex prompts already include cache reads/writes,
                // including legacy rows before Nexus added prompt_convention.
                try database(path.path, query: "SELECT id, created_at, model, prompt_tokens, completion_tokens, cache_read_tokens, cache_creation_tokens, cost FROM usage_log WHERE lower(backend) = 'codex'") { stmt in
                    guard let date = sqlite3_column_text(stmt, 1), let name = sqlite3_column_text(stmt, 2) else { return }
                    let model = String(cString: name)
                    let input = max(0, sqlite3_column_int64(stmt, 3))
                    let output = max(0, sqlite3_column_int64(stmt, 4))
                    let cached = max(0, sqlite3_column_int64(stmt, 5))
                    let write = max(0, sqlite3_column_int64(stmt, 6))
                    let recorded = sqlite3_column_double(stmt, 7)
                    let cost = estimatedCost(model: model, input: max(0, input - cached - write), output: output, cached: cached, write: write)
                        ?? (recorded > 0 && recorded.isFinite ? recorded : nil)
                    records[String(sqlite3_column_int64(stmt, 0))] = ModelTokens(name: model, total: input + output, cached: cached, cacheWrite: write,
                        cost: cost, day: day(String(cString: date)), input: input, output: output)
                }
                nexus.apply(records)
                if !records.isEmpty { nexus.note = "Nexus Chat · Codex backend only · all local spaces" }
            } catch { nexus.note = error.localizedDescription }
        }
        return [claude, pi, codex, open, nexus].map { tool in
            var result = tool
            result.pricingStatus = catalog.status
            let currentCatalog = catalog
            func attach(_ model: ModelTokens) -> ModelTokens {
                var item = model
                item.rates = customRates(model: model.name) ?? currentCatalog.rates(model: model.name) ?? standardRates(model: model.name)
                return item
            }
            result.models = result.models.map(attach)
            result.daily = result.daily.map(attach)
            return result
        }
    }
}
