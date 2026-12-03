import ArctyRemoteKit
import SwiftUI

/// A pane's screen as styled text. Long lines wrap to the phone's width (agents write prose,
/// and a 120-column screen shrunk to fit a phone is unreadable).
struct TerminalScreen: View, Equatable {
    let lines: [TerminalLine]
    var fontSize: CGFloat = 12

    var body: some View {
        Text(Self.attributed(lines, fontSize: fontSize))
            .lineSpacing(2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Self.spoken(lines))
    }

    /// What VoiceOver reads: the words, without box drawing, spinners and blank lines.
    static func spoken(_ lines: [TerminalLine]) -> String {
        let noise = CharacterSet(charactersIn: "\u{2500}"..."\u{259F}").union(CharacterSet(charactersIn: "\u{2800}"..."\u{28FF}"))
        return lines
            .map { String(String.UnicodeScalarView($0.text.unicodeScalars.filter { !noise.contains($0) })).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func attributed(_ lines: [TerminalLine], fontSize: CGFloat) -> AttributedString {
        var out = AttributedString()
        let regular = Font.system(size: fontSize, design: .monospaced)
        let bold = Font.system(size: fontSize, weight: .bold, design: .monospaced)
        for (index, line) in lines.enumerated() {
            for run in line.runs {
                var piece = AttributedString(run.text)
                let style = run.style
                var fg = style.foreground.map(Theme.color) ?? Theme.terminalForeground
                var bg = style.background.map(Theme.color)
                if style.inverse {
                    let oldFg = fg
                    fg = bg ?? Theme.terminalBackground
                    bg = oldFg
                }
                piece.foregroundColor = style.dim ? fg.opacity(0.55) : fg
                if let bg { piece.backgroundColor = bg }
                piece.font = style.bold ? bold : regular
                if style.italic { piece.font = (style.bold ? bold : regular).italic() }
                if style.underline { piece.underlineStyle = .single }
                if style.strikethrough { piece.strikethroughStyle = .single }
                out += piece
            }
            if index < lines.count - 1 {
                var newline = AttributedString("\n")
                newline.font = regular
                out += newline
            }
        }
        return out
    }
}
