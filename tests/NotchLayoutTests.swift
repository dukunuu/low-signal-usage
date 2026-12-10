import Foundation

private func expect(_ condition: Bool, _ message: String) {
    if !condition { fatalError(message) }
}

private func usage(_ id: String, _ percents: [Double], error: String? = nil) -> ProviderUsage {
    let definition = ProviderDefinition(id: id, name: id, symbol: "sparkle", accent: .copper, pollInterval: 60)
    let windows = percents.enumerated().map { WindowUsage(id: "\(id)-\($0.offset)", title: "W\($0.offset)", percent: $0.element, reset: nil) }
    return ProviderUsage(definition: definition, snapshot: UsageSnapshot(windows: windows), error: error)
}

@main struct NotchLayoutTests {
    static func main() {
        // A 14-inch MacBook Pro: 1512-wide screen, 32-point notch, 650-point menu-bar areas each side.
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notched = NotchGeometry(screen: screen, safeAreaTop: 32, leftWidth: 650, rightWidth: 650, menuBarHeight: 24)
        expect(notched.isHardware, "safe-area inset means a camera housing")
        expect(notched.notch == CGRect(x: 650, y: 950, width: 212, height: 32), "notch sits between the menu-bar areas: \(notched.notch)")
        let island = notched.island(size: CGSize(width: 300, height: 120))
        expect(island == CGRect(x: 606, y: 862, width: 300, height: 120), "island hangs from the top, centered: \(island)")

        // A secondary display to the right, without a notch.
        let external = NotchGeometry(screen: CGRect(x: 1512, y: 0, width: 1920, height: 1080), safeAreaTop: 0,
                                     leftWidth: nil, rightWidth: nil, menuBarHeight: 24)
        expect(!external.isHardware && external.gap == 0, "no notch leaves no gap")
        expect(external.notch.midX == 2472 && external.notch.maxY == 1080, "stand-in is top center: \(external.notch)")

        // Missing or nonsensical auxiliary areas fall back rather than producing a negative notch.
        let odd = NotchGeometry(screen: screen, safeAreaTop: 32, leftWidth: 800, rightWidth: 800, menuBarHeight: 22)
        expect(!odd.isHardware && odd.notch.height == 24, "fallback keeps a usable height")

        // Highest Usage: the fullest healthy window leads; errors sink, ties keep layout order.
        let states = [usage("a", [40, 71]), usage("b", [99], error: "HTTP 500"), usage("c", [71, 12]), usage("d", [90])]
        let ids = { (list: [ProviderUsage]) in list.map(\.id) }
        let highest = IslandHeadline.ordered(states, focus: .highest, lastActive: [:])
        expect(ids(highest) == ["d", "a", "c", "b"], "highest order: \(ids(highest))")
        let headline = IslandHeadline.lead(highest)
        expect(headline?.state.id == "d" && headline?.window.id == "d-0", "fullest healthy window leads")
        expect(IslandHeadline.lead([usage("x", []), usage("b", [99], error: "x")]) == nil, "no healthy windows, no headline")
        expect(IslandHeadline.fullest(usage("a", [71, 71]))?.id == "a-0", "first window on ties")

        // Most Recent: the last account seen in use leads; unseen ones follow by fullest, as on a fresh launch.
        let now = Date(timeIntervalSince1970: 1_000_000)
        let recent = IslandHeadline.ordered(states, focus: .recent, lastActive: ["c": now, "a": now.addingTimeInterval(-60)])
        expect(ids(recent) == ["c", "a", "d", "b"], "recent order: \(ids(recent))")
        expect(ids(IslandHeadline.ordered(states, focus: .recent, lastActive: [:])) == ids(highest), "unseen matches highest")
        // A stale error keeps its recency, but the headline skips to the next healthy account.
        expect(IslandHeadline.lead(IslandHeadline.ordered(states, focus: .recent, lastActive: ["b": now]))?.state.id == "d",
               "errored recent account does not lead")

        // A chosen subscription leads, with the account its card shows first.
        var team = usage("claude-team", [5]); team = ProviderUsage(definition: ProviderDefinition(id: "claude-team", name: "Team",
            symbol: "sparkle", accent: .copper, pollInterval: 60, groupID: "claude-code"), snapshot: team.snapshot)
        var personal = usage("claude", [50]); personal = ProviderUsage(definition: ProviderDefinition(id: "claude", name: "Personal",
            symbol: "sparkle", accent: .copper, pollInterval: 60, groupID: "claude-code"), snapshot: personal.snapshot)
        let chosen = IslandHeadline.ordered([states[3], personal, team], focus: .subscription("claude-code"), lastActive: [:],
                                            selected: ["claude-code": "claude-team"])
        expect(ids(chosen) == ["claude-team", "claude", "d"], "chosen order: \(ids(chosen))")

        // Activity: a rising window counts; first fetches, resets and errors do not.
        var before = usage("a", [40, 71]); before.updated = now
        expect(IslandActivity.rose(from: before, to: usage("a", [41, 71])), "a rise counts")
        expect(!IslandActivity.rose(from: before, to: usage("a", [0, 71])), "a reset does not")
        expect(!IslandActivity.rose(from: usage("a", []), to: usage("a", [41, 71])), "the first fetch does not")
        expect(!IslandActivity.rose(from: before, to: usage("a", [50, 80], error: "x")), "an error does not")
        expect(IslandFocus(rawValue: IslandFocus.subscription("codex").rawValue) == .subscription("codex")
               && IslandFocus(rawValue: "junk") == .recent, "focus round-trips")

        let zero = Date(timeIntervalSince1970: 0)
        expect(Countdown.short(until: zero.addingTimeInterval(9_420), now: zero) == "2h 37m", "hours and minutes")
        expect(Countdown.short(until: zero.addingTimeInterval(367_200), now: zero) == "4d 6h", "days and hours")
        print("NotchLayoutTests passed")
    }
}
