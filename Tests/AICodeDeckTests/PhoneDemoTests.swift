import Network
import RemoteKit
import XCTest
@testable import AICodeDeck

/// A stand-in Mac for trying the iPhone app against the real server, with
/// made-up sessions and tabs running shell scripts. Off unless asked for:
///
///     PHONE_DEMO=600 PHONE_DEMO_INVITE=/tmp/invite.txt swift test --filter PhoneDemo
///
/// It writes a link code to PHONE_DEMO_INVITE and serves for PHONE_DEMO
/// seconds. RELAY_URL adds the relay.
@MainActor
final class PhoneDemoTests: XCTestCase {
    func testServeADemoMacForThePhone() throws {
        let env = ProcessInfo.processInfo.environment
        guard let seconds = env["PHONE_DEMO"].flatMap(Double.init), let invitePath = env["PHONE_DEMO_INVITE"] else {
            throw XCTSkip("Set PHONE_DEMO and PHONE_DEMO_INVITE to serve a demo Mac")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("phone-demo")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let host = DemoHost()
        let relay = env["RELAY_URL"].flatMap(URL.init(string:))
        let server = RemoteServer(store: RemoteStore(directory: directory, keychain: false), host: host, relay: relay,
                                  uploads: directory.appendingPathComponent("Uploads"))
        server.start(port: .any, advertise: true, macName: host.remoteMacName)
        defer { server.stop(); host.tabs.forEach { $0.close() } }

        let invite = server.makeInvite(macName: host.remoteMacName)
        var url = invite.url
        if env["PHONE_DEMO_RELAY_ONLY"] != nil {
            // Pretend the phone is away: the code's nearby addresses do not answer.
            var away = invite
            away.direct = ["10.255.255.1:1"]
            url = away.url
        }
        try url.write(toFile: invitePath, atomically: true, encoding: .utf8)

        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            server.broadcast()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
        }
    }
}

@MainActor
private final class DemoHost: RemoteHost {
    var tabs: [TerminalTab] = []
    var statuses: [String: String] = [:]
    var tabSessions: [UUID: String] = [:]

    init() {
        tabs.append(makeTab(session: "s1", script: Self.claudeLike(title: "Fix the login bug")))
        tabs.append(makeTab(session: "s2", script: Self.claudeLike(title: "Write the release notes")))
    }

    var remoteMacName: String { "Demo Mac" }

    var remoteSessions: [RemoteSession] {
        let now = Date()
        func session(_ id: String, _ title: String, _ folder: String, _ minutes: Double, _ status: String,
                     links: [RemoteLink] = []) -> RemoteSession {
            RemoteSession(id: id, title: title, folder: folder, status: statuses[id] ?? status,
                          modified: now.addingTimeInterval(-minutes * 60), links: links, runningElsewhere: false)
        }
        return [
            session("s1", "Fix the login bug", "/Users/demo/Sites/shop", 2, "active"),
            session("s2", "Write the release notes", "/Users/demo/Sites/ai-code-deck", 15, "active",
                    links: [RemoteLink(url: "https://claude.ai/artifact/demo", title: "Release notes draft")]),
            session("s3", "Refactor the payment flow", "/Users/demo/Sites/shop", 90, "active"),
            session("s4", "Investigate flaky tests", "/Users/demo/Sites/api", 60 * 26, "completed"),
            session("s5", "Old experiment", "/Users/demo/Sites/lab", 60 * 24 * 9, "archived"),
        ].filter { !deleted.contains($0.id) }
    }

    var remoteTabs: [RemoteTab] {
        tabs.map { tab in
            let session = tabSessions[tab.id] ?? ""
            let title = remoteSessions.first { $0.id == session }?.title ?? "Tab"
            return RemoteTab(id: tab.id, session: session, title: title, busy: session == "s1", stopped: nil)
        }
    }

    func remoteOutput(for id: UUID) -> TerminalOutput? {
        guard let tab = tabs.first(where: { $0.id == id }) else { return nil }
        tab.startIfNeeded()
        return tab.output
    }

    func remoteInput(_ bytes: [UInt8], to id: UUID) {
        tabs.first { $0.id == id }?.sendInput(bytes)
    }

    func remoteOpen(session: String) -> UUID? {
        if let existing = tabSessions.first(where: { $0.value == session }) { return existing.key }
        guard let info = remoteSessions.first(where: { $0.id == session }) else { return nil }
        let tab = makeTab(session: session, script: Self.claudeLike(title: info.title))
        tabs.append(tab)
        return tab.id
    }

    func remoteNewSession(folder: String) -> UUID? {
        let tab = makeTab(session: "new-\(UUID().uuidString.prefix(4))", script: Self.claudeLike(title: "New session"))
        tabs.append(tab)
        return tab.id
    }

    func remoteSetStatus(_ status: String, for sessions: [String]) { sessions.forEach { statuses[$0] = status } }
    var deleted: Set<String> = []
    func remoteDelete(sessions: [String]) -> String? { deleted.formUnion(sessions); return nil }
    func remoteRename(session: String, to name: String) {}
    func remoteFit(tab id: UUID, cols: Int, rows: Int, viewer: UUID) {
        tabs.first { $0.id == id }?.setRemoteSize(viewer: viewer, cols: cols, rows: rows)
    }
    func remoteRelease(viewer: UUID) { tabs.forEach { $0.setRemoteSize(viewer: viewer, cols: 0, rows: 0) } }
    func remoteAttach(file: URL, to id: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }) else { return false }
        tab.paste(DropTerminalView.shellEscape(file.path) + " ")
        return true
    }

    private func makeTab(session: String, script: String) -> TerminalTab {
        let tab = TerminalTab(state: TabState(id: UUID(), sessionId: session, cwd: NSTemporaryDirectory(), provider: "demo"),
                              model: nil, provider: DemoProvider(script: script))
        tabSessions[tab.id] = session
        return tab
    }

    /// Something that looks a little like an agent waiting for input, and
    /// echoes what is typed.
    static func claudeLike(title: String) -> String {
        #"printf "\033[1;35m* Claude\033[0m  \#(title)\n\n"; "#
            + #"i=1; while [ $i -le 40 ]; do printf "\033[36m*\033[0m Step %s: checked \033[1mfile_%s.swift\033[0m and it looks fine\n" $i $i; i=$((i+1)); done; "#
            + #"printf "\n\033[32mDone.\033[0m What next?\n\033[90m> \033[0m"; "#
            + #"while read line; do printf "\033[33mYou said:\033[0m %s\n\033[90m> \033[0m" "$line"; done"#
    }
}

private struct DemoProvider: SessionProvider {
    let id = "demo", name = "Demo"
    let script: String
    func scanSessions(cache: inout [String: SessionScanner.CacheEntry]) -> [SessionInfo] { [] }
    func sessionExists(_ sessionId: String) -> Bool { false }
    func newSessionID() -> String { UUID().uuidString }
    func command(sessionId: String, resume: Bool) -> String { "/bin/sh -c '\(script)'" }
    func sidecars(for session: SessionInfo) -> [URL] { [] }
}
