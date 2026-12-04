import AppKit
import Foundation
import UserNotifications

/// Tracks what every pane is doing — which agent CLI runs in it, whether that agent is working,
/// waiting for the user or done — plus git branch, foreground job and listening ports.
///
/// Signals, from fastest to slowest:
/// - Terminal title marks (Claude Code: ◐/◑ while working, ✳ at rest) and OSC 9;4 progress,
///   delivered instantly by Ghostty for panes whose surface is alive.
/// - A poll every 2 s: the process tree of each zmx session (libproc, in-process, sub-millisecond)
///   and, for agent panes not known to be busy, the visible screen (approval prompts,
///   "esc to interrupt").
///
/// State changes the user can't see (other tab, app in background) raise `needsAttention` and a
/// desktop notification that jumps to the pane when clicked.
@MainActor
public final class AgentProcessMonitor {
    public static let shared = AgentProcessMonitor()

    private var timer: Timer?
    private var isTicking = false
    private let interval: TimeInterval = 2.0

    /// zmx session name → pid of its shell. Session pids never change, so `zmx list` only runs
    /// when a session is new or its cached pid died.
    private var sessionPIDs: [String: pid_t] = [:]
    private var screenSignals: [String: ScreenSignals] = [:]
    private var workingSince: [String: Date] = [:]
    /// The last raw terminal title per pane (with its status mark), for the activity log.
    private var rawTitles: [String: String] = [:]
    /// Panes whose agent just posted its own desktop notification (OSC 9/777): skip ours for a bit.
    private var agentNotifiedAt: [String: Date] = [:]

    private init() {}

    public func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5 // let macOS coalesce wakeups
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Live signals from Ghostty

    /// OSC 0/2 title change. Claude animates its mark about once a second while working; parsing
    /// drops the animation frame so only real changes (topic, busy ↔ idle) reach the store.
    public func titleChanged(paneID: String, raw: String) {
        rawTitles[paneID] = raw
        let (text, busy) = TerminalTitle.parse(raw)
        WorkspaceStore.shared.updateRuntime(paneID: paneID) { pane in
            if !text.isEmpty { pane.title = text }
            pane.titleBusy = busy
            if busy != nil {
                pane.agentTitle = text
            } else if pane.agentCLI != .none, pane.agentCLI != .claude, !TerminalTitle.isGeneric(text) {
                // Other agents title the terminal with the session name (opencode) — a topic.
                pane.agentTitle = text
                pane.sessionTitle = nil
            }
        }
        if busy == true {
            screenSignals[paneID] = ScreenSignals(waiting: false, busy: true)
        }
        reevaluate(paneID)
    }

    /// OSC 9;4 progress report: `active` is false when the progress bar is removed.
    public func progressChanged(paneID: String, active: Bool) {
        WorkspaceStore.shared.updateRuntime(paneID: paneID) { $0.progressBusy = active ? true : nil }
        reevaluate(paneID)
    }

    /// The surface went to sleep (or was closed): its title / progress flags are no longer live.
    public func surfaceDetached(paneID: String) {
        WorkspaceStore.shared.updateRuntime(paneID: paneID) { pane in
            pane.titleBusy = nil
            pane.progressBusy = nil
        }
    }

