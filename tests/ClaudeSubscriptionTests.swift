import Foundation

private final class SubscriptionProtocol: URLProtocol {
    static var handler: (URLRequest) throws -> (Int, [String: String], [String: Any]) = { _ in
        fatalError("Unexpected subscription request")
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, json) = try Self.handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: json))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main struct ClaudeSubscriptionTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func save(_ path: String, _ value: [String: Any]) throws {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: value).write(to: url)
        }
        func http(now: @escaping () -> Date = Date.init) -> UsageHTTPClient {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [SubscriptionProtocol.self]
            return UsageHTTPClient(configuration: config, now: now)
        }
        // Fixture Keychain served through a stubbed `/usr/bin/security`; the real one is never read.
        var keychainItems: [String: String] = [:]
        var securityCalls: [[String]] = []
        func access() -> UsageAccess {
            UsageAccess(home: home, environment: [:], http: http(), keychain: { _, _, _ in
                fatalError("Claude must never use in-process Keychain reads, which can show dialogs")
            }, command: { executable, arguments, _, _ in
                expect(executable.path == "/usr/bin/security", "Only the security tool may be run for Claude")
                expect(arguments.count == 4 && arguments[0] == "find-generic-password" && arguments[1] == "-s" && arguments[3] == "-w",
                       "Read one generic password by service name")
                securityCalls.append(arguments)
                guard let value = keychainItems[arguments[2]] else { return CommandResult(exitCode: 44, stdout: Data(), stderr: Data()) }
                return CommandResult(exitCode: 0, stdout: Data((value + "\n").utf8), stderr: Data())
            })
        }
        func keychainValue(_ token: String, expiresAt: Double? = nil) -> String {
            var oauth: [String: Any] = ["accessToken": token]
            if let expiresAt { oauth["expiresAt"] = expiresAt }
            return String(data: try! JSONSerialization.data(withJSONObject: ["claudeAiOauth": oauth]), encoding: .utf8)!
        }
        func credentials(_ token: String) -> [String: Any] { ["claudeAiOauth": ["accessToken": token]] }
        func payload(_ inventory: Any = NSNull(), percent: Double = 12) -> [String: Any] {
            ["five_hour": ["utilization": percent], "seven_day": ["utilization": 25], "cedar_ember": inventory]
        }
        func grant(_ extra: [String: Any] = [:]) -> [String: Any] {
            var row: [String: Any] = ["resets_left": 1, "paused": false]
            row.merge(extra) { _, new in new }
            return row
        }
        let personal = ClaudeUsageProvider()
        let team = ClaudeUsageProvider(id: "claude-team", name: "Claude Team", configDirectory: ".claude-team")
        expect(UsageProviders.configured(home: home).map(\.definition.id) == ["claude", "codex", "vibe", "antigravity", "opencode"], "Do not invent absent accounts")
        try save(".claude/.credentials.json", credentials("personal-fixture"))
        try save(".claude-team/.credentials.json", credentials("team-fixture"))
        let definitions = UsageProviders.configured(home: home).map(\.definition)
        expect(definitions.map(\.id) == ["claude", "claude-team", "codex", "vibe", "antigravity", "opencode"], "Discover claude-team without executing shell aliases")
        expect(definitions.filter { $0.groupID == "claude-code" }.allSatisfy { $0.authorizationTitle == nil }, "Claude has no authorization action")
        expect(team.definition.usageURL?.absoluteString == "https://claude.ai/settings/usage", "Use the official confirmation page without tokens in its URL")

        let inventory: [String: Any] = ["eligible": true, "grants": [
            grant(["id": "private-redemption-handle", "label": "private grant", "resets_left": 2, "resets_total": 2,
                   "starts_at": "2020-01-01T00:00:00Z", "ends_at": "2098-01-01T00:00:00Z", "usable_now": false]),
            grant(), grant(["paused": true]), grant(["resets_left": 0]),
            grant(["ends_at": "2000-01-01T00:00:00Z"]), grant(["starts_at": "2999-01-01T00:00:00Z"]),
            grant(["ends_at": "bad-date"]), grant(["starts_at": 1]), grant(["resets_left": -1]),
            grant(["resets_left": true]), grant(["resets_left": 1.5]), grant(["resets_total": 0]),
            ["resets_left": 1], NSNull()
        ]]
        SubscriptionProtocol.handler = { request in
            expect(request.httpMethod == "GET", "Inventory is read-only; never consume a reset")
            expect(request.url?.path == "/api/oauth/usage" && request.url?.query == "cedar_ember=1", "Opt into the observed reset inventory")
            expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20", "Preserve OAuth headers")
            expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("external") == true, "Identify this integration as external")
            expect(request.cachePolicy == .reloadIgnoringLocalCacheData, "Do not cache raw redemption handles")
            let isTeam = request.value(forHTTPHeaderField: "Authorization") == "Bearer team-fixture"
            return (200, [:], payload(isTeam ? ["eligible": true, "grants": [grant()]] : inventory, percent: isTeam ? 80 : 12))
        }
        let fileAccess = access()
        let snapshot = try await personal.fetch(using: fileAccess, interactive: false)
        expect(snapshot.windows.count == 2 && snapshot.bankedResets?.available().count == 3, "Count active unused grants, even when redemption is temporarily gated")
        expect(snapshot.bankedResets!.available().last! == nil, "Sort dated resets before resets with no reported expiry")
        let teamSnapshot = try await team.fetch(using: fileAccess, interactive: false)
        expect(teamSnapshot.windows.first?.percent == 80 && teamSnapshot.bankedResets?.available().count == 1, "Team windows and resets use only the team credential")
        let text = String(reflecting: snapshot)
        expect(!text.contains("private-redemption-handle") && !text.contains("private grant"), "Snapshot retains only display-safe reset information")
        expect(ProviderUsage(definition: personal.definition, snapshot: snapshot).summary.contains("3 banked resets"), "Diagnostics expose the live inventory")
        let expiry = Date(timeIntervalSince1970: 100)
        let retained = BankedResets(expirations: [expiry, nil])
        expect(retained.available(at: expiry.addingTimeInterval(-1)).count == 2 && retained.available(at: expiry).count == 1, "Hide expired resets between polls")

        for value: Any in [NSNull(), [:], ["eligible": false, "grants": []], ["eligible": 1, "grants": []],
                           ["eligible": true, "grants": "bad"], ["eligible": true, "grants": [["resets_left": 1]]],
                           ["eligible": true, "grants": [grant(["resets_left": 51])]],
                           ["eligible": true, "grants": Array(repeating: grant(), count: 201)],
                           ["eligible": true, "grants": [grant(["resets_left": 50]), grant()]]] {
            SubscriptionProtocol.handler = { _ in (200, [:], payload(value)) }
            let result = try await personal.fetch(using: fileAccess, interactive: false)
            expect(result.windows.first?.percent == 12 && result.bankedResets == nil, "Unsupported or malformed inventory does not break ordinary windows or invent zero resets")
        }
        SubscriptionProtocol.handler = { _ in (200, [:], payload(["eligible": true, "grants": []])) }
        let empty = try await personal.fetch(using: fileAccess, interactive: false)
        expect(empty.bankedResets?.available().count == 0, "Distinguish a reported empty inventory from unavailable inventory")

        try save("profiles/studio/.credentials.json", credentials("studio-fixture"))
        let studio = try ClaudeProfile(name: " Studio ", path: "~/profiles/studio", home: home)
        let alias = try ClaudeProfile(name: "Renamed", path: home.appendingPathComponent("profiles/./studio").path, home: home)
        expect(studio.name == "Studio" && studio.id == alias.id && studio.overlaps(alias), "A config folder is one stable identity")
        let suite = "low-signal-test-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(ClaudeProfile.load(home: home, defaults: defaults).map(\.id) == ["claude", "claude-team"], "Migrate existing profiles on first launch")
        ClaudeProfile.save([studio], defaults: defaults)
        expect(ClaudeProfile.load(home: home, defaults: defaults) == [studio], "Reopen the saved profile list without adding defaults again")
        ClaudeProfile.save([], defaults: defaults)
        expect(ClaudeProfile.load(home: home, defaults: defaults).isEmpty, "Removing every account persists across launches")

        SubscriptionProtocol.handler = { request in
            expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer studio-fixture", "Custom profiles only read their own credentials")
            return (200, [:], payload(percent: 80))
        }
        let providers = UsageProviders.configured(profiles: [studio])
        let client = UsageClient(providers: [], access: access())
        let results = await client.fetch(enabledIDs: [studio.id], force: true, interactiveProvider: studio.id, configuredProviders: providers)
        expect(results.first?.name == "Studio" && results.first?.windows.first?.percent == 80, "New accounts poll without restarting")
        try FileManager.default.removeItem(at: studio.directory.appendingPathComponent(".credentials.json"))
        SubscriptionProtocol.handler = { _ in fatalError("No network request without the selected profile's token") }
        for authorization in [nil, studio.id] {
            let missing = await client.fetch(enabledIDs: [studio.id], force: true, interactiveProvider: authorization, configuredProviders: providers)
            expect(missing.first?.error != nil && missing.first?.requiresAuthorization == false,
                   "Missing local credentials never fall back to another account or request authorization")
        }
        let upcoming = Int(Date().addingTimeInterval(3600).timeIntervalSince1970)
        try save("profiles/studio/low-signal-limits.json", [
            "five_hour": ["used_percentage": 71, "resets_at": upcoming],
            "seven_day": ["used_percentage": 30, "resets_at": 100]
        ])
        let local = await client.fetch(enabledIDs: [studio.id], force: true, configuredProviders: providers)
        expect(local.first?.windows.map(\.percent) == [71] && local.first?.snapshot.bankedResets == nil,
               "Read only this profile’s unexpired local limits, without an HTTP request")
        let removed = await client.fetch(enabledIDs: [studio.id], force: true, configuredProviders: UsageProviders.configured(profiles: []))
        expect(removed.isEmpty, "Removed accounts stop polling")

        for code in [400, 403] {
            var requests: [String?] = []
            SubscriptionProtocol.handler = { request in
                requests.append(request.url?.query)
                return (request.url?.query == nil ? 200 : code, [:], payload())
            }
            let result = try await personal.fetch(using: fileAccess, interactive: false)
            expect(requests.count == 2 && requests[0] == "cedar_ember=1" && requests[1] == nil, "Retry unsupported inventory once without the optional query")
            expect(result.windows.count == 2 && result.bankedResets == nil, "Fallback preserves ordinary subscription tracking")
        }
        for code in [401, 403, 429, 500] {
            var requests = 0
            SubscriptionProtocol.handler = { _ in
                requests += 1
                return (code, ["Retry-After": "600"], ["error": "Missing required scope user:profile private-redemption-handle"])
            }
            do {
                _ = try await personal.fetch(using: access(), interactive: false)
                expect(false, "Terminal HTTP errors must fail")
            } catch {
                expect(requests == 1 && !error.localizedDescription.contains("private-redemption-handle"), "No retry or secret disclosure for authorization, scope, rate-limit or server errors")
            }
        }

        // Optional and ordinary requests share backoff for one account, not across accounts.
        let clock = Date(timeIntervalSince1970: 1000)
        let transport = http(now: { clock })
        var httpCalls = 0
        SubscriptionProtocol.handler = { request in
            httpCalls += 1
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer limited-fixture"
                ? (429, ["Retry-After": "600"], [:]) : (200, [:], payload())
        }
        do {
            _ = try await transport.request("https://api.anthropic.com/api/oauth/usage?cedar_ember=1", token: "limited-fixture")
            expect(false, "First account is rate limited")
        } catch {}
        _ = try await transport.request("https://api.anthropic.com/api/oauth/usage", token: "healthy-fixture")
        do {
            _ = try await transport.request("https://api.anthropic.com/api/oauth/usage", token: "limited-fixture")
            expect(false, "Removing the optional query must not bypass backoff")
        } catch {}
        expect(httpCalls == 2, "One Claude account must not suppress the other's requests")
        // Keychain-only sign-ins, the macOS default for Claude Code.
        let keychainHome = home.appendingPathComponent("keychain-home")
        let keychainPersonal = ClaudeUsageProvider(configDirectory: keychainHome.appendingPathComponent(".claude").path)
        let keychainAccess = UsageAccess(home: keychainHome, environment: [:], http: http(), keychain: { _, _, _ in
            fatalError("Claude must never use in-process Keychain reads")
        }, command: access().command)
        let standard = ClaudeUsageProvider.keychainServices(for: keychainHome.appendingPathComponent(".claude"), home: keychainHome)
        expect(standard.first == "Claude Code-credentials" && standard.count == 2, "The default folder uses Claude Code's unsuffixed item first")
        let custom = ClaudeUsageProvider.keychainServices(for: URL(fileURLWithPath: "/Users/example/.claude-team"), home: URL(fileURLWithPath: "/Users/example"))
        expect(custom == ["Claude Code-credentials-73a7382e"], "Custom folders use the CLAUDE_CONFIG_DIR hash suffix")
        keychainItems = ["Claude Code-credentials": keychainValue("keychain-fixture", expiresAt: Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000)]
        SubscriptionProtocol.handler = { request in
            expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer keychain-fixture", "Use the Keychain token")
            return (200, [:], payload(percent: 42))
        }
        securityCalls = []
        let fromKeychain = try await keychainPersonal.fetch(using: keychainAccess, interactive: false)
        expect(fromKeychain.windows.first?.percent == 42 && securityCalls.count == 1, "Read a Keychain-only sign-in without a credentials file")
        keychainItems = ["Claude Code-credentials": keychainValue("keychain-fixture").utf8.map { String(format: "%02x", $0) }.joined()]
        expect(try await keychainPersonal.fetch(using: keychainAccess, interactive: false).windows.first?.percent == 42, "Decode hex-echoed values")
        keychainItems = ["Claude Code-credentials": keychainValue("stale-fixture", expiresAt: 1000)]
        SubscriptionProtocol.handler = { _ in fatalError("An expired token must not be sent") }
        do {
            _ = try await keychainPersonal.fetch(using: keychainAccess, interactive: false)
            expect(false, "Expired Keychain token fails")
        } catch {
            expect(error.localizedDescription.contains("expired"), "Explain that Claude Code must refresh its sign-in")
        }
        let teamDirectory = keychainHome.appendingPathComponent(".claude-team")
        let keychainTeam = ClaudeUsageProvider(id: "claude-team", name: "Team", configDirectory: teamDirectory.path)
        keychainItems = [ClaudeUsageProvider.keychainServices(for: teamDirectory, home: keychainHome)[0]: keychainValue("team-keychain-fixture"),
                         "Claude Code-credentials": keychainValue("personal-keychain-fixture")]
        SubscriptionProtocol.handler = { request in
            expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer team-keychain-fixture", "Never borrow the default account's token")
            return (200, [:], payload(percent: 7))
        }
        expect(try await keychainTeam.fetch(using: keychainAccess, interactive: false).windows.first?.percent == 7, "Team reads its own suffixed item")
        print("Claude subscription tests passed (no real credentials or resets used)")
    }
}
