import Foundation
import CryptoKit

struct ClaudeProfile: Codable, Identifiable, Equatable {
    private static let storageKey = "claudeProfiles.v1"
    let id: String
    var name: String
    let directory: URL

    var projects: URL { directory.appendingPathComponent("projects", isDirectory: true) }
    var displayPath: String { (directory.path as NSString).abbreviatingWithTildeInPath }

    private struct InvalidProfile: LocalizedError {
        var errorDescription: String? { "Enter a name and a full config folder path." }
    }

    init(name: String, path: String, home: URL) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" { path = home.path }
        if path.hasPrefix("~/") { path = home.appendingPathComponent(String(path.dropFirst(2))).path }
        guard !label.isEmpty, path.hasPrefix("/") else { throw InvalidProfile() }
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        self.init(name: label, directory: directory, home: home)
    }

    private init(name: String, directory: URL, home: URL) {
        self.name = name
        self.directory = directory
        if directory.path == Self.standardDirectory(".claude", home: home).path { id = "claude" }
        else if directory.path == Self.standardDirectory(".claude-team", home: home).path { id = "claude-team" }
        else {
            // A folder is the activity identity; renaming or re-adding it keeps its history.
            let digest = SHA256.hash(data: Data(directory.path.utf8)).map { String(format: "%02x", $0) }.joined()
            id = "claude-\(digest)"
        }
    }

    private static func standardDirectory(_ relative: String, home: URL) -> URL {
        home.appendingPathComponent(relative, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    static func initial(home: URL) -> [Self] {
        let personal = Self(name: "Personal", directory: standardDirectory(".claude", home: home), home: home)
        let team = Self(name: "Team", directory: standardDirectory(".claude-team", home: home), home: home)
        var folder = ObjCBool(false)
        guard !team.overlaps(personal),
              FileManager.default.fileExists(atPath: team.directory.path, isDirectory: &folder), folder.boolValue else { return [personal] }
        return [personal, team]
    }

    func overlaps(_ other: Self) -> Bool {
        let a = projects.resolvingSymlinksInPath().path
        let b = other.projects.resolvingSymlinksInPath().path
        return id == other.id || a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    static func load(home: URL, defaults: UserDefaults) -> [Self] {
        if let data = defaults.data(forKey: storageKey),
           let profiles = try? JSONDecoder().decode([Self].self, from: data) { return profiles }
        let profiles = initial(home: home)
        save(profiles, defaults: defaults)
        return profiles
    }

    static func save(_ profiles: [Self], defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(profiles), forKey: storageKey)
    }
}
