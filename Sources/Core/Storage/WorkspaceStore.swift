import Foundation

public enum AgentCLI: String, Codable, Sendable {
    case none
    case claude
    case agy
    case opencode
    case codex
    case gemini
    case copilot
    case cursor
    case amp
}

/// A saved conversation of an agent CLI: enough to resume it.
public struct AgentSessionRef: Codable, Equatable, Sendable {
    public var agent: AgentCLI
    public var sessionID: String
    public var title: String

    public init(agent: AgentCLI, sessionID: String, title: String) {
        self.agent = agent
        self.sessionID = sessionID
        self.title = title
    }
}

public enum AgentState: String, Codable, Sendable {
    case idle
    case running
    case waitingForInput
}

extension AgentCLI {
    /// Name shown in pane headers / sidebar ("Claude", "Codex"…).
    public var displayName: String {
        switch self {
        case .none: return "Shell"
        case .claude: return "Claude"
        case .agy: return "Antigravity"
        case .opencode: return "opencode"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .copilot: return "Copilot"
        case .cursor: return "Cursor"
        case .amp: return "Amp"
        }
    }

    /// Executable that starts it from a shell.
    public var executable: String? {
        switch self {
        case .none: return nil
        case .cursor: return "cursor-agent"
        default: return rawValue
        }
    }

    /// Agents in the order the launcher offers them.
    public static let launchable: [AgentCLI] = [.claude, .codex, .gemini, .opencode, .agy, .copilot, .cursor, .amp]
}

/// What a pane is doing, as far as the user cares: drives status dots, headers and the sidebar.
public enum PaneActivity: Equatable, Sendable {
    case idle
    /// A plain command (npm, cargo…) is running in the shell.
    case busy
    /// An agent is working.
    case working
    /// An agent asks for approval / an answer.
    case waiting
    /// An agent finished while the user wasn't looking; cleared once the pane is seen.
    case finished
}

public struct PaneMetadata: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var zmxSessionName: String
    /// Terminal title (OSC 0/2) with agent status marks stripped, e.g. Claude's topic "Fix login bug".
    public var title: String
    public var cwd: String
    public var gitBranch: String?
    public var agentCLI: AgentCLI
    public var lastActiveAt: Date
    public var initialCommand: String?
    /// Name given by the user (Rename Pane); overrides everything else in headers.
    public var customName: String?
    /// Topic from the last title that carried an agent status mark (Claude: "✳ Fix login bug").
    /// Kept separately from `title` so shell titles ("user@host:~/dir") never pose as a topic.
    public var agentTitle: String?
    /// Set when an agent finished or started waiting while the pane was out of sight.
    public var needsAttention: Bool
    /// The conversation the pane's agent is having, so it can be resumed if the pane's session
    /// dies under it (a restart of the Mac). Cleared when the agent exits.
    public var agentSession: AgentSessionRef?

    // Runtime-only state below: derived by AgentProcessMonitor / Ghostty callbacks, never persisted.

    public var agentState: AgentState = .idle
    public var listeningPorts: [Int] = []
    /// Name of the foreground job started from the pane's shell (e.g. "npm", "claude").
    /// nil when the shell is idle at its prompt.
    public var runningCommand: String?
    /// Busy flag carried by the agent's own title mark (Claude: ◐/◑ while working, ✳ at rest).
    /// nil when the title has no mark or the surface is asleep.
    public var titleBusy: Bool?
    /// OSC 9;4 progress report state (true while a progress bar is shown).
    public var progressBusy: Bool?
    /// Topic taken from the agent's session store (Antigravity / opencode), kept apart so a title
    /// from the terminal can override it.
    public var sessionTitle: String?

    private enum CodingKeys: String, CodingKey {
        case id, zmxSessionName, title, cwd, gitBranch, agentCLI, lastActiveAt, initialCommand
        case customName, needsAttention, agentTitle, agentSession
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String = "zsh",
        cwd: String = FileManager.default.homeDirectoryForCurrentUser.path,
        initialCommand: String? = nil
    ) {
        self.id = id
        self.zmxSessionName = ZmxSessionManager.makeSessionName(paneID: id)
        self.title = title
        self.cwd = cwd
        self.gitBranch = nil
        self.agentCLI = .none
        self.lastActiveAt = Date()
        self.initialCommand = initialCommand
        self.customName = nil
        self.needsAttention = false
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        zmxSessionName = try c.decode(String.self, forKey: .zmxSessionName)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? FileManager.default.homeDirectoryForCurrentUser.path
        gitBranch = try c.decodeIfPresent(String.self, forKey: .gitBranch)
        agentCLI = (try? c.decodeIfPresent(AgentCLI.self, forKey: .agentCLI)) ?? AgentCLI.none
        lastActiveAt = try c.decodeIfPresent(Date.self, forKey: .lastActiveAt) ?? Date()
        initialCommand = try c.decodeIfPresent(String.self, forKey: .initialCommand)
        customName = try c.decodeIfPresent(String.self, forKey: .customName)
        needsAttention = try c.decodeIfPresent(Bool.self, forKey: .needsAttention) ?? false
        agentTitle = try c.decodeIfPresent(String.self, forKey: .agentTitle)
        agentSession = try? c.decodeIfPresent(AgentSessionRef.self, forKey: .agentSession)
    }

    public var activity: PaneActivity {
        if agentCLI == .none {
            return runningCommand == nil ? .idle : .busy
        }
        switch agentState {
        case .running: return .working
        case .waitingForInput: return .waiting
        case .idle: return needsAttention ? .finished : .idle
        }
    }

    /// Agent topic worth showing: the title minus generic defaults ("Claude Code", shell paths…).
    public var agentTopic: String? {
        guard agentCLI != .none, let t = agentTitle?.trimmingCharacters(in: .whitespaces) else { return nil }
        return TerminalTitle.isGeneric(t) || t.lowercased() == agentCLI.rawValue ? nil : t
    }

    /// Short name identifying the pane: user's name, else the agent, else the running job, else the folder.
    public var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        if agentCLI != .none { return agentCLI.displayName }
        if let runningCommand { return runningCommand }
        return WorkspaceStore.folderLabel(for: cwd)
    }

    /// Human-readable description of what would be killed by closing this pane, or nil if idle.
    public var busyDescription: String? {
        if agentCLI != .none { return agentCLI.displayName }
        if let runningCommand, !runningCommand.isEmpty { return "“\(runningCommand)”" }
        return nil
    }
}

