import XCTest
@testable import AICodeDeck

final class LinkScannerTests: XCTestCase {
    private let now = Date()
    private let made = "https://claude.ai/artifact/MadeMadeMadeMadeMadeMa"
    private let type = "https://claude.ai/artifact/TypeTypeTypeTypeTypeTy"

    private func toolUse(_ id: String, _ input: String) -> String {
        #"{"type":"assistant","timestamp":"\#(isoStamp(now))","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Artifact","input":\#(input)}]}}"#
    }

    private func toolResult(_ id: String, _ text: String, error: Bool = false, at date: Date? = nil) -> String {
        #"{"type":"user","timestamp":"\#(isoStamp(date ?? now))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error),"content":"\#(text)"}]}}"#
    }

    private func userText(_ text: String, at date: Date) -> String {
        #"{"type":"user","timestamp":"\#(isoStamp(date))","message":{"role":"user","content":"\#(text)"}}"#
    }

    func testListsPublishedAndMentionedLinksButNotTypes() throws {
        let box = try Sandbox()
        let url = try box.write([
            toolResult("q", "Start from the Docs type. type_url: \(type)", at: now.addingTimeInterval(-300)),
            toolUse("a1", #"{"type_url":"\#(type)","title":"Launch posts"}"#),
            toolResult("a1", "Created a new Artifact at \(made) from the Artifact type \(type)."),
            userText("have a look at https://claude.ai/code/artifact/Q3-plan-0b7cfa4e-1d2c-4e5f-8a9b-0c1d2e3f4a5b please",
                     at: now.addingTimeInterval(60)),
            userText("and https://evil.example/artifact/xyz", at: now.addingTimeInterval(61)),
        ], project: "p", session: "s")

        let links = ClaudeLinkScanner.links(transcript: url, cache: .init())
        XCTAssertEqual(links.map(\.url), [
            "https://claude.ai/code/artifact/0b7cfa4e-1d2c-4e5f-8a9b-0c1d2e3f4a5b",
            made,
        ], "most recent first; types and non-claude.ai links left out")
        XCTAssertEqual(links.map(\.title), ["Q3 plan", "Launch posts"],
                       "title from publishing, else from the link itself")
    }

    func testTitleSlugVariantsAreOneLink() throws {
        let box = try Sandbox()
        let url = try box.write([
            userText("\(made)", at: now),
            userText("https://claude.ai/artifact/Some-title-MadeMadeMadeMadeMadeMa", at: now.addingTimeInterval(5)),
        ], project: "p", session: "s")

        let links = ClaudeLinkScanner.links(transcript: url, cache: .init())
        XCTAssertEqual(links.map(\.url), [made])
        XCTAssertEqual(links.first?.title, "Some title")
    }

    func testFailedPublishIsNotListed() throws {
        let box = try Sandbox()
        let url = try box.write([
            toolUse("a1", #"{"url":"\#(made)","title":"Wrong"}"#),
            toolResult("a1", "Conflict at \(made)", error: true),
        ], project: "p", session: "s")

        XCTAssertTrue(ClaudeLinkScanner.links(transcript: url, cache: .init()).isEmpty)
    }

    func testLinksInCodeAndCommandOutputAreIgnored() throws {
        let box = try Sandbox()
        let write = #"{"type":"assistant","timestamp":"\#(isoStamp(now))","message":{"role":"assistant","content":[{"type":"tool_use","id":"w1","name":"Write","input":{"file_path":"/t.swift","content":"let u = \"\#(made)\""}}]}}"#
        let reply = #"{"type":"assistant","timestamp":"\#(isoStamp(now))","message":{"role":"assistant","content":[{"type":"text","text":"Your doc: https://claude.ai/artifact/ReplyReplyReplyReplyRe"}]}}"#
        let url = try box.write([
            write,
            toolResult("w1", "File created"),
            toolResult("b1", "grep output: \(made)"),
            reply,
        ], project: "p", session: "s")

        let links = ClaudeLinkScanner.links(transcript: url, cache: .init())
        XCTAssertEqual(links.map(\.url), ["https://claude.ai/artifact/ReplyReplyReplyReplyRe"])
        XCTAssertEqual(links.first?.displayTitle, "Artifact", "no title known")
    }

    func testReadsOnlyWhatWasAppended() throws {
        let box = try Sandbox()
        let url = try box.write([toolUse("a1", #"{"file_path":"/tmp/report.html"}"#)], project: "p", session: "s")
        let cache = ClaudeLinkScanner.Cache()

        XCTAssertTrue(ClaudeLinkScanner.links(transcript: url, cache: cache).isEmpty)
        try box.append(toolResult("a1", "Published \(made)"), to: url)
        XCTAssertTrue(ClaudeLinkScanner.links(transcript: url, cache: cache).isEmpty, "a line without its newline waits")
        try box.append("\n", to: url)
        let links = ClaudeLinkScanner.links(transcript: url, cache: cache)
        XCTAssertEqual(links.map(\.url), [made])
        XCTAssertEqual(links.first?.title, "report", "falls back to the published page's file name")
    }

    func testIncludesSubagentTranscripts() throws {
        let box = try Sandbox()
        let url = try box.write([userText("nothing here", at: now)], project: "p", session: "main")
        try box.write([userText(made, at: now)], project: "p", session: "agent-1", subpath: "main/subagents")

        XCTAssertEqual(ClaudeLinkScanner.links(transcript: url, cache: .init()).map(\.url), [made])
    }

    func testOnlyHttpsClaudeLinksAreAccepted() {
        XCTAssertNil(ClaudeLinkScanner.artifactURL("https://evil.example/artifact/abc"))
        XCTAssertNil(ClaudeLinkScanner.artifactURL("http://claude.ai/artifact/abc"))
        XCTAssertNotNil(ClaudeLinkScanner.artifactURL("https://preview.claude.ai/artifact/abc"))
    }
}
