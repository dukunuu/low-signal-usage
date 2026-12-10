import Foundation
import SQLite3

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct TokenUsageTests {
    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func save(_ path: String, _ rows: [[String: Any]], at root: URL? = nil) throws {
            let url = (root ?? home).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
            try data.write(to: url)
        }
        let pi: [String: Any] = ["type": "message", "id": "a", "timestamp": "2026-01-01T12:00:00Z", "message": ["role": "assistant", "provider": "openai-codex", "model": "gpt-5", "usage": ["input": 100, "output": 20, "cacheRead": 50, "cacheWrite": 0]]]
        try save(".pi/agent/sessions/a.jsonl", [pi, pi, ["type": "message", "message": ["role": "assistant", "provider": "anthropic", "usage": ["input": 999]]]])
        try save(".pi/agent/sessions/fork.jsonl", [pi])
        let claude: [String: Any] = ["requestId": "r", "message": ["role": "assistant", "id": "c", "model": "claude-sonnet-4-20250514", "usage": ["input_tokens": 10, "output_tokens": 20, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 40]]]
        try save(".claude/projects/p/a.jsonl", [claude, claude])
        func count(_ total: Int) -> [String: Any] {
            ["type": "event_msg", "payload": ["type": "token_count", "info": ["total_token_usage": ["total_tokens": total, "input_tokens": total - 20, "output_tokens": 20, "cached_input_tokens": 50, "reasoning_output_tokens": 10]]]]
        }
        try save(".codex/sessions/a.jsonl", [["type": "session_meta", "payload": ["id": "session"]], ["type": "turn_context", "payload": ["model": "gpt-5"]], count(100), count(200), count(200)])
        let open: [String: Any] = ["id": "op", "role": "assistant", "providerID": "openai", "modelID": "gpt-5", "tokens": ["input": 100, "output": 20, "reasoning": 10, "cache": ["read": 50, "write": 0]]]
        try save(".local/share/opencode/storage/message/op.json", [open])
        let client = TokenUsageClient(home: home, livePricing: false)
        let tools = await client.fetch()
        let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })
        assert(byName["Pi"]!.total == 170)
        assert(byName["Pi"]!.cached == 50)
        assert(byName["Pi"]!.input == 150 && byName["Pi"]!.output == 20)
        assert(!byName["Pi"]!.incompleteSplit)
        assert(byName["Pi"]!.models.first!.rates?.input == 1.25)
        assert(abs(byName["Pi"]!.cost - 0.00033125) < 0.00000001)
        assert(byName["Claude Code"]!.total == 170)
        assert(byName["Claude Code"]!.cacheWrite == 40)
        assert(byName["Claude Code"]!.input == 150 && byName["Claude Code"]!.output == 20)
        assert(byName["Codex"]!.total == 200)
        assert(byName["Codex"]!.cached == 50)
        assert(byName["Codex"]!.input == 180 && byName["Codex"]!.output == 20)
        assert(byName["OpenCode"]!.total == 170)
        assert(byName["OpenCode"]!.input == 150 && byName["OpenCode"]!.output == 20)
        let again = await client.fetch()
        assert(again.map(\.total) == tools.map(\.total))
        // SQLite OpenCode storage supersedes legacy files, avoiding migration duplicates.
        let dbPath = home.appendingPathComponent(".local/share/opencode/opencode.db").path
        var db: OpaquePointer?
        assert(sqlite3_open(dbPath, &db) == SQLITE_OK)
        let json = String(data: try JSONSerialization.data(withJSONObject: open), encoding: .utf8)!
        assert(sqlite3_exec(db, "CREATE TABLE message(id TEXT, data TEXT); INSERT INTO message VALUES('op', '\(json)');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let sqliteTools = await client.fetch()
        assert(sqliteTools.first { $0.name == "OpenCode" }!.total == 170)
        // Unknown models stay unpriced; a verified local rate can fill the gap.
        try save(".pi/agent/sessions/new.jsonl", [["type": "message", "id": "new", "timestamp": "2026-01-02", "message": ["role": "assistant", "provider": "openai-codex", "model": "test-model", "usage": ["input": 1_000_000, "output": 0, "cacheRead": 0]]]])
        let unknown = await client.fetch()
        assert(unknown.first { $0.name == "Pi" }!.unpriced)
        let prices = home.appendingPathComponent(".config/low-signal-usage/prices.json")
        try FileManager.default.createDirectory(at: prices.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["test-model": ["input": 2.0, "output": 5.0, "cacheRead": 0.2]]).write(to: prices)
        let priced = await client.fetch()
        assert(!priced.first { $0.name == "Pi" }!.unpriced)
        assert(priced.first { $0.name == "Pi" }!.models.first { $0.name == "test-model" }!.cost == 2)
        assert(priced.first { $0.name == "Pi" }!.models.first { $0.name == "test-model" }!.rates?.source == "Custom rates")
        // Day scopes use local calendar boundaries and exclude undated records.
        let dated = byName["Pi"]!.daily.first!.day!
        assert(byName["Pi"]!.scoped(from: dated, to: Calendar.current.date(byAdding: .day, value: 1, to: dated)!).total == 170)
        assert(byName["Pi"]!.scoped(from: Calendar.current.date(byAdding: .day, value: 1, to: dated)!, to: Calendar.current.date(byAdding: .day, value: 2, to: dated)!).total == 0)
        // Live catalog fixtures: per-token rates, cache pricing, context tiers, exact aliases.
        var catalog = PricingCatalog(home: home)
        let fixture: [String: Any] = ["data": [
            ["id": "openai/test", "pricing": ["prompt": "0.000002", "completion": "0.00001", "input_cache_read": "0.0000002", "overrides": [["min_prompt_tokens": 200, "prompt": "0.000004"]]]],
            ["id": "anthropic/claude-sonnet-4.5", "pricing": ["prompt": "0.000003", "completion": "0.000015", "input_cache_read": "0.0000003"]]
        ]]
        let catalogData = try JSONSerialization.data(withJSONObject: fixture)
        assert(catalog.load(catalogData))
        assert(abs(catalog.cost(model: "test", input: 100, output: 20, cached: 50, write: 0, longWrite: 0)! - 0.00041) < 0.00000001)
        assert(abs(catalog.cost(model: "test", input: 200, output: 0, cached: 0, write: 0, longWrite: 0)! - 0.0008) < 0.00000001)
        assert(catalog.cost(model: "claude-sonnet-4-5-20250929", input: 1, output: 0, cached: 0, write: 0, longWrite: 0) != nil)
        assert(catalog.cost(model: "test-pro", input: 1, output: 0, cached: 0, write: 0, longWrite: 0) == nil)
        let displayed = catalog.rates(model: "test")!
        assert(displayed.input == 2 && displayed.output == 10)
        assert(abs(displayed.cacheRead! - 0.2) < 0.000001)
        assert(displayed.tiers.first!.minimumPrompt == 200 && displayed.tiers.first!.input == 4)
        assert(displayed.cost(input: 200, output: 0, cached: 0, write: 0, longWrite: 0) == catalog.cost(model: "test", input: 200, output: 0, cached: 0, write: 0, longWrite: 0))
        // Dugix: exclude other backends and do not count cached input twice.
        let dugixPath = home.appendingPathComponent("Library/Application Support/dugix/dugix.db")
        try FileManager.default.createDirectory(at: dugixPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        assert(sqlite3_open(dugixPath.path, &db) == SQLITE_OK)
        assert(sqlite3_exec(db, "CREATE TABLE usage_log(id INTEGER, created_at TEXT, backend TEXT, model TEXT, prompt_tokens INTEGER, completion_tokens INTEGER, cache_read_tokens INTEGER, cache_creation_tokens INTEGER, cost REAL); INSERT INTO usage_log VALUES(1, '2026-01-01T12:00:00.123456789+00:00', 'Codex', 'gpt-5', 100, 20, 50, 0, NULL); INSERT INTO usage_log VALUES(2, '2026-01-01T12:00:00Z', 'OpenRouter', 'gpt-5', 900, 20, 0, 0, NULL);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let withDugix = await client.fetch()
        let dugix = withDugix.first { $0.name == "dugix" }!
        assert(dugix.total == 120 && dugix.cached == 50 && dugix.daily.first!.day != nil)
        assert(dugix.input == 100 && dugix.output == 20)
        // The XDG fallback uses the renamed directory and refreshes on WAL writes.
        let xdgPath = home.appendingPathComponent(".local/share/dugix/dugix.db")
        try FileManager.default.createDirectory(at: xdgPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: dugixPath, to: xdgPath)
        let withXDG = await client.fetch()
        assert(withXDG.first { $0.name == "dugix" }?.total == 120)
        assert(sqlite3_open(xdgPath.path, &db) == SQLITE_OK)
        assert(sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil) == SQLITE_OK)
        _ = await client.fetch()
        assert(sqlite3_exec(db, "INSERT INTO usage_log VALUES(3, '2026-01-01T12:00:00Z', 'Codex', 'gpt-5', 40, 10, 20, 0, NULL);", nil, nil, nil) == SQLITE_OK)
        let updatedDugix = await client.fetch()
        assert(updatedDugix.first { $0.name == "dugix" }?.total == 170)
        sqlite3_close(db)
        let scoped = byName["Pi"]!.scoped(from: dated, to: Calendar.current.date(byAdding: .day, value: 1, to: dated)!)
        assert(scoped.input == 150 && scoped.output == 20 && scoped.models.first!.rates != nil)
        var unknownSplit = ToolTokens(name: "Codex", provider: "Codex")
        unknownSplit.apply(["db": ModelTokens(name: "Unknown model", total: 42)])
        assert(unknownSplit.incompleteSplit && unknownSplit.models.first!.input == nil)

        // Persisted cursors: complete lines only, deduped snapshots, cumulative Codex deltas,
        // restart, replacement, and retained history after source deletion.
        let deltaHome = home.appendingPathComponent("incremental")
        let piPath = ".pi/agent/sessions/delta.jsonl"
        let codexPath = ".codex/sessions/delta.jsonl"
        try save(piPath, [pi], at: deltaHome)
        try save(codexPath, [["type": "session_meta", "payload": ["id": "delta-session"]],
                              ["type": "turn_context", "payload": ["model": "gpt-5"]], count(100), count(200)], at: deltaHome)
        func append(_ path: String, _ data: Data) throws {
            let handle = try FileHandle(forWritingTo: deltaHome.appendingPathComponent(path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }
        func jsonLine(_ value: [String: Any]) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: value)
            data.append(10)
            return data
        }
        var deltaClient: TokenUsageClient? = TokenUsageClient(home: deltaHome, livePricing: false)
        func check(_ client: TokenUsageClient, _ name: String, _ expected: Int64) async {
            let actual = await client.fetch().first { $0.name == name }!.total
            assert(actual == expected, "\(name): expected \(expected), got \(actual)")
        }
        await check(deltaClient!, "Pi", 170)
        await check(deltaClient!, "Codex", 200)
        await check(deltaClient!, "Pi", 170) // unchanged files
        let extra: [String: Any] = ["type": "message", "id": "extra", "timestamp": "2026-01-02T12:00:00Z",
            "message": ["role": "assistant", "provider": "openai-codex", "model": "gpt-5", "usage": ["input": 50, "output": 0, "cacheRead": 0]]]
        var partial = try JSONSerialization.data(withJSONObject: extra)
        try append(piPath, partial)
        await check(deltaClient!, "Pi", 170)
        try append(piPath, Data([10]))
        await check(deltaClient!, "Pi", 220)
        partial = try jsonLine(["type": "message", "id": "a", "timestamp": "2026-01-01T12:00:00Z",
            "message": ["role": "assistant", "provider": "openai-codex", "model": "gpt-5", "usage": ["input": 150, "output": 20, "cacheRead": 50, "cacheWrite": 0]]])
        try append(piPath, partial) // a newer streaming snapshot replaces 170, not adds 220
        try append(codexPath, try jsonLine(count(250)))
        await check(deltaClient!, "Pi", 270)
        await check(deltaClient!, "Codex", 250)
        let diagnostic = TokenUsageClient(home: deltaHome, livePricing: false, temporaryIndexOnLock: true)
        await check(diagnostic, "Pi", 270) // concurrent CLI falls back to an in-memory index
        deltaClient = nil
        let reopened = TokenUsageClient(home: deltaHome, livePricing: false)
        let persisted = await reopened.fetch()
        assert(persisted.first { $0.name == "Pi" }!.total == 270)
        assert(persisted.first { $0.name == "Codex" }!.total == 250)
        try append(codexPath, try jsonLine(count(300)))
        await check(reopened, "Codex", 300)
        try save(piPath, [extra], at: deltaHome) // replaced file discards its old contribution
        await check(reopened, "Pi", 50)
        try FileManager.default.removeItem(at: deltaHome.appendingPathComponent(piPath))
        await check(reopened, "Pi", 50) // deleting a session retains its indexed contribution
        try save(".pi/agent/sessions/copy.jsonl", [pi, pi], at: deltaHome)
        await check(reopened, "Pi", 220) // copies still count once, and retained history remains
        try FileManager.default.removeItem(at: deltaHome.appendingPathComponent(".pi/agent/sessions/copy.jsonl"))
        await check(reopened, "Pi", 220) // deleting the last source file does not erase history

        // Claude Code prunes old session files. Indexed history must survive pruning,
        // while a new file at the same path still replaces that path's old facts.
        let retentionHome = home.appendingPathComponent("retention")
        let claudePath = ".claude/projects/p/old.jsonl"
        try save(claudePath, [claude], at: retentionHome)
        var retentionClient: TokenUsageClient? = TokenUsageClient(home: retentionHome, livePricing: false)
        let beforePrune = await retentionClient!.fetch()
        assert(beforePrune.first { $0.name == "Claude Code" }!.total == 170)
        try FileManager.default.removeItem(at: retentionHome.appendingPathComponent(claudePath))
        let afterPrune = await retentionClient!.fetch()
        assert(afterPrune.first { $0.name == "Claude Code" }!.total == 170)
        retentionClient = nil
        let reopenedRetention = TokenUsageClient(home: retentionHome, livePricing: false)
        let afterRestart = await reopenedRetention.fetch()
        assert(afterRestart.first { $0.name == "Claude Code" }!.total == 170)
        let replacement: [String: Any] = ["requestId": "r2", "message": ["role": "assistant", "id": "c2", "model": "claude-sonnet-4-20250514", "usage": ["input_tokens": 5, "output_tokens": 5]]]
        try save(claudePath, [replacement], at: retentionHome)
        let reusedPath = await reopenedRetention.fetch()
        assert(reusedPath.first { $0.name == "Claude Code" }!.total == 10)

        let probeHome = home.appendingPathComponent("cursor-test")
        let probePath = ".pi/agent/sessions/probe.jsonl"
        try save(probePath, [pi], at: probeHome)
        let index = try UsageIndex(home: probeHome)
        var parsed = 0
        func parse(_ row: [String: Any], _ state: inout UsageParseState) -> UsageFact? { parsed += 1; return nil }
        let probeURL = probeHome.appendingPathComponent(probePath)
        let imported = try index.ingest(probeURL, source: "Pi", parse: parse)
        assert(imported && parsed == 1)
        let unchanged = try index.ingest(probeURL, source: "Pi", parse: parse)
        assert(!unchanged)
        assert(parsed == 1) // an unchanged refresh never reparses the line
        var rewritten = pi
        rewritten["padding"] = String(repeating: "x", count: 500)
        let handle = try FileHandle(forWritingTo: probeURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: jsonLine(rewritten))
        try handle.close()
        let reimported = try index.ingest(probeURL, source: "Pi", parse: parse)
        assert(reimported && parsed == 2) // same inode, larger file, but old cursor bytes changed
        print("Token usage tests passed")
    }
}
