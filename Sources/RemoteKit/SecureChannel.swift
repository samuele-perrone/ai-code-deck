import CryptoKit
import Foundation

/// An end-to-end encrypted, authenticated channel between a phone and a Mac,
/// over any `FrameTransport`.
///
/// Handshake (two plaintext frames, then encrypted confirmations):
/// 1. phone → Mac: `ClientHello` with the phone's long-term public key, a
///    fresh ephemeral key, and, when linking, a proof made with the QR secret.
/// 2. Mac → phone: `ServerHello` with the Mac's fresh ephemeral key.
/// Both sides then derive the session keys from three Diffie-Hellman results:
/// ephemeral·ephemeral, Mac long-term·phone ephemeral, and Mac ephemeral·phone
/// long-term, salted with a hash of both hellos. Only the real Mac and a phone
/// holding a linked key can compute them, and a later key leak does not expose
/// past traffic. Each side then sends an encrypted confirmation; a frame that
/// does not decrypt ends the connection.
///
/// After that every frame is ChaCha20-Poly1305 with a per-direction counter as
/// the nonce, so replayed, reordered or altered frames are refused.
public final class SecureChannel: @unchecked Sendable {
    public static let protocolVersion = 1
    static let handshakeTimeout: TimeInterval = 10

    public struct ClientHello: Codable, Sendable {
        public var v: Int
        public var macId: String
        public var key: Data
        public var ephemeral: Data
        public var name: String
        /// Present only when linking with a fresh QR code.
        public var proof: Data?
    }

    struct ServerHello: Codable {
        var v: Int
        var macId: String
        var ephemeral: Data
    }

    public enum Role: Sendable {
        /// The phone. `linking` is set when this connection links using a
        /// freshly scanned QR code.
        case client(identity: DeviceIdentity, name: String, macId: String, macKey: Data, linking: LinkInvite?)
        /// The Mac. `authorize` decides whether the phone may connect: it is
        /// linked already, or its proof matches an open invite.
        case server(identity: DeviceIdentity, macId: String, authorize: @Sendable (ClientHello) -> Bool)
    }

    public enum ChannelError: Error, Equatable {
        case badHandshake
        case refused
        case decryptFailed
        case timeout
    }

    public struct Peer: Sendable {
        /// The other side's long-term public key.
        public var key: Data
        /// The phone's name (on the Mac side); empty on the phone side.
        public var name: String
    }

    private let transport: FrameTransport
    private let role: Role
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private let lock = NSLock()

    private enum State { case idle, waitingServerHello(Data), waitingClientHello, waitingConfirm, ready, closed }
    private var state: State = .idle
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private var peer: Peer?

    private var onReady: (@Sendable (Peer) -> Void)?
    private var onPayload: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?

    private static let confirmation = Data("aicodedeck ready".utf8)

    public init(transport: FrameTransport, role: Role) {
        self.transport = transport
        self.role = role
    }

    public func start(onReady: @escaping @Sendable (Peer) -> Void,
                      onPayload: @escaping @Sendable (Data) -> Void,
                      onClose: @escaping @Sendable (Error?) -> Void) {
        lock.withLock {
            self.onReady = onReady
            self.onPayload = onPayload
            self.onClose = onClose
        }
        transport.start(onFrame: { [weak self] in self?.received($0) },
                        onClose: { [weak self] in self?.finish($0 ?? TransportError.closed) })

        switch role {
        case let .client(identity, name, macId, _, linking):
            let hello = ClientHello(
                v: Self.protocolVersion, macId: macId, key: identity.publicKey,
                ephemeral: ephemeral.publicKey.rawRepresentation, name: name,
                proof: linking?.proof(phoneKey: identity.publicKey, ephemeral: ephemeral.publicKey.rawRepresentation))
            let bytes = (try? JSONEncoder().encode(hello)) ?? Data()
            lock.withLock { state = .waitingServerHello(bytes) }
            transport.send(bytes)
        case .server:
            lock.withLock { state = .waitingClientHello }
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + Self.handshakeTimeout) { [weak self] in
            guard let self else { return }
            let done = self.lock.withLock { if case .ready = self.state { return true }; if case .closed = self.state { return true }; return false }
            if !done { self.fail(.timeout) }
        }
    }

    /// Sends one encrypted payload. Ignored until the channel is ready.
    public func send(_ payload: Data) {
        let frame: Data? = lock.withLock {
            guard case .ready = state, let key = sendKey else { return nil }
            return seal(payload, key: key, counter: &sendCounter)
        }
        if let frame { transport.send(frame) }
    }

    public func close() {
        finish(nil)
    }

    // MARK: Receiving

    private func received(_ frame: Data) {
        let current = lock.withLock { state }
        switch current {
        case .waitingClientHello:
            serverReceivedHello(frame)
        case .waitingServerHello(let clientHello):
            clientReceivedHello(frame, clientHello: clientHello)
        case .waitingConfirm:
            guard let payload = open(frame), payload == Self.confirmation else { return fail(.badHandshake) }
            becomeReady(sendConfirmation: isServer)
        case .ready:
            guard let payload = open(frame) else { return fail(.decryptFailed) }
            lock.withLock { onPayload }?(payload)
        case .idle, .closed:
            return
        }
    }

