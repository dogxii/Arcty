import AppKit
import Combine
import SwiftUI

/// Main macOS window orchestrating Arcty's opencode-rune × Arc layout:
/// [ 38px Unified Draggable TopBar (Traffic lights + Branch + Omnibar + Splits + Inspector) ]
/// [ Left Sidebar (resizable 170..380px, Cmd+B) ] | [ Center SplitContainer + Optional Cmd+E Composer ] | [ Right Inspector (resizable 280..720px, Cmd+\) ]
@MainActor
public final class MainWindowController: NSWindowController {
    private let store = WorkspaceStore.shared
    private let theme = ThemeEngine.shared
    private let topBarUIState = TopBarUIState()

    private final class LayoutView: NSView {
        var onLayout: (() -> Void)?
        override func layout() {
            super.layout()
            onLayout?()
        }
    }

    private final class DismissibleBackdropView: NSView {
        var onDismiss: (() -> Void)?
        override func mouseDown(with event: NSEvent) {
            onDismiss?()
        }
        override func cancelOperation(_ sender: Any?) {
            onDismiss?()
        }
    }

    private let rootView = LayoutView()
    private var topBarHost: NSHostingView<TopBarView>!
    private let topHairline = NSView()
    private var sidebarHost: NSHostingView<SidebarView>!
    private let leftDivider = HairlineDividerView(splitID: "sidebar", axis: .horizontal)
    private let centerContainer = NSView()
    private let splitContainer = SplitContainerView()
    private var composerHost: NSHostingView<PromptComposerView>?
    private let rightDivider = HairlineDividerView(splitID: "inspector", axis: .horizontal)
    private var inspectorHost: NSHostingView<InspectorDrawerView>?
    private var omnibarBackdrop: DismissibleBackdropView?

    private var cancellables: Set<AnyCancellable> = []
    private var composerDraft: String = ""
    private var isComposerVisible: Bool = false
    private var isOmnibarVisible: Bool = false

    private let topBarHeight: CGFloat = 38
    private var sidebarWidth: CGFloat
    private var inspectorWidth: CGFloat

