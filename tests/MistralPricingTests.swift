import Foundation
import SQLite3

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct MistralPricingTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let path = home.appendingPathComponent("Library/Application Support/dugix/dugix.db")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        expect(sqlite3_open(path.path, &db) == SQLITE_OK, "Create Dugix pricing fixture")
        expect(sqlite3_exec(db, """
            CREATE TABLE usage_log(id INTEGER, created_at TEXT, backend TEXT, model TEXT,
                prompt_tokens INTEGER, completion_tokens INTEGER, cache_read_tokens INTEGER,
                cache_creation_tokens INTEGER, cost REAL);
            INSERT INTO usage_log VALUES(1, '2026-11-09T12:00:00Z', 'Mistral', 'mistral-large-4', 1000000, 1000000, 500000, 0, NULL);
            INSERT INTO usage_log VALUES(2, '2026-11-09T12:00:00Z', 'Mistral', 'deepseek-v4-1-flash-1017', 1000000, 1000000, 500000, 0, NULL);
            INSERT INTO usage_log VALUES(3, '2026-11-09T12:00:00Z', 'Mistral', 'glm-5-2', 1000000, 1000000, 500000, 0, NULL);
            INSERT INTO usage_log VALUES(4, '2026-11-09T12:00:00Z', 'Mistral', 'mistral-vibe-cli-latest', 1000000, 1000000, 500000, 0, NULL);
            INSERT INTO usage_log VALUES(5, '2026-11-09T12:00:00Z', 'Mistral', 'mistral-vibe-cli-fast', 1000000, 1000000, 500000, 0, NULL);
            INSERT INTO usage_log VALUES(6, '2026-11-09T12:00:00Z', 'Mistral', 'zai-glm-5-3', 1000000, 1000000, 500000, 0, NULL);
            INSERT INTO usage_log VALUES(7, '2026-11-09T12:00:00Z', 'Mistral', 'zai-glm-5-3-flash', 1000000, 1000000, 500000, 0, NULL);
            """, nil, nil, nil) == SQLITE_OK, "Populate Dugix pricing fixture")
        sqlite3_close(db)
        let client = TokenUsageClient(home: home, livePricing: false)
        let tools = await client.fetch()
        let dugix = tools.first { $0.name == "dugix" && $0.provider == "Mistral" }!
        // Worked examples: 0.5M fresh + 0.5M cached + 1M output, in USD.
        let expected: [String: Double] = ["mistral-large-4": 2.485, "deepseek-v4-1-flash-1017": 1.3535,
            "glm-5-2": 5.17, "mistral-vibe-cli-latest": 8.325, "mistral-vibe-cli-fast": 0.4,
            "zai-glm-5-3": 5.17, "zai-glm-5-3-flash": 0.59]
        for model in dugix.models {
            expect(model.cost != nil, "Dugix \(model.name) must have a calculated API-equivalent value without a recorded cost")
            expect(abs(model.cost! - expected[model.name]!) < 0.00000001, "\(model.name) uses verified Mistral-hosted rates and inclusive cache accounting")
            expect(model.rates != nil && !model.incompletePrice, "\(model.name) exposes the same rates in Activity")
        }
        expect(dugix.models.count == 7 && !dugix.unpriced, "All seven current Dugix Mistral model names are covered")
        expect(abs(dugix.cost - 23.4935) < 0.00000001, "Dugix aggregates calculated request costs")
        let day = Calendar.current.startOfDay(for: ISO8601DateFormatter().date(from: "2026-11-09T12:00:00Z")!)
        let scoped = dugix.scoped(from: day, to: Calendar.current.date(byAdding: .day, value: 1, to: day)!)
        expect(abs(scoped.cost - 23.4935) < 0.00000001 && !scoped.unpriced, "Activity date scopes retain calculated costs")
        func scenario(_ name: String) throws -> URL {
            let root = home.appendingPathComponent(name)
            let destination = root.appendingPathComponent("Library/Application Support/dugix/dugix.db")
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: path, to: destination)
            return root
        }
        func saveJSON(_ object: Any, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: url)
        }
        let conflictingHome = try scenario("conflicting-catalog")
        try saveJSON(["data": [["id": "mistralai/mistral-large-4", "pricing": [
            "prompt": "0.000099", "completion": "0.000099", "input_cache_read": "0.000099"]]]],
            to: conflictingHome.appendingPathComponent(".cache/low-signal-usage/openrouter.json"))
        let piFile = conflictingHome.appendingPathComponent(".pi/agent/sessions/mistral.jsonl")
        try saveJSON(["type": "message", "id": "pi", "timestamp": "2026-11-09T12:00:00Z", "message": [
            "role": "assistant", "provider": "mistral", "model": "mistral-large-4", "usage": [
                "input": 500000, "output": 1000000, "cacheRead": 500000, "cacheWrite": 0, "cost": ["total": 999]]]], to: piFile)
        let handle = try FileHandle(forWritingTo: piFile)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([10])); try handle.close()
        let conflicting = await TokenUsageClient(home: conflictingHome, livePricing: false).fetch()
        let directDugix = conflicting.first { $0.name == "dugix" && $0.provider == "Mistral" }!
        let directPi = conflicting.first { $0.name == "Pi" && $0.provider == "Mistral" }!
        expect(abs(directDugix.cost - 23.4935) < 0.00000001, "Mistral-hosted usage must not use conflicting OpenRouter prices")
        expect(abs(directPi.cost - 2.485) < 0.00000001, "Pi exclusive counters and Dugix inclusive counters yield the same Mistral estimate")
        expect(directPi.models.first?.rates?.source == "Mistral published rates", "Activity shows the actual pricing source")
        expect(directDugix.models.first { $0.name == "mistral-vibe-cli-fast" }?.rates?.source == "Vibe CLI v3.1.0 estimate", "Vibe values are explicitly CLI estimates")

        let customHome = try scenario("custom-prices")
        try saveJSON(["mistral-large-4": ["input": 2, "output": 4, "cacheRead": 0.5]],
                     to: customHome.appendingPathComponent(".config/low-signal-usage/prices.json"))
        let overridden = await TokenUsageClient(home: customHome, livePricing: false).fetch()
        let customDugix = overridden.first { $0.name == "dugix" && $0.provider == "Mistral" }!
        let large = customDugix.models.first { $0.name == "mistral-large-4" }!
        expect(abs(large.cost! - 5.25) < 0.00000001 && large.rates?.source == "Custom rates", "Explicit custom rates still take precedence")
        expect(MistralPricing.rates(model: "mistral-large-4-0")?.input == 0.7, "Published Large 4 API alias is supported")
        expect(MistralPricing.rates(model: "zai-glm-5-2")?.output == 4.4, "Published GLM API alias is supported")
        for alias in ["glm-5-3", "zai-glm-5-3", "zai-glm-5", "zai-glm-latest"] {
            expect(MistralPricing.rates(model: alias)?.output == 4.4, "Published GLM 5.3 alias \(alias) is supported")
        }
        for alias in ["glm-5-3-flash", "zai-glm-5-3-flash"] {
            let rate = MistralPricing.rates(model: alias)
            expect(rate?.input == 0.15 && rate?.output == 0.5 && rate?.cacheRead == 0.03,
                   "Published GLM 5.3 Flash alias \(alias) is supported")
        }
        for unknown in ["mistral-large-4:batch", "deepseek-v4-1-flash-1017:batch", "zai-glm-5-3-flash:batch", "zai-glm-5-3-pro", "mistral-vibe-cli-latest-pro"] {
            expect(MistralPricing.rates(model: unknown) == nil, "Do not guess prices for \(unknown)")
        }
        expect(MistralPricing.rates(model: "mistral-large-4")?.cost(input: 100, output: 10, cached: 0, write: 1, longWrite: 0) == nil,
               "Unpublished cache-write prices remain unavailable")
        expect(sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, "Reopen source database read-only")
        var statement: OpaquePointer?
        expect(sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM usage_log WHERE cost IS NOT NULL", -1, &statement, nil) == SQLITE_OK, "Inspect original recorded costs")
        expect(sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int64(statement, 0) == 0, "Estimation must not write into dugix's database")
        sqlite3_finalize(statement); sqlite3_close(db)
        print("Mistral pricing tests passed")
    }
}
