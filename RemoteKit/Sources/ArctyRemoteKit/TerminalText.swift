import Foundation

/// A screen dump (`zmx history --vt --screen`) turned into styled lines: text plus SGR colors.
/// Cursor movement, OSC and other controls are dropped; a dump is already laid out line by line.
public enum TerminalColor: Equatable, Hashable, Sendable {
    /// 0–15 the theme's ANSI colors, 16–255 the xterm cube and grays.
    case palette(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TerminalStyle: Equatable, Hashable, Sendable {
    public var foreground: TerminalColor?
    public var background: TerminalColor?
    public var bold = false
    public var dim = false
    public var italic = false
    public var underline = false
    public var inverse = false
    public var strikethrough = false

    public init() {}

    public static let plain = TerminalStyle()
}

public struct TerminalRun: Equatable, Sendable {
    public var text: String
    public var style: TerminalStyle

    public init(text: String, style: TerminalStyle) {
        self.text = text
        self.style = style
    }
}

public struct TerminalLine: Equatable, Sendable {
    public var runs: [TerminalRun]

    public init(runs: [TerminalRun]) {
        self.runs = runs
    }

    public var text: String { runs.map(\.text).joined() }
    public var isBlank: Bool { text.allSatisfy { $0 == " " } }
}

public enum TerminalText {
    public static func parse(_ vt: String) -> [TerminalLine] {
        var lines: [TerminalLine] = []
        var runs: [TerminalRun] = []
        var buffer = ""
        var style = TerminalStyle.plain

        func flushText() {
            guard !buffer.isEmpty else { return }
            if let last = runs.last, last.style == style {
                runs[runs.count - 1].text += buffer
            } else {
                runs.append(TerminalRun(text: buffer, style: style))
            }
            buffer = ""
        }
        func endLine() {
            flushText()
            // Trailing blanks pad the line to the pane width; they carry no meaning.
            while let last = runs.last {
                let trimmed = String(last.text.reversed().drop(while: { $0 == " " }).reversed())
                if trimmed.isEmpty && last.style.background == nil {
                    runs.removeLast()
                } else {
                    if last.style.background == nil { runs[runs.count - 1].text = trimmed }
                    break
                }
            }
            lines.append(TerminalLine(runs: runs))
            runs = []
        }

        let scalars = Array(vt.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            switch c.value {
            case 0x1B:
                guard i + 1 < scalars.count else { i += 1; continue }
                let next = scalars[i + 1]
                if next == "[" {
                    // CSI: parameters, intermediates, final byte 0x40–0x7E.
                    var j = i + 2
                    var params = ""
                    while j < scalars.count, !(0x40...0x7E).contains(scalars[j].value) {
                        params.unicodeScalars.append(scalars[j])
                        j += 1
                    }
                    if j < scalars.count, scalars[j] == "m", !params.hasPrefix("?"), !params.hasPrefix(">") {
                        flushText()
                        applySGR(params, to: &style)
                    } else if j < scalars.count, scalars[j] == "C" || scalars[j] == "G" {
                        // Cells nothing was written to come as cursor moves ("an\e[1Cerror"):
                        // they read as spaces, unstyled. C moves right n, G to column n.
                        let n = max(1, Int(params) ?? 1)
                        flushText()
                        let column = runs.reduce(0) { $0 + TerminalLine.width(of: $1.text) }
                        let gap = scalars[j] == "C" ? n : max(0, n - 1 - column)
                        if gap > 0 {
                            let blank = String(repeating: " ", count: gap)
                            if let last = runs.last, last.style == .plain {
                                runs[runs.count - 1].text += blank
                            } else {
                                runs.append(TerminalRun(text: blank, style: .plain))
                            }
                        }
                    }
                    i = j + 1
                } else if next == "]" || next == "P" || next == "_" || next == "^" {
                    // OSC / DCS / APC / PM: skip to BEL or ST.
                    var j = i + 2
                    while j < scalars.count {
                        if scalars[j].value == 0x07 { j += 1; break }
                        if scalars[j].value == 0x1B, j + 1 < scalars.count, scalars[j + 1] == "\\" { j += 2; break }
                        j += 1
                    }
                    i = j
                } else {
                    i += 2
                }
            case 0x0A:
                endLine()
                i += 1
            case 0x0D:
                i += 1
            case 0x09:
                buffer += "    "
                i += 1
            case 0x00..<0x20, 0x7F:
                i += 1
            default:
                buffer.unicodeScalars.append(c)
                i += 1
            }
        }
        flushText()
        if !runs.isEmpty { endLine() }
        while lines.last?.isBlank == true { lines.removeLast() }
        return lines
    }

    static func applySGR(_ params: String, to style: inout TerminalStyle) {
        // "38:2::r:g:b" (colon form) and "38;2;r;g;b" both appear in the wild.
        let groups = params.isEmpty ? [""] : params.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var codes: [[Int?]] = groups.map { $0.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) } }
        var k = 0
        func color(_ group: [Int?]) -> (TerminalColor?, consumed: Int) {
            // Colon form: everything is in this group.
            if group.count > 1 {
                switch group[1] {
                case 5: return (group.count > 2 ? group[2].map { .palette(UInt8(clamping: $0)) } : nil, 0)
                case 2:
                    let rgb = Array(group.suffix(3))
                    guard rgb.count == 3, let r = rgb[0], let g = rgb[1], let b = rgb[2] else { return (nil, 0) }
                    return (.rgb(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: b)), 0)
                default: return (nil, 0)
                }
            }
            // Semicolon form: read ahead.
            guard k + 1 < codes.count, let mode = codes[k + 1].first ?? nil else { return (nil, 0) }
            if mode == 5, k + 2 < codes.count, let n = codes[k + 2].first ?? nil {
                return (.palette(UInt8(clamping: n)), 2)
            }
            if mode == 2, k + 4 < codes.count,
               let r = codes[k + 2].first ?? nil, let g = codes[k + 3].first ?? nil, let b = codes[k + 4].first ?? nil {
                return (.rgb(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: b)), 4)
            }
            return (nil, 0)
        }
        while k < codes.count {
            let group = codes[k]
            let code = (group.first ?? nil) ?? 0
            switch code {
            case 0: style = .plain
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4: style.underline = (group.count > 1 ? (group[1] ?? 1) : 1) != 0
            case 7: style.inverse = true
            case 9: style.strikethrough = true
            case 21: style.underline = true
            case 22: style.bold = false; style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 29: style.strikethrough = false
            case 30...37: style.foreground = .palette(UInt8(code - 30))
            case 38:
                let (c, used) = color(group)
                style.foreground = c
                k += used
            case 39: style.foreground = nil
            case 40...47: style.background = .palette(UInt8(code - 40))
            case 48:
                let (c, used) = color(group)
                style.background = c
                k += used
            case 49: style.background = nil
            case 90...97: style.foreground = .palette(UInt8(code - 90 + 8))
            case 100...107: style.background = .palette(UInt8(code - 100 + 8))
            default: break
            }
            k += 1
        }
        codes.removeAll()
    }

    /// RGB for palette entries 16–255 (xterm). 0–15 come from the theme.
    public static func xterm(_ n: UInt8) -> (UInt8, UInt8, UInt8)? {
        switch n {
        case 16...231:
            let v = Int(n) - 16
            let steps: [UInt8] = [0, 95, 135, 175, 215, 255]
            return (steps[v / 36], steps[(v / 6) % 6], steps[v % 6])
        case 232...255:
            let g = UInt8(8 + (Int(n) - 232) * 10)
            return (g, g, g)
        default:
            return nil
        }
    }
}

