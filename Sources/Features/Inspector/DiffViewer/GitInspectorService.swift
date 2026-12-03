import Foundation

public struct DiffFileSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let path: String
    public let status: String // M, A, D, ??
    public let additions: Int
    public let deletions: Int
}

public struct DiffLine: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable {
        case header
        case context
        case addition
        case deletion
    }

    public let id: Int
    public let kind: Kind
    public let oldLine: Int?
    public let newLine: Int?
    public let text: String
}

/// Zero-dependency lightweight Git Diff & Worktree reader powered by native git CLI.
public enum GitInspectorService {
    public struct RepoSnapshot: Equatable, Sendable {
        public let repoRoot: String
        public let branch: String
        public let totalAdditions: Int
        public let totalDeletions: Int
        public let files: [DiffFileSummary]
    }

    /// Beyond this many changed files the list is truncated (e.g. an un-ignored build folder).
    static let maxListedFiles = 500

    public static func loadRepoSnapshot(at directory: String) -> RepoSnapshot? {
        guard let root = runGit(["rev-parse", "--show-toplevel"], cwd: directory)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !root.isEmpty else {
            return nil
        }

        let branch = runGit(["symbolic-ref", "--short", "HEAD"], cwd: root)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? runGit(["rev-parse", "--short", "HEAD"], cwd: root)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "HEAD"

        // -z: paths are NUL-terminated and never quoted, so spaces / unicode / renames parse reliably.
        let statusOut = runGit(["status", "--porcelain=v1", "-z", "--untracked-files=all"], cwd: root) ?? ""
        // Diff against HEAD; unborn repos (no commit yet) fall back to the index.
        let numstatOut = runGit(["diff", "--numstat", "-z", "-M", "HEAD"], cwd: root)
            ?? runGit(["diff", "--cached", "--numstat", "-z", "-M"], cwd: root)
            ?? ""

        let statsMap = parseNumstat(numstatOut)

        var files: [DiffFileSummary] = []
        var totalAdd = 0
        var totalDel = 0
        var fields = statusOut.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let field = fields.next() {
            let entry = String(field)
            guard entry.count >= 4 else { continue }
            let code = String(entry.prefix(2))
            let path = String(entry.dropFirst(3))
            // Renames / copies are followed by a second field holding the original path.
            if code.contains("R") || code.contains("C") { _ = fields.next() }

            var (add, del) = statsMap[path] ?? (0, 0)
            if code == "??" { add = untrackedLineCount(root: root, path: path) }
            totalAdd += add
            totalDel += del
            if files.count < maxListedFiles {
                // XY codes: show the index side if set, else the worktree side ("MM" → M, " D" → D).
                let status = code == "??" ? "??" : String(code.trimmingCharacters(in: .whitespaces).prefix(1))
                files.append(DiffFileSummary(
                    id: path,
                    path: path,
                    status: status.isEmpty ? "M" : status,
                    additions: add,
                    deletions: del
                ))
            }
        }

        return RepoSnapshot(
            repoRoot: root,
            branch: branch,
            totalAdditions: totalAdd,
            totalDeletions: totalDel,
            files: files
        )
    }

    /// `git diff --numstat -z`: "add\tdel\tpath\0", or "add\tdel\t\0old\0new\0" for renames.
    /// Binary files report "-" and count as 0.
    private static func parseNumstat(_ output: String) -> [String: (Int, Int)] {
        var map: [String: (Int, Int)] = [:]
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).makeIterator()
        while let field = fields.next() {
            let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let add = Int(parts[0]) ?? 0
            let del = Int(parts[1]) ?? 0
            var path = String(parts[2])
            if path.isEmpty {
                _ = fields.next()
                path = fields.next().map(String.init) ?? ""
            }
            if !path.isEmpty { map[path] = (add, del) }
        }
        return map
    }

    /// Untracked files don't appear in `git diff`; count their lines so the list shows "+N".
    private static func untrackedLineCount(root: String, path: String) -> Int {
        let url = URL(fileURLWithPath: root).appendingPathComponent(path)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 1_000_000,
              let data = try? Data(contentsOf: url), !data.contains(0) else { return 0 }
        let newlines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return data.last == 0x0A || data.isEmpty ? newlines : newlines + 1
    }

    public static func loadFileDiffLines(repoRoot: String, relativePath: String) -> [DiffLine] {
        let raw = runGit(["diff", "-U3", "HEAD", "--", relativePath], cwd: repoRoot)
            ?? runGit(["diff", "-U3", "--cached", "--", relativePath], cwd: repoRoot)
            ?? ""
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Untracked file: show its content as additions.
            let fullURL = URL(fileURLWithPath: repoRoot).appendingPathComponent(relativePath)
            guard let data = try? Data(contentsOf: fullURL), !data.contains(0),
                  let text = String(data: data, encoding: .utf8) else { return [] }
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.last?.isEmpty == true { lines.removeLast() }
            return lines.prefix(2000).enumerated().map { idx, content in
                DiffLine(id: idx, kind: .addition, oldLine: nil, newLine: idx + 1, text: String(content))
            }
        }

        var result: [DiffLine] = []
        var oldNum = 0
        var newNum = 0
        var inHunk = false
        let hunkRegex = try? NSRegularExpression(pattern: #"^@@ -(\d+)(?:,\d+)? \+(\d+)"#)

        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(rawLine)
            if s.hasPrefix("@@") {
                let ns = s as NSString
                if let m = hunkRegex?.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                    oldNum = Int(ns.substring(with: m.range(at: 1))) ?? 0
                    newNum = Int(ns.substring(with: m.range(at: 2))) ?? 0
                }
                inHunk = true
                result.append(DiffLine(id: result.count, kind: .header, oldLine: nil, newLine: nil, text: s))
                continue
            }
            // File headers (diff --git, index, ---, +++, mode lines) precede the first hunk.
            guard inHunk else { continue }
            if s.hasPrefix("diff --git") {
                inHunk = false
            } else if s.hasPrefix("+") {
                result.append(DiffLine(id: result.count, kind: .addition, oldLine: nil, newLine: newNum, text: String(s.dropFirst())))
                newNum += 1
            } else if s.hasPrefix("-") {
                result.append(DiffLine(id: result.count, kind: .deletion, oldLine: oldNum, newLine: nil, text: String(s.dropFirst())))
                oldNum += 1
            } else if s.hasPrefix(" ") {
                result.append(DiffLine(id: result.count, kind: .context, oldLine: oldNum, newLine: newNum, text: String(s.dropFirst())))
                oldNum += 1
                newNum += 1
            }
            // "\ No newline at end of file" and the trailing empty split are skipped.
        }
        return result
    }

    private static func runGit(_ args: [String], cwd: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
