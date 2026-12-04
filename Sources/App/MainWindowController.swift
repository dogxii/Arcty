import AppKit
import Combine
import Quartz
import SwiftUI

/// Main macOS window orchestrating Arcty's opencode-rune × Arc layout:
/// [ 38px Unified Draggable TopBar (Traffic lights + Branch + Omnibar + Splits + Inspector) ]
/// [ Left Sidebar (resizable 170..380px, Cmd+B) ] | [ Center SplitContainer ] | [ Right Inspector (resizable 280..720px, Cmd+\) ]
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
    /// Soft card shadow behind the terminal stage (the stage itself clips its corners).
    private let stageShadow = NSView()
    /// Arc-style wash of the active space's color behind the chrome.
    private let spaceTint = CAGradientLayer()
    private let spaceTintView = NSView()
    private var lastSpaceTintKey: String?
    private let splitContainer = SplitContainerView()
    private let rightDivider = HairlineDividerView(splitID: "inspector", axis: .horizontal)
    private var inspectorHost: NSHostingView<InspectorDrawerView>?
    private var omnibarBackdrop: DismissibleBackdropView?
    private var omnibarKeyMonitor: Any?
    private var stripWheelMonitor: Any?

    private var cancellables: Set<AnyCancellable> = []
    private var lastRenderKey: RenderKey?
    private var lastPanelKey: PanelKey?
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
        // Closing it keeps the app running (see AppDelegate); the Dock brings it back as it was.
        win.isReleasedWhenClosed = false
        // Centered on first launch; a saved frame (autosave) replaces this afterwards.
        win.center()
        win.setFrameAutosaveName("ArctyMainWindow")

        super.init(window: win)
        setupHierarchy()
        bindState()
        installSpacesStripWheel()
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
        var topBar = TopBarView(
            store: store,
            theme: theme,
            uiState: topBarUIState,
            onToggleSidebar: { [weak self] in self?.toggleSidebar() },
            onOpenOmnibar: { [weak self] in self?.toggleOmnibar() },
            onSplitHorizontal: { [weak self] in self?.splitHorizontal() },
            onSplitVertical: { [weak self] in self?.splitVertical() },
            onToggleInspector: { [weak self] in self?.toggleInspector() }
        )
        topBar.onJumpToAttention = { [weak self] in self?.jumpToAttention() }
        topBarHost = NSHostingView(rootView: topBar)
        topBarHost.safeAreaRegions = []
        rootView.addSubview(topBarHost)

        topHairline.wantsLayer = true
        rootView.addSubview(topHairline)

        // Sidebar
        var sidebar = SidebarView(
            store: store,
            theme: theme,
            onNewTab: { [weak self] in self?.newTab() },
            onCreateSpace: { [weak self] in self?.promptCreateSpace() },
            onRenameSpace: { [weak self] spaceID in self?.promptRenameSpace(spaceID) },
            onDeleteSpace: { [weak self] spaceID in self?.promptDeleteSpace(spaceID) },
            onRenameTab: { [weak self] tabID in self?.promptRenameTab(tabID) },
            onCloseTab: { [weak self] tabID in self?.closeTab(tabID) },
            onSaveBlueprint: { [weak self] tabID in self?.promptSaveBlueprint(tabID) },
            onCreateWorktree: { [weak self] repoRoot in self?.promptCreateWorktree(repoRoot: repoRoot) },
            onRemoveWorktree: { [weak self] repoRoot, wt in self?.promptRemoveWorktree(repoRoot: repoRoot, worktree: wt) },
            onSplitWithDirectory: { [weak self] dir in
                guard let self else { return }
                _ = self.store.splitFocusedPane(axis: .horizontal, cwd: dir)
            }
        )
        sidebar.onNewAgentTab = { [weak self] agent in self?.newAgentTab(agent) }
        sidebarHost = NSHostingView(rootView: sidebar)
        rootView.addSubview(sidebarHost)

        // Center stage: the terminal sits on the chrome as a rounded card (Arc-style).
        leftDivider.showsIdleLine = false
        rightDivider.showsIdleLine = false
        stageShadow.wantsLayer = true
        rootView.addSubview(stageShadow)
        centerContainer.wantsLayer = true
        centerContainer.layer?.cornerRadius = 10
        centerContainer.layer?.cornerCurve = .continuous
        centerContainer.layer?.masksToBounds = true
        centerContainer.layer?.borderWidth = 0.5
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
        splitContainer.onRenameLeaf = { [weak self] leafID in
            self?.promptRenamePane(leafID: leafID)
        }
        splitContainer.onCloseLeaf = { [weak self] leafID in
            guard let self, let tabID = self.store.state.activeTabID else { return }
            self.store.setFocusedLeaf(leafID, in: tabID)
            self.closeActiveTab()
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
                // Back from Quick Look (or another app) while browsing Files: stay in the tree,
                // so Space → look → ↓ keeps moving through files instead of typing into a shell.
                guard let self, !self.focusIsInInspector else { return }
                self.focusActiveTerminal()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.markVisiblePanesSeen()
            }
        }

        GhosttyRuntime.shared.onSurfaceRequestedSplit = { [weak self] _, axis in
            self?.splitFocused(axis: axis)
        }
        GhosttyRuntime.shared.onSurfaceRequestedNewTab = { [weak self] in
            self?.newTab()
        }
        GhosttyRuntime.shared.onWindowCommand = { [weak self] command in
            guard let self else { return }
            switch command {
            case .toggleFullscreen:
                self.window?.toggleFullScreen(nil)
            case .closeTab:
                self.closeActiveTab()
            case .focusSplit(let delta):
                self.store.cycleFocusedLeaf(delta: delta)
            }
        }
        GhosttyRuntime.shared.onOpenLocalFile = { [weak self] url, _ in
            guard let self else { return }
            self.store.revealInFiles(url)
            self.syncInspectorVisibility()
            self.layoutZones()
        }
    }

    /// What the center split view depends on. Pane metadata (titles, cwd, agent status, ports)
    /// changes constantly and must not rebuild the split tree or move keyboard focus.
    private struct RenderKey: Equatable {
        let tabID: String?
        let root: SplitNode?
        let focusedLeafID: String?
    }

    private struct PanelKey: Equatable {
        let sidebarVisible: Bool
        let inspectorVisible: Bool
    }

    /// A mouse wheel only scrolls up and down; over the spaces strip (which only scrolls
    /// sideways) it scrolls the strip, like a browser's tab strip. Trackpads swipe sideways
    /// already and are left alone.
    private func installSpacesStripWheel() {
        stripWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window, !event.hasPreciseScrollingDeltas,
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                  self.scrollSpacesStrip(lines: event.scrollingDeltaY, at: event.locationInWindow) else { return event }
            return nil
        }
    }

    /// Scrolls the strip sideways by wheel lines if `point` (window coordinates) is over it and
    /// it has somewhere to go; false otherwise (the wheel then does what it always does).
    func scrollSpacesStrip(lines: CGFloat, at point: NSPoint) -> Bool {
        guard let strip = spacesStrip(), let document = strip.documentView,
              strip.bounds.contains(strip.convert(point, from: nil)) else { return false }
        let clip = strip.contentView
        let maxX = document.frame.width - clip.bounds.width
        guard maxX > 0 else { return false }
        var origin = clip.bounds.origin
        // A wheel notch is a line: 16 pt, a few notches a space pill.
        origin.x = min(max(0, origin.x - lines * 16), maxX)
        clip.scroll(to: origin)
        strip.reflectScrolledClipView(clip)
        return true
    }

    /// The sidebar's sideways-scrolling strip: wider inside than out, one row tall.
    private func spacesStrip() -> NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView, let doc = sv.documentView,
               doc.frame.width > sv.contentView.bounds.width + 1, sv.bounds.height <= 44 { return sv }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return sidebarHost.flatMap(find)
    }

    private func bindState() {
        store.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.stateDidChange()
            }
            .store(in: &cancellables)

        theme.$palette
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyTheme()
            }
            .store(in: &cancellables)

        store.$interruptedConversations
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updatePaneHeaders()
            }
            .store(in: &cancellables)

        // objectWillChange fires before the value is stored: apply on the next turn.
        ArctySettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applySettings()
            }
            .store(in: &cancellables)

        ArctySettings.shared.$terminalPadding.dropFirst().removeDuplicates().map { _ in () }
            .merge(with: ArctySettings.shared.$terminalTheme.dropFirst().removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { _ in GhosttyRuntime.shared.reloadConfig() }
            .store(in: &cancellables)

        // Typing goes back to the terminal once an in-place rename ends.
        store.$renamingTabID
            .removeDuplicates()
            .dropFirst()
            .filter { $0 == nil }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.focusActiveTerminal() }
            .store(in: &cancellables)
    }

    private func applyTheme() {
        let p = theme.palette
        window?.appearance = NSAppearance(named: p.isDark ? .darkAqua : .aqua)
        window?.backgroundColor = p.surfaceTopbar
        rootView.layer?.backgroundColor = p.surfaceBase.cgColor
        lastSpaceTintKey = nil
        updateSpaceTint()
        centerContainer.layer?.backgroundColor = p.terminalBg.cgColor
        centerContainer.layer?.borderColor = (p.isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.06)).cgColor
        if let shadowLayer = stageShadow.layer {
            shadowLayer.backgroundColor = p.terminalBg.cgColor
            shadowLayer.cornerRadius = 10
            shadowLayer.cornerCurve = .continuous
            shadowLayer.shadowColor = NSColor.black.cgColor
            shadowLayer.shadowOpacity = p.isDark ? 0.35 : 0.08
            shadowLayer.shadowRadius = p.isDark ? 4 : 8
            shadowLayer.shadowOffset = CGSize(width: 0, height: -2)
        }
        topHairline.isHidden = true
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
                        // To the agent, even when a shell pane has focus.
                        guard let self, let pane = self.store.agentTarget() ?? self.store.focusedTerminalPane() else { return }
                        self.deliver(ref, to: pane)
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
            // Closing it while the file tree has focus would leave keys going nowhere.
            let hadFocus = focusIsInInspector
            inspectorHost?.removeFromSuperview()
            inspectorHost = nil
            rightDivider.isHidden = true
            if hadFocus { focusActiveTerminal() }
        }
    }

    private var focusIsInInspector: Bool {
        guard let host = inspectorHost, let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: host)
    }

    // Quick Look panel: the window controls it, so the Files tab's previews have a proper owner.
    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = QuickLook.shared }
    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil }

    /// Tints the chrome with the active space's color; animates when switching spaces.
    private func updateSpaceTint() {
        let p = theme.palette
        let hex = store.state.spaces.first(where: { $0.id == store.state.activeSpaceID })?.accentHex ?? "#2B8FFF"
        let strength = ArctySettings.shared.spaceTint
        let key = "\(hex)|\(strength.rawValue)|\(p.isDark)"
        guard key != lastSpaceTintKey else { return }
        let animate = lastSpaceTintKey != nil && !Motion.reduced
        lastSpaceTintKey = key
        if spaceTintView.superview == nil {
            // Layer-hosting view at the bottom of the stack; AppKit owns the other sublayers.
            spaceTintView.layer = spaceTint
            spaceTintView.wantsLayer = true
            // An even wash, a touch stronger under the title bar: the chrome reads as one
            // surface in the space's color rather than a spotlight in one corner.
            spaceTint.startPoint = CGPoint(x: 0.5, y: 1)
            spaceTint.endPoint = CGPoint(x: 0.5, y: 0)
            spaceTint.locations = [0, 0.4, 1]
            rootView.addSubview(spaceTintView, positioned: .below, relativeTo: nil)
            spaceTintView.frame = rootView.bounds
        }
        // Toned down: saturated swatches over gray chrome turn muddy; a calmer hue sits better.
        let base = (NSColor(hex: hex) ?? p.accent).usingColorSpace(.sRGB) ?? p.accent
        let color = NSColor(hue: base.hueComponent, saturation: base.saturationComponent * 0.8,
                            brightness: base.brightnessComponent, alpha: 1)
        let strong = strength.alpha * (p.isDark ? 1 : 0.8)
        let colors = [
            color.withAlphaComponent(strong).cgColor,
            color.withAlphaComponent(strong * 0.8).cgColor,
            color.withAlphaComponent(strong * 0.6).cgColor
        ]
        CATransaction.begin()
        if animate {
            CATransaction.setAnimationDuration(0.4)
            CATransaction.setAnimationTimingFunction(DS.caEase())
        } else {
            CATransaction.setDisableActions(true)
        }
        spaceTint.colors = colors
        CATransaction.commit()
    }

    public func layoutZones() {
        let bounds = rootView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        spaceTintView.frame = bounds

        let hitStrip: CGFloat = 9
        let bodyHeight = max(100, bounds.height - topBarHeight)
        topBarHost.frame = NSRect(x: 0, y: bounds.height - topBarHeight, width: bounds.width, height: topBarHeight)
        topHairline.frame = NSRect(x: 0, y: bodyHeight, width: bounds.width, height: 1)

        // Outer margin around the stage card where no panel borders it.
        let margin: CGFloat = 8
        var leftEdge: CGFloat = margin
        if store.state.sidebarVisible {
            let clampedLeft = floor(min(max(sidebarWidth, 170), max(170, bounds.width * 0.38)))
            sidebarHost.isHidden = false
            leftDivider.isHidden = false
            sidebarHost.frame = NSRect(x: 0, y: 0, width: clampedLeft, height: bodyHeight)
            leftDivider.frame = NSRect(x: floor(clampedLeft - hitStrip / 2), y: margin, width: hitStrip, height: bodyHeight - margin)
            leftEdge = clampedLeft
        } else {
            sidebarHost.isHidden = true
            leftDivider.isHidden = true
        }

        var rightEdge: CGFloat = bounds.width - margin
        if store.state.inspectorVisible, let inspectorHost {
            let clampedRight = floor(min(max(inspectorWidth, 280), max(280, bounds.width * 0.55)))
            inspectorHost.frame = NSRect(x: bounds.width - clampedRight, y: 0, width: clampedRight, height: bodyHeight)
            rightDivider.frame = NSRect(x: floor(bounds.width - clampedRight - hitStrip / 2), y: margin, width: hitStrip, height: bodyHeight - margin)
            rightEdge = bounds.width - clampedRight
        }

        let centerW = max(120, rightEdge - leftEdge)
        let stageFrame = NSRect(x: leftEdge, y: margin, width: centerW, height: bodyHeight - margin)
        centerContainer.frame = stageFrame
        stageShadow.frame = stageFrame
        let stageHeight = stageFrame.height

        splitContainer.frame = NSRect(x: 0, y: 0, width: centerW, height: max(80, stageHeight))

        if let omnibarBackdrop {
            omnibarBackdrop.frame = bounds
        }
    }

    private func stateDidChange() {
        let state = store.state
        let panels = PanelKey(sidebarVisible: state.sidebarVisible, inspectorVisible: state.inspectorVisible)
        if panels != lastPanelKey {
            lastPanelKey = panels
            syncInspectorVisibility()
            layoutZones()
        }

        updatePaneHeaders()
        updateSpaceTint()
        updateDockBadge()
        updateWindowTitle()
        markVisiblePanesSeen()

        let tab = store.activeTab
        let key = RenderKey(tabID: tab?.id, root: tab?.rootNode, focusedLeafID: tab?.focusedLeafID)
        guard key != lastRenderKey else { return }
        let previous = lastRenderKey
        lastRenderKey = key
        // Only move keyboard focus when the user switched tabs or panes; a divider drag
        // (ratio change) must not yank focus out of e.g. the inspector.
        let focusChanged = previous?.tabID != key.tabID || previous?.focusedLeafID != key.focusedLeafID
        renderActiveTab(moveFocus: focusChanged)
    }

    private func renderActiveTab(moveFocus: Bool = true) {
        guard let tab = store.activeTab else { return }
        lastRenderKey = RenderKey(tabID: tab.id, root: tab.rootNode, focusedLeafID: tab.focusedLeafID)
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
                    initialCommand: meta?.initialCommand,
                    initialInput: self.store.takePendingInput(for: paneID)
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
                view.onSurfaceExited = { [weak self] exitedPaneID in
                    self?.handlePaneExited(exitedPaneID)
                }
                return view
            case .preview(let target):
                return NSTextField(labelWithString: "Preview: \(target.path)")
            }
        }

        updatePaneHeaders()
        layoutZones()
        if moveFocus {
            focusActiveTerminal()
        }
    }

    /// The title bar hides it, but the Window menu, Mission Control, the Dock and VoiceOver use it.
    private func updateWindowTitle() {
        guard let window else { return }
        let pane = store.focusedTerminalPane()
        let tabTitle = store.activeTab.map { store.displayTitle(for: $0) } ?? "Arcty"
        let folder = pane.map { WorkspaceStore.folderLabel(for: $0.cwd) }
        let title = folder.map { $0 == tabTitle ? tabTitle : "\(tabTitle) — \($0)" } ?? tabTitle
        if window.title != title { window.title = title }
    }

    // MARK: - Pane identity & attention

    private func updatePaneHeaders() {
        guard let tab = store.activeTab else { return }
        // A conversation cut off when the pane's session died: offer it back in that pane.
        splitContainer.updateInterrupted(
            store.interruptedConversations,
            resume: { [weak self] paneID in
                self?.store.resumeInterrupted(paneID: paneID)
                self?.focusActiveTerminal()
            },
            dismiss: { [weak self] paneID in
                self?.store.dismissInterrupted(paneID: paneID)
            }
        )
        guard ArctySettings.shared.showPaneHeaders else {
            splitContainer.updateHeaders([:])
            return
        }
        let names = store.paneNames(in: tab)
        // Folder / branch shared by the tab are already in the title bar; a header only names
        // them when its pane is somewhere else (first pane = baseline, so focus moves don't
        // make headers flicker).
        let baseline = tab.rootNode.allTerminalPaneIDs.first.flatMap { store.state.panes[$0] }
        var infos: [String: PaneHeaderInfo] = [:]
        for leafID in tab.rootNode.allLeafIDs {
            guard case .terminal(let paneID) = tab.rootNode.content(forLeafID: leafID),
                  let pane = store.state.panes[paneID] else { continue }
            infos[leafID] = Self.headerInfo(for: pane, name: names[paneID] ?? pane.displayName, baseline: baseline)
        }
        splitContainer.updateHeaders(infos)
    }

    private static func headerInfo(for pane: PaneMetadata, name: String, baseline: PaneMetadata?) -> PaneHeaderInfo {
        let folder = WorkspaceStore.folderLabel(for: pane.cwd)
        var detail: String?
        switch pane.activity {
        case .waiting: detail = "Needs you"
        case .finished: detail = "Done"
        default: break
        }
        // Same rule as the sidebar: the logo says which agent, the title says what it's doing.
        // The agent's name only shows when there's no task yet (or you named the pane).
        var name = name
        if pane.agentCLI != .none, pane.customName == nil, let topic = pane.agentTopic {
            name = topic
        } else if let topic = pane.agentTopic {
            detail = detail.map { "\($0) · \(topic)" } ?? topic
        }
        var location: [String] = []
        if name != folder, pane.cwd != baseline?.cwd { location.append(folder) }
        if let branch = pane.gitBranch, !branch.isEmpty, branch != baseline?.gitBranch { location.append(branch) }
        if let port = pane.listeningPorts.first {
            location.append(pane.listeningPorts.count > 1 ? ":\(port) +\(pane.listeningPorts.count - 1)" : ":\(port)")
        }
        return PaneHeaderInfo(activity: pane.activity, agent: pane.agentCLI, name: name, detail: detail, location: location.joined(separator: " · "))
    }

    /// Panes on screen while Arcty is frontmost count as seen: drop their "finished" badge and
    /// the notification that announced it.
    private func markVisiblePanesSeen() {
        guard NSApp.isActive, let window, window.isVisible, !window.isMiniaturized else { return }
        let visible = store.visiblePaneIDs
        let flagged = visible.filter { store.state.panes[$0]?.needsAttention == true }
        guard !flagged.isEmpty else { return }
        // Defer: this runs inside a state publish.
        DispatchQueue.main.async { [weak self] in
            self?.store.clearAttention(for: flagged)
            flagged.forEach(AgentProcessMonitor.withdrawNotification(for:))
        }
    }

    /// Dock badge = number of panes that need the user (waiting for input or finished unseen).
    private func updateDockBadge() {
        let count = ArctySettings.shared.dockBadge
            ? store.state.panes.values.filter { $0.activity == .waiting || $0.activity == .finished }.count
            : 0
        let label = count > 0 ? "\(count)" : nil
        if NSApp.dockTile.badgeLabel != label {
            NSApp.dockTile.badgeLabel = label
        }
    }

    private func promptRenamePane(leafID: String) {
        guard let window, let tab = store.activeTab,
              case .terminal(let paneID) = tab.rootNode.content(forLeafID: leafID),
              let pane = store.state.panes[paneID] else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Pane"
        alert.informativeText = "Shown in the pane's title bar and the sidebar. Leave empty to use the automatic name."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = pane.customName ?? ""
        field.placeholderString = pane.agentCLI != .none ? pane.agentCLI.displayName : WorkspaceStore.folderLabel(for: pane.cwd)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.store.renamePane(paneID: paneID, name: field.stringValue)
                self?.focusActiveTerminal()
            }
        }
    }

    /// ⌘J: cycles through panes whose agent waits for input (first) or finished unseen.
    @objc public func jumpToAttention(_ sender: Any? = nil) {
        var waiting: [String] = []
        var finished: [String] = []
        for space in store.state.spaces {
            for tab in store.orderedTabs(in: space.id) {
                for paneID in tab.rootNode.allTerminalPaneIDs {
                    switch store.state.panes[paneID]?.activity {
                    case .waiting: waiting.append(paneID)
                    case .finished: finished.append(paneID)
                    default: break
                    }
                }
            }
        }
        let candidates = waiting + finished
        guard !candidates.isEmpty else {
            NSSound.beep()
            return
        }
        let current = store.focusedTerminalPane()?.id
        let next = current.flatMap { candidates.firstIndex(of: $0) }.map { candidates[($0 + 1) % candidates.count] }
            ?? candidates[0]
        revealPane(next)
    }

    @objc public func renameFocusedPane(_ sender: Any? = nil) {
        guard let tab = store.activeTab else { return }
        promptRenamePane(leafID: tab.focusedLeafID)
    }

    /// The pane's shell / command exited: close it like Ghostty does instead of leaving a dead view.
    private func handlePaneExited(_ paneID: String) {
        for detached in store.closeExitedPane(paneID) {
            TabSleepingController.shared.detachSurface(for: detached)
        }
    }

    public func focusActiveTerminal() {
        guard !isOmnibarVisible, let tab = store.activeTab else { return }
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
        bringToFront()
        _ = store.createTab(cwd: store.preferredNewTabDirectory())
    }

    /// Shows the main window (it may be closed or behind Settings) and makes it key.
    public func bringToFront() {
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    @objc public func showSettings(_ sender: Any? = nil) {
        SettingsWindowController.shared.show()
    }

    /// Re-applies everything a Settings change can affect (all cheap and idempotent).
    private func applySettings() {
        updateSpaceTint()
        splitContainer.updateFocusStyles()
        updatePaneHeaders()
        updateDockBadge()
    }

    /// New tab already running `agent` (falls back to a shell when the agent exits).
    public func newAgentTab(_ agent: AgentCLI, command: String? = nil) {
        store.createAgentTab(agent, command: command)
    }

    /// Cmd+W. Closing a whole tab is undoable (Cmd+Shift+T keeps its processes alive), but closing
    /// one split kills its session immediately — so ask first if something is still running there.
    @objc public func closeActiveTab(_ sender: Any? = nil) {
        // ⌘W while Settings, About or another window is in front closes that window.
        if sender is NSMenuItem, let key = NSApp.keyWindow, key !== window {
            key.performClose(sender)
            return
        }
        guard let tab = store.activeTab else { return }
        let isSplitClose = tab.rootNode.allLeafIDs.count > 1
        if isSplitClose, ArctySettings.shared.confirmClosingBusyPane,
           let pane = store.focusedTerminalPane(), let window, let busy = pane.busyDescription {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Stop “\(busy)” and Close This Pane?"
            alert.informativeText = "Closing the pane ends the process. Closed tabs can be reopened, but closed panes can't."
            alert.addButton(withTitle: "Close Pane")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                Task { @MainActor in self?.performCloseFocused() }
            }
            return
        }
        performCloseFocused()
    }

    private func performCloseFocused() {
        for paneID in store.closeFocusedPaneOrTab() {
            TabSleepingController.shared.detachSurface(for: paneID)
        }
    }

    private func closeTab(_ tabID: String) {
        guard let tab = store.state.tabs.first(where: { $0.id == tabID }) else { return }
        for paneID in tab.rootNode.allTerminalPaneIDs {
            TabSleepingController.shared.detachSurface(for: paneID)
        }
        store.closeTab(tabID)
    }

    /// Selects the tab containing a pane and focuses that pane (notification click).
    public func revealPane(_ paneID: String) {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        store.focusPane(paneID)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc public func newSpace(_ sender: Any? = nil) {
        bringToFront()
        promptCreateSpace()
    }

    /// Creates a worktree for the repository of the focused pane (or the space's root folder).
    @objc public func newWorktree(_ sender: Any? = nil) {
        bringToFront()
        let space = store.state.spaces.first(where: { $0.id == store.state.activeSpaceID })
        let candidates = [store.focusedTerminalPane()?.cwd, space?.rootDirectory].compactMap { $0 }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let root = candidates.lazy.compactMap { GitWorktreeService.repoRoot(for: $0) }.first
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    if let root {
                        self.promptCreateWorktree(repoRoot: root)
                    } else {
                        let alert = NSAlert()
                        alert.messageText = "Can't Create a Worktree Here"
                        alert.informativeText = "The focused pane isn't in a Git repository. Switch to a folder inside a repository, then try again."
                        alert.beginSheetModal(for: window)
                    }
                }
            }
        }
    }

    @objc public func renameActiveTab(_ sender: Any? = nil) {
        guard let tabID = store.state.activeTabID else { return }
        promptRenameTab(tabID)
    }

    @objc public func openGhosttyConfig(_ sender: Any? = nil) {
        GhosttyRuntime.shared.openConfigFile()
    }

    @objc public func reloadGhosttyConfig(_ sender: Any? = nil) {
        GhosttyRuntime.shared.reloadConfig()
    }

    @objc public func findInTerminal(_ sender: Any? = nil) {
        focusedSurfaceView()?.performBindingAction("start_search")
    }

    /// Debug hook: one ARCTY_DEBUG_STEPS step (see AppDelegate.applyDebugHooks).
    public func debugStep(_ step: String) {
        FileHandle.standardError.write(Data("ARCTY_DEBUG_STEPS → \(step)\n".utf8))
        if step == "split" { splitHorizontal() }
        if step == "sidebar" { toggleSidebar() }
        if step == "omnibar" { toggleOmnibar(initialQuery: "") }
        // close / reopen: the window's close button, then a Dock click (logs whether it is on screen).
        if step == "close" { window?.performClose(nil) }
        if step == "reopen" { _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false) }
        if ["close", "reopen", "omnibar"].contains(step) {
            FileHandle.standardError.write(Data("window visible: \(window?.isVisible == true)\n".utf8))
        }
        if step.hasPrefix("settings="), let section = SettingsSection(rawValue: String(step.dropFirst("settings=".count))) {
            SettingsWindowController.shared.show(section)
        }
        // size=<w>x<h> sets the window's content size (points) for screenshots. The window frame
        // autosave is shared with the everyday Arcty, so it is switched off first.
        if step.hasPrefix("size="), let window {
            let wh = step.dropFirst("size=".count).split(separator: "x").compactMap { Double($0) }
            if wh.count == 2 {
                window.setFrameAutosaveName("")
                window.setContentSize(NSSize(width: wh[0], height: wh[1]))
                layoutZones()
            }
        }
        // snapshot=<png> draws the main window, settingsshot=<png> the Settings window, through
        // the app itself: no screen-recording permission needed.
        let shot: (prefix: String, window: NSWindow?)? = step.hasPrefix("snapshot=") ? ("snapshot=", window)
            : step.hasPrefix("settingsshot=") ? ("settingsshot=", SettingsWindowController.shared.window)
            : nil
        if let shot, let view = shot.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(step.dropFirst(shot.prefix.count))))
        }
        if step.hasPrefix("spaces=") {
            for name in step.dropFirst("spaces=".count).split(separator: "+") { store.createSpace(name: String(name)) }
        }
        if step == "hscroll", let strip = spacesStrip() {
            // Three wheel notches down over the spaces strip.
            let center = strip.convert(NSPoint(x: strip.bounds.midX, y: strip.bounds.midY), to: nil)
            let before = strip.contentView.bounds.origin.x
            let handled = scrollSpacesStrip(lines: -3, at: center)
            FileHandle.standardError.write(Data("  hscroll: handled=\(handled) x \(before) → \(strip.contentView.bounds.origin.x)\n".utf8))
        }
        if step == "keeper" {
            ConversationKeeper.track()
        }
        if step == "interrupted" {
            let panes = store.state.panes.values.map { "\($0.id.prefix(8)) agent=\($0.agentCLI.rawValue) session=\($0.agentSession?.sessionID.prefix(8) ?? "-")" }
            FileHandle.standardError.write(Data("  panes: \(panes.joined(separator: "; "))\n  interrupted: \(store.interruptedConversations.mapValues { "\($0.agent.rawValue) \($0.title.prefix(30))" })\n".utf8))
        }
        if step == "resumeinterrupted", let paneID = store.interruptedConversations.keys.first {
            store.resumeInterrupted(paneID: paneID)
        }
        if step == "responder" {
            let name = window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            FileHandle.standardError.write(Data("  responder=\(name) omnibar=\(isOmnibarVisible)\n".utf8))
        }
        if step == "esc", let window,
           let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                                        charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
            // Through the app's event queue, like a real key: monitors and responders see it.
            NSApp.postEvent(event, atStart: false)
        }
        if step == "hide" { NSApp.hide(nil) }
        if step == "unhide" { NSApp.unhide(nil) }
        if step == "minimize" { window?.miniaturize(nil) }
        if step == "restore" { window?.deminiaturize(nil) }
        if step == "orderout" { window?.orderOut(nil) }
        if step == "orderfront" { window?.orderFront(nil) }
        if step == "dropring" {
            func walk(_ view: NSView) {
                (view as? AgentAvatarView)?.dropAnimationForTesting()
                view.subviews.forEach(walk)
            }
            if let root = window?.contentView { walk(root) }
        }
        if step == "rings" {
            // Every status avatar on screen: which state it shows and whether it is animating.
            func walk(_ view: NSView) {
                if let avatar = view as? AgentAvatarView, avatar.window != nil {
                    FileHandle.standardError.write(Data("  ring \(avatar.agent.rawValue) \(avatar.activity) animating=\(avatar.isAnimatingStatus)\n".utf8))
                }
                view.subviews.forEach(walk)
            }
            if let root = window?.contentView { walk(root) }
            FileHandle.standardError.write(Data("  avatars created=\(AgentAvatarView.created) animation starts=\(AgentAvatarView.animationStarts)\n".utf8))
        }
        if step == "space" { selectNextSpace() }
        if step.hasPrefix("resume=") {
            // The newest saved conversation of that agent, resumed through ARCTY_DEBUG_AGENT_EXE
            // (the fake agent) so nothing real starts.
            let agent = AgentCLI(rawValue: String(step.dropFirst("resume=".count)))
            guard let session = AgentSessionHistory.load().first(where: { $0.agent == agent }),
                  var command = session.resumeCommand, let exe = session.agent.executable else { return }
            if let fake = ProcessInfo.processInfo.environment["ARCTY_DEBUG_AGENT_EXE"] {
                command = fake + command.dropFirst(exe.count)
            }
            FileHandle.standardError.write(Data("  resume \(session.title.prefix(40)) in \(session.cwd)\n".utf8))
            store.createAgentTab(session.agent, cwd: session.cwd, command: command)
        }
        if step == "send" {
            focusedSurfaceView()?.performBindingAction("select_all")
            sendSelectionToAgent(nil)
        }
        if step.hasPrefix("prompt=") {
            var rest = String(step.dropFirst("prompt=".count))
            let newTab = rest.hasSuffix("!")
            if newTab { rest.removeLast() }
            let fields = rest.split(separator: "=", maxSplits: 1).map(String.init)
            let cwd = store.focusedTerminalPane()?.cwd ?? NSHomeDirectory()
            guard let prompt = PromptLibrary.load(repoRoot: GitWorktreeService.repoRoot(for: cwd)).first(where: { $0.id == fields.first }) else {
                FileHandle.standardError.write(Data("ARCTY_DEBUG_STEPS: no prompt \(rest)\n".utf8))
                return
            }
            runPrompt(prompt, input: fields.count > 1 ? fields[1] : nil, newTab: newTab)
        }
    }

    /// Debug hook: runs a search in the focused pane (see AppDelegate.applyDebugHooks).
    public func debugSearch(_ text: String) {
        focusedSurfaceView()?.performBindingAction("search:\(text)")
    }

    @objc public func findNext(_ sender: Any? = nil) {
        focusedSurfaceView()?.performBindingAction("navigate_search:next")
    }

    @objc public func findPrevious(_ sender: Any? = nil) {
        focusedSurfaceView()?.performBindingAction("navigate_search:previous")
    }

    @objc public func increaseFontSize(_ sender: Any? = nil) {
        focusedSurfaceView()?.performBindingAction("increase_font_size:1")
    }

    @objc public func decreaseFontSize(_ sender: Any? = nil) {
        focusedSurfaceView()?.performBindingAction("decrease_font_size:1")
    }

    @objc public func resetFontSize(_ sender: Any? = nil) {
        focusedSurfaceView()?.performBindingAction("reset_font_size")
    }

    @objc public func openProjectPage(_ sender: Any? = nil) {
        if let url = URL(string: "https://github.com/dogxii/Arcty") {
            NSWorkspace.shared.open(url)
        }
    }

    private func focusedSurfaceView() -> TerminalSurfaceView? {
        guard let pane = store.focusedTerminalPane() else { return nil }
        return TabSleepingController.shared.existingSurface(for: pane.id)
    }

    @objc public func reopenClosedTab(_ sender: Any? = nil) {
        bringToFront()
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

    @objc public func selectPrevSpace(_ sender: Any? = nil) {
        store.selectAdjacentSpace(delta: -1)
    }

    @objc public func selectNextSpace(_ sender: Any? = nil) {
        store.selectAdjacentSpace(delta: 1)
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

    @objc public func toggleOmnibar(_ sender: Any? = nil) {
        toggleOmnibar(initialQuery: "")
    }

    public func toggleOmnibar(initialQuery: String) {
        if isOmnibarVisible {
            // Left open in a closed window: show it again rather than closing it unseen.
            if window?.isVisible == false {
                bringToFront()
                return
            }
            omnibarBackdrop?.removeFromSuperview()
            omnibarBackdrop = nil
            isOmnibarVisible = false
            if let monitor = omnibarKeyMonitor { NSEvent.removeMonitor(monitor) }
            omnibarKeyMonitor = nil
            focusActiveTerminal()
            return
        }
        // esc belongs to the palette while it is open, wherever focus is: it must never reach
        // a terminal, where it would interrupt the agent.
        let keys = OmnibarKeys()
        omnibarKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isOmnibarVisible, event.window === self.window, event.keyCode == 53 else { return event }
            keys.escapes += 1
            return nil
        }

        bringToFront()
        isOmnibarVisible = true
        let backdrop = DismissibleBackdropView(frame: rootView.bounds)
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.36).cgColor
        backdrop.onDismiss = { [weak self] in
            self?.toggleOmnibar()
        }

        let omnibar = OmnibarView(
            store: store,
            theme: theme,
            initialQuery: initialQuery,
            keys: keys,
            onCommand: { [weak self] command in
                self?.perform(command)
            },
            onRunPrompt: { [weak self] prompt, input, newTab in
                self?.runPrompt(prompt, input: input, newTab: newTab)
            },
            onDismiss: { [weak self] in
                guard let self, self.isOmnibarVisible else { return }
                self.toggleOmnibar()
            }
        )
        let host = NSHostingView(rootView: omnibar)
        host.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(host)
        NSLayoutConstraint.activate([
            host.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            host.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 72)
        ])

        rootView.addSubview(backdrop)
        omnibarBackdrop = backdrop
        // Take focus from the terminal for the search field ourselves: SwiftUI's focus request
        // alone can leave the terminal first responder, and then typing (and esc) went there.
        focusOmnibarField(in: host, attempts: 10)
    }

    private func focusOmnibarField(in host: NSView, attempts: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isOmnibarVisible, let window = self.window else { return }
            func field(in view: NSView) -> NSTextField? {
                if let f = view as? NSTextField, f.isEditable { return f }
                for sub in view.subviews { if let f = field(in: sub) { return f } }
                return nil
            }
            if let field = field(in: host) {
                if (window.firstResponder as? NSTextView)?.delegate as? NSTextField !== field {
                    window.makeFirstResponder(field)
                }
            } else if attempts > 0 {
                self.focusOmnibarField(in: host, attempts: attempts - 1)
            }
        }
    }

    private func perform(_ command: OmnibarCommand) {
        switch command {
        case .newTab: newTab()
        case .newSpace: promptCreateSpace()
        case .newWorktree: newWorktree()
        case .splitRight: splitHorizontal()
        case .splitDown: splitVertical()
        case .closePane: closeActiveTab()
        case .reopenClosedTab: reopenClosedTab()
        case .renameTab: renameActiveTab()
        case .renamePane: renameFocusedPane()
        case .jumpToAttention: jumpToAttention()
        case .saveBlueprint:
            if let tabID = store.state.activeTabID { promptSaveBlueprint(tabID) }
        case .toggleSidebar: toggleSidebar()
        case .toggleInspector: toggleInspector()
        case .biggerText: increaseFontSize()
        case .smallerText: decreaseFontSize()
        case .resetText: resetFontSize()
        case .settings: showSettings()
        case .openConfig: openGhosttyConfig()
        case .reloadConfig: reloadGhosttyConfig()
        case .editPrompts: NSWorkspace.shared.open(PromptLibrary.ensurePersonalFolder())
        }
    }

    /// File › Prompts… (⌘P): the Omnibar listing prompts.
    @objc public func showPrompts(_ sender: Any? = nil) {
        if isOmnibarVisible { toggleOmnibar() }
        toggleOmnibar(initialQuery: "/")
    }

    /// Fills a prompt's variables and sends it to the open agent (not submitted, so you see it
    /// first), or starts a new agent tab with it, in a new worktree if the prompt asks for one.
    func runPrompt(_ prompt: AgentPrompt, input: String?, newTab forceNewTab: Bool) {
        let focused = store.focusedTerminalPane()
        let cwd = focused?.cwd ?? NSHomeDirectory()
        let target = store.agentTarget()
        let opensTab = forceNewTab || prompt.opensTab || target == nil
        guard let agent = prompt.agent ?? target?.agentCLI ?? AgentLauncher.shared.offered.first else {
            NSSound.beep()
            return
        }
        let gathered = PromptContext(
            selection: focused.flatMap { TabSleepingController.shared.existingSurface(for: $0.id)?.selectionText() },
            branch: focused?.gitBranch,
            clipboard: NSPasteboard.general.string(forType: .string),
            input: input
        )
        let selectedFile = store.selectedFileInFiles
        let body = prompt.body
        let wantsWorktree = prompt.worktree
        let taskName = input?.isEmpty == false ? input! : prompt.title

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var context = gathered
            let root = GitWorktreeService.repoRoot(for: cwd)
            if body.contains("{{diff}}"), let root { context.diff = PromptLibrary.diff(repoRoot: root) }
            if let selectedFile {
                let base = (root ?? cwd).hasSuffix("/") ? (root ?? cwd) : (root ?? cwd) + "/"
                context.file = selectedFile.path.hasPrefix(base) ? String(selectedFile.path.dropFirst(base.count)) : selectedFile.path
            }
            var launchDir = cwd
            var failure: String?
            if wantsWorktree {
                if let root {
                    switch Self.createTaskWorktree(repoRoot: root, task: taskName) {
                    case .success(let path): launchDir = path
                    case .failure(let error): failure = GitWorktreeService.friendlyReason(for: error) ?? error.localizedDescription
                    }
                } else {
                    failure = "The focused pane isn't in a Git repository."
                }
            }
            let text = PromptLibrary.expand(body, context)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let failure {
                        let alert = NSAlert()
                        alert.messageText = "Couldn't Create a Worktree for “\(prompt.title)”"
                        alert.informativeText = failure
                        if let window = self.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
                        return
                    }
                    if !opensTab, let target {
                        self.deliver(text, to: target)
                    } else {
                        self.startAgent(agent, with: text, in: launchDir)
                    }
                }
            }
        }
    }

    /// A worktree next to the repo on a new branch named after the task ("fix-login-redirect",
    /// "-2" if taken).
    nonisolated private static func createTaskWorktree(repoRoot: String, task: String) -> Result<String, Error> {
        let base = PromptLibrary.slug(task)
        var branch = base
        var n = 2
        while GitWorktreeService.branchExists(branch, repoRoot: repoRoot)
                || FileManager.default.fileExists(atPath: GitWorktreeService.defaultWorktreePath(repoRoot: repoRoot, branchName: branch)) {
            branch = "\(base)-\(n)"
            n += 1
        }
        return GitWorktreeService.createWorktree(repoDirectory: repoRoot, branchName: branch)
    }

    /// New tab running `agent` with `prompt` submitted. Agents whose prompt flag we don't know
    /// get it pasted once they've had a moment to start.
    private func startAgent(_ agent: AgentCLI, with prompt: String, in dir: String) {
        guard var exe = agent.executable else { return }
        // Dev profile: `ARCTY_DEBUG_AGENT_EXE=scripts/dev/bin/claude` runs the fake agent instead.
        if AppProfile.name != nil, let fake = ProcessInfo.processInfo.environment["ARCTY_DEBUG_AGENT_EXE"], !fake.isEmpty {
            exe = fake
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arcty-prompts", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + ".md")
        // A leading "-" would read as an option to the agent's CLI.
        let contents = prompt.hasPrefix("-") ? "\n" + prompt : prompt
        if (try? contents.write(to: file, atomically: true, encoding: .utf8)) != nil,
           let line = agent.launchLine(executable: exe, promptFile: file.path) {
            store.createAgentTab(agent, cwd: dir, command: line)
            return
        }
        guard let tab = store.createAgentTab(agent, cwd: dir, command: exe),
              let paneID = tab.rootNode.allTerminalPaneIDs.first else { return }
        let session = ZmxSessionManager.makeSessionName(paneID: paneID)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 5) {
            _ = ZmxSessionManager.shared.sendText(prompt, to: session, bracketedPaste: true)
        }
    }

    private func promptCreateSpace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Create Space"
        panel.message = "Choose a folder for the new space. Its tabs open there."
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
        alert.window.initialFirstResponder = field
        let guardEmpty = AlertFieldGuard(field: field, button: alert.buttons[0])
        alert.beginSheetModal(for: window) { [weak self] response in
            _ = guardEmpty
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.store.renameSpace(spaceID: spaceID, name: field.stringValue)
            }
        }
    }

    /// Renames in place in the sidebar, like Finder; a sheet only when the sidebar is hidden.
    private func promptRenameTab(_ tabID: String) {
        guard let window, let tab = store.state.tabs.first(where: { $0.id == tabID }) else { return }
        if store.state.sidebarVisible, tab.spaceID == store.state.activeSpaceID {
            store.renamingTabID = tabID
            return
        }
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.informativeText = "Leave empty to name the tab after its folder automatically."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = tab.customTitle ?? ""
        if let pane = store.primaryPane(of: tab) {
            field.placeholderString = WorkspaceStore.folderLabel(for: pane.cwd)
        }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                self?.store.renameTab(tabID: tabID, title: field.stringValue)
            }
        }
    }

    private func promptDeleteSpace(_ spaceID: String) {
        guard let window, let space = store.state.spaces.first(where: { $0.id == spaceID }) else { return }
        let tabCount = store.tabs(in: spaceID).count
        guard tabCount > 0 else {
            store.deleteSpace(spaceID: spaceID)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete Space “\(space.name)”?"
        let minutes = ArctySettings.shared.keepClosedTabsMinutes
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute]
        let span = formatter.string(from: TimeInterval(minutes * 60))
        let reopen = span.map { " You can reopen them with ⇧⌘T for \($0)." } ?? ""
        alert.informativeText = (tabCount == 1 ? "Its tab will be closed." : "Its \(tabCount) tabs will be closed.") + reopen
        alert.addButton(withTitle: "Delete Space")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                guard let self else { return }
                for tab in self.store.tabs(in: spaceID) {
                    for paneID in tab.rootNode.allTerminalPaneIDs {
                        TabSleepingController.shared.detachSurface(for: paneID)
                    }
                }
                self.store.deleteSpace(spaceID: spaceID)
            }
        }
    }

    private func promptSaveBlueprint(_ tabID: String) {
        guard let window, let tab = store.state.tabs.first(where: { $0.id == tabID }) else { return }
        let alert = NSAlert()
        alert.messageText = "Save Tab as Blueprint"
        alert.informativeText = "Saves this tab's panes, folders and agents so you can open the same setup from the sidebar."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "e.g. Codex + Claude Review"
        field.stringValue = store.displayTitle(for: tab)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save Blueprint")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let guardEmpty = AlertFieldGuard(field: field, button: alert.buttons[0])
        alert.beginSheetModal(for: window) { [weak self] response in
            _ = guardEmpty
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
        alert.informativeText = "Creates the branch in its own folder in \((URL(fileURLWithPath: repoRoot).deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath) and opens it in a new tab."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Branch name (e.g. feat/agent-review)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create Worktree")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let guardEmpty = AlertFieldGuard(field: field, button: alert.buttons[0])
        alert.beginSheetModal(for: window) { [weak self] response in
            _ = guardEmpty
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
                        errAlert.messageText = "Couldn't Create “\(branch)”"
                        errAlert.informativeText = GitWorktreeService.friendlyReason(for: err) ?? "Git said: \(err.localizedDescription)"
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
        alert.informativeText = "Deletes the folder \((worktree.path as NSString).abbreviatingWithTildeInPath). The branch is kept. A worktree with uncommitted changes can't be removed."
        alert.addButton(withTitle: "Remove Worktree")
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
                        errAlert.messageText = "Couldn't Remove “\(worktree.branch)”"
                        errAlert.informativeText = GitWorktreeService.friendlyReason(for: err) ?? "Git said: \(err.localizedDescription)"
                        errAlert.beginSheetModal(for: window)
                    }
                }
            }
        }
    }

    /// Edit › Send Selection to Agent (⇧⌘A), and the terminal's right-click menu. A selection from
    /// another pane arrives fenced and labelled so the agent knows what it is looking at; one from
    /// the agent's own pane (quoting its answer back) arrives as is.
    @objc public func sendSelectionToAgent(_ sender: Any?) {
        guard let source = store.focusedTerminalPane(),
              let text = TabSleepingController.shared.existingSurface(for: source.id)?.selectionText(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let target = store.agentTarget() else {
            NSSound.beep()
            return
        }
        deliver(target.id == source.id ? text : Self.fenced(text, from: source), to: target)
    }

    /// "From `npm test` in ~/app:" plus the text in a code fence longer than any it contains.
    static func fenced(_ text: String, from pane: PaneMetadata) -> String {
        let body = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        var fence = "```"
        while body.contains(fence) { fence += "`" }
        let what = pane.runningCommand.map { "`\($0)`" } ?? "the terminal"
        return "From \(what) in \(OmnibarView.tildify(pane.cwd)):\n\(fence)\n\(body)\n\(fence)\n"
    }

    /// Pastes `text` into `pane` without submitting it and puts you there to add to it: moving
    /// focus to the agent is the confirmation that it arrived.
    func deliver(_ text: String, to pane: PaneMetadata) {
        if let surfaceView = TabSleepingController.shared.existingSurface(for: pane.id), surfaceView.surface != nil {
            surfaceView.pasteText(text)
        } else {
            _ = ZmxSessionManager.shared.sendText(text, to: pane.zmxSessionName, bracketedPaste: true)
        }
        if store.focusedTerminalPane()?.id != pane.id { store.focusPane(pane.id) }
        DispatchQueue.main.async { [weak self] in
            if let view = TabSleepingController.shared.existingSurface(for: pane.id) {
                self?.window?.makeFirstResponder(view)
            }
        }
    }
}

