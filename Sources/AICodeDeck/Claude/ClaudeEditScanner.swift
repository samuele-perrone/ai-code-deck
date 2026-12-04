import Foundation

/// Finds what a Claude Code session changed: files written with the Edit,
/// Write, MultiEdit and NotebookEdit tools, and claude.ai Artifact pages
/// published with the Artifact tool. Edits made through shell commands are
/// not visible in the transcript this way and are not listed.
///
/// Transcripts are append-only, so each file keeps an offset and later passes
/// read only the bytes added since. Only records that name one of those tools,
/// or answer one of their calls, are decoded; everything else is skipped with
/// a byte search. A call counts once its result arrives without an error.
enum ClaudeEditScanner {
    struct FileState: Codable {
        var offset = 0
        /// Calls seen whose result has not arrived yet, by tool_use id.
        var pending: [String: Candidate] = [:]
        /// Confirmed items, by location.
        var items: [String: EditedItem] = [:]
    }

    struct Candidate: Codable {
        var kind: EditedItem.Kind
        /// File path, or the artifact URL when the call named one.
        var location: String?
        var title: String
        /// An Artifact type link given on create; it appears in the result
        /// too and must not be taken for the new artifact.
        var typeURL: String?
        var date: Date?
    }

    static let fileTools = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    static let artifactTool = "Artifact"

