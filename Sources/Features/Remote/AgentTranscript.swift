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
        // Screenshots and long tool output can fill the end of a file: read further back until
        // there's a screenful of messages.
        var items: [RemoteChatItem] = []
        for bytes in [1_500_000, 8_000_000] {
            let (found, whole) = read(url, ref.agent, bytes: bytes)
            items = found
            if whole || items.count >= limit / 2 { break }
        }
        return Array(items.suffix(limit))
    }

    /// The items in the last `bytes` of the file, and whether that was the whole file.
    private static func read(_ url: URL, _ agent: AgentCLI, bytes: Int) -> ([RemoteChatItem], Bool) {
        var items: [RemoteChatItem] = []
        /// Claude reports a tool's error in a later line, by the call's id.
        var toolIndex: [String: Int] = [:]
        let (lines, whole) = tail(of: url, bytes: bytes, needles: needles(agent))
        for (offset, object) in lines {
            // Subagents, injected context, and the summary that stands in for a compacted conversation.
            if ["isSidechain", "isMeta", "isCompactSummary", "isVisibleInTranscriptOnly"].contains(where: { object[$0] as? Bool == true }) { continue }
            let entries = agent == .claude ? claude(object) : codex(object)
            for (i, entry) in entries.enumerated() {
                switch entry {
                case .item(let item, let callID):
                    var item = item
                    item.id = "\(offset).\(i)"
                    if let callID { toolIndex[callID] = items.count }
                    items.append(item)
                case .failed(let callID):
                    if let index = toolIndex[callID] { items[index].tool?.failed = true }
                }
            }
        }
        return (items, whole)
    }

    private enum Entry {
        /// A message or tool call, with the call's id for a later result.
        case item(RemoteChatItem, callID: String?)
        case failed(callID: String)

        static func message(_ role: RemoteChatItem.Role, _ text: String) -> Entry {
            .item(RemoteChatItem(id: "", role: role, text: text), callID: nil)
        }

        static func tool(_ call: RemoteToolCall, id: String? = nil) -> Entry {
            let text = call.detail.map { "\(call.name): \($0)" } ?? call.name
            return .item(RemoteChatItem(id: "", role: .tool, text: text, tool: call), callID: id)
        }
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

    /// JSON objects of the last `bytes` of the file, each with the byte offset of its line, and
    /// whether that was the whole file.
    private static func tail(of url: URL, bytes: Int, needles: [Data]) -> ([(Int, [String: Any])], whole: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ([], true) }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return ([], true) }
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return ([], true) }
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
        return (out, start == 0)
    }

    // MARK: Claude Code

    private static func claude(_ object: [String: Any]) -> [Entry] {
        let type = object["type"] as? String
        guard type == "user" || type == "assistant", let message = object["message"] as? [String: Any] else { return [] }
        if type == "user" {
            if let text = message["content"] as? String {
                return userEntry(text).map { [$0] } ?? []
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { block in
                switch block["type"] as? String {
                case "text":
                    return (block["text"] as? String).flatMap(userEntry)
                case "tool_result":
                    guard block["is_error"] as? Bool == true, let id = block["tool_use_id"] as? String else { return nil }
                    return .failed(callID: id)
                default:
                    return nil
                }
            }
        }
        let blocks = message["content"] as? [[String: Any]] ?? []
        return blocks.compactMap { block in
            switch block["type"] as? String {
            case "text":
                guard let text = block["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return .message(.assistant, capped(text, 8000))
            case "tool_use":
                return .tool(claudeTool(block["name"] as? String ?? "Tool", block["input"] as? [String: Any] ?? [:]),
                             id: block["id"] as? String)
            default:
                return nil
            }
        }
    }

    /// What the user typed; Claude's own notes ("[Request interrupted by user]") as notes.
    private static func userEntry(_ text: String) -> Entry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[Request interrupted") { return .message(.note, "Interrupted") }
        guard AgentSessionHistory.isPrompt(trimmed) else { return nil }
        return .message(.user, capped(trimmed, 4000))
    }

    /// Bash → its description or command, Edit → the file and its +/− lines.
    private static func claudeTool(_ rawName: String, _ input: [String: Any]) -> RemoteToolCall {
        // MCP tools are mcp__<server>__<tool>.
        let name = rawName.hasPrefix("mcp__") ? String(rawName.split(separator: "_").last ?? Substring(rawName)) : rawName
        var call = RemoteToolCall(name: name)
        if let path = input["file_path"] as? String ?? input["notebook_path"] as? String {
            call.detail = URL(fileURLWithPath: path).lastPathComponent
        } else {
            call.detail = ["description", "command", "pattern", "url", "query", "prompt"].lazy
                .compactMap { input[$0] as? String }.first
                ?? input.values.lazy.compactMap { $0 as? String }.first
            call.detail = call.detail.flatMap(firstLine)
        }
        switch name {
        case "Edit":
            call.added = lineCount(input["new_string"])
            call.removed = lineCount(input["old_string"])
        case "MultiEdit":
            let edits = input["edits"] as? [[String: Any]] ?? []
            call.added = edits.reduce(0) { $0 + lineCount($1["new_string"]) }
            call.removed = edits.reduce(0) { $0 + lineCount($1["old_string"]) }
        case "Write":
            call.added = lineCount(input["content"])
        default:
            break
        }
        return call
    }

    private static func lineCount(_ value: Any?) -> Int {
        guard let text = value as? String, !text.isEmpty else { return 0 }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    // MARK: Codex

    private static func codex(_ object: [String: Any]) -> [Entry] {
        guard object["type"] as? String == "response_item", let payload = object["payload"] as? [String: Any] else { return [] }
        switch payload["type"] as? String {
        case "message":
            let role = payload["role"] as? String
            guard role == "user" || role == "assistant" else { return [] }
            let texts = (payload["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
            if role == "assistant" {
                let text = texts.joined(separator: "\n\n")
                return text.isEmpty ? [] : [.message(.assistant, capped(text, 8000))]
            }
            // Codex sends AGENTS.md and <environment_context> as user messages too.
            return texts.filter(AgentSessionHistory.isPrompt).map { .message(.user, capped($0, 4000)) }
        case "function_call":
            let name = payload["name"] as? String ?? "tool"
            // Polling a running command isn't a step of its own.
            guard name != "wait" else { return [] }
            let arguments = (payload["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any] ?? [:]
            let command = (arguments["command"] as? [String])?.joined(separator: " ") ?? arguments["cmd"] as? String
            return [.tool(RemoteToolCall(name: command == nil ? name : "Shell", detail: command.flatMap(firstLine)))]
        case "custom_tool_call":
            let name = payload["name"] as? String ?? "tool"
            let input = payload["input"] as? String ?? ""
            if let patch = patchCall(input) { return [.tool(patch)] }
            // exec: a script calling tools.exec_command({cmd: "…"}).
            if let range = input.range(of: #"cmd:\s*"((?:[^"\\]|\\.)*)""#, options: .regularExpression) {
                let cmd = input[range].drop { $0 != "\"" }.dropFirst().dropLast()
                return [.tool(RemoteToolCall(name: "Shell", detail: firstLine(String(cmd))))]
            }
            return [.tool(RemoteToolCall(name: name, detail: firstLine(input)))]
        case "local_shell_call":
            let command = ((payload["action"] as? [String: Any])?["command"] as? [String])?.joined(separator: " ")
            return [.tool(RemoteToolCall(name: "Shell", detail: command.flatMap(firstLine)))]
        default:
            return []
        }
    }

    /// apply_patch: the files it touches and its +/− lines.
    private static func patchCall(_ input: String) -> RemoteToolCall? {
        guard input.contains("*** Begin Patch") else { return nil }
        var files: [String] = []
        var added = 0, removed = 0
        for line in input.split(separator: "\n") {
            for marker in ["*** Update File: ", "*** Add File: ", "*** Delete File: "] where line.hasPrefix(marker) {
                files.append(URL(fileURLWithPath: String(line.dropFirst(marker.count))).lastPathComponent)
            }
            if line.hasPrefix("+"), !line.hasPrefix("+++") { added += 1 }
            if line.hasPrefix("-"), !line.hasPrefix("---") { removed += 1 }
        }
        let detail = files.count > 1 ? "\(files[0]) +\(files.count - 1)" : files.first
        return RemoteToolCall(name: "Edit", detail: detail, added: added, removed: removed)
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
