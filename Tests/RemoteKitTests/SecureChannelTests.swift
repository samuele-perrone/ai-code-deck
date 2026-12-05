import CryptoKit
import Network
import XCTest
@testable import RemoteKit

final class SecureChannelTests: XCTestCase {
    let macId = "mac-1"
    let mac = DeviceIdentity()
    let phone = DeviceIdentity()

    /// Results of one handshake attempt, filled in from the channels' queues.
    final class Outcome: @unchecked Sendable {
        let lock = NSLock()
        var ready: [String: SecureChannel.Peer] = [:]
        var closed: [String: Error?] = [:]
        var payloads: [String: [Data]] = [:]
        func set(_ f: (Outcome) -> Void) { lock.withLock { f(self) } }
    }

    /// Connects a phone and a Mac channel over `transports` and waits until
    /// both are ready or one has closed.
    @discardableResult
    func handshake(client: SecureChannel.Role, server: SecureChannel.Role,
                   transports: (MemoryTransport, MemoryTransport) = MemoryTransport.pair(),
                   expectReady: Bool) -> (Outcome, SecureChannel, SecureChannel) {
        let outcome = Outcome()
        let done = expectation(description: "handshake settled")
        done.expectedFulfillmentCount = 2
        done.assertForOverFulfill = false
        let phoneChannel = SecureChannel(transport: transports.0, role: client)
        let macChannel = SecureChannel(transport: transports.1, role: server)
        for (name, channel) in [("mac", macChannel), ("phone", phoneChannel)] {
            channel.start(
                onReady: { peer in outcome.set { $0.ready[name] = peer }; done.fulfill() },
                onPayload: { data in outcome.set { $0.payloads[name, default: []].append(data) } },
                onClose: { error in outcome.set { $0.closed[name] = error }; done.fulfill() })
        }
        wait(for: [done], timeout: 5)
        if expectReady {
            XCTAssertNotNil(outcome.ready["mac"])
            XCTAssertNotNil(outcome.ready["phone"])
        }
        return (outcome, phoneChannel, macChannel)
    }

    func linkedServer(_ keys: Set<Data>) -> SecureChannel.Role {
        .server(identity: mac, macId: macId, authorize: { keys.contains($0.key) })
    }

    func client(as identity: DeviceIdentity? = nil, macKey: Data? = nil, linking: LinkInvite? = nil) -> SecureChannel.Role {
        .client(identity: identity ?? phone, name: "Sam's iPhone", macId: macId, macKey: macKey ?? mac.publicKey, linking: linking)
    }

    func testLinkedPhoneConnectsAndBothSidesExchangeEncryptedPayloads() {
        let (outcome, phoneChannel, macChannel) = handshake(client: client(), server: linkedServer([phone.publicKey]), expectReady: true)
        XCTAssertEqual(outcome.ready["mac"]?.key, phone.publicKey)
        XCTAssertEqual(outcome.ready["mac"]?.name, "Sam's iPhone")
        XCTAssertEqual(outcome.ready["phone"]?.key, mac.publicKey)

        let arrived = expectation(description: "payloads arrive")
        arrived.expectedFulfillmentCount = 2
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { arrived.fulfill(); arrived.fulfill() }
        phoneChannel.send(Data("from phone".utf8))
        macChannel.send(Data("from mac 1".utf8))
        macChannel.send(Data("from mac 2".utf8))
        wait(for: [arrived], timeout: 2)
        XCTAssertEqual(outcome.lock.withLock { outcome.payloads["mac"] }, [Data("from phone".utf8)])
        XCTAssertEqual(outcome.lock.withLock { outcome.payloads["phone"] }, [Data("from mac 1".utf8), Data("from mac 2".utf8)])
    }

    func testUnknownPhoneIsRefused() {
        let (outcome, _, _) = handshake(client: client(as: DeviceIdentity()), server: linkedServer([phone.publicKey]), expectReady: false)
        XCTAssertNil(outcome.ready["mac"])
        XCTAssertNil(outcome.ready["phone"])
        XCTAssertEqual(outcome.closed["mac"] as? SecureChannel.ChannelError, .refused)
    }

    func testLinkingWithTheQRSecretIsAccepted() {
        let invite = LinkInvite.make(macId: macId, macName: "MacBook", identity: mac, direct: [])
        let server = SecureChannel.Role.server(identity: mac, macId: macId) { hello in
            guard let proof = hello.proof else { return false }
            return proof == LinkInvite.proof(secret: invite.secret, phoneKey: hello.key, ephemeral: hello.ephemeral)
        }
        handshake(client: client(linking: invite), server: server, expectReady: true)

        // The same phone with a wrong secret is not.
        var forged = invite
        forged.secret = Data(repeating: 7, count: 32)
        let (outcome, _, _) = handshake(client: client(linking: forged), server: server, expectReady: false)
        XCTAssertEqual(outcome.closed["mac"] as? SecureChannel.ChannelError, .refused)
    }

    func testAnImpostorMacCannotCompleteTheHandshake() {
        // The phone expects `mac`'s key, but something else answers.
        let impostor = DeviceIdentity()
        let server = SecureChannel.Role.server(identity: impostor, macId: macId, authorize: { _ in true })
        let (outcome, _, _) = handshake(client: client(), server: server, expectReady: false)
        XCTAssertNil(outcome.ready["phone"], "the phone must not trust a Mac without the linked key")
        XCTAssertNil(outcome.ready["mac"])
    }

