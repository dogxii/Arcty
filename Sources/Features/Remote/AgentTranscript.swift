import ArctyRemoteKit
import Foundation

/// An agent's conversation as chat messages, read from the transcript the agent itself saves on
/// this Mac (Claude Code, Codex). Read-only and local; only the end of the file is read, so a long
/// session costs the same as a short one. Thinking, tool output and injected context are left out:
/// the phone shows what was said and which tools ran.
enum AgentTranscript {
    static let agents: Set<AgentCLI> = [.claude, .codex]

    /// The newest messages of a conversation, oldest first.
    static func items(_ ref: AgentSessionRef, limit: Int = 80) -> [RemoteChatItem]? {
        guard let url = file(for: ref) else { return nil }
        var items: [RemoteChatItem] = []
        for (offset, object) in tail(of: url, bytes: 1_500_000, needles: needles(ref.agent)) {
            if object["isSidechain"] as? Bool == true || object["isMeta"] as? Bool == true { continue }
            let parsed = ref.agent == .claude ? claude(object) : codex(object)
            for (i, (role, text)) in parsed.enumerated() {
                items.append(RemoteChatItem(id: "\(offset).\(i)", role: role, text: text))
            }
        }
        return Array(items.suffix(limit))
    }

    /// Size and modification time: unchanged means nothing to send.
    static func signature(_ ref: AgentSessionRef) -> String? {
        guard let url = file(for: ref),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return "\(url.path)|\(values.fileSize ?? 0)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    // MARK: Finding the file

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let lock = NSLock()
    nonisolated(unsafe) private static var found: [String: URL] = [:]

    static func file(for ref: AgentSessionRef) -> URL? {
        let key = "\(ref.agent.rawValue):\(ref.sessionID)"
        lock.lock()
        let cached = found[key]
        lock.unlock()
        if let cached, FileManager.default.fileExists(atPath: cached.path) { return cached }
        let url: URL?
        switch ref.agent {
        case .claude:
            // ~/.claude/projects/<folder>/<id>.jsonl
            let root = home.appendingPathComponent(".claude/projects", isDirectory: true)
            let projects = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            url = projects.lazy.map { $0.appendingPathComponent(ref.sessionID + ".jsonl") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        case .codex:
            // ~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl
            let root = home.appendingPathComponent(".codex/sessions", isDirectory: true)
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
            url = walker?.lazy.compactMap { $0 as? URL }.first { $0.lastPathComponent.hasSuffix("-\(ref.sessionID).jsonl") }
        default:
            url = nil
        }
        if let url {
            lock.lock()
            found[key] = url
            lock.unlock()
        }
        return url
    }

    // MARK: Reading

    /// Lines that can hold a message contain one of these; the rest (API logs, snapshots,
    /// token counts) aren't parsed at all.
    private static func needles(_ agent: AgentCLI) -> [Data] {
        switch agent {
        case .claude: return [Data("\"type\":\"user\"".utf8), Data("\"type\":\"assistant\"".utf8)]
        default: return [Data("\"type\":\"response_item\"".utf8)]
        }
    }

    /// JSON objects of the last `bytes` of the file, each with the byte offset of its line.
    private static func tail(of url: URL, bytes: Int, needles: [Data]) -> [(Int, [String: Any])] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return [] }
        var out: [(Int, [String: Any])] = []
        var lineStart = data.startIndex
        // Starting mid-file, the first line is cut: skip it.
        var skip = start > 0
        for index in data.indices where data[index] == 0x0A {
            defer { lineStart = index + 1 }
            if skip { skip = false; continue }
            let line = data[lineStart..<index]
            guard needles.contains(where: { line.range(of: $0) != nil }),
                  let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            out.append((Int(start) + lineStart - data.startIndex, object))
        }
        return out
    }

    // MARK: Claude Code

