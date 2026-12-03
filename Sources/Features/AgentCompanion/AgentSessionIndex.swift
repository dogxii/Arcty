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

    static func info(agent: AgentCLI, cwd: String, since: Date?) -> Info? {
        switch agent {
        case .agy: return antigravity(cwd: cwd, since: since)
        case .opencode: return opencode(cwd: cwd, since: since)
        default: return nil
        }
    }

    // MARK: Antigravity

    private static let agyDB = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db").path

    private static func antigravity(cwd: String, since: Date?) -> Info? {
        // workspace_uris is a JSON array of file:// URIs.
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
            let title = text(stmt, 0)
            let notIdle = sqlite3_column_int(stmt, 1) != 0
            let status = text(stmt, 2) ?? ""
            let running = notIdle || (!status.isEmpty && status != "CASCADE_RUN_STATUS_IDLE")
            return Info(title: title.flatMap { $0.isEmpty ? nil : $0 }, busy: running)
        }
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
