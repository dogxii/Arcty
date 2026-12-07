import ArctyRemoteKit
import Foundation
import Network

// Dev client for Arcty's remote server — what the iPhone app does, from a terminal.
//
//   arcty-remote --profile <file> pair '<arcty://pair link>'
//   arcty-remote --profile <file> state
//   arcty-remote --profile <file> screen <paneID>
//   arcty-remote --profile <file> send <paneID> <text>
//   arcty-remote --profile <file> key <paneID> <enter|escape|up|down|interrupt|…>
//   arcty-remote --profile <file> image <paneID> <jpeg or png file>
//   arcty-remote --profile <file> new <spaceID|-> <agent|->     (prints the new pane)
//   arcty-remote --profile <file> close <tabID>
//   arcty-remote --profile <file> chat <paneID>
//
// ARCTY_REMOTE_VIA=relay skips direct addresses and connects through the relay only.

struct Profile: Codable {
    var key: String
    var macKey: String?
    var hosts: [String] = []
    var port: UInt16 = RemoteProtocol.defaultPort
    var relay: RelayAddress?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2, args[0] == "--profile" else { fail("usage: arcty-remote --profile <file> <pair|state|screen|send|key> …") }
let profileURL = URL(fileURLWithPath: args[1])
args.removeFirst(2)
guard let command = args.first else { fail("missing command") }

var profile = (try? JSONDecoder().decode(Profile.self, from: Data(contentsOf: profileURL)))
    ?? Profile(key: Noise.PrivateKey().rawRepresentation.base64URLEncoded)
let identity = try Noise.PrivateKey(rawRepresentation: Data(base64URLEncoded: profile.key)!)
var pairingCode: String?

if command == "pair" {
    guard args.count >= 2, let link = PairingLink(string: args[1]) else { fail("bad pairing link") }
    profile.macKey = link.macKey.base64URLEncoded
    profile.hosts = link.hosts
    profile.port = link.port
    profile.relay = link.relay
    pairingCode = link.code
}
guard let macKey = profile.macKey.flatMap(Data.init(base64URLEncoded:)) else { fail("not paired: run pair first") }

@MainActor func connect() async throws -> (SecureChannel, ServerHello) {
    var lastError: Error = SecureChannel.Failure.closed
    let hello = ClientHello(deviceName: "arcty-remote CLI", appVersion: "dev", pairingCode: pairingCode)
    let relayOnly = ProcessInfo.processInfo.environment["ARCTY_REMOTE_VIA"] == "relay"
    for host in relayOnly ? [] : ["127.0.0.1"] + profile.hosts {
        do {
            return try await SecureChannel.connect(
                to: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: profile.port)!),
                identity: identity, macKey: macKey,
                hello: hello,
                timeout: 4
            )
        } catch {
            lastError = error
            if case SecureChannel.Failure.rejected = error { throw error }
        }
    }
    if let relay = profile.relay {
        FileHandle.standardError.write(Data("trying relay \(relay.url)\n".utf8))
        return try await SecureChannel.connect(relay: relay, identity: identity, macKey: macKey, hello: hello)
    }
    throw lastError
}

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ServerMessage, Never>?
    private var queued: [ServerMessage] = []
    func put(_ m: ServerMessage) {
        lock.lock()
        if let c = continuation { continuation = nil; lock.unlock(); c.resume(returning: m); return }
        queued.append(m); lock.unlock()
    }
    func next() async -> ServerMessage {
        await withCheckedContinuation { c in
            lock.lock()
            if !queued.isEmpty { let m = queued.removeFirst(); lock.unlock(); c.resume(returning: m); return }
            continuation = c; lock.unlock()
        }
    }
}

func stripVT(_ s: String) -> String {
    s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]|\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)", with: "", options: .regularExpression)
        .replacingOccurrences(of: "\r", with: "")
}

let (channel, hello) = try await connect()
if let hosts = hello.hosts, !hosts.isEmpty { profile.hosts = hosts }
profile.relay = hello.relay
try JSONEncoder().encode(profile).write(to: profileURL)
FileHandle.standardError.write(Data("connected to \(hello.macName) (protocol \(hello.protocolVersion))\(hello.relay == nil ? "" : ", relay known")\n".utf8))
let inbox = Inbox()
channel.start(onMessage: { data in
    if let m = try? RemoteCoding.decode(ServerMessage.self, from: data) { inbox.put(m) }
}, onClose: { error in
    FileHandle.standardError.write(Data("closed: \(String(describing: error))\n".utf8))
    exit(error == nil ? 0 : 2)
})

