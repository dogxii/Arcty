import Foundation
import SQLite3

/// Reads what an agent CLI's own session store knows about the conversation running in a pane:
/// its title (shown as the pane's topic) and, for Antigravity, whether it is still working.
///
/// - Antigravity (`agy`) keeps a static "agy" terminal title, but records every conversation in
///   `~/.gemini/antigravity-cli/conversation_summaries.db` with its workspace, title and run state.
/// - opencode sets the terminal title to the session title itself; its `opencode.db` is only a
///   fallback for when the title hasn't arrived (e.g. the pane was asleep).
///
/// Read-only, one indexed query per agent pane per poll (well under a millisecond), and only
/// while such a pane exists.
enum AgentSessionIndex {
    struct Info: Sendable, Equatable {
        var title: String?
        var busy: Bool?
    }

    static func info(agent: AgentCLI, pid: pid_t? = nil, cwd: String, since: Date?) -> Info? {
        switch agent {
        case .agy: return antigravity(pid: pid, cwd: cwd, since: since)
        case .opencode: return opencode(cwd: cwd, since: since)
        default: return nil
        }
    }

    // MARK: Antigravity

    private static let agyDB = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db").path

    /// Exact conversation IDs held open by an `agy` process via its presence lock file
    /// (`~/.gemini/antigravity-cli/presence/<uuid>.lock`, or `conversations/<uuid>.db`).
    /// Returns `nil` only if the process's fd table couldn't be inspected; an empty array means
    /// this `agy` instance has no active conversation yet.
    static func antigravityConversationIDs(pid: pid_t) -> [String]? {
        guard let paths = ProcessInspector.openFilePaths(of: pid) else { return nil }
        var fromPresence: [String] = []
        var fromDB: [String] = []
        for path in paths {
            if let range = path.range(of: "/antigravity-cli/presence/"), path.hasSuffix(".lock") {
                let id = String(path[range.upperBound...].dropLast(5))
                if UUID(uuidString: id) != nil, !fromPresence.contains(id) { fromPresence.append(id) }
            } else if let range = path.range(of: "/antigravity-cli/conversations/"), path.hasSuffix(".db") {
                let id = String(path[range.upperBound...].dropLast(3))
                if UUID(uuidString: id) != nil, !fromDB.contains(id) { fromDB.append(id) }
            }
        }
        return fromPresence.isEmpty ? fromDB : fromPresence
    }

    private static func antigravity(pid: pid_t?, cwd: String, since: Date?) -> Info? {
        // Match this exact agy process's own conversation when its open fds are readable, so
        // multiple agy panes in the same workspace never mirror each other's running state or title.
        if let pid, let ids = antigravityConversationIDs(pid: pid) {
            guard !ids.isEmpty else { return Info(title: nil, busy: false) }
            let placeholders = (1...ids.count).map { "?\($0)" }.joined(separator: ", ")
            let sql = """
                SELECT title, not_fully_idle, status FROM conversation_summaries
                WHERE conversation_id IN (\(placeholders)) AND nesting_depth = 0
                ORDER BY last_modified_time DESC LIMIT 1
                """
            return query(agyDB, sql, ids) { stmt in
                antigravityRow(stmt)
            }
        }

        // Fallback when the process's open files can't be read: newest conversation in this cwd.
        let raw = "%\"file://\(cwd)\"%"
        let encoded = "%\"file://\(cwd.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cwd)\"%"
        var sql = """
            SELECT title, not_fully_idle, status FROM conversation_summaries
            WHERE (workspace_uris LIKE ?1 OR workspace_uris LIKE ?2) AND nesting_depth = 0
            """
        var args = [raw, encoded]
        if let since {
            // last_modified_time is "YYYY-MM-DD HH:MM:SS.ffffff+00:00" (UTC); text order = time order.
            sql += " AND last_modified_time >= ?3"
            args.append(utcStamp(since))
        }
        sql += " ORDER BY last_modified_time DESC LIMIT 1"
        return query(agyDB, sql, args) { stmt in
            antigravityRow(stmt)
        }
    }

    private static func antigravityRow(_ stmt: OpaquePointer) -> Info {
        let title = text(stmt, 0)
        let notIdle = sqlite3_column_int(stmt, 1) != 0
        let status = text(stmt, 2) ?? ""
        let running = notIdle || (!status.isEmpty && status != "CASCADE_RUN_STATUS_IDLE")
        return Info(title: title.flatMap { $0.isEmpty ? nil : $0 }, busy: running)
    }

    // MARK: opencode

    private static let opencodeDB = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/opencode/opencode.db").path

    private static func opencode(cwd: String, since: Date?) -> Info? {
        var sql = "SELECT title FROM session WHERE directory = ?1 AND parent_id IS NULL"
        var args = [cwd]
        if let since {
            sql += " AND time_updated >= ?2"
            args.append(String(Int64(since.timeIntervalSince1970 * 1000)))
        }
        sql += " ORDER BY time_updated DESC LIMIT 1"
        return query(opencodeDB, sql, args) { stmt in
            let title = text(stmt, 0)
            // Untitled sessions are named "New session - <date>" until the first reply.
            guard let title, !title.isEmpty, !title.lowercased().hasPrefix("new session") else { return Info(title: nil) }
            return Info(title: title)
        }
    }

    // MARK: SQLite

    private static func query(_ path: String, _ sql: String, _ args: [String], row: (OpaquePointer) -> Info?) -> Info? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 50)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, transient)
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return Info(title: nil) }
        return row(stmt)
    }

    private static func text(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        sqlite3_column_text(stmt, col).map { String(cString: $0) }
    }

    private static func utcStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}
