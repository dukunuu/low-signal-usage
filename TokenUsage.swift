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
    let base = model.replacingOccurrences(of: #"-(?:low|medium|high|xhigh)$"#, with: "", options: .regularExpression)
    switch base {
    case "gemini-4-neon":
        return ModelRate(source: "Built-in standard rates", input: 3, output: 15, cacheRead: 0.15, cacheWrite: nil, cacheWrite1h: nil)
    case "gemini-4-hydrogen":
        return ModelRate(source: "Built-in standard rates", input: 1.5, output: 7.5, cacheRead: 0.075, cacheWrite: nil, cacheWrite1h: nil)
    case "gemini-3.8-flash":
        return ModelRate(source: "Built-in standard rates", input: 0.825, output: 4.125, cacheRead: 0.0825, cacheWrite: nil, cacheWrite1h: nil)
    default: break
    }
    let rates: (Double, Double, Double)?
    switch base {
    case "gpt-5", "gpt-5-codex", "gpt-5.1", "gpt-5.1-codex", "gpt-5.1-codex-max": rates = (1.25, 10, 0.125)
    case "gpt-5-mini": rates = (0.25, 2, 0.025)
    case "gpt-5-nano": rates = (0.05, 0.4, 0.005)
    case "gpt-5.2", "gpt-5.2-codex": rates = (1.75, 14, 0.175)
    // Published Claude rates, verified in research/missing-model-pricing.md.
    case "claude-fable-5-2", "claude-fable-5.2": rates = (8, 40, 0.2)
    default:
        if base.hasPrefix("claude-sonnet-4") { rates = (3, 15, 0.3) }
        else if base.hasPrefix("claude-sonnet-5-5") || base.hasPrefix("claude-sonnet-5.5") { rates = (2, 10, 0.1) }
        else if base.hasPrefix("claude-opus-5-5") || base.hasPrefix("claude-opus-5.5") { rates = (4, 20, 0.2) }
        else if base.hasPrefix("claude-opus-5-") || base == "claude-opus-5" { rates = (5, 25, 0.5) }
        else if base.hasPrefix("claude-opus-4-5") || base.hasPrefix("claude-opus-4-6") { rates = (5, 25, 0.5) }
        else if base.hasPrefix("claude-opus-4-") || base == "claude-opus-4" { rates = (15, 75, 1.5) }
        else if base.hasPrefix("claude-haiku-4-5") { rates = (1, 5, 0.1) }
        else { rates = nil }
    }
    guard let (i, o, c) = rates else { return nil }
    return ModelRate(source: "Built-in standard rates", input: i, output: o, cacheRead: c, cacheWrite: i * 1.25, cacheWrite1h: i * 2)
}

