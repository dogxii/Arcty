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
    public struct RepoSnapshot: Sendable {
        public let repoRoot: String
        public let branch: String
        public let totalAdditions: Int
        public let totalDeletions: Int
        public let files: [DiffFileSummary]
    }

    public static func loadRepoSnapshot(at directory: String) -> RepoSnapshot? {
        guard let root = runGit(["rev-parse", "--show-toplevel"], cwd: directory)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !root.isEmpty else {
            return nil
        }

        let branch = runGit(["symbolic-ref", "--short", "HEAD"], cwd: root)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? runGit(["rev-parse", "--abbrev-ref", "HEAD"], cwd: root)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "HEAD"

        let statusOut = runGit(["status", "--porcelain=v1"], cwd: root) ?? ""
        // Handle both normal repos (diff against HEAD) and unborn repos with staged files (--cached)
        let numstatOut = runGit(["diff", "--numstat", "HEAD"], cwd: root)
            ?? runGit(["diff", "--cached", "--numstat"], cwd: root)
            ?? ""

        var statsMap: [String: (Int, Int)] = [:]
        var totalAdd = 0
        var totalDel = 0

        for line in numstatOut.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3 else { continue }
            let add = Int(parts[0]) ?? 0
            let del = Int(parts[1]) ?? 0
            let path = String(parts[2])
            statsMap[path] = (add, del)
            totalAdd += add
            totalDel += del
        }

        var files: [DiffFileSummary] = []
        for rawLine in statusOut.split(whereSeparator: \.isNewline) {
            let str = String(rawLine)
            guard str.count >= 4 else { continue }
            let code = String(str.prefix(2)).trimmingCharacters(in: .whitespaces)
            let path = String(str.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            let (add, del) = statsMap[path] ?? (0, 0)
            files.append(DiffFileSummary(
                id: path,
                path: path,
                status: code.isEmpty ? "M" : code,
                additions: add,
                deletions: del
            ))
        }

        return RepoSnapshot(
            repoRoot: root,
            branch: branch,
            totalAdditions: totalAdd,
            totalDeletions: totalDel,
            files: files
        )
    }

    public static func loadFileDiffLines(repoRoot: String, relativePath: String) -> [DiffLine] {
        let raw = runGit(["diff", "-U3", "HEAD", "--", relativePath], cwd: repoRoot) ?? ""
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Possibly untracked new file — show preview lines as additions
            let fullURL = URL(fileURLWithPath: repoRoot).appendingPathComponent(relativePath)
            guard let text = try? String(contentsOf: fullURL, encoding: .utf8) else { return [] }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(400)
            return lines.enumerated().map { idx, content in
                DiffLine(id: idx, kind: .addition, oldLine: nil, newLine: idx + 1, text: String(content))
            }
        }

        var result: [DiffLine] = []
        var oldNum = 0
        var newNum = 0
        var idx = 0

        for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(rawLine)
            if s.hasPrefix("diff --git") || s.hasPrefix("index ") || s.hasPrefix("--- ") || s.hasPrefix("+++ ") {
                continue
            }
            if s.hasPrefix("@@") {
                // Parse @@ -oldStart,count +newStart,count @@
                if let range = s.range(of: #"-(\d+)(?:,\d+)? \+(\d+)"#, options: .regularExpression) {
                    let match = String(s[range])
                    let nums = match.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
                    if nums.count >= 2 {
                        oldNum = nums[0]
                        newNum = nums[1]
                    }
                }
                result.append(DiffLine(id: idx, kind: .header, oldLine: nil, newLine: nil, text: s))
            } else if s.hasPrefix("+") {
                result.append(DiffLine(id: idx, kind: .addition, oldLine: nil, newLine: newNum, text: String(s.dropFirst())))
                newNum += 1
            } else if s.hasPrefix("-") {
                result.append(DiffLine(id: idx, kind: .deletion, oldLine: oldNum, newLine: nil, text: String(s.dropFirst())))
                oldNum += 1
            } else {
                let text = s.hasPrefix(" ") ? String(s.dropFirst()) : s
                result.append(DiffLine(id: idx, kind: .context, oldLine: oldNum, newLine: newNum, text: text))
                oldNum += 1
                newNum += 1
            }
            idx += 1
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
