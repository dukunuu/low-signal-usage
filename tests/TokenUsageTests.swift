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
        func save(_ path: String, _ rows: [[String: Any]]) throws {
            let url = home.appendingPathComponent(path)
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
        // Nexus: exclude other backends and do not count cached input twice.
        let nexusPath = home.appendingPathComponent("Library/Application Support/nexus-chat/nexus.db")
        try FileManager.default.createDirectory(at: nexusPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        assert(sqlite3_open(nexusPath.path, &db) == SQLITE_OK)
        assert(sqlite3_exec(db, "CREATE TABLE usage_log(id INTEGER, created_at TEXT, backend TEXT, model TEXT, prompt_tokens INTEGER, completion_tokens INTEGER, cache_read_tokens INTEGER, cache_creation_tokens INTEGER, cost REAL); INSERT INTO usage_log VALUES(1, '2026-01-01T12:00:00.123456789+00:00', 'Codex', 'gpt-5', 100, 20, 50, 0, NULL); INSERT INTO usage_log VALUES(2, '2026-01-01T12:00:00Z', 'OpenRouter', 'gpt-5', 900, 20, 0, 0, NULL);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let withNexus = await client.fetch()
        let nexus = withNexus.first { $0.name == "Nexus Chat" }!
        assert(nexus.total == 120 && nexus.cached == 50 && nexus.daily.first!.day != nil)
        assert(nexus.input == 100 && nexus.output == 20)
        let scoped = byName["Pi"]!.scoped(from: dated, to: Calendar.current.date(byAdding: .day, value: 1, to: dated)!)
        assert(scoped.input == 150 && scoped.output == 20 && scoped.models.first!.rates != nil)
        var unknownSplit = ToolTokens(name: "Codex", provider: "Codex")
        unknownSplit.apply(["db": ModelTokens(name: "Unknown model", total: 42)])
        assert(unknownSplit.incompleteSplit && unknownSplit.models.first!.input == nil)
        print("Token usage tests passed")
    }
}
