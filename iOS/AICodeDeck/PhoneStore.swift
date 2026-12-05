import Foundation
import RemoteKit
import Security

/// A Mac this phone linked to by scanning its QR code.
struct LinkedMac: Codable, Identifiable, Equatable {
    var address: MacAddress
    var name: String
    var linkedAt: Date

    var id: String { address.macId }

    init(invite: LinkInvite) {
        address = MacAddress(invite: invite)
        name = invite.macName
        linkedAt = Date()
    }
}

/// A terminal open on the phone: one Mac tab.
struct PhoneTabRef: Codable, Hashable {
    var mac: String
    var tab: UUID
}

/// What the phone remembers between launches.
struct PhoneState: Codable, Equatable {
    var macs: [LinkedMac] = []
    /// The phone's open terminals, in the phone's own order.
    var tabs: [PhoneTabRef] = []
    var selected: PhoneTabRef?
    var phoneName: String?
    /// Terminal text size relative to fitting the Mac's columns on screen.
    var zoom: Double?
    /// Size the Mac's terminal for this phone (on unless turned off).
    var fitToPhone: Bool?
    /// Text size in points when fitting.
    var textSize: Double?
}

/// The phone's key in the Keychain (it never leaves the phone) and its state
/// in a JSON file in Application Support.
final class PhoneStore {
    private let url: URL
    let identity: DeviceIdentity

    private static let service = "local.aicodedeck.phone"
    private static let account = "identity"

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        url = support.appendingPathComponent("phone.json")
        if let stored = Self.readKeychain(), let existing = try? DeviceIdentity(rawRepresentation: stored) {
            identity = existing
        } else {
            identity = DeviceIdentity()
            Self.writeKeychain(identity.rawRepresentation)
        }
    }

    func load() -> PhoneState {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PhoneState.self, from: $0) } ?? PhoneState()
    }

    func save(_ state: PhoneState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func readKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func writeKeychain(_ data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        // Readable in the background after the first unlock, never synced or
        // restored to another device.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
