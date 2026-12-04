import Foundation

/// One coding-agent tool the app can list and run sessions for.
///
/// The terminal tabs do not care which tool runs inside them. Everything
/// tool-specific — where sessions are stored, how to resume one, how to tell
/// what a running process is doing — sits behind this protocol. To support
/// another tool, add a type that conforms to it and list it in `Providers.all`.
protocol SessionProvider: Sendable {
    /// Stable identifier, stored in saved state. Never change it once shipped.
    var id: String { get }
    /// Name shown to the user.
    var name: String { get }

    /// Lists every session on disk. `cache` is this provider's own cache,
    /// keyed however the provider likes; the app only stores it.
    func scanSessions(cache: inout [String: SessionScanner.CacheEntry]) -> [SessionInfo]

    /// Whether a session with this id already exists on disk.
    func sessionExists(_ sessionId: String) -> Bool

    /// An id for a brand-new session.
    func newSessionID() -> String

    /// The shell command that starts (`resume == false`) or resumes a session.
    /// It is run through the user's login shell in the session's folder.
    func command(sessionId: String, resume: Bool) -> String

    /// Running processes of this tool and the session each is on. Tools that
    /// cannot report this return an empty list; tabs then do not follow
    /// session changes or show a busy indicator.
    func liveSessions() -> [LiveSession]

    /// Token usage for the last days, or nil when the tool does not record it.
    func scanUsage(cache: inout [String: UsageScanner.FileUsage], now: Date) -> UsageSummary?

    /// Extra files that belong to a session and go to the Trash with it.
    func sidecars(for session: SessionInfo) -> [URL]

    /// Pages the session refers to (published, opened or pasted), most
    /// recently mentioned first. Called for every session on each refresh,
    /// so it should only read what is new.
    func links(for session: SessionInfo) -> [SessionLink]
}

extension SessionProvider {
    func links(for session: SessionInfo) -> [SessionLink] { [] }
    func liveSessions() -> [LiveSession] { [] }
    func scanUsage(cache: inout [String: UsageScanner.FileUsage], now: Date) -> UsageSummary? { nil }
    func sidecars(for session: SessionInfo) -> [URL] { [] }

    /// The app-wide unique key for one of this provider's sessions.
    func key(for sessionId: String) -> String { sessionKey(provider: id, sessionId: sessionId) }
}

/// Session keys identify a session across all providers; statuses and custom
/// names are stored under them. Claude keys are the bare session id, because
/// state saved before other tools were supported used that.
func sessionKey(provider: String, sessionId: String) -> String {
    provider == ClaudeProvider.identifier ? sessionId : "\(provider):\(sessionId)"
}

enum Providers {
    static let all: [any SessionProvider] = [ClaudeProvider()]
    static let `default`: any SessionProvider = all[0]

    /// Saved state from before providers existed has no provider id; it was Claude.
    static func named(_ id: String?) -> any SessionProvider {
        all.first { $0.id == id } ?? `default`
    }
}
