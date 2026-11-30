import Foundation

/// Lightweight zero-bloat monitor for claude / agy / opencode CLI detection & Git branch polling.
/// Uses real process-tree inspection (`ps`) via zmx session PID — ZERO false positives from shell text!
@MainActor
public final class AgentProcessMonitor {
    public static let shared = AgentProcessMonitor()

    private var timer: Timer?

    private init() {}

    public func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let store = WorkspaceStore.shared
        guard let activeTab = store.activeTab else { return }
        let paneIDs = activeTab.rootNode.allTerminalPaneIDs
        let snapshots: [(String, String, String)] = paneIDs.compactMap { id in
            guard let pane = store.state.panes[id] else { return nil }
            return (id, pane.cwd, pane.zmxSessionName)
        }

        DispatchQueue.global(qos: .utility).async {
            let zmxPids = Self.fetchZmxSessionPIDs()
            let procTable = Self.fetchProcessTree()

            var updates: [(String, String?, AgentCLI, AgentState)] = []
            for (paneID, cwd, sessionName) in snapshots {
                let branch = GitInspectorService.loadRepoSnapshot(at: cwd)?.branch
                let cli = Self.detectAgentFromProcessTree(
                    sessionName: sessionName,
                    zmxPids: zmxPids,
                    procTable: procTable
                )
                let state: AgentState
                if cli != .none {
                    state = Self.detectWaitingPrompt(sessionName: sessionName) ? .waitingForInput : .running
                } else {
                    state = .idle
                }
                updates.append((paneID, branch, cli, state))
            }

            DispatchQueue.main.async {
                var changed = false
                for (paneID, branch, cli, state) in updates {
                    guard var pane = store.state.panes[paneID] else { continue }
                    if pane.gitBranch != branch || pane.agentCLI != cli || pane.agentState != state {
                        pane.gitBranch = branch
                        pane.agentCLI = cli
                        pane.agentState = state
                        store.state.panes[paneID] = pane
                        changed = true
                    }
                }
                if changed {
                    store.save()
                }
            }
        }
    }

    /// Parses `zmx list` to map sessionName -> daemon shell PID.
    private nonisolated static func fetchZmxSessionPIDs() -> [String: Int32] {
        guard let zmx = ZmxSessionManager.shared.executablePath else { return [:] }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zmx)
        proc.arguments = ["list"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return [:] }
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
        } catch {
            return [:]
        }
    }

    private struct ProcEntry {
        let pid: Int32
        let ppid: Int32
        let command: String
    }

    private nonisolated static func fetchProcessTree() -> [ProcEntry] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,ppid=,args="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return [] }
            var entries: [ProcEntry] = []
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
                guard parts.count == 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
                entries.append(ProcEntry(pid: pid, ppid: ppid, command: String(parts[2]).lowercased()))
            }
            return entries
        } catch {
            return []
        }
    }

    private nonisolated static func detectAgentFromProcessTree(
        sessionName: String,
        zmxPids: [String: Int32],
        procTable: [ProcEntry]
    ) -> AgentCLI {
        guard let rootPid = zmxPids[sessionName] else { return .none }

        // BFS descendants of the zmx session's shell PID
        var queue: [Int32] = [rootPid]
        var visited: Set<Int32> = [rootPid]
        var descendantCmds: [String] = []

        while !queue.isEmpty {
            let current = queue.removeFirst()
            for entry in procTable where entry.ppid == current && !visited.contains(entry.pid) {
                visited.insert(entry.pid)
                queue.append(entry.pid)
                descendantCmds.append(entry.command)
            }
        }

        for cmd in descendantCmds {
            if cmd.contains("/claude") || cmd.hasPrefix("claude ") || cmd == "claude" {
                return .claude
            }
            if cmd.contains("/agy") || cmd.hasPrefix("agy ") || cmd == "agy" || cmd.contains("antigravity") {
                return .agy
            }
            if cmd.contains("/opencode") || cmd.hasPrefix("opencode ") || cmd == "opencode" {
                return .opencode
            }
            if cmd.contains("/codex") || cmd.hasPrefix("codex ") || cmd == "codex" {
                return .codex
            }
        }
        return .none
    }

    private nonisolated static func detectWaitingPrompt(sessionName: String) -> Bool {
        guard let screen = ZmxSessionManager.shared.captureScreen(sessionName: sessionName),
              !screen.isEmpty else {
            return false
        }
        let tail = screen.suffix(1000).lowercased()
        let waitingSignals = [
            "do you want to proceed",
            "allow once",
            "allow always",
            "press enter to confirm",
            "yes, allow"
        ]
        return waitingSignals.contains(where: { tail.contains($0) })
    }
}