func nextState() async -> RemoteState {
    while true { if case .state(let s) = await inbox.next() { return s } }
}
func nextScreen() async -> RemoteScreen {
    while true { if case .screen(let s) = await inbox.next() { return s } }
}

switch command {
case "pair":
    print("paired")
case "state":
    let state = await nextState()
    print("features: \((hello.features ?? []).joined(separator: ",")); agents: \((state.agents ?? []).joined(separator: ","))")
    for pane in state.panes {
        let space = state.spaces.first { $0.id == pane.spaceID }?.name ?? "?"
        print([pane.id, pane.tabID, space, pane.name, pane.agent.isEmpty ? "-" : pane.agent, pane.activity.rawValue, pane.topic ?? "", pane.folder].joined(separator: "\t"))
    }
case "screen":
    guard args.count >= 2 else { fail("screen <paneID>") }
    channel.send(ClientMessage.watch(paneID: args[1]))
    let t0 = Date()
    let screen = await nextScreen()
    print(stripVT(screen.vt))
    FileHandle.standardError.write(Data(String(format: "screen: %d bytes in %.0f ms\n", screen.vt.utf8.count, Date().timeIntervalSince(t0) * 1000).utf8))
case "image":
    guard args.count >= 3, let data = FileManager.default.contents(atPath: args[2]) else { fail("image <paneID> <jpeg or png file>") }
    channel.send(ClientMessage.watch(paneID: args[1]))
    _ = await nextScreen()
    channel.send(ClientMessage.image(paneID: args[1], data: data))
    let after = await nextScreen()
    print(stripVT(after.vt))
case "send", "key":
    guard args.count >= 3 else { fail("\(command) <paneID> <value>") }
    channel.send(ClientMessage.watch(paneID: args[1]))
    _ = await nextScreen()
    if command == "send" {
        channel.send(ClientMessage.input(paneID: args[1], text: args[2]))
    } else {
        guard let key = RemoteKey(rawValue: args[2]) else { fail("keys: \(RemoteKey.allCases.map(\.rawValue))") }
        channel.send(ClientMessage.key(paneID: args[1], key: key))
    }
    let after = await nextScreen()
    print(stripVT(after.vt))
case "new":
    guard args.count >= 3 else { fail("new <spaceID|-> <agent|->") }
    _ = await nextState()
    channel.send(ClientMessage.newTab(spaceID: args[1] == "-" ? nil : args[1], agent: args[2] == "-" ? "" : args[2]))
    while true {
        switch await inbox.next() {
        case .opened(let paneID): print(paneID)
        case .error(let text): fail(text)
        default: continue
        }
        break
    }
case "close":
    guard args.count >= 2 else { fail("close <tabID>") }
    let before = await nextState()
    channel.send(ClientMessage.closeTab(tabID: args[1]))
    while true {
        switch await inbox.next() {
        case .state(let s) where s.panes.count != before.panes.count: print("closed; \(s.panes.count) panes left")
        case .error(let text): fail(text)
        default: continue
        }
        break
    }
case "chat":
    guard args.count >= 2 else { fail("chat <paneID>") }
    channel.send(ClientMessage.watchChat(paneID: args[1]))
    let deadline = Date().addingTimeInterval(Double(ProcessInfo.processInfo.environment["ARCTY_CHAT_WAIT"] ?? "") ?? 30)
    while Date() < deadline {
        guard case .chat(let chat) = await inbox.next() else { continue }
        FileHandle.standardError.write(Data("chat: found=\(chat.found) items=\(chat.items.count)\n".utf8))
        guard chat.found else { continue }
        for item in chat.items.suffix(Int(ProcessInfo.processInfo.environment["ARCTY_CHAT_LAST"] ?? "") ?? 12) {
            var line = "[\(item.role.rawValue)] " + item.text.prefix(70).replacingOccurrences(of: "\n", with: " ⏎ ")
            if let tool = item.tool {
                line += "  {\(tool.name)\(tool.added.map { " +\($0)" } ?? "")\(tool.removed.map { " -\($0)" } ?? "")\(tool.failed == true ? " FAILED" : "")}"
            }
            print(line)
        }
        break
    }
default:
    fail("unknown command \(command)")
}
channel.close()
try await Task.sleep(for: .milliseconds(100))
