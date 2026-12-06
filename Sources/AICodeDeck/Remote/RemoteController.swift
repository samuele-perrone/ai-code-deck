import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import IOKit.pwr_mgt
import RemoteKit

/// Remote Access as the Settings screen sees it: the switch, linking, linked
/// and connected phones, keeping the Mac awake. Owns the server, which only
/// exists while Remote Access is on, and keeps phones' lists up to date.
@MainActor
final class RemoteController: ObservableObject {
    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "remoteEnabled") {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "remoteEnabled")
            enabled ? start() : stop()
        }
    }
    @Published var keepAwake: Bool = UserDefaults.standard.bool(forKey: "remoteKeepAwake") {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: "remoteKeepAwake")
            updateSleepAssertion()
        }
    }
    @Published private(set) var phones: [LinkedPhone] = []
    @Published private(set) var connected: [String] = []
    @Published private(set) var invite: LinkInvite?
    @Published private(set) var inviteExpires: Date?
    @Published private(set) var listening = false
    /// Connected to the relay, so phones can reach this Mac from anywhere.
    @Published private(set) var relayConnected = false

    /// The relay this Mac uses. The `remoteRelayURL` default overrides it,
    /// for a self-hosted relay or a local one during development.
    static var relayURL: URL? {
        if let custom = UserDefaults.standard.string(forKey: "remoteRelayURL") {
            return custom.isEmpty ? nil : URL(string: custom)
        }
        return defaultRelay
    }
    /// The relay deployed from relay/ (Cloudflare Workers).
    static let defaultRelay = URL(string: "https://aicodedeck-relay.aicodedeck-relay.workers.dev")

    private weak var model: AppModel?
    private var server: RemoteServer?
    private var store: RemoteStore?
    private var watcher: AnyCancellable?
    private var timer: Timer?
    private var sleepAssertion: IOPMAssertionID = 0

    init(model: AppModel) {
        self.model = model
        if enabled { start() }
    }

    private func start() {
        guard server == nil, let model else { return }
        // The store, and with it the Keychain, is touched only once Remote
        // Access is used.
        let store = self.store ?? RemoteStore()
        self.store = store
        let server = RemoteServer(store: store, host: model, relay: Self.relayURL)
        server.onChange = { [weak self] in self?.refresh() }
        server.onRelayState = { [weak self] up in self?.relayConnected = up }
        server.start(macName: model.remoteMacName) { [weak self] port in
            Task { @MainActor in self?.listening = port != nil }
        }
        self.server = server
        // Phones get new lists shortly after the app's state changes, and at
        // least every two seconds for things like a tab turning busy.
        watcher = model.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.server?.broadcast() }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.server?.broadcast() }
        }
        refresh()
        updateSleepAssertion()
    }

    private func stop() {
        server?.stop()
        server = nil
        watcher = nil
        timer?.invalidate()
        timer = nil
        invite = nil
        inviteExpires = nil
        listening = false
        relayConnected = false
        refresh()
        updateSleepAssertion()
    }

    /// Shows a fresh QR code.
    func beginLinking() {
        guard let server, let model else { return }
        invite = server.makeInvite(macName: model.remoteMacName)
        inviteExpires = Date().addingTimeInterval(RemoteServer.inviteLifetime)
    }

    /// Puts the invite on the clipboard, for linking another Mac. With
    /// Universal Clipboard it reaches the other Mac by itself.
    func copyInviteLink() {
        guard let invite else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(invite.url, forType: .string)
    }

    func endLinking() {
        server?.cancelInvites()
        invite = nil
        inviteExpires = nil
    }

    /// This Mac's id, once Remote Access has been used.
    var ownMacId: String? { store?.macId }

    func remove(_ phone: LinkedPhone) {
        if let server { server.unlink(phone.id) } else { store?.unlink(phone.id) }
        refresh()
    }

    private func refresh() {
        let previous = phones.count
        phones = store?.phones ?? []
        connected = server?.connectedPhones ?? []
        // A phone just linked with the code on screen: hide it.
        if invite != nil, phones.count > previous { endLinking() }
    }

    private func updateSleepAssertion() {
        let wanted = enabled && keepAwake
        if wanted, sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "AI Code Deck Remote Access is on" as CFString, &sleepAssertion)
        } else if !wanted, sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }

    /// The QR code for the current invite.
    var qrImage: NSImage? {
        guard let invite else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(invite.url.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
