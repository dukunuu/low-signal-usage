import SwiftUI
import AppKit

/// Ghostty's selected palette, resolved at launch. Low Signal is the fallback.
/// Only the accent hues are read: surfaces, text and chrome come from AppKit's
/// semantic colors so the app follows the system appearance.
///
/// This mirrors `Palette` in the Pomodoro app — same loader, same adaptation
/// rule — so the two share one design language rather than one screenshot.
enum Palette {
    static func hex(_ value: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }

    private static let values = GhosttyPalette.load()
    private static func color(_ key: String, _ fallback: UInt32) -> Color {
        let value = values[key]?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) ?? ""
        return hex(UInt32(value, radix: 16) ?? fallback)
    }

    // Terminal roles, named as the theme file names them. These are the dark
    // variants; `adaptive` derives the light-appearance counterpart.
    static let red = color("palette.1", 0xc0807e)
    static let green = color("palette.2", 0x91a58b)
    static let yellow = color("palette.3", 0xb88f76)
    static let blue = color("palette.4", 0x849aaf)
    static let magenta = color("palette.5", 0xa092b4)
    static let cyan = color("palette.6", 0x7fa6a2)
    static let brightRed = color("palette.9", 0xd39893)

    /// A terminal palette is tuned for a dark background; the same hex on a
    /// white sheet is washed out. This pairs each accent with a deeper, more
    /// saturated version of itself and lets AppKit pick per appearance, so one
    /// Ghostty theme reads correctly in both light and dark mode.
    static func adaptive(_ dark: Color) -> Color {
        let onDark = NSColor(dark)
        let onLight = deepened(onDark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? onDark : onLight
        })
    }

    private static func deepened(_ color: NSColor) -> NSColor {
        guard let srgb = color.usingColorSpace(.sRGB) else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        srgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return NSColor(hue: hue,
                       saturation: min(1, saturation * 1.55 + 0.12),
                       brightness: min(brightness, 0.62),
                       alpha: alpha)
    }
}

enum Theme {
    // MARK: - Accents
    //
    // The only colors the app chooses for itself. Everything that identifies a
    // provider, a window or a number keeps the terminal palette; every surface
    // and label is AppKit's.

    /// Codex, token counts, and the app's own mark.
    static let teal = Palette.adaptive(Palette.cyan)
    /// Claude, and every dollar figure.
    static let copper = Palette.adaptive(Palette.yellow)
    /// The weekly window and cache reads.
    static let violet = Palette.adaptive(Palette.magenta)
    /// A window at or past 90%.
    static let urgent = Palette.adaptive(Palette.brightRed)

    // MARK: - Semantic surfaces
    //
    // Named for the role rather than the shade, and resolved by AppKit, so
    // every one of these flips with System Settings › Appearance.

    /// Behind the content, when a material is not available.
    static let background = Color(nsColor: .windowBackgroundColor)

    /// A raised box on that background. `controlBackgroundColor` is the right
    /// answer in light mode — white on grey — but in dark mode it is *darker*
    /// than the window, which sinks a card instead of raising it. System
    /// Settings lifts its boxes with a white wash instead, so do the same.
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.06)
            : .controlBackgroundColor
    })

    static let border = Color(nsColor: .separatorColor)

    /// Unfilled track behind a progress bar. A translucent label tint rather
    /// than a fixed grey, so it sits correctly on glass or on an opaque card.
    static let trackFill = Color.primary.opacity(0.08)

    static let textMuted = Color.secondary
    /// Captions, footnotes and disclosure detail — one step quieter.
    static let textFaint = Color(nsColor: .tertiaryLabelColor)

    // MARK: - Typography

    /// Numerals that do not jitter as a counter ticks. SF Rounded is the face
    /// the system's own readouts use, and the one the Pomodoro clock uses.
    static func clockFont(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }

    /// The standard readout size for a labelled statistic.
    static let statValue = Font.system(.title3, design: .rounded).weight(.medium).monospacedDigit()

    static let cardCorner: CGFloat = 12
}
