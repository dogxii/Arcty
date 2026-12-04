import Foundation

public struct GitWorktreeInfo: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public let branch: String
    public let headCommit: String
    public let isMain: Bool
}

/// Discovers, creates, and cleans up Git Worktrees so developers can run
/// claude / agy / opencode / codex side-by-side on isolated branches without conflicts.
public enum GitWorktreeService {
    public static func repoRoot(for directory: String) -> String? {
        runGit(["rev-parse", "--show-toplevel"], cwd: directory)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func listWorktrees(for directory: String) -> [GitWorktreeInfo] {
        guard let output = runGit(["worktree", "list", "--porcelain"], cwd: directory) else {
            return []
        }

        var worktrees: [GitWorktreeInfo] = []
        var currentPath: String?
        var currentHead = ""
        var currentBranch = "detached"

        func flush() {
            if let path = currentPath {
                worktrees.append(GitWorktreeInfo(
                    path: path,
                    branch: currentBranch,
                    headCommit: String(currentHead.prefix(7)),
                    isMain: worktrees.isEmpty
                ))
            }
            currentPath = nil
            currentHead = ""
            currentBranch = "detached"
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("worktree ") {
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                currentHead = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch refs/heads/") {
                currentBranch = String(line.dropFirst("branch refs/heads/".count))
            }
        }
        flush()
        return worktrees
    }

    public static func defaultWorktreePath(repoRoot: String, branchName: String) -> String {
        let rootURL = URL(fileURLWithPath: repoRoot)
        let parentURL = rootURL.deletingLastPathComponent()
        let repoName = rootURL.lastPathComponent
        let sanitized = branchName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        return parentURL.appendingPathComponent("\(repoName)-wt-\(sanitized)").path
    }

    public static func createWorktree(
        repoDirectory: String,
        branchName: String,
        destinationPath: String? = nil
    ) -> Result<String, Error> {
        let trimmedBranch = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBranch.isEmpty else {
            return .failure(NSError(domain: "Arcty.GitWorktree", code: -1, userInfo: [NSLocalizedDescriptionKey: "Branch name cannot be empty"]))
        }

        let root = repoRoot(for: repoDirectory) ?? repoDirectory
        let targetPath = destinationPath ?? defaultWorktreePath(repoRoot: root, branchName: trimmedBranch)

        // Reuse existing local branch if present; otherwise create a new branch
        let branchExists = runGit(["show-ref", "--verify", "--quiet", "refs/heads/\(trimmedBranch)"], cwd: root) != nil
        let args = branchExists
            ? ["worktree", "add", targetPath, trimmedBranch]
            : ["worktree", "add", "-b", trimmedBranch, targetPath]

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: root)

        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return .success(targetPath)
            }
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "git worktree add failed"
            return .failure(NSError(domain: "Arcty.GitWorktree", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg]))
        } catch {
            return .failure(error)
        }
    }

    public static func removeWorktree(
        repoDirectory: String,
        worktreePath: String,
        force: Bool = false
    ) -> Result<Void, Error> {
        let root = repoRoot(for: repoDirectory) ?? repoDirectory
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(worktreePath)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: root)

        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return .success(())
            }
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "git worktree remove failed"
            return .failure(NSError(domain: "Arcty.GitWorktree", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg]))
        } catch {
            return .failure(error)
        }
    }

    /// A plain-language cause for common `git worktree` failures (nil: show git's own words).
    public static func friendlyReason(for error: Error) -> String? {
        let raw = (error as NSError).localizedDescription.lowercased()
        if raw.contains("contains modified or untracked files") { return "It has uncommitted changes. Commit or stash them first." }
        if raw.contains("is not a valid branch name") || raw.contains("invalid reference") { return "That isn't a valid branch name." }
        if raw.contains("already checked out") || raw.contains("is already used by worktree") { return "That branch is already open in another worktree." }
        if raw.contains("already exists") { return "A folder with that name already exists next to the repository." }
        if raw.contains("is not a working tree") { return "It isn't a worktree of this repository anymore." }
        return nil
    }

    public static func branchExists(_ branch: String, repoRoot: String) -> Bool {
        runGit(["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], cwd: repoRoot) != nil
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