    private static let toolNeedles = (fileTools + [artifactTool]).map { Array("\"name\":\"\($0)\"".utf8) }
    private static let toolUseNeedle = Array(#""type":"tool_use""#.utf8)
    private static let toolResultNeedle = Array(#""type":"tool_result""#.utf8)

    /// Thread-safe store of per-file state, kept for the life of the app.
    final class Cache: @unchecked Sendable {
        private var files: [String: FileState] = [:]
        private let lock = NSLock()

        func state(for path: String) -> FileState? { lock.withLock { files[path] } }
        func set(_ state: FileState, for path: String) { lock.withLock { files[path] = state } }
    }

    static let shared = Cache()

    /// Items for the session whose transcript is at `transcript`, newest
    /// first. Subagent transcripts in the session's side folder count too.
    static func items(transcript: URL, cwd: String, cache: Cache = shared) -> [EditedItem] {
        var files = [transcript]
        let subagents = transcript.deletingPathExtension().appendingPathComponent("subagents")
        if let extra = try? FileManager.default.contentsOfDirectory(at: subagents, includingPropertiesForKeys: nil) {
            files += extra.filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        }

        var merged: [String: EditedItem] = [:]
        for file in files {
            let state = scan(file, cwd: cwd, cache: cache)
            for (key, item) in state.items {
                if let existing = merged[key] {
                    merged[key] = existing.merging(item)
                } else {
                    merged[key] = item
                }
            }
        }
        let fm = FileManager.default
        return merged.values
            .map { item in
                var item = item
                if item.kind == .file { item.missing = !fm.fileExists(atPath: item.location) }
                return item
            }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    static func scan(_ url: URL, cwd: String, cache: Cache) -> FileState {
        var state = cache.state(for: url.path) ?? FileState()
        // Not URL.resourceValues: a URL caches those, so a reused URL would
        // never see the file grow.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        if size < state.offset { state = FileState() }   // rewritten from scratch
        guard size > state.offset,
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return state }

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let end = raw.count
            var pos = state.offset
            while pos < end {
                guard let newline = memchr(base + pos, 0x0A, end - pos) else { break }
                let length = (base + pos).distance(to: UnsafeRawPointer(newline))
                let start = base + pos
                if length > 40 {
                    if contains(start, length, toolUseNeedle),
                       toolNeedles.contains(where: { contains(start, length, $0) }) {
                        record(line(start, length), into: &state, cwd: cwd)
                    } else if !state.pending.isEmpty, contains(start, length, toolResultNeedle),
                              state.pending.keys.contains(where: { contains(start, length, Array($0.utf8)) }) {
                        record(line(start, length), into: &state, cwd: cwd)
                    }
                }
                pos += length + 1
            }
            state.offset = pos
        }
        cache.set(state, for: url.path)
        return state
    }

    private static func contains(_ start: UnsafeRawPointer, _ length: Int, _ needle: [UInt8]) -> Bool {
        memmem(start, length, needle, needle.count) != nil
    }

    private static func line(_ start: UnsafeRawPointer, _ length: Int) -> Data {
        Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: start), count: length, deallocator: .none)
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func record(_ line: Data, into state: inout FileState, cwd: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let message = obj["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return }
        let date = (obj["timestamp"] as? String).flatMap { isoFractional.date(from: $0) ?? isoPlain.date(from: $0) }

        for block in content {
            switch block["type"] as? String {
            case "tool_use":
                guard let id = block["id"] as? String,
                      let name = block["name"] as? String,
                      let input = block["input"] as? [String: Any],
                      let candidate = candidate(tool: name, input: input, cwd: cwd, date: date) else { continue }
                state.pending[id] = candidate
            case "tool_result":
                guard let id = block["tool_use_id"] as? String,
                      let candidate = state.pending.removeValue(forKey: id) else { continue }
                if block["is_error"] as? Bool == true { continue }
                confirm(candidate, result: resultText(block["content"]), into: &state)
            default:
                continue
            }
        }
    }

    static func candidate(tool: String, input: [String: Any], cwd: String, date: Date?) -> Candidate? {
        if fileTools.contains(tool) {
            guard let raw = (input["file_path"] ?? input["notebook_path"]) as? String, !raw.isEmpty else { return nil }
            let path = raw.hasPrefix("/") ? raw : URL(fileURLWithPath: cwd).appendingPathComponent(raw).path
            let standard = URL(fileURLWithPath: path).standardizedFileURL.path
            return Candidate(kind: .file, location: standard,
                             title: URL(fileURLWithPath: standard).lastPathComponent, date: date)
        }
        guard tool == artifactTool else { return nil }
        // Only publishing changes an artifact; reading, listing, opening and
        // the rest do not.
        let action = input["action"] as? String ?? "publish"
        guard action == "publish" else { return nil }
        var title = (input["title"] as? String) ?? ""
        if title.isEmpty, let file = input["file_path"] as? String {
            title = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        }
        return Candidate(kind: .link,
                         location: (input["url"] as? String).flatMap(artifactURL),
                         title: title,
                         typeURL: (input["type_url"] as? String).flatMap(artifactURL),
                         date: date)
    }

    private static func confirm(_ candidate: Candidate, result: String, into state: inout FileState) {
        var location = candidate.location
        if location == nil {
            // A new artifact: its link is in the result. The type it was made
            // from may be named there too.
            location = artifactURLs(in: result).first { $0 != candidate.typeURL }
        }
        guard let location else { return }
        let item = EditedItem(kind: candidate.kind, location: location,
                              title: candidate.title, date: candidate.date)
        if let existing = state.items[location] {
            state.items[location] = existing.merging(item)
        } else {
            state.items[location] = item
        }
    }

    private static func resultText(_ content: Any?) -> String {
        if let text = content as? String { return text }
        if let parts = content as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    private static let urlPattern = try! NSRegularExpression(
        pattern: #"https://(?:preview\.)?claude\.ai/(?:code/)?artifact/[A-Za-z0-9_-]+"#)

    static func artifactURLs(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return urlPattern.matches(in: text, range: range).compactMap {
            Range($0.range, in: text).map { canonical(String(text[$0])) }
        }
    }

    private static let uuidSuffix = try! NSRegularExpression(
        pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#)

    /// Links may carry a title before the id (`artifact/<title>-<id>`); the id
    /// is a UUID or 22 characters. Drops the title so one artifact is one item.
    private static func canonical(_ url: String) -> String {
        guard let slash = url.lastIndex(of: "/") else { return url }
        let prefix = url[...slash]
        let segment = String(url[url.index(after: slash)...])
        let range = NSRange(segment.startIndex..., in: segment)
        if let match = uuidSuffix.firstMatch(in: segment, range: range),
           let r = Range(match.range, in: segment) {
            return String(prefix) + segment[r]
        }
        if segment.count > 23, segment[segment.index(segment.endIndex, offsetBy: -23)] == "-" {
            return String(prefix) + segment.suffix(22)
        }
        return url
    }

    /// The canonical form of an artifact link, or nil when it is not one.
    /// Only claude.ai links are kept, so the app never opens other URLs taken
    /// from a transcript.
    static func artifactURL(_ raw: String) -> String? {
        artifactURLs(in: raw).first
    }
}
