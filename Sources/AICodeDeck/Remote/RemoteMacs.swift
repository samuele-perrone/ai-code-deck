import AppKit
import RemoteKit
import SwiftTerm

/// What the Remote Macs window remembers between launches.
struct RemoteMacsState: Codable, Equatable {
    var macs: [LinkedMac] = []
    /// The open terminals, in the user's order.
    var tabs: [RemoteTabRef] = []
    var selected: RemoteTabRef?
}

/// Other Macs this one is linked to, the way the iPhone app links to them:
/// their sessions and tabs, and the terminals open here. Connections exist
/// while the Remote Macs window is open. All changes go through here.
@MainActor
final class RemoteMacsModel: ObservableObject {
    @Published private(set) var macs: [MacConnection] = []
    @Published private(set) var tabs: [RemoteTabRef] = []
    @Published var selected: RemoteTabRef? {
        didSet { if selected != oldValue { selectionChanged() } }
    }
    /// A short message (a Mac's notice, a file sent).
    @Published var banner: String?
    @Published private(set) var linking = false
    @Published var linkError: String?
    @Published private(set) var uploading: Set<UUID> = []

    private(set) var terminals: [RemoteTabRef: RemoteTerminal] = [:]
    private let url: URL
    private let ownMacId: () -> String?
    private let name: () -> String
    private var active = false
    /// The Mac a session was asked to open on, so its tab gets selected.
    private var opening: Set<String> = []
    /// The sizes asked of the Macs, by tab.
    private var claimed: [RemoteTabRef: (cols: Int, rows: Int)] = [:]

    /// The key this Mac shows other Macs. Read from the Keychain only once
    /// the feature is used.
    private lazy var identity = given ?? DeviceIdentity.stored(service: "local.aicodedeck.viewer",
                                                               label: "AI Code Deck key for other Macs")
    private let given: DeviceIdentity?

    static let maxUpload = 25 * 1024 * 1024