    public init() {
        self.sidebarWidth = CGFloat(WorkspaceStore.shared.state.sidebarWidth ?? 224)
        self.inspectorWidth = CGFloat(WorkspaceStore.shared.state.inspectorWidth ?? 390)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        let toolbar = NSToolbar(identifier: "ArctyUnifiedToolbar")
        toolbar.showsBaselineSeparator = false
        win.toolbar = toolbar
        win.toolbarStyle = .unifiedCompact
        win.isMovableByWindowBackground = false
        win.minSize = NSSize(width: 760, height: 500)
        win.tabbingMode = .disallowed
        if !win.setFrameAutosaveName("ArctyMainWindow") {
            win.center()
        }

        super.init(window: win)
        setupHierarchy()
        bindState()
        applyTheme()
        renderActiveTab()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupHierarchy() {
        guard let window else { return }
        rootView.wantsLayer = true
        rootView.onLayout = { [weak self] in
            self?.layoutZones()
        }
        window.contentView = rootView

        // Unified TopBar
        let topBar = TopBarView(
            store: store,
            theme: theme,
            uiState: topBarUIState,
            onToggleSidebar: { [weak self] in self?.toggleSidebar() },
            onOpenOmnibar: { [weak self] in self?.toggleOmnibar() },
            onSplitHorizontal: { [weak self] in self?.splitHorizontal() },
            onSplitVertical: { [weak self] in self?.splitVertical() },
            onToggleComposer: { [weak self] in self?.toggleComposer() },
            onToggleInspector: { [weak self] in self?.toggleInspector() }
        )
        topBarHost = NSHostingView(rootView: topBar)
        topBarHost.safeAreaRegions = []
        rootView.addSubview(topBarHost)

        topHairline.wantsLayer = true
        rootView.addSubview(topHairline)

        // Sidebar
        let sidebar = SidebarView(
            store: store,
            theme: theme,
            onNewTab: { [weak self] in self?.newTab() },
            onCreateSpace: { [weak self] in self?.promptCreateSpace() },
            onRenameSpace: { [weak self] spaceID in self?.promptRenameSpace(spaceID) },
            onSaveBlueprint: { [weak self] tabID in self?.promptSaveBlueprint(tabID) },
            onCreateWorktree: { [weak self] repoRoot in self?.promptCreateWorktree(repoRoot: repoRoot) },
            onRemoveWorktree: { [weak self] repoRoot, wt in self?.promptRemoveWorktree(repoRoot: repoRoot, worktree: wt) },
            onSplitWithDirectory: { [weak self] dir in
                guard let self else { return }
                _ = self.store.splitFocusedPane(axis: .horizontal, cwd: dir)
            }
        )
        sidebarHost = NSHostingView(rootView: sidebar)
        rootView.addSubview(sidebarHost)

        // Center stage
        centerContainer.wantsLayer = true
        rootView.addSubview(centerContainer)
        centerContainer.addSubview(splitContainer)

        splitContainer.onRatioChanged = { [weak self] splitID, ratio in
            guard let self, let tabID = self.store.state.activeTabID else { return }
            self.store.updateSplitRatio(tabID: tabID, splitID: splitID, ratio: ratio)
        }
        splitContainer.onLeafFocused = { [weak self] leafID in
            guard let self, let tabID = self.store.state.activeTabID else { return }
            self.store.setFocusedLeaf(leafID, in: tabID)
            self.focusActiveTerminal()
        }

        // Draggable Left Sidebar Divider (added above sidebar & center so its 9px hit strip catches pointer cleanly!)
        leftDivider.onDrag = { [weak self] _, point in
            guard let self else { return }
            let maxW = min(380, self.rootView.bounds.width * 0.35)
            self.sidebarWidth = min(max(point.x, 170), max(170, maxW))
            self.layoutZones()
        }
        leftDivider.onDragEnded = { [weak self] _ in
            guard let self else { return }
            self.store.savePanelWidths(sidebar: self.sidebarWidth)
        }
        leftDivider.onDoubleClick = { [weak self] _ in
            guard let self else { return }
            self.sidebarWidth = 224
            self.layoutZones()
            self.store.savePanelWidths(sidebar: 224)
        }
        rootView.addSubview(leftDivider)

        // Draggable Right Inspector Divider
        rightDivider.onDrag = { [weak self] _, point in
            guard let self else { return }
            let totalW = self.rootView.bounds.width
            let desired = totalW - point.x
            let maxW = min(720, totalW * 0.55)
            self.inspectorWidth = min(max(desired, 280), max(280, maxW))
            self.layoutZones()
        }
        rightDivider.onDragEnded = { [weak self] _ in
            guard let self else { return }
            self.store.savePanelWidths(inspector: self.inspectorWidth)
        }
        rightDivider.onDoubleClick = { [weak self] _ in
            guard let self else { return }
            self.inspectorWidth = 390
            self.layoutZones()
            self.store.savePanelWidths(inspector: 390)
        }
        rootView.addSubview(rightDivider)

        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.layoutZones()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.focusActiveTerminal()
            }
        }