    private static func claude(_ object: [String: Any]) -> [(RemoteChatItem.Role, String)] {
        let type = object["type"] as? String
        guard type == "user" || type == "assistant", let message = object["message"] as? [String: Any] else { return [] }
        if type == "user" {
            if let text = message["content"] as? String {
                return AgentSessionHistory.isPrompt(text) ? [(.user, capped(text, 4000))] : []
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { block in
                guard block["type"] as? String == "text", let text = block["text"] as? String,
                      AgentSessionHistory.isPrompt(text) else { return nil }
                return (.user, capped(text, 4000))
            }
        }
        let blocks = message["content"] as? [[String: Any]] ?? []
        return blocks.compactMap { block in
            switch block["type"] as? String {
            case "text":
                guard let text = block["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return (.assistant, capped(text, 8000))
            case "tool_use":
                return (.tool, toolLine(block["name"] as? String ?? "Tool", block["input"] as? [String: Any] ?? [:]))
            default:
                return nil
            }
        }
    }

    /// "Bash: npm test", "Edit: LoginView.swift".
    private static func toolLine(_ rawName: String, _ input: [String: Any]) -> String {
        // MCP tools are mcp__<server>__<tool>.
        let name = rawName.hasPrefix("mcp__") ? String(rawName.split(separator: "_").last ?? Substring(rawName)) : rawName
        let detail: String?
        if let path = input["file_path"] as? String ?? input["notebook_path"] as? String {
            detail = URL(fileURLWithPath: path).lastPathComponent
        } else {
            detail = ["description", "command", "pattern", "url", "query", "prompt"].lazy
                .compactMap { input[$0] as? String }.first
                ?? input.values.lazy.compactMap { $0 as? String }.first
        }
        guard let detail = detail.flatMap(firstLine) else { return name }
        return "\(name): \(detail)"
    }

    // MARK: Codex

    private static func codex(_ object: [String: Any]) -> [(RemoteChatItem.Role, String)] {
        guard object["type"] as? String == "response_item", let payload = object["payload"] as? [String: Any] else { return [] }
        switch payload["type"] as? String {
        case "message":
            let role = payload["role"] as? String
            guard role == "user" || role == "assistant" else { return [] }
            let texts = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
            if role == "assistant" {
                let text = texts.joined(separator: "\n\n")
                return text.isEmpty ? [] : [(.assistant, capped(text, 8000))]
            }
            // Codex sends AGENTS.md and <environment_context> as user messages too.
            return texts.filter(AgentSessionHistory.isPrompt).map { (.user, capped($0, 4000)) }
        case "function_call":
            let name = payload["name"] as? String ?? "tool"
            let arguments = (payload["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any] ?? [:]
            let command = (arguments["command"] as? [String])?.joined(separator: " ") ?? arguments["cmd"] as? String
            return [(.tool, command.flatMap(firstLine).map { "\(name): \($0)" } ?? name)]
        case "custom_tool_call":
            // exec: script calling tools.exec_command({cmd: "…"}).
            let name = payload["name"] as? String ?? "tool"
            let input = payload["input"] as? String ?? ""
            if let range = input.range(of: #"cmd:\s*"((?:[^"\\]|\\.)*)""#, options: .regularExpression) {
                let cmd = input[range].drop { $0 != "\"" }.dropFirst().dropLast()
                return [(.tool, "Shell: " + (firstLine(String(cmd)) ?? ""))]
            }
            return [(.tool, firstLine(input).map { "\(name): \($0)" } ?? name)]
        case "local_shell_call":
            let command = ((payload["action"] as? [String: Any])?["command"] as? [String])?.joined(separator: " ")
            return [(.tool, "Shell: " + (command.flatMap(firstLine) ?? ""))]
        default:
            return []
        }
    }

    // MARK: Text

    private static func firstLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !line.isEmpty else { return nil }
        return line.count > 120 ? String(line.prefix(119)) + "…" : line
    }

    private static func capped(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
    }
}
