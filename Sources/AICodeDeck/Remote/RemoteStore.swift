import Foundation
import RemoteKit
import Security

/// A phone that scanned this Mac's QR code. Only its public key is kept.
struct LinkedPhone: Codable, Identifiable, Equatable {
    var key: Data
    var name: String
    var linkedAt: Date
    var lastSeen: Date?

    var id: String { DeviceIdentity.fingerprint(of: key) }
}

/// This Mac's remote identity and the phones linked to it.
///
/// The private key lives in the Keychain; the Mac id and the linked phones'
/// public keys, which are not secret, live in `remote.json` beside the app's
/// other state. Tests pass `keychain: false` and a temporary directory.
final class RemoteStore: @unchecked Sendable {
    private struct File: Codable {
        var macId: String
        var phones: [LinkedPhone] = []
        /// Only used when the Keychain is not (tests).
        var identity: Data?
    }

    private let url: URL
    private let keychain: Bool
    private let lock = NSLock()
    private var file: File
    let identity: DeviceIdentity

    private static let service = "local.aicodedeck.remote"
    private static let account = "identity"

    init(directory: URL = AppPaths.support, keychain: Bool = true) {
        url = directory.appendingPathComponent("remote.json")
        self.keychain = keychain
        var loaded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) }
            ?? File(macId: UUID().uuidString.lowercased())

        let stored = keychain ? Self.readKeychain() : loaded.identity
        if let stored, let existing = try? DeviceIdentity(rawRepresentation: stored) {
            identity = existing
        } else {
            identity = DeviceIdentity()
            // A new key means phones linked to the old one cannot connect.
            loaded.phones = []
            if keychain { Self.writeKeychain(identity.rawRepresentation) } else { loaded.identity = identity.rawRepresentation }
        }
        file = loaded
        save()
    }

    var macId: String { lock.withLock { file.macId } }
    var phones: [LinkedPhone] { lock.withLock { file.phones } }

    func isLinked(_ key: Data) -> Bool { lock.withLock { file.phones.contains { $0.key == key } } }

    func link(key: Data, name: String) {
        lock.withLock {
            file.phones.removeAll { $0.key == key }
            file.phones.append(LinkedPhone(key: key, name: name, linkedAt: Date(), lastSeen: Date()))
        }
        save()
    }

    func unlink(_ id: String) {
        lock.withLock { file.phones.removeAll { $0.id == id } }
        save()
    }

    func markSeen(_ key: Data, name: String) {
        lock.withLock {
            guard let i = file.phones.firstIndex(where: { $0.key == key }) else { return }
            file.phones[i].lastSeen = Date()
            if !name.isEmpty { file.phones[i].name = name }
        }
        save()
    }

    private func save() {
        let data = lock.withLock { try? JSONEncoder().encode(file) }
        guard let data else { return }
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: Keychain

    private static func readKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func writeKeychain(_ data: Data) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrLabel as String] = "AI Code Deck remote access key"
        SecItemAdd(add as CFDictionary, nil)
    }
}
