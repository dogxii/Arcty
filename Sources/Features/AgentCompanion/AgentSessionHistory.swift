import AppKit
import Foundation
import SQLite3

/// A conversation an agent CLI saved on this Mac, resumable with its own `--resume`.
struct PastSession: Identifiable, Equatable, Sendable {
    let agent: AgentCLI
    let sessionID: String
    let title: String
    /// The folder it ran in: resuming starts there (agents look sessions up by folder).
    let cwd: String
    let updated: Date

    var id: String { "\(agent.rawValue):\(sessionID)" }

    /// The shell line that brings it back.
    var resumeCommand: String? { agent.resumeCommand(sessionID: sessionID) }

    var ref: AgentSessionRef { AgentSessionRef(agent: agent, sessionID: sessionID, title: title) }
}

/// Conversations agents keep on disk, read where each one stores them. Read-only and local:
/// nothing is sent anywhere, and only what a list needs (id, title, folder, time) is read,
/// from the start (and for Claude the end) of each file. Gemini resumes by list position only,
/// which can't be pointed at one conversation reliably, so it isn't listed.
///
/// - Claude Code: `~/.claude/projects/<folder>/<id>.jsonl` (title from its `ai-title` line)
/// - Codex: `~/.codex/sessions/**/rollout-*.jsonl` (first line: id, cwd) + `session_index.jsonl` (names)
/// - opencode: `~/.local/share/opencode/opencode.db`, table `session`
/// - Antigravity: `~/.gemini/antigravity-cli/conversation_summaries.db`
enum AgentSessionHistory {
    /// Newest first, at most `limit`. Reads files; call it off the main thread.
    static func load(limit: Int = 400) -> [PastSession] {
        let all = claude() + codex() + opencode() + antigravity()
        // A conversation whose folder is gone (a removed worktree, a temp dir) can't be resumed:
        // agents look sessions up by folder.
        let fm = FileManager.default
        return Array(all.filter { fm.fileExists(atPath: $0.cwd) }.sorted { $0.updated > $1.updated }.prefix(limit))
    }

