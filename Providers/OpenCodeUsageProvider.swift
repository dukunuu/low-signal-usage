import Foundation

// OpenCode Go plan limits. The endpoint is undocumented: it is the one OpenCode's
// own Go limit tooling uses, and it reports percentages only (no dollar amounts).
struct OpenCodeUsageProvider: UsageProvider {
    static let endpoint = "https://opencode.ai/zen/go/v1/usage"
    let definition: ProviderDefinition
    private let directory: URL?

    init(profile: SubscriptionProfile? = nil) {
        directory = profile?.directory
        definition = ProviderDefinition(id: profile?.id ?? "opencode", name: profile?.name ?? "OpenCode Go",
                                        symbol: "chevron.left.forwardslash.chevron.right", accent: .teal,
                                        pollInterval: 120, groupID: "opencode")
    }

    func fetch(using access: UsageAccess, interactive: Bool) async throws -> UsageSnapshot {
        let keys = credentials(using: access)
        guard !keys.isEmpty else {
            throw UsageError.credentialsUnavailable(directory == nil
                ? "Add an OpenCode API key in Pi (/login) or set OPENCODE_API_KEY to view limits"
                : "No OpenCode API key in this folder’s auth.json")
        }
        // A Zen-only key is valid but has no Go plan (403); try every saved key first.
        var lastStatus = 0
        for key in keys {
            do {
                let json = try await access.http.request(Self.endpoint, token: key, headers: ["User-Agent": "low-signal-usage"])
                return try Self.snapshot(json)
            } catch UsageError.http(let status, _, _) where status == 401 || status == 403 {
                lastStatus = status
            }
        }
        if lastStatus == 403 { return UsageSnapshot(message: "No OpenCode Go plan on this API key. Zen pay-as-you-go balances aren’t reported.") }
        throw UsageError.message("OpenCode rejected the saved API key. Create a new key and sign in to Pi again.")
    }

    static func snapshot(_ json: [String: Any]) throws -> UsageSnapshot {
        guard let usage = json["usage"] as? [String: Any] else { throw UsageError.message("Unrecognized OpenCode usage response") }
        var limited: [String] = []
        let windows = [("rolling", "5 hours"), ("weekly", "Weekly"), ("monthly", "Monthly")].compactMap { key, title -> WindowUsage? in
            guard let window = usage[key] as? [String: Any], let percent = UsageAccess.percent(window["percent"]) else { return nil }
            if let status = window["status"] as? String, status != "ok" { limited.append(title) }
            return WindowUsage(id: key, title: title, percent: percent, reset: resetDate(window["resetsAt"]))
        }
        guard !windows.isEmpty else { throw UsageError.message("Unrecognized OpenCode usage response") }
        let message = limited.isEmpty ? nil : "Rate limited: \(limited.joined(separator: ", ")) limit reached."
        return UsageSnapshot(windows: windows, message: message)
    }

    // ISO 8601 strings, or epoch seconds/milliseconds.
    private static func resetDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
            let seconds = number.doubleValue > 100_000_000_000 ? number.doubleValue / 1000 : number.doubleValue
            return Date(timeIntervalSince1970: seconds)
        }
        return UsageAccess.date(value)
    }

    // Keys are read only from files and the environment; shell-command keys ("!cmd") are never run.
    private func credentials(using access: UsageAccess) -> [String] {
        var keys: [String] = []
        func add(_ value: String?) {
            guard let key = value?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
                  !key.hasPrefix("!"), !keys.contains(key) else { return }
            keys.append(key)
        }
        func addAuth(_ url: URL) {
            guard let auth = access.jsonFile(url) else { return }
            for provider in ["opencode-go", "opencode"] {
                // Pi saves {"type":"api_key","key":…}; OpenCode saves {"type":"api","key":…}.
                add((auth[provider] as? [String: Any])?["key"] as? String)
            }
        }
        if let directory {
            addAuth(directory.appendingPathComponent("auth.json"))
            return keys
        }
        let piAgent = access.environment["PI_CODING_AGENT_DIR"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? access.home.appendingPathComponent(".pi/agent")
        addAuth(piAgent.appendingPathComponent("auth.json"))
        add(access.environment["OPENCODE_API_KEY"])
        let dataHome = access.environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? access.home.appendingPathComponent(".local/share")
        addAuth(dataHome.appendingPathComponent("opencode/auth.json"))
        return keys
    }
}
