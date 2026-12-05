import Foundation
import Network

/// How a phone reached a Mac.
public enum RemoteRoute: String, Codable, Sendable {
    /// Directly, on the same network.
    case local
    /// Through the relay.
    case relay
}

/// Where a linked Mac can be found, from its QR code.
public struct MacAddress: Codable, Equatable, Sendable {
    public var macId: String
    public var macKey: Data
    /// "host:port" addresses to try directly.
    public var direct: [String]
    public var relay: String?
    public var relayKey: String?

    public init(macId: String, macKey: Data, direct: [String], relay: String?, relayKey: String?) {
        self.macId = macId
        self.macKey = macKey
        self.direct = direct
        self.relay = relay
        self.relayKey = relayKey
    }

    public init(invite: LinkInvite) {
        self.init(macId: invite.macId, macKey: invite.macKey, direct: invite.direct,
                  relay: invite.relay, relayKey: invite.relayKey)
    }
}

/// Connects a phone to one Mac, trying the nearby routes first: the Mac's
/// Bonjour service and the addresses from its QR code. If none of them has
/// answered after `relayDelay`, or all have failed, the relay is tried as
/// well. The first route whose encrypted handshake completes wins and the
/// others are closed.
public final class MacConnector: @unchecked Sendable {
    public struct Connected: @unchecked Sendable {
        public let channel: SecureChannel
        public let route: RemoteRoute
    }

    public enum ConnectError: Error, Equatable {
        /// No route answered in time.
        case unreachable
    }

    public static let defaultRelayDelay: TimeInterval = 1
    /// A nearby address that has not completed the handshake by then is given up.
    static let directTimeout: TimeInterval = 3
    static let overallTimeout: TimeInterval = 20

    private let address: MacAddress
    private let identity: DeviceIdentity
    private let phoneName: String
    private let linking: LinkInvite?
    private let browse: Bool
    private let relayDelay: TimeInterval
    private let queue = DispatchQueue(label: "RemoteKit.connector")

    private var candidates: [UUID: (channel: SecureChannel, route: RemoteRoute)] = [:]
    private var tried: Set<String> = []
    private var browser: NWBrowser?
    private var relayStarted = false
    private var started = Date()
    private var finished = false
    private var winner: UUID?
    private var lastError: Error?
    private var onPayload: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var completion: (@Sendable (Result<Connected, Error>) -> Void)?

    /// `linking` is the freshly scanned invite when this connection links the
    /// phone. `browse` looks for the Mac with Bonjour (tests turn it off).
    public init(address: MacAddress, identity: DeviceIdentity, phoneName: String, linking: LinkInvite? = nil,
                browse: Bool = true, relayDelay: TimeInterval = MacConnector.defaultRelayDelay) {
        self.address = address
        self.identity = identity
        self.phoneName = phoneName
        self.linking = linking
        self.browse = browse
        self.relayDelay = relayDelay
    }

    /// `completion` is called once, with the winning channel or the reason
    /// nothing worked. After success, `onPayload` and `onClose` are the
    /// channel's.
    public func start(onPayload: @escaping @Sendable (Data) -> Void,
                      onClose: @escaping @Sendable (Error?) -> Void,
                      completion: @escaping @Sendable (Result<Connected, Error>) -> Void) {
        queue.async { [self] in
            self.onPayload = onPayload
            self.onClose = onClose
            self.completion = completion
            started = Date()
            for entry in address.direct { tryDirect(entry) }
            if browse { startBrowsing() }
            if address.direct.isEmpty && !browse {
                startRelay()
            } else {
                queue.asyncAfter(deadline: .now() + relayDelay) { [weak self] in self?.startRelay() }
            }
            queue.asyncAfter(deadline: .now() + Self.overallTimeout) { [weak self] in
                self?.fail(self?.lastError ?? ConnectError.unreachable)
            }
        }
    }

    /// Stops trying, or closes the connection once made.
    public func cancel() {
        queue.async { [self] in
            let channels = candidates.values.map(\.channel)
            candidates = [:]
            browser?.cancel()
            browser = nil
            let wasConnected = winner != nil
            finished = true
            winner = nil
            completion = nil
            onPayload = nil
            if !wasConnected { onClose = nil }
            channels.forEach { $0.close() }
        }
    }

