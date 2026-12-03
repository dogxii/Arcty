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
                                Divider()
                                Button("Custom Color…") {
                                    SpaceColorPanel.shared.pick(initial: space.accentHex) { hex in
                                        store.setSpaceColor(spaceID: space.id, hex: hex)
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
            .accessibilityLabel("New Space from Folder")
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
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
                .accessibilityLabel("New Git Worktree")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .padding(.top, 14)
        .padding(.bottom, 2)
    }

    /// Only says something when there is something to say: the zmx warning, and a brief
    /// "Reopen" right after a tab closes (⇧⌘T and File › Reopen Closed Tab work any time).
    @ViewBuilder
    private func footer(palette p: ThemeEngine.Palette) -> some View {
        let zmxMissing = ZmxSessionManager.shared.executablePath == nil
        VStack(alignment: .leading, spacing: 4) {
            if zmxMissing {
                Label("Tabs close when you quit Arcty. Reinstall Arcty to keep them running.", systemImage: "exclamationmark.triangle.fill")
                    .font(DS.ui(11.5))
                    .foregroundColor(p.amberWaiting.swiftUIColor)
                    .lineLimit(3)
                    .padding(.horizontal, 8)
            }
            ReopenHint(closedAt: store.state.closedTabs.map(\.closedAt).max(), palette: p) {
                _ = store.reopenLastClosedTab()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, zmxMissing ? 8 : 4)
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
                Text(verbatim: bp.root.paneCount == 1 ? "1 pane" : "\(bp.root.paneCount) panes")
                    .font(DS.ui(11))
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
    /// `ARCTY_DEBUG_SHOW=newtab` starts hovered, for screenshots.
    @State private var hovering = ProcessInfo.processInfo.environment["ARCTY_DEBUG_SHOW"]?.contains("newtab") == true

    var body: some View {
        HStack(spacing: 4) {
            Button(action: action) {
                HStack(spacing: 9) {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 24)
                    // On hover the agents take the room: "+" alone still opens a plain tab.
                    if !showsAgents {
                        Text("New Tab")
                            .font(DS.ui(13))
                            .transition(.opacity)
                        Spacer(minLength: 4)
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
                    HStack(spacing: 2) {
                        ForEach(Array(agents.enumerated()), id: \.element) { idx, agent in
                            AgentLaunchButton(agent: agent, palette: palette) { launch(agent) }
                                .transition(.scale(scale: 0.5).combined(with: .opacity)
                                    .animation(DS.spring.delay(Double(idx) * 0.025)))
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 28)
                .mask(EdgeFade())
                .transition(.opacity)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mainRow
            // Panes of the selected tab only; other tabs stay one line.
            if isSelected, !nestedPanes.isEmpty {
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
                        .padding(.vertical, 5)
                        .padding(.leading, 20)
                }
                .padding(.bottom, 4)
            }
        }
        .animation(DS.spring, value: isSelected)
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
        return HStack(spacing: 7) {
            Group {
                if pane.agentCLI != .none {
                    AgentAvatar(agent: pane.agentCLI, activity: pane.activity, size: 14, palette: palette)
                } else {
                    Circle()
                        .fill(pane.activity.dotColor(palette))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 18)
            Text(title)
                .font(DS.ui(12, isFocused ? .medium : .regular))
                .foregroundColor(isFocused ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, 30)
        .padding(.trailing, 8)
        .frame(height: 26)
        .background {
            if isFocused {
                RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                    .fill(palette.surfaceHover.swiftUIColor)
                    .padding(.leading, 24)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
        .contentShape(Rectangle())
        .onTapGesture { store.focusPane(pane.id) }
        .help([name, pane.agentTopic, WorkspaceStore.folderLabel(for: pane.cwd)].compactMap { $0 }.joined(separator: " — "))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([pane.agentCLI != .none ? pane.agentCLI.displayName : nil, title, pane.activity.statusWord].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.focusPane(pane.id) }
    }

    private var mainRow: some View {
        HStack(spacing: 9) {
            statusIndicator
                .frame(width: 24)

            if store.renamingTabID == tab.id {
                TabRenameField(tab: tab, store: store, palette: palette, initial: rowTitle, placeholder: autoTitle)
            } else {
                Text(rowTitle)
                    .font(DS.ui(13, isSelected ? .medium : .regular))
                    .foregroundColor(isSelected ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 4)

            if let hint = trailingHint, !isHovered {
                Text(hint)
                    .font(DS.ui(11.5))
                    .foregroundColor(palette.textMuted.swiftUIColor)
                    .lineLimit(1)
            }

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
        .frame(height: 34)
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
            Button("Duplicate Tab") {
                store.duplicateTab(tabID: tab.id)
            }
            Button("Save Tab as Blueprint…") {
                onSaveBlueprint()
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
                .font(.system(size: 11.5, weight: .regular))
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
            .font(DS.ui(13, .medium))
            .foregroundColor(palette.textPrimary.swiftUIColor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(palette.field.swiftUIColor)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(palette.accent.swiftUIColor, lineWidth: 1.5))
            )
            .padding(.leading, -5)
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
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("Reopen Tab")
                            .font(DS.ui(12))
                        Spacer(minLength: 4)
                        Text("⇧⌘T")
                            .font(DS.ui(11))
                            .foregroundColor(palette.textMuted.swiftUIColor)
                    }
                    .foregroundColor(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GhostButtonStyle(palette: palette))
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
