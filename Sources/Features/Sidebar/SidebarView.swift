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
    @AppStorage("sidebar.worktreesExpanded") private var worktreesExpanded: Bool = false
    @AppStorage("sidebar.spacesAsList") private var spacesAsList: Bool = false
    @State private var blueprintsExpanded: Bool = true
    @Namespace private var selectionNamespace
    /// The spaces strip: all of it, and the part on screen ("+" becomes a menu when they differ).
    @State private var spacesContentWidth: CGFloat = 0
    @State private var spacesVisibleWidth: CGFloat = 0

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
            if spacesAsList {
                spacesList(palette: p)
            } else {
                spacesStrip(palette: p)
            }

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: DS.Sidebar.rowSpacing) {
                    if !pinnedTabs.isEmpty {
                        groupHeader("Pinned", palette: p)
                        ForEach(pinnedTabs) { tab in
                            draggableTabRow(tab, palette: p)
                        }
                        Spacer().frame(height: DS.Sidebar.sectionSpacing - 2 * DS.Sidebar.rowSpacing)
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
                .padding(.horizontal, DS.Sidebar.inset)
                .padding(.bottom, DS.Space.lg)
                .animation(DS.spring, value: store.state.activeTabID)
            }

            footer(palette: p)
        }
        .onAppear { refreshWorktrees() }
        .onChange(of: activeCwdKey) { _, _ in refreshWorktrees() }
    }

    // MARK: - Pieces

    /// Spaces across the top, scrolling sideways when there are more than fit. "+" makes a new
    /// space while they all fit; once some are scrolled out of sight it opens a menu of every
    /// space (the current one checked) with New Space at the bottom. Both "+" are the same
    /// size, so switching never changes the strip's width.
    private func spacesStrip(palette p: ThemeEngine.Palette) -> some View {
        HStack(spacing: DS.Space.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.xxs) {
                    ForEach(store.state.spaces) { space in spacePill(space, palette: p) }
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { spacesContentWidth = $0 }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { spacesVisibleWidth = $0 }
            if spacesContentWidth > spacesVisibleWidth + 0.5 {
                spacesMenu(palette: p)
            } else {
                newSpaceButton(palette: p)
            }
        }
        // Top flush with the terminal card; "+" in the rows' trailing column.
        .padding(.leading, DS.Sidebar.inset)
        .padding(.trailing, DS.Sidebar.inset + DS.Sidebar.rowPadding)
        .padding(.bottom, DS.Space.md)
    }

    /// Vertical Spaces list ("one row per space") for direct one-click switching without horizontal
    /// scrolling. The trailing "+" opens a small menu to add a space or switch back to the strip.
    private func spacesList(palette p: ThemeEngine.Palette) -> some View {
        VStack(alignment: .leading, spacing: DS.Sidebar.rowSpacing) {
            HStack(spacing: DS.Space.xs) {
                Text("Spaces")
                    .font(DS.groupLabel)
                    .foregroundColor(p.textMuted.swiftUIColor)
                Spacer(minLength: DS.Space.xs)
                Button {
                    SpacesMenu.showListMenu(
                        newSpace: onCreateSpace,
                        toggleLayout: { withAnimation(DS.spring) { spacesAsList = false } }
                    )
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: DS.Sidebar.iconColumn, height: DS.Sidebar.iconColumn)
                }
                .buttonStyle(GhostButtonStyle(palette: p))
                .help("New Space, Switch Spaces Layout")
                .accessibilityLabel("Spaces")
            }
            .padding(.horizontal, DS.Sidebar.rowPadding)
            .frame(height: DS.Sidebar.sectionHeaderHeight)

            let rows = VStack(alignment: .leading, spacing: DS.Sidebar.rowSpacing) {
                ForEach(store.state.spaces) { space in
                    SpaceListRow(
                        space: space,
                        isSelected: space.id == store.state.activeSpaceID,
                        color: spaceColor(space, p),
                        palette: p,
                        selectionNamespace: selectionNamespace,
                        select: { withAnimation(DS.spring) { store.selectSpace(space.id) } }
                    )
                    .contextMenu { spaceActions(space) }
                }
            }
            if store.state.spaces.count > 6 {
                ScrollView(.vertical, showsIndicators: false) { rows }
                    .frame(maxHeight: 180)
            } else {
                rows
            }

            Rectangle()
                .fill(p.hairlineBorder.swiftUIColor)
                .frame(height: 1)
                .padding(.horizontal, DS.Sidebar.rowPadding)
                .padding(.top, DS.Space.sm)
                .padding(.bottom, DS.Space.xs)
        }
        .padding(.horizontal, DS.Sidebar.inset)
        .padding(.bottom, DS.Space.xs)
    }

    private func spaceColor(_ space: Space, _ p: ThemeEngine.Palette) -> Color {
        (NSColor(hex: space.accentHex) ?? p.accent).swiftUIColor
    }

    private func spacePill(_ space: Space, palette p: ThemeEngine.Palette) -> some View {
        let isSelected = space.id == store.state.activeSpaceID
        return Button {
            withAnimation(DS.spring) { store.selectSpace(space.id) }
        } label: {
            // Padding 16 puts the first dot on the rows' icon column (x = 28).
            HStack(spacing: DS.Space.md) {
                Circle()
                    .fill(spaceColor(space, p))
                    .frame(width: 8, height: 8)
                    .shadow(color: spaceColor(space, p).opacity(isSelected ? 0.6 : 0), radius: 3)
                Text(space.name)
                    .font(DS.ui(DS.Text.body, isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
            .padding(.horizontal, DS.Space.xl)
            .frame(height: DS.Sidebar.sectionHeaderHeight)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(p.surfaceSelected.swiftUIColor)
                        .matchedGeometryEffect(id: "space-selection", in: selectionNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .contextMenu { spaceActions(space) }
    }

    private func newSpaceButton(palette p: ThemeEngine.Palette) -> some View {
        Button(action: onCreateSpace) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .frame(width: DS.Sidebar.iconColumn, height: DS.Sidebar.iconColumn)
        }
        .buttonStyle(GhostButtonStyle(palette: p))
        .contextMenu {
            Button("New Space from Folder…", action: onCreateSpace)
            Divider()
            Button("Show Spaces as List") {
                withAnimation(DS.spring) { spacesAsList = true }
            }
        }
        .help("New Space from Folder… (⇧⌘N)")
        .accessibilityLabel("New Space from Folder")
    }

    /// "+" when some spaces are scrolled out of sight: the same button, opening a menu of every
    /// space by name (the current one checked), then New Space and the layout toggle.
    private func spacesMenu(palette p: ThemeEngine.Palette) -> some View {
        Button {
            SpacesMenu.show(
                spaces: store.state.spaces,
                current: store.state.activeSpaceID,
                select: { id in withAnimation(DS.spring) { store.selectSpace(id) } },
                newSpace: onCreateSpace,
                toggleLayout: { withAnimation(DS.spring) { spacesAsList = true } }
            )
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .frame(width: DS.Sidebar.iconColumn, height: DS.Sidebar.iconColumn)
        }
        .buttonStyle(GhostButtonStyle(palette: p))
        .help("All Spaces, New Space, Layout")
        .accessibilityLabel("Spaces")
    }

    /// A colored dot for menus, which draw SF Symbols in one color.
    static func dot(_ hex: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            (NSColor(hex: hex) ?? .systemBlue).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    @ViewBuilder
    private func spaceActions(_ space: Space) -> some View {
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
            Divider()
            Button("Custom Color…") {
                SpaceColorPanel.shared.pick(initial: space.accentHex) { hex in
                    store.setSpaceColor(spaceID: space.id, hex: hex)
                }
            }
        }
        Divider()
        Button(spacesAsList ? "Show Spaces as Strip" : "Show Spaces as List") {
            withAnimation(DS.spring) { spacesAsList.toggle() }
        }
        if store.state.spaces.count > 1 {
            Divider()
            Button("Delete Space…", role: .destructive) {
                onDeleteSpace(space.id)
            }
        }
    }

    private func newTabRow(palette p: ThemeEngine.Palette) -> some View {
        NewTabRow(palette: p, agents: launcher.offered, action: onNewTab, launch: onNewAgentTab)
    }

    /// Group label in sentence case (PawKit: no tracked caps, no dividers). Optional disclosure
    /// and "+" action.
    private func groupHeader(
        _ title: String,
        expanded: Binding<Bool>? = nil,
        palette p: ThemeEngine.Palette,
        onAdd: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: DS.Space.xs) {
            Button {
                withAnimation(DS.ease) { expanded?.wrappedValue.toggle() }
            } label: {
                HStack(spacing: DS.Space.xs) {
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

            Spacer(minLength: DS.Space.xs)

            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: DS.Sidebar.trailingButton, height: DS.Sidebar.trailingButton)
                }
                .buttonStyle(GhostButtonStyle(palette: p))
                .frame(width: DS.Sidebar.iconColumn)
                .help("New Git Worktree… (⌥⌘N)")
                .accessibilityLabel("New Git Worktree")
            }
        }
        // Label on the icon column's left edge, "+" in the trailing column.
        .padding(.horizontal, DS.Sidebar.rowPadding)
        .frame(height: DS.Sidebar.sectionHeaderHeight)
        .padding(.top, DS.Sidebar.sectionSpacing - DS.Sidebar.rowSpacing)
    }

    /// Only says something when there is something to say: the zmx warning, a quiet update
    /// prompt when a newer version is available, and a brief "Reopen" right after a tab closes.
    @ViewBuilder
    private func footer(palette p: ThemeEngine.Palette) -> some View {
        let zmxMissing = ZmxSessionManager.shared.executablePath == nil
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if zmxMissing {
                Label("Tabs close when you quit Arcty. Reinstall Arcty to keep them running.", systemImage: "exclamationmark.triangle.fill")
                    .font(DS.ui(DS.Text.small))
                    .foregroundColor(p.amberWaiting.swiftUIColor)
                    .lineLimit(3)
                    .padding(.horizontal, DS.Sidebar.rowPadding)
            }
            UpdateFooterRow(palette: p)
            ReopenHint(closedAt: store.state.closedTabs.map(\.closedAt).max(), palette: p) {
                _ = store.reopenLastClosedTab()
            }
        }
        .padding(.horizontal, DS.Sidebar.inset)
        .padding(.vertical, zmxMissing ? DS.Space.md : DS.Space.xs)
    }

    @ViewBuilder
    private func draggableTabRow(_ tab: WorkspaceTab, palette p: ThemeEngine.Palette) -> some View {
        VStack(spacing: 0) {
            if dropTargetTabID == tab.id && draggedTabID != tab.id {
                Capsule()
                    .fill(p.accent.swiftUIColor)
                    .frame(height: 2)
                    .padding(.horizontal, DS.Sidebar.rowPadding)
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
            // One line: the branch is what you pick by; the folder is in the tooltip.
            HStack(spacing: DS.Sidebar.iconGap) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(wt.isMain ? p.accent.swiftUIColor : p.textMuted.swiftUIColor)
                    .frame(width: DS.Sidebar.iconColumn)
                Text(wt.branch)
                    .font(DS.ui(DS.Text.body, isOpen ? .medium : .regular))
                    .foregroundColor(isOpen ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if isOpen {
                    Circle()
                        .fill(p.greenRunning.swiftUIColor)
                        .frame(width: 6, height: 6)
                        .frame(width: DS.Sidebar.iconColumn)
                        .help("Open in this space")
                }
            }
        }
        .help(wt.isMain ? "\(Self.lastComponent(wt.path)) — main checkout\n\(wt.path)" : "\(Self.lastComponent(wt.path))\n\(wt.path)")
        .contextMenu {
            Button("Open in New Tab") {
                _ = store.createTab(in: store.state.activeSpaceID, cwd: wt.path, title: wt.branch)
            }
            Button("Open in Split") {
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
            HStack(spacing: DS.Sidebar.iconGap) {
                Image(systemName: "square.split.2x2")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(p.textMuted.swiftUIColor)
                    .frame(width: DS.Sidebar.iconColumn)
                Text(bp.name)
                    .font(DS.ui(DS.Text.body))
                    .foregroundColor(p.textSecondary.swiftUIColor)
                    .lineLimit(1)
                Spacer(minLength: DS.Space.xs)
                Text(verbatim: bp.root.paneCount == 1 ? "1 pane" : "\(bp.root.paneCount) panes")
                    .font(DS.ui(DS.Text.caption))
                    .foregroundColor(p.textMuted.swiftUIColor)
            }
        }
        .contextMenu {
            Button("Launch Blueprint") {
                _ = store.launchBlueprint(bp)
            }
            Divider()
            Button("Delete Blueprint…", role: .destructive) {
                confirmDeleteBlueprint(bp)
            }
        }
    }

    private func confirmDeleteBlueprint(_ bp: SplitBlueprint) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete Blueprint “\(bp.name)”?"
        alert.informativeText = "Tabs you opened from it stay open."
        alert.addButton(withTitle: "Delete Blueprint").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let store = store
        let done: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { store.deleteBlueprint(id: bp.id) }
        }
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(alert.runModal())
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
                .padding(.horizontal, DS.Sidebar.rowPadding)
                .frame(height: DS.Sidebar.rowHeight)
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
    /// `ARCTY_DEBUG_SHOW=newtab` starts hovered, for screenshots.
    @State private var hovering = ProcessInfo.processInfo.environment["ARCTY_DEBUG_SHOW"]?.contains("newtab") == true

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Button(action: action) {
                HStack(spacing: DS.Sidebar.iconGap) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: DS.Sidebar.iconColumn)
                    // On hover the agents take the room: "+" alone still opens a plain tab.
                    if !showsAgents {
                        Text("New Tab")
                            .font(DS.ui(DS.Text.body))
                            .transition(.opacity)
                        Spacer(minLength: DS.Space.xs)
                        if hovering {
                            KeyCap(text: "⌘T", palette: palette)
                                .transition(.opacity)
                        }
                    }
                }
                .foregroundColor(hovering ? palette.textSecondary.swiftUIColor : palette.textMuted.swiftUIColor)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .help("New Tab (⌘T)")

            if showsAgents {
                HorizontalWheelScroll {
                    HStack(spacing: DS.Space.xxs) {
                        ForEach(Array(agents.enumerated()), id: \.element) { idx, agent in
                            AgentLaunchButton(agent: agent, palette: palette) { launch(agent) }
                                .contextMenu {
                                    if agent.continueCommand != nil {
                                        Button("Continue Last Conversation Here") {
                                            WorkspaceStore.shared.continueLastConversation(agent)
                                        }
                                    }
                                }
                                .transition(.scale(scale: 0.5).combined(with: .opacity)
                                    .animation(DS.spring.delay(Double(idx) * 0.025)))
                        }
                    }
                    .padding(.horizontal, DS.Space.xxs)
                }
                .frame(height: DS.Sidebar.sectionHeaderHeight)
                .mask(EdgeFade())
                .transition(.opacity)
            }
        }
        .padding(.leading, DS.Sidebar.rowPadding)
        // The agent strip runs closer to the edge; its fade marks the end.
        .padding(.trailing, showsAgents ? DS.Space.xs : DS.Sidebar.rowPadding)
        .frame(height: DS.Sidebar.rowHeight)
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
                Divider()
                ForEach(agents.filter { $0.continueCommand != nil }, id: \.self) { agent in
                    Button("Continue Last \(agent.displayName) Conversation") {
                        WorkspaceStore.shared.continueLastConversation(agent)
                    }
                }
            }
        }
    }

    private var showsAgents: Bool { hovering && !agents.isEmpty }
}

