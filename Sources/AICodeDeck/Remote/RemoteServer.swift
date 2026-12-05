import Foundation
import Network
import RemoteKit

/// What the remote server needs from the app. `AppModel` provides it; tests
/// provide a stand-in.
@MainActor
protocol RemoteHost: AnyObject {
    var remoteMacName: String { get }
    var remoteSessions: [RemoteSession] { get }
    var remoteTabs: [RemoteTab] { get }
    /// The tab's output, starting its process first if it has not run yet.
    func remoteOutput(for tab: UUID) -> TerminalOutput?
    func remoteInput(_ bytes: [UInt8], to tab: UUID)
    /// Sizes the tab's terminal for a phone (`viewer`); zero columns undoes it.
    func remoteFit(tab: UUID, cols: Int, rows: Int, viewer: UUID)
    /// Undoes every size a phone asked for, when it goes away.
    func remoteRelease(viewer: UUID)
    /// Pastes the path of a file a phone sent into the tab, as dropping it
    /// on the terminal would. False when the tab is gone.
    func remoteAttach(file: URL, to tab: UUID) -> Bool
    /// Opens the session in a tab (or finds its tab) and returns the tab id.
    func remoteOpen(session: String) -> UUID?
    /// Starts a new session in a folder in a new tab and returns the tab id.
    func remoteNewSession(folder: String) -> UUID?
    func remoteSetStatus(_ status: String, for sessions: [String])
    /// Moves sessions to the Trash (the phone has confirmed). Returns what
    /// went wrong, if anything.
    func remoteDelete(sessions: [String]) -> String?
    func remoteRename(session: String, to name: String)
}

/// Listens for linked phones on the local network and serves each one over
/// an encrypted `SecureChannel`. The relay will hand connections to the same
/// code later; nothing here depends on how a phone got through.
final class RemoteServer: @unchecked Sendable {
    static let serviceType = "_aicodedeck._tcp"
    /// Tried first so the address in a QR code stays valid across restarts.
    static let preferredPort: NWEndpoint.Port = 52741
    static let inviteLifetime: TimeInterval = 600

    let store: RemoteStore
    /// The relay phones use when not on this Mac's network; nil for local only.
    let relay: URL?
    private weak var host: (any RemoteHost)?
    private let queue = DispatchQueue(label: "AICodeDeck.remote")
    private var listener: NWListener?
    private var hub: RelayHub?
    private var connections: [UUID: PhoneConnection] = [:]
    private var invites: [(secret: Data, expires: Date)] = []
    private let lock = NSLock()

    /// Called on the main thread when phones connect, disconnect or link.
    var onChange: (@MainActor () -> Void)?

    /// Called on the main thread when the relay connection comes up or drops.
    var onRelayState: (@MainActor (Bool) -> Void)?

    /// Where files sent from phones are saved.
    let uploads: URL
    /// Files sent from phones are deleted after this long.
    static let uploadLifetime: TimeInterval = 7 * 24 * 3600

    init(store: RemoteStore, host: any RemoteHost, relay: URL? = nil,
         uploads: URL = AppPaths.support.appendingPathComponent("Uploads")) {
        self.store = store
        self.uploads = uploads
        self.host = host
        self.relay = relay
    }

    // MARK: Listening

    private(set) var port: NWEndpoint.Port?

