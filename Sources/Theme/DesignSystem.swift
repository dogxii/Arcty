import AppKit
import SwiftUI

/// Shared typography, motion and control styles (PawKit: quiet, soft, tactile).
///
/// - UI text uses the system sans; monospace is only for code, diffs and paths that get copied.
/// - Motion: PawKit ease `cubic-bezier(0.22, 1, 0.36, 1)` for fades and highlights, a short spring
///   for things that move, nothing longer than 400 ms, press = scale 0.97.
enum DS {
    // MARK: Typography

    /// Sidebar / header / menu text.
    static func ui(_ size: CGFloat = 13, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Code, diffs, paths.
    static func code(_ size: CGFloat = 12, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Small group label ("Pinned", "Worktrees"): sentence case, no tracking.
    static let groupLabel = Font.system(size: 11, weight: .semibold)

    // MARK: Radius

    static let radiusSmall: CGFloat = 6
    static let radiusMedium: CGFloat = 9
    static let radius: CGFloat = 12

    // MARK: Motion

    // With Reduce Motion on, things that move just cross-fade quickly instead.
    static var ease: Animation { Motion.reduced ? .easeOut(duration: 0.12) : .timingCurve(0.22, 1, 0.36, 1, duration: 0.24) }
    static var quickEase: Animation { Motion.reduced ? .easeOut(duration: 0.1) : .timingCurve(0.22, 1, 0.36, 1, duration: 0.15) }
    static var spring: Animation { Motion.reduced ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 0.82) }

    /// Core Animation counterpart of `ease` for AppKit views.
    static func caEase() -> CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    }
}

/// System accessibility display options (System Settings › Accessibility › Display).
enum Motion {
    /// Reduce Motion: no endless ring animations, springs or slides.
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Increase Contrast: stronger muted text.
    static var increasedContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    /// Posted (on the main queue) whenever either option changes.
    static let didChange = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
}

/// Plain button that squishes a little while pressed.
struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(DS.quickEase, value: configuration.isPressed)
    }
}

/// Borderless icon / text button: no fill at rest, gray fill on hover, squish on press.
struct GhostButtonStyle: ButtonStyle {
    let palette: ThemeEngine.Palette
    var isActive = false
    var cornerRadius: CGFloat = DS.radiusSmall

    func makeBody(configuration: Configuration) -> some View {
        GhostButtonBody(configuration: configuration, palette: palette, isActive: isActive, cornerRadius: cornerRadius)
    }

    private struct GhostButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let palette: ThemeEngine.Palette
        let isActive: Bool
        let cornerRadius: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundColor(isActive ? palette.accent.swiftUIColor : (hovering ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor))
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(background)
                )
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .animation(DS.quickEase, value: configuration.isPressed)
                .animation(DS.quickEase, value: hovering)
                .onHover { hovering = $0 }
        }

        private var background: Color {
            if configuration.isPressed { return palette.surfaceSelected.swiftUIColor }
            if isActive { return palette.accentSoft.swiftUIColor }
            return hovering ? palette.surfaceHover.swiftUIColor : .clear
        }
    }
}

/// List row: gray fill on hover (under any selection fill the label draws itself).
struct HoverFillStyle: ButtonStyle {
    let palette: ThemeEngine.Palette
    var cornerRadius: CGFloat = DS.radiusSmall

    func makeBody(configuration: Configuration) -> some View {
        HoverFillBody(configuration: configuration, palette: palette, cornerRadius: cornerRadius)
    }

    private struct HoverFillBody: View {
        let configuration: ButtonStyleConfiguration
        let palette: ThemeEngine.Palette
        let cornerRadius: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(hovering || configuration.isPressed ? palette.surfaceHover.swiftUIColor : .clear)
                )
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .animation(DS.quickEase, value: hovering)
                .animation(DS.quickEase, value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// Keyboard shortcut cap (PawKit Kbd).
struct KeyCap: View {
    let text: String
    let palette: ThemeEngine.Palette

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(palette.textMuted.swiftUIColor)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(palette.surfaceHover.swiftUIColor)
            )
    }
}
