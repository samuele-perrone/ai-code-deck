import Foundation

/// Reads Claude Code's on-disk session store. The .jsonl layout is not a
/// documented API, so everything here is defensive: a file that cannot be
/// parsed still shows up, just without a title.
enum SessionScanner {
    struct CacheEntry: Codable {
        var mtime: Double
        var size: Int64
        var info: SessionInfo
    }

    private static let titleKey = Data(#""type":"ai-title","aiTitle":""#.utf8)
    private static let promptKey = Data(#""type":"last-prompt","lastPrompt":""#.utf8)
    private static let cwdKey = Data(#""cwd":""#.utf8)

    static func scan(cache: inout [String: CacheEntry], projects: URL = AppPaths.projects) -> [SessionInfo] {
        let fm = FileManager.default
        var result: [SessionInfo] = []
        var seen = Set<String>()
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]

        let projectDirs = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        for dir in projectDirs {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
            for file in files where file.pathExtension == "jsonl" {
                guard let values = try? file.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true else { continue }
                let mtime = values.contentModificationDate ?? .distantPast
                let size = Int64(values.fileSize ?? 0)
                let path = file.path
                seen.insert(path)

                if let hit = cache[path], hit.mtime == mtime.timeIntervalSince1970, hit.size == size {
                    result.append(hit.info)
                    continue
                }
                let info = parse(file: file, projectDir: dir.lastPathComponent, modified: mtime, size: size)
                cache[path] = CacheEntry(mtime: mtime.timeIntervalSince1970, size: size, info: info)
                result.append(info)
            }
        }
        for stale in cache.keys where !seen.contains(stale) { cache[stale] = nil }
        return result.sorted { $0.modified > $1.modified }
    }

    private static func parse(file: URL, projectDir: String, modified: Date, size: Int64) -> SessionInfo {
        var info = SessionInfo(
            id: file.deletingPathExtension().lastPathComponent,
            provider: ClaudeProvider.identifier,
            sessionId: file.deletingPathExtension().lastPathComponent,
            path: file.path,
            projectDir: projectDir,
            cwd: "",
            title: "",
            lastPrompt: "",
            modified: modified,
            size: size
        )
        guard size > 0, let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return info }

        if let r = data.range(of: cwdKey) {
            info.cwd = jsonString(in: data, from: r.upperBound) ?? ""
        }
        if let r = data.range(of: titleKey, options: .backwards) {
            info.title = clean(jsonString(in: data, from: r.upperBound) ?? "")
        }
        if let r = data.range(of: promptKey, options: .backwards) {
            info.lastPrompt = clean(jsonString(in: data, from: r.upperBound) ?? "")
        }
        return info
    }

    private static func clean(_ s: String) -> String {
        let oneLine = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return String(oneLine.trimmingCharacters(in: .whitespaces).prefix(200))
    }

    /// Decodes the JSON string literal whose body starts at `start`.
    private static func jsonString(in data: Data, from start: Data.Index) -> String? {
        let limit = min(data.endIndex, start + 65_536)
        var i = start
        var escaped = false
        while i < limit {
            let byte = data[i]
            if escaped {
                escaped = false
            } else if byte == 0x5c {
                escaped = true
            } else if byte == 0x22 {
                break
            }
            i += 1
        }
        guard i < limit else { return nil }
        var literal = Data([0x22])
        literal.append(data.subdata(in: start..<i))
        literal.append(0x22)
        return (try? JSONSerialization.jsonObject(with: literal, options: .fragmentsAllowed)) as? String
    }

    static func sessionFileExists(_ sessionId: String, projects: URL = AppPaths.projects) -> Bool {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return dirs.contains { fm.fileExists(atPath: $0.appendingPathComponent(sessionId + ".jsonl").path) }
    }

    /// Claude Code writes ~/.claude/sessions/<pid>.json for each running
    /// process. It tells us which session a process is on right now.
    static func liveSessions(in directory: URL = AppPaths.liveSessions) -> [LiveSession] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var result: [LiveSession] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sessionId = obj["sessionId"] as? String else { continue }
            let pid: Int32
            if let n = obj["pid"] as? NSNumber {
                pid = n.int32Value
            } else if let s = obj["pid"] as? String, let n = Int32(s) {
                pid = n
            } else {
                continue
            }
            guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { continue }
            result.append(LiveSession(pid: pid, sessionId: sessionId, busy: (obj["status"] as? String) == "busy"))
        }
        return result
    }
}
