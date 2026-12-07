import SwiftUI
import UniformTypeIdentifiers
import SwiftTerm

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 480)
        } detail: {
            VStack(spacing: 0) {
                if !model.tabs.isEmpty {
                    TabBar()
                    Divider()
                }
                if let tab = model.selectedTab {
                    TerminalPane(tab: tab)
                } else {
                    EmptyState()
                }
            }
            .background(Color(nsColor: Theme.terminalBackground))
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(
                get: { !model.pendingDelete.isEmpty },
                set: { if !$0 { model.pendingDelete = [] } }
            )
        ) {
            Button("Move to Trash", role: .destructive) { model.performDelete() }
            Button("Cancel", role: .cancel) { model.pendingDelete = [] }
        } message: {
            Text("The transcript files go to the Trash, so you can still put them back from Finder.")
        }
        .alert(
            "This session is running in another terminal",
            isPresented: Binding(
                get: { model.pendingLiveOpen != nil },
                set: { if !$0 { model.pendingLiveOpen = nil } }
            ),
            presenting: model.pendingLiveOpen
        ) { session in
            Button("Open Anyway") { model.open(session, evenIfLive: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Opening it here as well means two processes write to the same transcript. Close it in the other terminal first if you can.")
        }
        .alert(
            "Rename session",
            isPresented: Binding(
                get: { model.renaming != nil },
                set: { if !$0 { model.renaming = nil } }
            )
        ) {
            TextField("Session name", text: $model.renameText)
            Button("Rename") { model.commitRename() }
            Button("Cancel", role: .cancel) { model.renaming = nil }
        } message: {
            Text("Leave it empty to go back to the tool's own title.")
        }
        .alert(
            "Some sessions were not deleted",
            isPresented: Binding(
                get: { model.notice != nil },
                set: { if !$0 { model.notice = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var deleteTitle: String {
        let n = model.pendingDelete.count
        if n == 1, let only = model.pendingDelete.first {
            return "Delete “\(model.name(of: only))”?"
        }
        return "Delete \(n) sessions?"
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject var model: AppModel
    @State private var collapsed: Set<String> = []

    var body: some View {
        let groups = model.groups
        let open = model.openSessions
        VStack(spacing: 0) {
            Picker("Show", selection: $model.filter) {
                ForEach(SessionFilter.allCases) { f in
                    Text("\(f.label) \(model.count(for: f))").tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            List(selection: $model.selection) {
                if !open.isEmpty {
                    Section(isExpanded: expansion(for: "#open")) {
                        ForEach(open) { session in
                            SessionRow(session: session, showProject: true)
                                .tag(session.id)
                        }
                    } header: {
                        Text("Open in tabs")
                    }
                }
                ForEach(groups) { group in
                    Section(isExpanded: expansion(for: group.id)) {
                        ForEach(group.sessions) { session in
                            SessionRow(session: session)
                                .tag(session.id)
                        }
                    } header: {
                        HStack {
                            Text(group.name)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .help(group.cwd)
                            Spacer()
                            Button {
                                model.newSession(cwd: group.cwd)
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.borderless)
                            .help("New session in \(group.name)")
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .contextMenu(forSelectionType: String.self) { ids in
                SessionMenu(ids: ids)
            } primaryAction: { ids in
                model.open(ids)
            }
            .onDeleteCommand {
                if !model.selection.isEmpty { model.requestDelete(model.selection) }
            }
            .overlay {
                if groups.isEmpty && open.isEmpty {
                    Text(model.search.isEmpty ? "No sessions here" : "No matches")
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
            SelectionBar()
            Divider()
            UsagePanel(usage: model.usage)
        }
        .searchable(text: $model.search, placement: .sidebar, prompt: "Search sessions")
    }

    private func expansion(for id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(id) },
            set: { open in
                if open { collapsed.remove(id) } else { collapsed.insert(id) }
            }
        )
    }
}

struct SessionRow: View {
    @EnvironmentObject var model: AppModel
    let session: SessionInfo
    var showProject = false

    var body: some View {
        let status = model.status(of: session.id)
        HStack(spacing: 8) {
            Image(systemName: status.symbol)
                .foregroundStyle(status == .completed ? Color.green : Color.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name(of: session))
                    .lineLimit(1)
                    .foregroundStyle(status == .active ? .primary : .secondary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                SessionLinks(links: model.links[session.id] ?? [])
            }
            Spacer(minLength: 4)
            if model.tab(forSession: session.id) != nil {
                Image(systemName: "terminal.fill")
                    .foregroundStyle(Color.accentColor)
                    .help("Open in a tab")
            } else if model.liveElsewhere.contains(session.id) {
                Image(systemName: "bolt.horizontal.fill")
                    .foregroundStyle(.orange)
                    .help("Running in another terminal")
            }
        }
        .padding(.vertical, 2)
        .help(session.lastPrompt.isEmpty ? model.name(of: session) : "Last prompt: \(session.lastPrompt)")
    }

    private var detail: String {
        let when = session.modified.formatted(.relative(presentation: .named))
        let size = ByteCountFormatter.string(fromByteCount: session.size, countStyle: .file)
        if showProject, !session.cwd.isEmpty {
            return "\(URL(fileURLWithPath: session.cwd).lastPathComponent) · \(when)"
        }
        return "\(when) · \(size)"
    }
}

/// The pages a session refers to, listed under its name. A click opens one
/// in the browser. Long lists show the newest few until expanded.
struct SessionLinks: View {
    @EnvironmentObject var model: AppModel
    let links: [SessionLink]
    @State private var showAll = false
    private let shown = 3

    var body: some View {
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(showAll ? links : Array(links.prefix(shown))) { link in
                    LinkRow(link: link)
                }
                if links.count > shown {
                    Button(showAll ? "Show fewer" : "\(links.count - shown) more…") { showAll.toggle() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 18)
                }
            }
            .padding(.top, 2)
        }
    }
}

struct LinkRow: View {
    @EnvironmentObject var model: AppModel
    let link: SessionLink
    @State private var hovering = false

    var body: some View {
        Button { model.openLink(link) } label: {
            HStack(spacing: 4) {
                Image(systemName: "link")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 14)
                Text(link.displayTitle)
                    .lineLimit(1)
                    .underline(hovering)
            }
            .font(.caption)
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .onHover { hovering = $0 }
        .help("\(link.url)\nClick to open in the browser")
        .contextMenu {
            Button("Open in Browser") { model.openLink(link) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.url, forType: .string)
            }
        }
    }
}

struct SessionMenu: View {
    @EnvironmentObject var model: AppModel
    let ids: Set<String>

    var body: some View {
        if !ids.isEmpty {
            Button(ids.count == 1 ? "Open" : "Open \(ids.count) Sessions") { model.open(ids) }
            Divider()
            Button("Mark as Completed") { model.setStatus(.completed, for: ids) }
            Button("Archive") { model.setStatus(.archived, for: ids) }
            Button("Mark as Active") { model.setStatus(.active, for: ids) }
            Divider()
            if ids.count == 1, let id = ids.first, let session = model.session(id) {
                Button("Rename…") { model.beginRename(session) }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.path)])
                }
                Button("Copy Session ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(id, forType: .string)
                }
                Divider()
            }
            Button("Delete…", role: .destructive) { model.requestDelete(ids) }
        }
    }
}

struct SelectionBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let ids = model.selection
        HStack(spacing: 4) {
            Text(ids.isEmpty ? "\(model.sessions.count) sessions" : "\(ids.count) selected")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Group {
                Button { model.setStatus(.completed, for: ids) } label: {
                    Image(systemName: "checkmark.circle")
                }
                .help("Mark as completed")
                Button { model.setStatus(.archived, for: ids) } label: {
                    Image(systemName: "archivebox")
                }
                .help("Archive")
                Button { model.setStatus(.active, for: ids) } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                }
                .help("Mark as active")
                Button { model.requestDelete(ids) } label: {
                    Image(systemName: "trash")
                }
                .help("Delete (move to Trash)")
            }
            .buttonStyle(.borderless)
            .disabled(ids.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

struct UsagePanel: View {
    let usage: UsageSummary

    var body: some View {
        let peak = max(usage.days.map(\.usage.tokens).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("USAGE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings and permissions (⌘,)")
            }
            line("Today", usage.today)
            line("Last 7 days", usage.week)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(usage.days) { day in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(day.id == usage.days.last?.id ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(height: max(2, 22 * CGFloat(day.usage.tokens) / CGFloat(peak)))
                        .frame(maxWidth: .infinity)
                        .help("\(day.label): \(day.usage.messages) replies, \(formatTokens(day.usage.tokens)) tokens")
                }
            }
            .frame(height: 22, alignment: .bottom)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Counted from the transcripts on this Mac. Tokens are input + output + cache writes; cache reads are shown on hover and not included.")
    }

    private func line(_ label: String, _ u: DayUsage) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(u.messages) replies · \(formatTokens(u.tokens)) tokens")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.caption)
        .help("Input \(formatTokens(u.input)), output \(formatTokens(u.output)), cache writes \(formatTokens(u.cacheWrite)), cache reads \(formatTokens(u.cacheRead))")
    }
}

// MARK: - Tabs

struct TabBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.tabs) { tab in
                        TabChip(
                            tab: tab,
                            title: model.title(for: tab),
                            selected: tab.id == model.selectedTabID
                        )
                    }
                }
                .padding(.horizontal, 6)
            }
            Menu {
                NewSessionMenuItems()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 28, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New session: pick a recent folder or choose one (⌘T)")
            .padding(.trailing, 6)
        }
        .frame(height: 34)
        .background(.bar)
    }
}

