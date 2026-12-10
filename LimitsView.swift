import SwiftUI

extension ProviderAccent {
    var color: Color {
        switch self {
        case .copper: return Theme.copper
        case .teal: return Theme.teal
        case .violet: return Theme.violet
        case .cobalt: return Theme.cobalt
        }
    }
}

struct LimitsView: View {
    let states: [ProviderUsage]
    let loading: Bool
    let authorize: (String) -> Void
    let manage: () -> Void
    let accountMenu: (SubscriptionKind, ProviderUsage) -> AnyView

    var body: some View {
        let groups = LimitsGroup.grouped(states)
        if groups.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 28)).foregroundStyle(.secondary)
                Text("No subscriptions shown").font(.headline)
                Button("Open Settings…", action: manage)
            }.frame(maxWidth: .infinity).padding(.vertical, 36)
        } else {
            VStack(spacing: 10) {
                ForEach(groups) { group in
                    if let first = group.accounts.first {
                        LimitCard(group: group, first: first, loading: loading, authorize: authorize, accountMenu: accountMenu)
                    }
                }
            }
        }
    }
}

private struct LimitCard: View {
    let group: LimitsGroup
    let first: ProviderUsage
    let loading: Bool
    let authorize: (String) -> Void
    let accountMenu: (SubscriptionKind, ProviderUsage) -> AnyView
    @AppStorage("selectedClaudeAccount") private var selectedClaudeAccount = "claude"
    @AppStorage("selectedCodexAccount") private var selectedCodexAccount = "codex"
    @AppStorage("selectedVibeAccount") private var selectedVibeAccount = "vibe"
    @AppStorage("selectedAntigravityAccount") private var selectedAntigravityAccount = "antigravity"
    @AppStorage("selectedOpenCodeAccount") private var selectedOpenCodeAccount = "opencode"
    private var kind: SubscriptionKind? { SubscriptionKind(rawValue: group.id) }
    private var selection: Binding<String> {
        switch kind {
        case .codex: return $selectedCodexAccount
        case .vibe: return $selectedVibeAccount
        case .antigravity: return $selectedAntigravityAccount
        case .opencode: return $selectedOpenCodeAccount
        default: return $selectedClaudeAccount
        }
    }
    private var state: ProviderUsage { group.account(preferredID: selection.wrappedValue) ?? first }
    private var accent: Color { state.definition.accent.color }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            status
            meters
            if let message = state.snapshot.message {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let inventory = state.snapshot.bankedResets {
                BankedResetRow(inventory: inventory)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .platter()
        .animation(Motion.data, value: state.updated)
        .animation(Motion.spring, value: state.id)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ProviderIcon(symbol: state.definition.symbol, accent: accent)
            VStack(alignment: .leading, spacing: 0) {
                Text(group.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                accountLabel
            }
            Spacer(minLength: 4)
            if let url = state.definition.usageURL {
                Link(destination: url) {
                    Image(systemName: "arrow.up.forward.app").frame(width: 24, height: 24).contentShape(Rectangle())
                }.foregroundStyle(.secondary)
                    .help("Open \(group.name) usage in your browser").accessibilityLabel("Open \(group.name) usage in browser")
            }
            if let kind { accountMenu(kind, state) }
        }
    }

    @ViewBuilder private var accountLabel: some View {
        let title = state.id == group.id ? "Default" : state.name
        if group.accounts.count > 1 {
            Menu {
                Picker("Account", selection: Binding(get: { state.id }, set: { selection.wrappedValue = $0 })) {
                    ForEach(group.accounts) { account in
                        Text(account.id == group.id ? "Default" : account.name).tag(account.id)
                    }
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 3) {
                    Text(title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
                }.font(.caption).foregroundStyle(.secondary)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Switch \(group.name) account").accessibilityLabel("\(group.name) account, \(title)")
        } else if state.id != group.id {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder private var status: some View {
        if let error = state.error {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: state.updated == nil ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                    .foregroundStyle(state.updated == nil ? Color.orange : Color.secondary)
                Text(state.updated == nil ? error : "Showing last reported usage")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .help(error + (state.updated.map { " · \($0.formatted())" } ?? ""))
        } else if state.windows.isEmpty, state.snapshot.message == nil {
            Text(loading && state.updated == nil ? "Checking…" : "No limits reported")
                .font(.caption).foregroundStyle(.secondary)
        }
        if state.requiresAuthorization {
            Button("Allow Keychain Access…") { authorize(state.id) }
                .controlSize(.small).disabled(loading)
        }
    }

    @ViewBuilder private var meters: some View {
        let windows = state.windows
        if !windows.isEmpty {
            // One grid per card: columns size to their widest meter so rings line up across rows,
            // and the grid is centered so the card has equal space on both sides.
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 12) {
                ForEach(MeterRow.rows(windows)) { row in
                    switch row.content {
                    case .title(let title):
                        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.top, row.id == 0 ? 0 : 4)
                    case .meters(let pair):
                        GridRow {
                            ForEach(pair) { UsageMeter(window: $0, accent: accent, wide: windows.count == 1) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Section titles and pairs of meters, in report order.
private struct MeterRow: Identifiable {
    enum Content { case title(String), meters([WindowUsage]) }
    let id: Int
    let content: Content

    static func rows(_ windows: [WindowUsage]) -> [MeterRow] {
        var contents: [Content] = []
        var index = 0
        while index < windows.count {
            let group = windows[index].group
            var end = index
            while end < windows.count, windows[end].group == group { end += 1 }
            if let group { contents.append(.title(group)) }
            for start in stride(from: index, to: end, by: 2) {
                contents.append(.meters(Array(windows[start..<min(start + 2, end)])))
            }
            index = end
        }
        return contents.enumerated().map { MeterRow(id: $0.offset, content: $0.element) }
    }
}

private struct UsageMeter: View {
    let window: WindowUsage
    let accent: Color
    var wide = false

    var body: some View {
        let urgent = window.percent >= 90
        HStack(spacing: 10) {
            UsageRing(progress: window.progress, label: window.percentage, color: urgent ? Theme.urgent : accent,
                      size: wide ? 48 : 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(window.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if let reset = window.reset {
                    Group {
                        if reset > Date() { Text("Resets in \(Self.short(until: reset))") } else { Text("Reset due") }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(reset.formatted(date: .abbreviated, time: .shortened))
                }
                if let allowance = window.allowance {
                    Text(allowance.overage > 0 ? "\(allowance.formattedOverage) over \(allowance.formattedTotal)"
                         : "\(allowance.formattedRemaining) of \(allowance.formattedTotal) left")
                        .font(.caption).foregroundStyle(allowance.overage > 0 ? Theme.urgent : .secondary).lineLimit(1)
                        .help("\(allowance.formattedUsed) used · \(allowance.currency)")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.title)
        .accessibilityValue("\(window.percentage) used" + (window.reset.map { ", resets \($0.formatted(.relative(presentation: .named)))" } ?? ""))
    }

    static func short(until date: Date, now: Date = Date()) -> String { Countdown.short(until: date, now: now) }
}

private struct BankedResetRow: View {
    let inventory: BankedResets
    var body: some View {
        let expirations = inventory.available()
        if expirations.isEmpty {
            Label("No banked resets", systemImage: "arrow.counterclockwise").font(.caption).foregroundStyle(.secondary)
        } else {
            DisclosureGroup {
                VStack(spacing: 4) {
                    ForEach(Array(expirations.enumerated()), id: \.offset) { index, expiry in
                        HStack {
                            Text("Reset \(index + 1)")
                            Spacer()
                            Text(expiry.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "No expiry")
                        }.foregroundStyle(.secondary)
                    }
                }.padding(.top, 6)
            } label: {
                Label("\(expirations.count) banked \(expirations.count == 1 ? "reset" : "resets")", systemImage: "arrow.counterclockwise")
            }.font(.caption)
        }
    }
}
