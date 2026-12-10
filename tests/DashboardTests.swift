import Foundation

private final class ProfileProtocol: URLProtocol {
    static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        let payload: String
        switch request.url?.host {
        case "chatgpt.com":
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer codex-extra")
            payload = #"{"rate_limit":{"primary_window":{"limit_window_seconds":18000,"used_percent":23}}}"#
        case "api.mistral.ai":
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer vibe-extra")
            payload = #"{"vibe_budget":{"initial_budget":150,"usage_percentage":42,"currency":"USD"}}"#
        default: fatalError("Unexpected request")
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct DashboardTests {
    static func main() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "dashboard-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            try? FileManager.default.removeItem(at: home)
            defaults.removePersistentDomain(forName: suite)
        }
        var layout = DashboardLayout.load(defaults)
        layout.movePage(.activity, by: -1)
        layout.hiddenPages.insert(DashboardLayout.Page.activity.id)
        layout.moveCard(.vibe, by: -1)
        layout.hiddenCards.insert(SubscriptionKind.codex.id)
        layout.save(to: defaults)
        layout = DashboardLayout.load(defaults)
        precondition(layout.visiblePages == [.limits] && layout.orderedPages == [.activity, .limits])
        precondition(layout.orderedCards == [.claude, .vibe, .codex, .antigravity, .opencode] && layout.hiddenCards == ["codex"])
        layout.hiddenPages.remove(DashboardLayout.Page.activity.id)
        precondition(layout.visiblePages == [.activity, .limits])

        func profile(_ kind: SubscriptionKind) throws -> SubscriptionProfile {
            let profile = try SubscriptionProfile(kind: kind, name: "Work", path: "~/profiles/\(kind.id)", home: home)
            try FileManager.default.createDirectory(at: profile.directory, withIntermediateDirectories: true)
            return profile
        }
        let codex = try profile(.codex), vibe = try profile(.vibe), agy = try profile(.antigravity)
        SubscriptionProfile.save([codex, vibe, agy], to: defaults)
        let saved = SubscriptionProfile.load(defaults)
        precondition(saved.map(\.id) == [codex.id, vibe.id, agy.id])
        try Data(#"{"tokens":{"access_token":"codex-extra"}}"#.utf8).write(to: codex.directory.appendingPathComponent("auth.json"))
        let dotenv = vibe.directory.appendingPathComponent(".env")
        try Data("MISTRAL_API_KEY=vibe-extra\n".utf8).write(to: dotenv)
        let executable = home.appendingPathComponent("agy")
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProfileProtocol.self]
        let access = UsageAccess(home: home, environment: ["ANTIGRAVITY_CLI_PATH": executable.path, "MISTRAL_API_KEY": "wrong", "AGY_ACCOUNT": "wrong"],
                                 http: UsageHTTPClient(configuration: config), keychain: { _, _, _ in fatalError("Custom profiles must not use Keychain") },
                                 command: { url, args, env, _ in
            precondition(url == executable && args == ["usage", "--json"])
            precondition(env["HOME"] == agy.directory.path && env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] == "true" && env["AGY_ACCOUNT"] == nil)
            return CommandResult(exitCode: 0, stdout: Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#.utf8), stderr: Data())
        })
        let providers = UsageProviders.configured(profiles: [], extras: saved)
        let client = UsageClient(providers: providers, access: access)
        let cx = await client.fetch(enabledIDs: [codex.id])
        let vb = await client.fetch(enabledIDs: [vibe.id])
        let ag = await client.fetch(enabledIDs: [agy.id])
        precondition(cx.first?.windows.first?.percent == 23 && vb.first?.windows.first?.percent == 42)
        precondition(ag.first?.error == nil && ag.count == 1)
        precondition(LimitsGroup.grouped(cx + vb + ag).map(\.name) == ["ChatGPT / Codex", "Mistral Vibe", "Antigravity CLI"])
        try FileManager.default.removeItem(at: dotenv)
        let unconfigured = await client.fetch(enabledIDs: [vibe.id], force: true, interactiveProvider: vibe.id)
        precondition(unconfigured.first?.error != nil && unconfigured.first?.requiresAuthorization == false)
        precondition(ProfileProtocol.requests == 2)
        print("Dashboard layout and subscription isolation tests passed")
    }
}
