import AppKit
import SwiftUI
import Foundation
import Security
import LocalAuthentication

struct WindowUsage {
    let name: String
    let percent: Double
    let reset: Date?
}
struct ProviderUsage {
    let name: String
    var windows: [WindowUsage] = []
    var error: String?
    var updated: Date?
}
enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

actor UsageClient {
    private var retryAfter: [String: Date] = [:]
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private func jsonFile(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(path)) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private func claudeToken(interactive: Bool) throws -> String {
        if let oauth = jsonFile(".claude/.credentials.json")?["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty { return token }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let context = LAContext()
        context.interactionNotAllowed = !interactive
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String else {
            throw UsageError.message("Sign in with Claude Code, then choose Allow Claude Keychain Access.")
        }
        return token
    }
    private func request(_ url: String, token: String, headers: [String: String] = [:]) async throws -> [String: Any] {
        if let retry = retryAfter[url], retry > Date() {
            throw UsageError.message("Rate limited. Retrying after \(retry.formatted(date: .omitted, time: .shortened)).")
        }
        var request = URLRequest(url: URL(string: url)!)
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UsageError.message("Invalid server response") }
        guard http.statusCode == 200 else {
            switch http.statusCode {
            case 401, 403: throw UsageError.message("Sign-in expired or access denied. Sign in again in the CLI.")
            case 429:
                let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 300
                retryAfter[url] = Date().addingTimeInterval(max(300, delay))
                throw UsageError.message("Rate limited. Pausing checks for at least 5 minutes.")
            default: throw UsageError.message("Provider returned HTTP \(http.statusCode). Try again later.")
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageError.message("Unrecognized usage response")
        }
        return json
    }
    private func date(_ value: Any?) -> Date? {
        if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds) }
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
    func fetchClaude(interactive: Bool) async -> ProviderUsage {
        do {
            let token = try claudeToken(interactive: interactive)
            let json = try await request("https://api.anthropic.com/api/oauth/usage", token: token,
                                         headers: ["anthropic-beta": "oauth-2025-04-20"])
            let windows = [("five_hour", "5h"), ("seven_day", "week")].compactMap { key, name -> WindowUsage? in
                guard let window = json[key] as? [String: Any], let percent = window["utilization"] as? Double else { return nil }
                return WindowUsage(name: name, percent: percent, reset: date(window["resets_at"]))
            }
            return ProviderUsage(name: "Claude", windows: windows, updated: Date())
        } catch { return ProviderUsage(name: "Claude", error: error.localizedDescription) }
    }
    func fetchCodex() async -> ProviderUsage {
        do {
            guard let tokens = jsonFile(".codex/auth.json")?["tokens"] as? [String: Any],
                  let token = tokens["access_token"] as? String else {
                throw UsageError.message("Sign in with codex login using your ChatGPT account.")
            }
            var headers: [String: String] = [:]
            if let account = tokens["account_id"] as? String { headers["ChatGPT-Account-Id"] = account }
            let json = try await request("https://chatgpt.com/backend-api/wham/usage", token: token, headers: headers)
            let limits = json["rate_limit"] as? [String: Any] ?? [:]
            let windows = ["primary_window", "secondary_window"].compactMap { key -> WindowUsage? in
                guard let window = limits[key] as? [String: Any],
                      let seconds = window["limit_window_seconds"] as? Double,
                      let percent = window["used_percent"] as? Double else { return nil }
                let name: String
                if seconds == 18000 { name = "5h" }
                else if seconds == 604800 { name = "week" }
                else { return nil }
                return WindowUsage(name: name, percent: percent, reset: date(window["reset_at"]))
            }
            return ProviderUsage(name: "Codex", windows: windows, updated: Date())
        } catch { return ProviderUsage(name: "Codex", error: error.localizedDescription) }
    }
}

/// Native Liquid Glass on Tahoe; a standard grouped box when transparency is
/// reduced or the SDK is older. Neither is tinted any more — the glass takes
/// its colour from whatever is behind the popover, which is what makes it read
/// as a system surface rather than a painted panel.
private struct UsageCard: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            content.glassEffect(.regular,
                                in: RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
        } else {
            opaqueCard(content)
        }
    }

    private func opaqueCard(_ content: Content) -> some View {
        content
            .background(Theme.surface,
                        in: RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            }
    }
}

private struct UsageToolbarButton: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct UsageBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            // The popover brings its own vibrancy; painting over it with a
            // palette colour is what made this read as a custom panel rather
            // than a system one. Only the reduced-transparency path needs a
            // ground of its own.
            Color.clear
        } else {
            Theme.background
        }
    }
}