/// What a dragged tab carries. Its own type, so dropping it on the terminal
/// (which accepts text) does nothing instead of typing the id into it.
struct TabDrag: Codable, Transferable {
    var id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .aiCodeDeckTab)
    }
}

extension UTType {
    static let aiCodeDeckTab = UTType(exportedAs: "local.aicodedeck.tab")
}

struct TabChip: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: TerminalTab
    let title: String
    let selected: Bool
    @State private var hovering = false
    @State private var dropTarget = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if tab.exitMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    // Orange while the agent works, green when it waits for you.
                    Circle()
                        .fill(tab.busy ? Color.orange : Color.green)
                        .frame(width: 8, height: 8)
                        .help(tab.busy ? "Working" : "Waiting for you")
                        .accessibilityLabel(tab.busy ? "Working" : "Waiting for you")
                }
            }
            .frame(width: 14, height: 14)

            Text(title)
                .lineLimit(1)
                .frame(maxWidth: 200, alignment: .leading)

            Button {
                model.closeTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .opacity(hovering || selected ? 1 : 0)
            .help("Close tab (⌘W)")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? Color.primary.opacity(0.14) : (hovering ? Color.primary.opacity(0.06) : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedTabID = tab.id
            model.save()
        }
        .onHover { hovering = $0 }
        .help(abbreviatePath(tab.cwd))
        .draggable(TabDrag(id: tab.id)) {
            Text(title).padding(6).background(.bar, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: TabDrag.self) { items, _ in
            guard let dragged = items.first else { return false }
            withAnimation(.easeInOut(duration: 0.15)) { model.moveTab(dragged.id, to: tab.id) }
            return true
        } isTargeted: { dropTarget = $0 }
        .overlay(alignment: .leading) {
            if dropTarget {
                Capsule().fill(Color.accentColor).frame(width: 2, height: 20).offset(x: -3)
            }
        }
    }
}

