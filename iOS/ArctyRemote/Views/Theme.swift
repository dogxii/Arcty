import ArctyRemoteKit
import SwiftUI

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt32(s, radix: 16) ?? 0x8E8E93
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.init(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }
}

enum Theme {
    static let background = Color(hex: "#0B0B0D")
    static let card = Color(hex: "#17171A")
    static let terminalBackground = Color(hex: "#111113")
    static let terminalForeground = Color(hex: "#E4E4E7")
    static let working = Color(hex: "#30D158")
    static let waiting = Color(hex: "#FFB340")
    static let finished = Color(hex: "#2B8FFF")
    static let accent = Color(hex: "#2B8FFF")
    /// Fill of keys and fields on the dark background.
    static let control = Color.white.opacity(0.11)

    /// ANSI 0–15 (dark theme).
    static let ansi: [Color] = [
        "#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#BAC2DE",
        "#585B70", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#A6ADC8"
    ].map(Color.init(hex:))

}

/// The colors a pane's text is drawn with: the Mac's own terminal theme when it sends one, so
/// a screen looks the same on the phone as on the Mac.
struct TerminalPalette: Equatable {
    var background: Color
    var foreground: Color
    var ansi: [Color]

    static let standard = TerminalPalette(background: Theme.terminalBackground, foreground: Theme.terminalForeground, ansi: Theme.ansi)

    init(background: Color, foreground: Color, ansi: [Color]) {
        self.background = background
        self.foreground = foreground
        self.ansi = ansi
    }

    init(_ theme: RemoteTheme?) {
        guard let theme, theme.ansi.count == 16 else {
            self = .standard
            return
        }
        self.init(background: Color(hex: theme.background), foreground: Color(hex: theme.foreground), ansi: theme.ansi.map(Color.init(hex:)))
    }

    func color(_ c: TerminalColor) -> Color {
        switch c {
        case .rgb(let r, let g, let b): return Color(r, g, b)
        case .palette(let n) where n < 16: return ansi[Int(n)]
        case .palette(let n):
            let (r, g, b) = TerminalText.xterm(n) ?? (200, 200, 200)
            return Color(r, g, b)
        }
    }
}

extension RemoteActivity {
    var label: String {
        switch self {
        case .idle: return String(localized: "Idle")
        case .busy: return String(localized: "Running")
        case .working: return String(localized: "Working")
        case .waiting: return String(localized: "Needs you")
        case .finished: return String(localized: "Done")
        }
    }

    var tint: Color {
        switch self {
        case .working: return Theme.working
        case .waiting: return Theme.waiting
        case .finished: return Theme.finished
        case .busy: return .secondary
        case .idle: return Color(white: 0.45)
        }
    }
}

/// Display names for agent raw values (mirrors Arcty's AgentCLI).
enum AgentInfo {
    static func name(_ agent: String) -> String {
        switch agent {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "gemini": return "Gemini"
        case "opencode": return "opencode"
        case "agy": return "Antigravity"
        case "copilot": return "Copilot"
        case "cursor": return "Cursor"
        case "amp": return "Amp"
        default: return String(localized: "Shell")
        }
    }
}
