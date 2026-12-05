import CryptoKit
import Foundation

/// The secrets a Mac uses with the relay, derived from its long-term key so
/// nothing extra has to be stored. Neither is used for the end-to-end
/// encryption; they only decide who the relay lets in.
public struct RelayCredentials: Sendable, Equatable {
    /// Proves to the relay that this is the Mac that owns its room. Never leaves the Mac.
    public let macToken: String
    /// Given to phones in the QR code; the relay lets phones holding it into the room.
    public let phoneKey: String

    public init(identity: DeviceIdentity) {
        func derive(_ label: String) -> String {
            let key = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: identity.rawRepresentation),
                info: Data("aicodedeck relay \(label)".utf8), outputByteCount: 32)
            return key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        }
        macToken = derive("mac token")
        phoneKey = derive("phone key")
    }

    /// What the relay stores to check phones against.
    public var phoneKeyHash: String { RelayCredentials.hash(phoneKey) }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func macURL(relay: URL, macId: String) -> URL { webSocket(relay).appendingPathComponent("v1/mac/\(macId)") }
    public static func phoneURL(relay: URL, macId: String) -> URL { webSocket(relay).appendingPathComponent("v1/phone/\(macId)") }

    /// The relay is configured as an https (or http, locally) address; its
    /// WebSockets use the matching wss/ws scheme.
    static func webSocket(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        switch components.scheme {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: break
        }
        return components.url ?? url
    }
}

/// The relay's connection-level messages on the Mac's socket.
enum RelayFrame {
    static let open: UInt8 = 1
    static let data: UInt8 = 2
    static let close: UInt8 = 3

    static func make(_ type: UInt8, _ conn: UInt32, _ payload: Data = Data()) -> Data {
        var out = Data([type])
        withUnsafeBytes(of: conn.bigEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    static func parse(_ data: Data) -> (type: UInt8, conn: UInt32, payload: Data)? {
        guard data.count >= 5 else { return nil }
        let bytes = [UInt8](data.prefix(5))
        let conn = UInt32(bytes[1]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 8 | UInt32(bytes[4])
        return (bytes[0], conn, Data(data.dropFirst(5)))
    }
}

/// A phone's connection to a Mac through the relay: each WebSocket message is
/// one frame of the secure channel.
public final class WebSocketTransport: FrameTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let session: URLSession
    private let queue = DispatchQueue(label: "RemoteKit.websocket")
    private var onFrame: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var closed = false

    public init(url: URL, token: String) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        session = URLSession(configuration: .ephemeral)
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = StreamTransport.maxFrame + 16
    }

    public func start(onFrame: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            self.onFrame = onFrame
            self.onClose = onClose
            task.resume()
            receive()
        }
    }

    private func receive() {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(.data(let data)):
                    self.onFrame?(data)
                    self.receive()
                case .success:
                    self.receive()
                case .failure(let error):
                    self.finish(error)
                }
            }
        }
    }

    public func send(_ frame: Data) {
        task.send(.data(frame)) { [weak self] error in
            if let error { self?.queue.async { self?.finish(error) } }
        }
    }

    public func close() {
        queue.async { [self] in finish(nil) }
    }

    private func finish(_ error: Error?) {
        guard !closed else { return }
        closed = true
        task.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
        let handler = onClose
        onFrame = nil
        onClose = nil
        handler?(error)
    }
}

/// The Mac's side of the relay: one WebSocket to its room, carrying any number
/// of phone connections. Each phone that arrives becomes a `FrameTransport`
/// handed to `onConnection`, exactly like a direct connection. Reconnects by
/// itself, backing off up to a minute, until stopped.
public final class RelayHub: @unchecked Sendable {
    public typealias StateHandler = @Sendable (_ connected: Bool) -> Void

    private let url: URL
    private let credentials: RelayCredentials
    private let queue = DispatchQueue(label: "RemoteKit.relay-hub")
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var connections: [UInt32: RelayedTransport] = [:]
    private var running = false
    private var retryDelay: TimeInterval = 1
    private var pingTimer: DispatchSourceTimer?
    private var generation = 0
    private let onConnection: @Sendable (FrameTransport) -> Void
    private let onState: StateHandler