extension View {
    func usageCard() -> some View { modifier(UsageCard()) }
    func usageToolbarButton() -> some View { modifier(UsageToolbarButton()) }
}

private struct PanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct UsagePanel: View {
    let states: [ProviderUsage]
    let tokens: [ToolTokens]
    let loading: Bool
    let refresh: () -> Void
    let authorize: () -> Void
    let quit: () -> Void
    let size: NSSize
    let resize: (CGFloat) -> Void
    @State private var contentHeight: CGFloat = 1
    @State private var tab = "Limits"

    private func logo(_ name: String) -> NSImage {
        let image = Bundle.main.url(forResource: name, withExtension: "svg")
            .flatMap { NSImage(contentsOf: $0) } ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: name)!
        image.isTemplate = true
        return image
    }

    var body: some View {
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.50percent")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.teal)
                    .frame(width: 32, height: 32)
                    .background(Theme.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text("Usage").font(.title3.weight(.semibold))
                Spacer()
                if loading { ProgressView().controlSize(.small).accessibilityLabel("Refreshing usage") }
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").frame(width: 16, height: 18)
                }
                    .usageToolbarButton().controlSize(.small)
                    .disabled(loading).help("Refresh usage").accessibilityLabel("Refresh usage")
                Menu {
                    Button("Allow Claude Keychain Access…", action: authorize).disabled(loading)
                    Divider()
                    Button("Quit Low Signal Usage", action: quit)
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 16)) }
                    .menuStyle(.borderlessButton).fixedSize().help("Options").accessibilityLabel("Options")
            }
            Picker("View", selection: $tab) {
                Text("Limits").tag("Limits")
                Text("Activity").tag("Activity")
            }.pickerStyle(.segmented).labelsHidden()
            if tab == "Activity" {
                ActivityView(tools: tokens, loading: loading)
            } else {
            ForEach(states, id: \.name) { state in
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(nsImage: logo(state.name)).resizable().scaledToFit()
                            .frame(width: 17, height: 17)
                            .foregroundStyle(state.name == "Claude" ? Theme.copper : Theme.teal)
                            .accessibilityLabel(state.name)
                        Text(state.name).font(.headline)
                        Spacer()
                        if let updated = state.updated {
                            Text(updated, style: .time).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    if let error = state.error {
                        Text(error).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if state.windows.isEmpty {
                        Text(loading ? "Checking…" : "No limits reported")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(Array(state.windows.enumerated()), id: \.offset) { index, window in
                        if index > 0 { Divider() }
                        VStack(spacing: 7) {
                            HStack {
                                Text(window.name == "5h" ? "5 hours" : "Weekly").foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(min(100, max(0, window.percent)).rounded()))%")
                                    .monospacedDigit().fontWeight(.medium)
                            }.font(.callout)
                            GeometryReader { geometry in
                                Capsule().fill(Theme.trackFill)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(window.percent >= 90 ? Theme.urgent : (window.name == "week" ? Theme.violet : Theme.teal))
                                            .frame(width: geometry.size.width * min(100, max(0, window.percent)) / 100)
                                    }
                            }.frame(height: 5)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(window.name == "5h" ? "5 hours used" : "Weekly used")
                                .accessibilityValue("\(Int(min(100, max(0, window.percent)).rounded())) percent")
                            if let reset = window.reset {
                                HStack(spacing: 3) {
                                    Text("Resets")
                                    Text(reset, style: .relative)
                                    Spacer()
                                }.font(.caption).foregroundStyle(.tertiary)
                                    .help(reset.formatted(date: .abbreviated, time: .shortened))
                            }
                        }
                    }
                }
                .padding(14)
                .usageCard()
            }
            Label("Used · Claude every 2 min · Codex every 60s", systemImage: "clock")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.top, 2)
            }
        }.padding(16).frame(maxWidth: .infinity)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: PanelHeightKey.self, value: geometry.size.height)
            })
        }
        .onPreferenceChange(PanelHeightKey.self) { height in
            guard height > 0 else { return }
            contentHeight = height
            resize(min(size.height, ceil(height)))
        }
        .frame(width: size.width, height: min(size.height, ceil(contentHeight)))
        .background {
            UsageBackdrop()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var timer: Timer?
    private var lastClaudePoll = Date.distantPast
    private var lastCodexPoll = Date.distantPast
    private let popover = NSPopover()
    private let client = UsageClient()
    private let tokenClient = TokenUsageClient()
    private var tokens: [ToolTokens] = []
    private var states = [ProviderUsage(name: "Claude"), ProviderUsage(name: "Codex")]
    private var loading = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: 28)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.setAccessibilityLabel("Claude and Codex usage")
        popover.behavior = .transient
        popover.animates = true
        render()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load(interactive: false, force: false) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    private func percent(_ n: Double) -> String { "\(Int(min(100, max(0, n)).rounded()))%" }
    @objc func refresh() { load(interactive: false) }
    @objc func authorize() { load(interactive: true) }
    private func load(interactive: Bool, force: Bool = true) {
        guard !loading else { return }
        let now = Date()
        // Small tolerance prevents timer jitter from skipping an entire 30s tick.
        let pollClaude = force || now.timeIntervalSince(lastClaudePoll) >= 119
        let pollCodex = force || now.timeIntervalSince(lastCodexPoll) >= 59
        guard pollClaude || pollCodex else { return }
        if pollClaude { lastClaudePoll = now }
        if pollCodex { lastCodexPoll = now }
        loading = true
        render()
        Task {
            async let claude: ProviderUsage? = pollClaude ? client.fetchClaude(interactive: interactive) : nil
            async let codex: ProviderUsage? = pollCodex ? client.fetchCodex() : nil
            async let local = tokenClient.fetch()
            let results = await (claude, codex)
            tokens = await local
            if let result = results.0 { states[0] = result }
            if let result = results.1 { states[1] = result }
            loading = false
            render()
        }
    }
    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        render()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    @objc private func screenChanged() {
        popover.performClose(nil)
        render()
    }
    private func render() {
        let hasError = states.contains { $0.error != nil }
        let image = NSImage(systemSymbolName: hasError ? "exclamationmark.circle" : "gauge.with.dots.needle.50percent", accessibilityDescription: "AI usage")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.title = ""
        item.button?.toolTip = states.map { state in
            let values = state.windows.map { "\($0.name): \(percent($0.percent)) used" }.joined(separator: ", ")
            return "\(state.name): \(state.error ?? (values.isEmpty ? "Checking…" : values))"
        }.joined(separator: "\n")
        let screen = item.button?.window?.screen ?? NSScreen.main
        let available = screen?.visibleFrame.size ?? NSSize(width: 800, height: 600)
        // Leave room for the popover arrow and screen edges; scroll on small displays.
        let size = NSSize(width: min(380, max(160, available.width - 32)),
                          height: min(700, max(120, available.height - 48)))
        let panel = UsagePanel(states: states, tokens: tokens, loading: loading,
                               refresh: { [weak self] in self?.refresh() },
                               authorize: { [weak self] in self?.authorize() },
                               quit: { [weak self] in self?.quit() },
                               size: size,
                               resize: { [weak self] height in
                                   self?.popover.contentSize = NSSize(width: size.width, height: height)
                               })
        if let controller = popover.contentViewController as? NSHostingController<UsagePanel> {
            controller.rootView = panel
        } else {
            popover.contentViewController = NSHostingController(rootView: panel)
        }
    }
    @objc func quit() { NSApp.terminate(nil) }
}
if CommandLine.arguments.contains("--tokens") {
    Task {
        for tool in await TokenUsageClient().fetch() {
            print("\(tool.provider) / \(tool.name): \(tool.total) tokens, \(tool.input) input, \(tool.output) output\(tool.incompleteSplit ? " (partial breakdown)" : ""), \(tool.cached) cached, \(tool.cacheWrite) cache write, ≈ $\(tool.cost)\(tool.unpriced ? " + unpriced" : "") — \(tool.note)")
            for model in tool.models {
                print("  \(model.name): \(model.total) tokens, \(model.input.map(String.init) ?? "unknown") input, \(model.output.map(String.init) ?? "unknown") output, \(model.cached) cached, \(model.cost.map { String(format: "$%.4f", $0) } ?? "unpriced")\(model.incompletePrice && model.cost != nil ? " + unpriced" : "")")
                if let rate = model.rates {
                    print("    \(rate.source) USD/1M: input $\(rate.input), output $\(rate.output), cache read \(rate.cacheRead.map { "$\($0)" } ?? "not listed"), cache write \(rate.cacheWrite.map { "$\($0)" } ?? "not listed")")
                }
            }
        }
        exit(0)
    }
    dispatchMain()
} else if CommandLine.arguments.contains("--check") {
    Task {
        let client = UsageClient()
        for state in [await client.fetchClaude(interactive: false), await client.fetchCodex()] {
            print("\(state.name): \(state.error ?? (state.windows.isEmpty ? "No supported windows reported" : state.windows.map { "\($0.name): \($0.percent)% used" }.joined(separator: ", ")))")
        }
        exit(0)
    }
    dispatchMain()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
