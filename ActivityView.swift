import SwiftUI

struct ActivityView: View {
    let tools: [ToolTokens]
    let loading: Bool
    @ObservedObject var period: Period
    final class Period: ObservableObject {
        @Published var weekOffset = 0
        @Published var selectedDay: Date?
        @Published var allHistory = false
    }
    private var weekOffset: Int {
        get { period.weekOffset }
        nonmutating set { period.weekOffset = newValue }
    }
    private var selectedDay: Date? {
        get { period.selectedDay }
        nonmutating set { period.selectedDay = newValue }
    }
    private var allHistory: Bool {
        get { period.allHistory }
        nonmutating set { period.allHistory = newValue }
    }
    @AppStorage("selectedClaudeAccount") private var selectedClaudeAccount = "claude"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var calendar: Calendar { .current }
    private var days: [Date] {
        let week = calendar.dateInterval(of: .weekOfYear, for: Date())!.start
        let start = calendar.date(byAdding: .weekOfYear, value: weekOffset, to: week)!
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    var body: some View {
        let days = days
        let start = selectedDay ?? days[0]
        let end = next(selectedDay ?? days[6])
        let periodTools = allHistory ? tools : tools.map { $0.scoped(from: start, to: end) }
        let active = periodTools.filter { $0.total > 0 }
        VStack(alignment: .leading, spacing: 10) {
            summary(active, days: days)
            if !allHistory {
                chart(days).transition(.blurSlide(from: CGSize(width: 0, height: -12), reduced: reduceMotion))
            }
            if active.isEmpty {
                Text(loading ? "Reading activity…" : "No activity in this period")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                Text("Apps").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 6).padding(.top, 4)
                VStack(spacing: 0) {
                    let apps = AppTokens.grouped(active)
                    ForEach(apps) { app in
                        if app.id != apps.first?.id { Divider().padding(.leading, 44).padding(.trailing, 12) }
                        appRow(app, periodTools: periodTools)
                    }
                }.platter()
            }
        }
    }

