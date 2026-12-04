import AppKit
import Combine

@MainActor
final class AppModel: ObservableObject {
    @Published var sessions: [SessionInfo] = []
    @Published var statuses: [String: SessionStatus] = [:]
    @Published var names: [String: String] = [:]
    @Published var openOnTop: Bool = (UserDefaults.standard.object(forKey: "openOnTop") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(openOnTop, forKey: "openOnTop") }
    }
    @Published var renaming: SessionInfo?
    @Published var renameText = ""
    @Published var tabs: [TerminalTab] = []
    @Published var selectedTabID: UUID? {
        didSet { if selectedTabID != oldValue { refreshEdited() } }
    }
    @Published var liveElsewhere: Set<String> = []
    @Published var usage = UsageSummary()
    /// What the selected tab's session changed, newest first.
    @Published var editedItems: [EditedItem] = []
    @Published var editedExpanded: Bool = (UserDefaults.standard.object(forKey: "editedExpanded") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(editedExpanded, forKey: "editedExpanded") }
    }

    @Published var filter: SessionFilter = .active
    @Published var search = ""
    @Published var selection: Set<String> = []

    @Published var pendingDelete: [SessionInfo] = []
    @Published var pendingLiveOpen: SessionInfo?
    @Published var notice: String?

    // Both caches are kept per provider id.
    private var scanCache: [String: [String: SessionScanner.CacheEntry]] = [:]
    private var scanning = false
    private var usageCache: [String: [String: UsageScanner.FileUsage]] = [:]
    private var usageScanning = false
    private var editScanning = false
    private var editRescan = false
    private var timer: Timer?
    private var tick = 0

    init() {
        if let data = try? Data(contentsOf: AppPaths.scanCache),
           let cache = try? JSONDecoder().decode([String: [String: SessionScanner.CacheEntry]].self, from: data) {
            scanCache = cache
            sessions = cache.values.flatMap { $0.values.map(\.info) }.sorted { $0.modified > $1.modified }
        }
        if let data = try? Data(contentsOf: AppPaths.state),
           let state = try? JSONDecoder().decode(PersistedState.self, from: data) {
            statuses = state.statuses
            names = state.names ?? [:]
            tabs = state.tabs.map { TerminalTab(state: $0, model: self) }
            selectedTabID = state.selectedTab.flatMap { id in tabs.contains { $0.id == id } ? id : nil } ?? tabs.first?.id
        }
        if let data = try? Data(contentsOf: AppPaths.usageCache),
           let cache = try? JSONDecoder().decode([String: [String: UsageScanner.FileUsage]].self, from: data) {
            usageCache = cache
        }
        refreshSessions()
        refreshUsage()
        pollLive()
        refreshEdited()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
    }

    // MARK: Derived data

    var selectedTab: TerminalTab? { tabs.first { $0.id == selectedTabID } }

    func status(of id: String) -> SessionStatus { statuses[id] ?? .active }

    func count(for filter: SessionFilter) -> Int {
        sessions.reduce(0) { $0 + (filter.matches(status(of: $1.id)) ? 1 : 0) }
    }

    private func matchesSearch(_ s: SessionInfo) -> Bool {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return true }
        return name(of: s).lowercased().contains(needle)
            || s.title.lowercased().contains(needle)
            || s.lastPrompt.lowercased().contains(needle)
            || s.cwd.lowercased().contains(needle)
            || s.id.hasPrefix(needle)
    }

    /// Sessions that have a tab, in tab order. Shown whatever the status
    /// filter is, so an open session is never hidden.
    var openSessions: [SessionInfo] {
        guard openOnTop else { return [] }
        return tabs.compactMap { session($0.sessionKey) }.filter(matchesSearch)
    }

    var groups: [ProjectGroup] {
        let pinned = Set(openSessions.map(\.id))
        let visible = sessions.filter { s in
            !pinned.contains(s.id) && filter.matches(status(of: s.id)) && matchesSearch(s)
        }
        // `sessions` is newest-first, so each group and the group order are too.
        var order: [String] = []
        var byProject: [String: [SessionInfo]] = [:]
        for s in visible {
            if byProject[s.projectDir] == nil { order.append(s.projectDir) }
            byProject[s.projectDir, default: []].append(s)
        }
        return order.map { key in
            let list = byProject[key] ?? []
            let cwd = list.first { !$0.cwd.isEmpty }?.cwd ?? key
            return ProjectGroup(id: key, cwd: cwd, sessions: list)
        }
    }

    func session(_ id: String) -> SessionInfo? { sessions.first { $0.id == id } }

    func tab(forSession id: String) -> TerminalTab? { tabs.first { $0.sessionKey == id } }

    func title(for tab: TerminalTab) -> String {
        if let s = session(tab.sessionKey) { return name(of: s) }
        return "New · " + URL(fileURLWithPath: tab.cwd).lastPathComponent
    }

    // MARK: Tabs

    func open(_ ids: Set<String>) {
        for id in ids {
            if let s = session(id) { open(s) }
        }
    }

    func open(_ s: SessionInfo, evenIfLive: Bool = false) {
        if let existing = tab(forSession: s.id) {
            selectedTabID = existing.id
            return
        }
        if liveElsewhere.contains(s.id) && !evenIfLive {
            pendingLiveOpen = s
            return
        }
        let cwd = s.cwd.isEmpty ? NSHomeDirectory() : s.cwd
        addTab(TabState(id: UUID(), sessionId: s.sessionId, cwd: cwd, provider: s.provider))
    }

    func newSession(cwd: String, provider: any SessionProvider = Providers.default) {
        addTab(TabState(id: UUID(), sessionId: provider.newSessionID(), cwd: cwd, provider: provider.id))
    }

    func newSessionChoosingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Start Session"
        panel.message = "Choose the folder to start a new session in"
        if let current = selectedTab?.cwd {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        if panel.runModal() == .OK, let url = panel.url {
            newSession(cwd: url.path)
        }
    }

    private func addTab(_ state: TabState) {
        let tab = TerminalTab(state: state, model: self)
        tabs.append(tab)
        selectedTabID = tab.id
        save()
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].close()
        tabs.remove(at: index)
        if selectedTabID == id {
            selectedTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
        save()
        refreshSessions()
    }

    func closeSelectedTab() {
        if let id = selectedTabID { closeTab(id) }
    }

    func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectedTabID = tabs[index].id
        save()
    }

    func cycleTab(by delta: Int) {
        guard !tabs.isEmpty, let current = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        selectTab(at: (current + delta + tabs.count) % tabs.count)
    }

    // MARK: Renaming

    /// The name shown for a session: the one set here, else the tool's own title.
    func name(of s: SessionInfo) -> String { names[s.id] ?? s.displayTitle }

    func beginRename(_ s: SessionInfo) {
        renameText = name(of: s)
        renaming = s
    }

    /// An empty name puts back the tool's own title.
    func commitRename() {
        guard let s = renaming else { return }
        renaming = nil
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        names[s.id] = (trimmed.isEmpty || trimmed == s.displayTitle) ? nil : trimmed
        save()
    }

    // MARK: Status and deletion

    func setStatus(_ status: SessionStatus, for ids: Set<String>) {
        for id in ids {
            statuses[id] = status == .active ? nil : status
        }
        save()
    }

    func requestDelete(_ ids: Set<String>) {
        pendingDelete = sessions.filter { ids.contains($0.id) }
    }

    /// Moves the session files to the Trash, so a mistake can be undone in Finder.
    func performDelete() {
        let targets = pendingDelete
        pendingDelete = []
        let fm = FileManager.default
        var skipped = 0
        var failed = 0

        for s in targets {
            if liveElsewhere.contains(s.id) {
                skipped += 1
                continue
            }
            if let open = tab(forSession: s.id) { closeTab(open.id) }

            let file = URL(fileURLWithPath: s.path)
            do {
                try fm.trashItem(at: file, resultingItemURL: nil)
            } catch {
                failed += 1
                continue
            }
            for extra in Providers.named(s.provider).sidecars(for: s) where fm.fileExists(atPath: extra.path) {
                try? fm.trashItem(at: extra, resultingItemURL: nil)
            }
            statuses[s.id] = nil
            names[s.id] = nil
            selection.remove(s.id)
            sessions.removeAll { $0.id == s.id }
        }
        save()
        refreshSessions()

        var parts: [String] = []
        if skipped > 0 { parts.append("\(skipped) still running in another terminal, so left alone") }
        if failed > 0 { parts.append("\(failed) could not be moved to the Trash") }
        if !parts.isEmpty { notice = parts.joined(separator: "; ") + "." }
    }

    // MARK: Persistence and polling

    func save() {
        let state = PersistedState(statuses: statuses, tabs: tabs.map(\.state), selectedTab: selectedTabID, names: names)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: AppPaths.state, options: .atomic)
        }
    }

    private func onTick() {
        tick += 1
        pollLive()
        refreshEdited()
        if tick % 3 == 0 { refreshSessions() }
        if tick % 5 == 0 { refreshUsage() }
    }

    /// Follows each tab's process: which session it is on now (it changes
    /// after /clear or /resume) and whether the tool is working.
    private func pollLive() {
        var changed = false
        var elsewhere = Set<String>()
        for provider in Providers.all {
            let live = provider.liveSessions()
            var ownPids = Set<Int32>()
            for tab in tabs where tab.provider.id == provider.id {
                let pid = tab.pid
                guard pid != 0 else { continue }
                ownPids.insert(pid)
                guard let entry = live.first(where: { $0.pid == pid }) else { continue }
                if entry.sessionId != tab.sessionId {
                    tab.sessionId = entry.sessionId
                    changed = true
                }
                if entry.busy != tab.busy { tab.busy = entry.busy }
            }
            for entry in live where !ownPids.contains(entry.pid) {
                elsewhere.insert(provider.key(for: entry.sessionId))
            }
        }
        if elsewhere != liveElsewhere { liveElsewhere = elsewhere }
        if changed {
            objectWillChange.send()
            save()
            refreshEdited()
        }
    }

    func refreshSessions() {
        guard !scanning else { return }
        scanning = true
        let cache = scanCache
        Task.detached(priority: .utility) {
            var working = cache
            var found: [SessionInfo] = []
            for provider in Providers.all {
                var own = working[provider.id] ?? [:]
                found += provider.scanSessions(cache: &own)
                working[provider.id] = own
            }
            let sorted = found.sorted { $0.modified > $1.modified }
            let updated = working
            let data = try? JSONEncoder().encode(updated)
            await MainActor.run {
                self.scanning = false
                self.scanCache = updated
                if sorted != self.sessions {
                    self.sessions = sorted
                    if let data { try? data.write(to: AppPaths.scanCache, options: .atomic) }
                    // A new tab's session appears in the list only once it is on disk.
                    self.refreshEdited()
                }
            }
        }
    }

    func refreshUsage() {
        guard !usageScanning else { return }
        usageScanning = true
        let cache = usageCache
        Task.detached(priority: .utility) {
            var working = cache
            var parts: [UsageSummary] = []
            let now = Date()
            for provider in Providers.all {
                var own = working[provider.id] ?? [:]
                if let part = provider.scanUsage(cache: &own, now: now) { parts.append(part) }
                working[provider.id] = own
            }
            let summary = UsageSummary.merged(parts)
            let updated = working
            let data = try? JSONEncoder().encode(updated)
            await MainActor.run {
                self.usageScanning = false
                self.usageCache = updated
                if summary != self.usage {
                    self.usage = summary
                    if let data { try? data.write(to: AppPaths.usageCache, options: .atomic) }
                }
            }
        }
    }

    // MARK: Edited in this session

    /// Re-reads what the selected tab's session changed. Providers read only
    /// what was appended since the last pass, so this is cheap to call often.
    func refreshEdited() {
        guard let tab = selectedTab, let session = session(tab.sessionKey) else {
            if !editedItems.isEmpty { editedItems = [] }
            return
        }
        if editScanning {
            editRescan = true
            return
        }
        editScanning = true
        let provider = tab.provider
        let key = session.id
        Task.detached(priority: .utility) {
            let items = provider.editedItems(for: session)
            await MainActor.run {
                self.editScanning = false
                // The tab or its session may have changed while scanning.
                if self.selectedTab?.sessionKey == key, items != self.editedItems {
                    self.editedItems = items
                }
                if self.editRescan {
                    self.editRescan = false
                    self.refreshEdited()
                }
            }
        }
    }

    /// Opens a changed file in its default app, or a page in the browser.
    /// Files that would run when opened (scripts, executables, anything a
    /// terminal would open) are shown in Finder instead.
    func openEdited(_ item: EditedItem) {
        switch item.kind {
        case .link:
            guard let url = URL(string: item.location), url.scheme == "https" else { return }
            NSWorkspace.shared.open(url)
        case .file:
            let url = URL(fileURLWithPath: item.location)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            if Self.runsWhenOpened(url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func revealEdited(_ item: EditedItem) {
        guard item.kind == .file else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.location)])
    }

    nonisolated private static let terminalApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
    ]

    nonisolated static func runsWhenOpened(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return false }
        if fm.isExecutableFile(atPath: url.path) { return true }
        if ["command", "tool", "app", "terminal", "workflow", "pkg", "dmg"].contains(url.pathExtension.lowercased()) {
            return true
        }
        if let app = NSWorkspace.shared.urlForApplication(toOpen: url),
           let id = Bundle(url: app)?.bundleIdentifier,
           terminalApps.contains(id) || id == Bundle.main.bundleIdentifier {
            return true
        }
        return false
    }
}
