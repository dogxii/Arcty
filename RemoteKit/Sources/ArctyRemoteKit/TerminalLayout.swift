import Foundation

/// A Mac pane's screen laid out again for a phone.
///
/// Agents break their lines to the pane's width (often 80–200 columns); shown as is on a
/// 45-column phone, every line wraps once more and prose turns ragged. Lines the agent (or the
/// terminal) broke only because they were full are joined back, so the phone wraps them once.
/// Full-width separators become one rule as wide as the phone, and box borders (`│ … │`) go:
/// they only frame text the phone shows anyway.
public enum TerminalLayout {
    public static func reflow(_ lines: [TerminalLine]) -> [TerminalLine] {
        let unboxed = lines.map(stripBoxSides)
        let columns = unboxed.map(\.width).max() ?? 0
        guard columns > 0 else { return unboxed }
        var out: [TerminalLine] = []
        var previous: TerminalLine?
        for line in unboxed {
            if let prev = previous, var current = out.last {
                switch join(prev, line, columns: columns) {
                case .softWrap:
                    current.runs += line.runs
                    out[out.count - 1] = current.merged()
                    previous = line
                    continue
                case .wordWrap:
                    current.runs.append(TerminalRun(text: " ", style: .plain))
                    current.runs += line.droppingLeadingSpaces().runs
                    out[out.count - 1] = current.merged()
                    previous = line
                    continue
                case nil:
                    break
                }
            }
            out.append(line)
            previous = line
        }
        return out
    }

    private enum Join { case softWrap, wordWrap }

    /// How `next` continues `prev`, or nil when it starts a line of its own.
    private static func join(_ prev: TerminalLine, _ next: TerminalLine, columns: Int) -> Join? {
        guard !prev.isBlank, !next.isBlank, !prev.isRule, !next.isRule else { return nil }
        let prevText = prev.text
        let nextText = next.text
        // The terminal wrapped a line with no room left: a path or URL cut mid-word. A line
        // that starts a list item starts a line, however wide the one before it.
        if prev.width == columns, prevText.last != " ", nextText.first != " ", !startsItem(Substring(nextText)) { return .softWrap }
        // The agent wrapped words: the next line's first word wouldn't have fit.
        let body = nextText.drop(while: { $0 == " " })
        guard !body.isEmpty, !startsItem(body) else { return nil }
        let indentPrev = prevText.prefix(while: { $0 == " " }).count
        let indentNext = nextText.count - body.count
        guard indentNext >= indentPrev else { return nil }
        let firstWord = body.prefix(while: { $0 != " " })
        guard prev.width + 1 + TerminalLine.width(of: firstWord) > columns else { return nil }
        // Wide frames and tables end in box characters; their rows aren't prose.
        if let last = prevText.last(where: { $0 != " " }), boxCharacters.contains(last) { return nil }
        return .wordWrap
    }

    /// A list item, quote, menu entry or status line: always its own line.
    private static func startsItem(_ text: Substring) -> Bool {
        guard let first = text.first else { return false }
        if itemMarkers.contains(first) { return true }
        // "12. " / "3) "
        let digits = text.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 3 {
            let rest = text.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return true }
        }
        return false
    }

    private static let itemMarkers: Set<Character> = [
        "-", "*", "+", "•", "●", "⏺", "◦", "○", "⎿", "❯", "›", ">", "#", "│", "┃", "✻", "✳", "✶", "✽",
        "☐", "☒", "✓", "✔", "✗", "✘", "⚠", "→", "↳", "▶", "▸", "$", "%"
    ]

    static let boxCharacters: Set<Character> = Set("│┃║╭╮╰╯┌┐└┘├┤┬┴┼╔╗╚╝╠╣═")

    /// "│ text      │" → "text": the frame of a box drawn to the Mac pane's width.
    static func stripBoxSides(_ line: TerminalLine) -> TerminalLine {
        let text = line.text
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, let last = trimmed.last, trimmed.count >= 2,
              "│┃║".contains(first), "│┃║".contains(last) else {
            return line.collapsingRules()
        }
        let lead = text.prefix(while: { $0 == " " }).count + 1
        var inner = line.dropping(prefix: lead)
        inner = inner.droppingTrailing { $0 == " " || "│┃║".contains($0) }
        return inner.droppingLeadingSpaces(max: 1)
    }
}

extension TerminalLine {
    /// Terminal cells: CJK and most emoji take two.
    public var width: Int { Self.width(of: text) }

    static func width<S: StringProtocol>(of text: S) -> Int {
        text.unicodeScalars.reduce(0) { $0 + cellWidth($1) }
    }

    static func cellWidth(_ s: Unicode.Scalar) -> Int {
        let v = s.value
        if v == 0x200B || v == 0x200D || (0xFE00...0xFE0F).contains(v) || (0x0300...0x036F).contains(v) { return 0 }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }

    /// A separator: nothing but line-drawing characters, at least 8 of them.
    public var isRule: Bool {
        var count = 0
        for ch in text where ch != " " {
            guard TerminalLine.ruleCharacters.contains(ch) else { return false }
            count += 1
        }
        return count >= 8
    }

    static let ruleCharacters: Set<Character> = Set("─━═╌╍┄┅┈┉╴╶╸╺-_▁▔⎯―—╭╮╰╯┌┐└┘├┤┬┴┼")

    /// "╭─ Bash command ────────────╮" → "╭─ Bash command ──╮": a frame's top drawn to the Mac's
    /// width would wrap on the phone.
    func collapsingRules() -> TerminalLine {
        guard !isRule, text.contains("────") else { return self }
        var copy = self
        for i in copy.runs.indices {
            copy.runs[i].text = copy.runs[i].text.replacingOccurrences(of: "─{3,}", with: "──", options: .regularExpression)
        }
        return copy
    }

    func dropping(prefix count: Int) -> TerminalLine {
        var remaining = count
        var runs: [TerminalRun] = []
        for var run in self.runs {
            if remaining > 0 {
                let n = min(remaining, run.text.count)
                run.text.removeFirst(n)
                remaining -= n
            }
            if !run.text.isEmpty { runs.append(run) }
        }
        return TerminalLine(runs: runs)
    }

    func droppingLeadingSpaces(max: Int = .max) -> TerminalLine {
        dropping(prefix: min(max, text.prefix(while: { $0 == " " }).count))
    }

    func droppingTrailing(while drop: (Character) -> Bool) -> TerminalLine {
        var runs = self.runs
        while var last = runs.last {
            while let ch = last.text.last, drop(ch) { last.text.removeLast() }
            if last.text.isEmpty {
                runs.removeLast()
            } else {
                runs[runs.count - 1] = last
                break
            }
        }
        return TerminalLine(runs: runs)
    }

    /// Neighbouring runs of the same style as one.
    func merged() -> TerminalLine {
        var out: [TerminalRun] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.style == run.style {
                out[out.count - 1].text += run.text
            } else {
                out.append(run)
            }
        }
        return TerminalLine(runs: out)
    }
}
