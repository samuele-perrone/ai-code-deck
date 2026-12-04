import Foundation
import XCTest

/// A throwaway copy of the layout Claude Code uses under ~/.claude, so the
/// tests never touch real sessions.
final class Sandbox {
    let root: URL
    var projects: URL { root.appendingPathComponent("projects") }
    var live: URL { root.appendingPathComponent("sessions") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aicodedeck-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func write(_ lines: [String], project: String, session: String, subpath: String? = nil) throws -> URL {
        var dir = projects.appendingPathComponent(project)
        if let subpath { dir = dir.appendingPathComponent(subpath) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(session + ".jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}

func isoStamp(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: date)
}

/// One assistant record in the shape Claude Code writes.
func assistantLine(id: String, at date: Date, input: Int, output: Int,
                   cacheWrite: Int = 0, cacheRead: Int = 0, model: String = "claude-test") -> String {
    #"{"parentUuid":"p","type":"assistant","timestamp":"\#(isoStamp(date))","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[],"usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_creation_input_tokens":\#(cacheWrite),"cache_read_input_tokens":\#(cacheRead)}}}"#
}
