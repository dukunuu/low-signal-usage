import SwiftUI

struct ActivityView: View {
    let tools: [ToolTokens]
    let loading: Bool
    @State private var weekOffset = 0
    @State private var selectedDay: Date?
    @State private var allHistory = false
    private var calendar: Calendar { .current }
    private var start: Date {
        let current = calendar.dateInterval(of: .weekOfYear, for: Date())!.start
        return calendar.date(byAdding: .weekOfYear, value: weekOffset, to: current)!
    }
    private var days: [Date] { (0..<7).map { calendar.date(byAdding: .day, value: $0, to: start)! } }
    private func next(_ day: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: day)! }
    private func scoped(_ day: Date) -> [ToolTokens] { tools.map { $0.scoped(from: day, to: next(day)) }.filter { $0.total > 0 } }
    private var visible: [ToolTokens] {
        if allHistory { return tools.filter { $0.total > 0 } }
        if let selectedDay { return scoped(selectedDay) }
        return tools.map { $0.scoped(from: start, to: next(days[6])) }.filter { $0.total > 0 }
    }
    private func compact(_ n: Int64) -> String { n.formatted(.number.notation(.compactName)) }
    private func money(_ tools: [ToolTokens]) -> String {
        if tools.contains(where: { $0.total > 0 }) && tools.allSatisfy({ $0.models.allSatisfy { $0.cost == nil } }) { return "Unavailable" }
        return tools.reduce(0) { $0 + $1.cost }.formatted(.currency(code: "USD")) + (tools.contains { $0.unpriced } ? "+" : "")
    }
    private var total: Int64 { visible.reduce(0) { $0 + $1.total } }
    private var input: Int64 { visible.reduce(0) { $0 + $1.input } }
    private var output: Int64 { visible.reduce(0) { $0 + $1.output } }
    private var incompleteSplit: Bool { visible.contains { $0.incompleteSplit } }
    private var cached: Int64 { visible.reduce(0) { $0 + $1.cached } }
    private var peak: Int64 { max(1, days.map { day in scoped(day).reduce(0) { $0 + $1.total } }.max() ?? 1) }
    private var period: String {
        if allHistory { return "All retained history" }
        if let selectedDay { return selectedDay.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) }
        return weekOffset == 0 ? "This week" : "Week of \(start.formatted(.dateTime.month(.abbreviated).day()))"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Activity").font(.headline)
                    Text("Your local AI footprint").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(allHistory ? "Weekly" : "All time") { allHistory.toggle(); selectedDay = nil }
                    .usageToolbarButton().controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(period).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(money(visible)).font(Theme.clockFont(30, weight: .semibold)).foregroundStyle(Theme.copper)
                    Text("API value").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                }
                HStack {
                    metric("Tokens", compact(total), Theme.teal)
                    Spacer()
                    metric("Cache read", compact(cached), Theme.violet)
                    Spacer()
                    metric("Input cached", input == 0 || incompleteSplit ? "—" : "\(Int(Double(cached) / Double(input) * 100))%", .primary)
                }
                Divider()
                HStack {
                    metric("Input · includes cache", compact(input) + (incompleteSplit ? "+" : ""), Theme.teal)
                    Spacer()
                    metric("Output", compact(output) + (incompleteSplit ? "+" : ""), Theme.copper)
                }.help("\(input.formatted()) input tokens (including cache reads/writes); \(output.formatted()) output tokens. Reasoning is included in output, not added twice.")
            }.padding(16).usageCard()

            if !allHistory {
                VStack(spacing: 4) {
                    HStack {
                        Button { weekOffset -= 1; selectedDay = nil } label: {
                            Image(systemName: "chevron.left").frame(width: 14, height: 16)
                        }.help("Previous week").accessibilityLabel("Previous week")
                        Spacer()
                        Button { selectedDay = nil } label: {
                            Text("\(start.formatted(.dateTime.month(.abbreviated).day())) – \(days[6].formatted(.dateTime.month(.abbreviated).day()))")
                                .font(.subheadline.weight(.semibold))
                        }.help("Show week totals")
                        Spacer()
                        Button { weekOffset += 1; selectedDay = nil } label: {
                            Image(systemName: "chevron.right").frame(width: 14, height: 16)
                        }.disabled(weekOffset >= 0).help("Next week").accessibilityLabel("Next week")
                    }.usageToolbarButton().controlSize(.small).padding(.horizontal, 4).padding(.bottom, 8)
                    ForEach(days, id: \.self) { day in
                        dayRow(day)
                    }
                }.padding(10).usageCard()
            }
            HStack {
                Text("By app").font(.callout.weight(.semibold))
                Spacer()
                Text(selectedDay == nil ? "Expand for models" : "Selected day").font(.caption)
            }.foregroundStyle(.secondary)
            if visible.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "moon.zzz").font(.title).foregroundStyle(Theme.teal)
                    Text(loading ? "Reading local activity…" : "No activity in this period")
                        .font(.callout.weight(.medium))
                    Text("Only apps with recorded usage appear here.").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 20)
            }
            ForEach(visible.sorted { $0.total > $1.total }, id: \.name) { tool in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(tool.models.filter { $0.total > 0 }, id: \.name) { model in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(model.name).lineLimit(1).help(model.name)
                                    Spacer()
                                    Text(model.cost.map { $0.formatted(.currency(code: "USD")) + (model.incompletePrice ? "+" : "") } ?? "Unavailable")
                                        .foregroundStyle(Theme.copper)
                                }.font(.subheadline.weight(.medium))
                                HStack {
                                    Text("Input \(model.input.map(compact) ?? "—")")
                                    Spacer()
                                    Text("Output \(model.output.map(compact) ?? "—")")
                                }.font(.subheadline).monospacedDigit()
                                Text("Of input: \(compact(model.cached)) cache read · \(compact(model.cacheWrite)) cache write")
                                    .font(.caption).foregroundStyle(.secondary)
                                DisclosureGroup("Model pricing · USD / 1M tokens") {
                                    if let rates = model.rates {
                                        ModelPricingView(rates: rates)
                                    } else {
                                        Text("No published rates available. Any dollar value above comes from the app's recorded estimate.")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }.font(.caption).padding(.top, 4)
                            }.help("\(model.total.formatted()) total; \(model.input.map { $0.formatted() } ?? "unknown") input; \(model.output.map { $0.formatted() } ?? "unknown") output; \(model.cached.formatted()) cache read; \(model.cacheWrite.formatted()) cache write")
                        }
                        Text(tool.note).font(.caption2).foregroundStyle(Theme.textFaint)
                    }.padding(.top, 10)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tool.provider == "Claude" ? "sparkle" : "terminal")
                            .foregroundStyle(tool.provider == "Claude" ? Theme.copper : Theme.teal)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tool.name).font(.callout.weight(.semibold))
                            Text("\(compact(tool.input)) in · \(compact(tool.output)) out\(tool.incompleteSplit ? " · partial" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                                .help("\(tool.total.formatted()) total tokens. Input includes cached tokens.")
                        }
                        Spacer()
                        Text(money([tool])).font(.callout.weight(.medium)).monospacedDigit()
                    }
                }.padding(14).usageCard()
            }
            VStack(alignment: .leading, spacing: 4) {
                Label(tools.first?.pricingStatus ?? "Loading prices…", systemImage: "globe")
                Text("Input includes cache reads/writes. Output includes reasoning. Estimated API value, not subscription charges. Current rates applied to local history. + means incomplete pricing or token breakdown.")
                if tools.contains(where: { $0.daily.contains { $0.day == nil && $0.total > 0 } }) {
                    Text("Undated usage appears only in All time.")
                }
            }.font(.caption2).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func metric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(Theme.statValue).foregroundStyle(color)
        }
    }
    private func dayRow(_ day: Date) -> some View {
        let entries = scoped(day)
        let count = entries.reduce(Int64(0)) { $0 + $1.total }
        let selected = selectedDay == day
        let future = day > calendar.startOfDay(for: Date())
        return Button { selectedDay = selected ? nil : day } label: {
            HStack(spacing: 10) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)))
                    .font(.subheadline.weight(calendar.isDateInToday(day) ? .bold : .regular)).frame(width: 30, alignment: .leading)
                GeometryReader { geometry in
                    Capsule().fill(Theme.trackFill)
                    Capsule().fill(selected ? Theme.copper : Theme.teal.opacity(0.65))
                        .frame(width: geometry.size.width * CGFloat(count) / CGFloat(peak))
                }.frame(height: 5)
                Text(future ? "—" : compact(count)).frame(width: 48, alignment: .trailing)
                Text(future ? "—" : money(entries)).frame(width: 65, alignment: .trailing).foregroundStyle(Theme.copper)
            }.font(.caption).monospacedDigit().padding(.horizontal, 9).padding(.vertical, 8)
                .background(selected ? Theme.teal.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(future)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .help("\(day.formatted(date: .complete, time: .omitted)): \(count.formatted()) tokens. Click for daily breakdown.")
    }
}

