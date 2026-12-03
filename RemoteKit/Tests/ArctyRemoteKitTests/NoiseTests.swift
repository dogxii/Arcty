import CryptoKit
import Foundation
import Testing
@testable import ArctyRemoteKit

@Suite struct NoiseTests {
    let mac = Noise.PrivateKey()
    let phone = Noise.PrivateKey()
    let prologue = RemoteProtocol.prologue

    private func handshake(macKeyOnPhone: Data? = nil) throws -> (phone: NoiseTransport, mac: NoiseTransport, seenPhoneKey: Data, payload: Data) {
        var i = NoiseIKInitiator(localStatic: phone, remoteStatic: macKeyOnPhone ?? mac.publicKey.rawRepresentation, prologue: prologue)
        var r = NoiseIKResponder(localStatic: mac, prologue: prologue)
        let m1 = try i.writeMessage1(payload: Data("hello mac".utf8))
        let (seen, payload) = try r.readMessage1(m1)
        let (m2, macT) = try r.writeMessage2(payload: Data("hello phone".utf8))
        let (reply, phoneT) = try i.readMessage2(m2)
        #expect(reply == Data("hello phone".utf8))
        return (phoneT, macT, seen, payload)
    }

    @Test func handshakeAuthenticatesBothSidesAndAgreesOnKeys() throws {
        var (p, m, seen, payload) = try handshake()
        #expect(seen == phone.publicKey.rawRepresentation)
        #expect(payload == Data("hello mac".utf8))
        #expect(p.handshakeHash == m.handshakeHash)

        for n in 0..<50 {
            let text = Data("message \(n)".utf8)
            #expect(try m.open(p.seal(text)) == text)
            #expect(try p.open(m.seal(text)) == text)
        }
    }

    @Test func payloadIsNotSentInTheClear() throws {
        var i = NoiseIKInitiator(localStatic: phone, remoteStatic: mac.publicKey.rawRepresentation, prologue: prologue)
        let secret = Data("pairing-code-123456".utf8)
        let m1 = try i.writeMessage1(payload: secret)
        #expect(m1.range(of: secret) == nil)
        #expect(m1.range(of: phone.publicKey.rawRepresentation) == nil)
    }

    @Test func wrongMacKeyFails() throws {
        // A phone that scanned some other Mac's key can't talk to this one.
        let impostor = Noise.PrivateKey().publicKey.rawRepresentation
        var i = NoiseIKInitiator(localStatic: phone, remoteStatic: impostor, prologue: prologue)
        var r = NoiseIKResponder(localStatic: mac, prologue: prologue)
        let m1 = try i.writeMessage1(payload: Data())
        #expect(throws: Noise.Failure.decryptFailed) { try r.readMessage1(m1) }
    }

    @Test func differentPrologueFails() throws {
        var i = NoiseIKInitiator(localStatic: phone, remoteStatic: mac.publicKey.rawRepresentation, prologue: Data("other".utf8))
        var r = NoiseIKResponder(localStatic: mac, prologue: prologue)
        let m1 = try i.writeMessage1(payload: Data())
        #expect(throws: Noise.Failure.decryptFailed) { try r.readMessage1(m1) }
    }

    @Test func tamperedHandshakeFails() throws {
        var i = NoiseIKInitiator(localStatic: phone, remoteStatic: mac.publicKey.rawRepresentation, prologue: prologue)
        var r = NoiseIKResponder(localStatic: mac, prologue: prologue)
        var m1 = try i.writeMessage1(payload: Data("x".utf8))
        m1[m1.count - 1] ^= 0x01
        #expect(throws: Noise.Failure.decryptFailed) { try r.readMessage1(m1) }
    }

