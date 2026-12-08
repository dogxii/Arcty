import AppKit
import Foundation
import GhosttyKit

/// High-performance AppKit NSView backed by `libghostty` (Metal IOSurfaceLayer) + `zmx`.
/// CRITICAL: `ghostty_surface_new` MUST run in `init` BEFORE this view is added to any
/// layer-backed superview, so Ghostty's Metal.zig can configure this NSView as a true
/// macOS layer-hosting view (`view.layer = ioSurfaceLayer; view.wantsLayer = true`).
@MainActor
public final class TerminalSurfaceView: NSView {
    public nonisolated let paneID: String
    public nonisolated let spaceID: String
    public nonisolated let sessionName: String
    public var workingDirectory: String
    public var initialCommand: String?
    /// Typed into the shell once the surface starts (e.g. "claude\n" for a new agent tab).
    private var initialInput: String?

    public nonisolated(unsafe) private(set) var surface: ghostty_surface_t?
    public private(set) var isSleeping: Bool = false

    public var onFocusGained: ((String) -> Void)?
    public var onSurfaceExited: ((String) -> Void)?
    public var hoveredLinkURL: String?

    /// Ghostty-driven find state; PaneChromeView shows a TerminalSearchBar while active.
    public var searchState = TerminalSearchState() {
        didSet {
            guard searchState != oldValue else { return }
            NotificationCenter.default.post(name: .arctyTerminalSearchChanged, object: self)
        }
    }
    /// Set when Ghostty asks to (re)open search, so the bar grabs keyboard focus.
    var searchFocusRequested = false

    private var markedText = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    private var trackingArea: NSTrackingArea?
    private var isFocusedState: Bool = false
    private var consumedMouseDownByCmdClick: Bool = false

    public override var acceptsFirstResponder: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    public init(
        paneID: String,
        spaceID: String,
        workingDirectory: String,
        initialCommand: String? = nil,
        initialInput: String? = nil
    ) {
        self.paneID = paneID
        self.spaceID = spaceID
        self.sessionName = ZmxSessionManager.makeSessionName(paneID: paneID)
        self.workingDirectory = workingDirectory
        self.initialCommand = initialCommand
        self.initialInput = initialInput
        // Non-zero initial frame so Metal.zig creates valid IOSurfaceLayer immediately
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        registerForDraggedTypes([.fileURL, .string])
        createGhosttySurface()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let surface {
            ghostty_surface_free(surface)
        }
    }

    private func createGhosttySurface() {
        guard surface == nil else { return }
        GhosttyRuntime.shared.bootstrap()
        guard let app = GhosttyRuntime.shared.app else {
            NSLog("[Arcty] GhosttyRuntime.app is nil")
            return
        }

        let scale = Double(NSScreen.main?.backingScaleFactor ?? 2.0)

        var cfg = ghostty_surface_config_new()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(
                nsview: Unmanaged.passUnretained(self).toOpaque()
            )
        )
        cfg.userdata = Unmanaged.passUnretained(self).toOpaque()
        cfg.scale_factor = scale
        cfg.context = GHOSTTY_SURFACE_CONTEXT_SPLIT

        let cwdStr = workingDirectory
        let attachCmd = ZmxSessionManager.shared.attachCommand(
            sessionName: sessionName,
            spaceID: spaceID,
            paneID: paneID,
            initialCommand: initialCommand
        )

        let cwdPtr = strdup(cwdStr)
        let cmdPtr = strdup(attachCmd)
        let inputPtr = initialInput.flatMap { strdup($0) }
        initialInput = nil
        defer {
            free(cwdPtr)
            free(cmdPtr)
            if let inputPtr { free(inputPtr) }
        }
        if let inputPtr { cfg.initial_input = UnsafePointer(inputPtr) }
        cfg.working_directory = UnsafePointer(cwdPtr)
        cfg.command = UnsafePointer(cmdPtr)

