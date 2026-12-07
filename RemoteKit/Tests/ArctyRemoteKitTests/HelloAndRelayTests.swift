import Foundation
import Testing
@testable import ArctyRemoteKit

struct HelloAndRelayTests {
    @Test func serverHelloCarriesHosts() throws {
        let hello = ServerHello(macID: "mac", macName: "Mac", appVersion: "1", hosts: ["192.168.1.2", "100.101.102.103"])
        let decoded = try RemoteCoding.decode(ServerHello.self, from: RemoteCoding.encode(hello))
        #expect(decoded.hosts == ["192.168.1.2", "100.101.102.103"])
    }

    @Test func serverHelloFromAnOlderMacHasNoHosts() throws {
        let old = "{\"protocolVersion\":1,\"macID\":\"mac\",\"macName\":\"Mac\",\"appVersion\":\"0.1\"}"
        let decoded = try RemoteCoding.decode(ServerHello.self, from: Data(old.utf8))
        #expect(decoded.hosts == nil)
        #expect(decoded.macName == "Mac")
    }

    @Test func pairingLinkCarriesTheRelay() throws {
        let relay = RelayAddress(url: "https://relay.example", room: String(repeating: "a", count: 64), token: String(repeating: "b", count: 64))
        let link = PairingLink(macID: "mac", macName: "Mac", macKey: Data(repeating: 1, count: 32), code: "c", port: 1, hosts: ["h"], relay: relay)
        #expect(PairingLink(url: link.url)?.relay == relay)
        let direct = PairingLink(macID: "mac", macName: "Mac", macKey: Data(repeating: 1, count: 32), code: "c", port: 1, hosts: ["h"])
        #expect(PairingLink(url: direct.url)?.relay == nil)
    }

    @Test func unknownChatRoleDecodesAsNote() throws {
        let json = Data(#"{"id":"1","role":"summary","text":"x"}"#.utf8)
        #expect(try JSONDecoder().decode(RemoteChatItem.self, from: json).role == .note)
    }

    @Test func featuresAndNewMessagesRoundTrip() throws {
        let hello = ServerHello(macID: "mac", macName: "Mac", appVersion: "1", features: [RemoteFeature.tabs, RemoteFeature.chat])
        #expect(try RemoteCoding.decode(ServerHello.self, from: RemoteCoding.encode(hello)).features == ["tabs", "chat"])
        let messages: [ClientMessage] = [.newTab(spaceID: nil, agent: "claude"), .closeTab(tabID: "t"), .watchChat(paneID: "p"), .watchChat(paneID: nil)]
        for message in messages {
            #expect(try RemoteCoding.decode(ClientMessage.self, from: RemoteCoding.encode(message)) == message)
        }
        let chat = ServerMessage.chat(RemoteChat(paneID: "p", found: true, items: [RemoteChatItem(id: "1", role: .assistant, text: "**Done**")]))
        #expect(try RemoteCoding.decode(ServerMessage.self, from: RemoteCoding.encode(chat)) == chat)
    }

    /// A phone from before tabs and chat reads a newer Mac's state: the extra field is ignored.
    @Test func stateWithAgentsDecodesWithoutThem() throws {
        let state = RemoteState(spaces: [], panes: [], agents: ["claude"])
        let decoded = try RemoteCoding.decode(RemoteState.self, from: RemoteCoding.encode(state))
        #expect(decoded.agents == ["claude"])
        let old = "{\"spaces\":[],\"panes\":[]}"
        #expect(try RemoteCoding.decode(RemoteState.self, from: Data(old.utf8)).agents == nil)
    }

    /// The relay (relay/src/index.js) computes the same hashes; these values pin both sides.
    @Test func relayHashesMatchTheRelay() {
        let secret = String(repeating: "00", count: 32)
        #expect(Relay.room(forSecret: secret) == "ba975904bc7fd435d15a1cee8aae83a984c7b0dd12309e7945547c5b5e2c05f4")
        #expect(Relay.tokenHash(secret) == "1c607e066ff9311f94f7e1f5a564e47da8ae4192400633572f750bb0f3d6c91d")
        #expect(Relay.makeSecret().count == 64)
    }
}