    private func summary(_ visible: [ToolTokens], days: [Date]) -> some View {
        let input = visible.reduce(0) { $0 + $1.input }
        let output = visible.reduce(0) { $0 + $1.output }
        let cached = visible.reduce(0) { $0 + $1.cached }
        let partial = visible.contains { $0.incompleteSplit } ? "+" : ""
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(allHistory ? "All time" : selectedDay?.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) ?? (weekOffset == 0 ? "This week" : "Week of \(dateLabel(days[0]))"))
                    .font(.system(size: 13, weight: .semibold))
                    .contentTransition(.interpolate)
                Spacer()
                Picker("Period", selection: Binding(get: { allHistory }, set: { all in animate { allHistory = all; selectedDay = nil } })) {
                    Text("Week").tag(false)
                    Text("All").tag(true)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            HStack(alignment: .firstTextBaseline) {
                stat("Tokens", compact(visible.reduce(0) { $0 + $1.total }), large: true, tint: Theme.teal)
                Spacer()
                stat("Est. API value", money(visible), large: true, tint: Theme.copper)
                    .help("Estimated from local token counts, not subscription charges. + indicates partial pricing. \(tools.first?.pricingStatus ?? "")")
            }
            HStack {
                stat("Input", compact(input) + partial).help("Includes cached input. + indicates an incomplete token breakdown.")
                Spacer()
                stat("Output", compact(output) + partial).help("Includes reasoning tokens.")
                Spacer()
                stat("Cache read", compact(cached))
            }
        }.padding(14).platter()
    }

    private func chart(_ days: [Date]) -> some View {
        let totals = tools.flatMap(\.daily).reduce(into: [Date: Int64]()) { sums, row in
            if let day = row.day { sums[day, default: 0] += row.total }
        }
        let counts = days.map { totals[$0, default: 0] }
        let peak = max(counts.max() ?? 0, 1)
        return VStack(spacing: 10) {
            HStack {
                Button { animate { weekOffset -= 1; selectedDay = nil } } label: { chevron("chevron.left") }
                    .buttonStyle(.plain).accessibilityLabel("Previous week")
                Spacer()
                Button { animate { selectedDay = nil } } label: {
                    Text("\(dateLabel(days[0])) – \(dateLabel(days[6]))").font(.system(size: 12, weight: .semibold))
                }.buttonStyle(.plain).help("Show week totals")
                Spacer()
                Button { animate { weekOffset += 1; selectedDay = nil } } label: { chevron("chevron.right") }
                    .buttonStyle(.plain).disabled(weekOffset >= 0).opacity(weekOffset >= 0 ? 0.35 : 1)
                    .accessibilityLabel("Next week")
            }
            HStack(spacing: 4) {
                ForEach(Array(days.enumerated()), id: \.element) { index, day in
                    let selected = selectedDay == day
                    let future = day > calendar.startOfDay(for: Date())
                    let count = counts[index]
                    Button { animate { selectedDay = selected ? nil : day } } label: {
                        let dimmed = selectedDay != nil && !selected
                        VStack(spacing: 6) {
                            Capsule().fill(Theme.trackFill)
                                .frame(width: 18, height: 64)
                                .overlay(alignment: .bottom) {
                                    Capsule().fill(Theme.teal.gradient.opacity(dimmed ? 0.35 : 1))
                                        .frame(height: count > 0 ? max(6, 64 * Double(count) / Double(peak)) : 0)
                                }
                            Text(day.formatted(.dateTime.weekday(.narrow)))
                                .font(.system(size: 10, weight: calendar.isDateInToday(day) ? .bold : .medium))
                                .foregroundStyle(calendar.isDateInToday(day) ? Theme.teal : (selected ? .primary : .secondary))
                        }.frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(selected ? Theme.teal.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(future)
                        .opacity(future ? 0.5 : 1)
                        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                        .accessibilityValue("\(count.formatted()) tokens")
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                        .help("\(count.formatted()) tokens")
                }
            }
        }.padding(12).platter()
    }

    private func appRow(_ app: AppTokens, periodTools: [ToolTokens]) -> some View {
        let accounts = periodTools.filter { $0.name == app.name && $0.accountTitle != nil }
        let selected = accounts.first { $0.account == selectedClaudeAccount } ?? accounts.first
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                if let selected {
                    if accounts.count > 1 {
                        Picker("Claude account", selection: Binding(get: { selected.account }, set: { selectedClaudeAccount = $0 })) {
                            ForEach(accounts) { Text($0.accountTitle ?? $0.provider).tag($0.account) }
                        }.controlSize(.small)
                    }
                    providerDetails(selected)
                } else {
                    ForEach(app.providers) { providerDetails($0) }
                }
            }.padding(.top, 9)
        } label: {
            HStack(spacing: 9) {
                let (symbol, color) = marker(app.providers.first?.provider, mixed: Set(app.providers.map(\.provider)).count > 1)
                ProviderIcon(symbol: symbol, accent: color, size: 22)
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
                Text(compact(app.total)).foregroundStyle(.secondary).help("\(app.total.formatted()) tokens")
                Text(money(app.providers)).help("Estimated API value")
            }.font(.caption).monospacedDigit()
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func providerDetails(_ tool: ToolTokens) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(tool.providerTitle).fontWeight(.semibold)
                Spacer()
                Text("\(compact(tool.total)) tokens")
                Text(money([tool])).foregroundStyle(Theme.copper)
            }.monospacedDigit().help(tool.note)
            if tool.note.hasPrefix("Partial:") { Text(tool.note).foregroundStyle(Theme.urgent) }
            if tool.total == 0 { Text("No activity in this period").foregroundStyle(.secondary) }
            ForEach(tool.models, id: \.name) { model in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            stat("Input", model.input.map(compact) ?? "—")
                            Spacer()
                            stat("Output", model.output.map(compact) ?? "—")
                            Spacer()
                            stat("Cache read", compact(model.cached))
                        }
                        if model.cacheWrite > 0 { Text("Cache write · \(compact(model.cacheWrite))").foregroundStyle(.secondary) }
                        if let rates = model.rates {
                            DisclosureGroup("Rates · USD / 1M tokens") { ModelPricingView(rates: rates) }
                        }
                    }.padding(.top, 6)
                } label: {
                    HStack {
                        Text(model.name).lineLimit(1).help(model.name)
                        Spacer()
                        Text(model.cost.map { $0.formatted(.currency(code: "USD")) + (model.incompletePrice ? "+" : "") } ?? "—")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }.padding(8).background(Theme.trackFill.opacity(0.7), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }.font(.caption)
    }

    private func stat(_ label: String, _ value: String, large: Bool = false, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: large ? 2 : 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: large ? 26 : 13, weight: large ? .semibold : .medium, design: large ? .rounded : .default))
                .monospacedDigit().foregroundStyle(tint ?? .primary)
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.65)
        }.accessibilityElement(children: .combine)
    }

    private func animate(_ change: () -> Void) {
        withAnimation(Motion.spring(reduced: reduceMotion), change)
    }

    private func chevron(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .frame(width: 24, height: 24).background(Theme.trackFill, in: Circle()).contentShape(Circle())
    }

    private func dateLabel(_ day: Date) -> String { day.formatted(.dateTime.month(.abbreviated).day()) }
    private func next(_ day: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: day)! }
    private func compact(_ n: Int64) -> String { n.formatted(.number.notation(.compactName)) }
    private func money(_ tools: [ToolTokens]) -> String {
        if tools.contains(where: { $0.total > 0 }) && tools.allSatisfy({ $0.models.allSatisfy { $0.cost == nil } }) { return "—" }
        return tools.reduce(0) { $0 + $1.cost }.formatted(.currency(code: "USD")) + (tools.contains { $0.unpriced } ? "+" : "")
    }
    private func marker(_ provider: String?, mixed: Bool) -> (String, Color) {
        if mixed { return ("square.stack.3d.up", Theme.teal) }
        switch provider {
        case "Claude": return ("sparkle", Theme.copper)
        case "Mistral": return ("sun.max.fill", Theme.violet)
        case "Antigravity": return ("sparkles", Theme.cobalt)
        case "OpenCode": return ("chevron.left.forwardslash.chevron.right", Theme.teal)
        default: return ("terminal", Theme.teal)
        }
    }
}

private struct ModelPricingView: View {
    let rates: ModelRate
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            table(rates, title: rates.source)
            ForEach(Array(rates.tiers.enumerated()), id: \.offset) { _, tier in
                Divider()
                table(tier, title: "Prompts ≥ \(tier.minimumPrompt.formatted()) tokens")
            }
        }.padding(.vertical, 7)
    }

    private func table(_ rate: ModelRate, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold)
            row("Uncached input", rate.input)
            row("Output", rate.output)
            row("Cache read", rate.cacheRead)
            row("Cache write", rate.cacheWrite)
            if let long = rate.cacheWrite1h { row("Cache write · 1 hour", long) }
        }
    }

    private func row(_ name: String, _ value: Double?) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value.map { "$" + $0.formatted(.number.precision(.fractionLength(0...6))) } ?? "—").monospacedDigit()
        }
    }
}
