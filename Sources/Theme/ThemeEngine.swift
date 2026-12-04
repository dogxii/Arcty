import AppKit
import GhosttyKit
import SwiftUI

/// Semantic design tokens. Light / dark follows the Ghostty theme's background; the terminal
/// itself keeps Ghostty's colors.
@MainActor
public final class ThemeEngine: ObservableObject {
    public static let shared = ThemeEngine()

    @Published public private(set) var palette: Palette
    @Published public private(set) var fontFamily: String
    @Published public private(set) var fontSize: CGFloat

    /// Design tokens follow PawKit (ui.dogxi.me): neutral gray steps for layering instead of
    /// borders, one blue accent, green / orange / red reserved for status. The terminal keeps its
    /// own Ghostty colors and sits on the chrome like a card (Arc-style "stage").
    public struct Palette: Sendable, Equatable {
        /// Ghostty's terminal background / foreground (the stage).
        public let terminalBg: NSColor
        public let terminalFg: NSColor
        /// Window chrome: sidebar, top bar, inspector (PawKit `bg`).
        public let surfaceBase: NSColor
        public let surfaceTopbar: NSColor
        /// Cards and the focused pane header (PawKit `surface`).
        public let surfaceElevated: NSColor
        /// Popovers, palettes, floating bars (PawKit `raised`).
        public let surfaceRaised: NSColor
        /// Hover fill for rows and ghost buttons (PawKit `fill`).
        public let surfaceHover: NSColor
        /// Selected row / pressed control (PawKit `fill-hover`).
        public let surfaceSelected: NSColor
        /// Text fields (PawKit `field`).
        public let field: NSColor
        /// Only for inset list separators and the odd structural line (PawKit `hairline`).
        public let hairlineBorder: NSColor
        public let focusBorder: NSColor
        public let textPrimary: NSColor
        public let textSecondary: NSColor
        public let textMuted: NSColor
        public let accent: NSColor
        /// 14 % accent wash for selected / highlighted items (PawKit `accent-soft`).
        public let accentSoft: NSColor
        public let onAccent: NSColor
        public let amberWaiting: NSColor
        public let greenRunning: NSColor
        public let danger: NSColor
        public let diffAddBg: NSColor
        public let diffAddFg: NSColor
        public let diffDelBg: NSColor
        public let diffDelFg: NSColor
        public let isDark: Bool

        public static let defaultDark = Palette.derive(
            bg: NSColor(hex: "#141417") ?? .black,
            fg: NSColor(hex: "#F0F0F2") ?? .white
        )