/// Soft edges on a scrolling strip, so a cut-off icon reads as "more this way".
private struct EdgeFade: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.06),
            .init(color: .black, location: 0.9),
            .init(color: .clear, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
    }
}

/// A horizontal strip that also scrolls with a plain mouse wheel (AppKit only scrolls sideways
/// with Shift held). When everything fits, wheel events go on to the sidebar.
struct HorizontalWheelScroll<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> WheelScrollView {
        let scroll = WheelScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .allowed
        let host = NSHostingView(rootView: content())
        host.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = host
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            host.topAnchor.constraint(equalTo: clip.topAnchor),
            host.bottomAnchor.constraint(equalTo: clip.bottomAnchor)
        ])
        return scroll
    }

    func updateNSView(_ scroll: WheelScrollView, context: Context) {
        (scroll.documentView as? NSHostingView<Content>)?.rootView = content()
    }
}

final class WheelScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let overflow = (documentView?.frame.width ?? 0) - contentView.bounds.width
        guard overflow > 0.5 else { return nextResponder?.scrollWheel(with: event) ?? () }
        // Sideways gestures (trackpad, Shift+wheel) scroll natively.
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return super.scrollWheel(with: event) }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        var origin = contentView.bounds.origin
        origin.x = min(max(0, origin.x - step), overflow)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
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
    @ObservedObject private var settings = ArctySettings.shared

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

    /// One line per tab. A tab running a single agent is named after what that agent is doing
    /// ("Fix login bug") — three Claude tabs in one repo would otherwise all read "demo-repo".
    /// The folder stays in the title bar and the tooltip.
    private var rowTitle: String {
        if tab.customTitle == nil, nestedPanes.isEmpty, settings.nameTabsByTopic, let topic = primaryPane?.agentTopic {
            return topic
        }
        return displayTitle
    }

    /// Quiet trailing hint for shell tabs: the job that is running ("npm", "cargo").
    private var trailingHint: String? {
        guard let pane = primaryPane, pane.agentCLI == .none, nestedPanes.isEmpty else { return nil }
        return pane.runningCommand
    }

    private var tooltip: String {
        guard let pane = primaryPane else { return displayTitle }
        var parts = [WorkspaceStore.folderLabel(for: pane.cwd)]
        if let branch = pane.gitBranch, !branch.isEmpty { parts.append(branch) }
        if activity != .busy, let word = activity.statusWord { parts.append(word) }
        return parts.joined(separator: " · ") + "\nDouble-click to rename"
    }

    private var showsNestedPanes: Bool {
        !nestedPanes.isEmpty && (isSelected || tab.isKeptExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainRow
            // Panes of the selected tab, or any split tab the user chose to keep expanded.
            if showsNestedPanes {
                let names = store.paneNames(in: tab)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(nestedPanes) { pane in
                        nestedPaneRow(pane, name: names[pane.id] ?? pane.displayName)
                    }
                }
                // Tree guide under the tab's icon: these rows belong to it.
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(palette.hairlineBorder.swiftUIColor)
                        .frame(width: 1)
                        .padding(.vertical, DS.Space.xs)
                        .padding(.leading, DS.Sidebar.rowPadding + DS.Sidebar.iconColumn / 2)
                }
                .padding(.top, DS.Space.xxs)
                .padding(.bottom, DS.Space.xs)
            }
        }
        .animation(DS.spring, value: showsNestedPanes)
    }

    private func nestedPaneRow(_ pane: PaneMetadata, name: String) -> some View {
        let focusedPaneID: String? = {
            guard isSelected, case .terminal(let id) = tab.rootNode.content(forLeafID: tab.focusedLeafID) else { return nil }
            return id
        }()
        let isFocused = focusedPaneID == pane.id
        // The logo already says which agent it is: the row says what it's doing. The name only
        // shows when there's nothing better ("Claude 2", a shell's job or folder, your own name).
        let title = pane.customName ?? pane.agentTopic ?? name
        // Icon centered where the parent's text starts (x = 48), close to the guide under the
        // parent's icon (x = 28), so the block reads as belonging to the row above.
        let iconX = DS.Sidebar.rowPadding + DS.Sidebar.iconColumn + DS.Sidebar.iconGap - DS.Sidebar.nestedIconColumn / 2
        return HStack(spacing: DS.Space.sm) {
            Group {
                if pane.agentCLI != .none {
                    AgentAvatar(agent: pane.agentCLI, activity: pane.activity, size: 14, palette: palette)
                } else {
                    Circle()
                        .fill(pane.activity.dotColor(palette))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: DS.Sidebar.nestedIconColumn)
            Text(title)
                .font(DS.ui(DS.Text.small, isFocused ? .medium : .regular))
                .foregroundColor(isFocused ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, iconX)
        .padding(.trailing, DS.Sidebar.rowPadding)
        .frame(height: DS.Sidebar.nestedRowHeight)
        .background {
            if isFocused {
                RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                    .fill(palette.surfaceHover.swiftUIColor)
                    .padding(.leading, iconX - DS.Space.sm)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
        .contentShape(Rectangle())
        .onTapGesture { store.focusPane(pane.id) }
        .contextMenu {
            if pane.agentCLI.canResume {
                sessionCopyMenu(for: pane, leadingDivider: false)
                Divider()
            }
            Button("Copy Folder Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pane.cwd, forType: .string)
            }
        }
        .help([name, pane.agentTopic, WorkspaceStore.folderLabel(for: pane.cwd)].compactMap { $0 }.joined(separator: " — "))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([pane.agentCLI != .none ? pane.agentCLI.displayName : nil, title, pane.activity.statusWord].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.focusPane(pane.id) }
    }

    private var mainRow: some View {
        HStack(spacing: DS.Sidebar.iconGap) {
            statusIndicator
                .frame(width: DS.Sidebar.iconColumn)

            if store.renamingTabID == tab.id {
                TabRenameField(tab: tab, store: store, palette: palette, initial: rowTitle, placeholder: autoTitle)
            } else {
                Text(rowTitle)
                    .font(DS.ui(DS.Text.body, isSelected ? .medium : .regular))
                    .foregroundColor(isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: DS.Space.xs)

            if let hint = trailingHint, !isHovered {
                Text(hint)
                    .font(DS.ui(DS.Text.caption))
                    .foregroundColor(palette.textMuted.swiftUIColor)
                    .lineLimit(1)
            }

            if isHovered && (!nestedPanes.isEmpty || !tab.isPinned) {
                HStack(spacing: DS.Space.xxs) {
                    if !nestedPanes.isEmpty {
                        Button {
                            withAnimation(DS.spring) { store.toggleKeepExpanded(tabID: tab.id) }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .rotationEffect(.degrees(tab.isKeptExpanded ? 180 : 0))
                                .frame(width: DS.Sidebar.trailingButton, height: DS.Sidebar.trailingButton)
                        }
                        .buttonStyle(GhostButtonStyle(palette: palette))
                        .frame(width: tab.isPinned ? DS.Sidebar.iconColumn : DS.Sidebar.trailingButton)
                        .help(tab.isKeptExpanded ? "Auto-Collapse Panes" : "Keep Panes Expanded")
                        .accessibilityLabel(tab.isKeptExpanded ? "Auto-Collapse Panes" : "Keep Panes Expanded")
                    }
                    if !tab.isPinned {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: DS.Sidebar.trailingButton, height: DS.Sidebar.trailingButton)
                        }
                        .buttonStyle(GhostButtonStyle(palette: palette))
                        .frame(width: DS.Sidebar.iconColumn)
                        .help("Close Tab")
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, DS.Sidebar.rowPadding)
        .frame(height: DS.Sidebar.rowHeight)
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
        .help(tooltip)
        .contextMenu {
            Button("Rename Tab…", action: onRename)
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") {
                store.togglePin(tabID: tab.id)
            }
            if !nestedPanes.isEmpty {
                Button(tab.isKeptExpanded ? "Auto-Collapse Panes" : "Keep Panes Expanded") {
                    withAnimation(DS.spring) { store.toggleKeepExpanded(tabID: tab.id) }
                }
            }
            Button("Duplicate Tab") {
                store.duplicateTab(tabID: tab.id)
            }
            Button("Save Tab as Blueprint…") {
                onSaveBlueprint()
            }
            if let pane = primaryPane, pane.agentCLI.canResume {
                sessionCopyMenu(for: pane, leadingDivider: true)
            }
            Divider()
            // Not destructive: ⇧⌘T brings it back.
            Button("Close Tab", action: onClose)
        }
        // VoiceOver / Full Keyboard Access: one element per tab, "Fix login bug, Claude, needs you".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.selectTab(tab.id) }
        .accessibilityAction(named: "Rename Tab", onRename)
        .accessibilityAction(named: "Close Tab", onClose)
    }

    /// What the tab is called with no custom name: what Rename falls back to when cleared.
    private var autoTitle: String {
        primaryPane.map { WorkspaceStore.folderLabel(for: $0.cwd) } ?? displayTitle
    }

    @ViewBuilder
    private func sessionCopyMenu(for pane: PaneMetadata, leadingDivider: Bool) -> some View {
        let sessionID = AgentSessionHistory.liveSessionID(
            for: pane,
            pid: AgentProcessMonitor.shared.agentPID(for: pane.id)
        )
        if leadingDivider { Divider() }
        Button("Copy Handoff Prompt") {
            AgentSessionHistory.copy(.handoffPrompt, for: pane, sessionID: sessionID)
        }
        .disabled(sessionID == nil)
        Menu("Copy Session") {
            Button("Session ID") {
                AgentSessionHistory.copy(.sessionID, for: pane, sessionID: sessionID)
            }
            Button("Transcript Path") {
                AgentSessionHistory.copy(.transcriptPath, for: pane, sessionID: sessionID)
            }
            if pane.agentCLI.resumeCommand(sessionID: sessionID ?? "") != nil {
                Button("Resume Command") {
                    AgentSessionHistory.copy(.resumeCommand, for: pane, sessionID: sessionID)
                }
            }
        }
        .disabled(sessionID == nil)
    }

    private var accessibilityTitle: String {
        var parts = [rowTitle]
        if let agent = primaryAgent { parts.append(agent.displayName) }
        if let word = activity.statusWord { parts.append(word) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if isSplit {
            // A split holds several panes: its row shows their combined state, not one agent's
            // logo. Each pane has its own row (with its logo) underneath.
            plainIndicator
        } else if let agent = primaryAgent {
            AgentAvatar(agent: agent, activity: activity, size: 18, palette: palette)
                .help([agent.displayName, activity.statusWord].compactMap { $0 }.joined(separator: " · "))
        } else {
            plainIndicator
        }
    }

    private var isSplit: Bool { tab.rootNode.allTerminalPaneIDs.count > 1 }

    /// The agent the row is "about": the focused pane's agent, else the first agent in the tab.
    private var primaryAgent: AgentCLI? {
        if let a = primaryPane?.agentCLI, a != .none { return a }
        return tab.rootNode.allTerminalPaneIDs.lazy.compactMap { store.state.panes[$0]?.agentCLI }.first { $0 != .none }
    }

    @ViewBuilder
    private var plainIndicator: some View {
        // Shape as well as colour: "!" needs you, check done, dot working.
        switch activity {
        case .waiting:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(activity.dotColor(palette))
                .help("Needs you")
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(activity.dotColor(palette))
                .help("Done")
        case .working:
            Circle()
                .fill(activity.dotColor(palette))
                .frame(width: 7, height: 7)
                .help("Working")
        case .busy, .idle:
            Image(systemName: tab.isPinned ? "pin" : (isSplit ? "rectangle.split.2x1" : "terminal"))
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(isSelected ? palette.textSecondary.swiftUIColor : palette.textMuted.swiftUIColor)
        }
    }
}

extension PaneActivity {
    /// The one word for each state, everywhere (sidebar, headers, notifications, iPhone).
    var statusWord: String? {
        switch self {
        case .waiting: return "needs you"
        case .working: return "working"
        case .finished: return "done"
        case .busy: return "running a command"
        case .idle: return nil
        }
    }

    /// Status dot colour shared by sidebar, top bar and pane headers.
    func dotColor(_ palette: ThemeEngine.Palette) -> Color {
        Color(nsColor: PaneHeaderView.dotColor(self, palette: palette))
    }
}

/// Finder-style rename in the sidebar row: Return or clicking away saves, Escape cancels,
/// an empty name goes back to naming the tab automatically.
private struct TabRenameField: View {
    let tab: WorkspaceTab
    @ObservedObject var store: WorkspaceStore
    let palette: ThemeEngine.Palette
    let initial: String
    let placeholder: String

    @State private var text = ""
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(DS.ui(DS.Text.body, .medium))
            .foregroundColor(palette.textPrimary.swiftUIColor)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The text stays where the label was; the field grows around it.
            .padding(.horizontal, DS.Space.xs)
            .padding(.vertical, DS.Space.xxs)
            .background(
                RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                    .fill(palette.field.swiftUIColor)
                    .overlay(RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                        .strokeBorder(palette.accent.swiftUIColor, lineWidth: 1.5))
            )
            .padding(.leading, -DS.Space.xs)
            .focusEffectDisabled() // the accent border is the focus ring
            .focused($focused)
            .onAppear {
                text = initial
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: false) }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { finish(save: true) }
            }
            .accessibilityLabel("Tab name")
    }

    private func finish(save: Bool) {
        guard !finished else { return }
        finished = true
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Unchanged: keep following the agent's topic or the folder instead of freezing it.
        if save, name != initial || tab.customTitle != nil {
            store.renameTab(tabID: tab.id, title: name)
        }
        if store.renamingTabID == tab.id { store.renamingTabID = nil }
    }
}

/// The system color panel for a space's color: changes apply live as the user drags.
@MainActor
final class SpaceColorPanel: NSObject {
    static let shared = SpaceColorPanel()
    private var apply: ((String) -> Void)?

    func pick(initial hex: String, apply: @escaping (String) -> Void) {
        self.apply = nil // don't recolor the previous space while switching
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = NSColor(hex: hex) ?? .systemBlue
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.isContinuous = true
        self.apply = apply
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func changed(_ panel: NSColorPanel) {
        guard let rgb = panel.color.usingColorSpace(.sRGB) else { return }
        let hex = String(format: "#%02X%02X%02X", Int(round(rgb.redComponent * 255)),
                         Int(round(rgb.greenComponent * 255)), Int(round(rgb.blueComponent * 255)))
        apply?(hex)
    }
}

/// Whisper-quiet bottom-left update entry: invisible until a newer version is found, and
/// dismissible per version on hover. Clicking downloads and installs in place.
private struct UpdateFooterRow: View {
    let palette: ThemeEngine.Palette
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var isHovered = false

    var body: some View {
        if updates.showsFooterPrompt {
            HStack(spacing: DS.Sidebar.iconGap) {
                Button(action: primaryAction) {
                    HStack(spacing: DS.Sidebar.iconGap) {
                        leadingIcon
                            .frame(width: DS.Sidebar.iconColumn)
                        Text(label)
                            .font(DS.ui(DS.Text.small))
                            .foregroundColor(isHovered ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isBusy)

                if isHovered, let dismissAction {
                    Button(action: dismissAction) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: DS.Sidebar.trailingButton, height: DS.Sidebar.trailingButton)
                    }
                    .buttonStyle(GhostButtonStyle(palette: palette))
                    .frame(width: DS.Sidebar.iconColumn)
                    .help(isDownloading ? "Cancel Download" : "Hide for This Version")
                }
            }
            .padding(.horizontal, DS.Sidebar.rowPadding)
            .frame(height: DS.Sidebar.sectionHeaderHeight)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(palette.surfaceHover.swiftUIColor)
                }
            }
            .onHover { h in withAnimation(DS.quickEase) { isHovered = h } }
            .help(tooltip)
            .transition(.opacity)
        }
    }

    private var isDownloading: Bool {
        if case .downloading = updates.status { return true }
        return false
    }

    private var isBusy: Bool {
        switch updates.status {
        case .downloading, .installing: return true
        default: return false
        }
    }

    @ViewBuilder
    private var leadingIcon: some View {
        switch updates.status {
        case .downloading, .installing:
            ProgressView().controlSize(.mini)
        case .installFailed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(palette.amberWaiting.swiftUIColor)
        default:
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isHovered ? palette.textSecondary.swiftUIColor : palette.textMuted.swiftUIColor)
        }
    }

    private var label: String {
        switch updates.status {
        case .available(let release):
            return "Update \(release.version.description)"
        case .downloading(_, let progress):
            if let progress { return "Downloading \(Int(progress * 100))%…" }
            return "Downloading update…"
        case .installing:
            return "Installing update…"
        case .installFailed:
            return "Update failed"
        default:
            return ""
        }
    }

    private var tooltip: String {
        switch updates.status {
        case .available(let release):
            return updates.canInstallInPlace && release.dmgURL != nil
                ? "Click to download and install Arcty \(release.version.description). Running sessions stay alive."
                : "Open Arcty \(release.version.description) on GitHub."
        case .installFailed(_, let reason):
            return "\(reason)\nClick to open the release on GitHub."
        default:
            return ""
        }
    }

    private func primaryAction() {
        switch updates.status {
        case .available(let release):
            updates.install(release)
        case .installFailed(let release, _):
            NSWorkspace.shared.open(release.page)
        default:
            break
        }
    }

    private var dismissAction: (() -> Void)? {
        switch updates.status {
        case .available(let release), .installFailed(let release, _):
            return { withAnimation(DS.ease) { updates.dismissFooter(for: release.version) } }
        case .downloading:
            return { updates.cancelInstall() }
        default:
            return nil
        }
    }
}