    /// Tests pass `identity` to keep out of the Keychain.
    init(directory: URL = AppPaths.support, name: @escaping () -> String, ownMacId: @escaping () -> String? = { nil },
         identity: DeviceIdentity? = nil) {
        url = directory.appendingPathComponent("remote-macs.json")
        given = identity
        self.name = name
        self.ownMacId = ownMacId
        let state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(RemoteMacsState.self, from: $0) }
            ?? RemoteMacsState()
        macs = state.macs.map(makeConnection)
        tabs = state.tabs.filter { ref in state.macs.contains { $0.id == ref.mac } }
        selected = state.selected.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.first
    }

    // MARK: Lifecycle

    /// The window opened or closed.
    func setActive(_ value: Bool) {
        guard value != active else { return }
        active = value
        if value {
            macs.forEach { $0.start() }
        } else {
            macs.forEach { $0.stop() }
            // Closing the connections gives the Macs their sizes back.
            claimed = [:]
            terminals.values.forEach { $0.live = false }
            save()
        }
    }

    func mac(_ id: String) -> MacConnection? { macs.first { $0.id == id } }

    // MARK: Linking

    /// Links with an `aicodedeck://link` code copied from the other Mac.
    func link(url text: String) {
        guard let invite = LinkInvite(url: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            linkError = "That isn't an AI Code Deck link. On the other Mac, open Settings → Remote Access, click Show QR Code, then Copy Link."
            return
        }
        if invite.macId == ownMacId() {
            linkError = "That's this Mac's own link. Copy the link on the other Mac."
            return
        }
        linkError = nil
        linking = true
        let existing = mac(invite.macId)
        existing?.stop()
        let connection = makeConnection(LinkedMac(invite: invite))
        connection.link(invite) { [weak self] result in
            guard let self else { return }
            self.linking = false
            switch result {
            case .success:
                if let existing { self.macs.removeAll { $0 === existing } }
                self.macs.append(connection)
                self.save()
                self.banner = "Linked to \(connection.mac.name)"
                if !self.active { connection.stop() }
            case .failure(let error):
                self.linkError = MacConnection.describeLinkFailure(error)
                if self.active { existing?.start() }
            }
        }
    }

    /// Forgets a Mac here. It lists this Mac until it is removed there too.
    func unlink(_ mac: MacConnection) {
        mac.stop()
        for ref in tabs where ref.mac == mac.id { close(ref) }
        macs.removeAll { $0 === mac }
        save()
    }

    private func makeConnection(_ linked: LinkedMac) -> MacConnection {
        let connection = MacConnection(mac: linked, identity: identity) { [weak self] in
            MainActor.assumeIsolated { self?.name() ?? "Mac" }
        }
        connection.onConnected = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.claimed = self.claimed.filter { $0.key.mac != connection.id }
            for ref in self.tabs where ref.mac == connection.id { connection.send(.attach(tab: ref.tab)) }
        }
        connection.onTerminal = { [weak self, weak connection] tab, event in
            guard let self, let connection else { return }
            self.handle(event, tab: tab, on: connection)
        }
        connection.onNotice = { [weak self] text in self?.banner = text }
        connection.onUpload = { [weak self] id, result in
            guard let self else { return }
            self.uploading.remove(id)
            switch result {
            case .success(let name): self.banner = "Attached \(name)"
            case .failure(let reason): self.banner = reason
            }
        }
        return connection
    }

    // MARK: Terminals

    func terminal(for ref: RemoteTabRef) -> RemoteTerminal {
        if let existing = terminals[ref] { return existing }
        let terminal = RemoteTerminal(ref: ref)
        terminal.onInput = { [weak self, weak terminal] bytes in
            guard let self else { return }
            // Typing here takes the size back from a device that sized the tab.
            if let terminal, terminal.sizedElsewhere {
                self.claimed[ref] = nil
                self.claimSize(ref, cols: terminal.size.cols, rows: terminal.size.rows)
            }
            self.mac(ref.mac)?.send(.input(tab: ref.tab, bytes: Data(bytes)))
        }
        terminal.onResize = { [weak self] cols, rows in self?.claimSize(ref, cols: cols, rows: rows) }
        terminal.onDropFiles = { [weak self] urls in self?.send(files: urls, to: ref) }
        terminals[ref] = terminal
        return terminal
    }

    var selectedTerminal: RemoteTerminal? { selected.map(terminal(for:)) }

    func remoteTab(_ ref: RemoteTabRef) -> RemoteTab? {
        mac(ref.mac)?.tabs.first { $0.id == ref.tab }
    }

    func title(_ ref: RemoteTabRef) -> String { remoteTab(ref)?.title ?? "Tab" }

    /// Shows a tab that is open on the other Mac.
    func show(_ tab: RemoteTab, on mac: MacConnection) {
        let ref = RemoteTabRef(mac: mac.id, tab: tab.id)
        if !tabs.contains(ref) {
            tabs.append(ref)
            _ = terminal(for: ref)
            mac.send(.attach(tab: tab.id))
        } else if terminals[ref]?.live != true {
            mac.send(.attach(tab: tab.id))
        }
        selected = ref
        save()
    }

    /// Shows a session's tab, or asks the Mac to resume it in a new one.
    func open(_ session: RemoteSession, on mac: MacConnection) {
        if let tab = mac.tabs.first(where: { $0.session == session.id }) {
            show(tab, on: mac)
            return
        }
        opening.insert(mac.id)
        mac.send(.open(session: session.id))
    }

    func newSession(in folder: String, on mac: MacConnection) {
        opening.insert(mac.id)
        mac.send(.newSession(folder: folder))
    }

    /// Closes a terminal here. The tab stays open on the other Mac.
    func close(_ ref: RemoteTabRef) {
        mac(ref.mac)?.send(.detach(tab: ref.tab))
        claimed[ref] = nil
        terminals[ref]?.view.removeFromSuperview()
        terminals[ref] = nil
        if let index = tabs.firstIndex(of: ref) {
            tabs.remove(at: index)
            if selected == ref { selected = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)] }
        }
        save()
    }

    func closeSelected() {
        if let selected { close(selected) }
    }

    func move(_ ref: RemoteTabRef, to target: RemoteTabRef) {
        guard ref != target, let from = tabs.firstIndex(of: ref), let to = tabs.firstIndex(of: target) else { return }
        tabs.remove(at: from)
        tabs.insert(ref, at: to)
        save()
    }

    /// Moves a session to the Trash on its Mac (the user has confirmed).
    func delete(_ session: RemoteSession, on mac: MacConnection) {
        for tab in mac.tabs where tab.session == session.id {
            let ref = RemoteTabRef(mac: mac.id, tab: tab.id)
            if tabs.contains(ref) { close(ref) }
        }
        mac.send(.delete(sessions: [session.id]))
    }

    func setStatus(_ status: String, for session: RemoteSession, on mac: MacConnection) {
        mac.send(.setStatus(sessions: [session.id], status: status))
    }

    // MARK: Sizing

    /// The terminal here has `cols` × `rows`: the selected tab asks its Mac
    /// for that size, so the program draws for this window.
    private func claimSize(_ ref: RemoteTabRef, cols: Int, rows: Int) {
        guard ref == selected, cols > 0, rows > 0, let mac = mac(ref.mac), mac.isConnected else { return }
        if let current = claimed[ref], current == (cols, rows) { return }
        claimed[ref] = (cols, rows)
        mac.send(.fit(tab: ref.tab, cols: cols, rows: rows))
    }

    private func selectionChanged() {
        for ref in claimed.keys where ref != selected {
            mac(ref.mac)?.send(.fit(tab: ref.tab, cols: 0, rows: 0))
            claimed[ref] = nil
        }
        if let selected, let terminal = terminals[selected], terminal.live {
            let size = terminal.size
            claimSize(selected, cols: size.cols, rows: size.rows)
        }
        save()
    }

    // MARK: Files

    /// Sends dropped files to the tab's Mac, which saves them and types their
    /// paths into the tab, as dropping them there would.
    func send(files: [URL], to ref: RemoteTabRef) {
        guard let mac = mac(ref.mac), mac.isConnected else {
            banner = "Not connected to that Mac."
            return
        }
        for file in files {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
                banner = "Can't read \(file.lastPathComponent)."
                continue
            }
            guard data.count <= Self.maxUpload else {
                banner = "\(file.lastPathComponent) is too big to send (the limit is 25 MB)."
                continue
            }
            let id = UUID()
            uploading.insert(id)
            banner = "Sending \(file.lastPathComponent)…"
            mac.send(.uploadStart(id: id, tab: ref.tab, name: file.lastPathComponent, size: data.count))
            for start in stride(from: 0, to: data.count, by: RemotePayload.uploadPiece) {
                mac.send(.upload(id: id, bytes: data.subdata(in: start..<min(start + RemotePayload.uploadPiece, data.count))))
            }
            mac.send(.uploadEnd(id: id))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.uploading.remove(id) != nil else { return }
                self.banner = "\(mac.mac.name) didn't take the file. Update AI Code Deck there and try again."
            }
        }
    }

    // MARK: Receiving

    private func handle(_ event: TerminalEvent, tab: UUID, on mac: MacConnection) {
        let ref = RemoteTabRef(mac: mac.id, tab: tab)
        switch event {
        case let .attached(cols, rows):
            if !tabs.contains(ref) {
                tabs.append(ref)
                save()
            }
            if opening.remove(mac.id) != nil { selected = ref }
            let terminal = terminal(for: ref)
            terminal.begin(cols: cols, rows: rows)
            if ref == selected {
                claimed[ref] = nil
                claimSize(ref, cols: terminal.size.cols, rows: terminal.size.rows)
            }
        case let .resized(cols, rows):
            terminals[ref]?.remoteSize = (cols, rows)
        case .output(let bytes):
            terminals[ref]?.feed(bytes)
        case .detached:
            guard tabs.contains(ref) else { return }
            close(ref)
        }
    }

    private func save() {
        let state = RemoteMacsState(macs: macs.map(\.mac), tabs: tabs, selected: selected)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}