    @Test func tamperedReplayedAndReorderedMessagesFail() throws {
        var (p, m, _, _) = try handshake()

        var tampered = try p.seal(Data("rm -rf".utf8))
        tampered[0] ^= 0x80
        #expect(throws: Noise.Failure.decryptFailed) { try m.open(tampered) }

        // Fresh pair: replay.
        (p, m, _, _) = try handshake()
        let first = try p.seal(Data("1".utf8))
        _ = try m.open(first)
        #expect(throws: Noise.Failure.decryptFailed) { try m.open(first) }

        // Fresh pair: reorder.
        (p, m, _, _) = try handshake()
        let a = try p.seal(Data("a".utf8))
        let b = try p.seal(Data("b".utf8))
        #expect(throws: Noise.Failure.decryptFailed) { try m.open(b) }
        _ = a
    }

    @Test func sessionsHaveDistinctKeys() throws {
        let (p1, _, _, _) = try handshake()
        let (p2, _, _, _) = try handshake()
        #expect(p1.handshakeHash != p2.handshakeHash)
    }

    @Test func truncatedMessagesAreRejected() throws {
        var r = NoiseIKResponder(localStatic: mac, prologue: prologue)
        #expect(throws: Noise.Failure.badMessage) { try r.readMessage1(Data(count: 40)) }
        var i = NoiseIKInitiator(localStatic: phone, remoteStatic: mac.publicKey.rawRepresentation, prologue: prologue)
        _ = try i.writeMessage1(payload: Data())
        #expect(throws: Noise.Failure.badMessage) { try i.readMessage2(Data(count: 10)) }
    }
}

@Suite struct PairingLinkTests {
    @Test func roundTrips() throws {
        let link = PairingLink(
            macID: "8C1F-AA", macName: "Dog's MacBook Pro", macKey: Noise.PrivateKey().publicKey.rawRepresentation,
            code: PairingLink.makeCode(), port: 47821, hosts: ["192.168.1.20", "mac.tail1234.ts.net"]
        )
        let parsed = try #require(PairingLink(url: link.url))
        #expect(parsed == link)
        #expect(PairingLink(string: " \(link.url.absoluteString)\n") == link)
    }

    @Test func rejectsForeignOrBrokenLinks() {
        #expect(PairingLink(string: "https://example.com/pair?v=1") == nil)
        #expect(PairingLink(string: "arcty://pair?v=2&id=x&k=AAAA&c=x&p=1") == nil)
        #expect(PairingLink(string: "arcty://pair?v=1&id=x&k=AAAA&c=x&p=1") == nil) // short key
    }

    @Test func codesAreRandomAndLongEnough() {
        let a = PairingLink.makeCode(), b = PairingLink.makeCode()
        #expect(a != b)
        #expect((Data(base64URLEncoded: a)?.count ?? 0) == 16)
    }

    @Test func constantTimeCompare() {
        #expect(constantTimeEquals("abc", "abc"))
        #expect(!constantTimeEquals("abc", "abd"))
        #expect(!constantTimeEquals("abc", "ab"))
    }
}

@Suite struct MessageTests {
    @Test func messagesRoundTrip() throws {
        let state = RemoteState(
            spaces: [RemoteSpace(id: "s", name: "Work", colorHex: "#2B8FFF")],
            panes: [RemotePane(id: "p", spaceID: "s", tabID: "t", name: "Claude 1", agent: "claude", activity: .waiting,
                               topic: "Fix login", folder: "demo", branch: "main", command: nil, order: 0)]
        )
        for m in [ServerMessage.state(state), .screen(RemoteScreen(paneID: "p", vt: "\u{1B}[1mhi\r\n")), .error("x"), .pong] {
            #expect(try RemoteCoding.decode(ServerMessage.self, from: RemoteCoding.encode(m)) == m)
        }
        for m in [ClientMessage.watch(paneID: "p"), .watch(paneID: nil), .input(paneID: "p", text: "yes"), .key(paneID: "p", key: .escape), .ping] {
            #expect(try RemoteCoding.decode(ClientMessage.self, from: RemoteCoding.encode(m)) == m)
        }
    }
}
