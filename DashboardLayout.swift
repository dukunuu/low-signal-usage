import Foundation

// Hiding an item leaves its place in the order so it can be restored there.
struct DashboardLayout: Codable {
    enum Page: String, CaseIterable, Identifiable, Codable {
        case limits, activity
        var id: String { rawValue }
        var title: String { self == .limits ? "Limits" : "Activity" }
        var symbol: String { self == .limits ? "gauge.with.dots.needle.50percent" : "chart.bar.xaxis" }
    }

    private static let key = "dashboardLayout.v1"
    private var pages = Page.allCases.map(\.rawValue)
    private var cards = SubscriptionKind.allCases.map(\.rawValue)
    var hiddenPages: Set<String> = []
    var hiddenCards: Set<String> = []

    var orderedPages: [Page] { Self.normalized(pages, all: Page.allCases.map(\.rawValue)).compactMap(Page.init(rawValue:)) }
    var visiblePages: [Page] { orderedPages.filter { !hiddenPages.contains($0.id) } }
    var orderedCards: [SubscriptionKind] { Self.normalized(cards, all: SubscriptionKind.allCases.map(\.rawValue)).compactMap(SubscriptionKind.init(rawValue:)) }

    mutating func movePage(_ page: Page, by delta: Int) {
        pages = Self.moved(orderedPages.map(\.id), id: page.id, by: delta)
    }

    mutating func moveCard(_ kind: SubscriptionKind, by delta: Int) {
        cards = Self.moved(orderedCards.map(\.id), id: kind.id, by: delta)
    }

    private static func moved(_ values: [String], id: String, by delta: Int) -> [String] {
        guard let offset = values.firstIndex(of: id), values.indices.contains(offset + delta) else { return values }
        var result = values
        result.insert(result.remove(at: offset), at: offset + delta)
        return result
    }

    private static func normalized(_ saved: [String], all: [String]) -> [String] {
        var unseen = Set(all)
        let order = saved.filter { unseen.remove($0) != nil }
        return order + all.filter { unseen.contains($0) }
    }

    static func load(_ defaults: UserDefaults) -> Self {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
