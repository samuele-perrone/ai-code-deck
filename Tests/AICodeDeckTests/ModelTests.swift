import XCTest
@testable import AICodeDeck

final class ModelTests: XCTestCase {
    func testFilterMatchesStatus() {
        XCTAssertTrue(SessionFilter.active.matches(.active))
        XCTAssertFalse(SessionFilter.active.matches(.completed))
        XCTAssertTrue(SessionFilter.completed.matches(.completed))
        XCTAssertTrue(SessionFilter.archived.matches(.archived))
        for status in SessionStatus.allCases {
            XCTAssertTrue(SessionFilter.all.matches(status))
        }
    }

    func testAbbreviatePath() {
        let home = NSHomeDirectory()
        XCTAssertEqual(abbreviatePath(home), "~")
        XCTAssertEqual(abbreviatePath(home + "/Sites/app"), "~/Sites/app")
        XCTAssertEqual(abbreviatePath("/opt/thing"), "/opt/thing")
        XCTAssertEqual(abbreviatePath(home + "-other/x"), home + "-other/x", "a sibling of home is not inside home")
    }

    func testStateSavedBeforeRenamingExistedStillLoads() throws {
        let old = #"{"statuses":{"abc":"archived"},"tabs":[{"id":"132375AE-B2C1-41F8-820B-9FB8839E954E","sessionId":"abc","cwd":"/tmp"}],"selectedTab":"132375AE-B2C1-41F8-820B-9FB8839E954E"}"#
        let state = try JSONDecoder().decode(PersistedState.self, from: Data(old.utf8))
        XCTAssertEqual(state.statuses["abc"], .archived)
        XCTAssertEqual(state.tabs.first?.sessionId, "abc")
        XCTAssertNil(state.names)
    }

    func testStateRoundTripsWithNames() throws {
        var state = PersistedState()
        state.statuses["a"] = .completed
        state.names = ["a": "My name"]
        state.tabs = [TabState(id: UUID(), sessionId: "a", cwd: "/tmp")]
        let back = try JSONDecoder().decode(PersistedState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(back.names?["a"], "My name")
        XCTAssertEqual(back.statuses["a"], .completed)
        XCTAssertEqual(back.tabs.count, 1)
    }

    func testDroppedPathsAreEscapedForTheShell() {
        XCTAssertEqual(DropTerminalView.shellEscape("/tmp/plain-file_1.png"), "/tmp/plain-file_1.png")
        XCTAssertEqual(DropTerminalView.shellEscape("/tmp/Screenshot 2026-12-04 at 10.00.00.png"),
                       #"/tmp/Screenshot\ 2026-12-04\ at\ 10.00.00.png"#)
        XCTAssertEqual(DropTerminalView.shellEscape("/tmp/it's (1) & $x;.png"),
                       #"/tmp/it\'s\ \(1\)\ \&\ \$x\;.png"#)
        XCTAssertEqual(DropTerminalView.shellEscape("/tmp/café.png"), "/tmp/café.png", "non-ASCII is left alone")
    }

    func testReorderMovesAnItemToItsTargetsPlace() {
        XCTAssertEqual(reorder(["a", "b", "c", "d"], moving: "a", to: "c"), ["b", "c", "a", "d"], "dragged right")
        XCTAssertEqual(reorder(["a", "b", "c", "d"], moving: "d", to: "b"), ["a", "d", "b", "c"], "dragged left")
        XCTAssertEqual(reorder(["a", "b"], moving: "a", to: "a"), ["a", "b"])
        XCTAssertEqual(reorder(["a", "b"], moving: "x", to: "a"), ["a", "b"])
    }
}
