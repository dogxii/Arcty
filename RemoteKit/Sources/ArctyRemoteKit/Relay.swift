import CryptoKit
import Foundation
import Network

/// Where a phone finds its Mac when they aren't on the same network: a room on a relay that
/// only splices two WebSockets together. Everything inside is still the Noise channel, so the
/// relay sees timing and sizes, never content, and can't pose as either side.
///
/// - The Mac holds a secret; the room is a hash of it, so only the Mac can open its room.
/// - Each paired phone gets its own token. The Mac tells the relay which token hashes may knock;
///   removing a phone removes its token. The relay never learns the secret's owner or a token.
public struct RelayAddress: Codable, Sendable, Equatable {
    /// `https://…` (or `http://localhost…` for a local relay in development).
    public var url: String
    public var room: String
    public var token: String

    public init(url: String, room: String, token: String) {
        self.url = url
        self.room = room
        self.token = token
    }
}

public enum Relay {
    /// The room a Mac secret opens: hex SHA-256 of `arcty-room:<secret hex>`. The relay checks it.
    public static func room(forSecret secret: String) -> String {
        hexSHA256("arcty-room:" + secret)
    }

    /// What the relay stores for a phone token.
    public static func tokenHash(_ token: String) -> String {
        hexSHA256("arcty-token:" + token)
    }

    /// 32 random bytes as hex: Mac secrets and phone tokens.
    public static func makeSecret() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
    }

    static func hexSHA256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A WebSocket connection to `<base>/v1/<path>` carrying `headers` in the upgrade request.
    public static func connection(base: String, path: String, headers: [(String, String)]) -> NWConnection? {
        guard var c = URLComponents(string: base) else { return nil }
        switch c.scheme {
        case "https": c.scheme = "wss"
        case "http": c.scheme = "ws"
        default: return nil
        }
        c.path = (c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path) + "/v1/" + path
        guard let url = c.url else { return nil }
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = RemoteProtocol.maxFrameSize
        ws.setAdditionalHeaders(headers)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        // Notice a dead path (sleep, network change) within about half a minute.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: c.scheme == "wss" ? NWProtocolTLS.Options() : nil, tcp: tcp)
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return NWConnection(to: .url(url), using: params)
    }

    static func isWebSocket(_ connection: NWConnection) -> Bool {
        connection.parameters.defaultProtocolStack.applicationProtocols.contains { $0 is NWProtocolWebSocket.Options }
    }

    /// Reads one text message (the relay's control messages).
    public static func receiveText(on connection: NWConnection, completion: @escaping @Sendable (String?) -> Void) {
        connection.receiveMessage { data, context, _, error in
            guard error == nil, let data,
                  let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
                  meta.opcode == .text else { return completion(nil) }
            completion(String(decoding: data, as: UTF8.self))
        }
    }

    public static func sendText(_ text: String, on connection: NWConnection, completion: (@Sendable (Error?) -> Void)? = nil) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true,
                        completion: .contentProcessed { completion?($0) })
    }
}
