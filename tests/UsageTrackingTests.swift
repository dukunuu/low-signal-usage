import Foundation

private final class StubProtocol: URLProtocol {
    static var handler: (URLRequest) throws -> (Int, [String: String], Data) = { _ in
        fatalError("Unexpected HTTP request")
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, data) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private struct TestProvider: UsageProvider {
    let definition: ProviderDefinition
    let fails: Bool
    func fetch(using access: UsageAccess, interactive: Bool) async throws -> UsageSnapshot {
        if fails { throw UsageError.message("Fixture failure") }
        return UsageSnapshot(message: interactive ? "interactive" : "background")
    }
}

@main struct UsageTrackingTests {
    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func save(_ path: String, _ text: String) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func http(now: @escaping () -> Date = Date.init) -> UsageHTTPClient {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubProtocol.self]
            return UsageHTTPClient(configuration: config, now: now)
        }
        func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
        func access(environment: [String: String] = [:], transport: UsageHTTPClient? = nil,
                    keychain: @escaping (String, String?, Bool) -> Data? = { _, _, _ in nil }) -> UsageAccess {
            // Never let a test reach the real login Keychain through the security tool.
            UsageAccess(home: home, environment: environment, http: transport ?? http(), keychain: keychain,
                        command: { executable, arguments, environment, timeout in
                guard executable.path != "/usr/bin/security" else { return CommandResult(exitCode: 44, stdout: Data(), stderr: Data()) }
                return try await UsageAccess.runCommand(executable: executable, arguments: arguments, environment: environment, timeout: timeout)
            })
        }
        func expectError(_ text: String, _ operation: () async throws -> Void) async {
            do { try await operation(); assertionFailure("Expected error containing \(text)") }
            catch {
                assert(error.localizedDescription.contains(text), error.localizedDescription)
                assert(!error.localizedDescription.contains("SECRET SERVER BODY"))
            }
        }