/// Parses terminal titles that carry an agent status mark.
public enum TerminalTitle {
    /// Titles that say nothing about the task: an agent's own name, a shell's user@host:path or a
    /// bare path, opencode's "New session - <date>".
    public static func isGeneric(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if t.isEmpty || t.hasPrefix("/") || t.hasPrefix("~") || t.hasPrefix("new session") { return true }
        if let at = t.firstIndex(of: "@"), t[at...].contains(":") { return true }
        let names: Set<String> = [
            "claude", "claude code", "codex", "openai codex", "opencode", "agy", "antigravity", "antigravity cli",
            "gemini", "gemini cli", "copilot", "github copilot", "cursor", "cursor agent", "cursor-agent", "amp",
            "zsh", "bash", "fish", "sh", "-zsh", "-bash"
        ]
        return names.contains(t)
    }

    /// Claude Code 2.x: "◐ topic"/"◑ topic" alternating while busy, "✳ topic" at rest.
    /// Older versions and other TUIs animate braille spinners (⠋⠙⠹…) while busy.
    public static func parse(_ raw: String) -> (text: String, busy: Bool?) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.unicodeScalars.first else { return ("", nil) }
        var busy: Bool?
        switch first.value {
        case 0x25D0...0x25D3, 0x2801...0x28FF: busy = true
        case 0x2733: busy = false
        default: break
        }
        guard busy != nil else { return (trimmed, nil) }
        var rest = Substring(trimmed).unicodeScalars.dropFirst()
        if rest.first?.value == 0xFE0F { rest = rest.dropFirst() }
        return (String(Substring(rest)).trimmingCharacters(in: .whitespaces), busy)
    }
}

public struct WorkspaceTab: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var spaceID: String
    public var title: String
    public var isPinned: Bool
    public var rootNode: SplitNode
    public var focusedLeafID: String
    public var lastActiveAt: Date
    /// Name set explicitly by the user (Rename Tab). When nil the sidebar derives a title from the cwd.
    public var customTitle: String?
    /// Keeps a split tab's nested pane rows expanded in the sidebar even when another tab is selected.
    public var keepExpanded: Bool?

    public var isKeptExpanded: Bool { keepExpanded == true }

    public init(
        id: String = UUID().uuidString.lowercased(),
        spaceID: String,
        title: String = "Terminal",
        isPinned: Bool = false,
        rootPaneID: String = UUID().uuidString.lowercased()
    ) {
        let leafID = UUID().uuidString.lowercased()
        self.id = id
        self.spaceID = spaceID
        self.title = title
        self.isPinned = isPinned
        self.rootNode = .leaf(id: leafID, content: .terminal(paneID: rootPaneID))
        self.focusedLeafID = leafID
        self.lastActiveAt = Date()
    }
}

public struct ClosedTabEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let tab: WorkspaceTab
    public let panes: [PaneMetadata]
    public let closedAt: Date

    public init(tab: WorkspaceTab, panes: [PaneMetadata], closedAt: Date = Date()) {
        self.id = tab.id
        self.tab = tab
        self.panes = panes
        self.closedAt = closedAt
    }
}

public struct Space: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var icon: String
    public var accentHex: String
    public var rootDirectory: String?

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        icon: String = "terminal",
        accentHex: String = "#7AA2F7",
        rootDirectory: String? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.accentHex = accentHex
        self.rootDirectory = rootDirectory
    }
}

public indirect enum BlueprintNode: Codable, Equatable, Sendable {
    case leaf(cwd: String, command: String?)
    case split(axis: SplitAxis, ratio: Double, first: BlueprintNode, second: BlueprintNode)

    public var paneCount: Int {
        switch self {
        case .leaf: return 1
        case .split(_, _, let a, let b): return a.paneCount + b.paneCount
        }
    }
}

public struct SplitBlueprint: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var root: BlueprintNode
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        root: BlueprintNode,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.root = root
        self.createdAt = createdAt
    }
}

public struct PersistedAppState: Codable, Equatable, Sendable {
    public var spaces: [Space]
    public var tabs: [WorkspaceTab]
    public var panes: [String: PaneMetadata]
    public var closedTabs: [ClosedTabEntry]
    public var blueprints: [SplitBlueprint]?
    public var activeSpaceID: String
    public var activeTabID: String?
    public var sidebarVisible: Bool
    public var inspectorVisible: Bool
    public var sidebarWidth: Double?
    public var inspectorWidth: Double?

