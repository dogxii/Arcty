import AppKit
import SwiftUI

/// Pure AppKit recursive binary split tree view.
/// Zero SwiftUI layout/focus overhead, 1px hairline dividers (opencode-rune style),
/// double-click divider to reset 50/50 ratio, and subtle focus border glow.
@MainActor
public final class SplitContainerView: NSView {
    public var onRatioChanged: ((String, Double) -> Void)?
    public var onLeafFocused: ((String) -> Void)?
    /// Double-click / context menu on a pane header (leaf ID).
    public var onRenameLeaf: ((String) -> Void)?
    public var onCloseLeaf: ((String) -> Void)?

    private var rootNode: SplitNode?
    private var focusedLeafID: String?
    private var viewProvider: ((String, PaneContent) -> NSView)?

    private var leafWrappers: [String: PaneChromeView] = [:]
    private var dividerViews: [String: HairlineDividerView] = [:]
    private var nodeFrames: [String: NSRect] = [:]

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func render(
        node: SplitNode,
        focusedLeafID: String,
        viewProvider: @escaping (String, PaneContent) -> NSView
    ) {
        self.rootNode = node
        self.focusedLeafID = focusedLeafID
        self.viewProvider = viewProvider

        let activeLeafIDs = Set(node.allLeafIDs)
        // Remove stale leaf wrappers
        for (leafID, wrapper) in leafWrappers where !activeLeafIDs.contains(leafID) {
            wrapper.removeFromSuperview()
            leafWrappers.removeValue(forKey: leafID)
        }

        // Remove stale dividers
        let activeSplitIDs = Set(collectSplitIDs(node))
        for (splitID, divider) in dividerViews where !activeSplitIDs.contains(splitID) {
            divider.removeFromSuperview()
            dividerViews.removeValue(forKey: splitID)
        }

        ensureViews(for: node)
        updateFocusStyles()
        needsLayout = true
    }

    private func collectSplitIDs(_ node: SplitNode) -> [String] {
        switch node {
        case .leaf:
            return []
        case .split(let id, _, _, let first, let second):
            return [id] + collectSplitIDs(first) + collectSplitIDs(second)
        }
    }

    private func ensureViews(for node: SplitNode) {
        switch node {
        case .leaf(let leafID, let content):
            if let existing = leafWrappers[leafID] {
                if existing.contentID != content.id, let provider = viewProvider {
                    existing.setHostedView(provider(leafID, content), contentID: content.id)
                }
            } else if let provider = viewProvider {
                let hosted = provider(leafID, content)
                let wrapper = PaneChromeView(leafID: leafID, contentID: content.id, hostedView: hosted)
                wrapper.onMouseDown = { [weak self] id in
                    self?.focusedLeafID = id
                    self?.updateFocusStyles()
                    self?.onLeafFocused?(id)
                }
                wrapper.onRename = { [weak self] id in self?.onRenameLeaf?(id) }
                wrapper.onClose = { [weak self] id in self?.onCloseLeaf?(id) }
                leafWrappers[leafID] = wrapper
                addSubview(wrapper)
            }

        case .split(let splitID, let axis, _, let first, let second):
            ensureViews(for: first)
            ensureViews(for: second)

            if dividerViews[splitID] == nil {
                let divider = HairlineDividerView(splitID: splitID, axis: axis)
                divider.onDrag = { [weak self] id, pointInParent in
                    guard let self, let containerFrame = self.nodeFrames[id] else { return }
                    let ratio: Double
                    switch axis {
                    case .horizontal:
                        ratio = Double((pointInParent.x - containerFrame.minX) / max(containerFrame.width, 1))
                    case .vertical:
                        // AppKit Y grows upward; first is top, second is bottom
                        ratio = Double((containerFrame.maxY - pointInParent.y) / max(containerFrame.height, 1))
                    }
                    self.onRatioChanged?(id, min(max(ratio, 0.12), 0.88))
                }
                divider.onDoubleClick = { [weak self] id in
                    self?.onRatioChanged?(id, 0.5)
                }
                dividerViews[splitID] = divider
                addSubview(divider)
            } else {
                dividerViews[splitID]?.axis = axis
            }
        }
    }

