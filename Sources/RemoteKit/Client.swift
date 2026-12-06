import Foundation
import Security

/// A Mac that a device (an iPhone, an iPad or another Mac) linked to with its
/// QR code or link.
public struct LinkedMac: Codable, Identifiable, Equatable, Sendable {
    public var address: MacAddress
    public var name: String
    public var linkedAt: Date

    public var id: String { address.macId }

    public init(invite: LinkInvite) {
        address = MacAddress(invite: invite)
        name = invite.macName
        linkedAt = Date()
    }
}

/// A terminal a viewer has open: one tab on one Mac.
public struct RemoteTabRef: Codable, Hashable, Sendable {
    public var mac: String
    public var tab: UUID

    public init(mac: String, tab: UUID) {
        self.mac = mac
        self.tab = tab
    }

    /// What a dragged tab carries, to reorder tabs.
    public var dragText: String { "aicodedeck-tab:\(mac)|\(tab.uuidString)" }

    public init?(dragText: String) {
        guard dragText.hasPrefix("aicodedeck-tab:") else { return nil }
        let parts = dragText.dropFirst("aicodedeck-tab:".count).split(separator: "|")
        guard parts.count == 2, let tab = UUID(uuidString: String(parts[1])) else { return nil }
        self.init(mac: String(parts[0]), tab: tab)
    }
}

extension DeviceIdentity {
    /// The viewer's key, kept in the Keychain under `service` (made on first
    /// use). It never leaves the device and is not synced.
    public static func stored(service: String, label: String? = nil) -> DeviceIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "identity",
        ]
        var read = query
        read[kSecReturnData as String] = true
        var result: AnyObject?
        if SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data, let existing = try? DeviceIdentity(rawRepresentation: data) {
            return existing
        }
        let identity = DeviceIdentity()
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = identity.rawRepresentation
        // Readable in the background after the first unlock, never synced or
        // restored to another device.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if let label { item[kSecAttrLabel as String] = label }
        SecItemAdd(item as CFDictionary, nil)
        return identity
    }
}
