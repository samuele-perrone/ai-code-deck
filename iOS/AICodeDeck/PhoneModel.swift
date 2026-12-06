import Foundation
import RemoteKit
import SwiftUI
import UIKit

/// Everything the phone shows: the linked Macs and the terminals open on the
/// phone. All changes go through here.
@MainActor
final class PhoneModel: ObservableObject {
    @Published private(set) var macs: [MacConnection] = []
    /// The phone's open terminals, in the order the user arranged them.
    @Published private(set) var tabs: [RemoteTabRef] = []
    @Published var selected: RemoteTabRef?
    @Published var phoneName: String
    @Published var zoom: Double
    @Published private(set) var fitToPhone: Bool
    @Published private(set) var textSize: Double
    /// A message to show briefly (a Mac's notice, a link result).
    @Published var banner: String?
    @Published private(set) var linking = false
    @Published var linkError: String?

    private(set) var terminals: [RemoteTabRef: PhoneTerminal] = [:]
    private let store: PhoneStore
    private var active = false
    /// Sessions asked to open, by Mac, so the tab that arrives gets selected.
    private var opening: [String: String] = [:]

    init(store: PhoneStore = PhoneStore()) {
        self.store = store
        let state = store.load()
        phoneName = state.phoneName ?? UIDevice.current.model
        zoom = state.zoom ?? 1
        fitToPhone = state.fitToPhone ?? true
        textSize = state.textSize ?? (UIDevice.current.userInterfaceIdiom == .pad ? 14 : 11)
        macs = state.macs.map(makeConnection)
        tabs = state.tabs.filter { ref in state.macs.contains { $0.id == ref.mac } }
        selected = state.selected.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.first
        for ref in tabs { _ = terminal(for: ref) }
        #if DEBUG
        startDebugScript()
        #endif
    }

    /// Asks the screen to show the terminals (after opening one from code).
    @Published var wantsTerminals = false

