import Foundation

public enum RemoteProtocol {
    /// Bumped on incompatible message changes; both sides refuse other versions.
    public static let version = 1
    /// Bound into the Noise handshake: a key exchange for anything else won't verify.
    public static let prologue = Data("arcty-remote/1".utf8)
    public static let bonjourType = "_arcty._tcp"
    public static let defaultPort: UInt16 = 47821
    /// Upper bound for one frame (a full screen with colors is ~30 KB).
    public static let maxFrameSize = 4 << 20
    /// Largest image the phone sends (base64 in JSON must still fit a frame).
    public static let maxImageSize = 2_500_000
}

// MARK: - Models (what the Mac's sidebar shows)

public enum RemoteActivity: String, Codable, Sendable, CaseIterable {
    /// Nothing running.
    case idle
    /// A plain command (npm, cargo…) is running.
    case busy
    /// An agent is working.
    case working
    /// An agent asks for approval or an answer.
    case waiting
    /// An agent finished and the user hasn't looked yet.
    case finished

    public var needsYou: Bool { self == .waiting || self == .finished }
}

public struct RemoteSpace: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var colorHex: String

    public init(id: String, name: String, colorHex: String) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }
}

public struct RemotePane: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var spaceID: String
    public var tabID: String
    /// "Claude 2", a custom name, or the folder for a shell.
    public var name: String
    /// Agent raw value ("claude", "codex", "agy"…), empty for a shell.
    public var agent: String
    public var activity: RemoteActivity
    /// What the agent is working on ("Fix login bug").
    public var topic: String?
    public var folder: String
    public var branch: String?
    /// Job in a shell pane ("npm").
    public var command: String?
    /// Position in the Mac's sidebar (tab order, then pane order).
    public var order: Int

    public init(id: String, spaceID: String, tabID: String, name: String, agent: String, activity: RemoteActivity,
                topic: String?, folder: String, branch: String?, command: String?, order: Int) {
        self.id = id
        self.spaceID = spaceID
        self.tabID = tabID
        self.name = name
        self.agent = agent
        self.activity = activity
        self.topic = topic
        self.folder = folder
        self.branch = branch
        self.command = command
        self.order = order
    }
}

public struct RemoteState: Codable, Sendable, Equatable {
    public var spaces: [RemoteSpace]
    public var panes: [RemotePane]
    /// The Mac's terminal colors, so screens look the same on the phone (nil from older Macs).
    public var theme: RemoteTheme?
    /// Agents the Mac can start in a new tab ("claude", "codex"…), as its New Tab launcher
    /// offers them (nil from older Macs).
    public var agents: [String]?

    public init(spaces: [RemoteSpace], panes: [RemotePane], theme: RemoteTheme? = nil, agents: [String]? = nil) {
        self.spaces = spaces
        self.panes = panes
        self.theme = theme
        self.agents = agents
    }
}

/// Terminal colors as "#RRGGBB": background, foreground and ANSI 0–15.
public struct RemoteTheme: Codable, Sendable, Equatable {
    public var background: String
    public var foreground: String
    public var ansi: [String]

    public init(background: String, foreground: String, ansi: [String]) {
        self.background = background
        self.foreground = foreground
        self.ansi = ansi
    }
}

/// The visible screen of a pane as VT text: printable text, CR/LF and SGR color sequences.
public struct RemoteScreen: Codable, Sendable, Equatable {
    public var paneID: String
    public var vt: String

    public init(paneID: String, vt: String) {
        self.paneID = paneID
        self.vt = vt
    }
}

/// An agent's conversation, read from the transcript it saves on the Mac: what the phone shows
/// as a chat. Replies still go to the terminal (`input`), so the agent is the same either way.
public struct RemoteChat: Codable, Sendable, Equatable {
    public var paneID: String
    /// False until the Mac has found the conversation (a fresh agent hasn't written one yet).
    public var found: Bool
    /// The most recent messages, oldest first.
    public var items: [RemoteChatItem]

    public init(paneID: String, found: Bool, items: [RemoteChatItem]) {
        self.paneID = paneID
        self.found = found
        self.items = items
    }
}

public struct RemoteChatItem: Codable, Sendable, Equatable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
        /// A tool the agent ran, as one line ("Bash: npm test").
        case tool
        /// Something that happened rather than was said: "Interrupted".
        case note

        /// A role from a newer Mac shows as a note rather than dropping the whole chat.
        public init(from decoder: Decoder) throws {
            self = Role(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .note
        }
    }

    /// Stable across updates (the line's position in the transcript).
    public var id: String
    public var role: Role
    /// Markdown for the agent's messages, plain text otherwise; for a tool, the whole line.
    public var text: String
    /// For `.tool`: what ran, for richer display.
    public var tool: RemoteToolCall?

    public init(id: String, role: Role, text: String, tool: RemoteToolCall? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.tool = tool
    }
}

