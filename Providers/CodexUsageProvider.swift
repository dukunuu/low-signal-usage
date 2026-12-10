import Foundation

struct CodexUsageProvider: UsageProvider {
    let definition: ProviderDefinition
    private let directory: URL?

    init(profile: SubscriptionProfile? = nil) {
        directory = profile?.directory
        definition = ProviderDefinition(id: profile?.id ?? "codex", name: profile?.name ?? "Codex",
                                        symbol: "terminal", accent: .teal, pollInterval: 60, groupID: "codex")
    }

    func fetch(using access: UsageAccess, interactive: Bool) async throws -> UsageSnapshot {
        let home = directory ?? access.environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? access.home.appendingPathComponent(".codex")
        guard let tokens = access.jsonFile(home.appendingPathComponent("auth.json"))?["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String, !token.isEmpty else {
            throw UsageError.message("No file-backed Codex sign-in for this account")
        }
        var headers: [String: String] = [:]
        if let account = tokens["account_id"] as? String { headers["ChatGPT-Account-Id"] = account }
        let json = try await access.http.request("https://chatgpt.com/backend-api/wham/usage", token: token, headers: headers)
        let limits = json["rate_limit"] as? [String: Any] ?? [:]
        let windows = ["primary_window", "secondary_window"].compactMap { key -> WindowUsage? in
            guard let window = limits[key] as? [String: Any],
                  let seconds = window["limit_window_seconds"] as? Double,
                  let percent = UsageAccess.percent(window["used_percent"]) else { return nil }
            let title: String
            if seconds == 18000 { title = "5 hours" }
            else if seconds == 604800 { title = "Weekly" }
            else { return nil }
            return WindowUsage(id: key, title: title, percent: percent, reset: UsageAccess.date(window["reset_at"]))
        }
        return UsageSnapshot(windows: windows)
    }
}