    /// BEL from a pane: flag it if the user can't see it.
    public func bell(paneID: String) {
        guard !isSeen(paneID) else { return }
        WorkspaceStore.shared.updateRuntime(paneID: paneID) { $0.needsAttention = true }
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// OSC 9 / 777 desktop notification posted by the program in a pane (Claude Code does this
    /// in Ghostty). Shown only when the pane is out of sight, and clicking it reveals the pane.
    public func desktopNotification(paneID: String?, title: String, body: String) {
        if let paneID {
            guard !isSeen(paneID) else { return }
            agentNotifiedAt[paneID] = Date()
            WorkspaceStore.shared.updateRuntime(paneID: paneID) { $0.needsAttention = true }
        }
        // Agents mostly use these to ask for input (permission prompts), so they follow that switch.
        guard ArctySettings.shared.notifyWhenWaiting else { return }
        Self.post(identifier: paneID.map { "pane-\($0)" } ?? UUID().uuidString, title: title, body: body, paneID: paneID,
                  agent: paneID.flatMap { WorkspaceStore.shared.state.panes[$0]?.agentCLI } ?? .none)
    }

    // MARK: - Polling

    private struct ScreenSignals: Sendable {
        var waiting: Bool
        var busy: Bool
    }

    private struct PaneProbe: Sendable {
        let paneID: String
        let cwd: String
        let sessionName: String
        let cachedPID: pid_t?
        /// The title already says the agent is working: no need to read the screen.
        let knownBusy: Bool
    }

    private struct PaneReport: Sendable {
        let paneID: String
        let sessionName: String
        let sessionPID: pid_t?
        let branch: String?
        let agent: AgentCLI
        let ports: [Int]
        let runningCommand: String?
        let screen: ScreenSignals?
        /// From the agent's own session store (Antigravity, opencode).
        var session: AgentSessionIndex.Info?
    }

    private func tick() {
        guard !isTicking else { return }
        let store = WorkspaceStore.shared
        let probes = store.state.panes.values.map {
            PaneProbe(
                paneID: $0.id,
                cwd: $0.cwd,
                sessionName: $0.zmxSessionName,
                cachedPID: sessionPIDs[$0.zmxSessionName],
                knownBusy: $0.titleBusy == true
            )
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
        var live = Set<String>()
        for report in reports {
            live.insert(report.paneID)
            sessionPIDs[report.sessionName] = report.sessionPID
            if let screen = report.screen {
                screenSignals[report.paneID] = screen
            } else if report.agent == .none {
                screenSignals[report.paneID] = nil
            }
            store.updateRuntime(paneID: report.paneID) { pane in
                pane.gitBranch = report.branch
                pane.listeningPorts = report.ports
                pane.runningCommand = report.runningCommand
                // Topic from the agent's session store, unless the terminal title already
                // carries one (Claude's marked title, opencode's session title).
                if let title = report.session?.title, pane.titleBusy == nil,
                   pane.agentTitle == nil || pane.agentTitle == pane.sessionTitle {
                    pane.agentTitle = title
                    pane.sessionTitle = title
                }
                if pane.agentCLI != report.agent {
                    pane.agentCLI = report.agent
                    if report.agent == .none {
                        pane.titleBusy = nil
                        pane.progressBusy = nil
                        pane.agentTitle = nil
                        pane.sessionTitle = nil
                        pane.needsAttention = false
                    }
                }
            }
            reevaluate(report.paneID)
        }
        // Forget panes that were closed.
        screenSignals = screenSignals.filter { live.contains($0.key) }
        workingSince = workingSince.filter { live.contains($0.key) }
        agentNotifiedAt = agentNotifiedAt.filter { live.contains($0.key) && Date().timeIntervalSince($0.value) < 60 }
    }

    // MARK: - State machine

    private func resolveState(_ pane: PaneMetadata) -> AgentState {
        guard pane.agentCLI != .none else { return .idle }
        let screen = screenSignals[pane.id]
        // A live title mark is authoritative; the screen is up to one poll old.
        if pane.titleBusy == true { return .running }
        if screen?.waiting == true { return .waitingForInput }
        let busy = pane.titleBusy ?? pane.progressBusy ?? screen?.busy ?? false
        return busy ? .running : .idle
    }

    private func reevaluate(_ paneID: String) {
        let store = WorkspaceStore.shared
        guard let pane = store.state.panes[paneID] else { return }
        let old = pane.agentState
        let new = resolveState(pane)
        guard new != old else { return }
        let screen = screenSignals[paneID]
        ActivityLog.record(
            "\(pane.agentCLI.rawValue) \(paneID.prefix(8)) \(old.rawValue)→\(new.rawValue)"
            + " title=\((rawTitles[paneID] ?? "").debugDescription) titleBusy=\(pane.titleBusy.map(String.init) ?? "nil")"
            + " progress=\(pane.progressBusy.map(String.init) ?? "nil")"
            + " screen=\(screen.map { "busy:\($0.busy) waiting:\($0.waiting)" } ?? "nil")"
        )

        let seen = isSeen(paneID)
        let settings = ArctySettings.shared
        var notify: (title: String, body: String)?
        let name = pane.customName ?? pane.agentCLI.displayName
        let context = pane.agentTopic ?? WorkspaceStore.folderLabel(for: pane.cwd)

        switch new {
        case .running:
            workingSince[paneID] = Date()
        case .waitingForInput:
            if !seen { notify = ("\(name) needs you", context) }
        case .idle:
            let ranFor = workingSince[paneID].map { Date().timeIntervalSince($0) } ?? 0
            // Ignore blips (e.g. a slash command); only real turns count as "finished".
            if old == .running, ranFor >= Double(settings.finishedMinimumSeconds), !seen, pane.agentCLI != .none {
                notify = ("\(name) is done", context)
            }
        }
        if new != .running { workingSince[paneID] = nil }

        store.updateRuntime(paneID: paneID) { p in
            p.agentState = new
            if new == .running {
                p.needsAttention = false
            } else if notify != nil {
                p.needsAttention = true
            }
        }

        // The badge (sidebar, dock, top bar) still marks the pane; the switch only silences the banner.
        let banner = new == .idle ? settings.notifyWhenFinished : settings.notifyWhenWaiting
        if let notify, banner, !recentlyNotifiedByAgent(paneID) {
            Self.post(identifier: "pane-\(paneID)", title: notify.title, body: notify.body, paneID: paneID, agent: pane.agentCLI)
        }
    }

    private func recentlyNotifiedByAgent(_ paneID: String) -> Bool {
        guard let at = agentNotifiedAt[paneID] else { return false }
        return Date().timeIntervalSince(at) < 15
    }

    /// The user is looking at this pane right now.
    private func isSeen(_ paneID: String) -> Bool {
        guard NSApp.isActive, let window = NSApp.keyWindow ?? NSApp.mainWindow,
              window.isVisible, !window.isMiniaturized else { return false }
        return WorkspaceStore.shared.visiblePaneIDs.contains(paneID)
    }

    // MARK: - Notifications

    public nonisolated static let paneIDUserInfoKey = "arcty.paneID"

    private static func post(identifier: String, title: String, body: String, paneID: String?, agent: AgentCLI = .none) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = ArctySettings.shared.notificationSound ? .default : nil
        // The agent's avatar as the thumbnail, so the banner says who is calling at a glance.
        if agent != .none, let src = AgentMark.pngURL(agent) {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("arcty-\(UUID().uuidString).png")
            if (try? FileManager.default.copyItem(at: src, to: copy)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: "agent", url: copy) {
                content.attachments = [attachment]
            }
        }
        if let paneID {
            content.userInfo = [paneIDUserInfoKey: paneID]
            content.threadIdentifier = paneID
        }
        // Same identifier per pane: a newer alert replaces the older one instead of piling up.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// Withdraws a pane's delivered notification once the user has looked at the pane.
    public static func withdrawNotification(for paneID: String) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["pane-\(paneID)"])
    }