private struct ModelPricingView: View {
    let rates: ModelRate
    private func price(_ value: Double?) -> String {
        value.map { "$" + $0.formatted(.number.precision(.fractionLength(0...6))) } ?? "Not listed"
    }
    private func row(_ name: String, _ value: Double?) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(price(value)).monospacedDigit()
        }.font(.caption)
    }
    private func table(_ rate: ModelRate, title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            row("Uncached input", rate.input)
            row("Output", rate.output)
            row("Cache read", rate.cacheRead)
            row("Cache write", rate.cacheWrite)
            if rate.cacheWrite1h != nil { row("Cache write · 1 hour", rate.cacheWrite1h) }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(rates.source).font(.caption.weight(.medium))
                Spacer()
                if rates.source == "OpenRouter" {
                    Link("Catalog ↗", destination: URL(string: "https://openrouter.ai/models")!)
                        .font(.caption)
                }
            }
            table(rates, title: "Base · USD per million tokens")
            ForEach(Array(rates.tiers.enumerated()), id: \.offset) { _, tier in
                Divider()
                table(tier, title: "Prompts ≥ \(tier.minimumPrompt.formatted()) tokens")
            }
            Text("Current list rates, not subscription fees. Input tiers include cached tokens; unavailable rate fields may use a fallback estimate.")
                .font(.caption2).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
        }.padding(10).background(Theme.trackFill, in: RoundedRectangle(cornerRadius: 8)).padding(.top, 6)
    }
}
