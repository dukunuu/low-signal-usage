import Foundation
import SQLite3

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct PricingCoverageTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func save(_ path: String, _ row: [String: Any]) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try JSONSerialization.data(withJSONObject: row)
            data.append(10)
            try data.write(to: url)
        }
        try save(".claude/projects/p/fable.jsonl", ["requestId": "fable", "timestamp": "2026-11-14T12:00:00Z", "message": [
            "role": "assistant", "id": "fable", "model": "claude-fable-5-2", "usage": [
                "input_tokens": 500000, "output_tokens": 1000000, "cache_read_input_tokens": 500000,
                "cache_creation_input_tokens": 100000, "cache_creation": ["ephemeral_1h_input_tokens": 40000]]]])
        try save(".pi/agent/sessions/reserve.jsonl", ["type": "message", "id": "reserve", "timestamp": "2026-11-14T12:00:00Z", "message": [
            "role": "assistant", "provider": "openai-codex", "model": "gpt-reserve", "usage": [
                "input": 500000, "output": 1000000, "cacheRead": 500000, "cacheWrite": 0, "cost": ["total": 0]]]])
        let path = home.appendingPathComponent("Library/Application Support/dugix/dugix.db")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(path.path, &db) == SQLITE_OK else { throw UsageError.message("Create pricing fixture") }
        let status = sqlite3_exec(db, """
            CREATE TABLE usage_log(id INTEGER, created_at TEXT, backend TEXT, model TEXT,
                prompt_tokens INTEGER, completion_tokens INTEGER, cache_read_tokens INTEGER,
                cache_creation_tokens INTEGER, cost REAL);
            INSERT INTO usage_log VALUES(1, '2026-11-14T12:00:00Z', 'Mistral', 'mistral-large-latest', 1000000, 1000000, 500000, 0, NULL);
            """, nil, nil, nil)
        sqlite3_close(db)
        guard status == SQLITE_OK else { throw UsageError.message("Populate pricing fixture") }

        var offlineClient: TokenUsageClient? = TokenUsageClient(home: home, livePricing: false)
        let tools = await offlineClient!.fetch()
        offlineClient = nil // Release the index before opening the cached-catalog scenario.
        // Offline estimates must use verified rates, including mixed cache-write durations.
        for (app, provider, name, cost) in [("Claude Code", "Claude", "claude-fable-5-2", 45.34),
                                            ("dugix", "Mistral", "mistral-large-latest", 2.485)] {
            let tool = tools.first { $0.name == app && $0.provider == provider }!
            let model = tool.models.first { $0.name == name }!
            expect(model.rates != nil && model.cost != nil && !tool.unpriced,
                   "\(app) / \(name) must expose rates and a complete calculated cost")
            expect(abs(model.cost! - cost) < 0.00000001, "\(name) uses fresh, cached, output and cache-write rates")
            let day = model.day!
            let scoped = tool.scoped(from: day, to: Calendar.current.date(byAdding: .day, value: 1, to: day)!)
            expect(abs(scoped.cost - cost) < 0.00000001 && !scoped.unpriced, "Date-scoped \(name) retains calculated costs")
        }
        let reserve = tools.first { $0.name == "Pi" && $0.provider == "Codex" }!.models.first!
        expect(reserve.rates == nil && reserve.cost == nil, "Unpublished gpt-reserve rates and recorded zero costs must not be treated as free")

        // Pin the real catalog shape: Fable uses dots while Claude sessions use dashes.
        let fixture: [String: Any] = ["data": [["id": "anthropic/claude-fable-5.2", "pricing": [
            "prompt": "0.000008", "completion": "0.00004", "input_cache_read": "0.0000002",
            "input_cache_write": "0.00001", "input_cache_write_1h": "0.000016"]]]]
        let data = try JSONSerialization.data(withJSONObject: fixture)
        var catalog = PricingCatalog(home: home)
        expect(catalog.load(data), "Load Fable catalog fixture")
        for alias in ["claude-fable-5-2", "claude-fable-5.2", "anthropic/claude-fable-5-2",
                      "anthropic/claude-fable-5.2", "claude-fable-5-2-20261110"] {
            let rate = catalog.rates(model: alias)
            expect(rate?.source == "OpenRouter" && rate?.input == 8 && rate?.output == 40,
                   "Normalize \(alias) to its exact Fable catalog entry")
            expect(abs((rate?.cacheRead ?? 0) - 0.2) < 0.00000001 && rate?.cacheWrite == 10 && rate?.cacheWrite1h == 16,
                   "Fable uses its published cache discounts, not a generic cache multiplier")
        }
        for unknown in ["claude-fable-5-2-pro", "claude-fable-5-2:batch", "claude-fable-5-20", "gpt-reserve",
                        "mistral-large-latest:batch", "mistral-large-latest-pro"] {
            expect(catalog.rates(model: unknown) == nil && MistralPricing.rates(model: unknown) == nil,
                   "Never fuzzy-match a different model or tier: \(unknown)")
        }
        let cache = home.appendingPathComponent(".cache/low-signal-usage/openrouter.json")
        try data.write(to: cache)
        let cachedClient = TokenUsageClient(home: home, livePricing: false)
        let cached = await cachedClient.fetch()
        let fable = cached.first { $0.name == "Claude Code" }!.models.first!
        expect(fable.rates?.source == "OpenRouter" && abs(fable.cost! - 45.34) < 0.00000001,
               "Cached catalog rates price actual Claude requests and their Activity details")

        // Custom rates can price unpublished models, and still override both new built-ins.
        try save(".config/low-signal-usage/prices.json", [
            "gpt-reserve": ["input": 2.0, "output": 10.0, "cacheRead": 0.2],
            "claude-fable-5-2": ["input": 2.0, "output": 4.0, "cacheRead": 0.5, "cacheWrite": 3.0, "cacheWrite1h": 5.0],
            "mistral-large-latest": ["input": 2.0, "output": 4.0, "cacheRead": 0.5]])
        let custom = await cachedClient.fetch()
        for (app, provider, cost) in [("Pi", "Codex", 11.1), ("Claude Code", "Claude", 5.63), ("dugix", "Mistral", 5.25)] {
            let tool = custom.first { $0.name == app && $0.provider == provider }!
            expect(!tool.models.isEmpty, "Custom \(app) fixture has models: \(tool.note)")
            let model = tool.models.first!
            expect(model.rates?.source == "Custom rates" && model.cost != nil && abs(model.cost! - cost) < 0.00000001,
                   "Custom \(app) rates take precedence")
        }
        print("Pricing coverage tests passed")
    }
}
