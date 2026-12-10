import AppKit
import SwiftUI
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    private let defaults = UserDefaults.standard
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var item: NSStatusItem!
    private var timer: Timer?
    private var panel: GlassPanel?
    private var island: NotchIsland?
    private let client = UsageClient(providers: [])
    private let tokenClient = TokenUsageClient()
    private var revision = 0
    private var queuedRefresh = false
    private var queuedAuthorization: String?
    private var providers: [any UsageProvider] = []
    @Published private(set) var layout = DashboardLayout()
    @Published private(set) var profiles: [ClaudeProfile] = []
    @Published private(set) var extras: [SubscriptionProfile] = []
    @Published private(set) var hiddenIDs: Set<String> = []
    @Published private(set) var states: [ProviderUsage] = []
    @Published private(set) var tokens: [ToolTokens] = []
    @Published private(set) var loading = false
    @Published private(set) var placement = BarPlacement.notch
    @Published private(set) var islandFocus = IslandFocus.recent
    @Published private(set) var lastActive: [String: Date] = [:]
    var visibleStates: [ProviderUsage] {
        layout.orderedCards.filter { !layout.hiddenCards.contains($0.id) }.flatMap { kind in
            states.filter { $0.definition.groupID == kind.id && !hiddenIDs.contains($0.id) }
        }
    }
    /// Visible subscriptions in the order the notch island shows them.
    var islandStates: [ProviderUsage] {
        let selected = Dictionary(uniqueKeysWithValues: SubscriptionKind.allCases.compactMap { kind in
            defaults.string(forKey: kind.selectionKey).map { (kind.id, $0) }
        })
        return IslandHeadline.ordered(visibleStates, focus: islandFocus, lastActive: lastActive, selected: selected)
    }
    var visibleTokens: [ToolTokens] {
        let accountIDs = Set(profiles.map(\.id))
        return tokens.filter { $0.account.isEmpty || accountIDs.contains($0.account) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        profiles = ClaudeProfile.load(home: home, defaults: defaults)
        extras = SubscriptionProfile.load(defaults)
        layout = DashboardLayout.load(defaults)
        hiddenIDs = Set(defaults.stringArray(forKey: "hiddenTrackers") ?? [])
        placement = BarPlacement.load(defaults)
        islandFocus = IslandFocus.load(defaults)
        lastActive = IslandActivity.load(defaults)
        syncDefinitions()
        item = NSStatusBar.system.statusItem(withLength: 28)
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        item.button?.setAccessibilityLabel("AI subscription usage")
        updateStatusItem()
        applyPlacement()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.load(force: false) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Development aid: hold the notch island expanded for `screencapture`.
        if CommandLine.arguments.contains("--island-expanded") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in island?.pinned = true }
        }
        // Development aid: open the real panel and report its window number so
        // `screencapture -l` can capture just this window.
        if let flag = CommandLine.arguments.first(where: { $0.hasPrefix("--open-panel") }) {
            if CommandLine.arguments.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
            let target = String(flag.drop(while: { $0 != "=" }).dropFirst())
            initialPage = DashboardLayout.Page(rawValue: target)
            opensSettings = target == "settings"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                togglePanel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [self] in
                    if let number = panel?.windowNumber { print("panel-window \(number)") }
                    if let frame = panel?.frame, CommandLine.arguments.contains("--backdrop") { showBackdrop(behind: frame) }
                    // Development aid: replay the open animation over the backdrop for frame captures.
                    if CommandLine.arguments.contains("--replay-open") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                            panel?.dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                                print("reopen"); fflush(stdout)
                                togglePanel()
                            }
                        }
                    }
                    fflush(stdout)
                }
            }
        }
    }

    private var backdrop: NSWindow?

    /// Development aid: a known, colorful backdrop behind the panel, so the glass can be
    /// captured with `screencapture -R` without including anything else on screen.
    private func showBackdrop(behind frame: NSRect) {
        let area = NSRect(x: frame.minX - 60, y: frame.minY - 60, width: frame.width + 120, height: frame.height + 60)
        let window = NSWindow(contentRect: area, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        window.contentView = NSHostingView(rootView: BackdropPreview())
        window.orderFront(nil)
        backdrop = window
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - area.maxY
        print("backdrop-region \(Int(area.minX)),\(Int(top)),\(Int(area.width)),\(Int(area.height))")
        fflush(stdout)
    }

    /// Development aid: the panel was opened by `--open-panel` for a capture.
    private var opensForCapture: Bool { CommandLine.arguments.contains { $0.hasPrefix("--open-panel") } }
    /// Development aid: open the panel in Settings.
    private(set) var opensSettings = false
    /// The page the panel opens on; nil follows the saved layout.
    private(set) var initialPage: DashboardLayout.Page?

    @objc func refresh() { load(force: true) }
    func authorize(_ id: String) { load(force: true, interactiveProvider: id) }
    @objc func quit() { NSApp.terminate(nil) }

    func setPlacement(_ value: BarPlacement) {
        guard value != placement else { return }
        placement = value
        value.save(to: defaults)
        applyPlacement()
    }

    func setIslandFocus(_ value: IslandFocus) {
        islandFocus = value
        value.save(to: defaults)
    }

    /// The notch island replaces the menu-bar icon, which a crowded menu bar can hide behind the camera anyway.
    private func applyPlacement() {
        item.isVisible = placement == .menuBar
        if placement == .notch {
            if island == nil {
                island = NotchIsland(model: self, onOpen: { [weak self] anchor, screen in self?.presentPanel(below: anchor, on: screen) },
                                     isPanelOpen: { [weak self] in self?.panel?.isVisible ?? false })
            }
        } else {
            island?.close()
            island = nil
        }
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        if enabled { hiddenIDs.remove(id) } else { hiddenIDs.insert(id) }
        defaults.set(hiddenIDs.sorted(), forKey: "hiddenTrackers")
        updateStatusItem()
        if enabled { refresh() }
    }

    func updateLayout(_ change: (inout DashboardLayout) -> Void) {
        let previous = layout.hiddenCards
        change(&layout)
        layout.save(to: defaults)
        updateStatusItem()
        if !previous.subtracting(layout.hiddenCards).isEmpty { refresh() }
    }

    func saveProfile(kind: SubscriptionKind, editing id: String?, name: String, path: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw UsageError.message("Enter an account name.") }
        if let id {
            if let index = profiles.firstIndex(where: { $0.id == id }) { profiles[index].name = name }
            else if let index = extras.firstIndex(where: { $0.id == id }) { extras[index].name = name }
            else { return }
        } else if kind == .claude {
            let profile = try ClaudeProfile(name: name, path: path, home: home)
            guard !profiles.contains(where: { $0.overlaps(profile) }) else {
                throw UsageError.message("That folder overlaps an existing Claude profile.")
            }
            profiles.append(profile)
            defaults.set(profile.id, forKey: kind.selectionKey)
        } else {
            let profile = try SubscriptionProfile(kind: kind, name: name, path: path, home: home)
            guard !extras.contains(where: { $0.kind == kind && $0.directory == profile.directory }) else {
                throw UsageError.message("That folder is already tracked.")
            }
            extras.append(profile)
            defaults.set(profile.id, forKey: kind.selectionKey)
        }
        if id == nil, layout.hiddenCards.contains(kind.id) {
            layout.hiddenCards.remove(kind.id)
            layout.save(to: defaults)
        }
        profilesChanged()
    }

    func removeProfile(_ id: String) {
        profiles.removeAll { $0.id == id }
        extras.removeAll { $0.id == id }
        hiddenIDs.remove(id)
        defaults.set(hiddenIDs.sorted(), forKey: "hiddenTrackers")
        profilesChanged()
    }

    private func profilesChanged() {
        ClaudeProfile.save(profiles, defaults: defaults)
        SubscriptionProfile.save(extras, to: defaults)
        revision += 1
        syncDefinitions()
        updateStatusItem()
        refresh()
    }

    private func syncDefinitions() {
        let old = Dictionary(uniqueKeysWithValues: states.map { ($0.id, $0) })
        providers = UsageProviders.configured(profiles: profiles, extras: extras)
        states = providers.map { provider in
            let definition = provider.definition
            guard let state = old[definition.id] else { return ProviderUsage(definition: definition) }
            return ProviderUsage(definition: definition, snapshot: state.snapshot, error: state.error,
                                 updated: state.updated, requiresAuthorization: state.requiresAuthorization)
        }
    }

    private func load(force: Bool, interactiveProvider: String? = nil) {
        guard !loading else {
            queuedRefresh = queuedRefresh || force
            if let interactiveProvider { queuedAuthorization = interactiveProvider }
            return
        }
        loading = true
        let profiles = self.profiles
        let revision = self.revision
        let providers = self.providers
        let enabled = Set(visibleStates.map(\.id))
        Task {
            async let limits = client.fetch(enabledIDs: enabled, force: force, interactiveProvider: interactiveProvider,
                                           configuredProviders: providers)
            async let activity = tokenClient.fetch(profiles: profiles)
            let updates = await limits
            if revision == self.revision {
                var active = lastActive
                for update in updates {
                    guard let index = states.firstIndex(where: { $0.id == update.id }) else { continue }
                    if IslandActivity.rose(from: states[index], to: update) { active[update.id] = Date() }
                    states[index] = states[index].merging(update)
                }
                if active != lastActive {
                    lastActive = active
                    IslandActivity.save(active, to: defaults)
                }
                updateStatusItem()
            }
            let local = await activity
            if revision == self.revision { tokens = local }
            loading = false
            if queuedRefresh {
                let authorization = queuedAuthorization
                queuedRefresh = false
                queuedAuthorization = nil
                load(force: true, interactiveProvider: authorization)
            }
        }
    }

    @objc private func togglePanel() {
        if let island { island.activate(); return }
        guard let button = item.button, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return }
        presentPanel(below: window.convertToScreen(button.convert(button.bounds, to: nil)), on: screen)
    }

    private func presentPanel(below anchor: NSRect, on screen: NSScreen) {
        if let panel, panel.isVisible { panel.dismiss(); return }
        // The status item click that dismissed the panel must not reopen it.
        if let panel, Date().timeIntervalSince(panel.lastClosed) < 0.25 { return }
        let space = screen.visibleFrame.size
        let size = NSSize(width: min(380, space.width - 16), height: min(600, space.height - 16))
        // The view observes this model, so the panel is rebuilt only when its size changes.
        let glass = panel.flatMap { $0.frame.size == size ? $0 : nil } ?? GlassPanel(rootView: UsagePanel(model: self, size: size))
        glass.staysOpen = opensForCapture
        panel = glass
        NSApp.activate(ignoringOtherApps: true)
        glass.show(size: size, below: anchor, on: screen)
    }

    @objc private func screenChanged() {
        panel?.dismiss()
        island?.relayout()
    }

    private func updateStatusItem() {
        let nearLimit = visibleStates.contains { $0.error == nil && $0.windows.contains { $0.percent >= 90 } }
        let symbol = nearLimit ? "exclamationmark.circle" : "gauge.with.dots.needle.50percent"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = nearLimit ? "A subscription is at or above 90%" : "Low Signal Usage"
    }
}

