import Network
import RemoteKit
import XCTest
@testable import AICodeDeck

/// Plays the app: one session with one real tab running a script.
@MainActor
private final class FakeHost: RemoteHost {
    let tab: TerminalTab
    var statuses: [String: String] = [:]
    var opened: [String] = []
    init(tab: TerminalTab) { self.tab = tab }

    var remoteMacName: String { "Test Mac" }
    var remoteSessions: [RemoteSession] {
        [RemoteSession(id: "s1", title: "Fix the build", folder: "/tmp", status: statuses["s1"] ?? "active",
                       modified: Date(timeIntervalSince1970: 1_800_000_000),
                       links: [RemoteLink(url: "https://claude.ai/artifact/abc", title: "Plan")], runningElsewhere: false)]
    }
    var remoteTabs: [RemoteTab] { [RemoteTab(id: tab.id, session: "s1", title: "Fix the build", busy: false, stopped: nil)] }
    func remoteOutput(for id: UUID) -> TerminalOutput? {
        guard id == tab.id else { return nil }
        tab.startIfNeeded()
        return tab.output
    }
    func remoteInput(_ bytes: [UInt8], to id: UUID) { if id == tab.id { tab.sendInput(bytes) } }
    func remoteFit(tab id: UUID, cols: Int, rows: Int, viewer: UUID) {
        if id == tab.id { tab.setRemoteSize(viewer: viewer, cols: cols, rows: rows) }
    }
    func remoteRelease(viewer: UUID) { tab.setRemoteSize(viewer: viewer, cols: 0, rows: 0) }
    var attached: [URL] = []
    func remoteAttach(file: URL, to id: UUID) -> Bool {
        guard id == tab.id else { return false }
        attached.append(file)
        return true
    }
    func remoteOpen(session: String) -> UUID? { opened.append(session); return session == "s1" ? tab.id : nil }
    var newSessionFolders: [String] = []
    func remoteNewSession(folder: String) -> UUID? { newSessionFolders.append(folder); return folder == "/tmp" ? tab.id : nil }
    func remoteSetStatus(_ status: String, for sessions: [String]) { sessions.forEach { statuses[$0] = status } }
    var deleted: [String] = []
    func remoteDelete(sessions: [String]) -> String? { deleted += sessions; return nil }
    func remoteRename(session: String, to name: String) {}
}

private struct ScriptProvider: SessionProvider {
    let id = "script", name = "Script"
    let script: String
    func scanSessions(cache: inout [String: SessionScanner.CacheEntry]) -> [SessionInfo] { [] }
    func sessionExists(_ sessionId: String) -> Bool { false }
    func newSessionID() -> String { UUID().uuidString }
    func command(sessionId: String, resume: Bool) -> String { "/bin/sh -c '\(script)'" }
    func sidecars(for session: SessionInfo) -> [URL] { [] }
}

/// A phone for tests: connects over TCP and records what arrives.
private final class TestPhone: @unchecked Sendable {
    let identity: DeviceIdentity
    let lock = NSLock()
    init(identity: DeviceIdentity = DeviceIdentity()) { self.identity = identity }
    var messages: [RemoteMessage] = []
    var output: [UUID: Data] = [:]
    var ready = false
    var closedError: Error??
    var channel: SecureChannel?

    func connect(port: NWEndpoint.Port, macId: String, macKey: Data, linking: LinkInvite?) {
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        let channel = SecureChannel(transport: StreamTransport(connection: connection),
                                    role: .client(identity: identity, name: "Test iPhone", macId: macId, macKey: macKey, linking: linking))
        self.channel = channel
        channel.start(onReady: { [self] _ in lock.withLock { ready = true } },
                      onPayload: { [self] data in
                          guard let payload = RemotePayload(data) else { return }
                          lock.withLock {
                              switch payload {
                              case .message(let m): messages.append(m)
                              case .output(let tab, let bytes): output[tab, default: Data()].append(bytes)
                              case .input, .upload: break
                              }
                          }
                      },
                      onClose: { [self] error in lock.withLock { closedError = .some(error) } })
    }

    func send(_ payload: RemotePayload) { channel?.send(payload.encoded()) }
    func text(_ tab: UUID) -> String { lock.withLock { String(decoding: output[tab] ?? Data(), as: UTF8.self) } }
    func has(_ match: (RemoteMessage) -> Bool) -> Bool { lock.withLock { messages.contains(where: match) } }
}

