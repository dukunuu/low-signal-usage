import Foundation
import Security
import LocalAuthentication
import CryptoKit

// Provider-reported monetary allowance, never derived from local token costs.
struct PlanAllowance {
    let total: Double
    let used: Double
    let currency: String

    init?(total: Double, usedPercentage: Double, currency: String) {
        let code = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let used = total * (usedPercentage / 100)
        guard total.isFinite, total > 0, usedPercentage.isFinite, usedPercentage >= 0,
              used.isFinite, Locale.commonISOCurrencyCodes.contains(code) else { return nil }
        self.total = total; self.used = used; self.currency = code
    }

    var remaining: Double { max(0, total - used) }
    var overage: Double { max(0, used - total) }
    var formattedTotal: String { total.formatted(.currency(code: currency)) }
    var formattedUsed: String { used.formatted(.currency(code: currency)) }
    var formattedRemaining: String { remaining.formatted(.currency(code: currency)) }
    var formattedOverage: String { overage.formatted(.currency(code: currency)) }
    var summary: String { "\(formattedRemaining) left of \(formattedTotal) \(currency)" }
}

struct WindowUsage: Identifiable {
    let id: String
    let title: String
    let percent: Double
    let reset: Date?
    var allowance: PlanAllowance? = nil
    var group: String? = nil
    // Keep over-budget percentages visible; clamp only the progress bar.
    var progress: Double { min(100, max(0, percent)) / 100 }
    var percentage: String { max(0, percent).formatted(.number.precision(.fractionLength(0))) + "%" }
}

// Display-only inventory. Never retain redemption handles or raw grant records.
struct BankedResets {
    let expirations: [Date?]

    func available(at date: Date = Date()) -> [Date?] {
        expirations.filter { $0.map { $0 > date } ?? true }
            .sorted { ($0 ?? .distantFuture) < ($1 ?? .distantFuture) }
    }
}

struct UsageSnapshot {
    var windows: [WindowUsage] = []
    var message: String? = nil
    var bankedResets: BankedResets? = nil
}

enum ProviderAccent { case copper, teal, violet, cobalt }

struct ProviderDefinition: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let accent: ProviderAccent
    let pollInterval: TimeInterval
    var authorizationTitle: String? = nil
    var usageURL: URL? = nil
    var groupID: String? = nil
}

struct ProviderUsage: Identifiable {
    let definition: ProviderDefinition
    var snapshot = UsageSnapshot()
    var error: String?
    var updated: Date?
    var requiresAuthorization = false
    var id: String { definition.id }
    var name: String { definition.name }
    var windows: [WindowUsage] { snapshot.windows }
    var summary: String {
        if let error { return error }
        var details = windows.map { window in
            let label = window.group.map { "\($0) (\(window.title))" } ?? window.title
            let money = window.allowance.map { " · \($0.summary)" } ?? ""
            return "\(label): \(window.percentage) used\(money)"
        }
        if let resets = snapshot.bankedResets {
            let count = resets.available().count
            details.append("\(count) banked reset\(count == 1 ? "" : "s")")
        }
        return details.isEmpty ? (snapshot.message ?? (updated == nil ? "Checking…" : "No supported windows reported"))
            : details.joined(separator: ", ")
    }
}

// Group presentation only. Account credentials, polling and preferences stay separate.
struct LimitsGroup: Identifiable {
    let id: String
    let name: String
    let accounts: [ProviderUsage]
    var needsAttention: Bool { accounts.contains { $0.error != nil || $0.windows.contains { $0.percent >= 90 } } }

    func account(preferredID: String) -> ProviderUsage? {
        accounts.first { $0.id == preferredID } ?? accounts.first
    }

    static func grouped(_ states: [ProviderUsage]) -> [LimitsGroup] {
        var order: [String] = []
        var accounts: [String: [ProviderUsage]] = [:]
        for state in states {
            let id = state.definition.groupID ?? state.id
            if accounts[id] == nil { order.append(id) }
            accounts[id, default: []].append(state)
        }
        return order.map { id in
            let name = SubscriptionKind(rawValue: id)?.title ?? accounts[id]!.first!.name
            return LimitsGroup(id: id, name: name, accounts: accounts[id]!)
        }
    }
}

