import Foundation
import CryptoKit

struct ClaudeUsageProvider: UsageProvider {
    let definition: ProviderDefinition
    private let configDirectory: String
    private static let usageEndpoint = "https://api.anthropic.com/api/oauth/usage"

    init(profile: ClaudeProfile) {
        self.init(id: profile.id, name: profile.name, configDirectory: profile.directory.path)
    }

    init(id: String = "claude", name: String = "Personal", configDirectory: String = ".claude") {
        self.configDirectory = configDirectory
        definition = ProviderDefinition(id: id, name: name, symbol: "sparkle", accent: .copper,
            pollInterval: 120, usageURL: URL(string: "https://claude.ai/settings/usage"), groupID: "claude-code")
    }

    func fetch(using access: UsageAccess, interactive _: Bool) async throws -> UsageSnapshot {
        let directory = configDirectory.hasPrefix("/") ? URL(fileURLWithPath: configDirectory, isDirectory: true)
            : access.home.appendingPathComponent(configDirectory, isDirectory: true)
        let now = Date()
        var found = Self.token(in: access.jsonFile(directory.appendingPathComponent(".credentials.json")), now: now)
        if found?.isValid != true {
            // macOS sign-ins live in the login Keychain rather than .credentials.json.
            for service in Self.keychainServices(for: directory, home: access.home) {
                guard let candidate = Self.token(in: await Self.keychainCredentials(service: service, access: access), now: now)
                else { continue }
                found = candidate
                if case .valid = candidate { break }
            }
        }
        guard case .valid(let token)? = found else {
            let file = directory.appendingPathComponent("low-signal-limits.json")
            if let local = Self.localSnapshot(access.jsonFile(file), now: now) { return local }
            if found == .expired {
                throw UsageError.credentialsUnavailable("Claude Code sign-in expired. Open Claude Code to refresh it.")
            }
            throw UsageError.credentialsUnavailable("Sign in with Claude Code to see limits")
        }
        let json: [String: Any]
        do {
            // Optional, undocumented read-only inventory; see research/claude-banked-resets.md.
            json = try await access.http.request(Self.usageEndpoint + "?cedar_ember=1", token: token, headers: [
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-cli/2.1.0 (external, LowSignalUsage/1.0)"
            ])
        } catch UsageError.http(let status, _, let missingScope) where [400, 403].contains(status) && !missingScope {
            // Unsupported inventory must not break ordinary subscription windows.
            try Task.checkCancellation()
            json = try await access.http.request(Self.usageEndpoint, token: token, headers: [
                "anthropic-beta": "oauth-2025-04-20", "User-Agent": "LowSignalUsage/1.0"
            ])
        }
        let windows = [("five_hour", "5 hours"), ("seven_day", "Weekly")].compactMap { key, title -> WindowUsage? in
            guard let window = json[key] as? [String: Any], let percent = UsageAccess.percent(window["utilization"]) else { return nil }
            return WindowUsage(id: key, title: title, percent: percent, reset: UsageAccess.date(window["resets_at"]))
        }
        return UsageSnapshot(windows: windows, bankedResets: Self.resetInventory(json["cedar_ember"], now: Date()))
    }

    static func localSnapshot(_ json: [String: Any]?, now: Date) -> UsageSnapshot? {
        let windows = [("five_hour", "5 hours"), ("seven_day", "Weekly")].compactMap { key, title -> WindowUsage? in
            guard let entry = json?[key] as? [String: Any],
                  let percent = UsageAccess.percent(entry["used_percentage"]),
                  let seconds = UsageAccess.percent(entry["resets_at"]) else { return nil }
            let reset = Date(timeIntervalSince1970: seconds)
            guard reset > now else { return nil }
            return WindowUsage(id: key, title: title, percent: percent, reset: reset)
        }
        return windows.isEmpty ? nil : UsageSnapshot(windows: windows, message: "Last reported by Claude Code")
    }

