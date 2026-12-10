import AppKit
import SwiftUI

/// A Dynamic Island–style home for the app: a black shape that grows out of the camera housing,
/// shows the fullest limit beside it, expands on hover, and opens the usage panel on click.
/// Screens without a notch get a compact pill at the top center instead.
@MainActor
final class NotchIsland: ObservableObject {
    @Published private(set) var expanded = false
    @Published private(set) var geometry: NotchGeometry
    /// The island's current size, reported by the view; the rest of the window lets clicks through.
    fileprivate var islandSize = CGSize.zero
    private(set) var screen: NSScreen
    private let window = NotchWindow()
    private let onOpen: (NSRect, NSScreen) -> Void
    private let isPanelOpen: () -> Bool
    private var monitors: [Any] = []
    private var poll: Timer?
    private var pending: Task<Void, Never>?
    private var hovering = false
    /// Development aid: hold the island open for captures.
    var pinned = false { didSet { setExpanded(pinned || hovering) } }

    /// Room for the largest expanded island; only the island itself takes the mouse.
    private static let canvas = CGSize(width: 460, height: 360)

    init(model: AppDelegate, onOpen: @escaping (NSRect, NSScreen) -> Void, isPanelOpen: @escaping () -> Bool) {
        let screen = Self.preferredScreen()
        self.screen = screen
        geometry = Self.geometry(for: screen)
        self.onOpen = onOpen
        self.isPanelOpen = isPanelOpen
        let hosting = FirstClickHostingView(rootView: NotchIslandView(model: model, island: self))
        hosting.sizingOptions = []
        window.contentView = hosting
        placeWindow()
        window.orderFrontRegardless()
        // Moving the mouse needs no permission to observe; key events would.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.track() }
            return event
        }) { monitors.append(local) }
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        stopPolling()
        pending?.cancel()
        window.orderOut(nil)
    }

    /// Follows display changes: a new arrangement, resolution, or the built-in display closing.
    func relayout() {
        screen = Self.preferredScreen()
        geometry = Self.geometry(for: screen)
        placeWindow()
    }

    /// The click on the island: collapse, then open or close the panel just below the camera.
    func activate() {
        pending?.cancel()
        setExpanded(false)
        onOpen(geometry.island(size: CGSize(width: max(geometry.gap, 1), height: geometry.notch.height)), screen)
    }

    /// The display with the camera housing, else the one carrying the menu bar.
    private static func preferredScreen() -> NSScreen {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first ?? NSScreen.main!
    }

    private static func geometry(for screen: NSScreen) -> NotchGeometry {
        NotchGeometry(screen: screen.frame, safeAreaTop: screen.safeAreaInsets.top,
                      leftWidth: screen.auxiliaryTopLeftArea?.width, rightWidth: screen.auxiliaryTopRightArea?.width,
                      menuBarHeight: NSStatusBar.system.thickness)
    }

    private func placeWindow() {
        let size = Self.canvas
        let frame = NSRect(x: geometry.notch.midX - size.width / 2, y: screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        window.setFrame(frame, display: true)
    }

    private func track() {
        let size = islandSize == .zero ? geometry.notch.size : islandSize
        // A little slack above and below, so the screen's top edge and the island's rim both count.
        let inside = geometry.island(size: size).insetBy(dx: -2, dy: -4).contains(NSEvent.mouseLocation)
        window.ignoresMouseEvents = !inside
        guard inside != hovering else { return }
        hovering = inside
        // Over our own window the monitors go quiet; poll until the pointer leaves.
        if inside { startPolling() } else { stopPolling() }
        pending?.cancel()
        pending = Task { [weak self] in
            // A short dwell before growing, so passing through to the menu bar does not open it.
            try? await Task.sleep(for: .milliseconds(inside ? 120 : 280))
            guard let self, !Task.isCancelled else { return }
            self.setExpanded(inside && !self.isPanelOpen())
        }
    }

    private func setExpanded(_ value: Bool) {
        let value = value || pinned
        guard expanded != value else { return }
        expanded = value
    }

    private func startPolling() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
    }

    private func stopPolling() {
        poll?.invalidate()
        poll = nil
    }
}

/// Floats above the menu bar on every Space, including over full-screen apps, and never takes focus.
private final class NotchWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        setAccessibilitySubrole(.floatingWindow)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The island answers the first click even while another app is active.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The camera housing's silhouette: concave flares where it meets the top edge, rounded below.
struct NotchShape: Shape {
    var flare: CGFloat
    var corner: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(flare, corner) }
        set { flare = newValue.first; corner = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let corner = min(corner, (rect.height - flare) / 2, (rect.width - 2 * flare) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + flare, y: rect.minY + flare), control: CGPoint(x: rect.minX + flare, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + flare, y: rect.maxY - corner))
        path.addQuadCurve(to: CGPoint(x: rect.minX + flare + corner, y: rect.maxY), control: CGPoint(x: rect.minX + flare, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - flare - corner, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - flare, y: rect.maxY - corner), control: CGPoint(x: rect.maxX - flare, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - flare, y: rect.minY + flare))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - flare, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

