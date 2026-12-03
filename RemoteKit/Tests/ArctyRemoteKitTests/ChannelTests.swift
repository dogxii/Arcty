import Foundation
import Network
import Testing
@testable import ArctyRemoteKit

/// Real TCP on 127.0.0.1: handshake, authorization and messages both ways.
@Suite(.serialized) struct ChannelTests {
    final class Server: @unchecked Sendable {
        let identity = Noise.PrivateKey()
        let listener: NWListener
        let queue = DispatchQueue(label: "test.server")
        var allow: (Data, ClientHello) -> Bool = { _, _ in true }
        var accepted: [SecureChannel] = []
        var received: [Data] = []

        init() throws {
            listener = try NWListener(using: SecureChannel.parameters(), on: .any)
        }

        func start() async throws -> UInt16 {
            listener.newConnectionHandler = { [self] connection in
                SecureChannel.accept(connection, identity: identity, authorize: { key, hello, reply in
                    reply(self.allow(key, hello) ? ServerHello(macID: "mac", macName: "Test Mac", appVersion: "1") : nil)
                }, completion: { result in
                    guard case .success(let (channel, _)) = result else { return }
                    self.queue.sync { self.accepted.append(channel) }
                    channel.start(onMessage: { data in
                        self.queue.sync { self.received.append(data) }
                        channel.send(Data("echo:".utf8) + data)
                    }, onClose: { _ in })
                })
            }
            return try await withCheckedThrowingContinuation { c in
                let once = Once<Void>()
                listener.stateUpdateHandler = { [listener] state in
                    switch state {
                    case .ready: if once.claim() { c.resume(returning: listener.port!.rawValue) }
                    case .failed(let e): if once.claim() { c.resume(throwing: e) }
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }
    }

    final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []
        func add(_ d: Data) { lock.lock(); items.append(d); lock.unlock() }
        var all: [Data] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private func endpoint(_ port: UInt16) -> NWEndpoint {
        .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    }

    @Test func pairedPhoneConnectsAndTalks() async throws {
        let server = try Server()
        let port = try await server.start()
        defer { server.listener.cancel() }
        let phone = Noise.PrivateKey()

        let (channel, hello) = try await SecureChannel.connect(
            to: endpoint(port), identity: phone, macKey: server.identity.publicKey.rawRepresentation,
            hello: ClientHello(deviceName: "iPhone", appVersion: "1")
        )
        #expect(hello.macName == "Test Mac")
        let inbox = Inbox()
        channel.start(onMessage: { inbox.add($0) }, onClose: { _ in })
        for n in 0..<20 { channel.send(Data("m\(n)".utf8)) }

        try await waitUntil { inbox.all.count == 20 }
        #expect(inbox.all.first == Data("echo:m0".utf8))
        #expect(inbox.all.last == Data("echo:m19".utf8))
        #expect(server.queue.sync { server.accepted.first?.remoteStatic } == phone.publicKey.rawRepresentation)
        channel.close()
    }

    @Test func unauthorizedPhoneIsDropped() async throws {
        let server = try Server()
        server.allow = { _, hello in hello.pairingCode == "right" }
        let port = try await server.start()
        defer { server.listener.cancel() }

        await #expect(throws: SecureChannel.Failure.rejected) {
            _ = try await SecureChannel.connect(
                to: endpoint(port), identity: Noise.PrivateKey(), macKey: server.identity.publicKey.rawRepresentation,
                hello: ClientHello(deviceName: "iPhone", appVersion: "1", pairingCode: "wrong")
            )
        }
        let (ok, _) = try await SecureChannel.connect(
            to: endpoint(port), identity: Noise.PrivateKey(), macKey: server.identity.publicKey.rawRepresentation,
            hello: ClientHello(deviceName: "iPhone", appVersion: "1", pairingCode: "right")
        )
        ok.close()
    }

    @Test func wrongMacKeyNeverConnects() async throws {
        let server = try Server()
        let port = try await server.start()
        defer { server.listener.cancel() }

        await #expect(throws: SecureChannel.Failure.rejected) {
            _ = try await SecureChannel.connect(
                to: endpoint(port), identity: Noise.PrivateKey(), macKey: Noise.PrivateKey().publicKey.rawRepresentation,
                hello: ClientHello(deviceName: "iPhone", appVersion: "1")
            )
        }
        #expect(server.queue.sync { server.accepted.isEmpty })
    }

    @Test func garbageDoesNotCrashTheServer() async throws {
        let server = try Server()
        let port = try await server.start()
        defer { server.listener.cancel() }

        let raw = NWConnection(to: endpoint(port), using: .tcp)
        raw.start(queue: .global())
        raw.send(content: Data([0xFF, 0xFF, 0xFF, 0xFF, 1, 2, 3]), completion: .idempotent)
        try await Task.sleep(for: .milliseconds(200))
        raw.cancel()

        // Still serving.
        let (ok, _) = try await SecureChannel.connect(
            to: endpoint(port), identity: Noise.PrivateKey(), macKey: server.identity.publicKey.rawRepresentation,
            hello: ClientHello(deviceName: "iPhone", appVersion: "1")
        )
        ok.close()
    }

    @Test func closedPortFailsFast() async throws {
        let start = Date()
        await #expect(throws: (any Error).self) {
            _ = try await SecureChannel.connect(
                to: endpoint(9), identity: Noise.PrivateKey(), macKey: Noise.PrivateKey().publicKey.rawRepresentation,
                hello: ClientHello(deviceName: "iPhone", appVersion: "1"), timeout: 5
            )
        }
        #expect(Date().timeIntervalSince(start) < 5.5)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("timed out")
    }
}