        public static func derive(bg: NSColor, fg: NSColor, highContrast: Bool = false) -> Palette {
            let srgbBg = bg.usingColorSpace(.sRGB) ?? bg
            let srgbFg = fg.usingColorSpace(.sRGB) ?? fg
            let luminance = 0.2126 * srgbBg.redComponent + 0.7152 * srgbBg.greenComponent + 0.0722 * srgbBg.blueComponent
            let isDark = luminance < 0.55

            func hex(_ dark: String, _ light: String) -> NSColor {
                NSColor(hex: isDark ? dark : light) ?? .gray
            }
            let accent = hex("#2B8FFF", "#0A7CFF")
            let success = hex("#30C25A", "#30C25A")
            let danger = hex("#FF3B30", "#FF3B30")
            let base = hex("#0E0E10", "#F4F4F7")

            return Palette(
                terminalBg: srgbBg,
                terminalFg: srgbFg,
                surfaceBase: base,
                surfaceTopbar: base,
                surfaceElevated: hex("#1A1A1E", "#FFFFFF"),
                surfaceRaised: hex("#29292F", "#FFFFFF"),
                // Translucent steps so the space tint behind the chrome shows through (Arc-style).
                surfaceHover: isDark ? NSColor.white.withAlphaComponent(0.055) : NSColor.black.withAlphaComponent(0.045),
                surfaceSelected: isDark ? NSColor.white.withAlphaComponent(0.095) : NSColor.white.withAlphaComponent(0.85),
                field: isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.05),
                hairlineBorder: isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.07),
                focusBorder: accent,
                textPrimary: hex("#F0F0F2", "#111113"),
                // Increase Contrast: muted text takes the secondary step, secondary gets stronger.
                textSecondary: highContrast ? hex("#C4C4CA", "#4A4A4F") : hex("#A0A0A8", "#6E6E73"),
                textMuted: highContrast ? hex("#A0A0A8", "#6E6E73") : hex("#8A8A93", "#86868B"),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.14),
                onAccent: .white,
                amberWaiting: hex("#FF9F0A", "#FF9F0A"),
                greenRunning: success,
                danger: danger,
                diffAddBg: success.withAlphaComponent(isDark ? 0.13 : 0.12),
                diffAddFg: hex("#6FDC8C", "#1E8E3E"),
                diffDelBg: danger.withAlphaComponent(isDark ? 0.13 : 0.10),
                diffDelFg: hex("#FF7B72", "#D1242F"),
                isDark: isDark
            )
        }
    }

    private var lastColors: (bg: NSColor, fg: NSColor)?

    private init() {
        self.palette = .defaultDark
        self.fontFamily = "SF Mono"
        self.fontSize = 13
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: Motion.didChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { ThemeEngine.shared.rederive() }
        }
        rederive()
    }

    private func rederive() {
        let colors = lastColors ?? (NSColor(hex: "#141417") ?? .black, NSColor(hex: "#F0F0F2") ?? .white)
        let next = Palette.derive(bg: colors.bg, fg: colors.fg, highContrast: Motion.increasedContrast)
        if next != palette { palette = next }
    }

    /// Reads the exact resolved RGB background, foreground, and accent from `ghostty_config_t`
    /// (works even when the user specifies a named `theme = ...` in Ghostty config!).
    public func syncWithGhosttyConfig(_ config: ghostty_config_t) {
        let bg = readColor(config, key: "background") ?? (NSColor(hex: "#141417") ?? .black)
        let fg = readColor(config, key: "foreground") ?? (NSColor(hex: "#F0F0F2") ?? .white)
        lastColors = (bg, fg)
        terminalColors = (Self.hex(bg), Self.hex(fg), readANSI(config))
        rederive()
    }

    /// The terminal's background, foreground and ANSI 0–15 as "#RRGGBB" (for Arcty Remote).
    public private(set) var terminalColors: (background: String, foreground: String, ansi: [String])?

    private func readANSI(_ config: ghostty_config_t) -> [String] {
        var palette = ghostty_config_palette_s()
        let key = "palette"
        let ok = key.withCString { ghostty_config_get(config, &palette, $0, UInt(key.utf8.count)) }
        guard ok else { return [] }
        return withUnsafeBytes(of: palette.colors) { raw in
            let colors = raw.bindMemory(to: ghostty_config_color_s.self)
            return (0..<16).map { String(format: "#%02X%02X%02X", colors[$0].r, colors[$0].g, colors[$0].b) }
        }
    }

    private static func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    private func readColor(_ config: ghostty_config_t, key: String) -> NSColor? {
        var c = ghostty_config_color_s()
        let ok = key.withCString { ptr in
            ghostty_config_get(config, &c, ptr, UInt(key.utf8.count))
        }
        guard ok else { return nil }
        return NSColor(
            srgbRed: CGFloat(c.r) / 255.0,
            green: CGFloat(c.g) / 255.0,
            blue: CGFloat(c.b) / 255.0,
            alpha: 1.0
        )
    }
}

public extension NSColor {
    convenience init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    func adjustedLightness(by delta: CGFloat) -> NSColor {
        let c = usingColorSpace(.sRGB) ?? self
        let r = min(max(c.redComponent + delta, 0), 1)
        let g = min(max(c.greenComponent + delta, 0), 1)
        let b = min(max(c.blueComponent + delta, 0), 1)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: c.alphaComponent)
    }

    var swiftUIColor: Color {
        Color(nsColor: self)
    }
}