private struct NotchIslandView: View {
    @ObservedObject var model: AppDelegate
    @ObservedObject var island: NotchIsland
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let wing: CGFloat = 38
    private let expandedWidth: CGFloat = 400

    var body: some View {
        let geometry = island.geometry
        let expanded = island.expanded
        let headline = IslandHeadline.lead(model.islandStates)
        // With nothing to report, the island hides inside the camera housing.
        let showsWings = expanded || headline != nil || !geometry.isHardware
        let flare: CGFloat = expanded ? 14 : 6
        let shape = NotchShape(flare: flare, corner: expanded ? 28 : (geometry.isHardware ? 12 : geometry.notch.height / 2))
        let inset = flare + (expanded ? 16 : 6)
        let collapsedWidth = geometry.gap + (showsWings ? wing * 2 : 0) + inset * 2
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsWings {
                    leading(headline).frame(width: wing, alignment: .leading).transition(.opacity)
                }
                Spacer(minLength: geometry.gap)
                if showsWings {
                    trailing(headline).frame(width: wing, alignment: .trailing).transition(.opacity)
                }
            }
            .frame(height: geometry.notch.height)
            if expanded {
                details.transition(.blurSlide(from: CGSize(width: 0, height: -14), reduced: reduceMotion))
            }
        }
        .padding(.horizontal, inset)
        .frame(width: expanded ? max(expandedWidth, collapsedWidth) : collapsedWidth)
        .background(.black, in: shape)
        .clipShape(shape)
        .contentShape(shape)
        .shadow(color: .black.opacity(expanded ? 0.4 : 0), radius: 18, y: 8)
        .onTapGesture { island.activate() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { island.islandSize = $0 }
        .accessibilityElement(children: expanded ? .contain : .ignore)
        .accessibilityLabel("AI subscription usage")
        .accessibilityValue(headline.map { "\($0.state.name) \($0.window.title), \($0.window.percentage) used" } ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { island.activate() }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? Motion.fade : .spring(duration: 0.4, bounce: 0.24), value: expanded)
        .animation(Motion.spring(reduced: reduceMotion), value: showsWings)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func leading(_ headline: IslandHeadline?) -> some View {
        if let headline {
            ProviderIcon(symbol: headline.state.definition.symbol, accent: headline.state.definition.accent.color, size: 18)
                .id(headline.state.id)
        } else {
            Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    @ViewBuilder private func trailing(_ headline: IslandHeadline?) -> some View {
        if let headline {
            Text(headline.window.percentage)
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.7).lineLimit(1)
                .foregroundStyle(headline.window.percent >= 90 ? Theme.urgent : .white)
                .contentTransition(.numericText(value: headline.window.percent))
                .animation(Motion.data, value: headline.window.percent)
        } else if model.loading {
            ProgressView().controlSize(.mini)
        }
    }

    private var details: some View {
        let states = Array(model.islandStates.prefix(6))
        return VStack(spacing: 10) {
            if states.isEmpty {
                Text("No subscriptions shown").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            ForEach(states) { IslandRow(state: $0) }
            HStack(spacing: 4) {
                updated
                Spacer()
                Text("Open Usage")
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            }
            .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
        }
        .padding(.top, 10).padding(.bottom, 16)
    }

    @ViewBuilder private var updated: some View {
        if model.loading {
            Text("Updating…")
        } else if let date = model.visibleStates.compactMap(\.updated).max() {
            Text("Updated \(Text(date, style: .relative)) ago")
        }
    }
}

/// One subscription in the expanded island: its fullest window as a bar.
private struct IslandRow: View {
    let state: ProviderUsage

    var body: some View {
        let window = state.error == nil ? IslandHeadline.fullest(state) : nil
        let accent = state.definition.accent.color
        HStack(spacing: 10) {
            ProviderIcon(symbol: state.definition.symbol, accent: accent, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(detail(window)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if let window {
                let color = window.percent >= 90 ? Theme.urgent : accent
                VStack(alignment: .trailing, spacing: 4) {
                    Text(window.percentage).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(window.percent >= 90 ? Theme.urgent : .white)
                    Capsule().fill(.white.opacity(0.14)).frame(width: 84, height: 5)
                        .overlay(alignment: .leading) {
                            Capsule().fill(color.gradient).frame(width: window.progress > 0 ? max(5, 84 * window.progress) : 0)
                        }
                }
            } else if state.error != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.name)
        .accessibilityValue(window.map { "\($0.title), \($0.percentage) used" } ?? detail(nil))
    }

    private func detail(_ window: WindowUsage?) -> String {
        if let error = state.error { return error }
        guard let window else { return state.summary }
        var text = window.group.map { "\($0) · \(window.title)" } ?? window.title
        if let reset = window.reset { text += reset > Date() ? " · resets in \(Countdown.short(until: reset))" : " · reset due" }
        return text
    }
}
