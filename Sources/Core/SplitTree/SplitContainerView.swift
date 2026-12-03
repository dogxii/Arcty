import AppKit
import SwiftUI

/// Pure AppKit recursive binary split tree view.
/// Zero SwiftUI layout/focus overhead, 1px hairline dividers (opencode-rune style),
/// double-click divider to reset 50/50 ratio, and subtle focus border glow.
@MainActor
public final class SplitContainerView: NSView {
    public var onRatioChanged: ((String, Double) -> Void)?
    public var onLeafFocused: ((String) -> Void)?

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
            wrapper.setFocused(hasMultiple && leafID == focusedLeafID, palette: palette)
        }
        for divider in dividerViews.values {
            divider.updateTheme(palette)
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

/// Minimal wrapper around each split leaf providing crisp 1px focus highlight without thick chrome.
@MainActor
final class PaneChromeView: NSView {
    let leafID: String
    private(set) var contentID: String
    private var hostedView: NSView
    private var searchBar: TerminalSearchBar?
    var onMouseDown: ((String) -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    init(leafID: String, contentID: String, hostedView: NSView) {
        self.leafID = leafID
        self.contentID = contentID
        self.hostedView = hostedView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 0
        addSubview(hostedView)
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
        addSubview(newView)
        if let surface = newView as? TerminalSurfaceView, surface.searchState.isActive {
            syncSearchBar(for: surface)
        }
        needsLayout = true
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
            addSubview(created, positioned: .above, relativeTo: hostedView)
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

    func setFocused(_ focused: Bool, palette: ThemeEngine.Palette) {
        layer?.backgroundColor = palette.terminalBg.cgColor
        layer?.borderWidth = focused ? 1.0 : 0.0
        layer?.borderColor = focused ? palette.focusBorder.cgColor : NSColor.clear.cgColor
    }

    override func layout() {
        super.layout()
        // Comfortable breathing room so terminal text never touches borders or hairline dividers
        let insetBounds = bounds.insetBy(dx: 8, dy: 6)
        hostedView.frame = insetBounds.width > 16 && insetBounds.height > 16 ? insetBounds.integral : bounds
        if let searchBar {
            let width = min(340, max(220, bounds.width - 24))
            searchBar.frame = NSRect(x: bounds.maxX - width - 12, y: bounds.maxY - 34 - 10, width: width, height: 34)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(leafID)
        super.mouseDown(with: event)
    }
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
        hairlineLayer.backgroundColor = (active ? palette.accent.withAlphaComponent(0.75) : palette.hairlineBorder).cgColor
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