    #if DEBUG
    /// For driving the app from the command line in the simulator, where
    /// nothing can tap: `SIMCTL_CHILD_AICODEDECK_LINK=<code>` links,
    /// `…_SHOW=1` opens the first Mac tab, `…_ATTACH=1` sends it a test photo,
    /// `…_TYPE=<text>` types a line into it.
    private func startDebugScript() {
        let env = ProcessInfo.processInfo.environment
        if let link = env["AICODEDECK_LINK"], !macs.contains(where: { LinkInvite(url: link)?.macId == $0.id }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.link(url: link) }
        }
        if let folder = env["AICODEDECK_NEW"] {
            Task {
                for _ in 0..<100 {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let mac = macs.first(where: { $0.synced }) else { continue }
                    newSession(in: folder, on: mac)
                    wantsTerminals = true
                    return
                }
            }
            return
        }
        if let session = env["AICODEDECK_OPEN"] {
            Task {
                for _ in 0..<100 {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let mac = macs.first(where: { $0.synced }),
                          let target = mac.sessions.first(where: { $0.id == session }) else { continue }
                    open(target, on: mac)
                    wantsTerminals = true
                    return
                }
            }
            return
        }
        guard env["AICODEDECK_SHOW"] != nil else { return }
        Task {
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(200))
                guard let mac = macs.first(where: { !$0.tabs.isEmpty }), let tab = mac.tabs.first else { continue }
                show(tab, on: mac)
                wantsTerminals = true
                if env["AICODEDECK_ATTACH"] != nil {
                    try? await Task.sleep(for: .seconds(2))
                    let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
                        UIColor.systemTeal.setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
                    }
                    if let data = image.jpegData(compressionQuality: 0.8) { upload(data, name: "test-photo.jpg") }
                }
                guard let text = env["AICODEDECK_TYPE"] else { return }
                try? await Task.sleep(for: .seconds(2))
                mac.send(.input(tab: tab.id, bytes: Data((text + "\r").utf8)))
                return
            }
        }
    }
    #endif

    // MARK: Lifecycle

    /// The app came to the front or went away. iOS closes sockets in the
    /// background, so connections only exist while the app is in front.
    func setActive(_ value: Bool) {
        guard value != active else { return }
        active = value
        if value {
            macs.forEach { $0.start() }
        } else {
            macs.forEach { $0.stop() }
            // The Macs give back the sizes when the connections close.
            claimed = [:]
            terminals.values.forEach { $0.live = false }
            // Keeps names the Macs sent while connected.
            save()
        }
    }

    func retryAll() { macs.forEach { $0.retryNow() } }

    // MARK: Linking

    /// Handles a scanned or opened `aicodedeck://link` address.
    func link(url: String) {
        guard let invite = LinkInvite(url: url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            linkError = "That isn't an AI Code Deck link code."
            return
        }
        linkError = nil
        linking = true
        // Linking again replaces what the phone knew about that Mac.
        let existing = macs.first { $0.id == invite.macId }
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

    /// Forgets a Mac on this phone. The Mac lists the phone until it is
    /// removed there too.
    func unlink(_ mac: MacConnection) {
        mac.stop()
        for ref in tabs where ref.mac == mac.id { close(ref) }
        macs.removeAll { $0 === mac }
        save()
    }

    func rename(to name: String) {
        phoneName = name
        save()
    }

    private func makeConnection(_ mac: LinkedMac) -> MacConnection {
        let connection = MacConnection(mac: mac, identity: store.identity) { [weak self] in
            MainActor.assumeIsolated { self?.phoneName ?? UIDevice.current.model }
        }
        connection.onConnected = { [weak self, weak connection] in
            guard let self, let connection else { return }
            // A new connection starts with the Mac's own sizes.
            self.claimed = self.claimed.filter { $0.key.mac != connection.id }
            self.reattach(connection)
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
            case .success(let name): self.banner = "Attached \(name). Add your message and send."
            case .failure(let reason): self.banner = reason
            }
        }
        return connection
    }

    func mac(_ id: String) -> MacConnection? { macs.first { $0.id == id } }

    // MARK: Terminals

    func terminal(for ref: RemoteTabRef) -> PhoneTerminal {
        if let existing = terminals[ref] { return existing }
        let terminal = PhoneTerminal(ref: ref)
        terminal.onInput = { [weak self] bytes in
            self?.mac(ref.mac)?.send(.input(tab: ref.tab, bytes: Data(bytes)))
        }
        terminals[ref] = terminal
        return terminal
    }

    var selectedTerminal: PhoneTerminal? { selected.map(terminal(for:)) }

    /// The Mac tab a phone tab shows, while the Mac is connected.
    func remoteTab(_ ref: RemoteTabRef) -> RemoteTab? {
        mac(ref.mac)?.tabs.first { $0.id == ref.tab }
    }

    func title(_ ref: RemoteTabRef) -> String {
        if let tab = remoteTab(ref) { return tab.title }
        return "Tab"
    }

    /// Shows a tab that is open on the Mac.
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

    /// Opens a session: shows its tab if the Mac has one, otherwise asks the
    /// Mac to resume it in a new tab.
    func open(_ session: RemoteSession, on mac: MacConnection) {
        if let tab = mac.tabs.first(where: { $0.session == session.id }) {
            show(tab, on: mac)
            return
        }
        opening[mac.id] = session.id
        mac.send(.open(session: session.id))
    }

    /// Starts a new session in a folder on the Mac; its tab opens here.
    func newSession(in folder: String, on mac: MacConnection) {
        opening[mac.id] = "new"
        mac.send(.newSession(folder: folder))
    }

    /// Closes a terminal on the phone. The tab stays open on the Mac.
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

    /// Drag and drop in the tab strip: puts `ref` where `target` is.
    func move(_ ref: RemoteTabRef, to target: RemoteTabRef) {
        guard ref != target, let from = tabs.firstIndex(of: ref), let to = tabs.firstIndex(of: target) else { return }
        tabs.remove(at: from)
        tabs.insert(ref, at: to)
        save()
    }

    /// Moves a session to the Trash on the Mac (the user has confirmed). Its
    /// tab closes there, and so does the phone's.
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

    func setZoom(_ value: Double) {
        zoom = value
        save()
    }

    func setTextSize(_ value: Double) {
        textSize = value
        save()
    }

    func setFitToPhone(_ value: Bool) {
        fitToPhone = value
        if !value { releaseSizes(except: nil) }
        save()
    }

    // MARK: Sending files

    /// Files on their way to a Mac.
    @Published private(set) var uploading: Set<UUID> = []
    static let maxUpload = 25 * 1024 * 1024

    /// Sends a file to the Mac of the selected terminal, which saves it and
    /// pastes its path into the tab, as dropping a file on it would.
    func upload(_ data: Data, name: String) {
        guard let ref = selected, let mac = mac(ref.mac), mac.isConnected else {
            banner = "Connect to the Mac first."
            return
        }
        guard data.count <= Self.maxUpload else {
            banner = "That file is too big to send (the limit is 25 MB)."
            return
        }
        let id = UUID()
        uploading.insert(id)
        banner = "Sending \(name)…"
        mac.send(.uploadStart(id: id, tab: ref.tab, name: name, size: data.count))
        for start in stride(from: 0, to: data.count, by: RemotePayload.uploadPiece) {
            mac.send(.upload(id: id, bytes: data.subdata(in: start..<min(start + RemotePayload.uploadPiece, data.count))))
        }
        mac.send(.uploadEnd(id: id))
        // A Mac running an older AI Code Deck ignores files without a word.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, self.uploading.remove(id) != nil else { return }
            self.banner = "\(mac.mac.name) didn't take the file. Quit and reopen AI Code Deck on the Mac to update it, then try again."
        }
    }

    // MARK: Sizing the Mac's terminal for the phone

    /// The sizes this phone asked the Macs for, by tab.
    private var claimed: [RemoteTabRef: (cols: Int, rows: Int)] = [:]
    private var pendingSize: Task<Void, Never>?

    /// The screen fits `cols` × `rows` for this tab. Only the selected tab is
    /// sized for the phone; the request waits for the size to settle, as it
    /// changes while pinching or as the keyboard slides in.
    func wantSize(_ ref: RemoteTabRef, cols: Int, rows: Int) {
        guard fitToPhone, ref == selected else { return }
        if let current = claimed[ref], current == (cols, rows) {
            pendingSize?.cancel()
            return
        }
        pendingSize?.cancel()
        pendingSize = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, self.selected == ref,
                  let mac = self.mac(ref.mac), mac.isConnected else { return }
            self.claimed[ref] = (cols, rows)
            mac.send(.fit(tab: ref.tab, cols: cols, rows: rows))
        }
    }

    /// Back on the list: the Mac gets its size back until a terminal shows again.
    func leftTerminals() {
        pendingSize?.cancel()
        releaseSizes(except: nil)
    }

    /// Gives tabs other than `kept` back their Mac size.
    private func releaseSizes(except kept: RemoteTabRef?) {
        for ref in claimed.keys where ref != kept {
            mac(ref.mac)?.send(.fit(tab: ref.tab, cols: 0, rows: 0))
            claimed[ref] = nil
        }
    }

    private func reattach(_ mac: MacConnection) {
        for ref in tabs where ref.mac == mac.id { mac.send(.attach(tab: ref.tab)) }
    }

    private func handle(_ event: TerminalEvent, tab: UUID, on mac: MacConnection) {
        let ref = RemoteTabRef(mac: mac.id, tab: tab)
        switch event {
        case let .attached(cols, rows):
            if !tabs.contains(ref) {
                // A tab the phone asked the Mac to open.
                tabs.append(ref)
                save()
            }
            if opening[mac.id] != nil {
                opening[mac.id] = nil
                selected = ref
                save()
            }
            terminal(for: ref).begin(cols: cols, rows: rows)
        case let .resized(cols, rows):
            terminals[ref]?.setSize(cols: cols, rows: rows)
        case .output(let bytes):
            terminals[ref]?.feed(bytes)
        case .detached:
            // The tab closed on the Mac.
            guard tabs.contains(ref) else { return }
            close(ref)
        }
    }

    private func save() {
        store.save(PhoneState(macs: macs.map(\.mac), tabs: tabs, selected: selected,
                              phoneName: phoneName, zoom: zoom, fitToPhone: fitToPhone, textSize: textSize))
    }

    func selectionChanged() {
        releaseSizes(except: selected)
        save()
    }
}
