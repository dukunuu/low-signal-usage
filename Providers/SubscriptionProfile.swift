import Foundation

// These profiles affect subscription polling only. Activity keeps its existing sources.
enum SubscriptionKind: String, CaseIterable, Identifiable, Codable {
    case claude = "claude-code", codex, vibe, antigravity, opencode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "ChatGPT / Codex"
        case .vibe: return "Mistral Vibe"
        case .antigravity: return "Antigravity CLI"
        case .opencode: return "OpenCode Go"
        }
    }
    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "terminal"
        case .vibe: return "sun.max.fill"
        case .antigravity: return "sparkles"
        case .opencode: return "chevron.left.forwardslash.chevron.right"
        }
    }
    var selectionKey: String {
        switch self {
        case .claude: return "selectedClaudeAccount"
        case .codex: return "selectedCodexAccount"
        case .vibe: return "selectedVibeAccount"
        case .antigravity: return "selectedAntigravityAccount"
        case .opencode: return "selectedOpenCodeAccount"
        }
    }
    var pathLabel: String {
        switch self {
        case .claude: return "CLAUDE_CONFIG_DIR · e.g. ~/.claude-work"
        case .codex: return "CODEX_HOME · e.g. ~/.codex-work"
        case .vibe: return "VIBE_HOME · e.g. ~/.vibe-work"
        case .antigravity: return "Isolated HOME · e.g. ~/.agy-work"
        case .opencode: return "Pi agent folder · e.g. ~/.pi-work/agent"
        }
    }
}

struct SubscriptionProfile: Codable, Identifiable {
    private static let key = "extraSubscriptions.v1"
    let id: String
    let kind: SubscriptionKind
    var name: String
    let directory: URL
    var displayPath: String { (directory.path as NSString).abbreviatingWithTildeInPath }

    init(kind: SubscriptionKind, name: String, path: String, home: URL) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = path == "~" ? home.path : path.hasPrefix("~/") ? home.appendingPathComponent(String(path.dropFirst(2))).path : path
        guard kind != .claude, !label.isEmpty, absolute.hasPrefix("/") else {
            throw UsageError.message("Enter an account name and an absolute folder path.")
        }
        let directory = URL(fileURLWithPath: absolute, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let defaultDirectory: URL
        switch kind {
        case .codex: defaultDirectory = home.appendingPathComponent(".codex")
        case .vibe: defaultDirectory = home.appendingPathComponent(".vibe")
        case .opencode: defaultDirectory = home.appendingPathComponent(".pi/agent")
        default: defaultDirectory = home
        }
        guard directory.path != defaultDirectory.resolvingSymlinksInPath().path else {
            throw UsageError.message("That folder is already tracked by the default account.")
        }
        self.id = "\(kind.rawValue)-\(UUID().uuidString)"
        self.kind = kind
        self.name = label
        self.directory = directory
    }

    static func load(_ defaults: UserDefaults) -> [Self] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Self].self, from: $0) } ?? []
    }

    static func save(_ profiles: [Self], to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(profiles), forKey: key)
    }
}
