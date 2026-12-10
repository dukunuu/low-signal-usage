import SwiftUI
import AppKit

@MainActor
struct UsagePanel: View {
    @ObservedObject var model: AppDelegate
    let size: NSSize
    @StateObject private var navigation = Navigation()
    @StateObject private var activityPeriod = ActivityView.Period()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass

    private final class Navigation: ObservableObject {
        @Published var page: DashboardLayout.Page?
        @Published var editingLayout = false
        @Published var draft: AccountDraft?
        @Published var error: String?
        /// Where the next screen slides in from: sideways for pages, vertically for Settings.
        var entry = CGSize.zero
        /// A Settings section to scroll to once Settings opens.
        var focus: String?
    }

    private func navigate(to target: DashboardLayout.Page) {
        let pages = model.layout.visiblePages
        guard let current = page, target != current,
              let from = pages.firstIndex(of: current), let to = pages.firstIndex(of: target) else {
            navigation.page = target; return
        }
        navigation.entry = CGSize(width: to > from ? 36 : -36, height: 0)
        withAnimation(Motion.spring(reduced: reduceMotion)) { navigation.page = target }
    }

    private func setEditing(_ editing: Bool, focus: String? = nil) {
        navigation.focus = focus
        navigation.entry = CGSize(width: 0, height: editing ? 28 : -20)
        withAnimation(Motion.spring(reduced: reduceMotion)) {
            navigation.editingLayout = editing
            if editing { navigation.draft = nil }
        }
    }

    private struct AccountDraft {
        let token = UUID()
        let kind: SubscriptionKind
        var id: String?
        var name = ""
        var path = ""
    }

    private var page: DashboardLayout.Page? {
        let pages = model.layout.visiblePages
        return (navigation.page ?? model.initialPage).flatMap { pages.contains($0) ? $0 : nil } ?? pages.first
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            ScrollViewReader { proxy in
                // A ZStack lets the outgoing and incoming screens overlap while they transition.
                ZStack(alignment: .top) {
                    ScrollView {
                        content.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .modifier(SoftScrollEdge())
                    .id(navigation.editingLayout ? "layout" : page?.rawValue ?? "empty")
                    .transition(.blurSlide(from: navigation.entry, reduced: reduceMotion))
                }
                .onChange(of: navigation.draft?.token) { _, token in
                    if token != nil { withAnimation(Motion.spring) { proxy.scrollTo("account-editor", anchor: .center) } }
                }
                .task(id: navigation.editingLayout) {
                    guard navigation.editingLayout, let focus = navigation.focus else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation(Motion.spring) { proxy.scrollTo(focus, anchor: .top) }
                    navigation.focus = nil
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .onAppear { if model.opensSettings { navigation.editingLayout = true } }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(navigation.editingLayout ? "Settings" : "Usage")
                        .font(.system(size: 17, weight: .semibold))
                        .contentTransition(.interpolate)
                    updatedLabel.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                toolbar
            }
            let pages = model.layout.visiblePages
            if !navigation.editingLayout && pages.count > 1 {
                Picker("View", selection: Binding(get: { page ?? pages[0] }, set: { navigate(to: $0) })) {
                    ForEach(pages) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.large)
                .transition(.blurSlide(from: CGSize(width: 0, height: -10), reduced: reduceMotion))
            }
        }
    }

    private var updatedLabel: some View {
        updatedText.contentTransition(.opacity).animation(Motion.fade, value: model.loading)
    }

    @ViewBuilder private var updatedText: some View {
        if navigation.editingLayout {
            Text("Views, subscriptions and accounts")
        } else if model.loading {
            Text("Updating…")
        } else if let updated = model.visibleStates.compactMap(\.updated).max() {
            Text("Updated \(Text(updated, style: .relative)) ago")
        } else {
            Text("Low Signal")
        }
    }

    @ViewBuilder private var toolbar: some View {
        // The button group and Done share one glass ID, so the capsule morphs between them.
        GlassMorphContainer {
            if navigation.editingLayout {
                Button { setEditing(false) } label: {
                    Text("Done").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 30).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassCapsule(tint: Color(nsColor: .controlAccentColor), morphID: "toolbar", in: glass)
                .keyboardShortcut(.defaultAction)
                .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    Button(action: model.refresh) {
                        toolbarGlyph("arrow.clockwise").modifier(SpinWhile(active: model.loading))
                    }
                    .buttonStyle(.plain).disabled(model.loading)
                    .help("Refresh").accessibilityLabel(model.loading ? "Refreshing" : "Refresh")
                    .keyboardShortcut("r", modifiers: .command)
                    Button { setEditing(true) } label: { toolbarGlyph("gearshape") }
                        .buttonStyle(.plain)
                        .help("Settings").accessibilityLabel("Settings")
                        .keyboardShortcut(",", modifiers: .command)
                }
                .padding(.horizontal, 3)
                .glassCapsule(morphID: "toolbar", in: glass)
                .transition(.opacity)
            }
        }
    }

