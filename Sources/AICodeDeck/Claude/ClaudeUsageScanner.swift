import Foundation

struct DayUsage: Codable, Equatable {
    var messages = 0
    var input = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0

    /// Tokens that were actually processed fresh; cache reads are kept apart
    /// because they are far larger and far cheaper.
    var tokens: Int { input + output + cacheWrite }

    mutating func add(_ o: DayUsage) {
        messages += o.messages; input += o.input; output += o.output
        cacheWrite += o.cacheWrite; cacheRead += o.cacheRead
    }

    mutating func subtract(_ o: DayUsage) {
        messages -= o.messages; input -= o.input; output -= o.output
        cacheWrite -= o.cacheWrite; cacheRead -= o.cacheRead
    }
}

struct UsageSummary: Equatable {
    struct Day: Equatable, Identifiable {
        var id: String
        var label: String
        var usage: DayUsage
    }
    var days: [Day] = []   // oldest first, today last

    var today: DayUsage { days.last?.usage ?? DayUsage() }
    var week: DayUsage {
        days.reduce(into: DayUsage()) { $0.add($1.usage) }
    }

    /// Adds up the summaries of several providers, day by day.
    static func merged(_ parts: [UsageSummary]) -> UsageSummary {
        guard var result = parts.first else { return UsageSummary() }
        for part in parts.dropFirst() {
            for day in part.days {
                if let i = result.days.firstIndex(where: { $0.id == day.id }) {
                    result.days[i].usage.add(day.usage)
                } else {
                    result.days.append(day)
                }
            }
        }
        result.days.sort { $0.id < $1.id }
        return result
    }
}

/// Adds up token usage from the assistant replies recorded in the transcripts
/// (including subagent transcripts). Files are append-only, so each pass only
/// reads the bytes added since the last one.
enum UsageScanner {
    struct FileUsage: Codable {
        var offset = 0
        var days: [String: DayUsage] = [:]
        var lastId: String?
        var lastDay: String?
        var last: DayUsage?
    }

    static let windowDays = 7
    private static let needle = Array(#""type":"assistant""#.utf8)

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func scan(
        cache: inout [String: FileUsage],
        projects: URL = AppPaths.projects,
        now: Date = Date()
    ) -> UsageSummary {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Double(windowDays + 1) * 86_400)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]

        if let walker = fm.enumerator(at: projects, includingPropertiesForKeys: keys) {
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true,
                      let mtime = values.contentModificationDate, mtime >= cutoff else { continue }
                let size = values.fileSize ?? 0
                var entry = cache[url.path] ?? FileUsage()
                if size < entry.offset { entry = FileUsage() }
                if size > entry.offset {
                    parse(url, into: &entry)
                    cache[url.path] = entry
                }
            }
        }

        let calendar = Calendar.current
        var wanted: [String] = []
        var labels: [String: String] = [:]
        for back in stride(from: windowDays - 1, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            let key = dayFormatter.string(from: date)
            wanted.append(key)
            labels[key] = back == 0 ? "Today" : date.formatted(.dateTime.weekday(.abbreviated).day())
        }

        // Entries stay after their file is deleted, so deleting a session does
        // not rewrite the day's usage; they go once they fall out of the window.
        let oldest = wanted.first ?? ""
        for (path, entry) in cache where !entry.days.keys.contains(where: { $0 >= oldest }) {
            cache[path] = nil
        }

        var totals: [String: DayUsage] = [:]
        for entry in cache.values {
            for (day, usage) in entry.days { totals[day, default: DayUsage()].add(usage) }
        }
        return UsageSummary(days: wanted.map {
            UsageSummary.Day(id: $0, label: labels[$0] ?? $0, usage: totals[$0] ?? DayUsage())
        })
    }

    private static func parse(_ url: URL, into entry: inout FileUsage) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return }
        var local = entry
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let end = raw.count
            var pos = local.offset
            while pos < end {
                guard let newline = memchr(base + pos, 0x0A, end - pos) else { break }
                let length = (base + pos).distance(to: UnsafeRawPointer(newline))
                if length > 40, memmem(base + pos, length, needle, needle.count) != nil {
                    let line = Data(
                        bytesNoCopy: UnsafeMutableRawPointer(mutating: base + pos),
                        count: length,
                        deallocator: .none
                    )
                    record(line, into: &local)
                }
                pos += length + 1
            }
            local.offset = pos
        }
        entry = local
    }

    private static func record(_ line: Data, into entry: inout FileUsage) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              obj["type"] as? String == "assistant",
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let stamp = obj["timestamp"] as? String,
              let date = isoFractional.date(from: stamp) ?? isoPlain.date(from: stamp) else { return }
        if message["model"] as? String == "<synthetic>" { return }

        func n(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        let item = DayUsage(
            messages: 1,
            input: n("input_tokens"),
            output: n("output_tokens"),
            cacheWrite: n("cache_creation_input_tokens"),
            cacheRead: n("cache_read_input_tokens")
        )
        let day = dayFormatter.string(from: date)
        let id = message["id"] as? String

        // One reply is written as several records with the same message id;
        // keep only the latest so it is counted once.
        if let id, id == entry.lastId, let previous = entry.last, let previousDay = entry.lastDay {
            entry.days[previousDay]?.subtract(previous)
        }
        entry.days[day, default: DayUsage()].add(item)
        entry.lastId = id
        entry.lastDay = day
        entry.last = item
    }
}

func formatTokens(_ n: Int) -> String {
    switch n {
    case 1_000_000_000...: return String(format: "%.1fB", Double(n) / 1e9)
    case 1_000_000...: return String(format: "%.1fM", Double(n) / 1e6)
    case 1_000...: return String(format: "%.0fk", Double(n) / 1e3)
    default: return "\(n)"
    }
}
