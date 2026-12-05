import XCTest
@testable import RemoteKit

/// End-to-end through a running relay. Skipped unless RELAY_URL is set, e.g.
///   (cd relay && npm run dev) &   RELAY_URL=http://127.0.0.1:8787 swift test --filter RelayTests
final class RelayTests: XCTestCase {
    private var relay: URL!

    override func setUpWithError() throws {
        guard let value = ProcessInfo.processInfo.environment["RELAY_URL"], let url = URL(string: value) else {
            throw XCTSkip("Set RELAY_URL to run the relay tests")
        }
        relay = url
    }

    private func wsURL(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        return components.url!
    }

    func testFramingRoundTrips() {
        let made = RelayFrame.make(RelayFrame.data, 0xDEADBEEF, Data([1, 2, 3]))
        let parsed = RelayFrame.parse(made)
        XCTAssertEqual(parsed?.type, RelayFrame.data)
        XCTAssertEqual(parsed?.conn, 0xDEADBEEF)
        XCTAssertEqual(parsed?.payload, Data([1, 2, 3]))
    }

    /// A Mac on the relay, answering every phone with an encrypted echo.
    private final class EchoMac: @unchecked Sendable {
        let identity = DeviceIdentity()
        let macId = UUID().uuidString.lowercased()
        var hub: RelayHub!
        var channels: [SecureChannel] = []
        let lock = NSLock()
        let connected = XCTestExpectation(description: "mac on the relay")

        func start(relay: URL, phones: Set<Data>) {
            let credentials = RelayCredentials(identity: identity)
            hub = RelayHub(relay: relay, macId: macId, credentials: credentials, onConnection: { [self] transport in
                let channel = SecureChannel(transport: transport, role: .server(
                    identity: identity, macId: macId, authorize: { phones.contains($0.key) }))
                lock.withLock { channels.append(channel) }
                channel.start(onReady: { _ in }, onPayload: { [weak channel] data in
                    channel?.send(Data("echo:".utf8) + data)
                }, onClose: { _ in })
            }, onState: { [self] up in if up { connected.fulfill() } })
            hub.start()
        }
    }

    private func connectPhone(_ mac: EchoMac, phone: DeviceIdentity, key: String) -> (SecureChannel, Locked<[Data]>, Locked<Bool>, Locked<Error??>) {
        let received = Locked<[Data]>([])
        let ready = Locked(false)
        let closed = Locked<Error??>(nil)
        let transport = WebSocketTransport(url: wsURL(RelayCredentials.phoneURL(relay: relay, macId: mac.macId)), token: key)
        let channel = SecureChannel(transport: transport, role: .client(
            identity: phone, name: "Relay test phone", macId: mac.macId, macKey: mac.identity.publicKey, linking: nil))
        channel.start(onReady: { _ in ready.set(true) },
                      onPayload: { data in received.set(received.get() + [data]) },
                      onClose: { error in closed.set(.some(error)) })
        return (channel, received, ready, closed)
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) {
        let done = expectation(description: what)
        func poll() {
            if condition() { done.fulfill() } else { DispatchQueue.global().asyncAfter(deadline: .now() + 0.05, execute: poll) }
        }
        poll()
        wait(for: [done], timeout: timeout)
    }

    func testPhoneReachesTheMacThroughTheRelayEncryptedBothWays() {
        let phone = DeviceIdentity()
        let mac = EchoMac()
        mac.start(relay: wsURL(relay), phones: [phone.publicKey])
        wait(for: [mac.connected], timeout: 10)

        let (channel, received, ready, _) = connectPhone(mac, phone: phone, key: RelayCredentials(identity: mac.identity).phoneKey)
        waitUntil("handshake through the relay") { ready.get() }
        channel.send(Data("hello".utf8))
        channel.send(Data(repeating: 7, count: 200_000))
        waitUntil("echoes") { received.get().count == 2 }
        XCTAssertEqual(received.get().first, Data("echo:hello".utf8))
        XCTAssertEqual(received.get().last?.count, 200_005)
        channel.close()
        mac.hub.stop()
    }

    func testTwoPhonesAtOnceAreKeptApart() {
        let a = DeviceIdentity(), b = DeviceIdentity()
        let mac = EchoMac()
        mac.start(relay: wsURL(relay), phones: [a.publicKey, b.publicKey])
        wait(for: [mac.connected], timeout: 10)
        let key = RelayCredentials(identity: mac.identity).phoneKey
        let first = connectPhone(mac, phone: a, key: key)
        let second = connectPhone(mac, phone: b, key: key)
        waitUntil("both ready") { first.2.get() && second.2.get() }
        first.0.send(Data("A".utf8))
        second.0.send(Data("B".utf8))
        waitUntil("each gets its own echo") { first.1.get().count == 1 && second.1.get().count == 1 }
        XCTAssertEqual(first.1.get(), [Data("echo:A".utf8)])
        XCTAssertEqual(second.1.get(), [Data("echo:B".utf8)])
        mac.hub.stop()
    }

    func testWrongPhoneKeyIsTurnedAwayByTheRelay() {
        let phone = DeviceIdentity()
        let mac = EchoMac()
        mac.start(relay: wsURL(relay), phones: [phone.publicKey])
        wait(for: [mac.connected], timeout: 10)
        let (channel, _, ready, closed) = connectPhone(mac, phone: phone, key: String(repeating: "0", count: 64))
        waitUntil("refused") { closed.get() != nil }
        XCTAssertFalse(ready.get())
        withExtendedLifetime(channel) {}
        mac.hub.stop()
    }

    func testAnotherMacCannotTakeOverARoom() {
        let mac = EchoMac()
        mac.start(relay: wsURL(relay), phones: [])
        wait(for: [mac.connected], timeout: 10)

        // Same Mac id, different key: the relay refuses it.
        let intruderUp = Locked(false)
        let intruder = RelayHub(relay: wsURL(relay), macId: mac.macId, credentials: RelayCredentials(identity: DeviceIdentity()),
                                onConnection: { _ in }, onState: { up in if up { intruderUp.set(true) } })
        intruder.start()
        let settle = expectation(description: "settle")
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { settle.fulfill() }
        wait(for: [settle], timeout: 5)
        XCTAssertFalse(intruderUp.get())
        intruder.stop()
        mac.hub.stop()
    }
}
