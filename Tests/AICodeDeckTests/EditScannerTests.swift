import XCTest
@testable import AICodeDeck

final class EditScannerTests: XCTestCase {
    private let now = Date()

    /// An assistant record calling one tool, in the shape Claude Code writes.
    private func toolUse(_ id: String, _ name: String, _ input: String, at date: Date? = nil) -> String {
        #"{"type":"assistant","timestamp":"\#(isoStamp(date ?? now))","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }

    /// The user record carrying that tool's result.
    private func toolResult(_ id: String, _ text: String = "ok", error: Bool = false) -> String {
        #"{"type":"user","timestamp":"\#(isoStamp(now))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error),"content":"\#(text)"}]}}"#
    }

    private func scan(_ url: URL, cwd: String = "/work", cache: ClaudeEditScanner.Cache) -> [EditedItem] {
        ClaudeEditScanner.items(transcript: url, cwd: cwd, cache: cache)
    }

    func testListsEditedFilesOnceTheirCallSucceeds() throws {
        let box = try Sandbox()
        let url = try box.write([
            toolUse("t1", "Edit", #"{"file_path":"/work/a.swift","old_string":"x","new_string":"y"}"#),
            toolResult("t1"),
            toolUse("t2", "Write", #"{"file_path":"notes/b.md","content":"hi"}"#),
            toolResult("t2"),
            toolUse("t3", "Edit", #"{"file_path":"/work/failed.swift"}"#),
            toolResult("t3", "String not found", error: true),
            toolUse("t4", "Read", #"{"file_path":"/work/read-only.swift"}"#),
            toolResult("t4"),
            toolUse("t5", "Edit", #"{"file_path":"/work/still-running.swift"}"#),
        ], project: "p", session: "s")

        let items = scan(url, cache: .init())
        XCTAssertEqual(Set(items.map(\.location)), ["/work/a.swift", "/work/notes/b.md"],
                       "relative paths resolve against the session folder; failed, read-only and unanswered calls are left out")
        XCTAssertTrue(items.allSatisfy { $0.kind == .file && $0.missing })
    }

    func testSameFileEditedTwiceIsOneItemWithTheLatestDate() throws {
        let box = try Sandbox()
        let earlier = now.addingTimeInterval(-600)
        let url = try box.write([
            toolUse("t1", "Edit", #"{"file_path":"/work/a.swift"}"#, at: earlier),
            toolResult("t1"),
            toolUse("t2", "Edit", #"{"file_path":"/work/other.swift"}"#, at: earlier.addingTimeInterval(60)),
            toolResult("t2"),
            toolUse("t3", "Edit", #"{"file_path":"/work/./a.swift"}"#),
            toolResult("t3"),
        ], project: "p", session: "s")

        let items = scan(url, cache: .init())
        XCTAssertEqual(items.map(\.location), ["/work/a.swift", "/work/other.swift"], "newest first")
        XCTAssertEqual(items[0].date?.timeIntervalSince1970 ?? 0, now.timeIntervalSince1970, accuracy: 0.01)
    }

    func testPublishedArtifactsUseTheirOwnLinkNotTheType() throws {
        let box = try Sandbox()
        let type = "https://claude.ai/artifact/TypeTypeTypeTypeTypeTy"
        let made = "https://claude.ai/artifact/MadeMadeMadeMadeMadeMa"
        let url = try box.write([
            toolUse("a1", "Artifact", #"{"type_url":"\#(type)","title":"Launch posts"}"#),
            toolResult("a1", "Created a new Artifact at \(made) from the Artifact type \(type)."),
            // Republishing with a title slug in the link is the same artifact.
            toolUse("a2", "Artifact", #"{"url":"https://claude.ai/artifact/Launch-posts-MadeMadeMadeMadeMadeMa","file_path":"/tmp/x.html"}"#),
            toolResult("a2", "Published."),
            toolUse("a3", "Artifact", #"{"action":"read","url":"https://claude.ai/artifact/OtherOtherOtherOtherOt"}"#),
            toolResult("a3", "<html>"),
            toolUse("a4", "Artifact", #"{"file_path":"/tmp/report.html"}"#),
            toolResult("a4", "Published https://claude.ai/code/artifact/0b7cfa4e-1d2c-4e5f-8a9b-0c1d2e3f4a5b"),
        ], project: "p", session: "s")

        let items = scan(url, cache: .init())
        XCTAssertEqual(Set(items.map(\.location)), [made, "https://claude.ai/code/artifact/0b7cfa4e-1d2c-4e5f-8a9b-0c1d2e3f4a5b"],
                       "reading an artifact is not editing it")
        XCTAssertEqual(items.first { $0.location == made }?.title, "Launch posts", "keeps the first title")
        XCTAssertEqual(items.first { $0.location != made }?.title, "report", "falls back to the page's file name")
    }

    func testOnlyNonClaudeLinksAreIgnored() {
        XCTAssertNil(ClaudeEditScanner.artifactURL("https://evil.example/artifact/abc"))
        XCTAssertNil(ClaudeEditScanner.artifactURL("http://claude.ai/artifact/abc"))
        XCTAssertNotNil(ClaudeEditScanner.artifactURL("https://preview.claude.ai/artifact/abc"))
    }

    func testReadsOnlyWhatWasAppendedAndKeepsPendingCalls() throws {
        let box = try Sandbox()
        let url = try box.write([
            toolUse("t1", "Edit", #"{"file_path":"/work/a.swift"}"#),
        ], project: "p", session: "s")
        let cache = ClaudeEditScanner.Cache()

        XCTAssertTrue(scan(url, cache: cache).isEmpty, "no result yet")
        try box.append(toolResult("t1") + "\n" + toolUse("t2", "Write", #"{"file_path":"/work/b.swift"}"#), to: url)
        XCTAssertEqual(scan(url, cache: cache).map(\.location), ["/work/a.swift"],
                       "the result arrives in a later pass; a line without its newline waits")
        try box.append("\n" + toolResult("t2") + "\n", to: url)
        XCTAssertEqual(Set(scan(url, cache: cache).map(\.location)), ["/work/a.swift", "/work/b.swift"])
    }

    func testIncludesSubagentTranscriptsAndMarksExistingFiles() throws {
        let box = try Sandbox()
        let real = box.root.appendingPathComponent("real.txt")
        try "x".write(to: real, atomically: true, encoding: .utf8)
        let url = try box.write([
            toolUse("t1", "Write", #"{"file_path":"\#(real.path)"}"#), toolResult("t1"),
        ], project: "p", session: "main")
        try box.write([
            toolUse("t9", "NotebookEdit", #"{"notebook_path":"/work/n.ipynb"}"#), toolResult("t9"),
        ], project: "p", session: "agent-1", subpath: "main/subagents")

        let items = scan(url, cache: .init())
        XCTAssertEqual(Set(items.map(\.location)), [real.standardizedFileURL.path, "/work/n.ipynb"])
        XCTAssertEqual(items.first { $0.location == "/work/n.ipynb" }?.missing, true)
        XCTAssertEqual(items.first { $0.location != "/work/n.ipynb" }?.missing, false)
    }

    func testScriptsAreRevealedRatherThanRun() throws {
        let box = try Sandbox()
        let script = box.root.appendingPathComponent("deploy.command")
        try "echo hi".write(to: script, atomically: true, encoding: .utf8)
        let executable = box.root.appendingPathComponent("run")
        try "#!/bin/sh".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        XCTAssertTrue(AppModel.runsWhenOpened(script))
        XCTAssertTrue(AppModel.runsWhenOpened(executable))
    }
}
