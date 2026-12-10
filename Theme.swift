import SwiftUI
import AppKit

/// System colors and materials only, so every value follows Appearance,
/// Increase Contrast and Reduce Transparency the way first-party apps do.
enum Theme {
    // MARK: - Accents

    /// Claude, and every dollar figure.
    static let copper = Color(nsColor: .systemOrange)
    /// Codex, token counts, and the app's own mark.
    static let teal = Color(nsColor: .systemTeal)
    /// Mistral Vibe, and cache reads.
    static let violet = Color(nsColor: .systemPurple)
    /// Antigravity CLI.
    static let cobalt = Color(nsColor: .systemBlue)
    /// A window at or past 90%.
    static let urgent = Color(nsColor: .systemRed)

    // MARK: - Surfaces

    /// Content sits on quiet platters inside the glass popover; glass itself is
    /// reserved for controls, as Apple's Liquid Glass guidance asks.
    static let platter = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.075)
            : NSColor(white: 1, alpha: 0.55)
    })
    /// Opaque platter for Reduce Transparency.
    static let solidPlatter = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color(nsColor: .separatorColor)
    static let trackFill = Color.primary.opacity(0.08)
    /// Concentric with the panel: its 26-point corner minus the 12-point content inset.
    static let platterCorner: CGFloat = 14
}

private struct Platter: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var corner: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content
            .background(reduceTransparency ? Theme.solidPlatter : Theme.platter, in: shape)
            .overlay { shape.strokeBorder(Theme.hairline.opacity(reduceTransparency ? 0.8 : 0.25), lineWidth: 0.5).allowsHitTesting(false) }
    }
}

private struct GlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var tint: Color?
    var morphID: String?
    var namespace: Namespace.ID?
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            let glass = content.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            // Shapes sharing an ID inside a GlassEffectContainer morph into each other.
            if let morphID, let namespace { glass.glassEffectID(morphID, in: namespace) } else { glass }
        } else {
            content.background(tint ?? Theme.solidPlatter, in: Capsule())
                .overlay { Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5).allowsHitTesting(false) }
        }
    }
}

extension View {
    /// A grouped content surface, like a System Settings section or Control Center module.
    func platter(corner: CGFloat = Theme.platterCorner) -> some View { modifier(Platter(corner: corner)) }

    /// Interactive Liquid Glass for floating controls.
    func glassCapsule(tint: Color? = nil, morphID: String? = nil, in namespace: Namespace.ID? = nil) -> some View {
        modifier(GlassCapsule(tint: tint, morphID: morphID, namespace: namespace))
    }
}

// MARK: - Motion

/// One motion vocabulary for the whole panel: springs for movement, short eases for fades.
enum Motion {
    /// Navigation, toggles and anything that moves.
    static let spring = Animation.spring(duration: 0.42, bounce: 0.14)
    /// Data arriving: rings, numbers, bars.
    static let data = Animation.smooth(duration: 0.55)
    /// Fades used when Reduce Motion is on.
    static let fade = Animation.easeInOut(duration: 0.2)

    static func spring(reduced: Bool) -> Animation { reduced ? fade : spring }
}

private struct BlurSlide: ViewModifier {
    var offset: CGSize
    var active: Bool
    func body(content: Content) -> some View {
        content
            .offset(active ? offset : .zero)
            .scaleEffect(active ? 0.985 : 1)
            .blur(radius: active ? 8 : 0)
            .opacity(active ? 0 : 1)
    }
}

extension AnyTransition {
    /// Content arriving from `offset` while it sharpens and fades in; leaving content blurs out in place,
    /// so the direction is always right however quickly the user switches.
    static func blurSlide(from offset: CGSize, reduced: Bool = false) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: BlurSlide(offset: offset, active: true), identity: BlurSlide(offset: .zero, active: false)),
            removal: .modifier(active: BlurSlide(offset: .zero, active: true), identity: BlurSlide(offset: .zero, active: false)))
    }
}

/// A provider's mark on a colored squircle, in the manner of System Settings icons.
struct ProviderIcon: View {
    let symbol: String
    let accent: Color
    var size: CGFloat = 28

    /// Each tool's own mark, keyed by its provider symbol; the SF Symbol remains the fallback.
    private static let logoNames = [
        "sparkle": "Claude", "terminal": "Codex", "sun.max.fill": "Mistral",
        "sparkles": "Antigravity", "chevron.left.forwardslash.chevron.right": "OpenCode",
    ]
    @MainActor private static var logos: [String: NSImage] = [:]

    @MainActor private var logo: NSImage? {
        guard let name = Self.logoNames[symbol] else { return nil }
        if let cached = Self.logos[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        Self.logos[name] = image
        return image
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(accent.gradient)
            .frame(width: size, height: size)
            .overlay {
                if let logo {
                    Image(nsImage: logo).resizable().scaledToFit().padding(size * 0.2)
                } else {
                    Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: accent.opacity(0.35), radius: 3, y: 1)
            .accessibilityHidden(true)
    }
}

/// A capacity ring with the value in its center.
struct UsageRing: View {
    let progress: Double
    let label: String
    let color: Color
    var size: CGFloat = 44
    var lineWidth: CGFloat = 5

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0.001, progress))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(label).font(.system(size: size * 0.26, weight: .semibold, design: .rounded))
                .monospacedDigit().minimumScaleFactor(0.7).lineLimit(1).padding(.horizontal, lineWidth + 2)
                .contentTransition(.numericText(value: progress))
        }
        .frame(width: size, height: size)
        .animation(Motion.data, value: progress)
        .animation(Motion.data, value: color)
    }
}
