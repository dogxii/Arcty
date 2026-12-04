import Testing
@testable import ArctyRemoteKit

@Suite struct TerminalTextTests {
    @Test func parsesColorsAndDropsControls() {
        let vt = "\u{1B}[0m\u{1B}[1m\u{1B}[38;5;2mdogxi\u{1B}[0m on \u{1B}[38;2;255;128;0mmain\u{1B}[0m   \r\nnext\u{1B}[13;1H\u{1B}[0m\u{1B}]7;file://Mini/x\u{1B}\\\r\n\r\n"
        let lines = TerminalText.parse(vt)
        #expect(lines.count == 2)
        #expect(lines[0].text == "dogxi on main")
        #expect(lines[0].runs[0].style.bold)
        #expect(lines[0].runs[0].style.foreground == .palette(2))
        #expect(lines[0].runs[1].style == .plain)
        #expect(lines[0].runs[2].style.foreground == .rgb(255, 128, 0))
        #expect(lines[1].text == "next")
    }

    @Test func colonFormAndBrightColors() {
        let lines = TerminalText.parse("\u{1B}[38:2::10:20:30mA\u{1B}[91;104mB\u{1B}[39;49mC")
        #expect(lines[0].runs.map(\.style.foreground) == [.rgb(10, 20, 30), .palette(9), nil])
        #expect(lines[0].runs[1].style.background == .palette(12))
    }

    @Test func cursorMovesBecomeSpaces() {
        // What `zmx history --vt` writes for cells an agent skipped over instead of printing.
        let lines = TerminalText.parse("an\u{1B}[1Cerror\u{1B}[3C\u{1B}[1mselected\u{1B}[0m\u{1B}[23Gend\u{1B}[C!")
        #expect(lines[0].text == "an error   selected   end !")
        #expect(lines[0].runs.first { $0.text.contains("selected") }?.style.bold == true)
    }

    @Test func keepsBackgroundPaddedRuns() {
        let lines = TerminalText.parse("\u{1B}[44m  hi  \u{1B}[0m   ")
        #expect(lines[0].text == "  hi  ")
    }

    @Test func xtermCube() {
        #expect(TerminalText.xterm(16)! == (0, 0, 0))
        #expect(TerminalText.xterm(231)! == (255, 255, 255))
        #expect(TerminalText.xterm(232)! == (8, 8, 8))
        #expect(TerminalText.xterm(3) == nil)
    }
}

@Suite struct ScreenChoicesTests {
    @Test func claudePermissionPrompt() throws {
        let screen = """
        ╭─ Bash command ─╮
          rm -rf build/
        Do you want to proceed?
        ❯ 1. Yes
          2. Yes, and don't ask again for rm commands in this project
          3. No, and tell Claude what to do differently (esc)
        """
        let prompt = try #require(ScreenChoices.detect(in: screen.components(separatedBy: "\n")))
        #expect(prompt.question == "Do you want to proceed?")
        #expect(prompt.choices.map(\.number) == [1, 2, 3])
        #expect(prompt.choices[0].selected)
        #expect(prompt.choices[0].label == "Yes")
        #expect(!prompt.choices[1].selected)
    }

    @Test func boxedMenuWithDescriptions() throws {
        let screen = """
        │ Select model                       │
        │ ❯ 1. Opus     Most capable         │
        │       for complex work             │
        │   2. Sonnet   Fast                 │
        """
        let prompt = try #require(ScreenChoices.detect(in: screen.components(separatedBy: "\n")))
        #expect(prompt.choices.count == 2)
        #expect(prompt.question == nil)
    }

    @Test func ignoresOrdinaryNumberedText() {
        let screen = """
        Steps:
        1. Install deps
        then run the build
        > _
        """
        #expect(ScreenChoices.detect(in: screen.components(separatedBy: "\n")) == nil)
        #expect(ScreenChoices.detect(in: ["2. Two", "3. Three"]) == nil)
    }

    @Test func ignoresAnsweredMenu() {
        let lines = ["Do you want to proceed?", "❯ 1. Yes", "  2. No", "", "✻ Continuing… (esc to interrupt)", "Done.", ">"]
        #expect(ScreenChoices.detect(in: lines) == nil)
        let withHint = ["Do you want to proceed?", "❯ 1. Yes", "  2. No", "", "Esc to cancel · Tab to amend"]
        #expect(ScreenChoices.detect(in: withHint)?.choices.count == 2)
    }

    @Test func picksTheLowestMenu() throws {
        let lines = ["1. old", "2. old", "", "Continue?", "❯ 1. Yes", "  2. No"]
        let prompt = try #require(ScreenChoices.detect(in: lines))
        #expect(prompt.choices.map(\.label) == ["Yes", "No"])
        #expect(prompt.question == "Continue?")
    }
}