    /// Unchanged files aren't read again: (path, modification date, size) → result.
    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (Date, Int, PastSession?)] = [:]

        func value(_ url: URL, make: () -> PastSession?) -> PastSession? {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let date = values?.contentModificationDate ?? .distantPast
            let size = values?.fileSize ?? 0
            lock.lock()
            if let hit = entries[url.path], hit.0 == date, hit.1 == size {
                lock.unlock()
                return hit.2
            }
            lock.unlock()
            let made = make()
            lock.lock()
            entries[url.path] = (date, size, made)
            lock.unlock()
            return made
        }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser

    // MARK: Claude Code

    private static func claude() -> [PastSession] {
        let root = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let fm = FileManager.default
        guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [PastSession] = []
        for project in projects {
            let files = (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "jsonl" {
                if let session = cache.value(file, make: { claudeSession(file) }) { out.append(session) }
            }
        }
        return out
    }

    /// The conversation a running Claude Code process is having, from the record Claude keeps
    /// for each process (`~/.claude/sessions/<pid>.json`). Exact, unlike matching by folder,
    /// and it follows `/clear`.
    nonisolated static func claudeLiveSession(pid: pid_t) -> String? {
        let url = home.appendingPathComponent(".claude/sessions/\(pid).json")
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (object["pid"] as? NSNumber)?.int32Value == pid,
              let id = object["sessionId"] as? String, !id.isEmpty else { return nil }
        // Left behind by an earlier process that had the same pid.
        if let started = (object["startedAt"] as? NSNumber)?.doubleValue, let processStart = ProcessInspector.startTime(of: pid),
           started / 1000 < processStart.timeIntervalSince1970 - 10 {
            return nil
        }
        return id
    }

    /// The conversation a running Codex process is writing, if it holds its `rollout-…-<uuid>.jsonl`
    /// file open.
    nonisolated static func codexLiveSession(pid: pid_t) -> String? {
        guard let paths = ProcessInspector.openFilePaths(of: pid) else { return nil }
        for path in paths where path.contains("/.codex/sessions/") && path.hasSuffix(".jsonl") {
            let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            // rollout-YYYY-MM-DDTHH-MM-SS-<uuid> (UUID is 36 chars at the end).
            guard stem.hasPrefix("rollout-"), stem.count > 37 else { continue }
            let id = String(stem.suffix(36))
            if UUID(uuidString: id) != nil { return id }
        }
        return nil
    }

    /// Fast, non-blocking live session ID lookup for a pane (exact PID check where available,
    /// falling back to `pane.agentSession` tracked by `ConversationKeeper`).
    nonisolated static func liveSessionID(for pane: PaneMetadata, pid: pid_t?) -> String? {
        guard pane.agentCLI.canResume else { return nil }
        let remembered = pane.agentSession?.agent == pane.agentCLI ? pane.agentSession?.sessionID : nil
        switch pane.agentCLI {
        case .claude:
            return pid.flatMap(claudeLiveSession(pid:)) ?? remembered
        case .agy:
            if let pid, let ids = AgentSessionIndex.antigravityConversationIDs(pid: pid) {
                return ids.first
            }
            return remembered
        case .codex:
            return pid.flatMap(codexLiveSession(pid:)) ?? remembered
        case .opencode:
            return remembered
        default:
            return nil
        }
    }

    /// Local transcript or database file holding the conversation, if present on disk.
    nonisolated static func transcriptPath(agent: AgentCLI, sessionID: String) -> String? {
        let fm = FileManager.default
        switch agent {
        case .claude, .codex:
            return AgentTranscript.file(for: AgentSessionRef(agent: agent, sessionID: sessionID, title: ""))?.path
        case .agy:
            let transcript = home.appendingPathComponent(".gemini/antigravity-cli/brain/\(sessionID)/.system_generated/logs/transcript.jsonl").path
            if fm.fileExists(atPath: transcript) { return transcript }
            let db = home.appendingPathComponent(".gemini/antigravity-cli/conversations/\(sessionID).db").path
            return fm.fileExists(atPath: db) ? db : nil
        case .opencode:
            let db = home.appendingPathComponent(".local/share/opencode/opencode.db").path
            return fm.fileExists(atPath: db) ? db : nil
        default:
            return nil
        }
    }

    enum CopyKind: Sendable {
        case handoffPrompt
        case sessionID
        case transcriptPath
        case resumeCommand
    }

    /// Builds a concise, ready-to-paste prompt so another agent can read the local transcript
    /// and continue this conversation.
    nonisolated static func handoffPrompt(agent: AgentCLI, sessionID: String, cwd: String, transcriptPath: String?) -> String {
        var lines = [
            "Continue this \(agent.displayName) session in \(cwd):",
            "- Session ID: \(sessionID)"
        ]
        if let transcriptPath {
            let label = agent == .opencode ? "Session DB" : "Transcript"
            lines.append("- \(label): \(transcriptPath)")
        }
        if let resume = agent.resumeCommand(sessionID: sessionID) {
            lines.append("- Resume command: `\(resume)`")
        }
        lines.append("")
        if transcriptPath != nil {
            lines.append("Read the recent turns of this session to pick up the context, briefly summarize where things stand, and continue from there.")
        } else {
            lines.append("Pick up the context from this session, briefly summarize where things stand, and continue from there.")
        }
        return lines.joined(separator: "\n")
    }

    /// Copies the requested session info to the system clipboard (resolving file paths off the
    /// main thread so right-click menus stay instant).
    @MainActor
    static func copy(_ kind: CopyKind, for pane: PaneMetadata, sessionID: String?) {
        guard let sessionID, !sessionID.isEmpty else { NSSound.beep(); return }
        let agent = pane.agentCLI
        let cwd = pane.cwd
        DispatchQueue.global(qos: .userInitiated).async {
            let text: String?
            switch kind {
            case .sessionID:
                text = sessionID
            case .resumeCommand:
                text = agent.resumeCommand(sessionID: sessionID)
            case .transcriptPath:
                text = transcriptPath(agent: agent, sessionID: sessionID)
            case .handoffPrompt:
                let path = transcriptPath(agent: agent, sessionID: sessionID)
                text = handoffPrompt(agent: agent, sessionID: sessionID, cwd: cwd, transcriptPath: path)
            }
            DispatchQueue.main.async {
                guard let text, !text.isEmpty else { NSSound.beep(); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }

    private static func claudeSession(_ file: URL) -> PastSession? {
        guard let head = read(file, bytes: 256 * 1024, fromEnd: false) else { return nil }
        var cwd: String?
        var title: String?
        var firstPrompt: String?
        for object in jsonLines(head) {
            if cwd == nil, let c = object["cwd"] as? String { cwd = c }
            if object["type"] as? String == "ai-title", let t = object["aiTitle"] as? String { title = t }
            if firstPrompt == nil, object["type"] as? String == "user", object["isMeta"] as? Bool != true,
               let message = object["message"] as? [String: Any] {
                firstPrompt = promptText(message["content"])
            }
        }
        // The title is refined as the conversation goes on: the latest one is near the end.
        if let tail = read(file, bytes: 64 * 1024, fromEnd: true) {
            for object in jsonLines(tail) where object["type"] as? String == "ai-title" {
                if let t = object["aiTitle"] as? String { title = t }
            }
        }
        guard let cwd, let name = (title ?? firstPrompt).flatMap(oneLine) else { return nil }
        let updated = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return PastSession(agent: .claude, sessionID: file.deletingPathExtension().lastPathComponent, title: name, cwd: cwd, updated: updated)
    }

    // MARK: Codex

    private static func codex() -> [PastSession] {
        let root = home.appendingPathComponent(".codex/sessions", isDirectory: true)
        // Names the user (or Codex) gave threads; the last entry per id wins.
        var names: [String: String] = [:]
        if let index = try? String(contentsOf: home.appendingPathComponent(".codex/session_index.jsonl"), encoding: .utf8) {
            for object in jsonLines(index) {
                if let id = object["id"] as? String, let name = object["thread_name"] as? String, !name.isEmpty { names[id] = name }
            }
        }
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [PastSession] = []
        for case let file as URL in walker where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
            guard var session = cache.value(file, make: { codexSession(file) }) else { continue }
            if let name = names[session.sessionID].flatMap(oneLine) {
                session = PastSession(agent: .codex, sessionID: session.sessionID, title: name, cwd: session.cwd, updated: session.updated)
            }
            out.append(session)
        }
        return out
    }

    private static func codexSession(_ file: URL) -> PastSession? {
        guard let head = read(file, bytes: 256 * 1024, fromEnd: false) else { return nil }
        var id: String?
        var cwd: String?
        var prompt: String?
        var fallback: String?
        for object in jsonLines(head) {
            let payload = object["payload"] as? [String: Any] ?? [:]
            if object["type"] as? String == "session_meta" {
                id = payload["id"] as? String
                cwd = payload["cwd"] as? String
            }
            // What the user typed; Codex also sends AGENTS.md and <environment_context> as "user"
            // messages, which aren't prompts.
            if object["type"] as? String == "event_msg", payload["type"] as? String == "user_message",
               let message = payload["message"] as? String, isPrompt(message) {
                prompt = message
                break
            }
            if fallback == nil, object["type"] as? String == "response_item", payload["role"] as? String == "user",
               let content = payload["content"] as? [[String: Any]] {
                fallback = content.compactMap { $0["text"] as? String }.first(where: isPrompt)
            }
        }
        prompt = prompt ?? fallback
        guard let id, let cwd, let title = prompt.flatMap(oneLine) else { return nil }
        let updated = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return PastSession(agent: .codex, sessionID: id, title: title, cwd: cwd, updated: updated)
    }

    // MARK: opencode

    private static func opencode() -> [PastSession] {
        let path = home.appendingPathComponent(".local/share/opencode/opencode.db").path
        return rows(path, """
            SELECT id, title, directory, time_updated FROM session
            WHERE parent_id IS NULL AND time_archived IS NULL ORDER BY time_updated DESC LIMIT 300
            """) { stmt in
            guard let id = text(stmt, 0), let dir = text(stmt, 2), let title = text(stmt, 1).flatMap(oneLine),
                  !title.lowercased().hasPrefix("new session") else { return nil }
            let updated = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 3)) / 1000)
            return PastSession(agent: .opencode, sessionID: id, title: title, cwd: dir, updated: updated)
        }
    }

    // MARK: Antigravity

    private static func antigravity() -> [PastSession] {
        let path = home.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db").path
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return rows(path, """
            SELECT conversation_id, title, workspace_uris, last_modified_time FROM conversation_summaries
            WHERE nesting_depth = 0 ORDER BY last_modified_time DESC LIMIT 300
            """) { stmt in
            guard let id = text(stmt, 0), let title = text(stmt, 1).flatMap(oneLine),
                  let uris = text(stmt, 2).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String],
                  let dir = uris.first.flatMap(URL.init(string:))?.path, !dir.isEmpty else { return nil }
            let updated = text(stmt, 3).flatMap { stamp.date(from: String($0.prefix(19))) } ?? .distantPast
            return PastSession(agent: .agy, sessionID: id, title: title, cwd: dir, updated: updated)
        }
    }

    // MARK: Reading

    private static func read(_ url: URL, bytes: Int, fromEnd: Bool) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        if fromEnd {
            guard let size = try? handle.seekToEnd(), size > UInt64(bytes) else { return nil }
            try? handle.seek(toOffset: size - UInt64(bytes))
        }
        guard let data = try? handle.read(upToCount: bytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Whole JSON lines only: a cut-off first or last line is skipped.
    private static func jsonLines(_ text: String) -> [[String: Any]] {
        text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    /// A user message's text: a plain string, or the text parts of a list. Commands and
    /// injected context (`<command-name>…`, `<local-command-stdout>…`) aren't prompts.
    private static func promptText(_ content: Any?) -> String? {
        let text: String?
        if let s = content as? String {
            text = s
        } else if let parts = content as? [[String: Any]] {
            text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.first
        } else {
            text = nil
        }
        guard let text, !text.hasPrefix("<"), !text.hasPrefix("Caveat:") else { return nil }
        return text
    }

    /// Not injected context: instructions files, environment blocks, command wrappers.
    static func isPrompt(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && !t.hasPrefix("<") && !t.hasPrefix("# AGENTS.md") && !t.contains("<INSTRUCTIONS>")
    }

    /// First line, trimmed and capped: titles are one line in a list.
    private static func oneLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !line.isEmpty else { return nil }
        return line.count > 120 ? String(line.prefix(119)) + "…" : line
    }

    private static func rows(_ path: String, _ sql: String, row: (OpaquePointer) -> PastSession?) -> [PastSession] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        // A WAL database whose -shm can't be used read-only fails only once queried: then read
        // it as a snapshot.
        let snapshot = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
        for (name, flags) in [(path, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX),
                              (snapshot, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI)] {
            var db: OpaquePointer?
            guard sqlite3_open_v2(name, &db, flags, nil) == SQLITE_OK, let db else {
                sqlite3_close(db)
                continue
            }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 100)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
            defer { sqlite3_finalize(stmt) }
            var out: [PastSession] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let session = row(stmt) { out.append(session) }
            }
            return out
        }
        return []
    }

    private static func text(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        sqlite3_column_text(stmt, col).map { String(cString: $0) }
    }
}

