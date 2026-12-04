import Foundation

/// Terminal output read as a document: prose and list items (worth translating), tables, rules,
/// and everything else kept exactly as printed (commands, code, diffs, an agent's chrome).
///
/// Built for a reading view that translates: only `prose`, `item` and table cells carry
/// language; a command or a path in `verbatim` must come out as it went in.
public enum TerminalDocument {
    public enum Block: Equatable, Sendable {
        /// A paragraph, already joined across the lines the agent wrapped. `heading` when bold.
        case prose(String, heading: Bool)
        /// "- text", "1. text", "● text": marker, text, nesting depth.
        case item(marker: String, text: String, depth: Int)
        /// Lines shown as printed, styles and all.
        case verbatim([TerminalLine])
        /// Rows of cells; `header` when a separator follows the first row.
        case table(rows: [[String]], header: Bool)
        case rule
        case blank
    }

    public static func blocks(_ lines: [TerminalLine]) -> [Block] {
        var out: [Block] = []
        var pending: [TerminalLine] = []
        func flushPending() {
            guard !pending.isEmpty else { return }
            out += classify(TerminalLayout.reflow(pending))
            pending = []
        }
        var i = 0
        while i < lines.count {
            if let (table, used) = table(at: i, in: lines) {
                flushPending()
                out.append(table)
                i += used
            } else {
                pending.append(lines[i])
                i += 1
            }
        }
        flushPending()
        // One blank between blocks is enough.
        return out.enumerated().filter { idx, block in
            !(block == .blank && (idx == 0 || out[idx - 1] == .blank))
        }.map(\.element)
    }

    // MARK: Lines

    private static func classify(_ lines: [TerminalLine]) -> [Block] {
        var out: [Block] = []
        var verbatim: [TerminalLine] = []
        func flush() {
            if !verbatim.isEmpty { out.append(.verbatim(verbatim)); verbatim = [] }
        }
        for line in lines {
            let text = line.text
            let body = text.drop(while: { $0 == " " })
            let indent = text.count - body.count
            if body.isEmpty {
                flush(); out.append(.blank)
            } else if line.isRule {
                flush(); out.append(.rule)
            } else if let (marker, rest) = itemMarker(body), isProse(rest) {
                flush(); out.append(.item(marker: marker, text: String(rest), depth: indent / 2))
            } else if isProse(body) {
                flush()
                let bold = line.runs.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.allSatisfy(\.style.bold)
                out.append(.prose(String(body), heading: bold))
            } else {
                verbatim.append(line)
            }
        }
        flush()
        return out
    }

    private static func itemMarker(_ text: Substring) -> (String, Substring)? {
        for marker in ["- ", "* ", "• ", "● ", "⏺ ", "◦ ", "· "] where text.hasPrefix(marker) {
            return (String(marker.dropLast()), text.dropFirst(marker.count))
        }
        let digits = text.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 3 {
            let rest = text.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return (String(digits) + String(rest.prefix(1)), rest.dropFirst(2))
            }
        }
        return nil
    }

    /// Words in a natural language, not a command, path, code or an agent's status line.
    public static func isProse<S: StringProtocol>(_ text: S) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return false }
        for prefix in ["$ ", "❯", "›", "> ", "+ ", "- ", "@@", "//", "#!", "⎿", "└", "├", "│", "diff ", "index "]
            where t.hasPrefix(prefix) && !(prefix == "- " && t.count > 2) {
            return false
        }
        // Mostly CJK already reads as prose (it stays untranslated, but shows as text).
        let scalars = t.unicodeScalars
        let wide = scalars.filter { TerminalLine.cellWidth($0) == 2 }.count
        if wide * 3 >= scalars.count { return true }
        let words = t.split(whereSeparator: { !$0.isLetter && $0 != "'" }).filter { $0.count >= 2 }
        guard words.count >= 2 else { return false }
        let letters = scalars.filter { CharacterSet.letters.contains($0) || $0 == " " }.count
        let code = t.filter { "{}();=<>[]|\\".contains($0) }.count
        return Double(letters) / Double(scalars.count) >= 0.7 && Double(code) / Double(t.count) < 0.06
    }

    // MARK: Tables

    /// Box-drawn (┌─┬─┐ │ a │ b │) or Markdown (| a | b |) tables of two or more columns.
    private static func table(at start: Int, in lines: [TerminalLine]) -> (Block, Int)? {
        var rows: [[String]] = []
        var header = false
        var i = start
        while i < lines.count {
            let text = lines[i].text.trimmingCharacters(in: .whitespaces)
            guard let first = text.first else { break }
            if isBorder(text) {
                if rows.count == 1 { header = true }
                i += 1
                continue
            }
            guard "│┃|".contains(first), let last = text.last, "│┃|".contains(last) else { break }
            let cells = text.dropFirst().dropLast()
                .split(omittingEmptySubsequences: false, whereSeparator: { "│┃|".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2 else { break }
            rows.append(cells)
            i += 1
        }
        guard !rows.isEmpty, i - start >= 2 else { return nil }
        let width = rows.map(\.count).max() ?? 0
        let filled = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
        return (.table(rows: filled, header: header), i - start)
    }

    /// ┌───┬───┐, ├───┼───┤, └───┴───┘ or |---|:--:|.
    private static func isBorder(_ text: String) -> Bool {
        guard text.count >= 3 else { return false }
        let box = Set("┌┐└┘├┤┬┴┼─━═╞╡╪╭╮╰╯┏┓┗┛┣┫┳┻╋")
        if text.allSatisfy({ box.contains($0) }), text.contains(where: { "┌├└┬┼┴╭╰┏┣┗".contains($0) }) { return true }
        return text.hasPrefix("|") && text.allSatisfy { "|-: ".contains($0) } && text.contains("-")
    }
}
