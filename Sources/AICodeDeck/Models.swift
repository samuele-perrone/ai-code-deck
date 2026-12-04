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

/// One session of a coding-agent tool, as found on disk by its provider.
struct SessionInfo: Identifiable, Hashable, Codable {
    /// App-wide unique key (see `sessionKey`).
    var id: String
    /// Which `SessionProvider` this session belongs to.
    var provider: String
    /// The tool's own id for the session, used to resume it.
    var sessionId: String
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
    /// Optional so state saved before other tools were supported still loads.
    var provider: String?
}

struct PersistedState: Codable {
    var statuses: [String: SessionStatus] = [:]
    var tabs: [TabState] = []
    var selectedTab: UUID?
    /// Names given in the app. Optional so older state files still load.
    var names: [String: String]?
}

/// Something a session changed: a file on disk, or a page at a URL (such as
/// a published claude.ai Artifact).
struct EditedItem: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case file, link }

    var kind: Kind
    /// Absolute file path, or the URL.
    var location: String
    var title: String
    /// When the session last changed it.
    var date: Date?
    /// A file that no longer exists. Worked out when listing, not stored.
    var missing = false

    var id: String { location }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return kind == .file ? URL(fileURLWithPath: location).lastPathComponent : "Untitled artifact"
    }

    /// The same item changed again: keep the first title it was given and the latest date.
    func merging(_ other: EditedItem) -> EditedItem {
        var result = self
        if result.title.isEmpty { result.title = other.title }
        if let d = other.date, d > (result.date ?? .distantPast) { result.date = d }
        return result
    }

    private enum CodingKeys: String, CodingKey { case kind, location, title, date }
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
        let dir = base.appendingPathComponent("AICodeDeck")
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            // Carry tabs, statuses and names over from the app's previous name.
            let old = base.appendingPathComponent("ClaudeDeck/state.json")
            if fm.fileExists(atPath: old.path) {
                try? fm.copyItem(at: old, to: dir.appendingPathComponent("state.json"))
            }
        }
        return dir
    }()
    static let state = support.appendingPathComponent("state.json")
    static let scanCache = support.appendingPathComponent("scan-cache.json")
    static let usageCache = support.appendingPathComponent("usage-cache.json")
}