    public init(
        spaces: [Space],
        tabs: [WorkspaceTab],
        panes: [String: PaneMetadata],
        closedTabs: [ClosedTabEntry] = [],
        blueprints: [SplitBlueprint]? = [],
        activeSpaceID: String,
        activeTabID: String?,
        sidebarVisible: Bool = true,
        inspectorVisible: Bool = false,
        sidebarWidth: Double? = 224,
        inspectorWidth: Double? = 390
    ) {
        self.spaces = spaces
        self.tabs = tabs
        self.panes = panes
        self.closedTabs = closedTabs
        self.blueprints = blueprints
        self.activeSpaceID = activeSpaceID
        self.activeTabID = activeTabID
        self.sidebarVisible = sidebarVisible
        self.inspectorVisible = inspectorVisible
        self.sidebarWidth = sidebarWidth
        self.inspectorWidth = inspectorWidth
    }
}

/// Persists browser-like Spaces, Tabs, Split Trees, and the Cmd+Shift+T closed-tab trash queue
/// to ~/Library/Application Support/Arcty/state.json.
@MainActor
public final class WorkspaceStore: ObservableObject {
    public static let shared = WorkspaceStore()

    @Published public var state: PersistedAppState {
        didSet { noteFocusChange() }
    }
    /// A path to show in the Inspector's Files tab; a new value each time, so the same path
    /// ⌘-clicked twice still reveals.
    @Published public var fileReveal: FileReveal?
    @Published public var requestedInspectorTab: Int = 0 // 0 = changes, 1 = files
    /// The tab being renamed in place in the sidebar (UI only, not saved).
    @Published public var renamingTabID: String?

    /// When each pane last had focus (runtime only): the pane you left a moment ago ranks above
    /// one you haven't touched in an hour. The focused pane's entry is refreshed as it loses focus.
    private var focusedAt: [String: Date] = [:]
    private var lastFocusedPaneID: String?
    /// Conversations whose pane lost its session (the Mac restarted): pane ID → conversation.
    /// The pane offers to resume it. Runtime only.
    @Published public var interruptedConversations: [String: AgentSessionRef] = [:]
    /// The file selected in the Inspector's Files tab, for prompts' `{{file}}` (runtime only).
    public var selectedFileInFiles: URL?

    private let stateURL: URL
    /// How long a closed tab's sessions stay alive for Reopen Closed Tab (Settings › Advanced).
    private var trashTTLSeconds: TimeInterval { TimeInterval(ArctySettings.shared.keepClosedTabsMinutes * 60) }
    private var pendingSave: DispatchWorkItem?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent(AppProfile.supportDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("state.json")

        if let loaded = Self.load(from: stateURL), !loaded.spaces.isEmpty {
            self.state = loaded
        } else {
            self.state = Self.makeInitialState()
            saveNow()
        }
    }

    private static func makeInitialState() -> PersistedAppState {
        let defaultSpace = Space(name: "Main", icon: "square.grid.2x2", accentHex: "#7AA2F7")
        let initialPane = PaneMetadata(title: "zsh")
        let initialTab = WorkspaceTab(spaceID: defaultSpace.id, title: "Terminal", rootPaneID: initialPane.id)
        return PersistedAppState(
            spaces: [defaultSpace],
            tabs: [initialTab],
            panes: [initialPane.id: initialPane],
            activeSpaceID: defaultSpace.id,
            activeTabID: initialTab.id
        )
    }