    // MARK: - Background probing

    private nonisolated static func collectReports(for probes: [PaneProbe]) -> [PaneReport] {
        var pids: [String: pid_t] = [:]
        for probe in probes {
            if let pid = probe.cachedPID, ProcessInspector.isAlive(pid) { pids[probe.sessionName] = pid }
        }
        if probes.contains(where: { pids[$0.sessionName] == nil }) {
            pids.merge(fetchZmxSessionPIDs()) { _, fresh in fresh }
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

            guard let rootPID = pids[probe.sessionName] else {
                return PaneReport(paneID: probe.paneID, sessionName: probe.sessionName, sessionPID: nil, branch: branch,
                                  agent: .none, ports: [], runningCommand: nil, screen: nil)
            }

            let descendants = ProcessInspector.descendants(of: rootPID)
            let agentProcess = descendants.lazy.compactMap { p in detectAgent(p.command).map { (p, $0) } }.first
            let agent = agentProcess?.1 ?? .none

            // Ports of dev servers, not of the agent itself (Claude listens for IDE integration).
            var ports = Set(ProcessInspector.listeningPorts(of: rootPID))
            for process in descendants where process.pid != agentProcess?.0.pid {
                ports.formUnion(ProcessInspector.listeningPorts(of: process.pid))
            }
            ports = ports.filter { $0 >= 1024 }

            let foreground = descendants.lazy
                .filter { $0.ppid == rootPID }
                .compactMap { commandDisplayName($0.command) }
                .first

            var screen: ScreenSignals?
            if agent != .none {
                screen = probe.knownBusy ? ScreenSignals(waiting: false, busy: true) : readScreenSignals(sessionName: probe.sessionName)
            }
            // Conversations that started before this agent process belong to an earlier run.
            let session = agentProcess.flatMap { process, agent in
                AgentSessionIndex.info(agent: agent, cwd: probe.cwd, since: ProcessInspector.startTime(of: process.pid))
            }
            if session?.busy == true, screen?.waiting != true {
                screen = ScreenSignals(waiting: false, busy: true)
            }
            return PaneReport(
                paneID: probe.paneID,
                sessionName: probe.sessionName,
                sessionPID: rootPID,
                branch: branch,
                agent: agent,
                ports: ports.sorted(),
                runningCommand: foreground,
                screen: screen,
                session: session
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
        if interpreters.contains(name) || name.hasPrefix("python"), tokens.count > 1, !tokens[1].hasPrefix("-") {
            name = (String(tokens[1]) as NSString).lastPathComponent
        }
        if backgroundHelpers.contains(name) || name.hasPrefix("gitstatusd") { return nil }
        return name
    }

    /// Matches the executable or script basename (argv[0], or argv[1] under an interpreter).
    private nonisolated static func detectAgent(_ command: String) -> AgentCLI? {
        for token in command.split(separator: " ", maxSplits: 2).prefix(2) {
            switch (token as NSString).lastPathComponent {
            case "claude": return .claude
            case "agy", "antigravity": return .agy
            case "opencode": return .opencode
            case "codex": return .codex
            case "gemini": return .gemini
            case "copilot": return .copilot
            case "cursor-agent": return .cursor
            case "amp": return .amp
            default: continue
            }
        }
        return nil
    }

    private nonisolated static let waitingSignals = [
        "do you want to proceed",
        "do you want to make this edit",
        "do you want to create",
        "do you want to allow",
        "would you like to run the following command",
        "allow once",
        "allow always",
        "press enter to confirm",
        "yes, allow",
        "approve this",
        "waiting for approval",
        // Antigravity
        "run this command?",
        "allow creation of this file?",
        "allow calling this tool?",
        "allow access to this url?",
        "allow remote debugging?",
        "do you trust the contents of this project",
        // opencode
        "permission required"
    ]

    private nonisolated static let busySignals = [
        "esc to interrupt",
        "esc interrupt",
        "esc to cancel",
        "ctrl+c to interrupt"
    ]

    /// Looks only at the bottom of the visible screen, where TUIs draw prompts and status lines,
    /// so the same words earlier in the conversation don't count.
    private nonisolated static func readScreenSignals(sessionName: String) -> ScreenSignals? {
        guard let screen = ZmxSessionManager.shared.captureScreen(sessionName: sessionName), !screen.isEmpty else {
            return nil
        }
        let lines = screen.split(whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .suffix(18)
        let tail = lines.joined(separator: "\n").lowercased()
        return ScreenSignals(
            waiting: waitingSignals.contains(where: tail.contains),
            busy: busySignals.contains(where: tail.contains)
        )
    }

    private nonisolated static func fetchZmxSessionPIDs() -> [String: pid_t] {
        guard let zmx = ZmxSessionManager.shared.executablePath,
              let text = run(zmx, ["list"]) else { return [:] }
        var map: [String: pid_t] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            var name: String?
            var pid: pid_t?
            for field in line.split(whereSeparator: \.isWhitespace) {
                if field.hasPrefix("name=") {
                    name = String(field.dropFirst(5))
                } else if field.hasPrefix("pid=") {
                    pid = pid_t(field.dropFirst(4))
                }
            }
            if let name, let pid {
                map[name] = pid
            }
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

/// Dev aid: `ARCTY_TRACE_SIGNALS=1` (non-default profile only) appends every title / progress /
/// bell / notification a pane emits to `<support dir>/signals.log`, to learn how a new agent CLI
/// reports its state.
enum SignalTrace {
    private static let url: URL? = {
        guard AppProfile.name != nil, ProcessInfo.processInfo.environment["ARCTY_TRACE_SIGNALS"] == "1" else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(AppProfile.supportDirectoryName)
            .appendingPathComponent("signals.log")
    }()
    private static let queue = DispatchQueue(label: "arcty.signaltrace")

    static func log(_ paneID: String, _ kind: String, _ value: String) {
        guard let url else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(paneID.prefix(8)) \(kind) \(value.debugDescription)\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

/// Agent state changes, one line each, in ~/Library/Logs/Arcty/activity.log: what the title mark,
/// progress report and screen said when a pane went working → idle and back. Local only; rotates
/// at 512 KB. For "the ring said working but it was done" reports.
enum ActivityLog {
    private static let queue = DispatchQueue(label: "arcty.activity-log", qos: .utility)
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/\(AppProfile.supportDirectoryName)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("activity.log")
    }()
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func record(_ line: String) {
        let text = stamp.string(from: Date()) + " " + line + "\n"
        queue.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 512_000 {
                let old = url.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
    }
}
