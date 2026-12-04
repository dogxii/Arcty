import Foundation

/// What the Mac's QR code carries:
/// `arcty://pair?v=1&id=<macID>&n=<name>&k=<static key>&c=<one-time code>&p=<port>&h=<host,host>`
/// plus, when the Mac uses a relay, `r=<relay url>&rm=<room>&rt=<one-time token>`.
/// The key is public; the code is the secret, single use and short-lived.
public struct PairingLink: Equatable, Sendable {
    public var macID: String
    public var macName: String
    /// The Mac's Curve25519 static public key (32 bytes).
    public var macKey: Data
    public var code: String
    public var port: UInt16
    /// Addresses to try when Bonjour can't see the Mac (other network, Tailscale).
    public var hosts: [String]
    /// Lets a phone pair from anywhere; the token works only while this code does.
    public var relay: RelayAddress?

    public init(macID: String, macName: String, macKey: Data, code: String, port: UInt16, hosts: [String], relay: RelayAddress? = nil) {
        self.macID = macID
        self.macName = macName
        self.macKey = macKey
        self.code = code
        self.port = port
        self.hosts = hosts
        self.relay = relay
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = "arcty"
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "v", value: String(RemoteProtocol.version)),
            URLQueryItem(name: "id", value: macID),
            URLQueryItem(name: "n", value: macName),
            URLQueryItem(name: "k", value: macKey.base64URLEncoded),
            URLQueryItem(name: "c", value: code),
            URLQueryItem(name: "p", value: String(port)),
            URLQueryItem(name: "h", value: hosts.joined(separator: ","))
        ]
        if let relay {
            c.queryItems! += [
                URLQueryItem(name: "r", value: relay.url),
                URLQueryItem(name: "rm", value: relay.room),
                URLQueryItem(name: "rt", value: relay.token)
            ]
        }
        return c.url!
    }

    public init?(url: URL) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "arcty", c.host == "pair" else { return nil }
        var q: [String: String] = [:]
        for item in c.queryItems ?? [] { q[item.name] = item.value }
        guard q["v"] == String(RemoteProtocol.version),
              let id = q["id"], !id.isEmpty,
              let key = q["k"].flatMap(Data.init(base64URLEncoded:)), key.count == Noise.keyLength,
              let code = q["c"], !code.isEmpty,
              let port = q["p"].flatMap(UInt16.init) else { return nil }
        self.init(
            macID: id,
            macName: q["n"] ?? "Mac",
            macKey: key,
            code: code,
            port: port,
            hosts: (q["h"] ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty },
            relay: q["r"].flatMap { url in
                guard let room = q["rm"], let token = q["rt"], !room.isEmpty, !token.isEmpty else { return nil }
                return RelayAddress(url: url, room: room, token: token)
            }
        )
    }

    public init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    /// A fresh one-time code (128 bits).
    public static func makeCode() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max) }
        return Data(bytes).base64URLEncoded
    }
}

extension Data {
    public var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(base64URLEncoded string: String) {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}

/// Constant-time comparison for secrets.
public func constantTimeEquals(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var diff: UInt8 = 0
    for i in x.indices { diff |= x[i] ^ y[i] }
    return diff == 0
}
