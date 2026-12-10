import Foundation

struct AntigravityUsageProvider: UsageProvider {
    let definition: ProviderDefinition
    private let profileHome: URL?
    private let backoff: RateLimitGate
    private let systemPaths: [URL]

    init(profile: SubscriptionProfile? = nil,
         systemPaths: [URL] = [URL(fileURLWithPath: "/opt/homebrew/bin/agy"), URL(fileURLWithPath: "/usr/local/bin/agy")],
         now: @escaping () -> Date = Date.init) {
        profileHome = profile?.directory
        definition = ProviderDefinition(id: profile?.id ?? "antigravity", name: profile?.name ?? "Antigravity CLI",
                                        symbol: "sparkles", accent: .cobalt, pollInterval: 300, groupID: "antigravity")
        self.systemPaths = systemPaths
        self.backoff = RateLimitGate(now: now)
    }

    func fetch(using access: UsageAccess, interactive: Bool) async throws -> UsageSnapshot {
        guard let executable = resolveExecutable(using: access) else {
            throw UsageError.message("Antigravity CLI (agy) not found")
        }
        if let retry = await backoff.check() {
            throw UsageError.message("Rate limited. Retrying after \(retry.formatted(date: .omitted, time: .shortened)).")
        }
        var environment = access.environment
        if let profileHome {
            var folder = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: profileHome.path, isDirectory: &folder), folder.boolValue else {
                throw UsageError.credentialsUnavailable("No isolated Antigravity home folder")
            }
            // Custom accounts must not inherit global OAuth/API overrides or use a shared Keychain entry.
            environment = environment.filter { ["PATH", "LANG", "LC_ALL", "TMPDIR"].contains($0.key) }
            environment["XDG_CONFIG_HOME"] = profileHome.appendingPathComponent(".config").path
            environment["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "true"
        }
        environment["HOME"] = (profileHome ?? access.home).path
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        environment["NO_COLOR"] = "1"
        environment["TERM"] = "dumb"

        let result: CommandResult
        do {
            let arguments = profileHome == nil ? ["-p", "/usage", "--output-format", "json"] : ["usage", "--json"]
            result = try await access.command(executable, arguments, environment, 20)
        } catch UsageError.commandTimedOut {
            throw UsageError.message("Antigravity CLI timed out while checking usage. Try again later.")
        }

        if result.exitCode != 0 {
            let text = [String(data: result.stderr, encoding: .utf8), String(data: result.stdout, encoding: .utf8)]
                .compactMap { $0 }
                .joined(separator: "\n")
            throw await sanitizedFailure(from: text, exitCode: result.exitCode)
        }

        guard let json = Self.decodeJSON(result.stdout) else {
            throw UsageError.message("Unrecognized Antigravity usage response")
        }
        if let status = json["status"] as? String, status != "SUCCESS" {
            let detail = [(json["error"] as? String), (json["response"] as? String), String(data: result.stderr, encoding: .utf8)]
                .compactMap { $0 }
                .joined(separator: "\n")
            throw await sanitizedFailure(from: detail, exitCode: nil)
        }

        return try Self.parseUsage(json)
    }

    func resolveExecutable(using access: UsageAccess) -> URL? {
        var candidates: [URL] = []
        if let explicit = access.environment["ANTIGRAVITY_CLI_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            candidates.append(URL(fileURLWithPath: explicit))
        }
        if let path = access.environment["PATH"], !path.isEmpty {
            for entry in path.split(separator: ":").map(String.init) where !entry.isEmpty {
                candidates.append(URL(fileURLWithPath: entry).appendingPathComponent("agy"))
            }
        }
        for relative in [".local/bin/agy",
                         ".local/share/mise/installs/agy/latest/agy",
                         ".local/share/mise/shims/agy",
                         ".antigravity/bin/agy",
                         ".gemini/antigravity-cli/bin/agy"] {
            candidates.append(access.home.appendingPathComponent(relative))
        }
        candidates.append(contentsOf: systemPaths)

        let fm = FileManager.default
        return candidates.first { url in
            var isDirectory = ObjCBool(false)
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && fm.isExecutableFile(atPath: url.path)
        }
    }

