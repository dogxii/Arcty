import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Arc × opencode-rune minimalist vertical sidebar.
/// Includes Spaces strip, Pinned & draggable Sessions, Blueprints, and Git Worktree management.
public struct SidebarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var theme: ThemeEngine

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

    @State private var draggedTabID: String?
    @State private var dropTargetTabID: String?
    @State private var worktrees: [GitWorktreeInfo] = []
    @State private var worktreeRepoRoot: String?
    @State private var worktreesExpanded: Bool = true
    @State private var blueprintsExpanded: Bool = true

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
            // Spaces Selector Strip
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(store.state.spaces) { space in
                            let isSelected = space.id == store.state.activeSpaceID
                            Button {
                                store.selectSpace(space.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill((NSColor(hex: space.accentHex) ?? p.accent).swiftUIColor)
                                        .frame(width: 6, height: 6)
                                    Text(space.name)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundColor(isSelected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(isSelected ? p.surfaceSelected.swiftUIColor : Color.clear)
                                .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rename Space…") {
                                    onRenameSpace(space.id)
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
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("New Space from Folder / Git Worktree")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Rectangle()
                .fill(p.hairlineBorder.swiftUIColor)
                .frame(height: 1)

            // Scrollable Sections: Pinned + Sessions + Worktrees + Blueprints
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if !pinnedTabs.isEmpty {
                        sectionHeader("PINNED", palette: p)
                        ForEach(pinnedTabs) { tab in
                            draggableTabRow(tab, palette: p)
                        }
                        Spacer().frame(height: 10)
                    }

                    HStack {
                        sectionHeader("SESSIONS", palette: p)
                        Spacer()
                        Button(action: onNewTab) {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("New")
                                    .font(.system(size: 10, design: .monospaced))
                            }
                            .foregroundColor(p.textSecondary.swiftUIColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(p.surfaceHover.swiftUIColor.opacity(0.6))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .help("New Terminal Tab (⌘T)")
                    }
                    .padding(.trailing, 4)

                    ForEach(regularTabs) { tab in
                        draggableTabRow(tab, palette: p)
                    }

                    // Git Worktrees Section (auto-discovered for active repo)
                    if let repoRoot = worktreeRepoRoot, !worktrees.isEmpty {
                        Spacer().frame(height: 12)
                        HStack(spacing: 4) {
                            Button {
                                worktreesExpanded.toggle()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: worktreesExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundColor(p.textMuted.swiftUIColor)
                                    Text("WORKTREES (\(worktrees.count))")
                                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                        .tracking(0.6)
                                        .foregroundColor(p.textMuted.swiftUIColor)
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button {
                                onCreateWorktree(repoRoot)
                            } label: {
                                HStack(spacing: 2) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("WT")
                                        .font(.system(size: 9.5, design: .monospaced))
                                }
                                .foregroundColor(p.textSecondary.swiftUIColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(p.surfaceHover.swiftUIColor.opacity(0.6))
                                .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                            .help("Create Git Worktree Branch")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)

                        if worktreesExpanded {
                            ForEach(worktrees) { wt in
                                worktreeRow(wt, repoRoot: repoRoot, palette: p)
                            }
                        }
                    }

                    // Saved Split Blueprints Section
                    if !store.blueprints.isEmpty {
                        Spacer().frame(height: 12)
                        Button {
                            blueprintsExpanded.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: blueprintsExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(p.textMuted.swiftUIColor)
                                Text("BLUEPRINTS (\(store.blueprints.count))")
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .tracking(0.6)
                                    .foregroundColor(p.textMuted.swiftUIColor)
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)

                        if blueprintsExpanded {
                            ForEach(store.blueprints) { bp in
                                blueprintRow(bp, palette: p)
                            }
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
            }

            Rectangle()
                .fill(p.hairlineBorder.swiftUIColor)
                .frame(height: 1)

            // Bottom Footer: Cmd+Shift+T Trash & zmx indicator
            HStack(spacing: 8) {
                if !store.state.closedTabs.isEmpty {
                    Button {
                        _ = store.reopenLastClosedTab()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10))
                            Text("Reopen (\(store.state.closedTabs.count))")
                                .font(.system(size: 10, design: .monospaced))
                        }
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(p.surfaceHover.swiftUIColor)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("Reopen Closed Tab (⇧⌘T)")
                } else {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(ZmxSessionManager.shared.executablePath != nil ? p.greenRunning.swiftUIColor : p.amberWaiting.swiftUIColor)
                            .frame(width: 5, height: 5)
                        Text(ZmxSessionManager.shared.executablePath != nil ? "zmx persistent" : "ephemeral")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(p.textMuted.swiftUIColor)
                    }
                }
                Spacer()
                Text("⌘T")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(p.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(p.surfaceBase.swiftUIColor)
        .onAppear { refreshWorktrees() }
        .onChange(of: activeCwdKey) { _, _ in refreshWorktrees() }
    }

    @ViewBuilder
    private func draggableTabRow(_ tab: WorkspaceTab, palette p: ThemeEngine.Palette) -> some View {
        VStack(spacing: 0) {
            if dropTargetTabID == tab.id && draggedTabID != tab.id {
                Rectangle()
                    .fill(p.accent.swiftUIColor)
                    .frame(height: 2)
                    .cornerRadius(1)
                    .padding(.horizontal, 6)
            }
            SidebarTabRow(
                tab: tab,
                store: store,
                palette: p,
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
        Button {
            _ = store.openOrFocusWorktree(path: wt.path, branch: wt.branch)
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(isOpen ? p.greenRunning.swiftUIColor : p.textMuted.swiftUIColor.opacity(0.4))
                    .frame(width: 5, height: 5)
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 10))
                    .foregroundColor(wt.isMain ? p.accent.swiftUIColor : p.textMuted.swiftUIColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(wt.branch)
                        .font(.system(size: 11, weight: isOpen ? .medium : .regular, design: .monospaced))
                        .foregroundColor(isOpen ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                        .lineLimit(1)
                    Text(URL(fileURLWithPath: wt.path).lastPathComponent)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if wt.isMain {
                    Text("main")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(p.hairlineBorder.swiftUIColor, lineWidth: 1)
                        )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        Button {
            _ = store.launchBlueprint(bp)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "square.split.2x2")
                    .font(.system(size: 10.5))
                    .foregroundColor(p.accent.swiftUIColor)
                Text(bp.name)
                    .font(.system(size: 11.5))
                    .foregroundColor(p.textSecondary.swiftUIColor)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(bp.root.paneCount)p")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(p.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private func sectionHeader(_ title: String, palette: ThemeEngine.Palette) -> some View {
        Text(title)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .tracking(0.6)
            .foregroundColor(palette.textMuted.swiftUIColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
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

private struct SidebarTabRow: View {
    let tab: WorkspaceTab
    @ObservedObject var store: WorkspaceStore
    let palette: ThemeEngine.Palette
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

    private var splitCount: Int {
        tab.rootNode.allLeafIDs.count
    }

    private var displayTitle: String {
        store.displayTitle(for: tab)
    }

    /// Second line: git branch and, for plain shells, the job currently running (e.g. "npm").
    private var subtitle: String? {
        guard let pane = primaryPane else { return nil }
        var parts: [String] = []
        if let branch = pane.gitBranch, !branch.isEmpty { parts.append(branch) }
        if pane.agentCLI == .none, let job = pane.runningCommand { parts.append(job) }
        if tab.customTitle != nil { parts.insert(WorkspaceStore.folderLabel(for: pane.cwd), at: 0) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            // Crisp 2px Arc / opencode-rune active accent pill
            RoundedRectangle(cornerRadius: 1)
                .fill(isSelected ? palette.accent.swiftUIColor : Color.clear)
                .frame(width: 2, height: 16)

            statusIndicator

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(displayTitle)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                        .lineLimit(1)

                    if let agent = primaryPane?.agentCLI, agent != .none {
                        Text(agent.rawValue)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundColor(palette.accent.swiftUIColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(palette.accent.swiftUIColor.opacity(0.15))
                            .cornerRadius(3)
                    }
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(palette.textMuted.swiftUIColor)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if splitCount > 1 && !isHovered {
                Text("\(splitCount)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(palette.textMuted.swiftUIColor)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(palette.hairlineBorder.swiftUIColor, lineWidth: 1)
                    )
            }

            if isHovered {
                Button {
                    store.togglePin(tabID: tab.id)
                } label: {
                    Image(systemName: tab.isPinned ? "pin.slash" : "pin")
                        .font(.system(size: 10))
                        .foregroundColor(palette.textMuted.swiftUIColor)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)

                if !tab.isPinned {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10))
                            .foregroundColor(palette.textMuted.swiftUIColor)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? palette.surfaceSelected.swiftUIColor : (isHovered ? palette.surfaceHover.swiftUIColor.opacity(0.6) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectTab(tab.id)
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { onRename() })
        .onHover { hovering in
            isHovered = hovering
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
        let state = primaryPane?.agentState ?? .idle
        switch state {
        case .waitingForInput:
            Circle()
                .fill(palette.amberWaiting.swiftUIColor)
                .frame(width: 7, height: 7)
                .shadow(color: palette.amberWaiting.swiftUIColor.opacity(0.8), radius: 3)
        case .running:
            Circle()
                .fill(palette.greenRunning.swiftUIColor)
                .frame(width: 6, height: 6)
        case .idle:
            Image(systemName: "terminal")
                .font(.system(size: 10.5))
                .foregroundColor(isSelected ? palette.accent.swiftUIColor : palette.textMuted.swiftUIColor)
                .frame(width: 12)
        }
    }
}
