import Foundation

enum SessionStatus: String, Codable, CaseIterable {
    case active, completed, archived

    var label: String {
        switch self {
        case .active: return "Active"
        case .completed: return "Completed"
        case .archived: return "Archived"
        }
    }

    var symbol: String {
        switch self {
        case .active: return "circle"
        case .completed: return "checkmark.circle.fill"
        case .archived: return "archivebox.fill"
        }
    }
}

enum SessionFilter: String, CaseIterable, Identifiable {
    case active, completed, archived, all
    var id: String { rawValue }

    var label: String {
        switch self {
        case .active: return "Active"
        case .completed: return "Done"
        case .archived: return "Archived"
        case .all: return "All"
        }
    }

    func matches(_ status: SessionStatus) -> Bool {
        switch self {
        case .active: return status == .active
        case .completed: return status == .completed
        case .archived: return status == .archived
        case .all: return true
        }
    }
}

/// One Claude Code session, read from ~/.claude/projects/<project>/<id>.jsonl
struct SessionInfo: Identifiable, Hashable, Codable {
    var id: String
    var path: String
    var projectDir: String
    var cwd: String
    var title: String
    var lastPrompt: String
    var modified: Date
    var size: Int64

    var displayTitle: String {
        if !title.isEmpty { return title }
        if !lastPrompt.isEmpty { return lastPrompt }
        return "Untitled session"
    }
}

struct ProjectGroup: Identifiable {
    var id: String
    var cwd: String
    var sessions: [SessionInfo]

    var name: String { abbreviatePath(cwd) }
}

struct TabState: Codable, Identifiable {
    var id: UUID
    var sessionId: String
    var cwd: String
}

struct PersistedState: Codable {
    var statuses: [String: SessionStatus] = [:]
    var tabs: [TabState] = []
    var selectedTab: UUID?
    /// Names given in ClaudeDeck. Optional so older state files still load.
    var names: [String: String]?
}

struct LiveSession {
    var pid: Int32
    var sessionId: String
    var busy: Bool
}

func abbreviatePath(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}

enum AppPaths {
    static let claudeDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude")
    static let projects = claudeDir.appendingPathComponent("projects")
    static let liveSessions = claudeDir.appendingPathComponent("sessions")

    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ClaudeDeck")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    static let state = support.appendingPathComponent("state.json")
    static let scanCache = support.appendingPathComponent("scan-cache.json")
    static let usageCache = support.appendingPathComponent("usage-cache.json")
}
