import XCTest
@testable import AICodeDeck

final class ProviderTests: XCTestCase {
    func testClaudeKeysAreTheBareSessionId() {
        // Statuses and names saved before other tools existed are stored under
        // the bare id, so this must not change.
        XCTAssertEqual(sessionKey(provider: "claude", sessionId: "abc"), "abc")
        XCTAssertEqual(ClaudeProvider().key(for: "abc"), "abc")
        XCTAssertEqual(sessionKey(provider: "other", sessionId: "abc"), "other:abc")
    }

    func testClaudeCommands() {
        let claude = ClaudeProvider()
        XCTAssertEqual(claude.command(sessionId: "abc", resume: true), "claude --resume abc")
        XCTAssertEqual(claude.command(sessionId: "abc", resume: false), "claude --session-id abc")
        let fresh = claude.newSessionID()
        XCTAssertNotNil(UUID(uuidString: fresh))
        XCTAssertEqual(fresh, fresh.lowercased())
        XCTAssertNotEqual(fresh, claude.newSessionID())
    }

    func testUnknownOrMissingProviderFallsBackToClaude() throws {
        XCTAssertEqual(Providers.named(nil).id, "claude")
        XCTAssertEqual(Providers.named("claude").id, "claude")
        XCTAssertEqual(Providers.named("not-installed").id, "claude")

        let old = #"{"id":"132375AE-B2C1-41F8-820B-9FB8839E954E","sessionId":"abc","cwd":"/tmp"}"#
        let tab = try JSONDecoder().decode(TabState.self, from: Data(old.utf8))
        XCTAssertNil(tab.provider)
        XCTAssertEqual(Providers.named(tab.provider).id, "claude")
    }

    func testProviderIdsAreUnique() {
        let ids = Providers.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(ids.contains { $0.contains(":") }, "':' separates provider and session in keys")
    }

    func testClaudeSidecars() {
        let s = SessionInfo(id: "abc", provider: "claude", sessionId: "abc", path: "/x/p/abc.jsonl",
                            projectDir: "p", cwd: "/x", title: "", lastPrompt: "", modified: Date(), size: 1)
        XCTAssertEqual(ClaudeProvider().sidecars(for: s).map(\.path), ["/x/p/abc", "/x/p/abc.jsonl.wakatime"])
    }

    func testMergedUsageAddsDayByDay() {
        func summary(_ a: Int, _ b: Int) -> UsageSummary {
            UsageSummary(days: [
                .init(id: "2026-01-01", label: "Thu 1", usage: DayUsage(messages: a, input: a, output: 0, cacheWrite: 0, cacheRead: 0)),
                .init(id: "2026-01-02", label: "Today", usage: DayUsage(messages: b, input: b, output: 0, cacheWrite: 0, cacheRead: 0)),
            ])
        }
        let merged = UsageSummary.merged([summary(1, 2), summary(10, 20)])
        XCTAssertEqual(merged.days.map(\.usage.messages), [11, 22])
        XCTAssertEqual(merged.today.input, 22)
        XCTAssertEqual(UsageSummary.merged([]), UsageSummary())
        XCTAssertEqual(UsageSummary.merged([summary(1, 2)]), summary(1, 2))
    }
}