    private func sanitizedFailure(from text: String, exitCode: Int32?) async -> UsageError {
        let lower = text.lowercased()
        if lower.contains("429") || lower.contains("rate limit") || lower.contains("resource_exhausted") || lower.contains("too many requests") {
            await backoff.record(seconds: 300)
            return UsageError.message("Rate limited. Pausing checks for at least 5 minutes.")
        }
        if lower.contains("not logged in") || lower.contains("unauthenticated") || lower.contains("login")
            || lower.contains("sign in") || lower.contains("auth") || lower.contains("keyring") || lower.contains("401") {
            return UsageError.message("Sign in with agy in your terminal to check Antigravity usage.")
        }
        if let exitCode {
            return UsageError.message("Antigravity CLI usage check failed (exit \(exitCode)). Try again later.")
        }
        return UsageError.message("Antigravity CLI usage check failed. Try again later.")
    }

    private static func decodeJSON(_ data: Data) -> [String: Any]? {
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        if let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            return json
        }
        for line in text.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{") else { continue }
            if let json = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] {
                return json
            }
        }
        return nil
    }

    private static func parseUsage(_ json: [String: Any]) throws -> UsageSnapshot {
        guard let command = json["command"] as? [String: Any],
              (command["name"] as? String) == "usage",
              let data = command["data"] as? [String: Any] else {
            throw UsageError.message("Unrecognized Antigravity usage response")
        }
        if data["groups"] is NSNull {
            return UsageSnapshot(message: "No Antigravity quota windows reported for this account.")
        }
        guard let groups = data["groups"] as? [[String: Any]] else {
            throw UsageError.message("Unrecognized Antigravity usage response")
        }

        var windows: [WindowUsage] = []
        var hadBuckets = false
        for group in groups {
            let rawName = (group["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let groupName = rawName?.isEmpty == false ? rawName : nil
            let buckets: [[String: Any]]
            if let rawBuckets = group["buckets"] {
                if rawBuckets is NSNull { continue }
                guard let typed = rawBuckets as? [[String: Any]] else {
                    throw UsageError.message("Unrecognized Antigravity usage response")
                }
                buckets = typed
            } else {
                buckets = []
            }
            if !buckets.isEmpty { hadBuckets = true }

            var parsed: [(rank: Int, index: Int, window: WindowUsage)] = []
            for (index, bucket) in buckets.enumerated() {
                guard let rawFraction = bucket["remaining_fraction"], !(rawFraction is NSNull) else { continue }
                guard let remaining = fraction(rawFraction) else {
                    throw UsageError.message("Unrecognized Antigravity usage response")
                }
                let rawWindow = (bucket["window"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let (title, rank) = windowDescriptor(rawWindow, fallbackName: bucket["name"] as? String)
                let rawID = (bucket["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = (rawID?.isEmpty == false ? rawID! : "\(groupName ?? "group"):\(rawWindow):\(index)")
                let usedPercent = max(0, min(100, (1.0 - remaining) * 100.0))
                let window = WindowUsage(id: id, title: title, percent: usedPercent,
                                         reset: UsageAccess.date(bucket["reset_time"]), group: groupName)
                parsed.append((rank, index, window))
            }
            parsed.sort { $0.rank == $1.rank ? $0.index < $1.index : $0.rank < $1.rank }
            windows.append(contentsOf: parsed.map(\.window))
        }

        if windows.isEmpty {
            if hadBuckets {
                throw UsageError.message("Unrecognized Antigravity usage response")
            }
            return UsageSnapshot(message: "No Antigravity quota windows reported for this account.")
        }
        return UsageSnapshot(windows: windows)
    }

    private static func windowDescriptor(_ rawWindow: String, fallbackName: String?) -> (title: String, rank: Int) {
        switch rawWindow.lowercased() {
        case "5h": return ("5 hours", 0)
        case "daily": return ("Daily", 1)
        case "weekly": return ("Weekly", 2)
        case "monthly": return ("Monthly", 3)
        default:
            let fallback = fallbackName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let fallback, !fallback.isEmpty { return (fallback, 4) }
            if !rawWindow.isEmpty { return (rawWindow.capitalized, 4) }
            return ("Quota", 4)
        }
    }

    private static func fraction(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite,
              number.doubleValue >= 0,
              number.doubleValue <= 1 else { return nil }
        return number.doubleValue
    }
}

private actor RateLimitGate {
    private var retryAfter: Date?
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func check() -> Date? {
        guard let retryAfter, retryAfter > now() else { return nil }
        return retryAfter
    }

    func record(seconds: TimeInterval) {
        let delay = seconds.isFinite ? max(300, seconds) : 300
        let candidate = now().addingTimeInterval(delay)
        if let existing = retryAfter, existing > candidate { return }
        retryAfter = candidate
    }
}