@MainActor
final class RemoteServerTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("remote-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) {
        let done = expectation(description: what)
        func poll() {
            if condition() { done.fulfill() } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
            }
        }
        poll()
        wait(for: [done], timeout: timeout)
    }

    private func startServer(host: FakeHost) -> (RemoteServer, NWEndpoint.Port) {
        let server = RemoteServer(store: RemoteStore(directory: directory, keychain: false), host: host, uploads: directory.appendingPathComponent("Uploads"))
        let port = Locked<NWEndpoint.Port?>(nil)
        server.start(port: .any, advertise: false, macName: "Test Mac") { p in port.update { _ in p } }
        waitUntil("listening") { port.value != nil }
        return (server, port.value!)
    }

    private func makeTab(_ script: String) -> TerminalTab {
        TerminalTab(state: TabState(id: UUID(), sessionId: "s1", cwd: NSTemporaryDirectory(), provider: "script"),
                    model: nil, provider: ScriptProvider(script: script))
    }

    func testAPhoneLinksListsSessionsWatchesATabAndTypesIntoIt() {
        let tab = makeTab("printf ready-for-input; read line; printf \"echo-%s\" \"$line\"; sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop(); tab.close() }

        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("phone ready") { phone.lock.withLock { phone.ready } }
        XCTAssertEqual(server.store.phones.map(\.name), ["Test iPhone"], "linking stores the phone")

        waitUntil("lists arrive") { phone.has { if case .sessions = $0 { return true }; return false } && phone.has { if case .tabs = $0 { return true }; return false } }
        XCTAssertTrue(phone.has { $0 == .hello(macName: "Test Mac", version: 1) })
        XCTAssertTrue(phone.has { if case .sessions(let s) = $0 { return s.first?.links.first?.title == "Plan" }; return false })

        phone.send(.message(.attach(tab: tab.id)))
        waitUntil("output reaches the phone") { phone.text(tab.id).contains("ready-for-input") }
        XCTAssertTrue(phone.has { if case .attached(let id, _, _) = $0 { return id == tab.id }; return false })

        phone.send(.input(tab: tab.id, bytes: Data("hello\r".utf8)))
        waitUntil("typed input comes back") { phone.text(tab.id).contains("echo-hello") }

        phone.send(.message(.setStatus(sessions: ["s1"], status: "completed")))
        waitUntil("status applied") { host.statuses["s1"] == "completed" }
        server.broadcast()
        waitUntil("new list sent") { phone.has { if case .sessions(let s) = $0 { return s.first?.status == "completed" }; return false } }
        withExtendedLifetime(phone) {}
    }

    func testTheInviteLinksOnlyOnePhoneAndUnknownPhonesAreRefused() {
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop() }
        let invite = server.makeInvite(macName: "Test Mac")

        let first = TestPhone()
        first.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("first links") { first.lock.withLock { first.ready } }

        let second = TestPhone()
        second.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("second refused") { second.lock.withLock { second.closedError != nil } }
        XCTAssertFalse(second.lock.withLock { second.ready }, "an invite is single use")

        let stranger = TestPhone()
        stranger.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: nil)
        waitUntil("stranger refused") { stranger.lock.withLock { stranger.closedError != nil } }
        XCTAssertEqual(server.store.phones.count, 1)
        withExtendedLifetime([first, second, stranger]) {}
        withExtendedLifetime(host) {}
    }

    func testRemovingAPhoneDisconnectsItAndItCannotComeBack() {
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop() }
        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("linked") { phone.lock.withLock { phone.ready } }

        guard let linked = server.store.phones.first else { return XCTFail("not linked") }
        server.unlink(linked.id)
        waitUntil("disconnected") { phone.lock.withLock { phone.closedError != nil } }
        XCTAssertTrue(server.store.phones.isEmpty)
        XCTAssertFalse(server.store.isLinked(phone.identity.publicKey))
        withExtendedLifetime(host) {}
    }

    func testALinkedPhoneReconnectsWithoutAnInvite() {
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop() }
        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("linked") { phone.lock.withLock { phone.ready } }
        phone.channel?.close()

        let later = TestPhone(identity: phone.identity)
        later.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: nil)
        waitUntil("reconnected") { later.lock.withLock { later.ready } }
        withExtendedLifetime(host) {}
    }

    /// The whole path through a running relay: RELAY_URL=http://127.0.0.1:8787
    func testAPhoneReachesATabThroughTheRelay() throws {
        guard let value = ProcessInfo.processInfo.environment["RELAY_URL"], let relay = URL(string: value) else {
            throw XCTSkip("Set RELAY_URL to run the relay tests")
        }
        let tab = makeTab("printf via-relay; read line; printf \"relay-%s\" \"$line\"; sleep 5")
        let host = FakeHost(tab: tab)
        let server = RemoteServer(store: RemoteStore(directory: directory, keychain: false), host: host, relay: relay, uploads: directory.appendingPathComponent("Uploads"))
        let relayUp = Locked(false)
        server.onRelayState = { up in relayUp.update { _ in up } }
        server.start(port: .any, advertise: false, macName: "Test Mac")
        defer { server.stop(); tab.close() }
        waitUntil("mac on the relay") { relayUp.value }

        let invite = server.makeInvite(macName: "Test Mac")
        XCTAssertEqual(invite.relay, relay.absoluteString)
        let relayKey = try XCTUnwrap(invite.relayKey)

        let received = Locked(Data())
        let ready = Locked(false)
        let phone = DeviceIdentity()
        let transport = WebSocketTransport(url: RelayCredentials.phoneURL(relay: relay, macId: invite.macId), token: relayKey)
        let channel = SecureChannel(transport: transport, role: .client(
            identity: phone, name: "Relay phone", macId: invite.macId, macKey: invite.macKey, linking: invite))
        channel.start(onReady: { _ in ready.update { _ in true } }, onPayload: { data in
            if case .output(_, let bytes) = RemotePayload(data) { received.update { $0 + bytes } }
        }, onClose: { _ in })
        waitUntil("linked through the relay") { ready.value }
        XCTAssertEqual(server.store.phones.map(\.name), ["Relay phone"])

        channel.send(RemotePayload.message(.attach(tab: tab.id)).encoded())
        waitUntil("output through the relay") { String(decoding: received.value, as: UTF8.self).contains("via-relay") }
        channel.send(RemotePayload.input(tab: tab.id, bytes: Data("hi\r".utf8)).encoded())
        waitUntil("input through the relay") { String(decoding: received.value, as: UTF8.self).contains("relay-hi") }
        channel.close()
        withExtendedLifetime(host) {}
    }

    func testAPhoneSizesATabForItsScreenAndGivesItBack() {
        // Silent after starting: the new size must arrive without any output.
        let tab = makeTab("printf ready; sleep 30")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop(); tab.close() }
        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("phone ready") { phone.lock.withLock { phone.ready } }
        phone.send(.message(.attach(tab: tab.id)))
        waitUntil("attached") { phone.has { if case .attached = $0 { return true }; return false } }
        let original = tab.output.terminalSize

        phone.send(.message(.fit(tab: tab.id, cols: 44, rows: 50)))
        waitUntil("sized for the phone") { phone.has { $0 == .resized(tab: tab.id, cols: 44, rows: 50) } }
        XCTAssertTrue(tab.phoneSized)

        phone.send(.message(.fit(tab: tab.id, cols: 0, rows: 0)))
        waitUntil("given back") { tab.output.terminalSize == original }
        XCTAssertFalse(tab.phoneSized)

        // A phone that goes away gives the size back too.
        phone.send(.message(.fit(tab: tab.id, cols: 44, rows: 50)))
        waitUntil("sized again") { tab.phoneSized }
        phone.channel?.close()
        waitUntil("given back on disconnect") { !tab.phoneSized && tab.output.terminalSize == original }
        withExtendedLifetime(host) {}
    }

    func testAPhoneSendsAFileThatIsSavedAndAttachedToTheTab() throws {
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop(); tab.close() }
        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("phone ready") { phone.lock.withLock { phone.ready } }

        // Bigger than one piece, so it arrives in several.
        let bytes = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let id = UUID()
        phone.send(.message(.uploadStart(id: id, tab: tab.id, name: "../screen shot.png", size: bytes.count)))
        for start in stride(from: 0, to: bytes.count, by: RemotePayload.uploadPiece) {
            phone.send(.upload(id: id, bytes: bytes[start..<min(start + RemotePayload.uploadPiece, bytes.count)]))
        }
        phone.send(.message(.uploadEnd(id: id)))
        waitUntil("uploaded") { phone.has { $0 == .uploaded(id: id, name: "../screen shot.png") } }

        let file = try XCTUnwrap(host.attached.first)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, "Uploads", "saved in the uploads folder, not where the name points")
        XCTAssertTrue(file.lastPathComponent.hasSuffix("-screen shot.png"))

        let big = UUID()
        phone.send(.message(.uploadStart(id: big, tab: tab.id, name: "huge.mov", size: 26 * 1024 * 1024)))
        waitUntil("too big") { phone.has { if case .uploadFailed(big, _) = $0 { return true }; return false } }
        withExtendedLifetime(host) {}
    }

    func testAPhoneStartsANewSessionInAFolder() {
        let tab = makeTab("printf new-session-ready; sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop(); tab.close() }
        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("phone ready") { phone.lock.withLock { phone.ready } }

        phone.send(.message(.newSession(folder: "/tmp")))
        waitUntil("attached to the new tab") { phone.has { if case .attached(tab.id, _, _) = $0 { return true }; return false } }
        waitUntil("its output") { phone.text(tab.id).contains("new-session-ready") }
        XCTAssertEqual(host.newSessionFolders, ["/tmp"])

        phone.send(.message(.newSession(folder: "/no/such/folder")))
        waitUntil("refused") { phone.has { if case .notice = $0 { return true }; return false } }
        withExtendedLifetime(host) {}
    }

    func testAPhoneDeletesASession() {
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop(); tab.close() }
        let invite = server.makeInvite(macName: "Test Mac")
        let phone = TestPhone()
        phone.connect(port: port, macId: invite.macId, macKey: invite.macKey, linking: invite)
        waitUntil("phone ready") { phone.lock.withLock { phone.ready } }
        phone.send(.message(.delete(sessions: ["s1"])))
        waitUntil("deleted") { host.deleted == ["s1"] }
        withExtendedLifetime(host) {}
    }

    func testAnotherMacLinksOpensATabSizesItAndTypesIntoIt() throws {
        let tab = makeTab("printf ready-for-input; read line; printf \"echo-%s\" \"$line\"; sleep 10")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        _ = port
        defer { server.stop(); tab.close() }
        let invite = server.makeInvite(macName: "Test Mac")
        let viewerDir = directory.appendingPathComponent("viewer")
        try FileManager.default.createDirectory(at: viewerDir, withIntermediateDirectories: true)
        let identity = DeviceIdentity()
        let viewer = RemoteMacsModel(directory: viewerDir, name: { "Viewer Mac" }, identity: identity)
        viewer.setActive(true)

        // Its own link is refused.
        let own = RemoteMacsModel(directory: viewerDir, name: { "x" }, ownMacId: { invite.macId }, identity: identity)
        own.link(url: invite.url)
        XCTAssertNotNil(own.linkError)

        viewer.link(url: invite.url)
        waitUntil("linked", timeout: 25) { viewer.macs.first?.isConnected == true }
        waitUntil("lists") { viewer.macs.first?.tabs.count == 1 }
        let mac = viewer.macs[0]
        viewer.show(mac.tabs[0], on: mac)
        let ref = try XCTUnwrap(viewer.selected)
        let terminal = viewer.terminal(for: ref)
        waitUntil("live and showing output") { terminal.live && terminal.received > 0 }

        // The tab takes this window's size.
        let size = terminal.size
        waitUntil("sized for the window") { tab.output.terminalSize.cols == size.cols && tab.output.terminalSize.rows == size.rows }

        terminal.onInput?(Array("hello\r".utf8))
        let before = terminal.received
        waitUntil("typed, and the answer shows here") {
            let feed = tab.output.subscribe { _ in }
            tab.output.unsubscribe(feed.id)
            return String(decoding: feed.replay, as: UTF8.self).contains("echo-hello") && terminal.received > before
        }

        // It remembers the Mac and the open terminal.
        let reloaded = RemoteMacsModel(directory: viewerDir, name: { "Viewer Mac" }, identity: identity)
        XCTAssertEqual(reloaded.macs.map(\.id), [invite.macId])
        XCTAssertEqual(reloaded.tabs, [ref])

        // Closing the window gives the tab back its own size.
        viewer.setActive(false)
        waitUntil("given back") { !tab.phoneSized }
        withExtendedLifetime(host) {}
    }

    func testSavedNamesStayInTheFolderAndNeverClash() {
        let a = PhoneConnection.savedName("../../etc/passwd")
        XCTAssertFalse(a.contains("/"))
        XCTAssertTrue(a.hasSuffix("-passwd"))
        XCTAssertTrue(PhoneConnection.savedName(".hidden").hasSuffix("-hidden"))
        XCTAssertTrue(PhoneConnection.savedName("").hasSuffix("-file"))
        XCTAssertNotEqual(PhoneConnection.savedName("a.jpg"), PhoneConnection.savedName("a.jpg"))
    }

    // MARK: The phone's connector

    private func connect(_ address: MacAddress, identity: DeviceIdentity, linking: LinkInvite?,
                         relayDelay: TimeInterval = 1) -> (MacConnector, Result<MacConnector.Connected, Error>, Locked<[RemoteMessage]>) {
        let messages = Locked<[RemoteMessage]>([])
        let outcome = Locked<Result<MacConnector.Connected, Error>?>(nil)
        let connector = MacConnector(address: address, identity: identity, phoneName: "Connector phone",
                                     linking: linking, browse: false, relayDelay: relayDelay)
        connector.start(onPayload: { data in
            if case .message(let m) = RemotePayload(data) { messages.update { $0 + [m] } }
        }, onClose: { _ in }, completion: { result in outcome.update { _ in result } })
        waitUntil("connector finished", timeout: 25) { outcome.value != nil }
        return (connector, outcome.value!, messages)
    }

    func testTheConnectorLinksDirectlyThenReconnectsWithoutTheCode() throws {
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let (server, port) = startServer(host: host)
        defer { server.stop(); tab.close() }
        let invite = server.makeInvite(macName: "Test Mac")
        var address = MacAddress(invite: invite)
        address.direct = ["127.0.0.1:\(port.rawValue)"]
        let phone = DeviceIdentity()

        let (first, result, messages) = connect(address, identity: phone, linking: invite)
        XCTAssertEqual(try result.get().route, .local)
        waitUntil("hello") { messages.value.contains { if case .hello = $0 { return true }; return false } }
        XCTAssertEqual(server.store.phones.map(\.name), ["Connector phone"])
        first.cancel()

        let (second, again, _) = connect(address, identity: phone, linking: nil)
        XCTAssertEqual(try again.get().route, .local, "a linked phone needs no code")
        second.cancel()
        withExtendedLifetime(host) {}
    }

    func testTheConnectorGivesUpWhenNothingAnswers() {
        let address = MacAddress(macId: "nobody", macKey: DeviceIdentity().publicKey,
                                 direct: ["127.0.0.1:1"], relay: nil, relayKey: nil)
        let (connector, result, _) = connect(address, identity: DeviceIdentity(), linking: nil)
        if case .success = result { XCTFail("nothing should answer") }
        connector.cancel()
    }

    func testTheConnectorPrefersTheLocalNetworkAndFallsBackToTheRelay() throws {
        guard let value = ProcessInfo.processInfo.environment["RELAY_URL"], let relay = URL(string: value) else {
            throw XCTSkip("Set RELAY_URL to run the relay tests")
        }
        let tab = makeTab("sleep 5")
        let host = FakeHost(tab: tab)
        let server = RemoteServer(store: RemoteStore(directory: directory, keychain: false), host: host, relay: relay, uploads: directory.appendingPathComponent("Uploads"))
        let relayUp = Locked(false)
        let port = Locked<NWEndpoint.Port?>(nil)
        server.onRelayState = { up in relayUp.update { _ in up } }
        server.start(port: .any, advertise: false, macName: "Test Mac") { p in port.update { _ in p } }
        defer { server.stop(); tab.close() }
        waitUntil("mac on the relay") { relayUp.value && port.value != nil }
        let phone = DeviceIdentity()

        // Nearby: the direct address wins even though the relay works too.
        let invite = server.makeInvite(macName: "Test Mac")
        var address = MacAddress(invite: invite)
        address.direct = ["127.0.0.1:\(port.value!.rawValue)"]
        let (nearby, local, _) = connect(address, identity: phone, linking: invite)
        XCTAssertEqual(try local.get().route, .local)
        nearby.cancel()

        // Away: the address in the code no longer answers.
        address.direct = ["127.0.0.1:1"]
        let (away, relayed, messages) = connect(address, identity: phone, linking: nil)
        XCTAssertEqual(try relayed.get().route, .relay)
        waitUntil("hello through the relay") { messages.value.contains { if case .hello = $0 { return true }; return false } }
        away.cancel()

        // Away and the address hangs: the relay starts after the delay.
        address.direct = ["10.255.255.1:52741"]
        let (hanging, slow, _) = connect(address, identity: phone, linking: nil, relayDelay: 0.5)
        XCTAssertEqual(try slow.get().route, .relay)
        hanging.cancel()
        withExtendedLifetime(host) {}
    }
}
