import Foundation

@main
struct GhosttyPaletteTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let config = root.appendingPathComponent(".config/ghostty")
        let userThemes = config.appendingPathComponent("themes")
        let bundled = root.appendingPathComponent("bundled")
        try fm.createDirectory(at: userThemes, withIntermediateDirectories: true)
        try fm.createDirectory(at: bundled, withIntermediateDirectories: true)
        func write(_ text: String, _ path: URL) throws { try text.write(to: path, atomically: true, encoding: .utf8) }
        func load() -> [String: String] { GhosttyPalette.load(home: root, bundledThemes: bundled) }
        assert(load().isEmpty)
        try write("background = #232136\npalette = 6=#9ccfd8\n", bundled.appendingPathComponent("Rose Pine Moon"))
        try write("theme = Rose Pine Moon\n", config.appendingPathComponent("config.ghostty"))
        assert(load()["background"] == "#232136")
        assert(load()["palette.6"] == "#9ccfd8")
        try write("background = #123456\n", userThemes.appendingPathComponent("Rose Pine Moon"))
        assert(load()["background"] == "#123456")
        try write("theme = \"light:Other,dark:Rose Pine Moon\"\nforeground = #abcdef\npalette = 6 = #112233\n", config.appendingPathComponent("config.ghostty"))
        assert(load()["background"] == "#123456")
        assert(load()["foreground"] == "#abcdef")
        assert(load()["palette.6"] == "#112233")
        try write("theme = Missing\nbackground = invalid\n", config.appendingPathComponent("config.ghostty"))
        assert(load().isEmpty)
        try fm.removeItem(at: config.appendingPathComponent("config.ghostty"))
        try write("theme = Rose Pine Moon\n", config.appendingPathComponent("config"))
        assert(load()["background"] == "#123456")
        print("Ghostty palette tests passed")
        let actual = GhosttyPalette.load()
        print("Active background: \(actual["background"] ?? "fallback")")
    }
}