extension AgentCLI {
    /// Its conversations can be resumed by id (Gemini's only by list position).
    var canResume: Bool { [.claude, .codex, .opencode, .agy].contains(self) }

    /// The shell line resuming one of this agent's conversations, or nil when it can't.
    func resumeCommand(sessionID: String) -> String? {
        guard let exe = executable else { return nil }
        let id = "'" + sessionID.replacingOccurrences(of: "'", with: "'\\''") + "'"
        switch self {
        case .claude: return "\(exe) --resume \(id)"
        case .codex: return "\(exe) resume \(id)"
        case .opencode: return "\(exe) --session \(id)"
        case .agy: return "\(exe) --conversation \(id)"
        default: return nil
        }
    }

    /// Starts this agent on its most recent conversation in the current folder, or nil when it
    /// can't.
    var continueCommand: String? {
        guard let exe = executable else { return nil }
        switch self {
        case .claude: return "\(exe) --continue"
        case .codex: return "\(exe) resume --last"
        case .agy, .opencode: return "\(exe) -c"
        default: return nil
        }
    }
}

extension WorkspaceStore {
    /// The pane already running `session`, if one is. For Antigravity, matches the exact
    /// conversation lock held by each pane's process; for other agents, matches a unique pane
    /// in the same folder when the conversation was updated in the last two minutes.
    func livePane(for session: PastSession) -> PaneMetadata? {
        if session.agent == .agy {
            var checkedAll = true
            for pane in state.panes.values where pane.agentCLI == .agy {
                guard let pid = AgentProcessMonitor.shared.agentPID(for: pane.id),
                      let ids = AgentSessionIndex.antigravityConversationIDs(pid: pid) else {
                    checkedAll = false
                    continue
                }
                if ids.contains(session.sessionID) { return pane }
            }
            if checkedAll { return nil }
        }
        guard Date().timeIntervalSince(session.updated) < 120 else { return nil }
        let folder = URL(fileURLWithPath: session.cwd).standardizedFileURL.path
        let matches = state.panes.values.filter {
            $0.agentCLI == session.agent && URL(fileURLWithPath: $0.cwd).standardizedFileURL.path == folder
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// Jumps to the pane running it, or opens a tab in its folder that resumes it.
    func resume(_ session: PastSession) {
        if let pane = livePane(for: session) {
            focusPane(pane.id)
        } else if let command = session.resumeCommand {
            createAgentTab(session.agent, cwd: session.cwd, command: command)
        }
    }

    /// A new tab continuing the agent's latest conversation in the folder new tabs open in.
    func continueLastConversation(_ agent: AgentCLI) {
        guard let command = agent.continueCommand else { return }
        createAgentTab(agent, command: command)
    }
}