    public func updateFocusStyles() {
        let palette = ThemeEngine.shared.palette
        layer?.backgroundColor = palette.surfaceElevated.cgColor
        let hasMultiple = leafWrappers.count > 1
        for (leafID, wrapper) in leafWrappers {
            wrapper.setFocused(leafID == focusedLeafID, inSplit: hasMultiple, palette: palette)
        }
        for divider in dividerViews.values {
            divider.updateTheme(palette)
        }
    }

    /// Shows "conversation interrupted · Resume" in the panes that have one (pane ID → it).
    public func updateInterrupted(_ refs: [String: AgentSessionRef], resume: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        for wrapper in leafWrappers.values {
            guard let paneID = wrapper.terminalPaneID else { continue }
            wrapper.setInterrupted(refs[paneID], resume: { resume(paneID) }, dismiss: { dismiss(paneID) })
        }
    }

    /// Updates the per-pane title bars (leaf ID → info). Headers only show when a tab is split:
    /// a lone pane is already described by the sidebar and top bar.
    public func updateHeaders(_ infos: [String: PaneHeaderInfo]) {
        let hasMultiple = leafWrappers.count > 1
        for (leafID, wrapper) in leafWrappers {
            wrapper.setHeader(hasMultiple ? infos[leafID] : nil)
        }
    }

    public override func layout() {
        super.layout()
        guard let rootNode else { return }
        nodeFrames.removeAll(keepingCapacity: true)
        layoutNode(rootNode, in: bounds)
    }

    private func layoutNode(_ node: SplitNode, in rect: NSRect) {
        nodeFrames[node.nodeID] = rect
        let dividerThickness: CGFloat = 1.0
        let hitThickness: CGFloat = 7.0

        switch node {
        case .leaf(let leafID, _):
            if let wrapper = leafWrappers[leafID] {
                wrapper.frame = rect.integral
            }

        case .split(let splitID, let axis, let ratio, let first, let second):
            let clamped = CGFloat(min(max(ratio, 0.12), 0.88))
            switch axis {
            case .horizontal:
                let firstWidth = floor((rect.width - dividerThickness) * clamped)
                let firstRect = NSRect(x: rect.minX, y: rect.minY, width: firstWidth, height: rect.height)
                let secondX = rect.minX + firstWidth + dividerThickness
                let secondRect = NSRect(x: secondX, y: rect.minY, width: max(0, rect.maxX - secondX), height: rect.height)
                layoutNode(first, in: firstRect)
                layoutNode(second, in: secondRect)

                if let divider = dividerViews[splitID] {
                    let centerX = rect.minX + firstWidth + dividerThickness / 2
                    divider.frame = NSRect(
                        x: floor(centerX - hitThickness / 2),
                        y: rect.minY,
                        width: hitThickness,
                        height: rect.height
                    )
                }

            case .vertical:
                // First is top, second is bottom (macOS flipped=false -> top has larger Y)
                let firstHeight = floor((rect.height - dividerThickness) * clamped)
                let firstY = rect.maxY - firstHeight
                let firstRect = NSRect(x: rect.minX, y: firstY, width: rect.width, height: firstHeight)
                let secondHeight = max(0, firstY - dividerThickness - rect.minY)
                let secondRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: secondHeight)
                layoutNode(first, in: firstRect)
                layoutNode(second, in: secondRect)

                if let divider = dividerViews[splitID] {
                    let centerY = firstY - dividerThickness / 2
                    divider.frame = NSRect(
                        x: rect.minX,
                        y: floor(centerY - hitThickness / 2),
                        width: rect.width,
                        height: hitThickness
                    )
                }
            }
        }
    }
}

/// Wrapper around each split leaf: optional title bar (when the tab is split), dimming of
/// unfocused panes, and the in-pane search bar.
@MainActor
final class PaneChromeView: NSView {
    let leafID: String
    private(set) var contentID: String
    private var hostedView: NSView
    private var searchBar: TerminalSearchBar?
    private var header: PaneHeaderView?
    private var interruptedBar: NSHostingView<InterruptedConversationBar>?
    private var interruptedRef: AgentSessionRef?
    private let dimView = PassthroughView()
    private var isFocusedPane = true
    var onMouseDown: ((String) -> Void)?
    var onRename: ((String) -> Void)?
    var onClose: ((String) -> Void)?

    static let headerHeight: CGFloat = 26

    override var mouseDownCanMoveWindow: Bool { false }

