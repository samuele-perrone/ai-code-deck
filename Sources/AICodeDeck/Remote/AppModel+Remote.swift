import Foundation
import RemoteKit
import SystemConfiguration

/// How the app looks to a linked phone, and what a phone may ask it to do.
extension AppModel: RemoteHost {
    /// The name set in System Settings → General → Sharing, e.g. "Sam's MacBook Pro".
    var remoteMacName: String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac" }

    var remoteSessions: [RemoteSession] {
        sessions.map { s in
            RemoteSession(
                id: s.id, title: name(of: s), folder: s.cwd, status: status(of: s.id).rawValue,
                modified: s.modified,
                links: (links[s.id] ?? []).map { RemoteLink(url: $0.url, title: $0.displayTitle) },
                runningElsewhere: liveElsewhere.contains(s.id))
        }
    }

    var remoteTabs: [RemoteTab] {
        tabs.map { RemoteTab(id: $0.id, session: $0.sessionKey, title: title(for: $0), busy: $0.busy, stopped: $0.exitMessage) }
    }

    func remoteOutput(for tab: UUID) -> TerminalOutput? {
        guard let tab = tabs.first(where: { $0.id == tab }) else { return nil }
        // Tabs restored at launch start only when first shown; a phone counts.
        tab.startIfNeeded()
        return tab.output
    }

    func remoteInput(_ bytes: [UInt8], to tab: UUID) {
        tabs.first { $0.id == tab }?.sendInput(bytes)
    }

    func remoteFit(tab: UUID, cols: Int, rows: Int, viewer: UUID) {
        tabs.first { $0.id == tab }?.setRemoteSize(viewer: viewer, cols: cols, rows: rows)
    }

    func remoteAttach(file: URL, to tab: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == tab }) else { return false }
        tab.paste(DropTerminalView.shellEscape(file.path) + " ")
        return true
    }

    func remoteRelease(viewer: UUID) {
        tabs.forEach { $0.setRemoteSize(viewer: viewer, cols: 0, rows: 0) }
    }

    /// Opens the session in a new tab without changing which tab the Mac
    /// shows. Sessions running in another terminal are refused, as two
    /// processes would write to the same transcript.
    func remoteOpen(session key: String) -> UUID? {
        if let existing = tab(forSession: key) {
            existing.startIfNeeded()
            return existing.id
        }
        guard let s = session(key), !liveElsewhere.contains(key) else { return nil }
        let state = TabState(id: UUID(), sessionId: s.sessionId, cwd: s.cwd.isEmpty ? NSHomeDirectory() : s.cwd, provider: s.provider)
        let tab = TerminalTab(state: state, model: self)
        tabs.append(tab)
        if selectedTabID == nil { selectedTabID = tab.id }
        save()
        tab.startIfNeeded()
        return tab.id
    }

    /// Starts a new session in a folder, in a new tab, without changing which
    /// tab the Mac shows.
    func remoteNewSession(folder: String) -> UUID? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else { return nil }
        let provider = Providers.default
        let tab = TerminalTab(state: TabState(id: UUID(), sessionId: provider.newSessionID(), cwd: folder, provider: provider.id),
                              model: self)
        tabs.append(tab)
        if selectedTabID == nil { selectedTabID = tab.id }
        save()
        tab.startIfNeeded()
        return tab.id
    }

    func remoteDelete(sessions keys: [String]) -> String? {
        trash(keys.compactMap { session($0) })
    }

    func remoteSetStatus(_ status: String, for sessions: [String]) {
        guard let status = SessionStatus(rawValue: status) else { return }
        setStatus(status, for: Set(sessions))
    }

    func remoteRename(session key: String, to name: String) {
        guard let s = session(key) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[s.id] = (trimmed.isEmpty || trimmed == s.displayTitle) ? nil : String(trimmed.prefix(200))
        save()
    }
}
