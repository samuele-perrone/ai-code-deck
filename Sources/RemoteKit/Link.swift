import CryptoKit
import Foundation

/// A device's long-term key pair. The private half never leaves the device;
/// the public half is what the other side remembers after linking.
public struct DeviceIdentity: Sendable {
    public let privateKey: Curve25519.KeyAgreement.PrivateKey

    public init(privateKey: Curve25519.KeyAgreement.PrivateKey = .init()) {
        self.privateKey = privateKey
    }

    public init(rawRepresentation: Data) throws {
        privateKey = try .init(rawRepresentation: rawRepresentation)
    }

    public var rawRepresentation: Data { privateKey.rawRepresentation }
    public var publicKey: Data { privateKey.publicKey.rawRepresentation }

    /// A short, stable id derived from the public key, for lists and logs.
    public var fingerprint: String { DeviceIdentity.fingerprint(of: publicKey) }

    public static func fingerprint(of publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the Mac's QR code carries: who the Mac is, its public key, and a
/// one-time secret that lets one phone link. The secret proves the phone
/// scanned this code; it is never sent over the network.
public struct LinkInvite: Codable, Equatable, Sendable {
    public static let scheme = "aicodedeck"

    public var version = 1
    public var macId: String
    public var macName: String
    public var macKey: Data
    public var secret: Data
    /// Where to try a direct connection first ("host:port"), best first.
    public var direct: [String]
    /// The relay to use when no direct connection works, and the key it
    /// expects from this Mac's phones. Absent when the Mac has no relay.
    public var relay: String?
    public var relayKey: String?

    public init(macId: String, macName: String, macKey: Data, secret: Data, direct: [String],
                relay: String? = nil, relayKey: String? = nil) {
        self.macId = macId
        self.macName = macName
        self.macKey = macKey
        self.secret = secret
        self.direct = direct
        self.relay = relay
        self.relayKey = relayKey
    }

    /// A fresh invite with a new random secret.
    public static func make(macId: String, macName: String, identity: DeviceIdentity, direct: [String],
                            relay: URL? = nil) -> LinkInvite {
        LinkInvite(macId: macId, macName: macName, macKey: identity.publicKey,
                   secret: Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }), direct: direct,
                   relay: relay?.absoluteString,
                   relayKey: relay == nil ? nil : RelayCredentials(identity: identity).phoneKey)
    }

    /// The text put in the QR code.
    public var url: String {
        let json = (try? JSONEncoder().encode(self)) ?? Data()
        return "\(Self.scheme)://link?d=" + json.base64URLEncoded()
    }

    public init?(url: String) {
        guard let components = URLComponents(string: url),
              components.scheme == Self.scheme, components.host == "link",
              let d = components.queryItems?.first(where: { $0.name == "d" })?.value,
              let json = Data(base64URLEncoded: d),
              let invite = try? JSONDecoder().decode(LinkInvite.self, from: json),
              invite.version == 1, invite.macKey.count == 32, invite.secret.count == 32 else { return nil }
        self = invite
    }

    /// What the phone sends to prove it scanned the code, bound to its own
    /// key and to this connection.
    public func proof(phoneKey: Data, ephemeral: Data) -> Data {
        LinkInvite.proof(secret: secret, phoneKey: phoneKey, ephemeral: ephemeral)
    }

    public static func proof(secret: Data, phoneKey: Data, ephemeral: Data) -> Data {
        var message = Data("aicodedeck link v1".utf8)
        message.append(phoneKey)
        message.append(ephemeral)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: secret)))
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        self.init(base64Encoded: base64)
    }
}