        GhosttyRuntime.shared.onSurfaceRequestedSplit = { [weak self] _, axis in
            self?.splitFocused(axis: axis)
        }
        GhosttyRuntime.shared.onSurfaceRequestedNewTab = { [weak self] in
            self?.newTab()
        }
        GhosttyRuntime.shared.onOpenLocalFile = { [weak self] url, _ in
            guard let self else { return }
            self.store.openFileInPreview(url)
            self.syncInspectorVisibility()
            self.layoutZones()
        }
    }

    private func bindState() {
        store.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncInspectorVisibility()
                self?.renderActiveTab()
                self?.layoutZones()
            }
            .store(in: &cancellables)

        theme.$palette
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyTheme()
            }
            .store(in: &cancellables)
    }

    private func applyTheme() {
        let p = theme.palette
        window?.appearance = NSAppearance(named: p.isDark ? .darkAqua : .aqua)
        window?.backgroundColor = p.surfaceTopbar
        rootView.layer?.backgroundColor = p.surfaceBase.cgColor
        centerContainer.layer?.backgroundColor = p.terminalBg.cgColor
        topHairline.layer?.backgroundColor = p.hairlineBorder.cgColor
        leftDivider.updateTheme(p)
        rightDivider.updateTheme(p)
        splitContainer.updateFocusStyles()
    }

    private func syncInspectorVisibility() {
        if store.state.inspectorVisible {
            if inspectorHost == nil {
                let drawer = InspectorDrawerView(
                    theme: theme,
                    store: store,
                    onInjectReference: { [weak self] ref in
                        self?.injectIntoFocusedPane(ref, submit: false)
                    },
                    onClose: { [weak self] in
                        self?.toggleInspector()
                    }
                )
                let host = NSHostingView(rootView: drawer)
                inspectorHost = host
                // Place inspector below rightDivider so rightDivider stays on top for dragging!
                rootView.addSubview(host, positioned: .below, relativeTo: rightDivider)
            }
            inspectorHost?.isHidden = false
            rightDivider.isHidden = false
        } else {
            inspectorHost?.removeFromSuperview()
            inspectorHost = nil
            rightDivider.isHidden = true
        }
    }

    public func layoutZones() {
        let bounds = rootView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let hitStrip: CGFloat = 9
        let bodyHeight = max(100, bounds.height - topBarHeight - 1)
        topBarHost.frame = NSRect(x: 0, y: bounds.height - topBarHeight, width: bounds.width, height: topBarHeight)
        topHairline.frame = NSRect(x: 0, y: bodyHeight, width: bounds.width, height: 1)

        var leftEdge: CGFloat = 0
        if store.state.sidebarVisible {
            let clampedLeft = floor(min(max(sidebarWidth, 170), max(170, bounds.width * 0.38)))
            sidebarHost.isHidden = false
            leftDivider.isHidden = false
            sidebarHost.frame = NSRect(x: 0, y: 0, width: clampedLeft, height: bodyHeight)
            leftDivider.frame = NSRect(x: floor(clampedLeft - hitStrip / 2), y: 0, width: hitStrip, height: bodyHeight)
            leftEdge = clampedLeft + 1
        } else {
            sidebarHost.isHidden = true
            leftDivider.isHidden = true
        }

        var rightEdge: CGFloat = bounds.width
        if store.state.inspectorVisible, let inspectorHost {
            let clampedRight = floor(min(max(inspectorWidth, 280), max(280, bounds.width * 0.55)))
            inspectorHost.frame = NSRect(x: bounds.width - clampedRight, y: 0, width: clampedRight, height: bodyHeight)
            rightDivider.frame = NSRect(x: floor(bounds.width - clampedRight - hitStrip / 2), y: 0, width: hitStrip, height: bodyHeight)
            rightEdge = bounds.width - clampedRight - 1
        }

        let centerW = max(120, rightEdge - leftEdge)
        centerContainer.frame = NSRect(x: leftEdge, y: 0, width: centerW, height: bodyHeight)

        let composerH: CGFloat = isComposerVisible ? 156 : 0
        if let composerHost, isComposerVisible {
            composerHost.frame = NSRect(x: 0, y: 0, width: centerW, height: composerH)
        }
        splitContainer.frame = NSRect(x: 0, y: composerH, width: centerW, height: max(80, bodyHeight - composerH))

        if let omnibarBackdrop {
            omnibarBackdrop.frame = bounds
        }
    }

    private func renderActiveTab() {
        guard let tab = store.activeTab else { return }
        let visiblePaneIDs = Set(tab.rootNode.allTerminalPaneIDs)
        TabSleepingController.shared.markVisiblePanes(visiblePaneIDs)

        splitContainer.render(node: tab.rootNode, focusedLeafID: tab.focusedLeafID) { [weak self] leafID, content in
            guard let self else { return NSView() }
            switch content {
            case .terminal(let paneID):
                let meta = self.store.state.panes[paneID]
                let cwd = meta?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
                let view = TabSleepingController.shared.surfaceView(
                    for: paneID,
                    spaceID: tab.spaceID,
                    workingDirectory: cwd,
                    initialCommand: meta?.initialCommand
                )
                view.onFocusGained = { [weak self] focusedPaneID in
                    guard let self, let activeTabID = self.store.state.activeTabID,
                          let currentTab = self.store.activeTab else { return }
                    self.store.setFocusedLeaf(leafID, in: activeTabID)
                    for otherID in currentTab.rootNode.allTerminalPaneIDs where otherID != focusedPaneID {
                        TabSleepingController.shared.existingSurface(for: otherID)?.setSurfaceFocused(false)
                    }
                    self.splitContainer.updateFocusStyles()
                }
                return view
            case .preview(let target):
                return NSTextField(labelWithString: "Preview: \(target.path)")
            }
        }

        layoutZones()
        focusActiveTerminal()
    }

    public func focusActiveTerminal() {
        guard !isOmnibarVisible, !isComposerVisible, let tab = store.activeTab else { return }
        let targetPaneID: String?
        if case .terminal(let paneID) = tab.rootNode.content(forLeafID: tab.focusedLeafID) {
            targetPaneID = paneID
        } else {
            targetPaneID = tab.rootNode.allTerminalPaneIDs.first
        }

        for paneID in tab.rootNode.allTerminalPaneIDs {
            if let termView = TabSleepingController.shared.existingSurface(for: paneID) {
                let isTarget = (paneID == targetPaneID)
                termView.setSurfaceFocused(isTarget)
                if isTarget {
                    window?.makeFirstResponder(termView)
                }
            }
        }
    }

    // MARK: - User Actions & Shortcuts

    @objc public func newTab(_ sender: Any? = nil) {
        _ = store.createTab()
    }

    @objc public func closeActiveTab(_ sender: Any? = nil) {
        let detachedPanes = store.closeFocusedPaneOrTab()
        for paneID in detachedPanes {
            TabSleepingController.shared.detachSurface(for: paneID)
        }
    }

    @objc public func reopenClosedTab(_ sender: Any? = nil) {
        _ = store.reopenLastClosedTab()
    }

    @objc public func splitHorizontal(_ sender: Any? = nil) {
        splitFocused(axis: .horizontal)
    }

    @objc public func splitVertical(_ sender: Any? = nil) {
        splitFocused(axis: .vertical)
    }

    @objc public func focusPrevSplit(_ sender: Any? = nil) {
        store.cycleFocusedLeaf(delta: -1)
    }

    @objc public func focusNextSplit(_ sender: Any? = nil) {
        store.cycleFocusedLeaf(delta: 1)
    }

    @objc public func selectPrevTab(_ sender: Any? = nil) {
        store.selectAdjacentTab(delta: -1)
    }

    @objc public func selectNextTab(_ sender: Any? = nil) {
        store.selectAdjacentTab(delta: 1)
    }

    @objc public func selectTabByNumber(_ sender: NSMenuItem) {
        let idx = sender.tag - 1
        store.selectTab(atZeroBasedIndex: idx)
    }

    private func splitFocused(axis: SplitAxis) {
        _ = store.splitFocusedPane(axis: axis)
    }

    @objc public func toggleSidebar(_ sender: Any? = nil) {
        store.state.sidebarVisible.toggle()
        store.save()
        layoutZones()
    }

    @objc public func toggleInspector(_ sender: Any? = nil) {
        store.state.inspectorVisible.toggle()
        store.save()
        syncInspectorVisibility()
        layoutZones()
    }

    @objc public func toggleComposer(_ sender: Any? = nil) {
        isComposerVisible.toggle()
        topBarUIState.isComposerVisible = isComposerVisible
        if isComposerVisible {
            rebuildComposerHost()
        } else {
            composerHost?.removeFromSuperview()
            composerHost = nil
            focusActiveTerminal()
        }
        layoutZones()
    }

    private func rebuildComposerHost() {
        composerHost?.removeFromSuperview()
        let pane = store.focusedTerminalPane()
        let label = pane.map { "\($0.agentCLI == .none ? "terminal" : $0.agentCLI.rawValue) · \(URL(fileURLWithPath: $0.cwd).lastPathComponent)" } ?? "active pane"
        let view = PromptComposerView(
            theme: theme,
            initialDraft: composerDraft,
            targetLabel: label,
            onSend: { [weak self] text, submit in
                self?.composerDraft = ""
                self?.injectIntoFocusedPane(text, submit: submit)
                self?.toggleComposer()
            },
            onDismiss: { [weak self] in
                self?.toggleComposer()
            }
        )
        let host = NSHostingView(rootView: view)
        composerHost = host
        centerContainer.addSubview(host)
    }

    @objc public func toggleOmnibar(_ sender: Any? = nil) {
        if isOmnibarVisible {
            omnibarBackdrop?.removeFromSuperview()
            omnibarBackdrop = nil
            isOmnibarVisible = false
            focusActiveTerminal()
            return
        }

        isOmnibarVisible = true
        let backdrop = DismissibleBackdropView(frame: rootView.bounds)
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.36).cgColor
        backdrop.onDismiss = { [weak self] in
            self?.toggleOmnibar()
        }

        let omnibar = OmnibarView(store: store, theme: theme) { [weak self] in
            self?.toggleOmnibar()
        }
        let host = NSHostingView(rootView: omnibar)
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        NSLayoutConstraint.activate([
            host.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            host.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 72)
        ])

        rootView.addSubview(backdrop)
        omnibarBackdrop = backdrop
    }

    private func promptCreateSpace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Create Space"
        panel.message = "Choose a project or Git Worktree folder for the new Space"
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                self?.store.createSpace(name: url.lastPathComponent, rootDirectory: url.path)
            }
        }
    }

    private func promptRenameSpace(_ spaceID: String) {
        guard let window, let space = store.state.spaces.first(where: { $0.id == spaceID }) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Space"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = space.name
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.store.renameSpace(spaceID: spaceID, name: field.stringValue)
            }
        }
    }

    private func promptSaveBlueprint(_ tabID: String) {
        guard let window, let tab = store.state.tabs.first(where: { $0.id == tabID }) else { return }
        let alert = NSAlert()
        alert.messageText = "Save Layout as Blueprint"
        alert.informativeText = "Saves this tab's split layout, directories, and active agent CLIs for 1-click launch."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "e.g. Codex + Agy Dual Review"
        field.stringValue = tab.title
        alert.accessoryView = field
        alert.addButton(withTitle: "Save Blueprint")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.store.saveBlueprint(name: field.stringValue, fromTabID: tabID)
            }
        }
    }

    private func promptCreateWorktree(repoRoot: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "New Git Worktree"
        alert.informativeText = "Creates an isolated sibling worktree in \(URL(fileURLWithPath: repoRoot).deletingLastPathComponent().path) and opens a terminal tab in it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Branch name (e.g. feat/agent-review)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create & Open")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let branch = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !branch.isEmpty else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let res = GitWorktreeService.createWorktree(repoDirectory: repoRoot, branchName: branch)
                DispatchQueue.main.async {
                    switch res {
                    case .success(let path):
                        _ = self?.store.createTab(in: self?.store.state.activeSpaceID, cwd: path, title: branch)
                    case .failure(let err):
                        let errAlert = NSAlert()
                        errAlert.alertStyle = .warning
                        errAlert.messageText = "Failed to Create Worktree"
                        errAlert.informativeText = err.localizedDescription
                        errAlert.beginSheetModal(for: window)
                    }
                }
            }
        }
    }

    private func promptRemoveWorktree(repoRoot: String, worktree: GitWorktreeInfo) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove Worktree “\(worktree.branch)”?"
        alert.informativeText = "Directory: \(worktree.path)\n\nUncommitted changes will block removal unless forced."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let res = GitWorktreeService.removeWorktree(repoDirectory: repoRoot, worktreePath: worktree.path)
                DispatchQueue.main.async {
                    switch res {
                    case .success:
                        // Trigger sidebar refresh
                        self?.store.objectWillChange.send()
                    case .failure(let err):
                        let errAlert = NSAlert()
                        errAlert.alertStyle = .warning
                        errAlert.messageText = "Could Not Remove Worktree"
                        errAlert.informativeText = err.localizedDescription
                        errAlert.beginSheetModal(for: window)
                    }
                }
            }
        }
    }

    private func injectIntoFocusedPane(_ text: String, submit: Bool) {
        guard let pane = store.focusedTerminalPane() else { return }
        if let surfaceView = TabSleepingController.shared.existingSurface(for: pane.id) {
            surfaceView.pasteText(text)
            if submit {
                _ = ZmxSessionManager.shared.sendText("\r", to: pane.zmxSessionName, bracketedPaste: false)
            }
            window?.makeFirstResponder(surfaceView)
        } else {
            _ = ZmxSessionManager.shared.sendText(text, to: pane.zmxSessionName, bracketedPaste: true)
            if submit {
                _ = ZmxSessionManager.shared.sendText("\r", to: pane.zmxSessionName, bracketedPaste: false)
            }
        }
    }
}