    func testTamperedFrameEndsTheConnection() {
        let transports = MemoryTransport.pair()
        let (outcome, phoneChannel, macChannel) = handshake(client: client(), server: linkedServer([phone.publicKey]),
                                                   transports: transports, expectReady: true)
        transports.0.intercept = { frame in
            var bytes = frame
            bytes[bytes.startIndex] ^= 0xFF
            return bytes
        }
        let closed = expectation(description: "mac closes")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { closed.fulfill() }
        phoneChannel.send(Data("hello".utf8))
        wait(for: [closed], timeout: 2)
        XCTAssertEqual(outcome.lock.withLock { outcome.closed["mac"] } as? SecureChannel.ChannelError, .decryptFailed)
        XCTAssertNil(outcome.lock.withLock { outcome.payloads["mac"] })
        withExtendedLifetime(macChannel) {}
    }

    func testReplayedFrameEndsTheConnection() {
        let transports = MemoryTransport.pair()
        let (outcome, phoneChannel, macChannel) = handshake(client: client(), server: linkedServer([phone.publicKey]),
                                                   transports: transports, expectReady: true)
        let captured = Locked<Data?>(nil)
        transports.0.intercept = { frame in captured.set(frame); return frame }
        phoneChannel.send(Data("pay".utf8))
        let settle = expectation(description: "settle")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        transports.0.intercept = nil
        transports.0.send(captured.get()!)   // the same encrypted frame again
        let closed = expectation(description: "closed")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { closed.fulfill() }
        wait(for: [closed], timeout: 2)
        XCTAssertEqual(outcome.lock.withLock { outcome.payloads["mac"] }, [Data("pay".utf8)], "delivered once")
        XCTAssertEqual(outcome.lock.withLock { outcome.closed["mac"] } as? SecureChannel.ChannelError, .decryptFailed)
        withExtendedLifetime(macChannel) {}
    }

    func testWorksOverARealTCPConnection() throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let serverChannel = Locked<SecureChannel?>(nil)
        let ready = expectation(description: "both ready")
        ready.expectedFulfillmentCount = 2
        let received = expectation(description: "payload over TCP")
        let keys: Set<Data> = [phone.publicKey]
        listener.newConnectionHandler = { [mac, macId] connection in
            let channel = SecureChannel(transport: StreamTransport(connection: connection),
                                        role: .server(identity: mac, macId: macId, authorize: { keys.contains($0.key) }))
            serverChannel.set(channel)
            channel.start(onReady: { _ in ready.fulfill() },
                          onPayload: { data in if data == Data(repeating: 9, count: 100_000) { received.fulfill() } },
                          onClose: { _ in })
        }
        let listening = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.start(queue: DispatchQueue(label: "test.listener"))
        wait(for: [listening], timeout: 5)
        defer { listener.cancel() }

        let connection = NWConnection(host: "127.0.0.1", port: listener.port!, using: .tcp)
        let phoneChannel = SecureChannel(transport: StreamTransport(connection: connection), role: client())
        phoneChannel.start(onReady: { _ in ready.fulfill() }, onPayload: { _ in }, onClose: { _ in })
        wait(for: [ready], timeout: 5)
        phoneChannel.send(Data(repeating: 9, count: 100_000))
        wait(for: [received], timeout: 5)
        phoneChannel.close()
    }

    func testInviteSurvivesTheQRCodeRoundTrip() {
        let invite = LinkInvite.make(macId: macId, macName: "Sam's MacBook Pro", identity: mac, direct: ["192.168.1.20:52000"])
        XCTAssertTrue(invite.url.hasPrefix("aicodedeck://link?d="))
        XCTAssertEqual(LinkInvite(url: invite.url), invite)
        XCTAssertNil(LinkInvite(url: "https://example.com/link?d=abc"))
        XCTAssertNil(LinkInvite(url: "aicodedeck://link?d=bm90LWpzb24"))
    }

    func testPayloadsRoundTrip() {
        let tab = UUID()
        let samples: [RemotePayload] = [
            .message(.open(session: "abc")),
            .message(.tabs([RemoteTab(id: tab, session: "s", title: "Fix bug", busy: true, stopped: nil)])),
            .message(.sessions([RemoteSession(id: "s", title: "T", folder: "/x", status: "active",
                                              modified: Date(timeIntervalSince1970: 1_800_000_000),
                                              links: [RemoteLink(url: "https://claude.ai/artifact/x", title: "Doc")],
                                              runningElsewhere: false)])),
            .output(tab: tab, bytes: Data([0x1b, 0x5b, 0x48, 0x00, 0xff])),
            .input(tab: tab, bytes: Data("y\r".utf8)),
        ]
        for sample in samples {
            XCTAssertEqual(RemotePayload(sample.encoded()), sample)
        }
        XCTAssertNil(RemotePayload(Data([9, 1, 2])))
        XCTAssertNil(RemotePayload(Data([1, 1, 2])), "output without a full tab id")
    }
}

final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ new: T) { lock.withLock { value = new } }
}