    /// Starts listening. `port` overrides the preferred one (tests pass .any).
    func start(port: NWEndpoint.Port = RemoteServer.preferredPort, advertise: Bool = true,
               macName: String, ready: (@Sendable (NWEndpoint.Port?) -> Void)? = nil) {
        stop()
        let listener: NWListener
        do {
            listener = try NWListener(using: .tcp, on: port)
        } catch {
            // The preferred port is taken: any free one will do; Bonjour finds it.
            guard port != .any, let fallback = try? NWListener(using: .tcp, on: .any) else { ready?(nil); return }
            listener = fallback
        }
        if advertise {
            let txt = NWTXTRecord(["mac": store.macId, "v": "\(SecureChannel.protocolVersion)"])
            listener.service = NWListener.Service(name: macName, type: Self.serviceType, txtRecord: txt)
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                self?.port = listener?.port
                ready?(listener?.port)
            case .failed:
                ready?(nil)
            default: break
            }
        }
        lock.withLock { self.listener = listener }
        listener.start(queue: queue)
        startRelay()
        cleanUploads()
    }

    private func startRelay() {
        guard let relay else { return }
        let hub = RelayHub(
            relay: relay, macId: store.macId, credentials: RelayCredentials(identity: store.identity),
            onConnection: { [weak self] transport in self?.accept(transport: transport) },
            onState: { [weak self] up in
                guard let handler = self?.onRelayState else { return }
                DispatchQueue.main.async { handler(up) }
            })
        lock.withLock { self.hub = hub }
        hub.start()
    }

    /// Deletes files sent from phones more than a week ago, and pieces of
    /// files that never finished arriving.
    private func cleanUploads() {
        let folder = uploads
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            try? fm.removeItem(at: folder.appendingPathComponent(".partial"))
            let cutoff = Date().addingTimeInterval(-Self.uploadLifetime)
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < cutoff { try? fm.removeItem(at: file) }
            }
        }
    }

    func stop() {
        let (listener, hub, open): (NWListener?, RelayHub?, [PhoneConnection]) = lock.withLock {
            let result = (self.listener, self.hub, Array(connections.values))
            self.listener = nil
            self.hub = nil
            connections = [:]
            return result
        }
        listener?.cancel()
        hub?.stop()
        open.forEach { $0.close() }
        port = nil
    }

    // MARK: Linking

    /// A new QR code's contents. It links one phone and expires after ten minutes.
    func makeInvite(macName: String) -> LinkInvite {
        let direct = Self.localAddresses().map { "\($0):\(port?.rawValue ?? Self.preferredPort.rawValue)" }
        let invite = LinkInvite.make(macId: store.macId, macName: macName, identity: store.identity, direct: direct, relay: relay)
        lock.withLock {
            invites.removeAll { $0.expires < Date() }
            invites.append((invite.secret, Date().addingTimeInterval(Self.inviteLifetime)))
        }
        return invite
    }

    func cancelInvites() { lock.withLock { invites = [] } }

    /// Whether a phone may connect: it is linked, or it proves it scanned an
    /// open invite, in which case it becomes linked and the invite is used up.
    func authorize(_ hello: SecureChannel.ClientHello) -> Bool {
        if store.isLinked(hello.key) { return true }
        guard let proof = hello.proof else { return false }
        let matched: Bool = lock.withLock {
            invites.removeAll { $0.expires < Date() }
            guard let i = invites.firstIndex(where: {
                LinkInvite.proof(secret: $0.secret, phoneKey: hello.key, ephemeral: hello.ephemeral) == proof
            }) else { return false }
            invites.remove(at: i)
            return true
        }
        if matched {
            store.link(key: hello.key, name: hello.name.isEmpty ? "iPhone" : String(hello.name.prefix(60)))
            notify()
        }
        return matched
    }

    func unlink(_ id: String) {
        store.unlink(id)
        let dropped = lock.withLock { connections.filter { $0.value.phoneId == id } }
        dropped.values.forEach { $0.close() }
        notify()
    }

    // MARK: Connections

    /// Phones connected right now, by name.
    var connectedPhones: [String] {
        lock.withLock { connections.values.compactMap { $0.isReady ? $0.phoneName : nil } }.sorted()
    }

    /// Accepts a connection from any transport: the listener's, or the relay's later.
    func accept(transport: FrameTransport) {
        guard let host else { transport.close(); return }
        let id = UUID()
        let channel = SecureChannel(transport: transport, role: .server(
            identity: store.identity, macId: store.macId,
            authorize: { [weak self] hello in self?.authorize(hello) ?? false }))
        let connection = PhoneConnection(channel: channel, host: host, store: store, uploads: uploads) { [weak self] in
            self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            self?.notify()
        } onReady: { [weak self] in
            self?.notify()
        }
        lock.withLock { connections[id] = connection }
        connection.start()
    }

    private func accept(_ connection: NWConnection) {
        accept(transport: StreamTransport(connection: connection, queue: DispatchQueue(label: "AICodeDeck.remote.connection")))
    }

    /// Sends fresh session and tab lists to every phone that needs them.
    @MainActor
    func broadcast() {
        guard let host else { return }
        let sessions = host.remoteSessions
        let tabs = host.remoteTabs
        let open = lock.withLock { Array(connections.values) }
        for connection in open { connection.update(sessions: sessions, tabs: tabs) }
    }

    private func notify() {
        guard let onChange else { return }
        DispatchQueue.main.async { onChange() }
    }

    /// This Mac's IPv4 addresses on its network interfaces, for the QR code.
    static func localAddresses() -> [String] {
        var result: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.append(String(cString: host))
            }
        }
        return result
    }
}