extension ProviderUsage {
    func merging(_ update: ProviderUsage) -> ProviderUsage {
        guard update.id == id else { return self }
        guard update.error != nil, updated != nil else { return update }
        var retained = update
        retained.snapshot = snapshot
        retained.updated = updated
        return retained
    }
}

enum UsageError: LocalizedError {
    case message(String)
    case credentialsUnavailable(String)
    case http(status: Int, message: String, missingProfileScope: Bool)
    case commandTimedOut
    var errorDescription: String? {
        switch self {
        case .message(let text), .credentialsUnavailable(let text), .http(_, let text, _): return text
        case .commandTimedOut: return "Command timed out. Try again later."
        }
    }
}

// A provider owns its credentials, response shape and presentation metadata.
// Polling, HTTP policy, diagnostics and views don't need provider-specific branches.
protocol UsageProvider {
    var definition: ProviderDefinition { get }
    func fetch(using access: UsageAccess, interactive: Bool) async throws -> UsageSnapshot
}

enum UsageProviders {
    static let all = configured(home: FileManager.default.homeDirectoryForCurrentUser)
    static var definitions: [ProviderDefinition] { all.map(\.definition) }
    static let builtIn: [any UsageProvider] = [CodexUsageProvider(), VibeUsageProvider(), AntigravityUsageProvider(), OpenCodeUsageProvider()]

    static func configured(home: URL) -> [any UsageProvider] { configured(profiles: ClaudeProfile.initial(home: home)) }

    static func configured(profiles: [ClaudeProfile], extras: [SubscriptionProfile] = []) -> [any UsageProvider] {
        let additional: [any UsageProvider] = extras.compactMap { profile in
            switch profile.kind {
            case .claude: return nil
            case .codex: return CodexUsageProvider(profile: profile)
            case .vibe: return VibeUsageProvider(profile: profile)
            case .antigravity: return AntigravityUsageProvider(profile: profile)
            case .opencode: return OpenCodeUsageProvider(profile: profile)
            }
        }
        return profiles.map { ClaudeUsageProvider(profile: $0) } + builtIn + additional
    }
}

struct CommandResult {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

struct UsageAccess {
    let home: URL
    let environment: [String: String]
    let http: UsageHTTPClient
    let keychain: (_ service: String, _ account: String?, _ interactive: Bool) -> Data?
    let command: (_ executable: URL, _ arguments: [String], _ environment: [String: String], _ timeout: TimeInterval) async throws -> CommandResult
    private static let keychainLock = NSLock()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         http: UsageHTTPClient = UsageHTTPClient(),
         keychain: @escaping (String, String?, Bool) -> Data? = UsageAccess.readKeychain,
         command: @escaping (URL, [String], [String: String], TimeInterval) async throws -> CommandResult = UsageAccess.runCommand) {
        self.home = home; self.environment = environment; self.http = http; self.keychain = keychain; self.command = command
    }

    func jsonFile(_ path: String) -> [String: Any]? {
        jsonFile(home.appendingPathComponent(path))
    }

