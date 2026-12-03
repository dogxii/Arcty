import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Arc × opencode-rune minimalist vertical sidebar.
/// Includes Spaces strip, Pinned & draggable Sessions, Blueprints, and Git Worktree management.
public struct SidebarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var theme: ThemeEngine
    @ObservedObject private var launcher = AgentLauncher.shared

    public var onNewTab: () -> Void
    public var onCreateSpace: () -> Void
    public var onRenameSpace: (String) -> Void
    public var onDeleteSpace: (String) -> Void
    public var onRenameTab: (String) -> Void
    public var onCloseTab: (String) -> Void
    public var onSaveBlueprint: (String) -> Void
    public var onCreateWorktree: (String) -> Void
    public var onRemoveWorktree: (String, GitWorktreeInfo) -> Void
    public var onSplitWithDirectory: (String) -> Void
    public var onNewAgentTab: (AgentCLI) -> Void = { _ in }

    @State private var draggedTabID: String?
    @State private var dropTargetTabID: String?
    @State private var worktrees: [GitWorktreeInfo] = []
    @State private var worktreeRepoRoot: String?
    @State private var worktreesExpanded: Bool = true
    @State private var blueprintsExpanded: Bool = true
    @Namespace private var selectionNamespace

    public init(
        store: WorkspaceStore = .shared,
        theme: ThemeEngine = .shared,
        onNewTab: @escaping () -> Void,
        onCreateSpace: @escaping () -> Void,
        onRenameSpace: @escaping (String) -> Void = { _ in },
        onDeleteSpace: @escaping (String) -> Void = { _ in },
        onRenameTab: @escaping (String) -> Void = { _ in },
        onCloseTab: @escaping (String) -> Void = { _ in },
        onSaveBlueprint: @escaping (String) -> Void = { _ in },
        onCreateWorktree: @escaping (String) -> Void = { _ in },
        onRemoveWorktree: @escaping (String, GitWorktreeInfo) -> Void = { _, _ in },
        onSplitWithDirectory: @escaping (String) -> Void = { _ in }
    ) {
        self.store = store
        self.theme = theme
        self.onNewTab = onNewTab
        self.onCreateSpace = onCreateSpace
        self.onRenameSpace = onRenameSpace
        self.onDeleteSpace = onDeleteSpace
        self.onRenameTab = onRenameTab
        self.onCloseTab = onCloseTab
        self.onSaveBlueprint = onSaveBlueprint
        self.onCreateWorktree = onCreateWorktree
        self.onRemoveWorktree = onRemoveWorktree
        self.onSplitWithDirectory = onSplitWithDirectory
    }

    private var currentSpaceTabs: [WorkspaceTab] {
        store.tabs(in: store.state.activeSpaceID)
    }

    private var pinnedTabs: [WorkspaceTab] {
        currentSpaceTabs.filter(\.isPinned)
    }

    private var regularTabs: [WorkspaceTab] {
        currentSpaceTabs.filter { !$0.isPinned }
    }

    private var activeCwdKey: String {
        let activeCwd = store.focusedTerminalPane()?.cwd ?? ""
        return "\(store.state.activeSpaceID)|\(store.state.activeTabID ?? "")|\(activeCwd)"
    }

    public var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            spacesStrip(palette: p)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !pinnedTabs.isEmpty {
                        groupHeader("Pinned", palette: p)
                        ForEach(pinnedTabs) { tab in
                            draggableTabRow(tab, palette: p)
                        }
                        Spacer().frame(height: 8)
                    }

                    ForEach(regularTabs) { tab in
                        draggableTabRow(tab, palette: p)
                    }
                    newTabRow(palette: p)

                    // Worktrees of the active repo. A repo with only its main checkout would just
                    // repeat the current tab, so the group appears once a second worktree exists;
                    // new ones are created from the Sessions menu / Omnibar (⌥⌘N).
                    if let repoRoot = worktreeRepoRoot, worktrees.count > 1 {
                        groupHeader("Worktrees", expanded: $worktreesExpanded, palette: p) {
                            onCreateWorktree(repoRoot)
                        }
                        if worktreesExpanded {
                            ForEach(worktrees) { wt in
                                worktreeRow(wt, repoRoot: repoRoot, palette: p)
                            }
                        }
                    }

                    if !store.blueprints.isEmpty {
                        groupHeader("Blueprints", expanded: $blueprintsExpanded, palette: p)
                        if blueprintsExpanded {
                            ForEach(store.blueprints) { bp in
                                blueprintRow(bp, palette: p)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 12)
                .animation(DS.spring, value: store.state.activeTabID)
            }

            footer(palette: p)
        }
        .onAppear { refreshWorktrees() }
        .onChange(of: activeCwdKey) { _, _ in refreshWorktrees() }
    }

    // MARK: - Pieces

    private func spacesStrip(palette p: ThemeEngine.Palette) -> some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(store.state.spaces) { space in
                        let isSelected = space.id == store.state.activeSpaceID
                        Button {
                            withAnimation(DS.spring) { store.selectSpace(space.id) }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill((NSColor(hex: space.accentHex) ?? p.accent).swiftUIColor)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: (NSColor(hex: space.accentHex) ?? p.accent).swiftUIColor.opacity(isSelected ? 0.6 : 0), radius: 3)
                                Text(space.name)
                                    .font(DS.ui(12.5, isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundColor(isSelected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(p.surfaceSelected.swiftUIColor)
                                        .matchedGeometryEffect(id: "space-selection", in: selectionNamespace)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .contextMenu {
                            Button("Rename Space…") {
                                onRenameSpace(space.id)
                            }
                            Menu("Color") {
                                ForEach(WorkspaceStore.spaceColors, id: \.hex) { swatch in
                                    Button {
                                        withAnimation(DS.ease) { store.setSpaceColor(spaceID: space.id, hex: swatch.hex) }
                                    } label: {
                                        if swatch.hex.caseInsensitiveCompare(space.accentHex) == .orderedSame {
                                            Label(swatch.name, systemImage: "checkmark")
                                        } else {
                                            Text(swatch.name)
                                        }
                                    }
                                }
                            }
                            if store.state.spaces.count > 1 {
                                Divider()
                                Button("Delete Space…", role: .destructive) {
                                    onDeleteSpace(space.id)
                                }
                            }
                        }
                    }
                }
            }

            Button(action: onCreateSpace) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(GhostButtonStyle(palette: p))
            .help("New Space from Folder… (⇧⌘N)")
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func newTabRow(palette p: ThemeEngine.Palette) -> some View {
        NewTabRow(palette: p, agents: launcher.installed, action: onNewTab, launch: onNewAgentTab)
    }

    /// Group label in sentence case (PawKit: no tracked caps, no dividers). Optional disclosure
    /// and "+" action.
    private func groupHeader(
        _ title: String,
        expanded: Binding<Bool>? = nil,
        palette p: ThemeEngine.Palette,
        onAdd: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(DS.ease) { expanded?.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(DS.groupLabel)
                        .foregroundColor(p.textMuted.swiftUIColor)
                    if let expanded {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(p.textMuted.swiftUIColor)
                            .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(expanded == nil)

            Spacer(minLength: 4)

            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(GhostButtonStyle(palette: p))
                .help("New Git Worktree… (⌥⌘N)")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.top, 14)
        .padding(.bottom, 2)
    }

    /// Only says something when there is something to say.
    @ViewBuilder
    private func footer(palette p: ThemeEngine.Palette) -> some View {
        let zmxMissing = ZmxSessionManager.shared.executablePath == nil
        if !store.state.closedTabs.isEmpty || zmxMissing {
            HStack(spacing: 8) {
                if !store.state.closedTabs.isEmpty {
                    Button {
                        _ = store.reopenLastClosedTab()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 11, weight: .medium))
                            Text(verbatim: store.state.closedTabs.count == 1
                                 ? "Reopen closed tab"
                                 : "Reopen closed tab (\(store.state.closedTabs.count))")
                                .font(DS.ui(12))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                    }
                    .buttonStyle(GhostButtonStyle(palette: p))
                    .help("Reopen Closed Tab (⇧⌘T)")
                } else {
                    Label("zmx not found — sessions end when Arcty quits", systemImage: "exclamationmark.triangle.fill")
                        .font(DS.ui(11.5))
                        .foregroundColor(p.amberWaiting.swiftUIColor)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func draggableTabRow(_ tab: WorkspaceTab, palette p: ThemeEngine.Palette) -> some View {
        VStack(spacing: 0) {
            if dropTargetTabID == tab.id && draggedTabID != tab.id {
                Capsule()
                    .fill(p.accent.swiftUIColor)
                    .frame(height: 2)
                    .padding(.horizontal, 8)
            }
            SidebarTabRow(
                tab: tab,
                store: store,
                palette: p,
                selectionNamespace: selectionNamespace,
                onRename: { onRenameTab(tab.id) },
                onClose: { onCloseTab(tab.id) },
                onSaveBlueprint: { onSaveBlueprint(tab.id) }
            )
            .opacity(draggedTabID == tab.id ? 0.45 : 1.0)
            .onDrag {
                draggedTabID = tab.id
                return NSItemProvider(object: tab.id as NSString)
            }
            .onDrop(
                of: [UTType.plainText],
                delegate: TabReorderDropDelegate(
                    targetTabID: tab.id,
                    draggedTabID: $draggedTabID,
                    dropTargetTabID: $dropTargetTabID,
                    onMove: { src, dst in
                        store.moveTab(sourceID: src, beforeTargetID: dst)
                    }
                )
            )
        }
    }

    @ViewBuilder
    private func worktreeRow(_ wt: GitWorktreeInfo, repoRoot: String, palette p: ThemeEngine.Palette) -> some View {
        let isOpen = isWorktreeOpenInSpace(wt.path)
        HoverRow(palette: p) {
            _ = store.openOrFocusWorktree(path: wt.path, branch: wt.branch)
        } content: {
            HStack(spacing: 9) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(wt.isMain ? p.accent.swiftUIColor : p.textMuted.swiftUIColor)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(wt.branch)
                        .font(DS.ui(12.5, isOpen ? .medium : .regular))
                        .foregroundColor(isOpen ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(Self.lastComponent(wt.path))
                        .font(DS.ui(11))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if isOpen {
                    Circle()
                        .fill(p.greenRunning.swiftUIColor)
                        .frame(width: 5, height: 5)
                        .help("Open in this space")
                }
            }
        }
        .help(wt.isMain ? "\(wt.path) — main checkout" : wt.path)
        .contextMenu {
            Button("Open in New Tab") {
                _ = store.createTab(in: store.state.activeSpaceID, cwd: wt.path, title: wt.branch)
            }
            Button("Split Beside Active Pane") {
                onSplitWithDirectory(wt.path)
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: wt.path)])
            }
            if !wt.isMain {
                Divider()
                Button("Remove Worktree…", role: .destructive) {
                    onRemoveWorktree(repoRoot, wt)
                }
            }
        }
    }

    @ViewBuilder
    private func blueprintRow(_ bp: SplitBlueprint, palette p: ThemeEngine.Palette) -> some View {
        HoverRow(palette: p) {
            _ = store.launchBlueprint(bp)
        } content: {
            HStack(spacing: 9) {
                Image(systemName: "square.split.2x2")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(p.textMuted.swiftUIColor)
                    .frame(width: 16)
                Text(bp.name)
                    .font(DS.ui(12.5))
                    .foregroundColor(p.textSecondary.swiftUIColor)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: "\(bp.root.paneCount) panes")
                    .font(DS.ui(11))
                    .foregroundColor(p.textMuted.swiftUIColor)
            }
        }
        .contextMenu {
            Button("Launch Blueprint") {
                _ = store.launchBlueprint(bp)
            }
            Divider()
            Button("Delete Blueprint", role: .destructive) {
                store.deleteBlueprint(id: bp.id)
            }
        }
    }

    private static func lastComponent(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private func isWorktreeOpenInSpace(_ path: String) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        for tab in currentSpaceTabs {
            for paneID in tab.rootNode.allTerminalPaneIDs {
                if let cwd = store.state.panes[paneID]?.cwd {
                    let paneStd = URL(fileURLWithPath: cwd).standardizedFileURL.path
                    if paneStd == std || paneStd.hasPrefix(std + "/") {
                        return true
                    }
                }
            }
        }
        return false
    }

    private func refreshWorktrees() {
        var candidates: [String] = []
        if let cwd = store.focusedTerminalPane()?.cwd {
            candidates.append(cwd)
        }
        if let rootDir = store.state.spaces.first(where: { $0.id == store.state.activeSpaceID })?.rootDirectory {
            candidates.append(rootDir)
        }
        for tab in currentSpaceTabs {
            for paneID in tab.rootNode.allTerminalPaneIDs {
                if let cwd = store.state.panes[paneID]?.cwd, !candidates.contains(cwd) {
                    candidates.append(cwd)
                }
            }
        }

        let candidateDirs = candidates
        DispatchQueue.global(qos: .utility).async {
            for dir in candidateDirs {
                if let root = GitWorktreeService.repoRoot(for: dir) {
                    let list = GitWorktreeService.listWorktrees(for: root)
                    if !list.isEmpty {
                        DispatchQueue.main.async {
                            self.worktreeRepoRoot = root
                            self.worktrees = list
                        }
                        return
                    }
                }
            }
            DispatchQueue.main.async {
                self.worktreeRepoRoot = nil
                self.worktrees = []
            }
        }
    }
}

