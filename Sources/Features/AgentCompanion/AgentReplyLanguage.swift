import Foundation

/// "Agents reply in 简体中文", through each agent's own user-level instructions file, so it holds
/// however the agent is started (launcher, prompt, or typed in a shell).
///
/// Arcty owns one marked block per file and touches nothing else in it:
///
///     <!-- arcty:reply-language zh-Hans -->
///     Reply to the user in Simplified Chinese (简体中文). …
///     <!-- /arcty:reply-language -->
///
/// Off removes the block (and a file left empty). Only agents whose config folder exists are
/// written to. The files are the source of truth: no separate setting to drift from them.
enum AgentReplyLanguage {
    struct Language: Identifiable, Hashable {
        let id: String
        let name: String
        let english: String
    }

    static let languages: [Language] = [
        Language(id: "zh-Hans", name: "简体中文", english: "Simplified Chinese (简体中文)"),
        Language(id: "zh-Hant", name: "繁體中文", english: "Traditional Chinese (繁體中文)"),
        Language(id: "ja", name: "日本語", english: "Japanese (日本語)"),
        Language(id: "ko", name: "한국어", english: "Korean (한국어)")
    ]

    struct Target {
        let agents: String
        let path: String
    }

    /// Relative to the home folder.
    static let targets: [Target] = [
        Target(agents: "Claude Code", path: ".claude/CLAUDE.md"),
        Target(agents: "Codex", path: ".codex/AGENTS.md"),
        Target(agents: "Gemini, Antigravity", path: ".gemini/GEMINI.md"),
        Target(agents: "opencode", path: ".config/opencode/AGENTS.md")
    ]

    /// Tests point this somewhere else.
    nonisolated(unsafe) static var home = FileManager.default.homeDirectoryForCurrentUser

    /// Files for agents that are set up on this Mac (their config folder exists).
    static func installedTargets() -> [(target: Target, url: URL)] {
        targets.compactMap { target in
            let url = home.appendingPathComponent(target.path)
            var isDir: ObjCBool = false
            let dir = url.deletingLastPathComponent().path
            return FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue ? (target, url) : nil
        }
    }

    /// The language the files ask for, nil when none does.
    static func current() -> Language? {
        for (_, url) in installedTargets() {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let match = text.firstMatch(of: /<!-- arcty:reply-language ([A-Za-z-]+) -->/) else { continue }
            return languages.first { $0.id == String(match.1) }
        }
        return nil
    }

    /// Writes (or with nil removes) the block in every installed agent's file.
    static func apply(_ language: Language?) throws {
        for (_, url) in installedTargets() {
            let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            var text = removingBlock(from: existing)
            if let language {
                // The user's text stays as written; only blank lines at its end make way.
                let body = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                text = (body.isEmpty ? "" : body + "\n\n") + block(for: language) + "\n"
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            } else if text != existing {
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    static func block(for language: Language) -> String {
        """
        <!-- arcty:reply-language \(language.id) -->
        Reply to the user in \(language.english). Keep code, commands, file paths, identifiers, log output and error messages exactly as they are.
        <!-- /arcty:reply-language -->
        """
    }

    static func removingBlock(from text: String) -> String {
        let pattern = #"\n*<!-- arcty:reply-language [A-Za-z-]+ -->.*?<!-- /arcty:reply-language -->\n?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let out = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n")
        // Leave the user's own text as it was: no extra blank lines where the block sat.
        return out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
    }
}