    func jsonFile(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func readKeychain(service: String, account: String?, interactive: Bool) -> Data? {
        readKeychain(service: service, account: account, interactive: interactive, copyMatching: SecItemCopyMatching)
    }

    // Keep the Security boundary injectable so tests never read real credentials.
    static func readKeychain(service: String, account: String?, interactive: Bool,
                             copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus) -> Data? {
        // LAContext alone does not suppress legacy login-Keychain ACL dialogs.
        // This legacy policy is process-wide: serialize all reads, including
        // explicit authorization, and restore it before releasing the lock.
        keychainLock.lock()
        defer { keychainLock.unlock() }
        var previous = DarwinBoolean(false)
        if !interactive {
            guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return nil }
        }
        defer {
            if !interactive { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let account { query[kSecAttrAccount as String] = account }
        let context = LAContext()
        context.interactionNotAllowed = !interactive
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        guard copyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func date(_ value: Any?) -> Date? {
        if let seconds = value as? Double, seconds.isFinite { return Date(timeIntervalSince1970: seconds) }
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    static func percent(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else { return nil }
        return max(0, number.doubleValue)
    }

    static func runCommand(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval) async throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        final class State: @unchecked Sendable {
            let lock = NSLock()
            var timedOut = false
            var terminated = false
            var cancelled = false
            var resumed = false
            var stdout = Data()
            var stderr = Data()
            var continuation: CheckedContinuation<CommandResult, Error>?
            var timeoutItem: DispatchWorkItem?
            var killItem: DispatchWorkItem?
        }

        let state = State()
        let group = DispatchGroup()
        let maxBytes = 2 * 1024 * 1024

        func drain(_ handle: FileHandle, intoStdout: Bool) {
            DispatchQueue.global(qos: .utility).async {
                defer {
                    try? handle.close()
                    group.leave()
                }
                while let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty {
                    state.lock.lock()
                    if intoStdout {
                        if state.stdout.count < maxBytes {
                            state.stdout.append(chunk.prefix(maxBytes - state.stdout.count))
                        }
                    } else if state.stderr.count < maxBytes {
                        state.stderr.append(chunk.prefix(maxBytes - state.stderr.count))
                    }
                    state.lock.unlock()
                }
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.lock.lock()
                if Task.isCancelled || state.cancelled {
                    state.resumed = true
                    state.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                state.continuation = continuation
                state.lock.unlock()

                group.enter()
                group.enter()
                group.enter()

                process.terminationHandler = { _ in group.leave() }

                let timeoutWork = DispatchWorkItem {
                    state.lock.lock()
                    let shouldTerminate = !state.resumed && !state.terminated
                    if shouldTerminate {
                        state.timedOut = true
                        state.terminated = true
                    }
                    state.lock.unlock()
                    guard shouldTerminate else { return }
                    if process.isRunning {
                        process.terminate()
                        let pid = process.processIdentifier
                        let killWork = DispatchWorkItem {
                            if process.isRunning && pid > 0 { kill(pid, SIGKILL) }
                        }
                        state.lock.lock()
                        state.killItem = killWork
                        state.lock.unlock()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: killWork)
                    }
                }
                state.lock.lock()
                state.timeoutItem = timeoutWork
                state.lock.unlock()

                do {
                    try process.run()
                } catch {
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    state.lock.lock()
                    let cont = state.resumed ? nil : state.continuation
                    state.resumed = true
                    state.continuation = nil
                    state.lock.unlock()
                    cont?.resume(throwing: UsageError.message("Failed to run \(executable.lastPathComponent)."))
                    return
                }

                // Close parent copies of write descriptors so pipe readers observe EOF when the child exits.
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()

                state.lock.lock()
                let alreadyCancelled = state.cancelled
                if alreadyCancelled { state.terminated = true }
                state.lock.unlock()
                if alreadyCancelled && process.isRunning { process.terminate() }

                drain(stdoutPipe.fileHandleForReading, intoStdout: true)
                drain(stderrPipe.fileHandleForReading, intoStdout: false)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.01, timeout), execute: timeoutWork)

                group.notify(queue: .global(qos: .utility)) {
                    state.lock.lock()
                    state.timeoutItem?.cancel()
                    state.killItem?.cancel()
                    let cont = state.resumed ? nil : state.continuation
                    state.resumed = true
                    state.continuation = nil
                    let timedOut = state.timedOut
                    let cancelled = state.cancelled
                    let stdout = state.stdout
                    let stderr = state.stderr
                    state.lock.unlock()
                    guard let cont else { return }
                    if timedOut {
                        cont.resume(throwing: UsageError.commandTimedOut)
                    } else if cancelled || Task.isCancelled {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(returning: CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr))
                    }
                }
            }
        } onCancel: {
            state.lock.lock()
            state.cancelled = true
            let shouldTerminate = !state.terminated
            state.terminated = true
            state.lock.unlock()
            if shouldTerminate && process.isRunning { process.terminate() }
        }
    }
}

