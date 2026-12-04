import XCTest
@testable import AICodeDeck

final class SessionScannerTests: XCTestCase {
    func testReadsCwdLatestTitleAndLastPrompt() throws {
        let box = try Sandbox()
        try box.write([
            #"{"type":"mode","mode":"normal","sessionId":"s1"}"#,
            #"{"type":"user","cwd":"/Users/someone/My Project","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"ai-title","aiTitle":"First title","sessionId":"s1"}"#,
            #"{"type":"user","cwd":"/somewhere/else","message":{"role":"user","content":"again"}}"#,
            #"{"type":"ai-title","aiTitle":"Final \"quoted\" title","sessionId":"s1"}"#,
            #"{"type":"last-prompt","lastPrompt":"line one\nline two","leafUuid":"x","sessionId":"s1"}"#,
        ], project: "-Users-someone-My-Project", session: "s1")

        var cache: [String: SessionScanner.CacheEntry] = [:]
        let found = SessionScanner.scan(cache: &cache, projects: box.projects)

        XCTAssertEqual(found.count, 1)
        let s = try XCTUnwrap(found.first)
        XCTAssertEqual(s.id, "s1")
        XCTAssertEqual(s.projectDir, "-Users-someone-My-Project")
        XCTAssertEqual(s.cwd, "/Users/someone/My Project", "the first cwd is the folder the session was started in")
        XCTAssertEqual(s.title, #"Final "quoted" title"#, "the most recent title wins")
        XCTAssertEqual(s.lastPrompt, "line one line two", "newlines are flattened for the sidebar")
        XCTAssertEqual(s.displayTitle, s.title)
    }

    func testTitleFallsBackToPromptThenPlaceholder() throws {
        let box = try Sandbox()
        try box.write([
            #"{"type":"user","cwd":"/tmp/a","message":{}}"#,
            #"{"type":"last-prompt","lastPrompt":"only a prompt","sessionId":"a"}"#,
        ], project: "p", session: "a")
        try box.write([#"{"type":"mode","mode":"normal","sessionId":"b"}"#], project: "p", session: "b")

        var cache: [String: SessionScanner.CacheEntry] = [:]
        let found = SessionScanner.scan(cache: &cache, projects: box.projects)
        let byId = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })

        XCTAssertEqual(byId["a"]?.displayTitle, "only a prompt")
        XCTAssertEqual(byId["b"]?.displayTitle, "Untitled session")
        XCTAssertEqual(byId["b"]?.cwd, "")
    }

    func testIgnoresSubagentTranscriptsAndOtherFiles() throws {
        let box = try Sandbox()
        try box.write([#"{"type":"ai-title","aiTitle":"Main","sessionId":"m"}"#], project: "p", session: "m")
        try box.write([#"{"type":"ai-title","aiTitle":"Sub","sessionId":"x"}"#],
                      project: "p", session: "agent-1", subpath: "m/subagents")
        try "x".write(to: box.projects.appendingPathComponent("p/m.jsonl.wakatime"), atomically: true, encoding: .utf8)

        var cache: [String: SessionScanner.CacheEntry] = [:]
        let found = SessionScanner.scan(cache: &cache, projects: box.projects)
        XCTAssertEqual(found.map(\.id), ["m"])
    }

    func testCacheIsReusedAndPrunedWhenAFileGoes() throws {
        let box = try Sandbox()
        let url = try box.write([#"{"type":"ai-title","aiTitle":"Real","sessionId":"c"}"#], project: "p", session: "c")

        var cache: [String: SessionScanner.CacheEntry] = [:]
        _ = SessionScanner.scan(cache: &cache, projects: box.projects)
        XCTAssertEqual(cache.count, 1)

        // An unchanged file must come from the cache, not be parsed again.
        // Keyed by the path the scanner saw, which can differ from `url.path`
        // because the temporary folder sits behind a symlink.
        let key = try XCTUnwrap(cache.keys.first)
        cache[key]?.info.title = "From cache"
        XCTAssertEqual(SessionScanner.scan(cache: &cache, projects: box.projects).first?.title, "From cache")

        // A changed file is parsed again.
        try box.append(#"{"type":"ai-title","aiTitle":"Renamed by Claude","sessionId":"c"}"# + "\n", to: url)
        XCTAssertEqual(SessionScanner.scan(cache: &cache, projects: box.projects).first?.title, "Renamed by Claude")

        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(SessionScanner.scan(cache: &cache, projects: box.projects).isEmpty)
        XCTAssertTrue(cache.isEmpty)
    }

    func testSessionFileExists() throws {
        let box = try Sandbox()
        try box.write(["{}"], project: "p", session: "here")
        XCTAssertTrue(SessionScanner.sessionFileExists("here", projects: box.projects))
        XCTAssertFalse(SessionScanner.sessionFileExists("missing", projects: box.projects))
    }

    func testLiveSessionsKeepsOnlyRunningProcesses() throws {
        let box = try Sandbox()
        let me = getpid()
        try #"{"pid":\#(me),"sessionId":"alive","status":"busy"}"#
            .write(to: box.live.appendingPathComponent("\(me).json"), atomically: true, encoding: .utf8)
        try #"{"pid":"\#(me)","sessionId":"alive-string-pid","status":"idle"}"#
            .write(to: box.live.appendingPathComponent("string.json"), atomically: true, encoding: .utf8)
        try #"{"pid":2147483000,"sessionId":"dead","status":"busy"}"#
            .write(to: box.live.appendingPathComponent("dead.json"), atomically: true, encoding: .utf8)
        try "not json".write(to: box.live.appendingPathComponent("junk.json"), atomically: true, encoding: .utf8)
        try "ignored".write(to: box.live.appendingPathComponent("\(me).key"), atomically: true, encoding: .utf8)

        let live = SessionScanner.liveSessions(in: box.live)
        let byId = Dictionary(uniqueKeysWithValues: live.map { ($0.sessionId, $0) })

        XCTAssertEqual(Set(byId.keys), ["alive", "alive-string-pid"])
        XCTAssertEqual(byId["alive"]?.busy, true)
        XCTAssertEqual(byId["alive-string-pid"]?.busy, false)
        XCTAssertEqual(byId["alive"]?.pid, me)
    }
}