private struct TabReorderDropDelegate: DropDelegate {
    let targetTabID: String
    @Binding var draggedTabID: String?
    @Binding var dropTargetTabID: String?
    let onMove: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        if draggedTabID != targetTabID {
            dropTargetTabID = targetTabID
        }
    }

    func dropExited(info: DropInfo) {
        if dropTargetTabID == targetTabID {
            dropTargetTabID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggedTabID = nil
            dropTargetTabID = nil
        }
        if let src = draggedTabID, src != targetTabID {
            onMove(src, targetTabID)
            return true
        }
        return false
    }
}

/// Row with PawKit hover fill and press squish; the whole row is the hit target.
private struct HoverRow<Content: View>: View {
    let palette: ThemeEngine.Palette
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(minHeight: 30)
                .background(
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(hovering ? palette.surfaceHover.swiftUIColor : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .onHover { hovering = $0 }
        .animation(DS.quickEase, value: hovering)
    }
}

/// Arc-style "+ New Tab" row closing the tab list. On hover it offers the installed agents:
/// one click opens a new tab already running Claude / Codex / ….
private struct NewTabRow: View {
    let palette: ThemeEngine.Palette
    let agents: [AgentCLI]
    let action: () -> Void
    let launch: (AgentCLI) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 9) {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 24)
                    Text("New Tab")
                        .font(DS.ui(13))
                    Spacer(minLength: 4)
                    if hovering && agents.isEmpty {
                        KeyCap(text: "⌘T", palette: palette)
                            .transition(.opacity)
                    }
                }
                .foregroundColor(hovering ? palette.textSecondary.swiftUIColor : palette.textMuted.swiftUIColor)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .help("New Tab (⌘T)")

            if hovering {
                HStack(spacing: 3) {
                    ForEach(Array(agents.prefix(5).enumerated()), id: \.element) { idx, agent in
                        AgentLaunchButton(agent: agent, palette: palette) { launch(agent) }
                            .transition(.scale(scale: 0.5).combined(with: .opacity)
                                .animation(DS.spring.delay(Double(idx) * 0.03)))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.trailing, -4)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                .fill(hovering ? palette.surfaceHover.swiftUIColor : .clear)
        )
        .onHover { h in withAnimation(DS.spring) { hovering = h } }
        .contextMenu {
            Button("New Tab", action: action)
            if !agents.isEmpty {
                Divider()
                ForEach(agents, id: \.self) { agent in
                    Button("New \(agent.displayName) Tab") { launch(agent) }
                }
            }
        }
    }
}