    enum Token: Equatable {
        case valid(String), expired
        var isValid: Bool { if case .valid = self { return true } else { return false } }
    }

    private static func token(in json: [String: Any]?, now: Date) -> Token? {
        guard let oauth = json?["claudeAiOauth"] as? [String: Any],
              let value = oauth["accessToken"] as? String, !value.isEmpty else { return nil }
        // Claude Code refreshes its own token; never rotate it here, or the CLI is signed out.
        if let expiry = UsageAccess.percent(oauth["expiresAt"]), expiry > 0,
           Date(timeIntervalSince1970: expiry / 1000) <= now { return .expired }
        return .valid(value)
    }

    /// Claude Code names its Keychain item after the config folder it was launched with:
    /// the plain name for the default `~/.claude`, and a short SHA-256 suffix of the
    /// folder path whenever `CLAUDE_CONFIG_DIR` is set.
    static func keychainServices(for directory: URL, home: URL) -> [String] {
        let path = directory.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let suffixed = "Claude Code-credentials-" + digest.prefix(8)
        let standard = home.appendingPathComponent(".claude", isDirectory: true).standardizedFileURL.path
        return path == standard ? ["Claude Code-credentials", suffixed] : [suffixed]
    }

    /// Reads through `/usr/bin/security`: Claude Code writes the item with that tool, so its
    /// access list already trusts it and no Keychain dialog appears. The secret stays in memory.
    private static func keychainCredentials(service: String, access: UsageAccess) async -> [String: Any]? {
        guard let result = try? await access.command(URL(fileURLWithPath: "/usr/bin/security"),
                                                     ["find-generic-password", "-s", service, "-w"], [:], 5),
              result.exitCode == 0,
              var text = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        // Values stored with `-X` may be echoed back as hex.
        if !text.hasPrefix("{"), text.count.isMultiple(of: 2), text.allSatisfy(\.isHexDigit) {
            var bytes = Data(capacity: text.count / 2)
            var index = text.startIndex
            while index < text.endIndex {
                let next = text.index(index, offsetBy: 2)
                guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
                bytes.append(byte); index = next
            }
            text = String(data: bytes, encoding: .utf8) ?? ""
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func resetInventory(_ value: Any?, now: Date) -> BankedResets? {
        guard let inventory = value as? [String: Any], boolean(inventory["eligible"]) == true,
              let grants = inventory["grants"] as? [Any], grants.count <= 200 else { return nil }
        var expirations: [Date?] = []
        var recognized = grants.isEmpty
        for case let grant as [String: Any] in grants {
            guard let paused = boolean(grant["paused"]), let remaining = integer(grant["resets_left"]) else { continue }
            if let total = grant["resets_total"], !(total is NSNull) {
                guard let total = integer(total), total >= remaining else { continue }
            }
            var bounds: [String: Date] = [:]
            var valid = true
            for key in ["starts_at", "ends_at"] {
                guard let raw = grant[key], !(raw is NSNull) else { continue }
                guard let text = raw as? String, let date = UsageAccess.date(text) else { valid = false; break }
                bounds[key] = date
            }
            guard valid else { continue }
            recognized = true
            guard !paused, remaining > 0, bounds["starts_at"].map({ $0 <= now }) ?? true,
                  bounds["ends_at"].map({ $0 > now }) ?? true else { continue }
            guard remaining <= 50 - expirations.count else { return nil }
            // usable_now gates redemption, not whether an unused reset is banked.
            // IDs, labels and other redemption data never leave the raw response.
            expirations.append(contentsOf: repeatElement(bounds["ends_at"], count: Int(remaining)))
        }
        return recognized ? BankedResets(expirations: expirations) : nil
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite,
              value.doubleValue >= 0, value.doubleValue < Double(Int64.max),
              value.doubleValue.rounded(.towardZero) == value.doubleValue else { return nil }
        return value.int64Value
    }
}