    private func toolbarGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .frame(width: 30, height: 30)
            .contentShape(Circle())
    }

    @ViewBuilder private var content: some View {
        if navigation.editingLayout {
            settings
        } else {
            switch page {
            case .limits:
                LimitsView(states: model.visibleStates, loading: model.loading, authorize: model.authorize,
                           manage: { setEditing(true) }, accountMenu: accountMenu)
            case .activity:
                ActivityView(tools: model.visibleTokens, loading: model.loading, period: activityPeriod)
            case nil:
                VStack(spacing: 12) {
                    Text("No views shown").font(.headline)
                    Button("Open Settings") { setEditing(true) }
                }.frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Show Usage In")
            Picker("Show usage in", selection: Binding(get: { model.placement }, set: { value in
                withAnimation(Motion.spring(reduced: reduceMotion)) { model.setPlacement(value) }
            })) {
                ForEach(BarPlacement.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(10).platter()
            if model.placement == .notch {
                HStack {
                    Text("Island Shows").font(.system(size: 13))
                    Spacer()
                    Picker("Island shows", selection: Binding(get: { model.islandFocus }, set: model.setIslandFocus)) {
                        Text("Most Recent").tag(IslandFocus.recent)
                        Text("Highest Usage").tag(IslandFocus.highest)
                        Divider()
                        ForEach(model.layout.orderedCards.filter { !model.layout.hiddenCards.contains($0.id) }) { kind in
                            Text(kind.title).tag(IslandFocus.subscription(kind.id))
                        }
                    }
                    .labelsHidden().fixedSize()
                }
                .padding(.horizontal, 13).padding(.vertical, 7).platter()
                .help("Most Recent leads with the subscription whose usage last went up")
                .transition(.blurSlide(from: CGSize(width: 0, height: -10), reduced: reduceMotion))
            }
            sectionTitle("Views").padding(.top, 6)
            VStack(spacing: 0) {
                let pages = model.layout.orderedPages
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    if index != 0 { rowDivider }
                    layoutRow(page.title, symbol: page.symbol, accent: page == .limits ? Theme.cobalt : Theme.teal, index: index, count: pages.count,
                              shown: Binding(get: { !model.layout.hiddenPages.contains(page.id) }, set: { show in
                                  updateLayout { if show { $0.hiddenPages.remove(page.id) } else { $0.hiddenPages.insert(page.id) } }
                              }), move: { delta in updateLayout { $0.movePage(page, by: delta) } })
                }
            }.platter()
            sectionTitle("Subscriptions").padding(.top, 6)
            let kinds = model.layout.orderedCards
            ForEach(Array(kinds.enumerated()), id: \.element.id) { index, kind in
                subscriptionSection(kind, index: index, count: kinds.count).id(kind.id)
            }
            Button(role: .destructive, action: model.quit) {
                Text("Quit Low Signal Usage").frame(maxWidth: .infinity, minHeight: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.red).platter()
            .keyboardShortcut("q", modifiers: .command).padding(.top, 6)
        }
    }

    private var rowDivider: some View { Divider().padding(.leading, 42).padding(.trailing, 12) }

    /// One service: its card's order and visibility, its accounts, and adding another.
    private func subscriptionSection(_ kind: SubscriptionKind, index: Int, count: Int) -> some View {
        let accounts = model.states.filter { $0.definition.groupID == kind.id }
        return VStack(spacing: 0) {
            layoutRow(kind.title, symbol: kind.symbol, accent: kind.accent, index: index, count: count,
                      shown: Binding(get: { !model.layout.hiddenCards.contains(kind.id) }, set: { show in
                          updateLayout { if show { $0.hiddenCards.remove(kind.id) } else { $0.hiddenCards.insert(kind.id) } }
                      }), move: { delta in updateLayout { $0.moveCard(kind, by: delta) } })
            ForEach(accounts) { account in
                rowDivider
                accountRow(kind, account)
            }
            rowDivider
            if let draft = navigation.draft, draft.kind == kind {
                accountEditor(draft).id("account-editor")
                    .transition(.blurSlide(from: CGSize(width: 0, height: -10), reduced: reduceMotion))
            } else {
                Button { showDraft(kind) } label: {
                    HStack(spacing: 7) {
                        // Color lives in the icon; the label stays primary so it reads on any wallpaper.
                        Image(systemName: "plus.circle.fill").font(.system(size: 17))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color(nsColor: .controlAccentColor))
                            .frame(width: 22)
                        Text("Add Account…").font(.system(size: 13))
                        Spacer()
                    }
                    .padding(.horizontal, 13).padding(.vertical, 10).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add \(kind.title) account")
            }
        }.platter()
    }

    private func accountRow(_ kind: SubscriptionKind, _ account: ProviderUsage) -> some View {
        let profile = model.profiles.first { $0.id == account.id }
        let extra = model.extras.first { $0.id == account.id }
        let location = profile?.displayPath ?? extra?.displayPath ?? kind.defaultLocation
        let shown = Binding(get: { !model.hiddenIDs.contains(account.id) }, set: { show in
            withAnimation(Motion.spring(reduced: reduceMotion)) { model.setEnabled(account.id, show) }
        })
        return HStack(spacing: 7) {
            Color.clear.frame(width: 22, height: 1)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(accountTitle(account)).font(.system(size: 13))
                    if let error = account.error, account.updated == nil {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
                            .help(error).accessibilityLabel(error)
                    }
                }
                Text(location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 2)
            if profile != nil || extra != nil {
                Menu {
                    Button("Rename…") { showDraft(kind, id: account.id, name: account.name, path: location) }
                    Button("Remove", role: .destructive) {
                        withAnimation(Motion.spring(reduced: reduceMotion)) { model.removeProfile(account.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 14)).foregroundStyle(.secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Rename or remove \(account.name)").accessibilityLabel("Options for \(account.name)")
            }
            Toggle("Show \(accountTitle(account))", isOn: shown).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .help("Show this account in Limits")
        }
        .padding(.horizontal, 13).padding(.vertical, 7)
    }

    private func updateLayout(_ change: (inout DashboardLayout) -> Void) {
        withAnimation(Motion.spring(reduced: reduceMotion)) { model.updateLayout(change) }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6)
    }

    private func layoutRow(_ title: String, symbol: String, accent: Color, index: Int, count: Int,
                           shown: Binding<Bool>, move: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 7) {
            ProviderIcon(symbol: symbol, accent: accent, size: 22)
            Text(title).font(.system(size: 13))
            Spacer(minLength: 2)
            Button { move(-1) } label: { Image(systemName: "arrow.up") }.buttonStyle(.borderless)
                .disabled(index == 0).accessibilityLabel("Move \(title) up").help("Move up")
            Button { move(1) } label: { Image(systemName: "arrow.down") }.buttonStyle(.borderless)
                .disabled(index == count - 1).accessibilityLabel("Move \(title) down").help("Move down")
            Toggle("Show \(title)", isOn: shown).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }.padding(.horizontal, 13).padding(.vertical, 9)
    }

    private func accountMenu(_ kind: SubscriptionKind, _ state: ProviderUsage) -> AnyView {
        AnyView(Menu {
            Button("Manage Accounts…") { setEditing(true, focus: kind.id) }
            if kind == .claude, let command = statusLineCommand {
                Divider()
                Button("Copy status-line command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                if let docsURL = URL(string: "https://code.claude.com/docs/en/statusline#manually-configure-a-status-line") {
                    Link("Status-line setup guide", destination: docsURL)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 14)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
          .help("\(kind.title) options").accessibilityLabel("\(kind.title) options"))
    }

    private var statusLineCommand: String? {
        Bundle.main.url(forResource: "claude-statusline", withExtension: "sh").map {
            "/bin/bash '" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }

    private func accountTitle(_ state: ProviderUsage) -> String {
        state.id == state.definition.groupID ? "Default" : state.name
    }

    private func showDraft(_ kind: SubscriptionKind, id: String? = nil, name: String = "", path: String = "") {
        withAnimation(Motion.spring(reduced: reduceMotion)) {
            navigation.draft = AccountDraft(kind: kind, id: id, name: name, path: path)
        }
        navigation.error = nil
    }

    private func accountEditor(_ draft: AccountDraft) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                ProviderIcon(symbol: draft.kind.symbol, accent: draft.kind.accent, size: 24)
                Text(draft.id == nil ? "New \(draft.kind.title) Account" : "Rename Account").font(.system(size: 13, weight: .semibold))
            }
            TextField("Name", text: Binding(get: { navigation.draft?.name ?? "" }, set: { navigation.draft?.name = $0 }))
            if draft.id == nil {
                TextField("Profile folder", text: Binding(get: { navigation.draft?.path ?? "" }, set: { navigation.draft?.path = $0 }),
                          prompt: Text(draft.kind.pathLabel))
            }
            if let error = navigation.error { Text(error).font(.caption).foregroundStyle(Theme.urgent) }
            HStack {
                Spacer()
                Button("Cancel") { withAnimation(Motion.spring(reduced: reduceMotion)) { navigation.draft = nil } }
                    .keyboardShortcut(.cancelAction)
                Button(draft.id == nil ? "Add" : "Save") {
                    do {
                        try model.saveProfile(kind: draft.kind, editing: draft.id, name: draft.name, path: draft.path)
                        withAnimation(Motion.spring(reduced: reduceMotion)) { navigation.draft = nil }
                    } catch { navigation.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (draft.id == nil && draft.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(.horizontal, 13).padding(.vertical, 12)
    }
}

/// Lets sibling glass shapes blend and morph; a plain container where glass is unavailable.
private struct GlassMorphContainer<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: 8) { content } } else { content }
    }
}

/// Continuous SF Symbols rotation while work is in flight; it settles cleanly when it ends.
private struct SpinWhile: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.symbolEffect(.rotate, options: .repeating, isActive: active)
        } else {
            content.opacity(active ? 0.5 : 1)
        }
    }
}

private struct SoftScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) { content.scrollEdgeEffectStyle(.soft, for: .all) } else { content }
    }
}

extension SubscriptionKind {
    /// Where the built-in account's sign-in comes from.
    var defaultLocation: String {
        switch self {
        case .claude: return "~/.claude"
        case .codex: return "~/.codex"
        case .vibe: return "~/.vibe"
        case .antigravity: return "agy sign-in"
        case .opencode: return "Pi or OPENCODE_API_KEY"
        }
    }

    var accent: Color {
        switch self {
        case .claude: return Theme.copper
        case .codex: return Theme.teal
        case .vibe: return Theme.violet
        case .antigravity: return Theme.cobalt
        case .opencode: return Theme.teal
        }
    }
}
