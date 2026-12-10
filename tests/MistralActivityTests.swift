import Foundation
import SQLite3

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct MistralActivityTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: home) }
        let dugixPath = home.appendingPathComponent("Library/Application Support/dugix/dugix.db")
        try FileManager.default.createDirectory(at: dugixPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        expect(sqlite3_open(dugixPath.path, &db) == SQLITE_OK, "Create Dugix fixture")
        expect(sqlite3_exec(db, """
            CREATE TABLE usage_log(id INTEGER, created_at TEXT, backend TEXT, model TEXT,
                prompt_tokens INTEGER, completion_tokens INTEGER, cache_read_tokens INTEGER,
                cache_creation_tokens INTEGER, cost REAL);
            INSERT INTO usage_log VALUES(1, '2026-01-01T12:00:00Z', 'Codex', 'gpt-5', 100, 20, 50, 0, NULL);
            INSERT INTO usage_log VALUES(2, '2026-01-01T12:00:00Z', 'Mistral', 'mistral-fixture', 100, 20, 50, 10, 0.125);
            INSERT INTO usage_log VALUES(3, '2026-01-02T12:00:00Z', 'mIsTrAl', 'deepseek-fixture', 30, 5, 10, 0, 0.05);
            INSERT INTO usage_log VALUES(4, '2026-01-01T12:00:00Z', 'OpenRouter', 'mistral-fixture', 9999, 20, 0, 0, NULL);
            INSERT INTO usage_log VALUES(5, '2026-01-01T12:00:00Z', 'OpenAi', 'mistral-fixture', 9999, 20, 0, 0, NULL);
            """, nil, nil, nil) == SQLITE_OK, "Populate Dugix fixture")
        sqlite3_close(db)
        let client = TokenUsageClient(home: home, livePricing: false)
        let tools = await client.fetch()
        let dugix = tools.first { $0.name == "dugix" && $0.provider == "Mistral" }
        expect(dugix != nil, "Dugix Mistral activity must be imported separately from Codex")
        expect(dugix?.total == 155 && dugix?.input == 130 && dugix?.output == 25, "Dugix prompt totals already include cache")
        expect(dugix?.cached == 60 && dugix?.cacheWrite == 10, "Dugix preserves cache breakdown")
        expect(abs(dugix!.cost - 0.175) < 0.00000001, "Preserve positive recorded costs for unpriced models")
        expect(tools.first { $0.name == "dugix" && $0.provider == "Codex" }?.total == 120, "Mistral must not inflate Codex")
        let day = localDay("2026-01-01T12:00:00Z")
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        expect(dugix!.scoped(from: day, to: next).total == 120, "Mistral supports the Activity day/week scope")
        let unchanged = await client.fetch()
        expect(unchanged.first { $0.name == "dugix" && $0.provider == "Mistral" }?.total == 155, "Unchanged refresh preserves Mistral activity")
        // Pi counters are exclusive of cache, unlike Dugix. Identical response IDs
        // across providers must not deduplicate one provider into the other.
        func save(_ path: String, _ rows: [[String: Any]], at root: URL? = nil) throws {
            let url = (root ?? home).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for row in rows { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
            try data.write(to: url)
        }
        let mistral: [String: Any] = ["type": "message", "id": "m", "timestamp": "2026-01-01T12:00:00Z",
            "message": ["role": "assistant", "provider": "mistral", "model": "mistral-fixture", "responseId": "shared",
                        "usage": ["input": 100, "output": 20, "cacheRead": 50, "cacheWrite": 10, "cost": ["total": 0.04]]]]
        let codex: [String: Any] = ["type": "message", "id": "c", "timestamp": "2026-01-01T12:00:00Z",
            "message": ["role": "assistant", "provider": "openai-codex", "model": "gpt-5", "responseId": "shared",
                        "usage": ["input": 100, "output": 20, "cacheRead": 50, "cacheWrite": 0]]]
        // OpenCode Zen ("opencode") and Go ("opencode-go") both authenticate with
        // OPENCODE_API_KEY in Pi and are reported together as OpenCode.
        let openCodeGo: [String: Any] = ["type": "message", "id": "og", "timestamp": "2026-01-01T12:00:00Z",
            "message": ["role": "assistant", "provider": "opencode-go", "model": "opencode-fixture", "responseId": "shared",
                        "usage": ["input": 300, "output": 40, "cacheRead": 60, "cacheWrite": 0, "cost": ["total": 0.01]]]]
        let openCodeZenSwitch: [String: Any] = ["type": "model_change", "id": "mc", "timestamp": "2026-01-01T12:00:00Z",
            "provider": "opencode", "modelId": "opencode-zen-fixture"]
        let openCodeZen: [String: Any] = ["type": "message", "id": "oz", "timestamp": "2026-01-01T12:00:00Z",
            "message": ["role": "assistant", "responseId": "zen",
                        "usage": ["input": 10, "output": 5, "cacheRead": 0, "cacheWrite": 0, "cost": ["total": 0.002]]]]
        let piPath = ".pi/agent/sessions/mixed.jsonl"
        try save(piPath, [mistral, mistral, codex, openCodeGo, openCodeGo, ["type": "message", "id": "other", "message": [
            "role": "assistant", "provider": "openrouter", "model": "mistral-fixture", "usage": ["input": 9999, "output": 10]]],
            openCodeZenSwitch, openCodeZen])
        try save(".pi/agent/sessions/copy.jsonl", [mistral])
        let withPi = await client.fetch()
        let pi = withPi.first { $0.name == "Pi" && $0.provider == "Mistral" }
        expect(pi != nil, "Pi Mistral activity must be imported separately from Codex")
        expect(pi?.total == 180 && pi?.input == 160 && pi?.output == 20, "Pi adds cache once to its exclusive input count")
        expect(pi?.cached == 50 && pi?.cacheWrite == 10, "Pi preserves cache breakdown")
        expect(abs(pi!.cost - 0.04) < 0.00000001, "Pi preserves positive recorded costs")
        expect(withPi.first { $0.name == "Pi" && $0.provider == "Codex" }?.total == 170, "Response IDs are deduplicated per provider")
        let piOpenCode = withPi.first { $0.name == "Pi" && $0.provider == "OpenCode" }
        expect(piOpenCode?.total == 415 && piOpenCode?.input == 370 && piOpenCode?.output == 45, "Pi imports OpenCode Zen and Go activity, deduplicated per provider")
        expect(piOpenCode?.cached == 60, "Pi OpenCode preserves cache breakdown")
        expect(Set(piOpenCode?.models.map(\.name) ?? []) == ["opencode-fixture", "opencode-zen-fixture"], "OpenCode Zen inherits its model and provider from model_change")
        expect(abs(piOpenCode!.cost - 0.012) < 0.00000001, "Pi OpenCode preserves positive recorded costs")
        expect(Set(withPi.map(\.id)).count == withPi.count, "App/provider rows have unique SwiftUI identities")
        expect(withPi.first { $0.name == "dugix" && $0.provider == "Mistral" }?.total == 155, "Pi updates preserve cached Dugix Mistral activity")
        expect(pi!.scoped(from: day, to: next).total == 180, "Pi Mistral supports Activity date scopes")
        // Simulate the installed Codex-only parser having already advanced past
        // Mistral rows. Upgrading must backfill unchanged files, not just new lines.
        let upgradeHome = home.appendingPathComponent("upgrade")
        try save(piPath, [mistral, codex, openCodeGo], at: upgradeHome)
        let upgradeURL = FileManager.default.enumerator(at: upgradeHome.appendingPathComponent(".pi/agent/sessions"),
            includingPropertiesForKeys: nil)!.allObjects.compactMap { $0 as? URL }.first!
        do {
            let oldIndex = try UsageIndex(home: upgradeHome)
            try oldIndex.ingest(upgradeURL, source: "Pi") { row, _ in
                guard let message = row["message"] as? [String: Any], message["provider"] as? String == "openai-codex" else { return nil }
                return UsageFact(source: "Pi", key: "shared", model: "gpt-5", day: day, total: 170,
                                 input: 150, output: 20, cached: 50, cacheWrite: 0, longWrite: 0, recordedCost: nil)
            }
            let oldFacts = try oldIndex.facts(source: "Pi")
            expect(oldFacts.count == 1 && oldFacts[0].provider.isEmpty, "Upgrade fixture contains only legacy Codex facts")
            let unchanged = try oldIndex.ingest(upgradeURL, source: "Pi") { _, _ in
                expect(false, "Legacy file must already be indexed"); return nil
            }
            expect(!unchanged, "Legacy fixture has a completed cursor")
        }
        do {
            let reopenedIndex = try UsageIndex(home: upgradeHome)
            let legacyFacts = try reopenedIndex.facts(source: "Pi")
            expect(legacyFacts.count == 1 && legacyFacts[0].provider.isEmpty, "Legacy counters persist across index reopen")
        }
        var upgradedClient: TokenUsageClient? = TokenUsageClient(home: upgradeHome, livePricing: false)
        let backfilled = await upgradedClient!.fetch()
        expect(backfilled.first { $0.name == "Pi" && $0.provider == "Mistral" }?.total == 180, "Upgrade backfills Mistral activity from previously indexed, unchanged Pi files")
        expect(backfilled.first { $0.name == "Pi" && $0.provider == "Codex" }?.total == 170, "Backfill must replace old facts without doubling Codex")
        expect(backfilled.first { $0.name == "Pi" && $0.provider == "OpenCode" }?.total == 400, "Upgrade backfills OpenCode activity from previously indexed Pi files")
        upgradedClient = nil
        let restarted = TokenUsageClient(home: upgradeHome, livePricing: false)
        let persisted = await restarted.fetch()
        expect(persisted.first { $0.name == "Pi" && $0.provider == "Mistral" }?.total == 180, "Mistral index survives restart")
        var catalog = PricingCatalog(home: home)
        let catalogFixture: [String: Any] = ["data": [
            ["id": "mistralai/mistral-fixture", "pricing": ["prompt": "0.000002", "completion": "0.000005", "input_cache_read": "0.0000002"]],
            ["id": "mistralai/devstral-fixture", "pricing": ["prompt": "0.000001", "completion": "0.000002"]]
        ]]
        expect(catalog.load(try JSONSerialization.data(withJSONObject: catalogFixture)), "Load Mistral catalog fixtures")
        expect(catalog.rates(model: "mistral-fixture")?.input == 2, "Unprefixed Mistral models resolve to the mistralai catalog vendor")
        expect(catalog.rates(model: "devstral-fixture")?.output == 2, "Devstral resolves to the Mistral vendor too")
        expect(catalog.rates(model: "mistralai/mistral-fixture")?.output == 5, "Explicit vendor IDs remain supported")
        expect(catalog.rates(model: "mistral-vibe-cli-latest") == nil, "Do not guess a price for unlisted subscription aliases")
        // Incremental Mistral snapshots, summaries, provider switches and deletion.
        let handle = try FileHandle(forWritingTo: home.appendingPathComponent(piPath))
        try handle.seekToEnd()
        func append(_ row: [String: Any], newline: Bool = true) throws {
            var data = try JSONSerialization.data(withJSONObject: row)
            if newline { data.append(10) }
            try handle.write(contentsOf: data)
        }
        var larger = mistral
        var largerMessage = larger["message"] as! [String: Any]
        largerMessage["usage"] = ["input": 200, "output": 20, "cacheRead": 50, "cacheWrite": 10, "cost": ["total": 0.08]]
        larger["message"] = largerMessage
        try append(larger, newline: false)
        let incomplete = await client.fetch()
        expect(incomplete.first { $0.name == "Pi" && $0.provider == "Mistral" }?.total == 180, "Incomplete Mistral lines are retried, not counted early")
        try handle.write(contentsOf: Data([10]))
        try append(["type": "model_change", "provider": "mistral", "modelId": "mistral-fixture"])
        try append(["type": "compaction", "id": "summary", "timestamp": "2026-01-01T13:00:00Z",
                    "usage": ["input": 5, "output": 1, "cacheRead": 2, "cacheWrite": 0, "cost": ["total": 0]]])
        try append(["type": "branch_summary", "id": "branch", "timestamp": "2026-01-01T13:01:00Z",
                    "usage": ["input": 2, "output": 1, "cacheRead": 0, "cacheWrite": 0]])
        try append(["type": "model_change", "provider": "openrouter", "modelId": "mistral-fixture"])
        try append(["type": "compaction", "id": "other-summary", "usage": ["input": 9999, "output": 10]])
        try handle.close()
        let incremented = await client.fetch()
        let incrementalPi = incremented.first { $0.name == "Pi" && $0.provider == "Mistral" }!
        expect(incrementalPi.total == 291 && incrementalPi.input == 269 && incrementalPi.output == 22, "Updated snapshots replace old counts and attributed summaries are included")
        expect(incrementalPi.cached == 52 && incrementalPi.cacheWrite == 10, "Summary cache tokens are not added twice")
        expect(incrementalPi.unpriced, "Zero/missing summary costs stay explicitly unpriced")
        expect(incremented.first { $0.name == "Pi" && $0.provider == "Codex" }?.total == 170, "Mistral appends do not change Codex totals")
        try FileManager.default.removeItem(at: home.appendingPathComponent(piPath))
        let deleted = await client.fetch()
        expect(deleted.first { $0.name == "Pi" && $0.provider == "Mistral" }?.total == 291, "Deleting a mixed session retains its indexed Mistral contribution")
        expect(deleted.first { $0.name == "Pi" && $0.provider == "Codex" }?.total == 170, "Deleting a mixed session retains its indexed Codex contribution")
        try FileManager.default.removeItem(at: home.appendingPathComponent(".pi/agent/sessions/copy.jsonl"))
        let empty = await client.fetch()
        expect(empty.first { $0.name == "Pi" && $0.provider == "Mistral" }?.total == 291, "Deleting all Mistral source files retains indexed history")
        expect(empty.first { $0.name == "Pi" && $0.provider == "Codex" }?.total == 170, "Deleting all Codex source files retains indexed history")
        expect(empty.first { $0.name == "dugix" && $0.provider == "Mistral" }?.total == 155, "Pi deletion does not discard cached Dugix counters")

        let pricingHome = home.appendingPathComponent("pricing")
        let cache = pricingHome.appendingPathComponent(".cache/low-signal-usage/openrouter.json")
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: catalogFixture).write(to: cache)
        largerMessage["usage"] = ["input": 100, "output": 20, "cacheRead": 50, "cacheWrite": 0, "cost": ["total": 999]]
        larger["message"] = largerMessage
        try save(piPath, [larger], at: pricingHome)
        let priced = await TokenUsageClient(home: pricingHome, livePricing: false).fetch()
        let pricedPi = priced.first { $0.name == "Pi" && $0.provider == "Mistral" }!
        expect(abs(pricedPi.cost - 0.00031) < 0.00000001, "Published Mistral rates take precedence over recorded estimates")
        expect(pricedPi.models.first?.rates?.input == 2 && !pricedPi.unpriced, "Mistral model pricing is attached for the Activity UI")
        print("Mistral activity tests passed")
    }

    static func localDay(_ text: String) -> Date {
        Calendar.current.startOfDay(for: ISO8601DateFormatter().date(from: text)!)
    }
}
