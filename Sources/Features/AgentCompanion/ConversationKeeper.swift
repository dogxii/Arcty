import Foundation

/// Remembers which conversation each agent pane is having, so a pane whose session died
/// under it (the Mac restarted, zmx was killed) can offer to pick the conversation up again,
/// in place, with one click.
///
/// - While Arcty runs: every 20 s, each agent pane is matched to the conversation its agent
///   is writing (same agent, same folder, most recently written, one pane per conversation)
///   from the agents' own saved sessions (`AgentSessionHistory`, read-only, local). An agent
///   that exits clears it: quitting on purpose is not an interruption.
/// - At launch, before any terminal attaches: a pane that had a conversation and whose zmx
///   session is gone was interrupted. It shows a bar offering Resume; nothing restarts on its own.
@MainActor
enum ConversationKeeper {
    private static var timer: Timer?

    /// Call before the window (and its terminals) exist: attaching recreates missing sessions.
    static func findInterrupted() {
        let store = WorkspaceStore.shared
        let remembered = store.state.panes.values.filter { $0.agentSession != nil }
        guard !remembered.isEmpty, ZmxSessionManager.shared.executablePath != nil else { return }
        let live = Set(ZmxSessionManager.shared.listSessions().map(\.name))
        for pane in remembered where !live.contains(pane.zmxSessionName) {
            store.interruptedConversations[pane.id] = pane.agentSession
        }
    }

    static func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { track() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { track() }
    }

    struct Probe: Sendable {
        let paneID: String
        let agent: AgentCLI
        let cwd: String
        /// The agent's process, when known: Claude Code's own record then says which
        /// conversation it is.
        var pid: pid_t? = nil
    }

    static func track() {
        let store = WorkspaceStore.shared
        // An agent that exited (the pane is a shell again) ends the conversation it was having.
        var ended = false
        for pane in store.state.panes.values where pane.agentCLI == .none && pane.agentSession != nil
            && store.interruptedConversations[pane.id] == nil {
            store.state.panes[pane.id]?.agentSession = nil
            ended = true
        }
        if ended { store.save() }
        let probes = store.state.panes.values
            .filter { $0.agentCLI.canResume }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
            .map { Probe(paneID: $0.id, agent: $0.agentCLI, cwd: $0.cwd, pid: AgentProcessMonitor.shared.agentPID(for: $0.id)) }
        guard !probes.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            var exact: [String: String] = [:]
            var emptyExact = Set<String>()
            for probe in probes {
                guard let pid = probe.pid else { continue }
                switch probe.agent {
                case .claude:
                    if let id = AgentSessionHistory.claudeLiveSession(pid: pid) { exact[probe.paneID] = id }
                case .agy:
                    if let ids = AgentSessionIndex.antigravityConversationIDs(pid: pid) {
                        if let id = ids.first { exact[probe.paneID] = id } else { emptyExact.insert(probe.paneID) }
                    }
                case .codex:
                    if let id = AgentSessionHistory.codexLiveSession(pid: pid) { exact[probe.paneID] = id }
                default:
                    break
                }
            }
            let assignments = match(probes, AgentSessionHistory.load(), exact: exact, skipFallback: emptyExact)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    var changed = false
                    for (paneID, ref) in assignments where store.state.panes[paneID]?.agentSession != ref {
                        store.state.panes[paneID]?.agentSession = ref
                        changed = true
                    }
                    for paneID in emptyExact where store.state.panes[paneID]?.agentSession != nil {
                        store.state.panes[paneID]?.agentSession = nil
                        changed = true
                    }
                    if changed { store.save() }
                }
            }
        }
    }

    /// Pane → conversation: the newest one of its agent in its folder from the last 12 hours
    /// that no pane used more recently has taken. A `/clear` or a fresh start in the pane
    /// moves it to the new conversation, which is then the newest there.
    /// `exact`: pane → conversation id the agent itself reports (Claude Code, agy, Codex); those win.
    nonisolated static func match(_ probes: [Probe], _ sessions: [PastSession], exact: [String: String] = [:], skipFallback: Set<String> = []) -> [String: AgentSessionRef] {
        let cutoff = Date().addingTimeInterval(-12 * 3600)
        func folder(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
        var claimed = Set<String>()
        var out: [String: AgentSessionRef] = [:]
        for probe in probes {
            guard let id = exact[probe.paneID] else { continue }
            let title = sessions.first { $0.agent == probe.agent && $0.sessionID == id }?.title ?? ""
            claimed.insert("\(probe.agent.rawValue):\(id)")
            out[probe.paneID] = AgentSessionRef(agent: probe.agent, sessionID: id, title: title)
        }
        for probe in probes where exact[probe.paneID] == nil && !skipFallback.contains(probe.paneID) {
            let here = folder(probe.cwd)
            let candidates = sessions
                .filter { $0.agent == probe.agent && $0.updated > cutoff && folder($0.cwd) == here && !claimed.contains($0.id) }
                .sorted { $0.updated > $1.updated }
            guard let newest = candidates.first else { continue }
            claimed.insert(newest.id)
            out[probe.paneID] = newest.ref
        }
        return out
    }
}

extension WorkspaceStore {
    /// Types the interrupted conversation's resume command into the pane's (new) shell.
    func resumeInterrupted(paneID: String) {
        guard let ref = interruptedConversations.removeValue(forKey: paneID),
              let pane = state.panes[paneID],
              var command = ref.agent.resumeCommand(sessionID: ref.sessionID), let exe = ref.agent.executable else { return }
        // Dev profile: ARCTY_DEBUG_AGENT_EXE runs the fake agent instead of the real one.
        if AppProfile.name != nil, let fake = ProcessInfo.processInfo.environment["ARCTY_DEBUG_AGENT_EXE"], !fake.isEmpty {
            command = fake + command.dropFirst(exe.count)
        }
        state.panes[paneID]?.agentCLI = ref.agent
        let session = pane.zmxSessionName
        DispatchQueue.global(qos: .userInitiated).async {
            ZmxSessionManager.shared.sendText(command + "\r", to: session)
        }
    }

    func dismissInterrupted(paneID: String) {
        interruptedConversations[paneID] = nil
        state.panes[paneID]?.agentSession = nil
        save()
    }
}
