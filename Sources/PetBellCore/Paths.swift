import Foundation

public struct Home: Sendable {
    public let root: URL
    public let t3: URL
    public let codex: URL
    public let claude: URL
    public let support: URL
    public let openDesignData: URL
    public init(
        root: URL = FileManager.default.homeDirectoryForCurrentUser,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.root = root
        func dir(_ key: String, _ base: String) -> URL {
            if let s = env[key], s.hasPrefix("/") { return URL(fileURLWithPath: s) }
            return root.appendingPathComponent(base)
        }
        t3 = dir("T3CODE_HOME", ".t3")
        codex = dir("CODEX_HOME", ".codex")
        claude = dir("CLAUDE_CONFIG_DIR", ".claude")
        openDesignData = dir(
            "OD_DATA_DIR", "Library/Application Support/Open Design/namespaces/release-stable/data")
        support = root.appendingPathComponent("Library/Application Support/PetBell")
    }
    public var inbox: URL { support.appendingPathComponent("Inbox") }
    public var alma: URL { root.appendingPathComponent("Library/Application Support/alma") }
    var orcaDB: URL { root.appendingPathComponent("Library/Application Support/orca/agent-session-domain.db") }
    var geminiLogs: URL { root.appendingPathComponent("Library/Caches/com.google.GeminiMacOS/Logs") }
    var antigravityDB: URL { root.appendingPathComponent(".gemini/antigravity/conversation_summaries.db") }
    public var t3DB: URL { t3.appendingPathComponent("userdata/statev2.sqlite") }
    public var runtime: URL { t3.appendingPathComponent("userdata/server-runtime.json") }
    public func cli(_ source: Source) -> URL? {
        let name = source.rawValue
        var candidates = [
            root.appendingPathComponent(".local/bin/" + name), URL(fileURLWithPath: "/usr/local/bin/" + name),
            URL(fileURLWithPath: "/opt/homebrew/bin/" + name),
        ]
        if source == .t3 { candidates.insert(t3.appendingPathComponent("bin/t3"), at: 0) }
        if source == .orca {
            candidates.insert(URL(fileURLWithPath: "/Applications/Orca.app/Contents/Resources/bin/orca"), at: 0)
        }
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }
}
