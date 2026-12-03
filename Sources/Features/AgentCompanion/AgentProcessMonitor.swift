import AppKit
import Foundation
import UserNotifications

/// Polls every pane (not just the visible tab) for:
/// - which agent CLI (claude / agy / opencode / codex) runs inside its zmx session's process tree,
/// - whether that agent is waiting for the user (approval prompts),
/// - the git branch of its cwd,
/// - TCP ports its processes listen on (dev servers).
///
/// One `zmx list`, one `ps` and one `lsof` per tick cover all panes; the screen of a session is only
/// read for panes that actually run an agent. When a pane the user isn't looking at starts waiting,
/// a desktop notification is posted; clicking it jumps to that tab.
@MainActor
public final class AgentProcessMonitor {
    public static let shared = AgentProcessMonitor()

    private var timer: Timer?
    private var isTicking = false
    private let interval: TimeInterval = 2.5

    private init() {}

    public func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        tick()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    private struct PaneProbe: Sendable {
        let paneID: String
        let cwd: String
        let sessionName: String
    }

    private struct PaneReport: Sendable {
        let paneID: String
        let branch: String?
        let agent: AgentCLI
        let state: AgentState
        let ports: [Int]
        let runningCommand: String?
    }

    private func tick() {
        guard !isTicking else { return }
        let store = WorkspaceStore.shared
        let probes = store.state.panes.values.map {
            PaneProbe(paneID: $0.id, cwd: $0.cwd, sessionName: $0.zmxSessionName)
        }
        guard !probes.isEmpty else { return }
        isTicking = true

        DispatchQueue.global(qos: .utility).async {
            let reports = Self.collectReports(for: probes)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.apply(reports)
                    self.isTicking = false
                }
            }
        }
    }

    private func apply(_ reports: [PaneReport]) {
        let store = WorkspaceStore.shared
        let visiblePaneIDs = Set(store.activeTab?.rootNode.allTerminalPaneIDs ?? [])
        var changed = false

        for report in reports {
            guard var pane = store.state.panes[report.paneID] else { continue }
            let becameWaiting = report.state == .waitingForInput && pane.agentState != .waitingForInput
            guard pane.gitBranch != report.branch
                || pane.agentCLI != report.agent
                || pane.agentState != report.state
                || pane.listeningPorts != report.ports
                || pane.runningCommand != report.runningCommand else { continue }

            pane.gitBranch = report.branch
            pane.agentCLI = report.agent
            pane.agentState = report.state
            pane.listeningPorts = report.ports
            pane.runningCommand = report.runningCommand
            store.state.panes[report.paneID] = pane
            changed = true

            if becameWaiting && (!NSApp.isActive || !visiblePaneIDs.contains(pane.id)) {
                Self.notifyWaiting(pane: pane)
            }
        }
        if changed {
            store.save()
        }
    }

    // MARK: - Notifications

    public nonisolated static let paneIDUserInfoKey = "arcty.paneID"

    private static func notifyWaiting(pane: PaneMetadata) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(pane.agentCLI.rawValue) is waiting for you"
        content.body = "In \(WorkspaceStore.folderLabel(for: pane.cwd)) — click to jump to the tab."
        content.sound = .default
        content.userInfo = [paneIDUserInfoKey: pane.id]
        let request = UNNotificationRequest(identifier: "waiting-\(pane.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Background probing

    private nonisolated static func collectReports(for probes: [PaneProbe]) -> [PaneReport] {
        let sessionPIDs = fetchZmxSessionPIDs()
        let processes = fetchProcessTable()
        let portsByPID = fetchListeningPorts()

        var childrenByParent: [Int32: [ProcEntry]] = [:]
        for entry in processes {
            childrenByParent[entry.ppid, default: []].append(entry)
        }

        var branchCache: [String: String?] = [:]
        return probes.map { probe in
            let branch: String?
            if let cached = branchCache[probe.cwd] {
                branch = cached
            } else {
                branch = GitHead.branch(forDirectory: probe.cwd)
                branchCache[probe.cwd] = branch
            }

            guard let rootPID = sessionPIDs[probe.sessionName] else {
                return PaneReport(paneID: probe.paneID, branch: branch, agent: .none, state: .idle, ports: [], runningCommand: nil)
            }

            let descendants = collectDescendants(of: rootPID, childrenByParent: childrenByParent)
            let agent = detectAgent(in: descendants)
            let state: AgentState
            if agent == .none {
                state = .idle
            } else {
                state = isWaitingForInput(sessionName: probe.sessionName) ? .waitingForInput : .running
            }

            var ports = Set(portsByPID[rootPID] ?? [])
            for entry in descendants {
                ports.formUnion(portsByPID[entry.pid] ?? [])
            }
            let foreground = (childrenByParent[rootPID] ?? [])
                .lazy
                .compactMap { commandDisplayName($0.command) }
                .first
            return PaneReport(
                paneID: probe.paneID,
                branch: branch,
                agent: agent,
                state: state,
                ports: ports.sorted(),
                runningCommand: foreground
            )
        }
    }

    /// Long-lived helpers that shells / prompts spawn on their own; they are not "jobs" the user started.
    private nonisolated static let backgroundHelpers: Set<String> = [
        "gitstatusd", "gitstatusd-darwin-arm64", "zsh", "bash", "fish", "sh", "-zsh", "-bash", "-fish", "sleep"
    ]

    private nonisolated static let interpreters: Set<String> = ["node", "python", "python3", "ruby", "bun", "deno", "perl"]

    /// "node /opt/homebrew/bin/claude --foo" → "claude"; "/usr/bin/vim x" → "vim".
    private nonisolated static func commandDisplayName(_ command: String) -> String? {
        let tokens = command.split(separator: " ", maxSplits: 2)
        guard let first = tokens.first else { return nil }
        var name = (String(first) as NSString).lastPathComponent
        if interpreters.contains(name), tokens.count > 1, !tokens[1].hasPrefix("-") {
            name = (String(tokens[1]) as NSString).lastPathComponent
        }
        if backgroundHelpers.contains(name) || name.hasPrefix("gitstatusd") { return nil }
        return name
    }

    private struct ProcEntry: Sendable {
        let pid: Int32
        let ppid: Int32
        let command: String
    }

    private nonisolated static func collectDescendants(
        of rootPID: Int32,
        childrenByParent: [Int32: [ProcEntry]]
    ) -> [ProcEntry] {
        var result: [ProcEntry] = []
        var queue: [Int32] = [rootPID]
        var visited: Set<Int32> = [rootPID]
        while let current = queue.popLast() {
            for child in childrenByParent[current] ?? [] where visited.insert(child.pid).inserted {
                result.append(child)
                queue.append(child.pid)
            }
        }
        return result
    }

    private nonisolated static func detectAgent(in processes: [ProcEntry]) -> AgentCLI {
        for entry in processes {
            // `args` of node-based CLIs look like "node /opt/homebrew/bin/claude …"; match the
            // executable or script basename rather than any substring of the whole command line.
            let tokens = entry.command.split(separator: " ", maxSplits: 2).prefix(2)
            for token in tokens {
                switch (token as NSString).lastPathComponent {
                case "claude": return .claude
                case "agy", "antigravity": return .agy
                case "opencode": return .opencode
                case "codex": return .codex
                default: continue
                }
            }
        }
        return .none
    }

    private nonisolated static func isWaitingForInput(sessionName: String) -> Bool {
        guard let screen = ZmxSessionManager.shared.captureScreen(sessionName: sessionName),
              !screen.isEmpty else {
            return false
        }
        let tail = screen.suffix(1200).lowercased()
        let waitingSignals = [
            "do you want to proceed",
            "do you want to make this edit",
            "do you want to create",
            "allow once",
            "allow always",
            "press enter to confirm",
            "yes, allow",
            "approve this",
            "waiting for approval"
        ]
        return waitingSignals.contains(where: { tail.contains($0) })
    }

    private nonisolated static func fetchZmxSessionPIDs() -> [String: Int32] {
        guard let zmx = ZmxSessionManager.shared.executablePath,
              let text = run(zmx, ["list"]) else { return [:] }
        var map: [String: Int32] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            var name: String?
            var pid: Int32?
            for field in line.split(whereSeparator: \.isWhitespace) {
                if field.hasPrefix("name=") {
                    name = String(field.dropFirst(5))
                } else if field.hasPrefix("pid=") {
                    pid = Int32(field.dropFirst(4))
                }
            }
            if let name, let pid {
                map[name] = pid
            }
        }
        return map
    }

    private nonisolated static func fetchProcessTable() -> [ProcEntry] {
        guard let text = run("/bin/ps", ["-axo", "pid=,ppid=,args="]) else { return [] }
        var entries: [ProcEntry] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            entries.append(ProcEntry(pid: pid, ppid: ppid, command: String(parts[2]).lowercased()))
        }
        return entries
    }

    private nonisolated static func fetchListeningPorts() -> [Int32: [Int]] {
        var map: [Int32: [Int]] = [:]
        for info in PortSniffer.listLocalDevPorts() {
            map[info.pid, default: []].append(info.port)
        }
        return map
    }

    private nonisolated static func run(_ executable: String, _ arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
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

/// Reads the current branch straight from `.git/HEAD` (worktree-aware) without spawning git.
enum GitHead {
    static func branch(forDirectory directory: String) -> String? {
        let fm = FileManager.default
        var dir = (directory as NSString).standardizingPath
        // Walk up to the filesystem root, bounded in case of odd paths.
        for _ in 0..<64 {
            let dotGit = (dir as NSString).appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                return readBranch(dotGit: dotGit, isDirectory: isDir.boolValue, workTree: dir)
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == dir { return nil }
            dir = parent
        }
        return nil
    }

    private static func readBranch(dotGit: String, isDirectory: Bool, workTree: String) -> String? {
        let gitDir: String
        if isDirectory {
            gitDir = dotGit
        } else {
            // Linked worktree / submodule: ".git" is a file containing "gitdir: <path>".
            guard let pointer = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let line = pointer.split(whereSeparator: \.isNewline).first,
                  line.hasPrefix("gitdir:") else { return nil }
            let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = path.hasPrefix("/") ? path : (workTree as NSString).appendingPathComponent(path)
        }
        guard let head = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent("HEAD"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if head.hasPrefix("ref: refs/heads/") {
            return String(head.dropFirst("ref: refs/heads/".count))
        }
        return String(head.prefix(7)) // detached HEAD
    }
}
