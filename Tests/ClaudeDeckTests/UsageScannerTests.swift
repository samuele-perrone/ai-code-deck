import XCTest
@testable import ClaudeDeck

final class UsageScannerTests: XCTestCase {
    private let now = Date()

    func testCountsEachReplyOnceUsingItsLatestRecord() throws {
        let box = try Sandbox()
        try box.write([
            #"{"type":"user","cwd":"/tmp","message":{}}"#,
            // One reply written as three records: only the last should count.
            assistantLine(id: "msg_1", at: now, input: 10, output: 1),
            assistantLine(id: "msg_1", at: now, input: 10, output: 5),
            assistantLine(id: "msg_1", at: now, input: 10, output: 20, cacheWrite: 100, cacheRead: 1000),
            assistantLine(id: "msg_2", at: now, input: 3, output: 7),
            assistantLine(id: "synthetic", at: now, input: 999, output: 999, model: "<synthetic>"),
        ], project: "p", session: "s")

        var cache: [String: UsageScanner.FileUsage] = [:]
        let today = UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today

        XCTAssertEqual(today.messages, 2)
        XCTAssertEqual(today.input, 13)
        XCTAssertEqual(today.output, 27)
        XCTAssertEqual(today.cacheWrite, 100)
        XCTAssertEqual(today.cacheRead, 1000)
        XCTAssertEqual(today.tokens, 140, "cache reads are not part of the headline number")
    }

    func testIncludesSubagentTranscripts() throws {
        let box = try Sandbox()
        try box.write([assistantLine(id: "a", at: now, input: 1, output: 1)], project: "p", session: "main")
        try box.write([assistantLine(id: "b", at: now, input: 1, output: 1)],
                      project: "p", session: "agent-1", subpath: "main/subagents")

        var cache: [String: UsageScanner.FileUsage] = [:]
        XCTAssertEqual(UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today.messages, 2)
    }

    func testOnlyReadsWhatWasAppendedAndWaitsForACompleteLine() throws {
        let box = try Sandbox()
        let url = try box.write([assistantLine(id: "a", at: now, input: 5, output: 5)], project: "p", session: "s")

        var cache: [String: UsageScanner.FileUsage] = [:]
        XCTAssertEqual(UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today.messages, 1)
        let key = try XCTUnwrap(cache.keys.first)
        let firstOffset = try XCTUnwrap(cache[key]?.offset)

        // Scanning again must not count the same record twice.
        XCTAssertEqual(UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today.messages, 1)

        // A record still being written (no newline yet) is left for the next pass.
        let next = assistantLine(id: "b", at: now, input: 2, output: 2)
        try box.append(next, to: url)
        XCTAssertEqual(UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today.messages, 1)
        XCTAssertEqual(cache[key]?.offset, firstOffset)

        try box.append("\n", to: url)
        let today = UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today
        XCTAssertEqual(today.messages, 2)
        XCTAssertEqual(today.tokens, 14)
    }

    func testAReplyContinuedAcrossPassesIsStillCountedOnce() throws {
        let box = try Sandbox()
        let url = try box.write([assistantLine(id: "m", at: now, input: 4, output: 1)], project: "p", session: "s")
        var cache: [String: UsageScanner.FileUsage] = [:]
        _ = UsageScanner.scan(cache: &cache, projects: box.projects, now: now)

        try box.append(assistantLine(id: "m", at: now, input: 4, output: 9) + "\n", to: url)
        let today = UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today
        XCTAssertEqual(today.messages, 1)
        XCTAssertEqual(today.output, 9)
    }

    func testSevenDayWindowAndDayBuckets() throws {
        let box = try Sandbox()
        let calendar = Calendar.current
        let noon = try XCTUnwrap(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now))
        let twoDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: noon))
        let tenDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -10, to: noon))
        try box.write([
            assistantLine(id: "old", at: tenDaysAgo, input: 500, output: 500),
            assistantLine(id: "mid", at: twoDaysAgo, input: 10, output: 10),
            assistantLine(id: "new", at: noon, input: 1, output: 1),
        ], project: "p", session: "s")

        var cache: [String: UsageScanner.FileUsage] = [:]
        let summary = UsageScanner.scan(cache: &cache, projects: box.projects, now: noon)

        XCTAssertEqual(summary.days.count, 7)
        XCTAssertEqual(summary.days.last?.label, "Today")
        XCTAssertEqual(summary.today.tokens, 2)
        XCTAssertEqual(summary.days[4].usage.tokens, 20, "two days ago is the fifth of seven bars")
        XCTAssertEqual(summary.week.messages, 2, "the ten-day-old reply is outside the window")
        XCTAssertEqual(summary.week.tokens, 22)
    }

    func testUsageSurvivesDeletingTheTranscript() throws {
        let box = try Sandbox()
        let url = try box.write([assistantLine(id: "a", at: now, input: 5, output: 5)], project: "p", session: "s")
        var cache: [String: UsageScanner.FileUsage] = [:]
        _ = UsageScanner.scan(cache: &cache, projects: box.projects, now: now)

        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(UsageScanner.scan(cache: &cache, projects: box.projects, now: now).today.messages, 1,
                       "deleting a session must not rewrite the day's usage")
    }

    func testFormatTokens() {
        XCTAssertEqual(formatTokens(0), "0")
        XCTAssertEqual(formatTokens(999), "999")
        XCTAssertEqual(formatTokens(1_500), "2k")
        XCTAssertEqual(formatTokens(12_345), "12k")
        XCTAssertEqual(formatTokens(1_250_000), "1.2M")
        XCTAssertEqual(formatTokens(3_400_000_000), "3.4B")
    }
}