        // Real upstream billing shape: API spend must never masquerade as Vibe usage.
        let vibe = VibeUsageProvider()
        var budget: [String: Any] = ["initial_budget": 300, "usage_percentage": 42.5,
                                   "reset_at": "2026-11-01T00:00:00Z", "payg_enabled": false]
        StubProtocol.handler = { request in
            assert(request.url!.absoluteString == "https://api.mistral.ai/v1/billing/budget")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer env-token")
            assert(request.value(forHTTPHeaderField: "Accept") == "application/json")
            return (200, [:], json(["vibe_budget": budget, "api_budget": ["usage_percentage": 99]]))
        }
        let snapshot = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "env-token"]), interactive: false)
        assert(snapshot.windows.count == 1 && snapshot.windows[0].title == "Monthly")
        assert(snapshot.windows[0].percent == 42.5 && snapshot.windows[0].reset == UsageAccess.date("2026-11-01T00:00:00Z"))
        assert(snapshot.message == nil && snapshot.windows[0].allowance == nil) // Never assume USD if currency is absent.

        // The plan's monetary allowance is independent of local API estimates.
        budget["initial_budget"] = 150
        budget["currency"] = "USD"
        budget["usage_percentage"] = 0.36960648
        let allowanceSnapshot = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "env-token"]), interactive: false)
        let allowanceState = ProviderUsage(definition: vibe.definition, snapshot: allowanceSnapshot, updated: Date())
        guard allowanceState.summary.contains("left of") else {
            fputs("FAIL: Mistral must report money remaining from the plan allowance\n", stderr)
            exit(1)
        }

        let allowance = allowanceSnapshot.windows[0].allowance!
        assert(allowance.total == 150 && allowance.currency == "USD")
        assert(abs(allowance.used - 0.55440972) < 0.00000001)
        assert(abs(allowance.remaining - 149.44559028) < 0.00000001 && allowance.overage == 0)
        assert(PlanAllowance(total: 150, usedPercentage: 0, currency: "USD")?.remaining == 150)
        assert(PlanAllowance(total: 150, usedPercentage: 100, currency: "USD")?.remaining == 0)
        assert(PlanAllowance(total: .infinity, usedPercentage: 10, currency: "USD") == nil)
        assert(PlanAllowance(total: 150, usedPercentage: .nan, currency: "USD") == nil)
        assert(PlanAllowance(total: 150, usedPercentage: -1, currency: "USD") == nil)
        assert(PlanAllowance(total: 0, usedPercentage: 10, currency: "USD") == nil)

        budget["usage_percentage"] = 130
        budget["payg_enabled"] = true
        let over = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "env-token"]), interactive: false)
        assert(over.windows[0].percent == 130 && over.windows[0].progress == 1)
        assert(over.windows[0].percentage == "130%" && over.message!.contains("billed"))
        assert(over.windows[0].allowance?.remaining == 0 && over.windows[0].allowance?.overage == 45)
        assert(over.windows[0].allowance?.used == 195)

        budget["currency"] = "EUR"
        budget["usage_percentage"] = 25
        let euro = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "env-token"]), interactive: false)
        assert(euro.windows[0].allowance?.currency == "EUR" && euro.windows[0].allowance?.remaining == 112.5)
        for invalidCurrency: Any in [NSNull(), true, "", "XYZ", "credits"] {
            budget["currency"] = invalidCurrency
            let unknownCurrency = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "env-token"]), interactive: false)
            assert(unknownCurrency.windows.count == 1 && unknownCurrency.windows[0].allowance == nil)
        }

        for value: Any in [NSNull(), ["initial_budget": 0, "usage_percentage": 0]] {
            StubProtocol.handler = { _ in (200, [:], json(["vibe_budget": value, "api_budget": ["usage_percentage": 99]])) }
            let empty = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "x"]), interactive: false)
            assert(empty.windows.isEmpty && empty.message!.contains("No Vibe subscription"))
        }
        for malformed: [String: Any] in [[:], ["api_budget": ["usage_percentage": 20]],
            ["vibe_budget": ["usage_percentage": 20]], ["vibe_budget": ["initial_budget": 10, "usage_percentage": true]]] {
            StubProtocol.handler = { _ in (200, [:], json(malformed)) }
            await expectError("Unrecognized Vibe") {
                _ = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "x"]), interactive: false)
            }
        }
        assert(UsageAccess.percent(Double.nan) == nil && UsageAccess.percent(Double.infinity) == nil)
        assert(UsageAccess.percent(-10) == 0 && UsageAccess.percent(true) == nil)

        // Environment > VIBE_HOME/.env > current Keychain > legacy Keychain.
        try save(".vibe/.env", "export MISTRAL_API_KEY = 'file-token' # saved by Vibe\nOTHER=x\n")
        StubProtocol.handler = { request in
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer env-token")
            return (200, [:], json(["vibe_budget": NSNull()]))
        }
        _ = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "env-token"]), interactive: false)
        await expectError("OIDC sign-in is not supported") {
            _ = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "vibe-cli-oidc"]), interactive: false)
        }
        StubProtocol.handler = { request in
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer file-token")
            return (200, [:], json(["vibe_budget": NSNull()]))
        }
        _ = try await vibe.fetch(using: access(keychain: { _, _, _ in assertionFailure("File should win"); return nil }), interactive: false)
        try save("custom/.env", "MISTRAL_API_KEY=custom-token\n")
        StubProtocol.handler = { request in
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer custom-token")
            return (200, [:], json(["vibe_budget": NSNull()]))
        }
        _ = try await vibe.fetch(using: access(environment: ["VIBE_HOME": home.appendingPathComponent("custom").path]), interactive: false)
        try FileManager.default.removeItem(at: home.appendingPathComponent(".vibe/.env"))
        for interactive in [false, true] {
            StubProtocol.handler = { request in
                assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer keychain-token")
                return (200, [:], json(["vibe_budget": NSNull()]))
            }
            _ = try await vibe.fetch(using: access(keychain: { service, account, allowed in
                assert(service == "ai.mistral.vibe" && account == "MISTRAL_API_KEY" && allowed == interactive)
                return Data("keychain-token".utf8)
            }), interactive: interactive)
        }
        _ = try await vibe.fetch(using: access(keychain: { service, _, _ in
            service == "vibe" ? Data("keychain-token".utf8) : nil
        }), interactive: false)
        await expectError("Sign in with Vibe") { _ = try await vibe.fetch(using: access(), interactive: false) }
        for (input, expected) in [
            ("# MISTRAL_API_KEY=bad\nMISTRAL_API_KEY=abc # comment", "abc"),
            ("MISTRAL_API_KEY=\"abc#def\" # comment", "abc#def"),
            ("MISTRAL_API_KEY='old'\nMISTRAL_API_KEY=new", "new"),
            ("MISTRAL_API_KEY=\"unterminated", nil),
            ("MISTRAL_API_KEY='abc'garbage", nil),
            ("OTHER=secret\nMISTRAL_API_KEY=", nil)
        ] as [(String, String?)] { assert(VibeUsageProvider.dotenvToken(input) == expected) }

        // Claude file credentials and Codex account headers.
        try save(".claude/.credentials.json", "{\"claudeAiOauth\":{\"accessToken\":\"claude-file\"}}")
        StubProtocol.handler = { request in
            assert(request.url!.host == "api.anthropic.com")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer claude-file")
            assert(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
            return (200, [:], json(["five_hour": ["utilization": 12, "resets_at": "2026-11-01T00:00:00.000Z"], "seven_day": NSNull()]))
        }
        let claude = try await ClaudeUsageProvider().fetch(using: access(), interactive: false)
        assert(claude.windows.count == 1 && claude.windows[0].percent == 12 && claude.windows[0].reset != nil)
        try FileManager.default.removeItem(at: home.appendingPathComponent(".claude/.credentials.json"))
        // Startup, timer, manual refresh and even explicit interactive calls never consult Keychain.
        let quietClaude = UsageClient(providers: [ClaudeUsageProvider()], access: access(keychain: { _, _, _ in
            fatalError("Claude must not use Keychain")
        }))
        let claudeStart = Date(timeIntervalSince1970: 1000)
        for (offset, force, authorization) in [(0.0, false, nil), (120.0, false, nil), (121.0, true, nil),
                                                (122.0, true, "claude"), (123.0, true, nil)] as [(Double, Bool, String?)] {
            let result = await quietClaude.fetch(enabledIDs: ["claude"], force: force, interactiveProvider: authorization,
                                                now: claudeStart.addingTimeInterval(offset))
            assert(result.count == 1 && result[0].error != nil && !result[0].requiresAuthorization)
        }
        try save(".codex/auth.json", "{\"tokens\":{\"access_token\":\"codex-token\",\"account_id\":\"account\"}}")
        StubProtocol.handler = { request in
            assert(request.url!.host == "chatgpt.com")
            assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer codex-token")
            assert(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "account")
            return (200, [:], json(["rate_limit": ["primary_window": ["limit_window_seconds": 18000, "used_percent": 8, "reset_at": 1800000000],
                                                     "secondary_window": ["limit_window_seconds": 604800, "used_percent": 27]]]))
        }
        let codex = try await CodexUsageProvider().fetch(using: access(), interactive: false)
        assert(codex.windows.map(\.title) == ["5 hours", "Weekly"] && codex.windows[0].reset != nil)
        assert(codex.windows.allSatisfy { $0.allowance == nil } && claude.windows.allSatisfy { $0.allowance == nil })

        // OpenCode Go: keys come from Pi's auth.json, then OPENCODE_API_KEY. A Zen-only
        // key answers 403, so the next saved key is tried before reporting no plan.
        let openCode = OpenCodeUsageProvider()
        await expectError("OPENCODE_API_KEY") { _ = try await openCode.fetch(using: access(), interactive: false) }
        try save(".pi/agent/auth.json", #"{"opencode":{"type":"api","key":"!security find-generic-password"},"opencode-go":{"type":"api_key","key":"pi-go"},"mistral":{"type":"api","key":"m"}}"#)
        var openCodeTokens: [String] = []
        StubProtocol.handler = { request in
            assert(request.url?.absoluteString == OpenCodeUsageProvider.endpoint)
            assert(request.value(forHTTPHeaderField: "User-Agent") == "low-signal-usage")
            let token = request.value(forHTTPHeaderField: "Authorization") ?? ""
            openCodeTokens.append(token)
            guard token == "Bearer env-go" else { return (403, [:], Data("SECRET SERVER BODY".utf8)) }
            return (200, [:], json(["usage": [
                "rolling": ["status": "rate-limited", "percent": 100, "resetsAt": "2026-10-07T22:03:52.000Z"],
                "weekly": ["status": "ok", "percent": 39, "resetsAt": 1_791_763_200_000],
                "monthly": ["status": "ok", "percent": 19.5, "resetsAt": "2026-10-22T18:11:46Z"]]]))
        }
        let go = try await openCode.fetch(using: access(environment: ["OPENCODE_API_KEY": "env-go"]), interactive: false)
        assert(openCodeTokens == ["Bearer pi-go", "Bearer env-go"], "Pi key first, shell-command keys never used: \(openCodeTokens)")
        assert(go.windows.map(\.title) == ["5 hours", "Weekly", "Monthly"] && go.windows.map(\.percent) == [100, 39, 19.5])
        assert(go.windows.allSatisfy { $0.reset != nil && $0.allowance == nil })
        assert(go.windows[1].reset == Date(timeIntervalSince1970: 1_791_763_200), "Millisecond epochs are normalized")
        assert(go.message?.contains("5 hours") == true && go.message?.contains("Weekly") == false)
        StubProtocol.handler = { _ in (403, [:], Data("SECRET SERVER BODY".utf8)) }
        let zenOnly = try await openCode.fetch(using: access(), interactive: false)
        assert(zenOnly.windows.isEmpty && zenOnly.message?.contains("No OpenCode Go plan") == true)
        StubProtocol.handler = { _ in (401, [:], Data("SECRET SERVER BODY".utf8)) }
        await expectError("rejected the saved API key") { _ = try await openCode.fetch(using: access(), interactive: false) }
        StubProtocol.handler = { _ in (200, [:], json(["usage": ["rolling": ["percent": true]]])) }
        await expectError("Unrecognized OpenCode") { _ = try await openCode.fetch(using: access(), interactive: false) }
        let piWork = try SubscriptionProfile(kind: .opencode, name: "Work", path: "~/.pi-work/agent", home: home)
        await expectError("this folder") { _ = try await OpenCodeUsageProvider(profile: piWork).fetch(using: access(environment: ["OPENCODE_API_KEY": "env-go"]), interactive: false) }
        try FileManager.default.removeItem(at: home.appendingPathComponent(".pi"))

        // HTTP failures are sanitized, with independent endpoint backoff even on force refresh.
        for (code, expected) in [(401, "Sign-in expired"), (403, "see_org_inference_usage"), (500, "HTTP 500")] {
            StubProtocol.handler = { _ in (code, [:], Data("SECRET SERVER BODY".utf8)) }
            await expectError(expected) { _ = try await vibe.fetch(using: access(environment: ["MISTRAL_API_KEY": "x"]), interactive: false) }
        }
        StubProtocol.handler = { _ in (200, [:], Data("not-json".utf8)) }
        await expectError("Unrecognized usage response") { _ = try await http().request("https://example.test/a", token: "x") }
        var clock = Date(timeIntervalSince1970: 1000)
        let transport = http(now: { clock })
        var calls = 0
        StubProtocol.handler = { _ in calls += 1; return (429, ["Retry-After": "600"], Data()) }
        await expectError("Rate limited") { _ = try await transport.request("https://example.test/a", token: "x") }
        clock = clock.addingTimeInterval(301)
        await expectError("Retrying after") { _ = try await transport.request("https://example.test/a", token: "x") }
        assert(calls == 1)
        StubProtocol.handler = { _ in calls += 1; return (200, [:], json([:])) }
        _ = try await transport.request("https://example.test/b", token: "x")
        clock = clock.addingTimeInterval(300)
        _ = try await transport.request("https://example.test/a", token: "x")
        assert(calls == 3)
        let minimum = http(now: { clock })
        StubProtocol.handler = { _ in (429, ["Retry-After": "1"], Data()) }
        await expectError("Rate limited") { _ = try await minimum.request("https://example.test/a", token: "x") }
        clock = clock.addingTimeInterval(299)
        await expectError("Retrying after") { _ = try await minimum.request("https://example.test/a", token: "x") }

        // An additional adapter needs no scheduler, view, or diagnostic changes.
        let fast = ProviderDefinition(id: "fast", name: "Fast", symbol: "terminal", accent: .teal, pollInterval: 60)
        let slow = ProviderDefinition(id: "slow", name: "Slow", symbol: "terminal", accent: .violet, pollInterval: 120)
        let broken = ProviderDefinition(id: "broken", name: "Broken", symbol: "terminal", accent: .copper, pollInterval: 60)
        let client = UsageClient(providers: [TestProvider(definition: fast, fails: false), TestProvider(definition: slow, fails: false),
                                            TestProvider(definition: broken, fails: true)], access: access())
        let enabled: Set<String> = ["fast", "slow", "broken"]
        let start = Date(timeIntervalSince1970: 2000)
        let first = await client.fetch(enabledIDs: enabled, interactiveProvider: "slow", now: start)
        assert(first.count == 3)
        assert(first.first { $0.id == "slow" }!.snapshot.message == "interactive")
        assert(first.first { $0.id == "fast" }!.snapshot.message == "background")
        assert(first.first { $0.id == "broken" }!.error == "Fixture failure")
        let none = await client.fetch(enabledIDs: enabled, now: start.addingTimeInterval(30))
        assert(none.isEmpty)
        let tick = await client.fetch(enabledIDs: ["fast", "slow"], now: start.addingTimeInterval(60))
        assert(tick.map(\.id) == ["fast"])
        let forced = await client.fetch(enabledIDs: ["slow"], force: true, now: start.addingTimeInterval(61))
        assert(forced.map(\.id) == ["slow"])
        let later = await client.fetch(enabledIDs: ["fast", "slow"], now: start.addingTimeInterval(181))
        assert(Set(later.map(\.id)) == ["fast", "slow"])
        let disabled = await client.fetch(enabledIDs: [], force: true, now: start.addingTimeInterval(1000))
        assert(disabled.isEmpty)
        assert(ProviderUsage(definition: fast).summary == "Checking…")
        assert(ProviderUsage(definition: fast, updated: start).summary == "No supported windows reported")
        assert(ProviderUsage(definition: vibe.definition, snapshot: snapshot, updated: start).summary.hasPrefix("Monthly:"))
        assert(Set(UsageProviders.definitions.map(\.id)).count == UsageProviders.definitions.count)
        print("Usage tracking tests passed")
    }
}