struct ToolTokens: Identifiable {
    let name: String
    let provider: String
    var account = ""
    var id: String { "\(name):\(provider)" + (account.isEmpty ? "" : ":\(account)") }
    var accountTitle: String? = nil
    var providerTitle: String { accountTitle.map { "\(provider) · \($0)" } ?? provider }
    var total: Int64 = 0
    var note: String = "No local usage found"
    var models: [ModelTokens] = []
    var daily: [ModelTokens] = []
    var pricingStatus = ""
    func scoped(from start: Date, to end: Date) -> ToolTokens {
        var result = ToolTokens(name: name, provider: provider, account: account, accountTitle: accountTitle, note: note)
        result.pricingStatus = pricingStatus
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
    private var index: UsageIndex?
    private var cachedFingerprint: Int?
    private var cachedOtherFingerprint: Int?
    private var cachedTools: [ToolTokens]?
    private let livePricing: Bool
    private let temporaryIndexOnLock: Bool
    private let iso = ISO8601DateFormatter()
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, livePricing: Bool = true, temporaryIndexOnLock: Bool = false) {
        self.home = home; self.livePricing = livePricing; self.temporaryIndexOnLock = temporaryIndexOnLock
        self.catalog = PricingCatalog(home: home)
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
    private func estimatedCost(model: String, input: Int64, output: Int64, cached: Int64, write: Int64 = 0, longWrite: Int64 = 0, provider: String = "") -> Double? {
        if let cost = customRates(model: model)?.cost(input: input, output: output, cached: cached, write: write, longWrite: longWrite) { return cost }
        if provider == "Mistral", let rates = MistralPricing.rates(model: model) {
            // Do not substitute another host's prices for a known Mistral rate.
            return rates.cost(input: input, output: output, cached: cached, write: write, longWrite: longWrite)
        }
        return catalog.cost(model: model, input: input, output: output, cached: cached, write: write, longWrite: longWrite)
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
    private func antigravityTranscriptFiles() -> [URL] {
        let brain = home.appendingPathComponent(".gemini/antigravity-cli/brain")
        guard let conversations = try? FileManager.default.contentsOfDirectory(
            at: brain, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return conversations.compactMap { dir -> URL? in
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
            let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            return FileManager.default.fileExists(atPath: transcript.path) ? transcript : nil
        }.sorted { $0.path < $1.path }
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
    func fetch(profiles: [ClaudeProfile]? = nil) async -> [ToolTokens] {
        let profiles = profiles ?? ClaudeProfile.initial(home: home)
        if livePricing {
            var refreshed = catalog
            await refreshed.refresh()
            catalog = refreshed
        }
        let fingerprints = sourceFingerprints(profiles: profiles)
        if fingerprints.all == cachedFingerprint, let cachedTools { return cachedTools }
        let tools = scan(profiles: profiles, reuseOther: fingerprints.other == cachedOtherFingerprint && cachedTools != nil)
        // If a file changed during the scan, the next poll must reconcile it.
        cachedFingerprint = fingerprints.all
        cachedOtherFingerprint = fingerprints.other
        cachedTools = tools.contains { $0.note.hasPrefix("Partial:") } ? nil : tools
        return tools
    }
    // Metadata only. Unchanged polls never open session contents or run an OLAP query.
    private func sourceFingerprints(profiles: [ClaudeProfile]) -> (all: Int, other: Int) {
        var hash = Hasher(), otherHash = Hasher()
        for profile in profiles { hash.combine(profile.id); hash.combine(profile.name); hash.combine(profile.directory) }
        let manager = FileManager.default
        func include(_ url: URL, other: Bool = false) {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
            hash.combine(url.path); hash.combine(values?.fileSize); hash.combine(values?.contentModificationDate)
            hash.combine(values?.fileResourceIdentifier?.description)
            if other {
                otherHash.combine(url.path); otherHash.combine(values?.fileSize); otherHash.combine(values?.contentModificationDate)
                otherHash.combine(values?.fileResourceIdentifier?.description)
            }
        }
        let dataHome = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".local/share")
        let sources = [(home.appendingPathComponent(".pi/agent/sessions"), "jsonl", false),
                       (home.appendingPathComponent(".codex/sessions"), "jsonl", false),
                       (home.appendingPathComponent(".codex/archived_sessions"), "jsonl", false),
                       (dataHome.appendingPathComponent("opencode/storage/message"), "json", true)]
        for (root, ext, other) in sources + profiles.map({ ($0.projects, "jsonl", false) }) {
            if let items = manager.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
                for case let url as URL in items where url.pathExtension == ext { include(url, other: other) }
            }
        }
        for url in antigravityTranscriptFiles() { include(url, other: false) }
        for (url, other) in [(home.appendingPathComponent(".codex/state_5.sqlite"), false),
                             (dataHome.appendingPathComponent("opencode/opencode.db"), true),
                             (home.appendingPathComponent("Library/Application Support/dugix/dugix.db"), true),
                             (dataHome.appendingPathComponent("dugix/dugix.db"), true),
                             (home.appendingPathComponent(".config/low-signal-usage/prices.json"), true),
                             (home.appendingPathComponent(".cache/low-signal-usage/openrouter.json"), true)] {
            if manager.fileExists(atPath: url.path) { include(url, other: other) }
            let wal = URL(fileURLWithPath: url.path + "-wal")
            if manager.fileExists(atPath: wal.path) { include(wal, other: other) }
        }
        for root in [home.appendingPathComponent("Library/Application Support/Claude"),
                     home.appendingPathComponent("Library/Application Support/Claude Desktop")] {
            if let items = manager.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
                for case let url as URL in items {
                    let ext = url.pathExtension.lowercased()
                    if (ext == "json" || ext == "jsonl") && !url.pathComponents.contains(where: { $0 == "Cache" || $0 == "Code Cache" }) {
                        include(url, other: true)
                    } else if url.path.contains("/Claude/IndexedDB/") && url.lastPathComponent != "LOCK" { include(url, other: true) }
                }
            }
        }
        return (hash.finalize(), otherHash.finalize())
    }
    private func scan(profiles: [ClaudeProfile], reuseOther: Bool) -> [ToolTokens] {
        prices = (try? Data(contentsOf: home.appendingPathComponent(".config/low-signal-usage/prices.json")))
            .flatMap { try? JSONDecoder().decode([String: [String: Double]].self, from: $0) } ?? [:]
        var pi = ToolTokens(name: "Pi", provider: "Codex")
        var piMistral = ToolTokens(name: "Pi", provider: "Mistral")
        var piOpenCode = ToolTokens(name: "Pi", provider: "OpenCode")
        var claudeAccounts: [ToolTokens] = []
        var claudeDesktop = ToolTokens(name: "Claude Desktop", provider: "Claude")
        var codex = ToolTokens(name: "Codex", provider: "Codex")
        var open = ToolTokens(name: "OpenCode", provider: "Codex")
        var dugix = ToolTokens(name: "dugix", provider: "Codex")
        var dugixMistral = ToolTokens(name: "dugix", provider: "Mistral")
        var antigravity = ToolTokens(name: "Antigravity CLI", provider: "Antigravity")
        if index == nil {
            index = try? UsageIndex(home: home)
            if index == nil && temporaryIndexOnLock { index = try? UsageIndex(home: home, ephemeral: true) }
        }
        func modelTokens(_ fact: UsageFact) -> ModelTokens {
            let cost = fact.input.flatMap { input in
                fact.output.flatMap { output in
                    estimatedCost(model: fact.model, input: max(0, input - fact.cached - fact.cacheWrite),
                                  output: output, cached: fact.cached, write: fact.cacheWrite, longWrite: fact.longWrite, provider: fact.provider)
                }
            } ?? fact.recordedCost
            return ModelTokens(name: fact.model, total: fact.total, cached: fact.cached, cacheWrite: fact.cacheWrite,
                cost: cost, day: fact.day, input: fact.input, output: fact.output)
        }
        let sources: [(URL, ClaudeProfile?)] = [(home.appendingPathComponent(".pi/agent/sessions"), nil)]
            + profiles.map { ($0.projects, $0) }
        var failedClaudeAccounts: Set<String> = []
        for (root, profile) in sources {
            let isPi = profile == nil
            let account = profile?.id ?? ""
            let name = isPi ? "Pi" : "Claude Code"
            let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            let urls = items?.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path } ?? []
            var failed = index == nil
            for url in urls {
                do {
                    // Version 1 backfills Mistral records skipped by the old Pi parser;
                    // version 2 backfills OpenCode Zen/Go records (OPENCODE_API_KEY).
                    try index?.ingest(url, source: name, parserVersion: isPi ? 2 : 0) { row, state in
                        let type = row["type"] as? String ?? ""
                        if type == "model_change" {
                            state.provider = row["provider"] as? String ?? ""
                            state.model = row["modelId"] as? String ?? state.model
                        }
                        let message = row["message"] as? JSON ?? [:]
                        let summary = isPi && ["compaction", "branch_summary"].contains(type)
                        guard summary || message["role"] as? String == "assistant" else { return nil }
                        let source = summary ? row : message
                        guard let usage = source["usage"] as? JSON else { return nil }
                        state.model = message["model"] as? String ?? state.model
                        let key: String
                        let total: Int64, cached: Int64, write: Int64, input: Int64, output: Int64, longWrite: Int64
                        var recorded: Double?
                        var provider = ""
                        if isPi {
                            let current = message["provider"] as? String ?? state.provider
                            if !current.isEmpty { state.provider = current }
                            switch current {
                            case "openai-codex": provider = "Codex"
                            case "mistral": provider = "Mistral"
                            case "opencode", "opencode-go": provider = "OpenCode"
                            default: return nil
                            }
                            key = (message["responseId"] as? String) ?? "\(row["id"] ?? ""):\(row["timestamp"] ?? "")"
                            total = sum(usage, ["input", "output", "cacheRead", "cacheWrite"])
                            cached = number(usage, "cacheRead"); write = number(usage, "cacheWrite")
                            input = sum(usage, ["input", "cacheRead", "cacheWrite"])
                            output = number(usage, "output"); longWrite = 0
                            recorded = (usage["cost"] as? JSON)?["total"] as? Double
                        } else {
                            guard (message["model"] as? String ?? "").hasPrefix("claude-") else { return nil }
                            key = "\(row["requestId"] ?? ""):\(message["id"] ?? row["uuid"] ?? "")"
                            total = sum(usage, ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"])
                            cached = number(usage, "cache_read_input_tokens"); write = number(usage, "cache_creation_input_tokens")
                            input = sum(usage, ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"])
                            output = number(usage, "output_tokens")
                            longWrite = number(usage["cache_creation"] as? JSON ?? [:], "ephemeral_1h_input_tokens")
                        }
                        return UsageFact(source: name, key: key, model: state.model, day: day(row["timestamp"] ?? message["timestamp"]),
                            total: total, input: input, output: output, cached: cached, cacheWrite: write,
                            longWrite: longWrite, recordedCost: recorded.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }, provider: provider, account: account)
                    }
                } catch { failed = true }
            }
            guard isPi else {
                if failed { failedClaudeAccounts.insert(account) }
                continue
            }
            var counts: [String: ModelTokens] = [:], mistralCounts: [String: ModelTokens] = [:]
            var openCodeCounts: [String: ModelTokens] = [:]
            do {
                for fact in try index?.facts(source: name) ?? [] {
                    switch fact.provider {
                    case "Mistral": mistralCounts[fact.key] = modelTokens(fact)
                    case "OpenCode": openCodeCounts[fact.key] = modelTokens(fact)
                    default: counts[fact.key] = modelTokens(fact)
                    }
                }
            } catch { failed = true }
            let note = failed ? "Partial: some session files could not be indexed" : "All retained local sessions · includes cache tokens"
            pi.apply(counts); pi.note = counts.isEmpty && !failed ? pi.note : note
            piMistral.apply(mistralCounts); piMistral.note = note
            piOpenCode.apply(openCodeCounts); piOpenCode.note = note
        }
        if !profiles.isEmpty {
            var records: [String: [String: ModelTokens]] = [:]
            let ids = Set(profiles.map(\.id))
            do {
                for fact in try index?.facts(source: "Claude Code") ?? [] where ids.contains(fact.account) {
                    records[fact.account, default: [:]][fact.key] = modelTokens(fact)
                }
            } catch { failedClaudeAccounts.formUnion(ids) }
            claudeAccounts = profiles.map { profile in
                var tool = ToolTokens(name: "Claude Code", provider: "Claude", account: profile.id, accountTitle: profile.name)
                tool.apply(records[profile.id] ?? [:])
                if failedClaudeAccounts.contains(profile.id) { tool.note = "Partial: some session files could not be indexed" }
                else if tool.total > 0 { tool.note = "\(profile.name) · All retained local sessions · includes cache tokens" }
                return tool
            }
        }
        if reuseOther, let previous = cachedTools?.first(where: { $0.name == "Claude Desktop" }) {
            claudeDesktop = previous
        } else {
        // Claude Desktop keeps its conversation data in Electron's application
        // support directory. Unlike Claude Code, the files are not a stable
        // public format, so only well-known Anthropic usage objects are read.
        // Conversation payloads are stored as Chromium IndexedDB LevelDB/blob
        // records, not JSON. The binary records still use stable field names
        // and preserve Anthropic's usage object, which is decoded below.
        var desktopRecords: [String: ModelTokens] = [:]
        let desktopRoots = [
            home.appendingPathComponent("Library/Application Support/Claude"),
            home.appendingPathComponent("Library/Application Support/Claude Desktop")
        ]
        for root in desktopRoots where FileManager.default.fileExists(atPath: root.path) {
            let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            var candidates: [URL] = []
            if let enumerator {
                for case let url as URL in enumerator {
                    let ext = url.pathExtension.lowercased()
                    let excluded = url.pathComponents.contains { $0 == "Cache" || $0 == "Code Cache" }
                    if (ext == "json" || ext == "jsonl") && !excluded { candidates.append(url) }
                }
            }
            for url in candidates {
                do {
                    let data = try Data(contentsOf: url)
                    let objects: [Any]
                    if url.pathExtension.lowercased() == "jsonl" {
                        objects = data.split(separator: 10).compactMap { part in
                            try? JSONSerialization.jsonObject(with: Data(Array(part)))
                        }
                    } else {
                        objects = [(try JSONSerialization.jsonObject(with: data))]
                    }
                    for object in objects {
                        var sequence = 0
                        func visit(_ value: Any, model inheritedModel: String?, id inheritedID: String?, timestamp: Any?) {
                            guard let json = value as? JSON else {
                                if let array = value as? [Any] { array.forEach { visit($0, model: inheritedModel, id: inheritedID, timestamp: timestamp) } }
                                return
                            }
                            let model = (json["model"] as? String) ?? (json["model_id"] as? String) ?? inheritedModel
                            let id = (json["request_id"] as? String) ?? (json["requestId"] as? String) ??
                                (json["message_id"] as? String) ?? (json["id"] as? String) ?? inheritedID
                            let stamp = json["created_at"] ?? json["timestamp"] ?? timestamp
                            if let usage = json["usage"] as? JSON,
                               (usage["input_tokens"] != nil || usage["output_tokens"] != nil),
                               let model, model.hasPrefix("claude-") {
                                let input = number(usage, "input_tokens")
                                let output = number(usage, "output_tokens")
                                let cached = number(usage, "cache_read_input_tokens")
                                let write = number(usage, "cache_creation_input_tokens")
                                let total = input + output + cached + write
                                if total > 0 {
                                    let key = id.map { "\($0):\(model)" } ?? "\(url.path):\(sequence)"
                                    sequence += 1
                                    let record = ModelTokens(name: model, total: total, cached: cached,
                                        cacheWrite: write, cost: estimatedCost(model: model, input: input, output: output,
                                            cached: cached, write: write), day: day(stamp), input: input + cached + write, output: output)
                                    if total >= (desktopRecords[key]?.total ?? 0) { desktopRecords[key] = record }
                                }
                            }
                            json.values.forEach { visit($0, model: model, id: id, timestamp: stamp) }
                        }
                        visit(object, model: nil, id: nil, timestamp: nil)
                    }
                } catch { /* Electron may be writing a file during refresh. */ }
            }
        }
        // IndexedDB values use a compact tagged encoding: `I` followed by a
        // zig-zag varint for integers. Decode the usage objects directly from
        // LevelDB logs/SSTables and blob values. We use request_id as the
        // stable key because LevelDB contains old and current copies.
        let indexedDB = home.appendingPathComponent("Library/Application Support/Claude/IndexedDB")
        if let enumerator = FileManager.default.enumerator(at: indexedDB, includingPropertiesForKeys: [.contentModificationDateKey]) {
            func integer(after key: [UInt8], in bytes: [UInt8], from start: Int, to end: Int) -> Int64? {
                guard start + key.count + 1 < end,
                      Array(bytes[start..<(start + key.count)]) == key,
                      bytes[start + key.count] == 0x49 else { return nil }
                var value: UInt64 = 0; var shift: UInt64 = 0; var index = start + key.count + 1
                while index < end && shift < 63 {
                    let byte = bytes[index]; value |= UInt64(byte & 0x7f) << shift
                    if byte & 0x80 == 0 { return Int64(value >> 1) * (value & 1 == 0 ? 1 : -1) }
                    shift += 7; index += 1
                }
                return nil
            }
            func string(prefix: [UInt8], in bytes: [UInt8], from start: Int, to end: Int) -> String? {
                guard let offset = (start..<end).first(where: { i in
                    i + prefix.count < end && Array(bytes[i..<(i + prefix.count)]) == prefix
                }) else { return nil }
                var finish = offset + prefix.count
                while finish < end {
                    let byte = bytes[finish]
                    let allowed = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5a) ||
                        (byte >= 0x61 && byte <= 0x7a) || byte == 0x2d || byte == 0x2e || byte == 0x5f
                    if !allowed { break }
                    finish += 1
                }
                return String(bytes: bytes[offset..<finish], encoding: .utf8)
            }
            let fields: [(String, [UInt8])] = [
                ("input_tokens", Array("input_tokens".utf8)),
                ("output_tokens", Array("output_tokens".utf8)),
                ("cache_read_input_tokens", Array("cache_read_input_tokens".utf8)),
                ("cache_creation_input_tokens", Array("cache_creation_input_tokens".utf8))
            ]
            for case let url as URL in enumerator {
                guard url.lastPathComponent != "LOCK", let data = try? Data(contentsOf: url), !data.isEmpty else { continue }
                let bytes = Array(data)
                var cursor = 0
                while cursor < bytes.count {
                    guard let inputAt = (cursor..<bytes.count).first(where: { i in
                        i + fields[0].1.count < bytes.count && Array(bytes[i..<(i + fields[0].1.count)]) == fields[0].1
                    }) else { break }
                    cursor = inputAt + fields[0].1.count
                    let start = max(0, inputAt - 700), end = min(bytes.count, inputAt + 1400)
                    guard let input = integer(after: fields[0].1, in: bytes, from: inputAt, to: end),
                          let outputAt = (inputAt..<end).first(where: { i in
                              i + fields[1].1.count < end && Array(bytes[i..<(i + fields[1].1.count)]) == fields[1].1
                          }),
                          let output = integer(after: fields[1].1, in: bytes, from: outputAt, to: end),
                          let model = string(prefix: Array("claude-".utf8), in: bytes, from: start, to: end) else { continue }
                    let cached = (inputAt..<end).first(where: { i in
                        i + fields[2].1.count < end && Array(bytes[i..<(i + fields[2].1.count)]) == fields[2].1
                    }).flatMap { integer(after: fields[2].1, in: bytes, from: $0, to: end) } ?? 0
                    let write = (inputAt..<end).first(where: { i in
                        i + fields[3].1.count < end && Array(bytes[i..<(i + fields[3].1.count)]) == fields[3].1
                    }).flatMap { integer(after: fields[3].1, in: bytes, from: $0, to: end) } ?? 0
                    let total = max(0, input) + max(0, output) + max(0, cached) + max(0, write)
                    guard total > 0 else { continue }
                    let id = string(prefix: Array("req_".utf8), in: bytes, from: start, to: end) ?? "\(url.path):\(inputAt)"
                    let record = ModelTokens(name: model, total: total, cached: max(0, cached), cacheWrite: max(0, write),
                        cost: estimatedCost(model: model, input: max(0, input), output: max(0, output), cached: max(0, cached), write: max(0, write)),
                        day: (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).flatMap { $0 }.map { Calendar.current.startOfDay(for: $0) },
                        input: max(0, input) + max(0, cached) + max(0, write), output: max(0, output))
                    if total >= (desktopRecords[id]?.total ?? 0) { desktopRecords[id] = record }
                }
            }
        }
        claudeDesktop.apply(desktopRecords)
        if !desktopRecords.isEmpty { claudeDesktop.note = "Claude Desktop/Cowork local Anthropic usage records" }
        }

        var sessions: [String: ModelTokens] = [:]
        var sessionIDs = Set<String>()
        let codexURLs = files(".codex/sessions", ext: "jsonl") + files(".codex/archived_sessions", ext: "jsonl")
        for url in codexURLs {
            do {
                try index?.ingest(url, source: "Codex") { row, state in
                    let payload = row["payload"] as? JSON ?? [:]
                    if row["type"] as? String == "session_meta" { state.session = payload["id"] as? String ?? state.session }
                    if row["type"] as? String == "turn_context" { state.model = payload["model"] as? String ?? state.model }
                    guard payload["type"] as? String == "token_count",
                          let info = payload["info"] as? JSON,
                          let usage = info["total_token_usage"] as? JSON else { return nil }
                    let total = number(usage, "total_tokens")
                    guard total > state.previousTotal else { return nil }
                    let cached = max(0, number(usage, "cached_input_tokens") - state.previousCached)
                    let input = max(0, number(usage, "input_tokens") - state.previousInput - cached)
                    let output = max(0, number(usage, "output_tokens") - state.previousOutput)
                    let fact = UsageFact(source: "Codex", key: "\(state.session):\(total)", model: state.model,
                        day: day(row["timestamp"]), total: total - state.previousTotal, input: input + cached,
                        output: output, cached: cached, cacheWrite: 0, longWrite: 0, recordedCost: nil)
                    state.previousTotal = total
                    state.previousInput = number(usage, "input_tokens")
                    state.previousOutput = number(usage, "output_tokens")
                    state.previousCached = number(usage, "cached_input_tokens")
                    return fact
                }
            } catch { codex.note = "Partial: some session files could not be indexed" }
        }
        if index == nil { codex.note = "Partial: local activity index unavailable" }
        do {
            for fact in try index?.facts(source: "Codex") ?? [] {
                sessions[fact.key] = modelTokens(fact)
                if let colon = fact.key.lastIndex(of: ":") { sessionIDs.insert(String(fact.key[..<colon])) }
            }
        } catch { codex.note = "Partial: local activity index unavailable" }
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

        if reuseOther, let previousOpen = cachedTools?.first(where: { $0.name == "OpenCode" }),
           let previousDugix = cachedTools?.first(where: { $0.id == dugix.id }) {
            open = previousOpen; dugix = previousDugix
            dugixMistral = cachedTools?.first(where: { $0.id == dugixMistral.id }) ?? dugixMistral
        } else {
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
        let dugixPaths = [home.appendingPathComponent("Library/Application Support/dugix/dugix.db"),
                          dataHome.appendingPathComponent("dugix/dugix.db")]
        if let path = dugixPaths.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            var records: [String: [String: ModelTokens]] = [:]
            do {
                // Dugix normalizes prompt totals to include cache for every backend,
                // including legacy Codex rows without prompt_convention. Read counters only.
                try database(path.path, query: "SELECT id, created_at, model, prompt_tokens, completion_tokens, cache_read_tokens, cache_creation_tokens, cost, lower(backend) FROM usage_log WHERE lower(backend) IN ('codex', 'mistral')") { stmt in
                    guard let date = sqlite3_column_text(stmt, 1), let name = sqlite3_column_text(stmt, 2) else { return }
                    let model = String(cString: name)
                    let input = max(0, sqlite3_column_int64(stmt, 3))
                    let output = max(0, sqlite3_column_int64(stmt, 4))
                    let cached = max(0, sqlite3_column_int64(stmt, 5))
                    let write = max(0, sqlite3_column_int64(stmt, 6))
                    let recorded = sqlite3_column_double(stmt, 7)
                    let backend = sqlite3_column_text(stmt, 8).map { String(cString: $0) } ?? ""
                    let provider = backend == "mistral" ? "Mistral" : "Codex"
                    let cost = estimatedCost(model: model, input: max(0, input - cached - write), output: output, cached: cached, write: write, provider: provider)
                        ?? (recorded > 0 && recorded.isFinite ? recorded : nil)
                    records[provider, default: [:]][String(sqlite3_column_int64(stmt, 0))] = ModelTokens(name: model, total: input + output, cached: cached, cacheWrite: write,
                        cost: cost, day: day(String(cString: date)), input: input, output: output)
                }
                dugix.apply(records["Codex"] ?? [:])
                dugixMistral.apply(records["Mistral"] ?? [:])
                if dugix.total > 0 { dugix.note = "dugix · Codex backend · all local spaces" }
                if dugixMistral.total > 0 { dugixMistral.note = "dugix · Mistral backend · all local spaces · not subscription charges" }
            } catch {
                dugix.note = "Partial: \(error.localizedDescription)"
                dugixMistral.note = dugix.note
            }
        }
        }
        var antigravityFailed = index == nil
        for url in antigravityTranscriptFiles() {
            let conversationID = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            do {
                try index?.ingest(url, source: "Antigravity CLI") { row, _ in
                    guard row["input_tokens"] != nil || row["output_tokens"] != nil ||
                          row["cache_read_tokens"] != nil || row["cache_creation_tokens"] != nil else { return nil }
                    if let status = row["status"] as? String, status != "DONE" { return nil }
                    let uncached = number(row, "input_tokens")
                    let cached = number(row, "cache_read_tokens")
                    let write = number(row, "cache_creation_tokens")
                    let output = number(row, "output_tokens")
                    let input = uncached + cached + write
                    let total = input + output
                    guard total > 0 else { return nil }
                    let model = (row["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown model"
                    let step: Int64?
                    if let value = row["step_index"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                       value.doubleValue.isFinite, value.doubleValue >= 0,
                       value.doubleValue < Double(Int64.max),
                       value.doubleValue.rounded(.towardZero) == value.doubleValue {
                        step = value.int64Value
                    } else { step = nil }
                    let key = step.map { "\(conversationID):\($0)" } ?? "\(conversationID):\(row["created_at"] ?? ""):\(total)"
                    return UsageFact(source: "Antigravity CLI", key: key, model: model, day: day(row["created_at"]),
                        total: total, input: input, output: output, cached: cached, cacheWrite: write,
                        longWrite: 0, recordedCost: nil, provider: "Antigravity")
                }
            } catch { antigravityFailed = true }
        }
        var antigravityRecords: [String: ModelTokens] = [:]
        do {
            for fact in try index?.facts(source: "Antigravity CLI") ?? [] {
                antigravityRecords[fact.key] = modelTokens(fact)
            }
        } catch { antigravityFailed = true }
        antigravity.apply(antigravityRecords)
        if antigravityFailed { antigravity.note = "Partial: some session files could not be indexed" }
        else if !antigravityRecords.isEmpty { antigravity.note = "All retained local sessions · includes cache tokens" }
        return (claudeAccounts + [claudeDesktop, pi, codex, open, dugix, antigravity] +
                [piMistral, piOpenCode, dugixMistral].filter { $0.total > 0 || $0.note.hasPrefix("Partial:") }).map { tool in
            var result = tool
            result.pricingStatus = catalog.status
            let currentCatalog = catalog
            func attach(_ model: ModelTokens) -> ModelTokens {
                var item = model
                item.rates = customRates(model: model.name)
                    ?? (result.provider == "Mistral" ? MistralPricing.rates(model: model.name) : nil)
                    ?? currentCatalog.rates(model: model.name) ?? standardRates(model: model.name)
                return item
            }
            result.models = result.models.map(attach)
            result.daily = result.daily.map(attach)
            return result
        }
    }
}
