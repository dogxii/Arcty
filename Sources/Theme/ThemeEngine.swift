import AppKit
import GhosttyKit
import SwiftUI

/// Semantic design token palette derived directly from Ghostty's resolved runtime config
/// (`ghostty_config_get`) so Arcty's topbar, sidebar, 1px hairline borders, and review inspector
/// blend seamlessly with whatever Ghostty theme the user has configured.
@MainActor
public final class ThemeEngine: ObservableObject {
    public static let shared = ThemeEngine()

    @Published public private(set) var palette: Palette
    @Published public private(set) var fontFamily: String
    @Published public private(set) var fontSize: CGFloat

    public struct Palette: Sendable, Equatable {
        public let terminalBg: NSColor
        public let terminalFg: NSColor
        public let surfaceBase: NSColor
        public let surfaceTopbar: NSColor
        public let surfaceElevated: NSColor
        public let surfaceHover: NSColor
        public let surfaceSelected: NSColor
        public let hairlineBorder: NSColor
        public let focusBorder: NSColor
        public let textPrimary: NSColor
        public let textSecondary: NSColor
        public let textMuted: NSColor
        public let accent: NSColor
        public let amberWaiting: NSColor
        public let greenRunning: NSColor
        public let diffAddBg: NSColor
        public let diffAddFg: NSColor
        public let diffDelBg: NSColor
        public let diffDelFg: NSColor
        public let isDark: Bool

        public static let defaultDark = Palette.derive(
            bg: NSColor(hex: "#14161A") ?? .black,
            fg: NSColor(hex: "#E6E8EC") ?? .white,
            accent: NSColor(hex: "#7AA2F7") ?? .controlAccentColor
        )

        public static func derive(bg: NSColor, fg: NSColor, accent: NSColor) -> Palette {
            let srgbBg = bg.usingColorSpace(.sRGB) ?? bg
            let luminance = 0.2126 * srgbBg.redComponent + 0.7152 * srgbBg.greenComponent + 0.0722 * srgbBg.blueComponent
            let isDark = luminance < 0.55

            let surfaceBase = isDark
                ? srgbBg.adjustedLightness(by: -0.022)
                : srgbBg.adjustedLightness(by: -0.032)
            let surfaceTopbar = isDark
                ? srgbBg.adjustedLightness(by: -0.014)
                : srgbBg.adjustedLightness(by: -0.020)
            let surfaceElevated = srgbBg
            let surfaceHover = isDark
                ? srgbBg.adjustedLightness(by: 0.048)
                : srgbBg.adjustedLightness(by: -0.055)
            let surfaceSelected = isDark
                ? srgbBg.adjustedLightness(by: 0.075)
                : srgbBg.adjustedLightness(by: -0.085)
            let hairlineBorder = isDark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.09)
            let focusBorder = accent.withAlphaComponent(isDark ? 0.38 : 0.50)

            let srgbFg = fg.usingColorSpace(.sRGB) ?? fg
            return Palette(
                terminalBg: srgbBg,
                terminalFg: srgbFg,
                surfaceBase: surfaceBase,
                surfaceTopbar: surfaceTopbar,
                surfaceElevated: surfaceElevated,
                surfaceHover: surfaceHover,
                surfaceSelected: surfaceSelected,
                hairlineBorder: hairlineBorder,
                focusBorder: focusBorder,
                textPrimary: srgbFg,
                textSecondary: srgbFg.withAlphaComponent(0.66),
                textMuted: srgbFg.withAlphaComponent(0.40),
                accent: accent,
                amberWaiting: NSColor(hex: "#F59E0B") ?? .systemOrange,
                greenRunning: NSColor(hex: "#22C55E") ?? .systemGreen,
                diffAddBg: (NSColor(hex: "#22C55E") ?? .systemGreen).withAlphaComponent(isDark ? 0.14 : 0.12),
                diffAddFg: NSColor(hex: isDark ? "#86EFAC" : "#15803D") ?? .systemGreen,
                diffDelBg: (NSColor(hex: "#EF4444") ?? .systemRed).withAlphaComponent(isDark ? 0.14 : 0.12),
                diffDelFg: NSColor(hex: isDark ? "#FCA5A5" : "#B91C1C") ?? .systemRed,
                isDark: isDark
            )
        }
    }

    private init() {
        self.palette = .defaultDark
        self.fontFamily = "SF Mono"
        self.fontSize = 13
    }

    /// Reads the exact resolved RGB background, foreground, and accent from `ghostty_config_t`
    /// (works even when the user specifies a named `theme = ...` in Ghostty config!).
    public func syncWithGhosttyConfig(_ config: ghostty_config_t) {
        let bg = readColor(config, key: "background") ?? (NSColor(hex: "#14161A") ?? .black)
        let fg = readColor(config, key: "foreground") ?? (NSColor(hex: "#E6E8EC") ?? .white)
        let accent = readColor(config, key: "cursor-color")
            ?? readColor(config, key: "selection-background")
            ?? (NSColor(hex: "#7AA2F7") ?? .controlAccentColor)

        self.palette = Palette.derive(bg: bg, fg: fg, accent: accent)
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