/// One phone's connection: sends it the lists and the terminals it attaches
/// to, and carries out what it asks for.
final class PhoneConnection: @unchecked Sendable {
    static let chunk = 32 * 1024

    private let channel: SecureChannel
    private weak var host: (any RemoteHost)?
    private let store: RemoteStore
    private let onClose: @Sendable () -> Void
    private let onReadyHandler: @Sendable () -> Void
    /// Identifies this connection to the tabs it sizes.
    private let viewer = UUID()
    private let uploads: URL
    /// Files arriving from the phone, on the main thread.
    private var incoming: [UUID: Incoming] = [:]
    private struct Incoming {
        var tab: UUID
        var name: String
        var size: Int
        var received: Int
        var file: URL
        var handle: FileHandle
    }
    static let maxUpload = 25 * 1024 * 1024
    private let lock = NSLock()
    private var peer: SecureChannel.Peer?
    private var attached: [UUID: (output: TerminalOutput, feed: UUID, size: (Int, Int))] = [:]
    private var lastSessions: [RemoteSession]?
    private var lastTabs: [RemoteTab]?

    init(channel: SecureChannel, host: any RemoteHost, store: RemoteStore, uploads: URL,
         onClose: @escaping @Sendable () -> Void, onReady: @escaping @Sendable () -> Void) {
        self.channel = channel
        self.host = host
        self.store = store
        self.uploads = uploads
        self.onClose = onClose
        self.onReadyHandler = onReady
    }

    var isReady: Bool { lock.withLock { peer != nil } }
    var phoneName: String { lock.withLock { peer?.name ?? "" } }
    var phoneId: String? { lock.withLock { peer.map { DeviceIdentity.fingerprint(of: $0.key) } } }