    private var isServer: Bool { if case .server = role { return true }; return false }

    private func serverReceivedHello(_ frame: Data) {
        guard case let .server(identity, macId, authorize) = role,
              let hello = try? JSONDecoder().decode(ClientHello.self, from: frame),
              hello.v == Self.protocolVersion, hello.macId == macId,
              let phoneKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: hello.key),
              let phoneEphemeral = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: hello.ephemeral)
        else { return fail(.badHandshake) }
        guard authorize(hello) else { return fail(.refused) }

        let reply = ServerHello(v: Self.protocolVersion, macId: macId, ephemeral: ephemeral.publicKey.rawRepresentation)
        guard let replyBytes = try? JSONEncoder().encode(reply),
              let ee = try? ephemeral.sharedSecretFromKeyAgreement(with: phoneEphemeral),
              let se = try? identity.privateKey.sharedSecretFromKeyAgreement(with: phoneEphemeral),
              let es = try? ephemeral.sharedSecretFromKeyAgreement(with: phoneKey)
        else { return fail(.badHandshake) }

        let keys = Self.deriveKeys([ee, se, es], salt: frame + replyBytes)
        lock.withLock {
            receiveKey = keys.clientToServer
            sendKey = keys.serverToClient
            peer = Peer(key: hello.key, name: hello.name)
            state = .waitingConfirm
        }
        transport.send(replyBytes)
    }

    private func clientReceivedHello(_ frame: Data, clientHello: Data) {
        guard case let .client(identity, _, macId, macKeyData, _) = role,
              let hello = try? JSONDecoder().decode(ServerHello.self, from: frame),
              hello.v == Self.protocolVersion, hello.macId == macId,
              let macKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: macKeyData),
              let macEphemeral = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: hello.ephemeral),
              let ee = try? ephemeral.sharedSecretFromKeyAgreement(with: macEphemeral),
              let se = try? ephemeral.sharedSecretFromKeyAgreement(with: macKey),
              let es = try? identity.privateKey.sharedSecretFromKeyAgreement(with: macEphemeral)
        else { return fail(.badHandshake) }

        let keys = Self.deriveKeys([ee, se, es], salt: clientHello + frame)
        let confirm: Data = lock.withLock {
            sendKey = keys.clientToServer
            receiveKey = keys.serverToClient
            peer = Peer(key: macKeyData, name: "")
            state = .waitingConfirm
            return seal(Self.confirmation, key: keys.clientToServer, counter: &sendCounter)
        }
        transport.send(confirm)
    }

    private func becomeReady(sendConfirmation: Bool) {
        let (handler, peer, confirm): ((@Sendable (Peer) -> Void)?, Peer?, Data?) = lock.withLock {
            var confirm: Data?
            if sendConfirmation, let key = sendKey {
                confirm = seal(Self.confirmation, key: key, counter: &sendCounter)
            }
            state = .ready
            return (onReady, self.peer, confirm)
        }
        if let confirm { transport.send(confirm) }
        if let peer { handler?(peer) }
    }

    // MARK: Crypto

    static func deriveKeys(_ secrets: [SharedSecret], salt: Data) -> (clientToServer: SymmetricKey, serverToClient: SymmetricKey) {
        var material = Data()
        for secret in secrets { secret.withUnsafeBytes { material.append(contentsOf: $0) } }
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: material),
            salt: Data(SHA256.hash(data: salt)),
            info: Data("aicodedeck v1 session keys".utf8),
            outputByteCount: 64)
        let bytes = derived.withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: bytes.prefix(32)), SymmetricKey(data: bytes.suffix(32)))
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    /// Must be called with the lock held.
    private func seal(_ payload: Data, key: SymmetricKey, counter: inout UInt64) -> Data {
        let box = try! ChaChaPoly.seal(payload, using: key, nonce: Self.nonce(counter))
        counter += 1
        return box.ciphertext + box.tag
    }

    private func open(_ frame: Data) -> Data? {
        lock.withLock {
            guard let key = receiveKey, frame.count >= 16,
                  let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(receiveCounter),
                                                      ciphertext: frame.dropLast(16), tag: frame.suffix(16)),
                  let payload = try? ChaChaPoly.open(box, using: key) else { return nil }
            receiveCounter += 1
            return payload
        }
    }

    // MARK: Ending

    private func fail(_ error: ChannelError) {
        finish(error)
    }

    private func finish(_ error: Error?) {
        let handler: (@Sendable (Error?) -> Void)? = lock.withLock {
            if case .closed = state { return nil }
            state = .closed
            sendKey = nil
            receiveKey = nil
            let handler = onClose
            onReady = nil
            onPayload = nil
            onClose = nil
            return handler
        }
        guard let handler else { return }
        transport.close()
        handler(error)
    }
}