/// One tab of another Mac, shown here. The terminal takes this window's
/// size and asks the other Mac to size the tab to match.
@MainActor
final class RemoteTerminal: NSObject, ObservableObject, TerminalViewDelegate {
    let ref: RemoteTabRef
    let view: DropTerminalView
    /// Showing the other Mac's current output.
    @Published var live = false
    /// The size the other Mac reports. It differs from this window's while
    /// another device (an iPhone) has sized the tab for itself.
    @Published var remoteSize: (cols: Int, rows: Int)?

    var onInput: (([UInt8]) -> Void)?
    var onResize: ((Int, Int) -> Void)?
    var onDropFiles: (([URL]) -> Void)? {
        didSet { view.onDropFiles = onDropFiles }
    }

    init(ref: RemoteTabRef) {
        self.ref = ref
        view = DropTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        view.nativeBackgroundColor = Theme.terminalBackground
        view.nativeForegroundColor = Theme.terminalForeground
        view.caretColor = Theme.terminalForeground
        view.terminalDelegate = self
    }

    var size: (cols: Int, rows: Int) {
        let dimensions = view.terminalDimensions
        return (dimensions.cols, dimensions.rows)
    }

    /// Sized for another device rather than this window.
    var sizedElsewhere: Bool {
        guard live, let remoteSize else { return false }
        return remoteSize != size
    }

    /// The other Mac is about to replay the tab: start from a blank screen.
    func begin(cols: Int, rows: Int) {
        view.resetToInitialState()
        remoteSize = (cols, rows)
        live = true
    }

    /// Bytes shown so far (for tests).
    private(set) var received = 0

    func feed(_ bytes: Data) {
        received += bytes.count
        view.feed(byteArray: [UInt8](bytes)[...])
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { onResize?(newCols, newRows) }
    }

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { onInput?(bytes) }
    }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        DispatchQueue.main.async {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
