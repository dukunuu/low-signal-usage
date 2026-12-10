import Foundation
import CoreGraphics

/// Where the app lives: a Dynamic Island–style shape around the camera housing, or a menu-bar icon.
enum BarPlacement: String, CaseIterable, Identifiable {
    case notch, menuBar
    static let key = "barPlacement"
    var id: String { rawValue }
    var title: String { self == .notch ? "Notch" : "Menu Bar" }

    static func load(_ defaults: UserDefaults) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .notch
    }

    func save(to defaults: UserDefaults) { defaults.set(rawValue, forKey: Self.key) }
}

/// The camera housing in screen coordinates (origin bottom-left), or a stand-in on screens without one.
struct NotchGeometry: Equatable {
    let notch: CGRect
    let isHardware: Bool

    /// `leftWidth` and `rightWidth` are the widths of `NSScreen.auxiliaryTopLeftArea` and `…TopRightArea`.
    init(screen: CGRect, safeAreaTop: CGFloat, leftWidth: CGFloat?, rightWidth: CGFloat?, menuBarHeight: CGFloat) {
        if safeAreaTop > 0, let left = leftWidth, let right = rightWidth, screen.width - left - right > 0 {
            notch = CGRect(x: screen.minX + left, y: screen.maxY - safeAreaTop,
                           width: screen.width - left - right, height: safeAreaTop)
            isHardware = true
        } else {
            // No camera housing: a zero-width notch, so the island is a compact pill at the top center.
            let height = max(menuBarHeight, 24)
            notch = CGRect(x: screen.midX, y: screen.maxY - height, width: 0, height: height)
            isHardware = false
        }
    }

    /// Space the island's content must leave clear for the camera.
    var gap: CGFloat { notch.width }

    /// An island of `size`, hanging from the top edge of the screen and centered on the notch.
    func island(size: CGSize) -> CGRect {
        CGRect(x: notch.midX - size.width / 2, y: notch.maxY - size.height, width: size.width, height: size.height)
    }
}

/// Which subscription leads the island: the one used most recently, the fullest, or one the user chose.
enum IslandFocus: Hashable {
    case recent, highest
    case subscription(String)

    static let key = "islandFocus"

    var rawValue: String {
        switch self {
        case .recent: return "recent"
        case .highest: return "highest"
        case .subscription(let id): return "subscription:\(id)"
        }
    }

    init(rawValue: String) {
        switch rawValue {
        case "highest": self = .highest
        case let value where value.hasPrefix("subscription:"): self = .subscription(String(value.dropFirst("subscription:".count)))
        default: self = .recent
        }
    }

    static func load(_ defaults: UserDefaults) -> Self { Self(rawValue: defaults.string(forKey: key) ?? "") }
    func save(to defaults: UserDefaults) { defaults.set(rawValue, forKey: Self.key) }
}

/// When each account was last seen in use: a window's percentage rising between two polls.
/// Percentages are coarse, so light use may not register until it moves a whole point.
enum IslandActivity {
    static let key = "islandLastActive"

    static func rose(from old: ProviderUsage, to new: ProviderUsage) -> Bool {
        guard old.updated != nil, new.error == nil else { return false }
        let previous = Dictionary(old.windows.map { ($0.id, $0.percent) }, uniquingKeysWith: max)
        return new.windows.contains { window in previous[window.id].map { window.percent > $0 } ?? false }
    }

    static func load(_ defaults: UserDefaults) -> [String: Date] {
        (defaults.dictionary(forKey: key) as? [String: Double] ?? [:]).mapValues(Date.init(timeIntervalSince1970:))
    }

    static func save(_ dates: [String: Date], to defaults: UserDefaults) {
        defaults.set(dates.mapValues(\.timeIntervalSince1970), forKey: key)
    }
}

/// The single figure the collapsed island shows, from the first healthy subscription in island order.
struct IslandHeadline {
    let state: ProviderUsage
    let window: WindowUsage

    /// Island order. `selected` maps a subscription to the account its card shows.
    static func ordered(_ states: [ProviderUsage], focus: IslandFocus, lastActive: [String: Date],
                        selected: [String: String] = [:]) -> [ProviderUsage] {
        let fullest = { (state: ProviderUsage) in state.error == nil ? Self.fullest(state)?.percent ?? -1 : -1 }
        let keyed = states.enumerated().map { (offset: $0.offset, state: $0.element) }
        let sorted: [(offset: Int, state: ProviderUsage)]
        switch focus {
        case .highest:
            sorted = keyed.sorted { (fullest($0.state), -$0.offset) > (fullest($1.state), -$1.offset) }
        case .recent:
            // Never-seen accounts fall back to the fullest, so a fresh launch matches Highest Usage.
            let seen = { (state: ProviderUsage) in lastActive[state.id]?.timeIntervalSince1970 ?? 0 }
            sorted = keyed.sorted { (seen($0.state), fullest($0.state), -$0.offset) > (seen($1.state), fullest($1.state), -$1.offset) }
        case .subscription(let group):
            let rank = { (state: ProviderUsage) -> Int in
                guard state.definition.groupID == group else { return 0 }
                return state.id == selected[group] ? 2 : 1
            }
            sorted = keyed.sorted { (rank($0.state), -$0.offset) > (rank($1.state), -$1.offset) }
        }
        return sorted.map(\.state)
    }

    /// The first healthy subscription in `ordered`, with its fullest window.
    static func lead(_ ordered: [ProviderUsage]) -> IslandHeadline? {
        for state in ordered where state.error == nil {
            if let window = fullest(state) { return IslandHeadline(state: state, window: window) }
        }
        return nil
    }

    /// A subscription's fullest window; the first on ties.
    static func fullest(_ state: ProviderUsage) -> WindowUsage? {
        state.windows.reduce(nil) { best, window in window.percent > (best?.percent ?? -.infinity) ? window : best }
    }
}

enum Countdown {
    /// Compact countdown, e.g. "2h 37m" or "4d 6h".
    static func short(until date: Date, now: Date = Date()) -> String {
        let minutes = max(1, Int(date.timeIntervalSince(now) / 60))
        let days = minutes / 1440, hours = minutes % 1440 / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }
}
