import Foundation
import Network

/// Carries whole frames between two ends. The secure channel runs on top of
/// one; what is underneath (a direct TCP connection, the relay, an in-memory
/// pair in tests) does not matter to it.
///
/// Callbacks arrive on the transport's own serial queue, in order.
public protocol FrameTransport: AnyObject, Sendable {
    func start(onFrame: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void)
    func send(_ frame: Data)
    func close()
}

public enum TransportError: Error, Equatable {
    case frameTooLarge(Int)
    case closed
}

/// Frames over a Network.framework connection: a 4-byte big-endian length,
/// then the bytes.
public final class StreamTransport: FrameTransport, @unchecked Sendable {
    public static let maxFrame = 4 * 1024 * 1024

    public let connection: NWConnection
    private let queue: DispatchQueue
    private var onFrame: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var closed = false

    public init(connection: NWConnection, queue: DispatchQueue = DispatchQueue(label: "RemoteKit.stream")) {
        self.connection = connection
        self.queue = queue
    }

    public func start(onFrame: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            self.onFrame = onFrame
            self.onClose = onClose
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.readHeader()
                case .failed(let error): self?.finish(error)
                case .cancelled: self?.finish(nil)
                default: break
                }
            }
            if connection.state == .setup { connection.start(queue: queue) } else { readHeader() }
        }
    }

    public func send(_ frame: Data) {
        guard frame.count <= Self.maxFrame else { return }
        var header = UInt32(frame.count).bigEndian
        var packet = Data(bytes: &header, count: 4)
        packet.append(frame)
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            if let error { self?.queue.async { self?.finish(error) } }
        })
    }

    public func close() {
        queue.async { [self] in
            connection.cancel()
            finish(nil)
        }
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let error { return self.finish(error) }
            guard let data, data.count == 4 else { return self.finish(complete ? nil : TransportError.closed) }
            let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard length <= Self.maxFrame else { return self.finish(TransportError.frameTooLarge(length)) }
            if length == 0 {
                self.onFrame?(Data())
                return self.readHeader()
            }
            self.readBody(length)
        }
    }

    private func readBody(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let error { return self.finish(error) }
            guard let data, data.count == length else { return self.finish(complete ? nil : TransportError.closed) }
            self.onFrame?(data)
            self.readHeader()
        }
    }

    private func finish(_ error: Error?) {
        guard !closed else { return }
        closed = true
        let handler = onClose
        onFrame = nil
        onClose = nil
        connection.cancel()
        handler?(error)
    }
}

/// Two transports joined in memory, for tests.
public final class MemoryTransport: FrameTransport, @unchecked Sendable {
    private let queue = DispatchQueue(label: "RemoteKit.memory")
    private weak var peer: MemoryTransport?
    private var onFrame: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var pending: [Data] = []
    private var closed = false

    public static func pair() -> (MemoryTransport, MemoryTransport) {
        let a = MemoryTransport(), b = MemoryTransport()
        a.peer = b
        b.peer = a
        return (a, b)
    }

    public func start(onFrame: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            self.onFrame = onFrame
            self.onClose = onClose
            let backlog = pending
            pending = []
            backlog.forEach(onFrame)
        }
    }

    public func send(_ frame: Data) {
        peer?.deliver(frame)
    }

    /// Lets tests tamper with traffic in flight.
    public var intercept: (@Sendable (Data) -> Data?)?

    private func deliver(_ frame: Data) {
        queue.async { [self] in
            guard !closed else { return }
            guard let frame = peer?.intercept.map({ $0(frame) }) ?? frame else { return }
            if let onFrame { onFrame(frame) } else { pending.append(frame) }
        }
    }

    public func close() {
        queue.async { [self] in finish() }
        peer?.queue.async { [weak peer] in peer?.finish() }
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