// Never follow redirects with provider credentials, even to another HTTPS host.
private final class UsageRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor UsageHTTPClient {
    private var retryAfter: [String: Date] = [:]
    private let session: URLSession
    private let now: () -> Date

    init(configuration: URLSessionConfiguration = .ephemeral, now: @escaping () -> Date = Date.init) {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        self.session = URLSession(configuration: configuration, delegate: UsageRedirectPolicy(), delegateQueue: nil)
        self.now = now
    }

    deinit { session.invalidateAndCancel() }

    func request(_ url: String, token: String, headers: [String: String] = [:], forbiddenMessage: String? = nil) async throws -> [String: Any] {
        guard let destination = URL(string: url), destination.scheme == "https",
              var endpoint = URLComponents(url: destination, resolvingAgainstBaseURL: false) else {
            throw UsageError.message("Invalid usage endpoint")
        }
        // One account must not throttle another, and an optional query must not
        // bypass backoff on the same endpoint. Store only a one-way token digest.
        endpoint.query = nil; endpoint.fragment = nil
        let credential = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        let key = "\(endpoint.string ?? url):\(credential)"
        if let retry = retryAfter[key], retry > now() {
            throw UsageError.message("Rate limited. Retrying after \(retry.formatted(date: .omitted, time: .shortened)).")
        }
        var request = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UsageError.message("Invalid server response") }
        guard http.statusCode == 200 else {
            switch http.statusCode {
            case 401: throw UsageError.http(status: 401, message: "Sign-in expired. Sign in again in the CLI.", missingProfileScope: false)
            case 400, 403:
                // Keep response bodies out of errors, including optional-query failures.
                let missingScope = String(data: data, encoding: .utf8)?.contains("user:profile") ?? false
                let message = http.statusCode == 403 ? (forbiddenMessage ?? "Access denied. Sign in again in the CLI.")
                    : "Provider returned HTTP 400. Try again later."
                throw UsageError.http(status: http.statusCode, message: message, missingProfileScope: missingScope)
            case 429:
                let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 300
                retryAfter[key] = now().addingTimeInterval(delay.isFinite ? max(300, delay) : 300)
                throw UsageError.message("Rate limited. Pausing checks for at least 5 minutes.")
            default: throw UsageError.message("Provider returned HTTP \(http.statusCode). Try again later.")
            }
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw UsageError.message("Unrecognized usage response")
        }
        return json
    }
}

actor UsageClient {
    private let providers: [any UsageProvider]
    private let access: UsageAccess
    private var lastPoll: [String: Date] = [:]

    init(providers: [any UsageProvider] = UsageProviders.all, access: UsageAccess = UsageAccess()) {
        self.providers = providers; self.access = access
    }

    // Returns only due trackers, identified by stable IDs rather than array positions.
    func fetch(enabledIDs: Set<String>, force: Bool = false, interactiveProvider: String? = nil, now: Date = Date(),
               configuredProviders: [any UsageProvider]? = nil) async -> [ProviderUsage] {
        let active = configuredProviders ?? providers
        let ids = Set(active.map(\.definition.id))
        lastPoll = lastPoll.filter { ids.contains($0.key) }
        let due = active.filter {
            enabledIDs.contains($0.definition.id) &&
            (force || now.timeIntervalSince(lastPoll[$0.definition.id] ?? .distantPast) >= $0.definition.pollInterval - 1)
        }
        for provider in due { lastPoll[provider.definition.id] = now }
        let access = self.access
        return await withTaskGroup(of: ProviderUsage.self) { group in
            for provider in due {
                group.addTask {
                    do {
                        let snapshot = try await provider.fetch(using: access, interactive: interactiveProvider == provider.definition.id)
                        return ProviderUsage(definition: provider.definition, snapshot: snapshot, updated: now)
                    } catch {
                        var result = ProviderUsage(definition: provider.definition, error: error.localizedDescription)
                        if case UsageError.credentialsUnavailable = error {
                            result.requiresAuthorization = provider.definition.authorizationTitle != nil
                        }
                        return result
                    }
                }
            }
            var results: [ProviderUsage] = []
            for await result in group { results.append(result) }
            return results
        }
    }
}