// MARK: - Menu validation

extension MainWindowController: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        let mainIsKey = NSApp.keyWindow === window && window?.attachedSheet == nil
        let tab = store.activeTab
        let splitCount = tab?.rootNode.allLeafIDs.count ?? 0

        switch action {
        // Work from anywhere (they bring the main window forward).
        case #selector(showSettings(_:)), #selector(openGhosttyConfig(_:)), #selector(reloadGhosttyConfig(_:)),
             #selector(openProjectPage(_:)), #selector(jumpToAttention(_:)):
            return true
        case #selector(newTab(_:)), #selector(newSpace(_:)), #selector(newWorktree(_:)):
            return window?.attachedSheet == nil
        case #selector(sendSelectionToAgent(_:)):
            let target = store.agentTarget()
            menuItem.title = target.map { "Send Selection to \(store.numberedName(of: $0.id))" } ?? "Send Selection to Agent"
            let hasSelection = store.focusedTerminalPane()
                .flatMap { TabSleepingController.shared.existingSurface(for: $0.id)?.selectionText() } != nil
            return mainIsKey && target != nil && hasSelection
        case #selector(reopenClosedTab(_:)):
            return window?.attachedSheet == nil && !store.state.closedTabs.isEmpty
        case #selector(closeActiveTab(_:)):
            if let key = NSApp.keyWindow, key !== window {
                menuItem.title = "Close Window"
                return key.styleMask.contains(.closable) && key.attachedSheet == nil
            }
            menuItem.title = splitCount > 1 ? "Close Pane" : "Close Tab"
            return mainIsKey && tab != nil
        case #selector(toggleSidebar(_:)):
            menuItem.title = store.state.sidebarVisible ? "Hide Sidebar" : "Show Sidebar"
            return mainIsKey
        case #selector(toggleInspector(_:)):
            menuItem.title = store.state.inspectorVisible ? "Hide Inspector" : "Show Inspector"
            return mainIsKey
        case #selector(focusPrevSplit(_:)), #selector(focusNextSplit(_:)):
            return mainIsKey && splitCount > 1
        case #selector(selectPrevTab(_:)), #selector(selectNextTab(_:)):
            return mainIsKey && store.orderedTabs(in: store.state.activeSpaceID).count > 1
        case #selector(selectPrevSpace(_:)), #selector(selectNextSpace(_:)):
            return mainIsKey && store.state.spaces.count > 1
        case #selector(selectTabByNumber(_:)):
            return mainIsKey && menuItem.tag <= store.orderedTabs(in: store.state.activeSpaceID).count
        case #selector(findNext(_:)), #selector(findPrevious(_:)):
            return mainIsKey && focusedSurfaceView()?.searchState.isActive == true
        case #selector(findInTerminal(_:)), #selector(increaseFontSize(_:)), #selector(decreaseFontSize(_:)),
             #selector(resetFontSize(_:)), #selector(splitHorizontal(_:)), #selector(splitVertical(_:)),
             #selector(renameActiveTab(_:)), #selector(renameFocusedPane(_:)):
            return mainIsKey && tab != nil
        default:
            return mainIsKey
        }
    }
}

/// Keeps an alert's confirm button disabled while its text field is empty.
@MainActor
final class AlertFieldGuard: NSObject, NSTextFieldDelegate {
    private weak var button: NSButton?

    init(field: NSTextField, button: NSButton) {
        self.button = button
        super.init()
        field.delegate = self
        update(field)
    }

    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField { update(field) }
    }

    private func update(_ field: NSTextField) {
        button?.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
