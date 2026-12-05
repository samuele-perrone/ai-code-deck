import Foundation

/// A session as the phone sees it.
public struct RemoteSession: Codable, Equatable, Identifiable, Sendable {
    /// The app's session key.
    public var id: String
    public var title: String
    /// The session's folder.
    public var folder: String
    /// "active", "completed" or "archived".
    public var status: String
    public var modified: Date
    public var links: [RemoteLink]
    /// Running in another terminal on the Mac, outside AI Code Deck.
    public var runningElsewhere: Bool

    public init(id: String, title: String, folder: String, status: String, modified: Date,
                links: [RemoteLink], runningElsewhere: Bool) {
        self.id = id; self.title = title; self.folder = folder; self.status = status
        self.modified = modified; self.links = links; self.runningElsewhere = runningElsewhere
    }
}

public struct RemoteLink: Codable, Equatable, Sendable {
    public var url: String
    public var title: String
    public init(url: String, title: String) { self.url = url; self.title = title }
}

/// An open tab on the Mac, in tab order.
public struct RemoteTab: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// The session key the tab is on.
    public var session: String
    public var title: String
    /// Claude is working (as opposed to waiting for you).
    public var busy: Bool
    /// Set when the process has stopped, with the reason.
    public var stopped: String?

    public init(id: UUID, session: String, title: String, busy: Bool, stopped: String?) {
        self.id = id; self.session = session; self.title = title; self.busy = busy; self.stopped = stopped
    }
}

/// Everything except terminal bytes. Both sides decode with the same type;
/// a message one side does not know fails to decode and is ignored.
public enum RemoteMessage: Codable, Equatable, Sendable {
    // Mac → phone
    case hello(macName: String, version: Int)
    case sessions([RemoteSession])
    case tabs([RemoteTab])
    /// Sent before the replay of a tab the phone attached to.
    case attached(tab: UUID, cols: Int, rows: Int)
    case resized(tab: UUID, cols: Int, rows: Int)
    /// A tab went away or could not be attached.
    case detached(tab: UUID)
    /// Something the phone asked for could not be done.
    case notice(String)
    /// A file from the phone was saved on the Mac and its path pasted into the tab.
    case uploaded(id: UUID, name: String)
    case uploadFailed(id: UUID, reason: String)

    // phone → Mac
    /// Resume a session in a tab (or select its tab) and attach to it.
    case open(session: String)
    /// Start a new session in a folder on the Mac, in a new tab, and attach to it.
    case newSession(folder: String)
    case attach(tab: UUID)
    case detach(tab: UUID)
    /// Size the tab's terminal for this phone while it is looking at it, so
    /// the program draws for the phone's screen. Zero columns gives the size
    /// back to the Mac. A Mac that does not know this keeps its own size.
    case fit(tab: UUID, cols: Int, rows: Int)
    /// Starts sending a file (a photo, a document) for a tab; its bytes follow
    /// as `RemotePayload.upload` pieces, then `uploadEnd`.
    case uploadStart(id: UUID, tab: UUID, name: String, size: Int)
    case uploadEnd(id: UUID)
    case setStatus(sessions: [String], status: String)
    /// Move sessions to the Trash on the Mac. The phone asks the user first.
    case delete(sessions: [String])
    case rename(session: String, name: String)

    // both ways
    case ping
    case pong
}

/// What travels inside one encrypted frame.
public enum RemotePayload: Equatable, Sendable {
    case message(RemoteMessage)
    /// Terminal bytes from a tab (Mac → phone).
    case output(tab: UUID, bytes: Data)
    /// Keystrokes for a tab (phone → Mac).
    case input(tab: UUID, bytes: Data)
    /// A piece of a file being sent (phone → Mac), after `uploadStart`.
    case upload(id: UUID, bytes: Data)

    /// The size of the pieces a file is sent in.
    public static let uploadPiece = 256 * 1024

    private enum Kind: UInt8 { case message = 0, output = 1, input = 2, upload = 3 }

    public func encoded() -> Data {
        switch self {
        case .message(let message):
            return Data([Kind.message.rawValue]) + ((try? JSONEncoder().encode(message)) ?? Data())
        case let .output(tab, bytes):
            return Data([Kind.output.rawValue]) + tab.data + bytes
        case let .input(tab, bytes):
            return Data([Kind.input.rawValue]) + tab.data + bytes
        case let .upload(id, bytes):
            return Data([Kind.upload.rawValue]) + id.data + bytes
        }
    }

    public init?(_ data: Data) {
        guard let first = data.first, let kind = Kind(rawValue: first) else { return nil }
        let body = data.dropFirst()
        switch kind {
        case .message:
            guard let message = try? JSONDecoder().decode(RemoteMessage.self, from: Data(body)) else { return nil }
            self = .message(message)
        case .output, .input, .upload:
            guard body.count >= 16, let id = UUID(data: Data(body.prefix(16))) else { return nil }
            let bytes = Data(body.dropFirst(16))
            switch kind {
            case .output: self = .output(tab: id, bytes: bytes)
            case .input: self = .input(tab: id, bytes: bytes)
            default: self = .upload(id: id, bytes: bytes)
            }
        }
    }
}

extension UUID {
    var data: Data { withUnsafeBytes(of: uuid) { Data($0) } }

    init?(data: Data) {
        guard data.count == 16 else { return nil }
        var raw: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &raw) { $0.copyBytes(from: data) }
        self.init(uuid: raw)
    }
}