/// "Reopen Tab" for a few seconds after a tab closes, like an undo toast, then out of the way.
private struct ReopenHint: View {
    let closedAt: Date?
    let palette: ThemeEngine.Palette
    let reopen: () -> Void
    @State private var visible = false
    private static let lifetime: TimeInterval = 8

    var body: some View {
        Group {
            if visible {
                Button {
                    visible = false
                    reopen()
                } label: {
                    HStack(spacing: DS.Sidebar.iconGap) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: DS.Sidebar.iconColumn)
                        Text("Reopen Tab")
                            .font(DS.ui(DS.Text.body))
                        Spacer(minLength: DS.Space.xs)
                        KeyCap(text: "⇧⌘T", palette: palette)
                    }
                    .foregroundColor(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, DS.Sidebar.rowPadding)
                    .frame(height: DS.Sidebar.rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GhostButtonStyle(palette: palette, cornerRadius: DS.radiusMedium))
                .help("Reopen Closed Tab (⇧⌘T)")
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(DS.ease, value: visible)
        .task(id: closedAt) {
            guard let closedAt else { visible = false; return }
            let remaining = Self.lifetime - Date().timeIntervalSince(closedAt)
            guard remaining > 0 else { visible = false; return }
            visible = true
            try? await Task.sleep(for: .seconds(remaining))
            if !Task.isCancelled { visible = false }
        }
    }
}

/// The menu behind "+" when not every space fits in the strip: opens under the click.
@MainActor
private struct SpaceListRow: View {
    let space: Space
    let isSelected: Bool
    let color: Color
    let palette: ThemeEngine.Palette
    let selectionNamespace: Namespace.ID
    let select: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: DS.Sidebar.iconGap) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .shadow(color: color.opacity(isSelected ? 0.6 : 0), radius: 3)
                    .frame(width: DS.Sidebar.iconColumn)
                Text(space.name)
                    .font(DS.ui(DS.Text.body, isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundColor(isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
            .padding(.horizontal, DS.Sidebar.rowPadding)
            .frame(height: DS.Sidebar.sectionHeaderHeight)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(palette.surfaceSelected.swiftUIColor)
                        .matchedGeometryEffect(id: "space-selection", in: selectionNamespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(palette.surfaceHover.swiftUIColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .onHover { hovering in
            withAnimation(DS.quickEase) { isHovered = hovering }
        }
    }
}

@MainActor
enum SpacesMenu {
    private final class Handler: NSObject {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func run() { action() }
    }

    static func show(
        spaces: [Space],
        current: String,
        select: @escaping (String) -> Void,
        newSpace: @escaping () -> Void,
        toggleLayout: @escaping () -> Void
    ) {
        popUp { add in
            for space in spaces {
                add(space.name, SidebarView.dot(space.accentHex), space.id == current) { select(space.id) }
            }
            add(nil, nil, false) {}
            add("New Space from Folder…", nil, false, newSpace)
            add(nil, nil, false) {}
            add("Show Spaces as List", nil, false, toggleLayout)
        }
    }

    static func showListMenu(newSpace: @escaping () -> Void, toggleLayout: @escaping () -> Void) {
        popUp { add in
            add("New Space from Folder…", nil, false, newSpace)
            add(nil, nil, false) {}
            add("Show Spaces as Strip", nil, false, toggleLayout)
        }
    }

    private static func popUp(_ build: ((String?, NSImage?, Bool, @escaping () -> Void) -> Void) -> Void) {
        guard let event = NSApp.currentEvent, let window = event.window, let content = window.contentView else { return }
        let menu = NSMenu()
        var handlers: [Handler] = []
        build { title, image, on, action in
            guard let title else { menu.addItem(.separator()); return }
            let handler = Handler(action)
            handlers.append(handler)
            let item = NSMenuItem(title: title, action: #selector(Handler.run), keyEquivalent: "")
            item.target = handler
            item.image = image
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        // The menu doesn't own its targets: keep them for as long as it is open.
        objc_setAssociatedObject(menu, &handlersKey, handlers, .OBJC_ASSOCIATION_RETAIN)
        let point = content.convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: point, in: content)
    }

    nonisolated(unsafe) private static var handlersKey = 0
}
