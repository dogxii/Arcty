import Testing
@testable import ArctyRemoteKit

@Suite struct TerminalLayoutTests {
    private func lines(_ text: String) -> [TerminalLine] {
        text.components(separatedBy: "\n").map { TerminalLine(runs: $0.isEmpty ? [] : [TerminalRun(text: $0, style: .plain)]) }
    }

    private func reflowed(_ text: String) -> [String] {
        TerminalLayout.reflow(lines(text)).map(\.text)
    }

    /// 40 columns wide, the separator sets the width.
    private let rule = String(repeating: "─", count: 40)

    @Test func joinsWordWrappedProse() {
        let screen = """
        \(rule)
        The redirect loses the return URL when
        the session expires. I'll fix it.
        \(rule)
        """
        #expect(reflowed(screen) == [rule, "The redirect loses the return URL when the session expires. I'll fix it.", rule])
    }

    @Test func keepsShortLinesAndParagraphs() {
        let screen = """
        \(rule)
        Done.

        Next step
        """
        #expect(reflowed(screen) == [rule, "Done.", "", "Next step"])
    }

    @Test func listContinuationJoinsButItemsStayApart() {
        let screen = """
        \(rule)
        - Wide output wraps badly on a phone,
          every line wraps twice.
        - Second item
        1. Numbered
        """
        #expect(reflowed(screen) == [
            rule,
            "- Wide output wraps badly on a phone, every line wraps twice.",
            "- Second item",
            "1. Numbered"
        ])
    }

    @Test func softWrappedPathJoinsWithoutSpace() {
        let path = "/Users/dogxi/Library/Applications/Suppor"
        #expect(path.count == 40)
        let screen = "\(rule)\n\(path)\nt/Arcty/state.json"
        #expect(reflowed(screen) == [rule, path + "t/Arcty/state.json"])
    }

    @Test func stripsBoxSidesAndCollapsesFrameTops() {
        let screen = """
        ╭─ Bash command ───────────────────────╮
        │ npm test -- auth                     │
        │ Run the authentication test suite    │
        ╰──────────────────────────────────────╯
        """
        let out = reflowed(screen)
        #expect(out[0] == "╭─ Bash command ──╮")
        #expect(out[1] == "npm test -- auth")
        #expect(out[2] == "Run the authentication test suite")
        #expect(TerminalLayout.reflow(lines(screen))[3].isRule)
    }

    @Test func countsWideCharacters() {
        #expect(TerminalLine(runs: [TerminalRun(text: "会话ab", style: .plain)]).width == 6)
        // 20 CJK characters fill 40 columns; the next line continues the sentence.
        let screen = "\(rule)\n\(String(repeating: "长", count: 19))，\n继续"
        #expect(reflowed(screen).count == 2)
    }

    @Test func keepsStylesWhenJoining() {
        var bold = TerminalStyle()
        bold.bold = true
        let screen = [
            TerminalLine(runs: [TerminalRun(text: rule, style: .plain)]),
            TerminalLine(runs: [TerminalRun(text: "Wide output", style: bold), TerminalRun(text: " wraps badly on a phone and", style: .plain)]),
            TerminalLine(runs: [TerminalRun(text: "  everything", style: .plain)])
        ]
        let out = TerminalLayout.reflow(screen)
        #expect(out.count == 2)
        #expect(out[1].runs.first?.style.bold == true)
        #expect(out[1].text == "Wide output wraps badly on a phone and everything")
    }
}
