import Foundation

/// Claude Code: sessions under ~/.claude/projects, resumed with `claude --resume`.
struct ClaudeProvider: SessionProvider {
    static let identifier = "claude"

    let id = ClaudeProvider.identifier
    let name = "Claude Code"

    func scanSessions(cache: inout [String: SessionScanner.CacheEntry]) -> [SessionInfo] {
        SessionScanner.scan(cache: &cache)
    }

    func sessionExists(_ sessionId: String) -> Bool {
        SessionScanner.sessionFileExists(sessionId)
    }

    func newSessionID() -> String { UUID().uuidString.lowercased() }

    func command(sessionId: String, resume: Bool) -> String {
        // A new session is started under an id chosen here, so the tab can
        // find it again before Claude has written anything to disk.
        "claude \(resume ? "--resume" : "--session-id") \(sessionId)"
    }

    func liveSessions() -> [LiveSession] { SessionScanner.liveSessions() }

    func scanUsage(cache: inout [String: UsageScanner.FileUsage], now: Date) -> UsageSummary? {
        UsageScanner.scan(cache: &cache, now: now)
    }

    func editedItems(for session: SessionInfo) -> [EditedItem] {
        ClaudeEditScanner.items(transcript: URL(fileURLWithPath: session.path), cwd: session.cwd)
    }

    func sidecars(for session: SessionInfo) -> [URL] {
        // The subagent folder next to the transcript, and an editor plugin's marker.
        [URL(fileURLWithPath: session.path).deletingPathExtension(),
         URL(fileURLWithPath: session.path + ".wakatime")]
    }
}