        guard let created = ghostty_surface_new(app, &cfg) else {
            NSLog("[Arcty] ghostty_surface_new failed for pane \(paneID)")
            return
        }
        self.surface = created
        self.isSleeping = false
        // Start unfocused until MainWindowController explicitly focuses this pane
        ghostty_surface_set_focus(created, false)
    }

    public func setSurfaceFocused(_ focused: Bool) {
        isFocusedState = focused
        if let surface {
            ghostty_surface_set_focus(surface, focused)
            ghostty_surface_refresh(surface)
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncMetrics()
        if let surface {
            ghostty_surface_refresh(surface)
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncMetrics()
    }

    public override func layout() {
        super.layout()
        syncMetrics()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = scale
            CATransaction.commit()
        }
        syncMetrics()
    }

    // MARK: - Lifecycle & Tab Sleeping

    public func sleepSurface() {
        guard let existing = surface else { return }
        ghostty_surface_free(existing)
        self.surface = nil
        self.isSleeping = true
    }

    /// Note: Ghostty's `ghostty_surface_set_occlusion(surface, visible)` takes `true` when VISIBLE
    /// and `false` when OCCLUDED/HIDDEN (passing `false` pauses the 120Hz Metal display link!).
    public func setVisible(_ visible: Bool) {
        guard let surface else { return }
        ghostty_surface_set_occlusion(surface, visible)
    }

    public func pasteText(_ text: String) {
        guard let surface else {
            ZmxSessionManager.shared.sendText(text, to: sessionName, bracketedPaste: true)
            return
        }
        text.withCString { ptr in
            ghostty_surface_paste_text(surface, ptr, UInt(text.utf8.count))
        }
    }

    /// Runs a Ghostty keybinding action (e.g. "increase_font_size:1") on this surface.
    @discardableResult
    public func performBindingAction(_ action: String) -> Bool {
        guard let surface else { return false }
        return action.withCString { ptr in
            ghostty_surface_binding_action(surface, ptr, UInt(action.utf8.count))
        }
    }

    /// Presses Return as a real key event, so Ghostty encodes it for the running program
    /// (kitty keyboard protocol etc.) exactly as if the user hit Enter.
    public func sendReturnKey() {
        guard let surface else {
            ZmxSessionManager.shared.sendText("\r", to: sessionName)
            return
        }
        var keyEv = ghostty_input_key_s()
        keyEv.keycode = 0x24 // kVK_Return
        keyEv.mods = GHOSTTY_MODS_NONE
        keyEv.consumed_mods = GHOSTTY_MODS_NONE
        keyEv.unshifted_codepoint = 0x0D
        keyEv.composing = false
        keyEv.text = nil
        keyEv.action = GHOSTTY_ACTION_PRESS
        _ = ghostty_surface_key(surface, keyEv)
        keyEv.action = GHOSTTY_ACTION_RELEASE
        _ = ghostty_surface_key(surface, keyEv)
    }

    func handleSurfaceClosed() {
        if let existing = surface {
            ghostty_surface_free(existing)
            surface = nil
        }
        onSurfaceExited?(paneID)
    }

    private func syncMetrics() {
        guard let surface, bounds.width > 4, bounds.height > 4 else { return }
        let fb = convertToBacking(bounds)
        let xScale = Double(fb.width / bounds.width)
        let yScale = Double(fb.height / bounds.height)
        ghostty_surface_set_content_scale(surface, xScale, yScale)
        ghostty_surface_set_size(surface, UInt32(max(fb.width, 1)), UInt32(max(fb.height, 1)))
        if let screenNumber = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            ghostty_surface_set_display_id(surface, screenNumber.uint32Value)
        }
        ghostty_surface_refresh(surface)
    }

    // MARK: - Focus & Standard Edit Actions

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            isFocusedState = true
            if let surface { ghostty_surface_set_focus(surface, true) }
            onFocusGained?(paneID)
        }
        return ok
    }

    public override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            isFocusedState = false
            if let surface { ghostty_surface_set_focus(surface, false) }
        }
        return ok
    }

    @objc public func copy(_ sender: Any?) {
        guard let str = selectionText() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
    }

    /// The selected text, or nil when nothing is selected.
    public func selectionText() -> String? {
        guard let surface, ghostty_surface_has_selection(surface) else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return Self.string(text)
    }

    /// Edit ▸ Select All (⌘A) in the terminal.
    @objc public override func selectAll(_ sender: Any?) {
        performBindingAction("select_all")
    }

    // MARK: - Accessibility

    // VoiceOver reads the pane as a text area: the visible screen, and the selection.
    //
    // Only while VoiceOver is on. A text area exposing the screen is also what input methods and
    // macOS text prediction look for: with Pinyin active they treated the terminal as a text field,
    // offered "completions" lifted from the screen, and took over Return and Delete to accept or
    // edit them — characters doubled and keys seemed dead. Everyone else gets a plain view.
    private var exposesText: Bool { NSWorkspace.shared.isVoiceOverEnabled }

    public override func isAccessibilityElement() -> Bool { exposesText }
    public override func accessibilityRole() -> NSAccessibility.Role? { exposesText ? .textArea : super.accessibilityRole() }
    public override func accessibilityRoleDescription() -> String? { exposesText ? "terminal" : super.accessibilityRoleDescription() }

    public override func accessibilityLabel() -> String? {
        WorkspaceStore.shared.state.panes[paneID].map { "Terminal, \($0.displayName)" } ?? "Terminal"
    }

    public override func accessibilityValue() -> Any? { exposesText ? (visibleText() ?? "") : nil }

    public override func accessibilitySelectedText() -> String? {
        exposesText ? selectionText() : nil
    }

    public override func accessibilityNumberOfCharacters() -> Int {
        guard exposesText else { return 0 }
        return (visibleText() as NSString?)?.length ?? 0
    }

    /// The text on screen now (not the scrollback), lines trimmed.
    private func visibleText() -> String? {
        guard let surface else { return nil }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return Self.string(text)
    }

    private static func string(_ text: ghostty_text_s) -> String? {
        guard let bytes = text.text, text.text_len > 0 else { return nil }
        let buffer = UnsafeBufferPointer(start: UnsafeRawPointer(bytes).assumingMemoryBound(to: UInt8.self), count: Int(text.text_len))
        return String(decoding: buffer, as: UTF8.self)
    }

    /// Right-click menu, shown when the program in the pane doesn't take the click itself
    /// (mouse reporting). Splits and search go through Ghostty's own actions, like their shortcuts.
    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let hasSelection = surface.map { ghostty_surface_has_selection($0) } ?? false
        add("Copy", #selector(copy(_:)), enabled: hasSelection)
        // Names the agent it goes to ("Send Selection to Claude 2"); absent with no agent open.
        if let target = WorkspaceStore.shared.agentTarget() {
            let name = WorkspaceStore.shared.numberedName(of: target.id)
            let item = NSMenuItem(title: "Send Selection to \(name)", action: Selector(("sendSelectionToAgent:")), keyEquivalent: "")
            item.target = nil // up the responder chain to the window controller
            item.isEnabled = hasSelection
            menu.addItem(item)
        }
        add("Paste", #selector(paste(_:)), enabled: NSPasteboard.general.string(forType: .string) != nil || NSImage.canInit(with: .general))
        add("Select All", #selector(selectAll(_:)), enabled: surface != nil)
        menu.addItem(.separator())
        add("Split Right", #selector(contextSplitRight), enabled: surface != nil)
        add("Split Down", #selector(contextSplitDown), enabled: surface != nil)
        menu.addItem(.separator())
        add("Find…", #selector(contextFind), enabled: surface != nil)
        add("Clear", #selector(contextClear), enabled: surface != nil)
        if let pane = WorkspaceStore.shared.state.panes[paneID], pane.agentCLI.canResume {
            let sessionID = AgentSessionHistory.liveSessionID(
                for: pane,
                pid: AgentProcessMonitor.shared.agentPID(for: paneID)
            )
            menu.addItem(.separator())
            let handoff = NSMenuItem(title: "Copy Handoff Prompt", action: #selector(contextCopyHandoffPrompt(_:)), keyEquivalent: "")
            handoff.target = self
            handoff.isEnabled = sessionID != nil
            handoff.representedObject = sessionID
            menu.addItem(handoff)

            let copySession = NSMenuItem(title: "Copy Session", action: nil, keyEquivalent: "")
            copySession.isEnabled = sessionID != nil
            if let sessionID {
                let sub = NSMenu()
                sub.autoenablesItems = false
                func addSub(_ title: String, _ action: Selector) {
                    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                    item.target = self
                    item.representedObject = sessionID
                    sub.addItem(item)
                }
                addSub("Session ID", #selector(contextCopySessionID(_:)))
                addSub("Transcript Path", #selector(contextCopyTranscriptPath(_:)))
                if pane.agentCLI.resumeCommand(sessionID: sessionID) != nil {
                    addSub("Resume Command", #selector(contextCopyResumeCommand(_:)))
                }
                copySession.submenu = sub
            }
            menu.addItem(copySession)
        }
        return menu
    }

    @objc private func contextSplitRight() { performBindingAction("new_split:right") }
    @objc private func contextSplitDown() { performBindingAction("new_split:down") }
    @objc private func contextFind() { performBindingAction("start_search") }
    @objc private func contextClear() { performBindingAction("clear_screen") }
    @objc private func contextCopyHandoffPrompt(_ sender: NSMenuItem) { copySession(.handoffPrompt, sender) }
    @objc private func contextCopySessionID(_ sender: NSMenuItem) { copySession(.sessionID, sender) }
    @objc private func contextCopyTranscriptPath(_ sender: NSMenuItem) { copySession(.transcriptPath, sender) }
    @objc private func contextCopyResumeCommand(_ sender: NSMenuItem) { copySession(.resumeCommand, sender) }

    private func copySession(_ kind: AgentSessionHistory.CopyKind, _ sender: NSMenuItem) {
        guard let pane = WorkspaceStore.shared.state.panes[paneID] else { return }
        AgentSessionHistory.copy(kind, for: pane, sessionID: sender.representedObject as? String)
    }

    @objc public func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let str = pb.string(forType: .string), !str.isEmpty {
            pasteText(str)
            return
        }
        if let image = NSImage(pasteboard: pb), let savedPath = saveClipboardImage(image) {
            pasteText(savedPath + " ")
        }
    }

    private func saveClipboardImage(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/arcty/captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let fileURL = dir.appendingPathComponent("clip-\(formatter.string(from: Date())).png")
        do {
            try pngData.write(to: fileURL)
            return fileURL.path
        } catch {
            return nil
        }
    }

    // MARK: - Drag & Drop

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty {
            let escaped = urls.map { shellEscapePath($0.path) }.joined(separator: " ")
            pasteText(escaped + " ")
            return true
        }
        if let str = pb.string(forType: .string) {
            pasteText(str)
            return true
        }
        return false
    }

    private func shellEscapePath(_ path: String) -> String {
        if path.range(of: #"[^a-zA-Z0-9._/\-]"#, options: .regularExpression) == nil {
            return path
        }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Mouse & Scroll Events

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        consumedMouseDownByCmdClick = false
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        isFocusedState = true
        onFocusGained?(paneID)
        guard let surface else { return }
        ghostty_surface_set_focus(surface, true)
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, pos.x, bounds.height - pos.y, Self.ghosttyMods(event.modifierFlags))

        // Cmd+Click: Layer 1 checks OSC 8 hovered link; Layer 2 reads the exact viewport line(s)
        // under the clicked cell via ghostty_surface_read_text (works even inside TUI apps like
        // Codex / Claude / agy / opencode and supports sandbox:/..., file://..., and bare paths!).
        if event.modifierFlags.contains(.command),
           tryOpenLinkOrPathAt(viewPoint: pos, surface: surface) {
            consumedMouseDownByCmdClick = true
            return
        }

        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, Self.ghosttyMods(event.modifierFlags))
    }

    private func tryOpenLinkOrPathAt(viewPoint: NSPoint, surface: ghostty_surface_t) -> Bool {
        let cwd = WorkspaceStore.shared.state.panes[paneID]?.cwd ?? workingDirectory

        // Layer 1: OSC 8 / Ghostty hovered link URL
        if let hovered = hoveredLinkURL, !hovered.isEmpty,
           GhosttyRuntime.openLinkOrLocalPath(hovered, fallbackCwd: cwd) {
            return true
        }

        // Layer 2: Compute exact terminal cell (col, row) and read full visual line(s) around it
        let size = ghostty_surface_size(surface)
        guard size.columns > 0, size.rows > 0, size.cell_width_px > 0, size.cell_height_px > 0 else {
            return false
        }

        let topDownPoint = NSPoint(x: viewPoint.x, y: bounds.height - viewPoint.y)
        let backingPt = convertToBacking(topDownPoint)
        let clickedCol = max(0, min(Int(size.columns) - 1, Int(backingPt.x / Double(size.cell_width_px))))
        let clickedRow = max(0, min(Int(size.rows) - 1, Int(backingPt.y / Double(size.cell_height_px))))

        // Read clicked row plus up to 3 rows above/below so long paths wrapped across 2-4 lines
        // (common in narrow split panes with Codex / Claude / agy) resolve cleanly.
        let startRow = max(0, clickedRow - 3)
        let endRow = min(Int(size.rows) - 1, clickedRow + 3)

        var text = ghostty_text_s()
        let sel = ghostty_selection_s(
            top_left: ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT,
                coord: GHOSTTY_POINT_COORD_EXACT,
                x: 0,
                y: UInt32(startRow)
            ),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT,
                coord: GHOSTTY_POINT_COORD_EXACT,
                x: UInt32(size.columns - 1),
                y: UInt32(endRow)
            ),
            rectangle: false
        )
        guard ghostty_surface_read_text(surface, sel, &text) else { return false }
        defer { ghostty_surface_free_text(surface, &text) }
        guard text.text_len > 0, let ptr = text.text else { return false }

        let rawBlock = String(cString: ptr)
        let lines = rawBlock.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let targetLineIdx = clickedRow - startRow
        guard targetLineIdx >= 0 && targetLineIdx < lines.count else { return false }

        // 1. Exact token right under clickedCol on the clicked row
        if let token = extractPathToken(from: lines[targetLineIdx], aroundColumn: clickedCol),
           GhosttyRuntime.openLinkOrLocalPath(token, fallbackCwd: cwd) {
            return true
        }

        // 2. Scan individual tokens on the clicked line
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "()[]{}<>\"'`,;"))
        for part in lines[targetLineIdx].components(separatedBy: separators) where part.count >= 3 {
            if GhosttyRuntime.openLinkOrLocalPath(part, fallbackCwd: cwd) {
                return true
            }
        }

        // 3. Contiguous non-empty line spans containing targetLineIdx (shortest span first).
        // Handles 2-4 line wrapped paths (including TUI-indented wraps like Codex's `sandbox:/...`)
        // without accidentally gluing unrelated subsequent lines onto the end of a path.
        var minIdx = targetLineIdx
        while minIdx > 0 && !lines[minIdx - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            minIdx -= 1
        }
        var maxIdx = targetLineIdx
        while maxIdx + 1 < lines.count && !lines[maxIdx + 1].trimmingCharacters(in: .whitespaces).isEmpty {
            maxIdx += 1
        }

        var spans: [(Int, Int)] = []
        for lo in minIdx...targetLineIdx {
            for hi in targetLineIdx...maxIdx where hi > lo {
                spans.append((lo, hi))
            }
        }
        spans.sort { ($0.1 - $0.0) < ($1.1 - $1.0) }

        let pattern = #"(?:https?://|file://|sandbox:/|/|~/|\./|@)[^\s\)\]\}\>\"'`]+"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            for (lo, hi) in spans {
                let joined = lines[lo...hi].map { $0.trimmingCharacters(in: .whitespaces) }.joined()
                let ns = joined as NSString
                let matches = regex.matches(in: joined, range: NSRange(location: 0, length: ns.length))
                for m in matches {
                    let candidate = ns.substring(with: m.range)
                    if GhosttyRuntime.openLinkOrLocalPath(candidate, fallbackCwd: cwd) {
                        return true
                    }
                }
            }
        }

        return false
    }

    private func extractPathToken(from line: String, aroundColumn col: Int) -> String? {
        let chars = Array(line)
        guard !chars.isEmpty else { return nil }
        let idx = min(max(0, col), chars.count - 1)
        let delimiters: Set<Character> = [" ", "\t", "(", ")", "[", "]", "{", "}", "<", ">", "\"", "'", "`", ",", ";"]

        // Walk to nearest non-delimiter if user clicked right next to the path
        var anchor = idx
        if delimiters.contains(chars[anchor]) {
            if anchor > 0 && !delimiters.contains(chars[anchor - 1]) {
                anchor -= 1
            } else if anchor + 1 < chars.count && !delimiters.contains(chars[anchor + 1]) {
                anchor += 1
            } else {
                return nil
            }
        }

        var left = anchor
        while left > 0 && !delimiters.contains(chars[left - 1]) {
            left -= 1
        }
        var right = anchor
        while right + 1 < chars.count && !delimiters.contains(chars[right + 1]) {
            right += 1
        }
        return String(chars[left...right])
    }

    public override func mouseUp(with event: NSEvent) {
        if consumedMouseDownByCmdClick {
            consumedMouseDownByCmdClick = false
            return
        }
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, Self.ghosttyMods(event.modifierFlags))
    }

    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let surface else { return super.rightMouseDown(with: event) }
        if !ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, Self.ghosttyMods(event.modifierFlags)) {
            super.rightMouseDown(with: event)
        }
    }

    public override func rightMouseUp(with event: NSEvent) {
        guard let surface else { return super.rightMouseUp(with: event) }
        if !ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, Self.ghosttyMods(event.modifierFlags)) {
            super.rightMouseUp(with: event)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, pos.x, bounds.height - pos.y, Self.ghosttyMods(event.modifierFlags))
    }

    public override func mouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    public override func mouseExited(with event: NSEvent) {
        // Tell Ghostty the pointer left so link hover underlines and the hovered URL are cleared.
        guard let surface else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, Self.ghosttyMods(event.modifierFlags))
        hoveredLinkURL = nil
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precision = event.hasPreciseScrollingDeltas
        if precision {
            x *= 2
            y *= 2
        }
        var scrollMods: Int32 = precision ? 1 : 0
        let momentum: Int32 = {
            switch event.momentumPhase {
            case .began: return 1
            case .stationary: return 2
            case .changed: return 3
            case .ended: return 4
            case .cancelled: return 5
            case .mayBegin: return 6
            default: return 0
            }
        }()
        scrollMods |= (momentum << 1)
        ghostty_surface_mouse_scroll(surface, x, y, scrollMods)
    }

    // MARK: - Keyboard & CJK IME Input

    public override func keyDown(with event: NSEvent) {
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let markedBefore = markedText.length > 0
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        interpretKeyEvents([event])
        syncPreedit(clearIfNeeded: markedBefore)

        let composing = markedText.length > 0 || markedBefore

        if let list = keyTextAccumulator, !list.isEmpty {
            for text in list {
                sendKey(surface: surface, action: action, event: event, text: text, composing: false)
            }
        } else {
            let chars = Self.ghosttyCharacters(from: event)
            sendKey(surface: surface, action: action, event: event, text: chars, composing: composing)
        }
    }

    public override func keyUp(with event: NSEvent) {
        guard let surface else { return }
        sendKey(surface: surface, action: GHOSTTY_ACTION_RELEASE, event: event, text: nil, composing: false)
    }

    public override func flagsChanged(with event: NSEvent) {
        guard let surface, !hasMarkedText() else { return }
        let mods = Self.ghosttyMods(event.modifierFlags)
        let flagBit: UInt32
        switch event.keyCode {
        case 0x39: flagBit = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: flagBit = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: flagBit = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: flagBit = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: flagBit = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        let action: ghostty_input_action_e = (mods.rawValue & flagBit) != 0 ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
        sendKey(surface: surface, action: action, event: event, text: nil, composing: false)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, isFocusedState else { return false }
        if event.modifierFlags.contains(.command) {
            return false
        }
        if event.modifierFlags.contains(.control) {
            keyDown(with: event)
            return true
        }
        return false
    }

    private func sendKey(
        surface: ghostty_surface_t,
        action: ghostty_input_action_e,
        event: NSEvent,
        text: String?,
        composing: Bool
    ) {
        var keyEv = ghostty_input_key_s()
        keyEv.action = action
        keyEv.keycode = UInt32(event.keyCode)
        keyEv.mods = Self.ghosttyMods(event.modifierFlags)
        keyEv.consumed_mods = Self.ghosttyMods(event.modifierFlags.subtracting([.control, .command]))
        keyEv.composing = composing
        keyEv.unshifted_codepoint = 0
        if event.type == .keyDown || event.type == .keyUp,
           let unshifted = event.characters(byApplyingModifiers: []),
           let scalar = unshifted.unicodeScalars.first {
            keyEv.unshifted_codepoint = scalar.value
        }

        let validText: String? = {
            guard let text, !text.isEmpty, let first = text.unicodeScalars.first else { return nil }
            if first.value < 0x20 || first.value == 0x7F { return nil }
            return text
        }()

        if let validText {
            validText.withCString { ptr in
                keyEv.text = ptr
                _ = ghostty_surface_key(surface, keyEv)
            }
        } else {
            keyEv.text = nil
            _ = ghostty_surface_key(surface, keyEv)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let str = markedText.string
            let len = str.utf8.count
            str.withCString { ptr in
                ghostty_surface_preedit(surface, ptr, UInt(len))
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    private static func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var raw = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { raw |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { raw |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { raw |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { raw |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { raw |= GHOSTTY_MODS_CAPS.rawValue }
        return ghostty_input_mods_e(rawValue: raw)
    }

    private static func ghosttyCharacters(from event: NSEvent) -> String? {
        guard let chars = event.characters else { return nil }
        if chars.count == 1, let scalar = chars.unicodeScalars.first {
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return nil
            }
        }
        return chars
    }
}

// MARK: - NSTextInputClient (Native CJK IME Support)

extension TerminalSurfaceView: @preconcurrency NSTextInputClient {
    public func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    public func markedRange() -> NSRange {
        guard markedText.length > 0 else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: 0, length: markedText.length)
    }

    public func selectedRange() -> NSRange {
        NSRange(location: NSNotFound, length: 0)
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let attr = string as? NSAttributedString {
            markedText = NSMutableAttributedString(attributedString: attr)
        } else if let str = string as? String {
            markedText = NSMutableAttributedString(string: str)
        }
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    public func unmarkText() {
        if markedText.length > 0 {
            markedText.mutableString.setString("")
            syncPreedit()
        }
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    public func characterIndex(for point: NSPoint) -> Int {
        0
    }

    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        var x: Double = 0
        var y: Double = 0
        var w: Double = 10
        var h: Double = 20
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        let viewRect = NSRect(x: x, y: bounds.height - y, width: w, height: max(h, 16))
        let winRect = convert(viewRect, to: nil)
        return window?.convertToScreen(winRect) ?? winRect
    }

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        if let attr = string as? NSAttributedString {
            text = attr.string
        } else if let str = string as? String {
            text = str
        } else {
            return
        }

        unmarkText()
        if var acc = keyTextAccumulator {
            acc.append(text)
            keyTextAccumulator = acc
        } else if let surface, !text.isEmpty {
            text.withCString { ptr in
                ghostty_surface_text(surface, ptr, UInt(text.utf8.count))
            }
        }
    }

    public override func doCommand(by selector: Selector) {}
}