// MARK: - Terminal

struct TerminalPane: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: TerminalTab

    var body: some View {
        VStack(spacing: 0) {
            if let message = tab.exitMessage {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).lineLimit(2)
                    Spacer()
                    Button("Restart") { tab.start() }
                    Button("Close Tab") { model.closeTab(tab.id) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                Divider()
            }
            TerminalHost(tab: tab)
                .padding(6)
                .overlay(alignment: .topTrailing) { PhoneSizedBadge(tab: tab) }
        }
    }
}

/// Says why the terminal looks narrow while an iPhone has sized it.
struct PhoneSizedBadge: View {
    @ObservedObject var tab: TerminalTab

    var body: some View {
        if tab.phoneSized {
            Label("Sized for an iPhone", systemImage: "iphone")
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
                .padding(12)
                .help("An iPhone is using this tab, so the terminal is sized for its screen. It goes back to this window's size when the phone moves on.")
        }
    }
}

/// Hosts whichever tab's terminal view is selected. The terminal views are
/// owned by the tabs; this only moves them in and out of the window.
struct TerminalHost: NSViewRepresentable {
    let tab: TerminalTab

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        let terminal = tab.view
        guard terminal.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: container.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let tab = self.tab
        DispatchQueue.main.async {
            // Start after layout, so the tool sees the real window size.
            container.layoutSubtreeIfNeeded()
            tab.startIfNeeded()
            terminal.window?.makeFirstResponder(terminal)
        }
    }
}

/// "New session" choices: the recent folders, then any folder.
struct NewSessionMenuItems: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let folders = model.recentFolders
        if !folders.isEmpty {
            Section("New Session In") {
                ForEach(folders, id: \.self) { folder in
                    Button(abbreviatePath(folder)) { model.newSession(cwd: folder) }
                }
            }
            Divider()
        }
        Button("Choose Folder…") { model.newSessionChoosingFolder() }
    }
}

struct EmptyState: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No session open")
                .font(.title3)
            Text("Double-click a session in the sidebar to resume it, or start a new one.")
                .foregroundStyle(.secondary)
            if !model.recentFolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Start a new session in")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(model.recentFolders.prefix(5), id: \.self) { folder in
                        Button {
                            model.newSession(cwd: folder)
                        } label: {
                            Label(abbreviatePath(folder), systemImage: "folder")
                                .frame(maxWidth: 360, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.top, 4)
            }
            Button("Choose Another Folder…") { model.newSessionChoosingFolder() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}