/// Agent avatar that lifts on hover; starts a new tab running that agent.
struct AgentLaunchButton: View {
    let agent: AgentCLI
    let palette: ThemeEngine.Palette
    var size: CGFloat = 20
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            AgentGlyph(agent: agent, size: size)
                .shadow(color: Color(nsColor: AgentMark.tint(agent)).opacity(hovering ? 0.55 : 0), radius: 6, y: 2)
                .scaleEffect(hovering ? 1.12 : 1)
                .offset(y: hovering ? -1 : 0)
                .frame(width: size + 6, height: size + 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .onHover { h in withAnimation(DS.spring) { hovering = h } }
        .help("New \(agent.displayName) tab")
    }
}

private struct SidebarTabRow: View {
    let tab: WorkspaceTab
    @ObservedObject var store: WorkspaceStore
    let palette: ThemeEngine.Palette
    let selectionNamespace: Namespace.ID
    var onRename: () -> Void
    var onClose: () -> Void
    var onSaveBlueprint: () -> Void

    @State private var isHovered = false

    private var isSelected: Bool {
        store.state.activeTabID == tab.id
    }

    private var primaryPane: PaneMetadata? {
        store.primaryPane(of: tab)
    }

    private var displayTitle: String {
        store.displayTitle(for: tab)
    }

