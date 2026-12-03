import AppKit

/// Search state of one terminal surface, driven by Ghostty's search actions.
public struct TerminalSearchState: Equatable, Sendable {
    public var isActive = false
    public var needle = ""
    public var total: Int?
    public var selected: Int?
}

extension Notification.Name {
    /// Posted with the TerminalSurfaceView as object whenever its search state changes.
    static let arctyTerminalSearchChanged = Notification.Name("arcty.terminalSearchChanged")
}

/// Compact find bar floating at the top-right of a pane (Cmd+F).
/// Typing searches live, Enter / Shift+Enter jump between matches, Esc closes.
@MainActor
final class TerminalSearchBar: NSView, NSSearchFieldDelegate {
    /// Floating bar height (UI-SPEC row height).
    static let height: CGFloat = 32

    private weak var surfaceView: TerminalSurfaceView?
    private let field = NSSearchField()
    private let countLabel = NSTextField(labelWithString: "")
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let closeButton = NSButton()
    private var pendingQuery: DispatchWorkItem?

    init(surfaceView: TerminalSurfaceView) {
        self.surfaceView = surfaceView
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = DS.radiusMedium
        layer?.borderWidth = 1
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -3)
            s.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return s
        }()

        field.placeholderString = "Find"
        field.font = .systemFont(ofSize: DS.Text.small)
        field.focusRingType = .none
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.translatesAutoresizingMaskIntoConstraints = false

        countLabel.font = .monospacedDigitSystemFont(ofSize: DS.Text.caption, weight: .regular)
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        configure(prevButton, symbol: "chevron.up", tooltip: "Previous Match (⇧↩ / ⇧⌘G)", action: #selector(previousMatch))
        configure(nextButton, symbol: "chevron.down", tooltip: "Next Match (↩ / ⌘G)", action: #selector(nextMatch))
        configure(closeButton, symbol: "xmark", tooltip: "Close (Esc)", action: #selector(closeSearch))

        let stack = NSStackView(views: [field, countLabel, prevButton, nextButton, closeButton])
        stack.orientation = .horizontal
        stack.spacing = DS.Space.xs
        stack.edgeInsets = NSEdgeInsets(top: 0, left: DS.Space.md, bottom: 0, right: DS.Space.sm)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        applyTheme(ThemeEngine.shared.palette)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    func applyTheme(_ p: ThemeEngine.Palette) {
        layer?.backgroundColor = p.surfaceBase.cgColor
        layer?.borderColor = p.hairlineBorder.cgColor
        countLabel.textColor = p.textMuted
        for button in [prevButton, nextButton, closeButton] {
            button.contentTintColor = p.textSecondary
        }
    }

    func update(with state: TerminalSearchState) {
        if field.stringValue != state.needle, window?.firstResponder != field.currentEditor() {
            field.stringValue = state.needle
        }
        if let total = state.total, !field.stringValue.isEmpty {
            if total == 0 {
                countLabel.stringValue = "No matches"
            } else if let selected = state.selected, selected >= 0 {
                countLabel.stringValue = "\(selected + 1)/\(total)"
            } else {
                countLabel.stringValue = "\(total)"
            }
        } else {
            countLabel.stringValue = ""
        }
        let hasMatches = (state.total ?? 0) > 0
        prevButton.isEnabled = hasMatches
        nextButton.isEnabled = hasMatches
    }

    func focusField() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    // MARK: - Actions

    @objc private func previousMatch() {
        surfaceView?.performBindingAction("navigate_search:previous")
    }

    @objc private func nextMatch() {
        surfaceView?.performBindingAction("navigate_search:next")
    }

    @objc private func closeSearch() {
        guard let surfaceView else { return }
        surfaceView.performBindingAction("end_search")
        window?.makeFirstResponder(surfaceView)
    }

    func controlTextDidChange(_ obj: Notification) {
        // Coalesce keystrokes: every search re-scans the scrollback.
        pendingQuery?.cancel()
        let text = field.stringValue
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                _ = self?.surfaceView?.performBindingAction("search:\(text)")
            }
        }
        pendingQuery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                previousMatch()
            } else {
                nextMatch()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            closeSearch()
            return true
        default:
            return false
        }
    }
}
