import Foundation

public enum AgentCLI: String, Codable, Sendable {
    case none
    case claude
    case agy
    case opencode
    case codex
}

public enum AgentState: String, Codable, Sendable {
    case idle
    case running
    case waitingForInput
}

public struct PaneMetadata: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var zmxSessionName: String
    public var title: String
    public var cwd: String
    public var gitBranch: String?
    public var agentCLI: AgentCLI
    public var agentState: AgentState
    public var listeningPorts: [Int]
    public var lastActiveAt: Date
    public var initialCommand: String?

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
        self.agentState = .idle
        self.listeningPorts = []
        self.lastActiveAt = Date()
        self.initialCommand = initialCommand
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

/// Persists browser-like Spaces, Tabs, Split Trees, and Cmd+Shift+T closed-tab trash queue
/// to ~/Library/Application Support/Arcty/state.json (upgradable to GRDB SQLite + FTS5 in M2).
@MainActor
public final class WorkspaceStore: ObservableObject {
    public static let shared = WorkspaceStore()

    @Published public var state: PersistedAppState
    @Published public var activePreviewURL: URL?
    @Published public var requestedInspectorTab: Int = 0 // 0 = diff, 1 = preview, 2 = artifacts

    private let stateURL: URL
    private let trashTTLSeconds: TimeInterval = 30 * 60 // 30 minutes delayed zmx GC

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Arcty", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("state.json")

        if let loaded = Self.load(from: stateURL), !loaded.spaces.isEmpty {
            self.state = loaded
        } else {
            self.state = Self.makeInitialState()
            save()
        }
    }

    private static func makeInitialState() -> PersistedAppState {
        let defaultSpace = Space(name: "Workspace", icon: "square.grid.2x2", accentHex: "#7AA2F7")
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

    public func save() {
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

    public func createSpace(name: String, rootDirectory: String? = nil, accentHex: String = "#7AA2F7") {
        let space = Space(name: name, accentHex: accentHex, rootDirectory: rootDirectory)
        state.spaces.append(space)
        _ = createTab(in: space.id, cwd: rootDirectory, title: name)
    }

    public func togglePin(tabID: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        state.tabs[idx].isPinned.toggle()
        save()
    }

    public func renameTab(tabID: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        state.tabs[idx].title = trimmed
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

    public func renameSpace(spaceID: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        state.spaces[idx].name = trimmed
        save()
    }

    public func deleteSpace(spaceID: String) {
        guard state.spaces.count > 1,
              let idx = state.spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        let spaceTabs = tabs(in: spaceID)
        for t in spaceTabs {
            closeTab(t.id)
        }
        state.spaces.remove(at: idx)
        if state.activeSpaceID == spaceID, let first = state.spaces.first {
            selectSpace(first.id)
        }
        save()
    }

    public func selectTab(atZeroBasedIndex index: Int) {
        let spaceTabs = tabs(in: state.activeSpaceID)
        let ordered = spaceTabs.filter(\.isPinned) + spaceTabs.filter { !$0.isPinned }
        guard index >= 0 && index < ordered.count else { return }
        selectTab(ordered[index].id)
    }

    public func selectAdjacentTab(delta: Int) {
        let spaceTabs = tabs(in: state.activeSpaceID)
        let ordered = spaceTabs.filter(\.isPinned) + spaceTabs.filter { !$0.isPinned }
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

    public func openFileInPreview(_ url: URL) {
        activePreviewURL = url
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
    /// (detaching its pane); if it's the last pane in the tab, moves the tab into Cmd+Shift+T trash.
    /// Returns the pane IDs whose GPU surfaces should be detached.
    @discardableResult
    public func closeFocusedPaneOrTab() -> [String] {
        guard let tabIdx = state.tabs.firstIndex(where: { $0.id == state.activeTabID }) else { return [] }
        let tab = state.tabs[tabIdx]
        let allLeafIDs = tab.rootNode.allLeafIDs
        if allLeafIDs.count > 1 {
            let targetLeaf = tab.focusedLeafID
            var detached: [String] = []
            if case .terminal(let paneID) = tab.rootNode.content(forLeafID: targetLeaf) {
                detached.append(paneID)
                if let removed = state.panes.removeValue(forKey: paneID) {
                    ZmxSessionManager.shared.killSession(removed.zmxSessionName)
                }
            }
            if let remainingTree = tab.rootNode.removing(leafID: targetLeaf) {
                state.tabs[tabIdx].rootNode = remainingTree
                if let nextLeaf = remainingTree.allLeafIDs.first {
                    state.tabs[tabIdx].focusedLeafID = nextLeaf
                }
                save()
                return detached
            }
        }

        let paneIDs = tab.rootNode.allTerminalPaneIDs
        closeTab(tab.id)
        return paneIDs
    }

    /// Closes a tab into the Cmd+Shift+T trash queue WITHOUT killing its zmx sessions immediately!
    public func closeTab(_ tabID: String) {
        guard let idx = state.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = state.tabs.remove(at: idx)
        let paneIDs = tab.rootNode.allTerminalPaneIDs
        let paneMetas = paneIDs.compactMap { state.panes.removeValue(forKey: $0) }
        state.closedTabs.insert(ClosedTabEntry(tab: tab, panes: paneMetas), at: 0)
        if state.closedTabs.count > 25 {
            let overflow = state.closedTabs.removeLast()
            for p in overflow.panes {
                ZmxSessionManager.shared.killSession(p.zmxSessionName)
            }
        }

        if state.activeTabID == tabID {
            let remainingInSpace = tabs(in: state.activeSpaceID)
            if let next = remainingInSpace.last {
                state.activeTabID = next.id
            } else {
                _ = createTab(in: state.activeSpaceID)
            }
        }
        save()
    }

    /// Reopens the most recently closed tab (Cmd+Shift+T), reattaching its live zmx sessions!
    @discardableResult
    public func reopenLastClosedTab() -> WorkspaceTab? {
        guard !state.closedTabs.isEmpty else { return nil }
        let entry = state.closedTabs.removeFirst()
        for pane in entry.panes {
            state.panes[pane.id] = pane
        }
        state.tabs.append(entry.tab)
        state.activeSpaceID = entry.tab.spaceID
        state.activeTabID = entry.tab.id
        save()
        return entry.tab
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