    init(leafID: String, contentID: String, hostedView: NSView) {
        self.leafID = leafID
        self.contentID = contentID
        self.hostedView = hostedView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 0
        addSubview(hostedView)
        dimView.wantsLayer = true
        dimView.isHidden = true
        addSubview(dimView, positioned: .above, relativeTo: hostedView)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(searchStateChanged(_:)),
            name: .arctyTerminalSearchChanged,
            object: nil
        )
    }

    @objc private func searchStateChanged(_ note: Notification) {
        guard let surface = note.object as? TerminalSurfaceView, surface === hostedView else { return }
        syncSearchBar(for: surface)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHostedView(_ newView: NSView, contentID: String) {
        hostedView.removeFromSuperview()
        searchBar?.removeFromSuperview()
        searchBar = nil
        self.hostedView = newView
        self.contentID = contentID
        addSubview(newView, positioned: .below, relativeTo: dimView)
        if let surface = newView as? TerminalSurfaceView, surface.searchState.isActive {
            syncSearchBar(for: surface)
        }
        needsLayout = true
    }

    func setHeader(_ info: PaneHeaderInfo?) {
        guard let info else {
            if header != nil {
                header?.removeFromSuperview()
                header = nil
                needsLayout = true
            }
            return
        }
        let view = header ?? {
            let created = PaneHeaderView()
            created.onClick = { [weak self] in
                guard let self else { return }
                self.onMouseDown?(self.leafID)
            }
            created.onRename = { [weak self] in
                guard let self else { return }
                self.onRename?(self.leafID)
            }
            created.onClose = { [weak self] in
                guard let self else { return }
                self.onClose?(self.leafID)
            }
            addSubview(created)
            header = created
            needsLayout = true
            return created
        }()
        view.update(info: info, focused: isFocusedPane, palette: ThemeEngine.shared.palette)
    }

    private func syncSearchBar(for surface: TerminalSurfaceView) {
        let state = surface.searchState
        guard state.isActive else {
            searchBar?.removeFromSuperview()
            searchBar = nil
            return
        }
        let bar = searchBar ?? {
            let created = TerminalSearchBar(surfaceView: surface)
            addSubview(created, positioned: .above, relativeTo: dimView)
            searchBar = created
            needsLayout = true
            return created
        }()
        bar.update(with: state)
        if surface.searchFocusRequested {
            surface.searchFocusRequested = false
            bar.focusField()
        }
    }

    /// The pane this leaf shows, when it is a terminal ("term:<pane ID>").
    var terminalPaneID: String? {
        contentID.hasPrefix("term:") ? String(contentID.dropFirst(5)) : nil
    }

    func setInterrupted(_ ref: AgentSessionRef?, resume: @escaping () -> Void, dismiss: @escaping () -> Void) {
        guard let ref else {
            interruptedBar?.removeFromSuperview()
            interruptedBar = nil
            interruptedRef = nil
            return
        }
        let bar = InterruptedConversationBar(ref: ref, palette: ThemeEngine.shared.palette, resume: resume, dismiss: dismiss)
        if let interruptedBar {
            interruptedBar.rootView = bar
        } else {
            let host = NSHostingView(rootView: bar)
            addSubview(host, positioned: .above, relativeTo: dimView)
            interruptedBar = host
        }
        if interruptedRef != ref { needsLayout = true }
        interruptedRef = ref
    }

    func setFocused(_ focused: Bool, inSplit: Bool, palette: ThemeEngine.Palette) {
        isFocusedPane = focused
        layer?.backgroundColor = palette.terminalBg.cgColor
        layer?.borderWidth = 0
        // Fade unfocused splits toward the background so the active one stands out
        // (like Ghostty's unfocused-split-opacity).
        dimView.isHidden = focused || !inSplit || !ArctySettings.shared.dimInactiveSplits
        dimView.layer?.backgroundColor = palette.terminalBg.withAlphaComponent(palette.isDark ? 0.32 : 0.28).cgColor
        header?.setFocused(focused, palette: palette)
    }

    override func layout() {
        super.layout()
        var content = bounds
        if let header {
            let h = Self.headerHeight
            header.frame = NSRect(x: 0, y: bounds.maxY - h, width: bounds.width, height: h)
            content.size.height = max(0, content.height - h)
        }
        // The surface fills the pane; breathing room comes from Ghostty's window-padding (Arcty
        // ships a default), so background colors and images reach the edges.
        hostedView.frame = content.integral
        dimView.frame = bounds
        if let interruptedBar {
            // Floats at the top of the pane, centred, clear of the search bar's corner.
            let inset = DS.Space.lg
            let size = interruptedBar.fittingSize
            let width = min(size.width, bounds.width - inset * 2)
            interruptedBar.frame = NSRect(x: (bounds.width - width) / 2, y: content.maxY - size.height - inset, width: width, height: size.height).integral
        }
        if let searchBar {
            // Floats DS.Space.lg in from the pane's top-right corner.
            let inset = DS.Space.lg
            let width = min(340, max(220, bounds.width - inset * 2))
            let height = TerminalSearchBar.height
            searchBar.frame = NSRect(x: bounds.maxX - width - inset, y: content.maxY - height - inset, width: width, height: height)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(leafID)
        super.mouseDown(with: event)
    }
}

/// Lets clicks fall through to the terminal below (used for the unfocused-pane dimming layer).
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What a pane header shows. Built by MainWindowController from PaneMetadata.
public struct PaneHeaderInfo: Equatable {
    public var activity: PaneActivity
    public var agent: AgentCLI = .none
    /// "Claude", "Claude 2", a custom name, the running job or the folder.
    public var name: String
    /// Status word and/or agent topic: "Needs input · Fix login bug".
    public var detail: String?
    /// "Arcty · main · :3000"
    public var location: String
}

/// Slim title bar on top of a split pane: status dot, name, agent topic, folder · branch.
@MainActor
final class PaneHeaderView: NSView {
    var onClick: (() -> Void)?
    var onRename: (() -> Void)?
    var onClose: (() -> Void)?

    private let dot = CALayer()
    private let avatar = AgentAvatarView(tileSize: 14)
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let locationLabel = NSTextField(labelWithString: "")
    private let bottomLine = CALayer()
    private let closeButton = HeaderCloseButton()
    private var info: PaneHeaderInfo?
    private var focused = false
    private var hovering = false
    private var hoverArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(bottomLine)
        layer?.addSublayer(dot)
        dot.cornerRadius = 3.5
        addSubview(avatar)

        nameLabel.font = .systemFont(ofSize: DS.Text.small, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: DS.Text.small)
        locationLabel.font = .systemFont(ofSize: DS.Text.caption)
        locationLabel.alignment = .right
        for label in [nameLabel, detailLabel, locationLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.cell?.truncatesLastVisibleLine = true
            label.maximumNumberOfLines = 1
            addSubview(label)
        }
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        closeButton.onClick = { [weak self] in self?.onClose?() }
        // `ARCTY_DEBUG_SHOW=paneclose` shows it without hovering, for screenshots.
        closeButton.alphaValue = ProcessInfo.processInfo.environment["ARCTY_DEBUG_SHOW"]?.contains("paneclose") == true ? 1 : 0
        addSubview(closeButton)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged), name: Motion.didChange, object: nil)
    }

    @objc private func displayOptionsChanged() {
        updatePulse()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(info: PaneHeaderInfo, focused: Bool, palette: ThemeEngine.Palette) {
        guard info != self.info || focused != self.focused else { return }
        let activityChanged = info.activity != self.info?.activity
        self.info = info
        nameLabel.stringValue = info.name
        detailLabel.stringValue = info.detail ?? ""
        locationLabel.stringValue = info.location
        toolTip = [info.name, info.detail, info.location].compactMap { $0 }.joined(separator: " — ")
        setFocused(focused, palette: palette, force: true)
        if activityChanged { updatePulse() }
        needsLayout = true
    }

    func setFocused(_ focused: Bool, palette: ThemeEngine.Palette, force: Bool = false) {
        guard force || focused != self.focused else { return }
        self.focused = focused
        guard let info else { return }
        // Lift the focused header one gray step off the terminal; the others stay flush.
        let lifted = palette.terminalBg.adjustedLightness(by: palette.isDark ? 0.035 : -0.035)
        layer?.backgroundColor = (focused ? lifted : palette.terminalBg).cgColor
        bottomLine.backgroundColor = palette.hairlineBorder.cgColor
        nameLabel.textColor = focused ? palette.textPrimary : palette.textSecondary
        let hasAgent = info.agent != .none
        avatar.isHidden = !hasAgent
        dot.isHidden = hasAgent
        if hasAgent {
            avatar.configure(agent: info.agent, activity: info.activity, palette: palette, chrome: focused ? lifted : palette.terminalBg)
        }
        locationLabel.textColor = palette.textMuted
        closeButton.palette = palette
        dot.backgroundColor = Self.dotColor(info.activity, palette: palette).cgColor
        switch info.activity {
        case .waiting: detailLabel.textColor = palette.amberWaiting
        case .finished: detailLabel.textColor = palette.accent
        default: detailLabel.textColor = focused ? palette.textSecondary : palette.textMuted
        }
    }

    nonisolated static func dotColor(_ activity: PaneActivity, palette: ThemeEngine.Palette) -> NSColor {
        switch activity {
        case .working: return palette.greenRunning
        case .waiting: return palette.amberWaiting
        case .finished: return palette.accent
        case .busy: return palette.textSecondary
        case .idle: return palette.textMuted.withAlphaComponent(0.55)
        }
    }

    /// Working agents get a slow breathing dot. Core Animation runs it in the render server,
    /// so it costs the app no CPU.
    private func updatePulse() {
        dot.removeAnimation(forKey: "pulse")
        guard info?.activity == .working, !Motion.reduced else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.3
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(pulse, forKey: "pulse")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let midY = bounds.midY
        // UI-SPEC: 8 from the edge to the status dot / avatar tile, close button 18 at the right.
        let edge = DS.Space.md
        let dotSize: CGFloat = 7
        dot.frame = CGRect(x: edge, y: midY - dotSize / 2, width: dotSize, height: dotSize)
        bottomLine.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        CATransaction.commit()

        let avatarSize = avatar.intrinsicContentSize
        // The avatar's frame includes room for its ring; its tile starts `ringInset` further in.
        avatar.frame = NSRect(x: edge - AgentAvatarView.ringInset, y: floor(midY - avatarSize.height / 2), width: avatarSize.width, height: avatarSize.height)
        let hasAgent = (info?.agent ?? .none) != .none
        let x0 = edge + (hasAgent ? avatar.tileSize : dotSize) + DS.Space.md
        // The close button sits at the far right; it appears on hover, its slot is always kept
        // so nothing shifts when it does.
        let closeSize: CGFloat = 18
        closeButton.frame = NSRect(x: bounds.width - edge - closeSize, y: floor(midY - closeSize / 2), width: closeSize, height: closeSize)
        let right: CGFloat = closeButton.frame.minX - DS.Space.sm
        // cellSize is the exact width the text needs; intrinsicContentSize runs a few points short
        // and truncates short names ("Claud…").
        let nameW = min(ceil(nameLabel.cell?.cellSize.width ?? 0) + 2, max(40, bounds.width * 0.4))
        let locW = min(ceil(locationLabel.cell?.cellSize.width ?? 0) + 2, max(0, bounds.width * 0.4))
        let labelH: CGFloat = 16
        let y = floor(midY - labelH / 2)
        nameLabel.frame = NSRect(x: x0, y: y, width: nameW, height: labelH)
        locationLabel.frame = NSRect(x: right - locW, y: y, width: locW, height: labelH)
        let detailX = x0 + nameW + DS.Space.md
        detailLabel.frame = NSRect(x: detailX, y: y, width: max(0, right - locW - DS.Space.md - detailX), height: labelH)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    private func setHovering(_ on: Bool) {
        guard on != hovering else { return }
        hovering = on
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0 : 0.12
            closeButton.animator().alphaValue = on ? 1 : 0
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onRename?()
        } else {
            onClick?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let rename = NSMenuItem(title: "Rename Pane…", action: #selector(renameItem), keyEquivalent: "")
        rename.target = self
        menu.addItem(rename)
        menu.addItem(.separator())
        let close = NSMenuItem(title: "Close Pane", action: #selector(closeItem), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        return menu
    }

    @objc private func renameItem() { onRename?() }
    @objc private func closeItem() { onClose?() }
}

/// 1px hairline visual divider with 9px comfortable hit target, hover glow,
/// smooth live drag-resizing, and double-click snap-to-default.
@MainActor
public final class HairlineDividerView: NSView {
    public let splitID: String
    public var axis: SplitAxis
    public var onDrag: ((String, NSPoint) -> Void)?
    public var onDragEnded: ((String) -> Void)?
    public var onDoubleClick: ((String) -> Void)?
    /// Panel edges (sidebar / inspector) are drawn by the gray steps around the stage card; their
    /// divider only lights up on hover or drag. Split dividers inside the stage stay visible.
    public var showsIdleLine = true {
        didSet { updateTheme(ThemeEngine.shared.palette) }
    }

    public override var mouseDownCanMoveWindow: Bool { false }

    private let hairlineLayer = CALayer()
    private var isHovered = false
    private var isDragging = false
    private var hoverArea: NSTrackingArea?

    public init(splitID: String, axis: SplitAxis) {
        self.splitID = splitID
        self.axis = axis
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(hairlineLayer)
        updateTheme(ThemeEngine.shared.palette)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func updateTheme(_ palette: ThemeEngine.Palette) {
        let active = isHovered || isDragging
        let idle = showsIdleLine ? palette.hairlineBorder : NSColor.clear
        hairlineLayer.backgroundColor = (active ? palette.accent.withAlphaComponent(0.75) : idle).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutHairline(thickness: active ? 2.0 : 1.0)
        CATransaction.commit()
    }

    private func layoutHairline(thickness: CGFloat) {
        switch axis {
        case .horizontal:
            hairlineLayer.frame = CGRect(x: floor(bounds.midX - thickness / 2), y: 0, width: thickness, height: bounds.height)
        case .vertical:
            hairlineLayer.frame = CGRect(x: 0, y: floor(bounds.midY - thickness / 2), width: bounds.width, height: thickness)
        }
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutHairline(thickness: (isHovered || isDragging) ? 2.0 : 1.0)
        CATransaction.commit()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        // Tracking areas fire under overlays (Omnibar, sheets); only light up when we're on top.
        if let content = window?.contentView,
           let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)),
           hit !== self, !hit.isDescendant(of: self) {
            return
        }
        isHovered = true
        updateTheme(ThemeEngine.shared.palette)
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateTheme(ThemeEngine.shared.palette)
    }

    public override func resetCursorRects() {
        let cursor: NSCursor = (axis == .horizontal) ? .resizeLeftRight : .resizeUpDown
        addCursorRect(bounds, cursor: cursor)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?(splitID)
            return
        }
        isDragging = true
        updateTheme(ThemeEngine.shared.palette)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDragging, let superview else { return }
        let pt = superview.convert(event.locationInWindow, from: nil)
        onDrag?(splitID, pt)
    }

    public override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        updateTheme(ThemeEngine.shared.palette)
        onDragEnded?(splitID)
    }
}