    public init(relay: URL, macId: String, credentials: RelayCredentials,
                onConnection: @escaping @Sendable (FrameTransport) -> Void,
                onState: @escaping StateHandler = { _ in }) {
        self.url = RelayCredentials.macURL(relay: relay, macId: macId)
        self.credentials = credentials
        self.onConnection = onConnection
        self.onState = onState
    }

    public func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            connect()
        }
    }

    public func stop() {
        queue.async { [self] in
            running = false
            disconnect()
        }
    }

    private func connect() {
        generation += 1
        let current = generation
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.macToken)", forHTTPHeaderField: "Authorization")
        request.setValue(credentials.phoneKeyHash, forHTTPHeaderField: "X-Phone-Key-Hash")
        request.timeoutInterval = 15
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = StreamTransport.maxFrame + 32
        self.session = session
        self.task = task
        task.resume()
        receive(task, generation: current)

        // A ping both keeps the socket open through idle periods and shows
        // that the room accepted the Mac (it answers "pong").
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 25)
        timer.setEventHandler { [weak task] in task?.send(.string("ping")) { _ in } }
        timer.resume()
        pingTimer = timer
    }

    private func receive(_ task: URLSessionWebSocketTask, generation current: Int) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard current == self.generation else { return }
                switch result {
                case .success(let message):
                    self.markConnected()
                    if case .data(let data) = message { self.handle(data) }
                    self.receive(task, generation: current)
                case .failure:
                    self.connectionLost()
                }
            }
        }
    }

    private func markConnected() {
        if retryDelay != 1 || !reportedConnected {
            retryDelay = 1
            reportedConnected = true
            onState(true)
        }
    }

    private var reportedConnected = false

    private func handle(_ data: Data) {
        guard let frame = RelayFrame.parse(data) else { return }
        switch frame.type {
        case RelayFrame.open:
            let transport = RelayedTransport(conn: frame.conn, hub: self)
            connections[frame.conn] = transport
            onConnection(transport)
        case RelayFrame.data:
            connections[frame.conn]?.deliver(frame.payload)
        case RelayFrame.close:
            connections.removeValue(forKey: frame.conn)?.remoteClosed()
        default:
            break
        }
    }

    private func connectionLost() {
        disconnect()
        guard running else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running, self.task == nil else { return }
            self.connect()
        }
    }

    private func disconnect() {
        generation += 1
        pingTimer?.cancel()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        task = nil
        session = nil
        let open = connections
        connections = [:]
        open.values.forEach { $0.remoteClosed() }
        if reportedConnected {
            reportedConnected = false
            onState(false)
        }
    }

    fileprivate func send(_ type: UInt8, conn: UInt32, payload: Data = Data()) {
        queue.async { [self] in
            if type == RelayFrame.close { connections[conn] = nil }
            task?.send(.data(RelayFrame.make(type, conn, payload))) { _ in }
        }
    }
}

/// One phone's connection, carried inside the Mac's relay socket.
final class RelayedTransport: FrameTransport, @unchecked Sendable {
    private let conn: UInt32
    private weak var hub: RelayHub?
    private let queue = DispatchQueue(label: "RemoteKit.relayed")
    private var onFrame: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var pending: [Data] = []
    private var closed = false

    init(conn: UInt32, hub: RelayHub) {
        self.conn = conn
        self.hub = hub
    }

    func start(onFrame: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            guard !closed else { return onClose(TransportError.closed) }
            self.onFrame = onFrame
            self.onClose = onClose
            let backlog = pending
            pending = []
            backlog.forEach(onFrame)
        }
    }

    func send(_ frame: Data) {
        hub?.send(RelayFrame.data, conn: conn, payload: frame)
    }

    func close() {
        queue.async { [self] in
            guard !closed else { return }
            hub?.send(RelayFrame.close, conn: conn)
            finish()
        }
    }

    func deliver(_ frame: Data) {
        queue.async { [self] in
            guard !closed else { return }
            if let onFrame { onFrame(frame) } else { pending.append(frame) }
        }
    }

    func remoteClosed() {
        queue.async { [self] in finish() }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        let handler = onClose
        onFrame = nil
        onClose = nil
        handler?(nil)
    }
}