    func start() {
        channel.start(onReady: { [weak self] peer in
            guard let self else { return }
            self.lock.withLock { self.peer = peer }
            self.store.markSeen(peer.key, name: peer.name)
            self.onReadyHandler()
            DispatchQueue.main.async { self.greet() }
        }, onPayload: { [weak self] data in
            guard let payload = RemotePayload(data) else { return }
            DispatchQueue.main.async { self?.handle(payload) }
        }, onClose: { [weak self] _ in
            self?.detachAll()
            self?.releaseSizes()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.dropUploads() } }
            self?.onClose()
        })
    }

    func close() {
        detachAll()
        releaseSizes()
        channel.close()
    }

    private func releaseSizes() {
        let viewer = self.viewer
        DispatchQueue.main.async { [weak host = self.host] in
            MainActor.assumeIsolated { host?.remoteRelease(viewer: viewer) }
        }
    }

    private func send(_ message: RemoteMessage) {
        channel.send(RemotePayload.message(message).encoded())
    }

    @MainActor
    private func greet() {
        guard let host else { return }
        send(.hello(macName: host.remoteMacName, version: SecureChannel.protocolVersion))
        update(sessions: host.remoteSessions, tabs: host.remoteTabs)
    }

    /// Sends the lists that changed since this phone last got them.
    @MainActor
    func update(sessions: [RemoteSession], tabs: [RemoteTab]) {
        guard isReady else { return }
        let (sendSessions, sendTabs): (Bool, Bool) = lock.withLock {
            let s = lastSessions != sessions, t = lastTabs != tabs
            if s { lastSessions = sessions }
            if t { lastTabs = tabs }
            return (s, t)
        }
        if sendSessions { send(.sessions(sessions)) }
        if sendTabs { send(.tabs(tabs)) }
        // Tabs that closed on the Mac stop streaming.
        let gone = lock.withLock { attached.keys.filter { id in !tabs.contains { $0.id == id } } }
        for id in gone { detach(id, tell: true) }
    }

    @MainActor
    private func handle(_ payload: RemotePayload) {
        guard let host else { return }
        switch payload {
        case .input(let tab, let bytes):
            host.remoteInput(Array(bytes), to: tab)
        case .output:
            return
        case let .upload(id, bytes):
            receivePiece(id, bytes)
        case .message(let message):
            switch message {
            case .attach(let tab):
                attach(tab)
            case .detach(let tab):
                detach(tab, tell: false)
                host.remoteFit(tab: tab, cols: 0, rows: 0, viewer: viewer)
            case let .uploadStart(id, tab, name, size):
                startUpload(id, tab: tab, name: name, size: size)
            case .uploadEnd(let id):
                finishUpload(id)
            case let .fit(tab, cols, rows):
                host.remoteFit(tab: tab, cols: cols, rows: rows, viewer: viewer)
                sendSizeIfChanged(tab)
            case .newSession(let folder):
                guard let tab = host.remoteNewSession(folder: folder) else {
                    send(.notice("A new session could not be started in that folder."))
                    return
                }
                update(sessions: host.remoteSessions, tabs: host.remoteTabs)
                attach(tab)
            case .open(let session):
                guard let tab = host.remoteOpen(session: session) else {
                    send(.notice("That session could not be opened."))
                    return
                }
                update(sessions: host.remoteSessions, tabs: host.remoteTabs)
                attach(tab)
            case .setStatus(let sessions, let status):
                host.remoteSetStatus(status, for: sessions)
            case .delete(let sessions):
                if let problem = host.remoteDelete(sessions: sessions) { send(.notice(problem)) }
                update(sessions: host.remoteSessions, tabs: host.remoteTabs)
            case .rename(let session, let name):
                host.remoteRename(session: session, to: name)
            case .ping:
                send(.pong)
            default:
                return
            }
        }
    }

    @MainActor
    private func attach(_ tab: UUID) {
        guard lock.withLock({ attached[tab] == nil }) else { return }
        guard let output = host?.remoteOutput(for: tab) else {
            send(.detached(tab: tab))
            return
        }
        // Subscribing under the lock keeps the replay and the live bytes in
        // order: nothing reaches the listener before the replay is sent.
        lock.lock()
        let size = output.terminalSize
        let feed = output.subscribe { [weak self] bytes in self?.forward(tab, bytes) }
        attached[tab] = (output, feed.id, (size.cols, size.rows))
        send(.attached(tab: tab, cols: size.cols, rows: size.rows))
        for start in stride(from: 0, to: feed.replay.count, by: Self.chunk) {
            let slice = feed.replay[start..<min(start + Self.chunk, feed.replay.count)]
            channel.send(RemotePayload.output(tab: tab, bytes: Data(slice)).encoded())
        }
        lock.unlock()
    }

    // MARK: Files from the phone

    @MainActor
    private func startUpload(_ id: UUID, tab: UUID, name: String, size: Int) {
        guard size <= Self.maxUpload else {
            send(.uploadFailed(id: id, reason: "That file is too big to send (the limit is 25 MB)."))
            return
        }
        let partial = uploads.appendingPathComponent(".partial")
        try? FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let file = partial.appendingPathComponent(id.uuidString)
        guard FileManager.default.createFile(atPath: file.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: file) else {
            send(.uploadFailed(id: id, reason: "The Mac could not save the file."))
            return
        }
        incoming[id] = Incoming(tab: tab, name: name, size: size, received: 0, file: file, handle: handle)
    }

    @MainActor
    private func receivePiece(_ id: UUID, _ bytes: Data) {
        guard var upload = incoming[id] else { return }
        upload.received += bytes.count
        guard upload.received <= upload.size else {
            abandon(id, reason: "The file arrived damaged. Try sending it again.")
            return
        }
        upload.handle.write(bytes)
        incoming[id] = upload
    }

    @MainActor
    private func finishUpload(_ id: UUID) {
        guard let upload = incoming.removeValue(forKey: id) else { return }
        try? upload.handle.close()
        guard upload.received == upload.size else {
            try? FileManager.default.removeItem(at: upload.file)
            send(.uploadFailed(id: id, reason: "The file arrived incomplete. Try sending it again."))
            return
        }
        let destination = uploads.appendingPathComponent(Self.savedName(upload.name))
        do {
            try FileManager.default.moveItem(at: upload.file, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: upload.file)
            send(.uploadFailed(id: id, reason: "The Mac could not save the file."))
            return
        }
        guard host?.remoteAttach(file: destination, to: upload.tab) == true else {
            send(.uploadFailed(id: id, reason: "That tab is no longer open on the Mac."))
            return
        }
        send(.uploaded(id: id, name: upload.name))
    }

    @MainActor
    private func abandon(_ id: UUID, reason: String) {
        guard let upload = incoming.removeValue(forKey: id) else { return }
        try? upload.handle.close()
        try? FileManager.default.removeItem(at: upload.file)
        send(.uploadFailed(id: id, reason: reason))
    }

    @MainActor
    private func dropUploads() {
        for id in Array(incoming.keys) {
            guard let upload = incoming.removeValue(forKey: id) else { continue }
            try? upload.handle.close()
            try? FileManager.default.removeItem(at: upload.file)
        }
    }

    /// A safe, unique file name: the phone's name for it (no folders, no
    /// leading dot) after the time it arrived, so files never overwrite each other.
    static func savedName(_ name: String, now: Date = Date()) -> String {
        var clean = (name as NSString).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { clean = "file" }
        if clean.count > 100 {
            let ext = (clean as NSString).pathExtension
            clean = String(clean.prefix(90)) + (ext.isEmpty ? "" : ".\(ext)")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: now))-\(UUID().uuidString.prefix(4))-\(clean)"
    }

    /// Tells the phone about a new size now, rather than with the next
    /// output, which an idle program may not send for a while.
    private func sendSizeIfChanged(_ tab: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = attached[tab] else { return }
        let size = entry.output.terminalSize
        guard size != entry.size else { return }
        attached[tab]?.size = (size.cols, size.rows)
        send(.resized(tab: tab, cols: size.cols, rows: size.rows))
    }

    private func forward(_ tab: UUID, _ bytes: ArraySlice<UInt8>) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = attached[tab] else { return }
        let size = entry.output.terminalSize
        if size != entry.size {
            attached[tab]?.size = (size.cols, size.rows)
            send(.resized(tab: tab, cols: size.cols, rows: size.rows))
        }
        channel.send(RemotePayload.output(tab: tab, bytes: Data(bytes)).encoded())
    }

    private func detach(_ tab: UUID, tell: Bool) {
        let entry = lock.withLock { attached.removeValue(forKey: tab) }
        entry?.output.unsubscribe(entry!.feed)
        if tell, entry != nil { send(.detached(tab: tab)) }
    }

    private func detachAll() {
        let all = lock.withLock { () -> [UUID] in Array(attached.keys) }
        all.forEach { detach($0, tell: false) }
    }
}
