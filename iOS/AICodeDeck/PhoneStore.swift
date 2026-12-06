import Foundation
import RemoteKit

/// What the phone remembers between launches.
struct PhoneState: Codable, Equatable {
    var macs: [LinkedMac] = []
    /// The phone's open terminals, in the phone's own order.
    var tabs: [RemoteTabRef] = []
    var selected: RemoteTabRef?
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

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        url = support.appendingPathComponent("phone.json")
        identity = DeviceIdentity.stored(service: Self.service)
    }

    func load() -> PhoneState {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PhoneState.self, from: $0) } ?? PhoneState()
    }

    func save(_ state: PhoneState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