/// Small "×" in a pane header: muted until hovered, then a soft fill. Keyboard and VoiceOver
/// users have ⌘W and the header's context menu.
@MainActor
final class HeaderCloseButton: NSView {
    var onClick: (() -> Void)?
    var palette: ThemeEngine.Palette? { didSet { refresh() } }
    private let icon = NSImageView()
    private var hovering = false
    private var area: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = DS.radiusSmall
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        icon.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Pane")?.withSymbolConfiguration(config)
        addSubview(icon)
        toolTip = "Close Pane (⌘W)"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close Pane")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let size = NSSize(width: 10, height: 10)
        icon.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let new = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(new)
        area = new
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    private func refresh() {
        guard let palette else { return }
        icon.contentTintColor = hovering ? palette.textPrimary : palette.textMuted
        layer?.backgroundColor = hovering ? palette.surfaceHover.cgColor : nil
    }
}

/// "Claude's conversation “Fix login redirect” was interrupted · Resume ✕", over a pane whose
/// session died (a restart) with a conversation in it. Resume types the agent's own resume
/// command into the pane's new shell.
struct InterruptedConversationBar: View {
    let ref: AgentSessionRef
    let palette: ThemeEngine.Palette
    let resume: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: DS.Space.md) {
            AgentGlyph(agent: ref.agent, size: 16)
            Text("\(ref.agent.displayName)'s conversation “\(ref.title)” was interrupted")
                .font(DS.ui(DS.Text.small))
                .foregroundColor(palette.textPrimary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Resume", action: resume)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(GhostButtonStyle(palette: palette))
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, DS.Space.md)
        .padding(.trailing, DS.Space.sm)
        .frame(height: 36)
        .frame(maxWidth: 560)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                .fill(palette.surfaceRaised.swiftUIColor)
                .shadow(color: .black.opacity(palette.isDark ? 0.4 : 0.12), radius: 10, y: 4)
        )
    }
}