    private static func load(from url: URL) -> PersistedAppState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedAppState.self, from: data)
    }

    /// Schedules a coalesced write. State changes arrive in bursts (title/cwd updates, divider drags,
    /// agent polling), so writes are debounced instead of re-encoding the whole file on every change.
    public func save() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.saveNow()
            }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes state to disk immediately (app termination).
    public func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    public var activeTab: WorkspaceTab? {
        guard let id = state.activeTabID else { return nil }
        return state.tabs.first { $0.id == id }
    }

    public func tabs(in spaceID: String) -> [WorkspaceTab] {
        state.tabs.filter { $0.spaceID == spaceID }
    }

    /// Tabs of a space in sidebar order: pinned first, then regular sessions.
    public func orderedTabs(in spaceID: String) -> [WorkspaceTab] {
        let spaceTabs = tabs(in: spaceID)
        return spaceTabs.filter(\.isPinned) + spaceTabs.filter { !$0.isPinned }
    }

    /// The pane that represents a tab in the sidebar / Omnibar: its focused pane, else its first pane.
    public func primaryPane(of tab: WorkspaceTab) -> PaneMetadata? {
        if case .terminal(let paneID) = tab.rootNode.content(forLeafID: tab.focusedLeafID),
           let pane = state.panes[paneID] {
            return pane
        }
        return tab.rootNode.allTerminalPaneIDs.lazy.compactMap { self.state.panes[$0] }.first
    }

    /// User-facing tab title: the custom name if set, otherwise the primary pane's folder name.
    public func displayTitle(for tab: WorkspaceTab) -> String {
        if let custom = tab.customTitle, !custom.isEmpty { return custom }
        if let pane = primaryPane(of: tab) {
            return Self.folderLabel(for: pane.cwd)
        }
        return tab.title
    }

    public nonisolated static func folderLabel(for path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        let folder = URL(fileURLWithPath: path).lastPathComponent
        return folder.isEmpty ? path : folder
    }

    /// Where a new tab opens (Settings › General). nil = the space's folder, else home.
    public func preferredNewTabDirectory() -> String? {
        switch ArctySettings.shared.newTabLocation {
        case .currentFolder: return focusedTerminalPane()?.cwd
        case .spaceFolder: return nil
        case .home: return FileManager.default.homeDirectoryForCurrentUser.path
        }
    }

    @discardableResult
    public func createTab(in spaceID: String? = nil, cwd: String? = nil, title: String = "Terminal") -> WorkspaceTab {
        let targetSpaceID = spaceID ?? state.activeSpaceID
        let defaultCwd = cwd
            ?? state.spaces.first(where: { $0.id == targetSpaceID })?.rootDirectory
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        let pane = PaneMetadata(title: title, cwd: defaultCwd)
        let tab = WorkspaceTab(spaceID: targetSpaceID, title: title, rootPaneID: pane.id)
        state.panes[pane.id] = pane
        state.tabs.append(tab)
        state.activeSpaceID = targetSpaceID
        state.activeTabID = tab.id
        save()
        return tab
    }

    public func selectTab(_ tabID: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        state.tabs[idx].lastActiveAt = Date()
        state.activeSpaceID = state.tabs[idx].spaceID
        state.activeTabID = tabID
        save()
    }

    public func selectSpace(_ spaceID: String) {
        guard state.spaces.contains(where: { $0.id == spaceID }) else { return }
        state.activeSpaceID = spaceID
        let spaceTabs = tabs(in: spaceID)
        if let existing = spaceTabs.max(by: { $0.lastActiveAt < $1.lastActiveAt }) {
            state.activeTabID = existing.id
        } else {
            _ = createTab(in: spaceID)
        }
        save()
    }

    /// Space colors (Arc-style): the chrome takes on the active space's color.
    public static let spaceColors: [(name: String, hex: String)] = [
        ("Blue", "#2B8FFF"), ("Indigo", "#5E5CE6"), ("Purple", "#AF52DE"), ("Pink", "#FF375F"),
        ("Red", "#FF453A"), ("Orange", "#FF9F0A"), ("Yellow", "#FFD60A"), ("Green", "#30D158"),
        ("Teal", "#40C8E0"), ("Graphite", "#8E8E93")
    ]

    public func createSpace(name: String, rootDirectory: String? = nil, accentHex: String? = nil) {
        // A new space gets the first color no other space uses, so spaces are told apart at a glance.
        let used = Set(state.spaces.map { $0.accentHex.uppercased() })
        let hex = accentHex
            ?? Self.spaceColors.first(where: { !used.contains($0.hex.uppercased()) })?.hex
            ?? Self.spaceColors[state.spaces.count % Self.spaceColors.count].hex
        let space = Space(name: name, accentHex: hex, rootDirectory: rootDirectory)
        state.spaces.append(space)
        _ = createTab(in: space.id, cwd: rootDirectory, title: name)
    }

    public func togglePin(tabID: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        state.tabs[idx].isPinned.toggle()
        save()
    }

    public func toggleKeepExpanded(tabID: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        state.tabs[idx].keepExpanded = state.tabs[idx].isKeptExpanded ? nil : true
        save()
    }

    /// Sets a custom tab name; an empty name reverts to the automatic folder-based title.
    public func renameTab(tabID: String, title: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        state.tabs[idx].customTitle = trimmed.isEmpty ? nil : trimmed
        save()
    }

    public func duplicateTab(tabID: String) {
        guard let tab = state.tabs.first(where: { $0.id == tabID }) else { return }
        let cwd = tab.rootNode.allTerminalPaneIDs.first.flatMap { state.panes[$0]?.cwd }
        _ = createTab(in: tab.spaceID, cwd: cwd, title: tab.title)
    }

    public func moveTab(sourceID: String, beforeTargetID targetID: String) {
        guard sourceID != targetID,
              let srcIdx = state.tabs.firstIndex(where: { $0.id == sourceID }),
              let dstIdx = state.tabs.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        var moving = state.tabs.remove(at: srcIdx)
        // Align pin state with target so dragging between Pinned and Sessions works naturally
        moving.isPinned = state.tabs[dstIdx > srcIdx ? dstIdx - 1 : dstIdx].isPinned
        let insertIdx = dstIdx > srcIdx ? dstIdx - 1 : dstIdx
        state.tabs.insert(moving, at: insertIdx)
        save()
    }

    @discardableResult
    public func openOrFocusWorktree(path: String, branch: String) -> WorkspaceTab {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        for tab in tabs(in: state.activeSpaceID) {
            for paneID in tab.rootNode.allTerminalPaneIDs {
                if let pane = state.panes[paneID] {
                    let panePath = URL(fileURLWithPath: pane.cwd).standardizedFileURL.path
                    if panePath == standardized || panePath.hasPrefix(standardized + "/") {
                        selectTab(tab.id)
                        return tab
                    }
                }
            }
        }
        return createTab(in: state.activeSpaceID, cwd: standardized, title: branch)
    }

    public var blueprints: [SplitBlueprint] {
        state.blueprints ?? []
    }

    public func saveBlueprint(name: String, fromTabID tabID: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let tab = state.tabs.first(where: { $0.id == tabID }) else { return }
        let bpNode = makeBlueprintNode(from: tab.rootNode)
        var list = state.blueprints ?? []
        list.insert(SplitBlueprint(name: trimmed, root: bpNode), at: 0)
        state.blueprints = list
        save()
    }

    private func makeBlueprintNode(from node: SplitNode) -> BlueprintNode {
        switch node {
        case .leaf(_, let content):
            if case .terminal(let paneID) = content, let meta = state.panes[paneID] {
                let cmd: String? = meta.agentCLI != .none ? meta.agentCLI.rawValue : nil
                return .leaf(cwd: meta.cwd, command: cmd)
            }
            return .leaf(cwd: FileManager.default.homeDirectoryForCurrentUser.path, command: nil)
        case .split(_, let axis, let ratio, let first, let second):
            return .split(
                axis: axis,
                ratio: ratio,
                first: makeBlueprintNode(from: first),
                second: makeBlueprintNode(from: second)
            )
        }
    }

    @discardableResult
    public func launchBlueprint(_ blueprint: SplitBlueprint) -> WorkspaceTab {
        var createdPanes: [PaneMetadata] = []
        var firstLeafID: String?

        func buildSplitNode(from bp: BlueprintNode) -> SplitNode {
            switch bp {
            case .leaf(let cwd, let command):
                let pane = PaneMetadata(
                    title: command ?? URL(fileURLWithPath: cwd).lastPathComponent,
                    cwd: cwd,
                    initialCommand: command
                )
                createdPanes.append(pane)
                let leafID = UUID().uuidString.lowercased()
                if firstLeafID == nil { firstLeafID = leafID }
                return .leaf(id: leafID, content: .terminal(paneID: pane.id))
            case .split(let axis, let ratio, let first, let second):
                return .split(
                    id: UUID().uuidString.lowercased(),
                    axis: axis,
                    ratio: ratio,
                    first: buildSplitNode(from: first),
                    second: buildSplitNode(from: second)
                )
            }
        }

        let root = buildSplitNode(from: blueprint.root)
        for pane in createdPanes {
            state.panes[pane.id] = pane
        }
        var tab = WorkspaceTab(spaceID: state.activeSpaceID, title: blueprint.name)
        tab.rootNode = root
        tab.focusedLeafID = firstLeafID ?? root.allLeafIDs.first ?? tab.focusedLeafID
        state.tabs.append(tab)
        state.activeTabID = tab.id
        save()
        return tab
    }

    public func deleteBlueprint(id: String) {
        guard var list = state.blueprints else { return }
        list.removeAll { $0.id == id }
        state.blueprints = list
        save()
    }

    public func setSpaceColor(spaceID: String, hex: String) {
        guard let idx = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        state.spaces[idx].accentHex = hex
        save()
    }

    /// Text to type into a pane's shell when its terminal first starts. Runtime only: a restored
    /// session must not re-run it.
    private var pendingInput: [String: String] = [:]

    func takePendingInput(for paneID: String) -> String? {
        pendingInput.removeValue(forKey: paneID)
    }

    /// New tab that starts an agent. The command is typed into the user's normal login shell, just
    /// as if they had typed it: their PATH / rc setup applies, it lands in shell history, and the
    /// pane drops back to the shell when the agent exits instead of closing.
    @discardableResult
    public func createAgentTab(_ agent: AgentCLI, in spaceID: String? = nil, cwd: String? = nil, command: String? = nil) -> WorkspaceTab? {
        guard let exe = agent.executable else { return nil }
        let tab = createTab(in: spaceID, cwd: cwd ?? (spaceID == nil ? preferredNewTabDirectory() : nil), title: agent.displayName)
        if let paneID = tab.rootNode.allTerminalPaneIDs.first {
            let text = (command ?? exe) + "\r"
            if ZmxSessionManager.shared.executablePath != nil {
                Self.typeWhenShellIsReady(text, session: ZmxSessionManager.makeSessionName(paneID: paneID))
            } else {
                pendingInput[paneID] = text
            }
            state.panes[paneID]?.agentCLI = agent
        }
        return tab
    }

    /// Types `text` once the new shell's line editor is waiting for input, so the command isn't
    /// echoed twice by type-ahead while rc files still load. Shells without a line editor (or
    /// very slow rc files) get it after a few seconds anyway.
    private nonisolated static func typeWhenShellIsReady(_ text: String, session: String) {
        Task.detached(priority: .userInitiated) {
            let zmx = ZmxSessionManager.shared
            let deadline = Date().addingTimeInterval(8)
            var pid: pid_t?
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 120_000_000)
                if pid == nil { pid = zmx.sessionPID(session) }
                guard let pid else { continue }
                if ProcessInspector.lineEditorActive(shellPID: pid) == true { break }
            }
            zmx.sendText(text, to: session)
        }
    }

    public func renameSpace(spaceID: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        state.spaces[idx].name = trimmed
        save()
    }

    public func deleteSpace(spaceID: String) {
        guard state.spaces.count > 1,
              let idx = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        // Trash the space's tabs without the usual "select a neighbour / open a fresh tab" step,
        // which would otherwise create an orphan tab inside the space being deleted.
        for t in tabs(in: spaceID) {
            trashTab(t.id)
        }
        state.spaces.remove(at: idx)
        if state.activeSpaceID == spaceID, let first = state.spaces.first {
            selectSpace(first.id)
        }
        save()
    }

    /// Previous / next space in sidebar order (wraps around).
    public func selectAdjacentSpace(delta: Int) {
        guard state.spaces.count > 1,
              let idx = state.spaces.firstIndex(where: { $0.id == state.activeSpaceID }) else { return }
        selectSpace(state.spaces[(idx + delta + state.spaces.count) % state.spaces.count].id)
    }

    public func selectTab(atZeroBasedIndex index: Int) {
        let ordered = orderedTabs(in: state.activeSpaceID)
        guard index >= 0 && index < ordered.count else { return }
        selectTab(ordered[index].id)
    }

    public func selectAdjacentTab(delta: Int) {
        let ordered = orderedTabs(in: state.activeSpaceID)
        guard ordered.count > 1,
              let currentID = state.activeTabID,
              let idx = ordered.firstIndex(where: { $0.id == currentID }) else { return }
        let nextIdx = (idx + delta + ordered.count) % ordered.count
        selectTab(ordered[nextIdx].id)
    }

    public func cycleFocusedLeaf(delta: Int) {
        guard let tabIdx = state.tabs.firstIndex(where: { $0.id == state.activeTabID }) else { return }
        let leaves = state.tabs[tabIdx].rootNode.allLeafIDs
        guard leaves.count > 1,
              let idx = leaves.firstIndex(of: state.tabs[tabIdx].focusedLeafID) else { return }
        let nextIdx = (idx + delta + leaves.count) % leaves.count
        state.tabs[tabIdx].focusedLeafID = leaves[nextIdx]
        save()
    }

    public func savePanelWidths(sidebar: CGFloat? = nil, inspector: CGFloat? = nil) {
        if let sidebar { state.sidebarWidth = Double(sidebar) }
        if let inspector { state.inspectorWidth = Double(inspector) }
        save()
    }

    public func revealInFiles(_ url: URL) {
        fileReveal = FileReveal(url: url)
        requestedInspectorTab = 1
        if !state.inspectorVisible {
            state.inspectorVisible = true
            save()
        }
    }

    /// Splits the currently focused leaf in the active tab.
    @discardableResult
    public func splitFocusedPane(axis: SplitAxis, cwd: String? = nil) -> PaneMetadata? {
        guard let tabIdx = state.tabs.firstIndex(where: { $0.id == state.activeTabID }) else { return nil }
        let focusedLeaf = state.tabs[tabIdx].focusedLeafID
        let inheritedCwd = cwd ?? focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
        let newPane = PaneMetadata(title: "zsh", cwd: inheritedCwd)
        let newLeafID = UUID().uuidString.lowercased()

        state.panes[newPane.id] = newPane
        state.tabs[tabIdx].rootNode = state.tabs[tabIdx].rootNode.splitting(
            leafID: focusedLeaf,
            axis: axis,
            newLeafID: newLeafID,
            newContent: .terminal(paneID: newPane.id)
        )
        state.tabs[tabIdx].focusedLeafID = newLeafID
        save()
        return newPane
    }

    /// Smart Cmd+W: if the active tab has multiple splits, closes only the focused split leaf
    /// (killing its pane); if it's the last pane in the tab, moves the tab into the Cmd+Shift+T trash.
    /// Returns the pane IDs whose GPU surfaces should be detached.
    @discardableResult
    public func closeFocusedPaneOrTab() -> [String] {
        guard let tab = activeTab else { return [] }
        if tab.rootNode.allLeafIDs.count > 1 {
            return closeLeaf(tab.focusedLeafID, inTab: tab.id, killSession: true)
        }
        let paneIDs = tab.rootNode.allTerminalPaneIDs
        closeTab(tab.id)
        return paneIDs
    }

    /// Removes one leaf from a multi-pane tab and moves focus to its neighbour.
    @discardableResult
    private func closeLeaf(_ leafID: String, inTab tabID: String, killSession: Bool) -> [String] {
        guard let tabIdx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return [] }
        let tab = state.tabs[tabIdx]
        let leaves = tab.rootNode.allLeafIDs
        guard leaves.count > 1, let remainingTree = tab.rootNode.removing(leafID: leafID) else { return [] }

        var detached: [String] = []
        if case .terminal(let paneID) = tab.rootNode.content(forLeafID: leafID) {
            detached.append(paneID)
            if let removed = state.panes.removeValue(forKey: paneID), killSession {
                ZmxSessionManager.shared.killSession(removed.zmxSessionName)
            }
        }
        state.tabs[tabIdx].rootNode = remainingTree
        if tab.focusedLeafID == leafID, let idx = leaves.firstIndex(of: leafID) {
            // Focus the previous pane (like Ghostty / iTerm), or the next one when closing the first.
            state.tabs[tabIdx].focusedLeafID = idx > 0 ? leaves[idx - 1] : leaves[idx + 1]
        }
        save()
        return detached
    }

    /// Closes a tab into the Cmd+Shift+T trash queue WITHOUT killing its zmx sessions immediately,
    /// then selects the neighbouring tab like a browser does.
    public func closeTab(_ tabID: String) {
        let ordered = orderedTabs(in: state.activeSpaceID)
        let wasActive = state.activeTabID == tabID
        let closedIdx = ordered.firstIndex(where: { $0.id == tabID })
        guard trashTab(tabID) else { return }

        if wasActive {
            let remaining = orderedTabs(in: state.activeSpaceID)
            if remaining.isEmpty {
                _ = createTab(in: state.activeSpaceID)
            } else {
                let next = remaining[min(closedIdx ?? remaining.count - 1, remaining.count - 1)]
                state.activeTabID = next.id
            }
        }
        save()
    }

    /// Moves a tab and its panes into the trash queue, without touching the selection.
    @discardableResult
    private func trashTab(_ tabID: String) -> Bool {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        let tab = state.tabs.remove(at: idx)
        let paneMetas = tab.rootNode.allTerminalPaneIDs.compactMap { state.panes.removeValue(forKey: $0) }
        state.closedTabs.insert(ClosedTabEntry(tab: tab, panes: paneMetas), at: 0)
        if state.closedTabs.count > 25 {
            let overflow = state.closedTabs.removeLast()
            for p in overflow.panes {
                ZmxSessionManager.shared.killSession(p.zmxSessionName)
            }
        }
        return true
    }

    /// Called when a pane's process exits (e.g. the user typed `exit`). The pane is closed for good:
    /// there is nothing left to restore, so it bypasses the Cmd+Shift+T trash.
    /// Returns the pane IDs whose surfaces should be detached.
    @discardableResult
    public func closeExitedPane(_ paneID: String) -> [String] {
        guard let tab = state.tabs.first(where: { $0.rootNode.allTerminalPaneIDs.contains(paneID) }) else { return [] }
        if tab.rootNode.allLeafIDs.count > 1,
           let leafID = tab.rootNode.leafID(forPaneID: paneID) {
            return closeLeaf(leafID, inTab: tab.id, killSession: true)
        }

        let ordered = orderedTabs(in: tab.spaceID)
        let closedIdx = ordered.firstIndex(where: { $0.id == tab.id })
        state.tabs.removeAll { $0.id == tab.id }
        if let pane = state.panes.removeValue(forKey: paneID) {
            ZmxSessionManager.shared.killSession(pane.zmxSessionName)
        }
        if state.activeTabID == tab.id {
            let remaining = orderedTabs(in: tab.spaceID)
            if remaining.isEmpty {
                _ = createTab(in: tab.spaceID)
            } else {
                state.activeTabID = remaining[min(closedIdx ?? 0, remaining.count - 1)].id
            }
        }
        save()
        return [paneID]
    }

    /// Reopens the most recently closed tab (Cmd+Shift+T), reattaching its live zmx sessions.
    @discardableResult
    public func reopenLastClosedTab() -> WorkspaceTab? {
        guard !state.closedTabs.isEmpty else { return nil }
        let entry = state.closedTabs.removeFirst()
        for pane in entry.panes {
            state.panes[pane.id] = pane
        }
        var tab = entry.tab
        // Its space may have been deleted since; reopen into the current space instead.
        if !state.spaces.contains(where: { $0.id == tab.spaceID }) {
            tab.spaceID = state.activeSpaceID
        }
        state.tabs.append(tab)
        state.activeSpaceID = tab.spaceID
        state.activeTabID = tab.id
        save()
        return tab
    }

    public func updateSplitRatio(tabID: String, splitID: String, ratio: Double) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        state.tabs[idx].rootNode = state.tabs[idx].rootNode.updatingRatio(splitID: splitID, ratio: ratio)
        save()
    }

    public func setFocusedLeaf(_ leafID: String, in tabID: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        guard state.tabs[idx].focusedLeafID != leafID else { return }
        state.tabs[idx].focusedLeafID = leafID
        save()
    }

    public func updatePaneMetadata(paneID: String, cwd: String? = nil, title: String? = nil) {
        guard var pane = state.panes[paneID] else { return }
        var changed = false
        if let cwd, !cwd.isEmpty, pane.cwd != cwd {
            pane.cwd = cwd
            changed = true
        }
        if let title, !title.isEmpty, pane.title != title {
            pane.title = title
            changed = true
        }
        guard changed else { return }
        pane.lastActiveAt = Date()
        state.panes[paneID] = pane
        save()
    }

    /// Mutates runtime-only pane fields (agent state, ports, live title flags) without scheduling a
    /// disk write. Only publishes when something actually changed.
    @discardableResult
    public func updateRuntime(paneID: String, _ mutate: (inout PaneMetadata) -> Void) -> Bool {
        guard var pane = state.panes[paneID] else { return false }
        let before = pane
        mutate(&pane)
        guard pane != before else { return false }
        state.panes[paneID] = pane
        if pane.needsAttention != before.needsAttention || pane.title != before.title || pane.agentTitle != before.agentTitle {
            save()
        }
        return true
    }

    public func renamePane(paneID: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var pane = state.panes[paneID] else { return }
        pane.customName = trimmed.isEmpty ? nil : trimmed
        state.panes[paneID] = pane
        save()
    }

    /// Selects the tab holding `paneID` and focuses that pane's split.
    public func focusPane(_ paneID: String) {
        guard let index = state.tabs.firstIndex(where: { $0.rootNode.allTerminalPaneIDs.contains(paneID) }),
              let leafID = state.tabs[index].rootNode.leafID(forPaneID: paneID) else { return }
        // Mutate a copy so observers see one change, not three intermediate states.
        var next = state
        next.activeSpaceID = next.tabs[index].spaceID
        next.activeTabID = next.tabs[index].id
        next.tabs[index].focusedLeafID = leafID
        next.tabs[index].lastActiveAt = Date()
        state = next
        save()
    }

    /// Pane names for a tab with duplicates numbered in split order: two Claudes in one tab
    /// become "Claude 1" and "Claude 2". Custom names are left alone.
    public func paneNames(in tab: WorkspaceTab) -> [String: String] {
        let panes = tab.rootNode.allTerminalPaneIDs.compactMap { state.panes[$0] }
        var folderCounts: [String: Int] = [:]
        for pane in panes where pane.customName == nil { folderCounts[pane.displayName, default: 0] += 1 }
        // Idle shells are named after their folder, but several in one folder would all read
        // "demo-repo 1…4" (the number truncated away): they become "Shell 1…4"; the folder is
        // already in the tab's title and the pane's header.
        func base(_ pane: PaneMetadata) -> String {
            let idleShell = pane.customName == nil && pane.agentCLI == .none && pane.runningCommand == nil
            return idleShell && (folderCounts[pane.displayName] ?? 0) > 1 ? AgentCLI.none.displayName : pane.displayName
        }
        var counts: [String: Int] = [:]
        for pane in panes where pane.customName == nil { counts[base(pane), default: 0] += 1 }
        var seen: [String: Int] = [:]
        var result: [String: String] = [:]
        for pane in panes {
            let base = base(pane)
            if pane.customName == nil, (counts[base] ?? 0) > 1 {
                seen[base, default: 0] += 1
                result[pane.id] = "\(base) \(seen[base]!)"
            } else {
                result[pane.id] = base
            }
        }
        return result
    }

    /// The most urgent activity among a tab's panes (waiting > finished > working > busy > idle).
    public func aggregateActivity(of tab: WorkspaceTab) -> PaneActivity {
        let activities = tab.rootNode.allTerminalPaneIDs.compactMap { state.panes[$0]?.activity }
        for candidate in [PaneActivity.waiting, .finished, .working, .busy] where activities.contains(candidate) {
            return candidate
        }
        return .idle
    }

    /// Panes the user can currently see (all splits of the active tab).
    public var visiblePaneIDs: Set<String> {
        Set(activeTab?.rootNode.allTerminalPaneIDs ?? [])
    }

    /// Marks the given panes as seen: clears their "finished" badge.
    public func clearAttention(for paneIDs: Set<String>) {
        var changed = false
        for id in paneIDs where state.panes[id]?.needsAttention == true {
            state.panes[id]?.needsAttention = false
            changed = true
        }
        if changed { save() }
    }

    private func noteFocusChange() {
        let id = focusedTerminalPane()?.id
        guard id != lastFocusedPaneID else { return }
        let now = Date()
        if let previous = lastFocusedPaneID { focusedAt[previous] = now }
        if let id { focusedAt[id] = now }
        lastFocusedPaneID = id
    }

    /// Where "Send to Agent" and prompts deliver: the focused pane if an agent runs there, else
    /// the agent last focused in this tab, else in this space. Nil when no agent is open nearby.
    public func agentTarget() -> PaneMetadata? {
        if let focused = focusedTerminalPane(), focused.agentCLI != .none { return focused }
        func latest(_ ids: [String]) -> PaneMetadata? {
            ids.compactMap { state.panes[$0] }
                .filter { $0.agentCLI != .none }
                .max { (focusedAt[$0.id] ?? .distantPast) < (focusedAt[$1.id] ?? .distantPast) }
        }
        if let tab = activeTab, let pane = latest(tab.rootNode.allTerminalPaneIDs) { return pane }
        return latest(tabs(in: state.activeSpaceID).flatMap { $0.rootNode.allTerminalPaneIDs })
    }

    /// "Claude 2" when a tab has two Claudes, else the pane's own name.
    public func numberedName(of paneID: String) -> String {
        guard let tab = state.tabs.first(where: { $0.rootNode.allTerminalPaneIDs.contains(paneID) }) else {
            return state.panes[paneID]?.displayName ?? "Terminal"
        }
        return paneNames(in: tab)[paneID] ?? state.panes[paneID]?.displayName ?? "Terminal"
    }

    public func focusedTerminalPane() -> PaneMetadata? {
        guard let tab = activeTab else { return nil }
        if case .terminal(let paneID) = tab.rootNode.content(forLeafID: tab.focusedLeafID),
           let pane = state.panes[paneID] {
            return pane
        }
        for paneID in tab.rootNode.allTerminalPaneIDs {
            if let pane = state.panes[paneID] {
                return pane
            }
        }
        return nil
    }

    /// Reaps expired zmx sessions from the closed-tab trash queue.
    public func purgeExpiredTrashSessions() {
        let now = Date()
        let expired = state.closedTabs.filter { now.timeIntervalSince($0.closedAt) > trashTTLSeconds }
        guard !expired.isEmpty else { return }
        state.closedTabs.removeAll { now.timeIntervalSince($0.closedAt) > trashTTLSeconds }
        for entry in expired {
            for pane in entry.panes {
                ZmxSessionManager.shared.killSession(pane.zmxSessionName)
            }
        }
        save()
    }
}

public struct FileReveal: Equatable {
    public let url: URL
    public let id = UUID()
}