public struct RemoteToolCall: Codable, Sendable, Equatable {
    /// "Bash", "Edit", "apply_patch"…
    public var name: String
    /// Its target: a command, a file name, a pattern.
    public var detail: String?
    /// Lines an edit adds and removes.
    public var added: Int?
    public var removed: Int?
    /// The tool reported an error.
    public var failed: Bool?

    public init(name: String, detail: String? = nil, added: Int? = nil, removed: Int? = nil, failed: Bool? = nil) {
        self.name = name
        self.detail = detail
        self.added = added
        self.removed = removed
        self.failed = failed
    }
}

/// Keys the phone can press (things the iOS keyboard lacks).
public enum RemoteKey: String, Codable, Sendable, CaseIterable {
    case enter, escape, tab, shiftTab, up, down, left, right, backspace, interrupt

    /// Bytes a terminal would send for the key.
    public var bytes: String {
        switch self {
        case .enter: return "\r"
        case .escape: return "\u{1B}"
        case .tab: return "\t"
        case .shiftTab: return "\u{1B}[Z"
        case .up: return "\u{1B}[A"
        case .down: return "\u{1B}[B"
        case .right: return "\u{1B}[C"
        case .left: return "\u{1B}[D"
        case .backspace: return "\u{7F}"
        case .interrupt: return "\u{03}"
        }
    }
}

// MARK: - Handshake payloads

/// Inside the phone's (encrypted) first handshake message.
public struct ClientHello: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var deviceName: String
    public var appVersion: String
    /// Only when pairing: the one-time code from the QR code.
    public var pairingCode: String?

    public init(deviceName: String, appVersion: String, pairingCode: String? = nil, protocolVersion: Int = RemoteProtocol.version) {
        self.protocolVersion = protocolVersion
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.pairingCode = pairingCode
    }
}

/// The Mac's reply when it accepts the phone.
public struct ServerHello: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var macID: String
    public var macName: String
    public var appVersion: String
    /// The Mac's current addresses, so a phone paired earlier learns new ones (the Mac joined
    /// Tailscale, its Wi-Fi address changed). Optional: older Macs don't send it.
    public var hosts: [String]?
    /// Where to reach this Mac from anywhere, with this phone's own token. Nil while the Mac
    /// doesn't use a relay (then a phone forgets the one it had).
    public var relay: RelayAddress?
    /// What this Mac understands beyond the first version (`RemoteFeature`); nil from older Macs.
    /// The phone only offers what the Mac can do.
    public var features: [String]?

    public init(macID: String, macName: String, appVersion: String, hosts: [String]? = nil,
                relay: RelayAddress? = nil, features: [String]? = nil, protocolVersion: Int = RemoteProtocol.version) {
        self.protocolVersion = protocolVersion
        self.macID = macID
        self.macName = macName
        self.appVersion = appVersion
        self.hosts = hosts
        self.relay = relay
        self.features = features
    }
}

/// Additions to protocol 1, announced in `ServerHello.features`. A phone sends the matching
/// messages only to a Mac that lists them, so old and new versions keep working together.
public enum RemoteFeature {
    /// `newTab` / `closeTab`, `opened`, and `RemoteState.agents`.
    public static let tabs = "tabs"
    /// `watchChat` and `chat`.
    public static let chat = "chat"
}

// MARK: - Session messages

public enum ClientMessage: Codable, Sendable, Equatable {
    /// Stream this pane's screen (nil: stop).
    case watch(paneID: String?)
    /// Type text into a pane (sent as-is; add `.enter` to submit).
    case input(paneID: String, text: String)
    case key(paneID: String, key: RemoteKey)
    /// A photo for the agent: the Mac saves it and types its path into the pane (JPEG or PNG,
    /// at most `maxImageSize`).
    case image(paneID: String, data: Data)
    case ping
    /// Opens a tab in a space (nil: the Mac's current one) running `agent`, or a shell when
    /// it's empty. The Mac answers with `opened`. Needs `RemoteFeature.tabs`.
    case newTab(spaceID: String?, agent: String)
    /// Closes a tab the way ⌘W does on the Mac: its processes keep running for a while and
    /// ⇧⌘T brings it back. Needs `RemoteFeature.tabs`.
    case closeTab(tabID: String)
    /// Stream this pane's conversation as a chat (nil: stop). Needs `RemoteFeature.chat`.
    case watchChat(paneID: String?)
}

public enum ServerMessage: Codable, Sendable, Equatable {
    case state(RemoteState)
    case screen(RemoteScreen)
    case error(String)
    case pong
    /// The pane of a tab the phone asked for (`newTab`).
    case opened(paneID: String)
    case chat(RemoteChat)
}

public enum RemoteCoding {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}
