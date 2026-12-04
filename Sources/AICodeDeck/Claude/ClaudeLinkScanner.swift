import Foundation

/// Finds the claude.ai Artifact and Doc links a Claude Code session refers to:
/// links in what the user typed, in Claude's replies, and pages the Artifact
/// tool published. Links that only pass through code written to files or the
/// output of commands are not counted, and neither are links to Artifact
/// *types* (the templates new artifacts are made from).
///
/// Transcripts are append-only, so each file keeps an offset and later passes
/// read only the bytes added since. Lines are found with byte searches; only
/// lines that mention claude.ai or call the Artifact tool are looked at.
enum ClaudeLinkScanner {
    struct FileState: Codable {
        var offset = 0
        var links: [String: Seen] = [:]
        /// Links that were used as an Artifact type somewhere in the file.
        var typeURLs: Set<String> = []
        /// Titles given when publishing, by link.
        var titles: [String: String] = [:]
        /// Titles carried in a link itself (`artifact/<title>-<id>`).
        var slugTitles: [String: String] = [:]
        /// Artifact publish calls whose result has not arrived yet, by tool_use id.
        var pending: [String: Publish] = [:]
        var counter = 0
    }

    struct Seen: Codable {
        /// Order of the latest mention, for newest-first sorting.
        var order: Int
        var date: Date?
    }

    struct Publish: Codable {
        var title: String
        var url: String?
        var typeURL: String?
    }

    private static let hostNeedle = Array("claude.ai/".utf8)
    private static let artifactNeedle = Array(#""name":"Artifact""#.utf8)
    private static let toolResultNeedle = Array(#""type":"tool_result""#.utf8)

    /// Thread-safe store of per-file state, kept for the life of the app.
    final class Cache: @unchecked Sendable {
        private var files: [String: FileState] = [:]
        private let lock = NSLock()

        func state(for path: String) -> FileState? { lock.withLock { files[path] } }
        func set(_ state: FileState, for path: String) { lock.withLock { files[path] = state } }
    }

    static let shared = Cache()

    /// Links for the session whose transcript is at `transcript`, most
    /// recently mentioned first. Subagent transcripts count too.
    static func links(transcript: URL, cache: Cache = shared) -> [SessionLink] {
        var files = [transcript]
        let subagents = transcript.deletingPathExtension().appendingPathComponent("subagents")
        if let extra = try? FileManager.default.contentsOfDirectory(at: subagents, includingPropertiesForKeys: nil) {
            files += extra.filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        }

        var types = Set<String>()
        var titles: [String: String] = [:]
        var slugs: [String: String] = [:]
        var seen: [String: (rank: (Int, Int), date: Date?)] = [:]
        for (index, file) in files.enumerated() {
            let state = scan(file, cache: cache)
            types.formUnion(state.typeURLs)
            titles.merge(state.titles) { first, _ in first }
            slugs.merge(state.slugTitles) { first, _ in first }
            for (url, s) in state.links {
                // The main transcript ranks above subagents' for the same order.
                let rank = (s.date.map { Int($0.timeIntervalSince1970) } ?? 0, index == 0 ? s.order : s.order - 1_000_000)
                if let old = seen[url], old.rank >= rank { continue }
                seen[url] = (rank, s.date)
            }
        }
        return seen
            .filter { !types.contains($0.key) }
            .sorted { $0.value.rank > $1.value.rank }
            .map { SessionLink(url: $0.key, title: titles[$0.key] ?? slugs[$0.key] ?? "", date: $0.value.date) }
    }

    static func scan(_ url: URL, cache: Cache) -> FileState {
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
                let mentions = contains(start, length, hostNeedle)
                let publishes = contains(start, length, artifactNeedle)
                let answers = !state.pending.isEmpty && contains(start, length, toolResultNeedle)
                if mentions || publishes || answers {
                    let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: start), count: length, deallocator: .none)
                    record(line, mentions: mentions, into: &state)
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

    // MARK: Links

    private static let urlPattern = try! NSRegularExpression(
        pattern: #"https://(?:preview\.)?claude\.ai/(?:code/)?artifact/[A-Za-z0-9_-]+"#)
    /// Words that mark the link after them as an Artifact type.
    private static let typeMarker = try! NSRegularExpression(
        pattern: #"(?i)(type_url|artifact type|type =)[^A-Za-z0-9]{0,8}$"#)
    private static let stampKey = Data(#""timestamp":""#.utf8)

    private static func record(_ line: Data, mentions: Bool, into state: inout FileState) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let message = obj["message"] as? [String: Any] else { return }
        let date = timestamp(in: line)
        if mentions { noteTypes(in: String(decoding: line, as: UTF8.self), into: &state) }

        var texts: [String] = []
        let role = obj["type"] as? String
        if role == "user", let text = message["content"] as? String { texts.append(text) }
        for block in message["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text" where role == "user" || role == "assistant":
                if let text = block["text"] as? String { texts.append(text) }
            case "tool_use", "tool_result":
                if let url = trackPublishing(block, into: &state) { texts.append(url) }
            default:
                continue
            }
        }
        for text in texts where text.contains("claude.ai/") {
            add(text, date: date, into: &state)
        }
    }

    /// Remembers links that are marked as Artifact types anywhere in the line,
    /// tool output included, so they can be left out wherever else they appear.
    private static func noteTypes(in text: String, into state: inout FileState) {
        let ns = text as NSString
        for match in urlPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let lead = max(0, match.range.location - 24)
            let before = ns.substring(with: NSRange(location: lead, length: match.range.location - lead))
            if typeMarker.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) != nil {
                state.typeURLs.insert(canonical(ns.substring(with: match.range)))
            }
        }
    }

    private static func add(_ text: String, date: Date?, into state: inout FileState) {
        let ns = text as NSString
        for match in urlPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: match.range)
            let url = canonical(raw)
            if state.slugTitles[url] == nil, let slug = slugTitle(raw) { state.slugTitles[url] = slug }
            state.counter += 1
            state.links[url] = Seen(order: state.counter, date: date ?? state.links[url]?.date)
        }
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    private static func timestamp(in line: Data) -> Date? {
        guard let r = line.range(of: stampKey) else { return nil }
        let rest = line[r.upperBound...].prefix(40)
        guard let close = rest.firstIndex(of: 0x22) else { return nil }
        let stamp = String(decoding: rest[..<close], as: UTF8.self)
        return isoFractional.date(from: stamp) ?? isoPlain.date(from: stamp)
    }