/// Wallpaper-like test pattern for `--backdrop` captures.
private struct BackdropPreview: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(.cyan).frame(width: 260).offset(x: -120, y: -160).blur(radius: 30)
            Circle().fill(.pink).frame(width: 220).offset(x: 140, y: 220).blur(radius: 20)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(0..<14, id: \.self) { row in
                    Text("Liquid Glass refraction sample · row \(row)").font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }.rotationEffect(.degrees(-8))
        }
    }
}

private let home = FileManager.default.homeDirectoryForCurrentUser
if CommandLine.arguments.contains("--tokens") {
    Task {
        let profiles = ClaudeProfile.load(home: home, defaults: .standard)
        for tool in await TokenUsageClient(temporaryIndexOnLock: true).fetch(profiles: profiles) {
            print("\(tool.providerTitle) / \(tool.name): \(tool.total) tokens, \(tool.input) input, \(tool.output) output\(tool.incompleteSplit ? " (partial breakdown)" : ""), \(tool.cached) cached, \(tool.cacheWrite) cache write, ≈ $\(tool.cost)\(tool.unpriced ? " + unpriced" : "") — \(tool.note)")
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
        let providers = UsageProviders.configured(profiles: ClaudeProfile.load(home: home, defaults: .standard),
                                                  extras: SubscriptionProfile.load(.standard))
        let definitions = providers.map(\.definition)
        let results = await UsageClient(providers: providers).fetch(enabledIDs: Set(definitions.map(\.id)), force: true)
        for definition in definitions {
            guard let state = results.first(where: { $0.id == definition.id }) else { continue }
            print("\(state.definition.groupID == "claude-code" ? "Claude · " : "")\(state.name): \(state.summary)")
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
