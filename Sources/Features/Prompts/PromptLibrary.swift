import AppKit
import Foundation

/// One prompt file: `<repo>/.arcty/prompts/*.md` or `~/.config/arcty/prompts/*.md`, optional
/// front matter (`title`, `agent`, `worktree`) and a body with `{{variables}}`.
/// See docs/design/AGENT-PROMPTS.md.
struct AgentPrompt: Identifiable, Equatable, Sendable {
    /// File name without extension: a project prompt hides a personal one of the same name.
    let id: String
    let title: String
    let body: String
    /// Always start this agent in a new tab.
    let agent: AgentCLI?
    /// Start in a new worktree, its branch named after the task.
    let worktree: Bool
    let isProject: Bool

    var asksForInput: Bool { body.contains("{{input}}") }
    /// Starts a new tab rather than going to the open agent.
    var opensTab: Bool { agent != nil || worktree }

    /// The body's first line of prose, variables left out, for the Omnibar.
    var summary: String {
        body.split(separator: "\n")
            .map {
                $0.replacingOccurrences(of: "\\{\\{[a-z]+\\}\\}", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ":")))
            }
            .first { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("---") } ?? ""
    }
}

/// Values for a prompt's variables, gathered when it is used.
struct PromptContext: Sendable {
    var selection: String?
    var file: String?
    var diff: String?
    var branch: String?
    var clipboard: String?
    var input: String?
}

enum PromptLibrary {
    static var personalFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/arcty/prompts", isDirectory: true)
    }

    static func projectFolder(repoRoot: String) -> URL {
        URL(fileURLWithPath: repoRoot).appendingPathComponent(".arcty/prompts", isDirectory: true)
    }

    /// Personal and project prompts, by title; reads files, so call it off the main thread.
    nonisolated static func load(repoRoot: String?) -> [AgentPrompt] {
        var byID: [String: AgentPrompt] = [:]
        for prompt in read(personalFolder, isProject: false) { byID[prompt.id] = prompt }
        if let repoRoot {
            for prompt in read(projectFolder(repoRoot: repoRoot), isProject: true) { byID[prompt.id] = prompt }
        }
        return byID.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private nonisolated static func read(_ folder: URL, isProject: Bool) -> [AgentPrompt] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "md" && $0.lastPathComponent.lowercased() != "readme.md" }
            .compactMap { url in
                (try? String(contentsOf: url, encoding: .utf8)).map {
                    parse($0, id: url.deletingPathExtension().lastPathComponent, isProject: isProject)
                }
            }
    }

    nonisolated static func parse(_ text: String, id: String, isProject: Bool) -> AgentPrompt {
        var fields: [String: String] = [:]
        var body = text
        let lines = text.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                var value = String(line[line.index(after: colon)...])
                if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]) }
                fields[key] = value.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
            body = lines[(end + 1)...].joined(separator: "\n")
        }
        let title = fields["title"].flatMap { $0.isEmpty ? nil : $0 }
            ?? id.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return AgentPrompt(
            id: id,
            title: title,
            body: body.trimmingCharacters(in: .whitespacesAndNewlines),
            agent: fields["agent"].flatMap(agent(named:)),
            worktree: ["true", "yes", "1"].contains(fields["worktree"]?.lowercased() ?? ""),
            isProject: isProject
        )
    }

    /// "claude", "Claude", "cursor-agent"…
    nonisolated static func agent(named name: String) -> AgentCLI? {
        let n = name.lowercased()
        if n == "cursor-agent" { return .cursor }
        if n == "antigravity" { return .agy }
        return AgentCLI(rawValue: n).flatMap { $0 == .none ? nil : $0 }
    }

    /// Fills the variables; one with no value (nothing selected…) becomes empty.
    nonisolated static func expand(_ body: String, _ context: PromptContext) -> String {
        let values: [String: String?] = [
            "selection": context.selection,
            "file": context.file,
            "diff": context.diff,
            "branch": context.branch,
            "clipboard": context.clipboard,
            "input": context.input
        ]
        var out = body
        for (name, value) in values {
            out = out.replacingOccurrences(of: "{{\(name)}}", with: value ?? "")
        }
        // Collapse the blank lines an empty variable leaves behind.
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `git diff HEAD`, capped so a huge change doesn't flood the agent's input.
    nonisolated static func diff(repoRoot: String, limit: Int = 100_000) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["diff", "HEAD"]
        proc.currentDirectoryURL = URL(fileURLWithPath: repoRoot)
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, !data.isEmpty else { return nil }
        if data.count <= limit { return String(decoding: data, as: UTF8.self) }
        let head = String(decoding: data.prefix(limit), as: UTF8.self)
        return head + "\n[… diff cut at \(limit / 1000) KB of \(data.count / 1000) KB]"
    }

    /// The personal folder, created with a few starters the first time.
    static func ensurePersonalFolder() -> URL {
        let folder = personalFolder
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in starters {
                try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        }
        return folder
    }

    private static let starters: [(String, String)] = [
        ("review-changes.md", """
        ---
        title: Review my changes
        ---
        Review the uncommitted changes below. Point out bugs, missed edge cases and anything that \
        doesn't match the surrounding code. Don't change anything yet.

        {{diff}}
        """),
        ("explain-selection.md", """
        ---
        title: Explain this
        ---
        Explain what this does and anything surprising about it:

        {{selection}}
        """),
        ("fix-error.md", """
        ---
        title: Fix this error
        ---
        Find the cause of this error and fix it. Tell me what was wrong.

        {{selection}}
        """),
        ("new-task-in-worktree.md", """
        ---
        title: New task in a worktree
        worktree: true
        ---
        {{input}}
        """)
    ]

    /// Turns "Fix the login redirect" into "fix-the-login-redirect" and "修复登录跳转" into itself
    /// (for a worktree's branch; git takes any letters).
    nonisolated static func slug(_ text: String) -> String {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var out = ""
        for word in words {
            let next = out.isEmpty ? word : out + "-" + word
            if next.count > 40 { break }
            out = next
        }
        return out.isEmpty ? "task" : out
    }
}

extension AgentCLI {
    /// Shell line starting this agent with the prompt in `promptFile` already submitted, or nil
    /// when we don't know how it takes one. The prompt goes through a file so the line stays
    /// short in history and quoting can't break.
    func launchLine(executable: String, promptFile: String) -> String? {
        let quoted = "'" + promptFile.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let arg = "\"$(cat \(quoted))\""
        switch self {
        case .claude, .codex, .cursor: return "\(executable) \(arg)"
        case .gemini, .agy: return "\(executable) -i \(arg)"
        case .opencode: return "\(executable) --prompt \(arg)"
        default: return nil
        }
    }
}