    /// Panes listed under the row: only for split tabs running at least one agent, where
    /// "which Claude is which" matters.
    private var nestedPanes: [PaneMetadata] {
        let panes = tab.rootNode.allTerminalPaneIDs.compactMap { store.state.panes[$0] }
        guard panes.count > 1, panes.contains(where: { $0.agentCLI != .none }) else { return [] }
        return panes
    }

    private var activity: PaneActivity {
        store.aggregateActivity(of: tab)
    }

    /// Second line. Agent tab: status and Claude's topic ("Needs input · Fix login bug").
    /// Shell tab: git branch and the job currently running (e.g. "npm").
    private var subtitle: String? {
        guard let pane = primaryPane else { return nil }
        if nestedPanes.isEmpty, pane.agentCLI != .none {
            var parts: [String] = []
            switch pane.activity {
            case .waiting: parts.append("Needs input")
            case .finished: parts.append("Done")
            default: break
            }
            if let topic = pane.agentTopic { parts.append(topic) }
            if parts.isEmpty { parts.append(pane.agentCLI.displayName) }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = []
        if let branch = pane.gitBranch, !branch.isEmpty { parts.append(branch) }
        if pane.agentCLI == .none, let job = pane.runningCommand { parts.append(job) }
        if tab.customTitle != nil { parts.insert(WorkspaceStore.folderLabel(for: pane.cwd), at: 0) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainRow
            if !nestedPanes.isEmpty {
                let names = store.paneNames(in: tab)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(nestedPanes) { pane in
                        nestedPaneRow(pane, name: names[pane.id] ?? pane.displayName)
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private func nestedPaneRow(_ pane: PaneMetadata, name: String) -> some View {
        let focusedPaneID: String? = {
            guard isSelected, case .terminal(let id) = tab.rootNode.content(forLeafID: tab.focusedLeafID) else { return nil }
            return id
        }()
        let isFocused = focusedPaneID == pane.id
        var detail = pane.agentTopic ?? ""
        switch pane.activity {
        case .waiting: detail = detail.isEmpty ? "Needs input" : "Needs input · \(detail)"
        case .finished: detail = detail.isEmpty ? "Done" : "Done · \(detail)"
        default: break
        }
        return HStack(spacing: 7) {
            Group {
                if pane.agentCLI != .none {
                    AgentAvatar(agent: pane.agentCLI, activity: pane.activity, size: 13, palette: palette)
                } else {
                    Circle()
                        .fill(pane.activity.dotColor(palette))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 24)
            Text(name)
                .font(DS.ui(12, isFocused ? .semibold : .regular))
                .foregroundColor(isFocused ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .layoutPriority(1)
            if !detail.isEmpty {
                Text(detail)
                    .font(DS.ui(12))
                    .foregroundColor(Self.detailColor(pane.activity, palette: palette))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(height: 24)
        .contentShape(Rectangle())
        .onTapGesture { store.focusPane(pane.id) }
        .help("\(name) — \(WorkspaceStore.folderLabel(for: pane.cwd))")
    }

    static func detailColor(_ activity: PaneActivity, palette: ThemeEngine.Palette) -> Color {
        switch activity {
        case .waiting: return palette.amberWaiting.swiftUIColor
        case .finished: return palette.accent.swiftUIColor
        default: return palette.textMuted.swiftUIColor
        }
    }

    private var mainRow: some View {
        HStack(spacing: 9) {
            statusIndicator
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(displayTitle)
                    .font(DS.ui(13, isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .lineLimit(1)

                if let subtitle {
                    Text(subtitle)
                        .font(DS.ui(11.5))
                        .foregroundColor(nestedPanes.isEmpty ? Self.detailColor(primaryPane?.activity ?? .idle, palette: palette) : palette.textMuted.swiftUIColor)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isHovered && !tab.isPinned {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(GhostButtonStyle(palette: palette, cornerRadius: 5))
                .help("Close Tab")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                    .fill(palette.surfaceSelected.swiftUIColor)
                    .matchedGeometryEffect(id: "tab-selection", in: selectionNamespace)
            } else if isHovered {
                RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                    .fill(palette.surfaceHover.swiftUIColor)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(DS.spring) { store.selectTab(tab.id) }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { onRename() })
        .onHover { hovering in
            withAnimation(DS.quickEase) { isHovered = hovering }
        }
        .help("Double-click to rename")
        .contextMenu {
            Button("Rename Tab…", action: onRename)
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") {
                store.togglePin(tabID: tab.id)
            }
            Button("Duplicate Tab") {
                store.duplicateTab(tabID: tab.id)
            }
            Button("Save Layout as Blueprint…") {
                onSaveBlueprint()
            }
            Divider()
            Button("Close Tab", role: .destructive, action: onClose)
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if let agent = primaryAgent {
            AgentAvatar(agent: agent, activity: activity, size: 18, palette: palette)
                .help(activity == .waiting ? "Waiting for your input" : activity == .finished ? "Finished while you were away" : activity == .working ? "Working" : agent.displayName)
        } else {
            plainIndicator
        }
    }

    /// The agent the row is "about": the focused pane's agent, else the first agent in the tab.
    private var primaryAgent: AgentCLI? {
        if let a = primaryPane?.agentCLI, a != .none { return a }
        return tab.rootNode.allTerminalPaneIDs.lazy.compactMap { store.state.panes[$0]?.agentCLI }.first { $0 != .none }
    }

    @ViewBuilder
    private var plainIndicator: some View {
        switch activity {
        case .waiting, .finished, .working:
            Circle()
                .fill(activity.dotColor(palette))
                .frame(width: 7, height: 7)
                .help(activity == .waiting ? "Waiting for your input" : activity == .finished ? "Finished while you were away" : "Working")
        case .busy, .idle:
            Image(systemName: tab.isPinned ? "pin" : "terminal")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(isSelected ? palette.textSecondary.swiftUIColor : palette.textMuted.swiftUIColor)
        }
    }
}

extension PaneActivity {
    /// Status dot colour shared by sidebar, top bar and pane headers.
    func dotColor(_ palette: ThemeEngine.Palette) -> Color {
        Color(nsColor: PaneHeaderView.dotColor(self, palette: palette))
    }
}
