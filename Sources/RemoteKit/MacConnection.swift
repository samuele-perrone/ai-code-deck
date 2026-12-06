import Combine
import Foundation

public enum UploadResult {
    case success(String)
    case failure(String)
}

/// What a Mac sends that concerns a terminal rather than the lists.
public enum TerminalEvent {
    case attached(cols: Int, rows: Int)
    case resized(cols: Int, rows: Int)
    case detached
    case output(Data)
}

/// One linked Mac, seen from an iPhone, an iPad or another Mac: keeps a
/// connection to it while wanted, reconnecting when it drops, and holds the
/// Mac's sessions and tabs.
@MainActor
public final class MacConnection: ObservableObject, Identifiable {
    public enum State: Equatable {
        case offline(String?)
        case connecting
        case connected(RemoteRoute)
    }

    @Published public var mac: LinkedMac
    @Published public private(set) var state: State = .offline(nil)
    @Published public private(set) var sessions: [RemoteSession] = []
    @Published public private(set) var tabs: [RemoteTab] = []
    /// Set once the lists have arrived on the current connection.
    @Published public private(set) var synced = false

    /// The Mac's id, which never changes.
    public nonisolated let id: String

    /// Called on connecting, so the phone can re-attach its terminals.
    public var onConnected: (() -> Void)?
    public var onTerminal: ((UUID, TerminalEvent) -> Void)?
    public var onNotice: ((String) -> Void)?
    /// A file sent to the Mac was attached (its name) or refused (why).
    public var onUpload: ((UUID, UploadResult) -> Void)?
    /// Called once when linking succeeds or fails.
    private var linkResult: ((Result<Void, Error>) -> Void)?

    private let identity: DeviceIdentity
    private let phoneName: () -> String
    private var connector: MacConnector?
    private var channel: SecureChannel?
    private var wanted = false
    private var retryDelay: TimeInterval = 1
    private var retryTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var lastHeard = Date()
    private var generation = 0

    public init(mac: LinkedMac, identity: DeviceIdentity, phoneName: @escaping () -> String) {
        self.mac = mac
        self.id = mac.id
        self.identity = identity
        self.phoneName = phoneName
    }

    /// Folders this Mac's sessions ran in, most recent first: where a new
    /// session is most likely wanted.
    public var recentFolders: [String] {
        var seen = Set<String>()
        return sessions.sorted { $0.modified > $1.modified }
            .map(\.folder)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(8)
            .map { $0 }
    }

    public var isConnected: Bool { if case .connected = state { return true } else { return false } }

    /// Links with a freshly scanned invite, then stays connected.
    public func link(_ invite: LinkInvite, result: @escaping (Result<Void, Error>) -> Void) {
        linkResult = result
        wanted = true
        connect(linking: invite)
    }

    public func start() {
        guard !wanted else { return }
        wanted = true
        retryDelay = 1
        connect(linking: nil)
    }

    public func stop() {
        wanted = false
        retryTask?.cancel()
        teardown()
        state = .offline(nil)
    }

    /// Reconnects now instead of waiting out the back-off.
    public func retryNow() {
        guard wanted, !isConnected, state != .connecting else { return }
        retryTask?.cancel()
        retryDelay = 1
        connect(linking: nil)
    }

    public func send(_ message: RemoteMessage) { send(.message(message)) }

    public func send(_ payload: RemotePayload) {
        channel?.send(payload.encoded())
    }

    // MARK: Connecting

    private func connect(linking: LinkInvite?) {
        teardown()
        generation += 1
        let current = generation
        state = .connecting
        let connector = MacConnector(address: mac.address, identity: identity, phoneName: phoneName(), linking: linking)
        self.connector = connector
        connector.start(onPayload: { [weak self] data in
            guard let payload = RemotePayload(data) else { return }
            // The main queue keeps terminal bytes in the order they came.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.handle(payload)
                }
            }
        }, onClose: { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.dropped(nil)
                }
            }
        }, completion: { [weak self] result in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                switch result {
                case .success(let connected):
                    self.channel = connected.channel
                    self.state = .connected(connected.route)
                    self.retryDelay = 1
                    self.lastHeard = Date()
                    self.startPinging(current)
                    self.linkResult?(.success(()))
                    self.linkResult = nil
                    self.onConnected?()
                case .failure(let error):
                    if let link = self.linkResult {
                        self.linkResult = nil
                        self.wanted = false
                        self.teardown()
                        self.state = .offline(nil)
                        link(.failure(error))
                    } else {
                        self.dropped(Self.describe(error))
                    }
                }
            } }
        })
    }

    private func dropped(_ reason: String?) {
        teardown()
        state = .offline(reason)
        guard wanted else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.wanted, !self.isConnected else { return }
            self.connect(linking: nil)
        }
    }

    private func teardown() {
        generation += 1
        pingTask?.cancel()
        pingTask = nil
        connector?.cancel()
        connector = nil
        channel = nil
        synced = false
    }

    /// Pings every 20 seconds and gives up on a connection silent for a minute,
    /// which is how a network change shows up.
    private func startPinging(_ current: Int) {
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled, self.generation == current else { return }
                if Date().timeIntervalSince(self.lastHeard) > 60 {
                    self.dropped("The Mac stopped answering.")
                    return
                }
                self.send(.ping)
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? SecureChannel.ChannelError, error == .refused {
            return "The Mac refused this device. Link it again from the Mac's Settings."
        }
        return "Can't reach the Mac. Is it awake, with Remote Access on?"
    }

    public static func describeLinkFailure(_ error: Error) -> String {
        if let error = error as? SecureChannel.ChannelError, error == .refused {
            return "The Mac refused the code. Codes work once and for 10 minutes: show a new one and scan again."
        }
        return "Can't reach the Mac. Check that Remote Access is on and the code is still showing."
    }

    // MARK: Receiving

    private func handle(_ payload: RemotePayload) {
        lastHeard = Date()
        switch payload {
        case .message(let message):
            switch message {
            case .hello(let macName, _):
                if !macName.isEmpty, macName != mac.name { mac.name = macName }
            case .sessions(let list):
                sessions = list
                synced = true
            case .tabs(let list):
                tabs = list
            case let .attached(tab, cols, rows):
                onTerminal?(tab, .attached(cols: cols, rows: rows))
            case let .resized(tab, cols, rows):
                onTerminal?(tab, .resized(cols: cols, rows: rows))
            case .detached(let tab):
                onTerminal?(tab, .detached)
            case .notice(let text):
                onNotice?(text)
            case let .uploaded(id, name):
                onUpload?(id, .success(name))
            case let .uploadFailed(id, reason):
                onUpload?(id, .failure(reason))
            case .ping:
                send(.pong)
            default:
                break
            }
        case let .output(tab, bytes):
            onTerminal?(tab, .output(bytes))
        case .input, .upload:
            break
        }
    }
}