/// A menu an agent shows and waits on ("❯ 1. Yes / 2. No"). Pressing the number picks it.
public struct ScreenChoice: Equatable, Sendable, Identifiable {
    public var number: Int
    public var label: String
    public var selected: Bool
    public var id: Int { number }

    public init(number: Int, label: String, selected: Bool) {
        self.number = number
        self.label = label
        self.selected = selected
    }
}

public struct ScreenPrompt: Equatable, Sendable {
    /// The line just above the options ("Do you want to proceed?"), if it reads like a question.
    public var question: String?
    public var choices: [ScreenChoice]
}

public enum ScreenChoices {
    private static let borders: Set<Character> = ["│", "┃", "║", "|"]
    private static let markers: Set<Character> = ["❯", "›", ">", "▶", "→", "●"]

    /// Finds a numbered menu near the bottom of the screen (where agents put their prompts).
    public static func detect(in lines: [String]) -> ScreenPrompt? {
        let tail = lines.suffix(24).map(clean)
        var best: (start: Int, choices: [ScreenChoice])?
        var i = 0
        while i < tail.count {
            guard let first = parse(tail[i]), first.number == 1 else { i += 1; continue }
            var choices = [first]
            var j = i + 1
            while j < tail.count {
                let line = tail[j]
                if let next = parse(line) {
                    guard next.number == choices.count + 1 else { break }
                    choices.append(next)
                } else if !(line.allSatisfy { $0 == " " } || line.hasPrefix("    ")) {
                    break // not a blank or an indented description: the menu is over
                }
                j += 1
            }
            // A live menu is the last thing on screen (a hint line or two may follow); one with
            // output below it was already answered.
            let after = tail[j...].filter { !$0.allSatisfy { $0 == " " } }.count
            if choices.count >= 2, after <= 2 { best = (i, choices) } // the lowest menu wins
            i = max(j, i + 1)
        }
        guard let best else { return nil }
        let question = tail[..<best.start].reversed()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .flatMap { $0.hasSuffix("?") ? $0 : nil }
        return ScreenPrompt(question: question, choices: best.choices)
    }

    /// Drops a box border on either side ("│ ❯ 1. Yes   │").
    static func clean(_ line: String) -> String {
        var s = Substring(line)
        while let last = s.last, last == " " || borders.contains(last) { s = s.dropLast() }
        if let first = s.first, borders.contains(first) {
            s = s.dropFirst()
            if s.first == " " { s = s.dropFirst() }
        }
        return String(s)
    }

    static func parse(_ raw: String) -> ScreenChoice? {
        var s = Substring(raw).drop { $0 == " " }
        var selected = false
        if let c = s.first, markers.contains(c) {
            selected = true
            s = s.dropFirst().drop { $0 == " " }
        }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2, let number = Int(digits) else { return nil }
        s = s.dropFirst(digits.count)
        guard let dot = s.first, dot == "." || dot == ")" else { return nil }
        let label = s.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        return ScreenChoice(number: number, label: label, selected: selected)
    }
}