    // MARK: Routes

    private func tryDirect(_ entry: String) {
        guard let colon = entry.lastIndex(of: ":"), let port = NWEndpoint.Port(String(entry[entry.index(after: colon)...])) else { return }
        let host = String(entry[..<colon])
        connect(to: .hostPort(host: NWEndpoint.Host(host), port: port))
    }

    private func connect(to endpoint: NWEndpoint) {
        let key = "\(endpoint)"
        guard !finished, !tried.contains(key) else { return }
        tried.insert(key)
        let connection = NWConnection(to: endpoint, using: .tcp)
        let id = attempt(StreamTransport(connection: connection, queue: DispatchQueue(label: "RemoteKit.connector.direct")), route: .local)
        queue.asyncAfter(deadline: .now() + Self.directTimeout) { [weak self] in
            guard let self, self.winner != id, let candidate = self.candidates[id] else { return }
            candidate.channel.close()
        }
    }

    private func startBrowsing() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_aicodedeck._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            for result in results {
                guard case .bonjour(let txt) = result.metadata, txt["mac"] == self.address.macId else { continue }
                self.connect(to: result.endpoint)
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func startRelay() {
        guard !finished, !relayStarted, let relay = address.relay.flatMap(URL.init(string:)),
              let key = address.relayKey else { return }
        relayStarted = true
        let url = RelayCredentials.phoneURL(relay: relay, macId: address.macId)
        attempt(WebSocketTransport(url: url, token: key), route: .relay)
    }

    @discardableResult
    private func attempt(_ transport: FrameTransport, route: RemoteRoute) -> UUID {
        let id = UUID()
        let channel = SecureChannel(transport: transport, role: .client(
            identity: identity, name: phoneName, macId: address.macId, macKey: address.macKey, linking: linking))
        candidates[id] = (channel, route)
        // Every callback goes through the queue, in the order the channel
        // gives them, so payloads after the handshake follow the winner.
        channel.start(onReady: { [weak self] _ in self?.queue.async { self?.ready(id) } },
                      onPayload: { [weak self] data in self?.queue.async { self?.payload(id, data) } },
                      onClose: { [weak self] error in self?.queue.async { self?.closed(id, error) } })
        return id
    }

    // MARK: Outcomes

    private func ready(_ id: UUID) {
        guard let candidate = candidates[id] else { return }
        guard !finished else {
            candidates[id] = nil
            candidate.channel.close()
            return
        }
        finished = true
        winner = id
        browser?.cancel()
        browser = nil
        for (other, loser) in candidates where other != id { loser.channel.close() }
        candidates = [id: candidate]
        let done = completion
        completion = nil
        done?(.success(Connected(channel: candidate.channel, route: candidate.route)))
    }

    private func payload(_ id: UUID, _ data: Data) {
        guard id == winner else { return }
        onPayload?(data)
    }

    private func closed(_ id: UUID, _ error: Error?) {
        guard candidates.removeValue(forKey: id) != nil else { return }
        if id == winner {
            winner = nil
            let handler = onClose
            onClose = nil
            onPayload = nil
            handler?(error)
            return
        }
        guard !finished else { return }
        // A refusal says more than a timeout on another route.
        if lastError == nil || error as? SecureChannel.ChannelError == .refused { lastError = error }
        guard candidates.isEmpty else { return }
        if !relayStarted, address.relay != nil {
            startRelay()
        } else if relayStarted || address.relay == nil {
            // Bonjour may still turn the Mac up, but only shortly after starting.
            let grace = relayDelay + 2 - Date().timeIntervalSince(started)
            if !browse || grace <= 0 {
                fail(lastError ?? ConnectError.unreachable)
            } else {
                queue.asyncAfter(deadline: .now() + grace) { [weak self] in
                    guard let self, self.candidates.isEmpty else { return }
                    self.fail(self.lastError ?? ConnectError.unreachable)
                }
            }
        }
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        browser = nil
        let channels = candidates.values.map(\.channel)
        candidates = [:]
        channels.forEach { $0.close() }
        let done = completion
        completion = nil
        onPayload = nil
        onClose = nil
        done?(.failure(error))
    }
}
