import XCTest
@testable import AICodeDeck

/// Runs a shell command instead of a coding agent.
private struct ScriptProvider: SessionProvider {
    let id = "script"
    let name = "Script"
    let script: String
    func scanSessions(cache: inout [String: SessionScanner.CacheEntry]) -> [SessionInfo] { [] }
    func sessionExists(_ sessionId: String) -> Bool { false }
    func newSessionID() -> String { UUID().uuidString }
    func command(sessionId: String, resume: Bool) -> String { "/bin/sh -c '\(script)'" }
    func sidecars(for session: SessionInfo) -> [URL] { [] }
}

@MainActor
final class TerminalTabTests: XCTestCase {
    private func makeTab(_ script: String) -> TerminalTab {
        let state = TabState(id: UUID(), sessionId: "s", cwd: NSTemporaryDirectory(), provider: "script")
        return TerminalTab(state: state, model: nil, provider: ScriptProvider(script: script))
    }

    /// Collects what the tab writes for remote viewers until `text` appears.
    private func waitForOutput(_ tab: TerminalTab, containing text: String, timeout: TimeInterval = 15) -> String {
        let collected = Locked("")
        let seen = expectation(description: "output contains \(text)")
        seen.assertForOverFulfill = false
        let feed = tab.output.subscribe { bytes in
            let all = collected.update { $0 + String(decoding: bytes, as: UTF8.self) }
            if all.contains(text) { seen.fulfill() }
        }
        if String(decoding: feed.replay, as: UTF8.self).contains(text) { seen.fulfill() }
        wait(for: [seen], timeout: timeout)
        tab.output.unsubscribe(feed.id)
        return String(decoding: feed.replay, as: UTF8.self) + collected.value
    }

    func testOutputReachesRemoteViewersAndTheReplay() {
        let tab = makeTab("printf marker-one; sleep 2")
        tab.start()
        _ = waitForOutput(tab, containing: "marker-one")
        // A viewer joining afterwards gets it from the replay.
        let late = tab.output.subscribe { _ in }
        XCTAssertTrue(String(decoding: late.replay, as: UTF8.self).contains("marker-one"))
        tab.output.unsubscribe(late.id)
        XCTAssertNotEqual(tab.pid, 0)
        tab.close()
    }

    func testRemoteInputIsTypedIntoTheProcess() {
        let tab = makeTab("printf ready; read line; printf \"got-%s\" \"$line\"; sleep 2")
        tab.start()
        _ = waitForOutput(tab, containing: "ready")
        tab.sendInput(Array("abc\r".utf8))
        _ = waitForOutput(tab, containing: "got-abc")
        tab.close()
    }

    func testAFailedCommandShowsWhyItStopped() {
        let tab = makeTab("exit 3")
        tab.start()
        let stopped = expectation(description: "exit message")
        let watch = tab.$exitMessage.sink { if $0 != nil { stopped.fulfill() } }
        wait(for: [stopped], timeout: 15)
        watch.cancel()
        XCTAssertEqual(tab.exitMessage, "Script stopped (exit code 3).")
        XCTAssertEqual(tab.pid, 0)
    }
}

/// A value guarded by a lock, for collecting results across threads in tests.
final class Locked<T>: @unchecked Sendable {
    private var stored: T
    private let lock = NSLock()
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    @discardableResult
    func update(_ change: (T) -> T) -> T { lock.withLock { stored = change(stored); return stored } }
}
