import Testing
@testable import ArctyRemoteKit

@Suite struct TerminalDocumentTests {
    private func lines(_ text: String) -> [TerminalLine] {
        text.components(separatedBy: "\n").map { TerminalLine(runs: $0.isEmpty ? [] : [TerminalRun(text: $0, style: .plain)]) }
    }

    @Test func boxTableBecomesRowsOfCells() {
        let screen = """
        Every agent keeps a local record:

        ┌─────────┬──────────────────────────┬──────────────────────┐
        │  Agent  │       Local record       │    Resume command    │
        ├─────────┼──────────────────────────┼──────────────────────┤
        │ Claude  │ ~/.claude/projects/<id>  │ claude --resume <id> │
        ├─────────┼──────────────────────────┼──────────────────────┤
        │ Gemini  │ ~/.gemini/tmp/*/chats    │ by number only       │
        └─────────┴──────────────────────────┴──────────────────────┘
        """
        let blocks = TerminalDocument.blocks(lines(screen))
        #expect(blocks.first == .prose("Every agent keeps a local record:", heading: false))
        guard case .table(let rows, let header) = blocks.last else { Issue.record("no table: \(blocks)"); return }
        #expect(header)
        #expect(rows == [
            ["Agent", "Local record", "Resume command"],
            ["Claude", "~/.claude/projects/<id>", "claude --resume <id>"],
            ["Gemini", "~/.gemini/tmp/*/chats", "by number only"]
        ])
    }

    @Test func markdownTable() {
        let blocks = TerminalDocument.blocks(lines("| Key | Value |\n|-----|:-----:|\n| a | b |"))
        #expect(blocks == [.table(rows: [["Key", "Value"], ["a", "b"]], header: true)])
    }

    @Test func proseItemsAndCommandsApart() {
        let screen = """
        What Arcty can add
        1. One place across agents. You search for login and find it.
        - Across folders, so resuming moves there automatically.
        $ claude --resume 1234
        + redirect("/dashboard")
        ────────────────────────────────────────
        """
        let blocks = TerminalDocument.blocks(lines(screen))
        #expect(blocks[0] == .prose("What Arcty can add", heading: false))
        #expect(blocks[1] == .item(marker: "1.", text: "One place across agents. You search for login and find it.", depth: 0))
        #expect(blocks[2] == .item(marker: "-", text: "Across folders, so resuming moves there automatically.", depth: 0))
        guard case .verbatim(let code) = blocks[3] else { Issue.record("not verbatim: \(blocks[3])"); return }
        #expect(code.map(\.text) == ["$ claude --resume 1234", "+ redirect(\"/dashboard\")"])
        #expect(blocks[4] == .rule)
    }

    @Test func boldLineIsAHeading() {
        var bold = TerminalStyle()
        bold.bold = true
        let blocks = TerminalDocument.blocks([TerminalLine(runs: [TerminalRun(text: "Recommended form", style: bold)])])
        #expect(blocks == [.prose("Recommended form", heading: true)])
    }

    @Test func proseHeuristic() {
        #expect(TerminalDocument.isProse("Reads only the start of each file, off the main thread."))
        #expect(TerminalDocument.isProse("已经在本地读取会话"))
        #expect(!TerminalDocument.isProse("let x = foo(bar[0]);"))
        #expect(!TerminalDocument.isProse("~/.codex/sessions/2026/12/04"))
        #expect(!TerminalDocument.isProse("❯ "))
    }
}
