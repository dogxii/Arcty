import Testing
@testable import ArctyRemoteKit

@Suite struct TranslationTextTests {
    @Test func protectsCodePathsAndFlags() {
        let p = TranslationText.protect("Run `claude --resume <id>` in ~/.claude/projects, then pass --last to codex and open AgentSessionHistory.swift.")
        #expect(p.tokens == ["`claude --resume <id>`", "~/.claude/projects", "--last", "AgentSessionHistory.swift"])
        #expect(p.text == "Run X0 in X1, then pass X2 to codex and open X3.")
    }

    @Test func leavesOrdinaryWordsAlone() {
        let p = TranslationText.protect("A built-in option and/or a re-run, nothing to keep.")
        #expect(p.tokens.isEmpty)
    }

    @Test func restoresInAnyOrderAndDetectsLoss() {
        // X1 must not swallow the start of X10.
        let tokens = (0...10).map { "t\($0)" }
        let all = (0...10).reversed().map { "X\($0)" }.joined(separator: " ")
        #expect(TranslationText.restore(all, tokens) == (0...10).reversed().map { "t\($0)" }.joined(separator: " "))
        #expect(TranslationText.restore("运行 X0，打开 X1。", ["`x`", "y.swift"]) == "运行 `x`，打开 y.swift。")
        #expect(TranslationText.restore("运行 X0。", ["`x`", "y.swift"]) == nil)
    }
}
