import Foundation

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct AntigravityActivityTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        func jsonLine(_ row: [String: Any]) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: row)
            data.append(10)
            return data
        }

        func save(_ path: String, _ rows: [[String: Any]], at root: URL? = nil) throws {
            let url = (root ?? home).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data()
            for row in rows { data.append(try jsonLine(row)) }
            try data.write(to: url)
        }

        func append(_ path: String, _ data: Data, at root: URL? = nil) throws {
            let handle = try FileHandle(forWritingTo: (root ?? home).appendingPathComponent(path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }

        // Seed cached OpenRouter catalog with public Antigravity model IDs.
        let catalogData = try JSONSerialization.data(withJSONObject: [
            "data": [
                ["id": "google/gemini-4-neon", "pricing": ["prompt": "0.000003", "completion": "0.000015", "input_cache_read": "0.00000015"]],
                ["id": "google/gemini-4-argon", "pricing": ["prompt": "0.000002", "completion": "0.00001", "input_cache_read": "0.0000001"]],
                ["id": "google/gemini-4-hydrogen", "pricing": ["prompt": "0.0000015", "completion": "0.0000075", "input_cache_read": "0.000000075"]],
                ["id": "google/gemini-3.8-flash", "pricing": ["prompt": "0.000000825", "completion": "0.000004125", "input_cache_read": "0.0000000825"]],
                ["id": "anthropic/claude-opus-5.5", "pricing": ["prompt": "0.000004", "completion": "0.00002", "input_cache_read": "0.0000002", "input_cache_write": "0.000005", "input_cache_write_1h": "0.000008"]],
                ["id": "anthropic/claude-sonnet-5.5", "pricing": ["prompt": "0.000002", "completion": "0.00001", "input_cache_read": "0.0000001", "input_cache_write": "0.0000025", "input_cache_write_1h": "0.000004"]],
                ["id": "openai/gpt-oss-120b", "pricing": ["prompt": "0.00000009", "completion": "0.00000036"]],
                ["id": "openai/gpt-5.1-codex", "pricing": ["prompt": "0.00000125", "completion": "0.00001", "input_cache_read": "0.000000125"]],
                ["id": "openai/gpt-5.1-codex-max", "pricing": ["prompt": "0.0000025", "completion": "0.00002", "input_cache_read": "0.00000025"]]
            ]
        ])
        let cacheURL = home.appendingPathComponent(".cache/low-signal-usage/openrouter.json")
        try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try catalogData.write(to: cacheURL)

        // 1. Transcript discovery, duplicate filtering, non-PLANNER filtering, and cache accounting.
        let conv1 = "conv-1"
        let transcript1 = ".gemini/antigravity-cli/brain/\(conv1)/.system_generated/logs/transcript.jsonl"
        let full1 = ".gemini/antigravity-cli/brain/\(conv1)/.system_generated/logs/transcript_full.jsonl"
        let chunk1 = ".gemini/antigravity-cli/brain/\(conv1)/.system_generated/logs/chunks/transcript/00000000.jsonl"
        // Non-directory entry in brain/ must be skipped cleanly.
        try save(".gemini/antigravity-cli/brain/stray.txt", [["step_index": 99, "status": "DONE", "model": "gemini-4-neon-xhigh", "input_tokens": 999999]])

        let step1: [String: Any] = [
            "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
            "created_at": "2026-11-20T10:00:00Z", "model": "gemini-4-neon-xhigh",
            "input_tokens": 1_000_000, "cache_read_tokens": 1_000_000, "output_tokens": 100_000
        ]
        let step2: [String: Any] = [
            "step_index": 2, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
            "created_at": "2026-11-21T12:00:00Z", "model": "claude-opus-5-5-high",
            "input_tokens": 500_000, "cache_read_tokens": 500_000, "output_tokens": 100_000
        ]
        let ignoredRows: [[String: Any]] = [
            ["step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT", "status": "DONE", "created_at": "2026-11-20T09:59:00Z", "content": "hi"],
            ["step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "DONE", "created_at": "2026-11-20T10:01:00Z", "content": "tool"],
            ["step_index": 4, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-11-20T10:02:00Z", "content": "sys"],
            ["step_index": 5, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "RUNNING", "created_at": "2026-11-20T10:03:00Z", "model": "gemini-4-neon-xhigh", "input_tokens": 999, "cache_read_tokens": 0, "output_tokens": 1],
            ["step_index": 6, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "ERROR", "created_at": "2026-11-20T10:04:00Z", "model": "gemini-4-neon-xhigh", "input_tokens": 999, "cache_read_tokens": 0, "output_tokens": 1],
            ["step_index": 7, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-20T10:05:00Z", "model": "gemini-4-neon-xhigh", "input_tokens": 0, "cache_read_tokens": 0, "output_tokens": 0]
        ]
        try save(transcript1, [step1, step1, step2] + ignoredRows)
        try save(full1, [step1, ["step_index": 8, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "model": "gemini-4-neon-xhigh", "input_tokens": 999999, "output_tokens": 1]])
        try save(chunk1, [["step_index": 9, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "model": "gemini-4-neon-xhigh", "input_tokens": 999999, "output_tokens": 1]])

        var client: TokenUsageClient? = TokenUsageClient(home: home, livePricing: false)
        let tools = await client!.fetch()
        let agy = tools.first { $0.name == "Antigravity CLI" && $0.provider == "Antigravity" }!
        // step1: 1M fresh + 1M cached + 0.1M output = 2.1M tokens; cost = 3 + 0.15 + 1.5 = $4.65
        // step2: 0.5M fresh + 0.5M cached + 0.1M output = 1.1M tokens; cost = 2 + 0.1 + 2 = $4.10
        expect(agy.total == 3_200_000, "Total tokens combine input, cached, and output without duplicating transcript_full or chunks: got \(agy.total)")
        expect(agy.input == 3_000_000 && agy.output == 200_000 && agy.cached == 1_500_000 && agy.cacheWrite == 0,
               "Inclusive input = uncached + cache_read")
        expect(!agy.unpriced && abs(agy.cost - 8.75) < 0.000001, "Exact cost calculation without double-counting cached input: got \(agy.cost)")
        expect(agy.note == "All retained local sessions · includes cache tokens", "Activity note set")

        // 2. Daily/weekly scoping and AppTokens.grouped card grouping.
        let day1 = Calendar.current.startOfDay(for: ISO8601DateFormatter().date(from: "2026-11-20T10:00:00Z")!)
        let day2 = Calendar.current.date(byAdding: .day, value: 1, to: day1)!
        let day3 = Calendar.current.date(byAdding: .day, value: 1, to: day2)!
        let scopedDay1 = agy.scoped(from: day1, to: day2)
        expect(scopedDay1.total == 2_100_000 && abs(scopedDay1.cost - 4.65) < 0.000001, "Day 1 scope isolates neon turn")
        let scopedWeek = agy.scoped(from: day1, to: day3)
        expect(scopedWeek.total == 3_200_000 && abs(scopedWeek.cost - 8.75) < 0.000001, "Multi-day scope aggregates both days")
        let apps = AppTokens.grouped(tools)
        expect(apps.count == 1 && apps[0].name == "Antigravity CLI" && apps[0].providers.first?.provider == "Antigravity",
               "AppTokens groups Antigravity CLI into a single card")

        // 3. Incremental append, incomplete line retry, source deletion retention, and restart persistence.
        let step10: [String: Any] = [
            "step_index": 10, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
            "created_at": "2026-11-21T13:00:00Z", "model": "gpt-oss-120b-medium",
            "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 1_000_000
        ]
        let partial = try JSONSerialization.data(withJSONObject: step10)
        try append(transcript1, partial)
        let afterPartial = await client!.fetch().first { $0.name == "Antigravity CLI" }!
        expect(afterPartial.total == 3_200_000, "Incomplete trailing JSONL line must wait for newline")
        try append(transcript1, Data([10]))
        let afterAppend = await client!.fetch().first { $0.name == "Antigravity CLI" }!
        // gpt-oss-120b: 1M * 0.09 + 1M * 0.36 = $0.45
        expect(afterAppend.total == 5_200_000 && abs(afterAppend.cost - 9.20) < 0.000001,
               "Completed appended line is indexed once and priced via openai/ vendor + effort stripping")

        try FileManager.default.removeItem(at: home.appendingPathComponent(transcript1))
        let afterDelete = await client!.fetch().first { $0.name == "Antigravity CLI" }!
        expect(afterDelete.total == 5_200_000, "Deleted transcript retains indexed history")
        client = nil
        let reopened = TokenUsageClient(home: home, livePricing: false)
        let persisted = await reopened.fetch().first { $0.name == "Antigravity CLI" }!
        expect(persisted.total == 5_200_000 && abs(persisted.cost - 9.20) < 0.000001,
               "Indexed Antigravity CLI history persists across restarts")

        // 4. Legacy omitted model, remaining effort-suffixed catalog models, and unpriced internal aliases.
        let legacyAndAliases = ".gemini/antigravity-cli/brain/conv-2/.system_generated/logs/transcript.jsonl"
        try save(legacyAndAliases, [
            ["step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:00:00Z", "input_tokens": 100, "cache_read_tokens": 0, "output_tokens": 50],
            ["step_index": 2, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:01:00Z", "model": "gemini-4-argon-high", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0],
            ["step_index": 3, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:02:00Z", "model": "gemini-4-hydrogen-low", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0],
            ["step_index": 4, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:03:00Z", "model": "gemini-3.8-flash-medium", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0],
            ["step_index": 5, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:04:00Z", "model": "claude-sonnet-5-5-medium", "input_tokens": 1_000_000, "cache_read_tokens": 0, "output_tokens": 0],
            ["step_index": 6, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:05:00Z", "model": "gemini-pro-orchestrator-neon", "input_tokens": 1_000, "cache_read_tokens": 0, "output_tokens": 100],
            ["step_index": 7, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T14:06:00Z", "model": "gemini-flash-worker-agy", "input_tokens": 1_000, "cache_read_tokens": 0, "output_tokens": 100]
        ])
        let aliasTool = await reopened.fetch().first { $0.name == "Antigravity CLI" }!
        expect(aliasTool.models.first { $0.name == "Unknown model" }?.total == 150, "Omitted model maps to Unknown model")
        expect(aliasTool.models.first { $0.name == "Unknown model" }?.cost == nil, "Unknown model remains unpriced")
        expect(abs((aliasTool.models.first { $0.name == "gemini-4-argon-high" }?.cost ?? 0) - 2.0) < 0.000001, "Argon effort suffix resolves")
        expect(abs((aliasTool.models.first { $0.name == "gemini-4-hydrogen-low" }?.cost ?? 0) - 1.5) < 0.000001, "Hydrogen effort suffix resolves")
        expect(abs((aliasTool.models.first { $0.name == "gemini-3.8-flash-medium" }?.cost ?? 0) - 0.825) < 0.000001, "3.8 Flash effort suffix resolves")
        expect(abs((aliasTool.models.first { $0.name == "claude-sonnet-5-5-medium" }?.cost ?? 0) - 2.0) < 0.000001, "Claude Sonnet 5.5 dash-to-dot + effort suffix resolves")
        expect(aliasTool.models.first { $0.name == "gemini-pro-orchestrator-neon" }?.cost == nil, "Internal orchestrator alias stays unpriced")
        expect(aliasTool.models.first { $0.name == "gemini-flash-worker-agy" }?.cost == nil, "Internal worker alias stays unpriced")

        // 5. Offline fallback rates (without OpenRouter cache) + no invented Gemini cache-write multipliers.
        let offlineHome = home.appendingPathComponent("offline")
        try save(".gemini/antigravity-cli/brain/offline-conv/.system_generated/logs/transcript.jsonl", [
            ["step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T15:00:00Z", "model": "gemini-4-neon-xhigh", "input_tokens": 1_000_000, "cache_read_tokens": 1_000_000, "output_tokens": 1_000_000],
            ["step_index": 2, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T15:01:00Z", "model": "gemini-4-hydrogen-low", "input_tokens": 1_000_000, "cache_read_tokens": 1_000_000, "output_tokens": 1_000_000],
            ["step_index": 3, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T15:02:00Z", "model": "gemini-3.8-flash-high", "input_tokens": 1_000_000, "cache_read_tokens": 1_000_000, "output_tokens": 1_000_000],
            ["step_index": 4, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T15:03:00Z", "model": "claude-opus-5-5-high", "input_tokens": 1_000_000, "cache_read_tokens": 1_000_000, "output_tokens": 1_000_000],
            ["step_index": 5, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T15:04:00Z", "model": "claude-sonnet-5-5-medium", "input_tokens": 1_000_000, "cache_read_tokens": 1_000_000, "output_tokens": 1_000_000],
            ["step_index": 6, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-21T15:05:00Z", "model": "gemini-4-neon-xhigh", "input_tokens": 100, "cache_read_tokens": 0, "cache_creation_tokens": 10, "output_tokens": 50]
        ], at: offlineHome)
        // Step 6 has cache_creation_tokens on Gemini, which must stay unpriced instead of inventing Anthropic cache-write multipliers.
        let offlineClient = TokenUsageClient(home: offlineHome, livePricing: false)
        let offlineAgy = await offlineClient.fetch().first { $0.name == "Antigravity CLI" }!
        let neon = offlineAgy.models.first { $0.name == "gemini-4-neon-xhigh" }!
        expect(neon.rates?.source == "Built-in standard rates" && neon.rates?.cacheWrite == nil && neon.rates?.cacheWrite1h == nil,
               "Gemini offline fallback omits Anthropic cache-write multipliers")
        expect(neon.incompletePrice && abs((neon.cost ?? 0) - 18.15) < 0.000001,
               "Gemini 4 Neon offline fallback prices valid rows and marks cache-write row incomplete")
        expect(abs((offlineAgy.models.first { $0.name == "gemini-4-hydrogen-low" }?.cost ?? 0) - 9.075) < 0.000001, "Hydrogen offline fallback")
        expect(abs((offlineAgy.models.first { $0.name == "gemini-3.8-flash-high" }?.cost ?? 0) - 5.0325) < 0.000001, "Gemini 3.8 Flash offline fallback")
        expect(abs((offlineAgy.models.first { $0.name == "claude-opus-5-5-high" }?.cost ?? 0) - 24.2) < 0.000001, "Claude Opus 5.5 offline fallback")
        expect(abs((offlineAgy.models.first { $0.name == "claude-sonnet-5-5-medium" }?.cost ?? 0) - 12.1) < 0.000001, "Claude Sonnet 5.5 offline fallback")

        // 6. Negative pricing checks + custom prices.json override.
        let catalog = PricingCatalog(home: home)
        expect(catalog.rates(model: "gpt-5.1-codex-max")?.input == 2.5, "Must NOT strip -max into gpt-5.1-codex")
        expect(catalog.rates(model: "gemini-4-neon:batch") == nil, "Must NOT match batch variants")
        expect(catalog.rates(model: "gemini-4-neon-pro") == nil, "Must NOT strip unknown suffixes like -pro")
        expect(catalog.rates(model: "gemini-pro-orchestrator-neon") == nil, "Internal orchestrator alias has no catalog match")
        expect(catalog.rates(model: "gemini-flash-worker-agy") == nil, "Internal worker alias has no catalog match")

        let customPrices = home.appendingPathComponent(".config/low-signal-usage/prices.json")
        try FileManager.default.createDirectory(at: customPrices.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [
            "gemini-pro-orchestrator-neon": ["input": 1.0, "output": 2.0, "cacheRead": 0.1]
        ]).write(to: customPrices)
        let withCustom = await reopened.fetch().first { $0.name == "Antigravity CLI" }!
        let customOrch = withCustom.models.first { $0.name == "gemini-pro-orchestrator-neon" }!
        expect(customOrch.rates?.source == "Custom rates" && abs((customOrch.cost ?? 0) - 0.0012) < 0.0000001,
               "Custom rates price internal aliases when explicitly configured")

        print("Antigravity activity tests passed")
    }
}