    // MARK: Titles from publishing

    /// Follows Artifact publish calls to their results. Returns the link of
    /// a page whose publishing just succeeded.
    private static func trackPublishing(_ block: [String: Any], into state: inout FileState) -> String? {
        switch block["type"] as? String {
        case "tool_use":
            guard block["name"] as? String == "Artifact",
                  let id = block["id"] as? String,
                  let input = block["input"] as? [String: Any],
                  (input["action"] as? String ?? "publish") == "publish" else { return nil }
            var title = input["title"] as? String ?? ""
            if title.isEmpty, let file = input["file_path"] as? String {
                title = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
            }
            state.pending[id] = Publish(title: title,
                                        url: (input["url"] as? String).flatMap(artifactURL),
                                        typeURL: (input["type_url"] as? String).flatMap(artifactURL))
            return nil
        case "tool_result":
            guard let id = block["tool_use_id"] as? String,
                  let publish = state.pending.removeValue(forKey: id),
                  block["is_error"] as? Bool != true else { return nil }
            let result = resultText(block["content"])
            // A new artifact's link is in the result, next to the type it was made from.
            guard let url = publish.url ?? artifactURLs(in: result).first(where: { $0 != publish.typeURL })
            else { return nil }
            if state.titles[url] == nil, !publish.title.isEmpty { state.titles[url] = publish.title }
            return url
        default:
            return nil
        }
    }

    private static func resultText(_ content: Any?) -> String {
        if let text = content as? String { return text }
        if let parts = content as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    // MARK: URL helpers

    static func artifactURLs(in text: String) -> [String] {
        let ns = text as NSString
        return urlPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { canonical(ns.substring(with: $0.range)) }
    }

    /// The canonical form of an artifact link, or nil when it is not one.
    /// Only https claude.ai links qualify, so the app never opens other URLs
    /// taken from a transcript.
    static func artifactURL(_ raw: String) -> String? { artifactURLs(in: raw).first }

    private static let uuidSuffix = try! NSRegularExpression(
        pattern: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#)

    /// Splits the last path segment into an optional title slug and the id
    /// (a UUID, or 22 characters).
    private static func split(_ url: String) -> (prefix: String, slug: String?, id: String) {
        guard let slash = url.lastIndex(of: "/") else { return ("", nil, url) }
        let prefix = String(url[...slash])
        let segment = String(url[url.index(after: slash)...])
        let ns = segment as NSString
        if let m = uuidSuffix.firstMatch(in: segment, range: NSRange(location: 0, length: ns.length)) {
            let slug = m.range.location > 1 ? ns.substring(to: m.range.location - 1) : nil
            return (prefix, slug, ns.substring(with: m.range))
        }
        if segment.count > 23, segment[segment.index(segment.endIndex, offsetBy: -23)] == "-" {
            return (prefix, String(segment.dropLast(23)), String(segment.suffix(22)))
        }
        return (prefix, nil, segment)
    }

    /// Drops the title from a link so one artifact is one item.
    static func canonical(_ url: String) -> String {
        let parts = split(url)
        return parts.prefix + parts.id
    }

    /// The title carried in a link (`artifact/Launch-posts-<id>`), if any.
    static func slugTitle(_ url: String) -> String? {
        guard let slug = split(url).slug, !slug.isEmpty else { return nil }
        return slug.replacingOccurrences(of: "-", with: " ")
    }
}
