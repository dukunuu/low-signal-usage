import Foundation

enum UsageError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@main struct ActivityGroupingTests {
    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }

    static func main() {
        let day = Calendar.current.startOfDay(for: ISO8601DateFormatter().date(from: "2026-11-09T12:00:00Z")!)
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let after = Calendar.current.date(byAdding: .day, value: 1, to: next)!
        let codexRate = ModelRate(source: "Codex fixture", input: 1, output: 2, cacheRead: 0.1, cacheWrite: nil, cacheWrite1h: nil)
        let mistralRate = ModelRate(source: "Mistral fixture", input: 10, output: 20, cacheRead: 0.2, cacheWrite: nil, cacheWrite1h: nil)
        func tool(_ name: String, _ provider: String, _ model: ModelTokens) -> ToolTokens {
            var tool = ToolTokens(name: name, provider: provider, note: "\(provider) source note")
            tool.apply(["record": model])
            return tool
        }
        let piCodex = tool("Pi", "Codex", ModelTokens(name: "shared-model", total: 100, cached: 40, cacheWrite: 10,
            cost: 2, day: day, input: 80, output: 20, rates: codexRate))
        let piMistral = tool("Pi", "Mistral", ModelTokens(name: "shared-model", total: 200, cached: 90,
            cost: 3, day: next, input: 150, output: 50, rates: mistralRate))
        let dugixCodex = tool("dugix", "Codex", ModelTokens(name: "gpt-fixture", total: 400, cost: 4, input: 350, output: 50))
        let dugixMistral = tool("dugix", "Mistral", ModelTokens(name: "mistral-fixture", total: 600, cost: 6, input: 500, output: 100))
        let sources = [piMistral, dugixCodex, ToolTokens(name: "Empty", provider: "Codex"), piCodex,
                       ToolTokens(name: "Pi", provider: "Unused"), dugixMistral]
        let apps = AppTokens.grouped(sources)
        expect(apps.count == 2 && Set(apps.map(\.name)) == ["Pi", "dugix"], "Each app appears once across providers")
        expect(apps.map(\.name) == ["dugix", "Pi"], "App cards sort by combined usage")
        let pi = apps.first { $0.name == "Pi" }!
        expect(pi.total == 300 && pi.input == 230 && pi.output == 70 && !pi.incompleteSplit, "Pi header combines all provider counters")
        expect(pi.providers.count == 2 && pi.providers.map(\.provider) == ["Mistral", "Codex"], "Provider breakdowns remain available and sort by usage")
        expect(pi.providers.reduce(0) { $0 + $1.cost } == 5, "Combined header cost is the sum of original provider costs")
        expect(pi.providers.reduce(0) { $0 + $1.cached } == 130 && pi.providers.reduce(0) { $0 + $1.cacheWrite } == 10, "Grouping preserves cache counters")
        expect(pi.providers.allSatisfy { $0.models.count == 1 && $0.models[0].name == "shared-model" }, "Matching model names across providers are not merged")
        expect(pi.providers.first { $0.provider == "Codex" }?.models[0].rates?.source == "Codex fixture", "Codex rates retain their source")
        expect(pi.providers.first { $0.provider == "Mistral" }?.models[0].rates?.input == 10, "Mistral rates remain independent")
        expect(pi.providers.first { $0.provider == "Mistral" }?.note == "Mistral source note", "Provider notes survive grouping")
        expect(apps.reduce(0) { $0 + $1.total } == 1300, "Grouping does not double-count or discard tokens")
        expect(apps.flatMap(\.providers).reduce(0) { $0 + $1.cost } == 15, "Grouping preserves the overall estimate")

        let firstDay = AppTokens.grouped(sources.map { $0.scoped(from: day, to: next) })
        expect(firstDay.count == 1 && firstDay[0].name == "Pi" && firstDay[0].total == 100, "Date scopes apply before app totals are combined")
        expect(firstDay[0].providers.count == 1 && firstDay[0].providers[0].provider == "Codex", "Empty providers are omitted in the selected period")
        let secondDay = AppTokens.grouped(sources.map { $0.scoped(from: next, to: after) })
        expect(secondDay.count == 1 && secondDay[0].total == 200 && secondDay[0].id == firstDay[0].id, "An app keeps the same identity as its visible providers change")
        expect(firstDay[0].providers[0].models[0].rates?.source == "Codex fixture", "Scoped provider details retain pricing")
        expect(AppTokens.grouped([]).isEmpty, "No activity produces no app cards")
        expect(AppTokens.grouped([ToolTokens(name: "Pi", provider: "Codex")]).isEmpty, "Zero-usage app cards are omitted")

        let unknown = tool("Pi", "Other", ModelTokens(name: "Unknown model", total: 50))
        let partial = AppTokens.grouped([piCodex, unknown])[0]
        expect(partial.total == 150 && partial.input == 80 && partial.incompleteSplit, "Unknown token splits remain explicitly partial")
        expect(partial.providers.contains { $0.unpriced }, "Unpriced providers remain marked unavailable/partial")
        expect(partial.providers.reduce(0) { $0 + $1.cost } == 2, "Known costs are preserved alongside unknown costs")
        let tiedPi = tool("Pi", "Mistral", ModelTokens(name: "m", total: 100, input: 100, output: 0))
        let tiedDugix = tool("dugix", "Codex", ModelTokens(name: "m", total: 100, input: 100, output: 0))
        let tied = AppTokens.grouped([tiedPi, tiedDugix, piCodex])
        expect(tied.first?.providers.map(\.provider) == ["Codex", "Mistral"], "Equal provider totals use deterministic ordering")
        expect(AppTokens.grouped([tiedPi, tiedDugix]).map(\.name) == ["Pi", "dugix"], "Equal app totals use deterministic ordering")
        print("Activity grouping tests passed")
    }
}
