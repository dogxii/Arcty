import AppKit
import Foundation
import GhosttyKit


// MARK: - Top-Level Nonisolated C Callbacks (Safe from Ghostty Renderer / IO Threads in Swift 6!)

private func arctyGhosttyWakeupCB(_ userdata: UnsafeMutableRawPointer?) {
    guard let userdata else { return }
    let runtime = Unmanaged<GhosttyRuntime>.fromOpaque(userdata).takeUnretainedValue()
    DispatchQueue.main.async {
        runtime.tick()
    }
}

private func arctyGhosttyActionCB(
    _ app: ghostty_app_t?,
    _ target: ghostty_target_s,
    _ action: ghostty_action_s
) -> Bool {
    guard let app else { return false }
    return GhosttyRuntime.handleAction(app: app, target: target, action: action)
}

private func arctyGhosttyReadClipboardCB(
    _ userdata: UnsafeMutableRawPointer?,
    _ loc: ghostty_clipboard_e,
    _ state: UnsafeMutableRawPointer?,
    _ mimes: UnsafePointer<UnsafePointer<CChar>?>?,
    _ mimesLen: Int,
    _ list: Bool
) -> ghostty_clipboard_read_result_e {
    GhosttyRuntime.handleReadClipboard(
        userdata: userdata,
        location: loc,
        state: state,
        mimes: mimes,
        mimesLen: mimesLen,
        list: list
    )
}

private func arctyGhosttyConfirmReadClipboardCB(
    _ userdata: UnsafeMutableRawPointer?,
    _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
    _ state: UnsafeMutableRawPointer?,
    _ request: ghostty_clipboard_request_e
) {
    guard let userdata, let confirm else { return }
    let view = Unmanaged<TerminalSurfaceView>.fromOpaque(userdata).takeUnretainedValue()
    guard let surface = view.surface else { return }
    var complete = ghostty_clipboard_complete_s(
        contents: confirm.pointee.contents,
        contents_len: confirm.pointee.contents_len,
        available: confirm.pointee.available,
        available_len: confirm.pointee.available_len,
        confirmed: true,
        remember: true
    )
    ghostty_surface_complete_clipboard_request(surface, &complete, state)
}

private func arctyGhosttyWriteClipboardCB(
    _ userdata: UnsafeMutableRawPointer?,
    _ loc: ghostty_clipboard_e,
    _ contents: UnsafePointer<ghostty_clipboard_content_s>?,
    _ len: Int,
    _ confirm: Bool
) {
    GhosttyRuntime.handleWriteClipboard(contents: contents, len: len)
}

private func arctyGhosttyCloseSurfaceCB(
    _ userdata: UnsafeMutableRawPointer?,
    _ processAlive: Bool
) {
    guard let userdata else { return }
    let view = Unmanaged<TerminalSurfaceView>.fromOpaque(userdata).takeUnretainedValue()
    DispatchQueue.main.async {
        view.handleSurfaceClosed()
    }
}

/// Global singleton owning `ghostty_app_t` and `ghostty_config_t`.
/// Reads the user's existing ~/.config/ghostty/config automatically and routes
/// OSC callbacks (PWD, Title, Bell, Desktop Notification, Open URL) to Arcty.
@MainActor
public final class GhosttyRuntime {
    public static let shared = GhosttyRuntime()

    public private(set) var app: ghostty_app_t?
    public private(set) var config: ghostty_config_t?

    public var onOpenLocalFile: ((URL, Int?) -> Void)?
    public var onSurfaceRequestedSplit: ((String, SplitAxis) -> Void)?
    public var onSurfaceRequestedNewTab: (() -> Void)?

    /// Window-level commands triggered by Ghostty keybindings in the user's config.
    public enum WindowCommand: Sendable {
        case toggleFullscreen
        case closeTab
        case focusSplit(delta: Int)
    }
    public var onWindowCommand: ((WindowCommand) -> Void)?

    private var initialized = false

    private init() {}

    public func bootstrap() {
        guard !initialized else { return }
        initialized = true

        _ = ghostty_init(0, nil)

        guard let cfg = Self.makeConfig() else {
            NSLog("[Arcty] ghostty_config_new failed")
            return
        }
        self.config = cfg
        ThemeEngine.shared.syncWithGhosttyConfig(cfg)

        var runtimeCfg = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(self).toOpaque(),
            supports_selection_clipboard: true,
            wakeup_cb: arctyGhosttyWakeupCB,
            action_cb: arctyGhosttyActionCB,
            read_clipboard_cb: arctyGhosttyReadClipboardCB,
            confirm_read_clipboard_cb: arctyGhosttyConfirmReadClipboardCB,
            write_clipboard_cb: arctyGhosttyWriteClipboardCB,
            close_surface_cb: arctyGhosttyCloseSurfaceCB
        )

        guard let createdApp = ghostty_app_new(&runtimeCfg, cfg) else {
            NSLog("[Arcty] ghostty_app_new failed")
            return
        }
        self.app = createdApp
        ghostty_app_set_focus(createdApp, NSApp.isActive)

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let app = self?.app { ghostty_app_set_focus(app, true) }
            }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let app = self?.app { ghostty_app_set_focus(app, false) }
            }
        }
        center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let app = self?.app { ghostty_app_keyboard_changed(app) }
            }
        }
    }

    /// Arcty's defaults, loaded before the user's Ghostty config so any of them can be overridden.
    /// Padding lives inside the surface (not as a margin around it) so background colors and
    /// images reach the pane edges.
    private static func arctyDefaults() -> String {
        let (x, y) = ArctySettings.shared.terminalPadding.xy
        var text = """
        # Written by Arcty (Settings › Terminal). Override any of these in your own Ghostty config.
        window-padding-x = \(x)
        window-padding-y = \(y)
        window-padding-balance = true
        window-padding-color = extend
        """
        let theme = ArctySettings.shared.terminalTheme
        if availableThemes().contains(theme) { text += "\ntheme = \(theme)" }
        return text
    }

    /// Theme names bundled with Arcty (Ghostty's themes folder).
    public static func availableThemes() -> [String] {
        guard let res = ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"],
              let names = try? FileManager.default.contentsOfDirectory(atPath: res + "/themes") else { return [] }
        return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The theme set by the user's own Ghostty config, if any: it wins over Arcty's choice.
    public static func userConfigTheme() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
        let dirs = [xdg + "/ghostty", home + "/Library/Application Support/com.mitchellh.ghostty"]
        var theme: String?
        for dir in dirs {
            for name in ["config", "config.ghostty"] {
                guard let text = try? String(contentsOfFile: dir + "/" + name, encoding: .utf8) else { continue }
                for line in text.split(whereSeparator: \.isNewline) {
                    let parts = line.split(separator: "=", maxSplits: 1)
                    guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "theme" else { continue }
                    let value = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    theme = value.isEmpty ? nil : value
                }
            }
        }
        return theme
    }

    private static func makeConfig() -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppProfile.supportDirectoryName, isDirectory: true)
        let defaults = dir.appendingPathComponent("ghostty-defaults.conf")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = arctyDefaults()
        if (try? String(contentsOf: defaults, encoding: .utf8)) != text {
            try? text.write(to: defaults, atomically: true, encoding: .utf8)
        }
        defaults.path.withCString { ghostty_config_load_file(cfg, $0) }
        ghostty_config_load_default_files(cfg)
        ghostty_config_load_recursive_files(cfg)
        ghostty_config_finalize(cfg)
        return cfg
    }

    /// Re-reads the Ghostty config files and applies them to every surface (Cmd+Shift+,).
    public func reloadConfig() {
        guard let app, let fresh = Self.makeConfig() else { return }
        ghostty_app_update_config(app, fresh)
        if let old = config {
            ghostty_config_free(old)
        }
        config = fresh
        ThemeEngine.shared.syncWithGhosttyConfig(fresh)
    }

    /// Opens the Ghostty config file (which Arcty shares) in the default text editor, creating it if needed.
    public func openConfigFile() {
        let str = ghostty_config_open_path()
        defer { ghostty_string_free(str) }
        guard let ptr = str.ptr, str.len > 0 else { return }
        let data = Data(bytes: ptr, count: Int(str.len))
        guard let path = String(data: data, encoding: .utf8) else { return }

        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            try? fm.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            fm.createFile(atPath: path, contents: Data())
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-t", path]
        try? proc.run()
    }

    public func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    // MARK: - Nonisolated C Callback Handlers

    nonisolated static func handleAction(
        app: ghostty_app_t,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        let surfaceView: TerminalSurfaceView? = {
            guard target.tag == GHOSTTY_TARGET_SURFACE,
                  let surface = target.target.surface,
                  let ud = ghostty_surface_userdata(surface) else {
                return nil
            }
            return Unmanaged<TerminalSurfaceView>.fromOpaque(ud).takeUnretainedValue()
        }()

        switch action.tag {
        case GHOSTTY_ACTION_PWD:
            if let pwdPtr = action.action.pwd.pwd {
                let pwd = String(cString: pwdPtr)
                if let paneID = surfaceView?.paneID {
                    DispatchQueue.main.async {
                        WorkspaceStore.shared.updatePaneMetadata(paneID: paneID, cwd: pwd)
                    }
                }
            }
            return true

        case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_SET_TAB_TITLE:
            if let titlePtr = action.action.set_title.title, let paneID = surfaceView?.paneID {
                let title = String(cString: titlePtr)
                SignalTrace.log(paneID, "title", title)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        AgentProcessMonitor.shared.titleChanged(paneID: paneID, raw: title)
                    }
                }
            }
            return true

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            if let paneID = surfaceView?.paneID {
                let state = action.action.progress_report.state
                let active = state != GHOSTTY_PROGRESS_STATE_REMOVE
                SignalTrace.log(paneID, "progress", "state=\(state.rawValue) value=\(action.action.progress_report.progress)")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        AgentProcessMonitor.shared.progressChanged(paneID: paneID, active: active)
                    }
                }
            }
            return true

        case GHOSTTY_ACTION_RING_BELL:
            if let paneID = surfaceView?.paneID {
                SignalTrace.log(paneID, "bell", "")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        AgentProcessMonitor.shared.bell(paneID: paneID)
                    }
                }
            }
            return true

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            let title = action.action.desktop_notification.title.map { String(cString: $0) } ?? ""
            let body = action.action.desktop_notification.body.map { String(cString: $0) } ?? ""
            let paneID = surfaceView?.paneID
            SignalTrace.log(paneID ?? "-", "notify", "\(title) | \(body)")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentProcessMonitor.shared.desktopNotification(
                        paneID: paneID,
                        title: title.isEmpty ? "Arcty" : title,
                        body: body
                    )
                }
            }
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let shape = action.action.mouse_shape
            DispatchQueue.main.async {
                switch shape {
                case GHOSTTY_MOUSE_SHAPE_POINTER:
                    NSCursor.pointingHand.set()
                case GHOSTTY_MOUSE_SHAPE_TEXT:
                    NSCursor.iBeam.set()
                case GHOSTTY_MOUSE_SHAPE_GRAB:
                    NSCursor.openHand.set()
                case GHOSTTY_MOUSE_SHAPE_GRABBING:
                    NSCursor.closedHand.set()
                case GHOSTTY_MOUSE_SHAPE_CROSSHAIR:
                    NSCursor.crosshair.set()
                default:
                    NSCursor.arrow.set()
                }
            }
            return true

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            if let surfaceView {
                let urlStr: String?
                if let ptr = action.action.mouse_over_link.url, action.action.mouse_over_link.len > 0 {
                    let data = Data(bytes: ptr, count: Int(action.action.mouse_over_link.len))
                    urlStr = String(data: data, encoding: .utf8)
                } else {
                    urlStr = nil
                }
                DispatchQueue.main.async {
                    surfaceView.hoveredLinkURL = urlStr
                }
            }
            return true

        case GHOSTTY_ACTION_OPEN_URL:
            if let urlPtr = action.action.open_url.url {
                let data = Data(bytes: urlPtr, count: Int(action.action.open_url.len))
                if let urlStr = String(data: data, encoding: .utf8) {
                    let paneID = surfaceView?.paneID
                    DispatchQueue.main.async {
                        let cwd = paneID.flatMap { WorkspaceStore.shared.state.panes[$0]?.cwd }
                        _ = Self.openLinkOrLocalPath(urlStr, fallbackCwd: cwd)
                    }
                }
            }
            return true

        case GHOSTTY_ACTION_NEW_SPLIT:
            let axis: SplitAxis = (action.action.new_split == GHOSTTY_SPLIT_DIRECTION_DOWN || action.action.new_split == GHOSTTY_SPLIT_DIRECTION_UP)
                ? .vertical : .horizontal
            if let paneID = surfaceView?.paneID {
                DispatchQueue.main.async {
                    GhosttyRuntime.shared.onSurfaceRequestedSplit?(paneID, axis)
                }
                return true
            }
            return false

        case GHOSTTY_ACTION_NEW_TAB:
            DispatchQueue.main.async {
                GhosttyRuntime.shared.onSurfaceRequestedNewTab?()
            }
            return true

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // Ghostty forces `wait-after-command` for embedder-supplied commands (our `zmx attach`),
            // so on its own it would leave a dead "press any key" pane behind. Close the pane like a
            // normal terminal does when the shell exits. A command that died almost immediately is
            // left to Ghostty's error message instead, so a broken setup can't loop reopening tabs.
            let runtimeMs = action.action.child_exited.timetime_ms
            guard let surfaceView, runtimeMs >= 500 else { return false }
            DispatchQueue.main.async {
                surfaceView.handleSurfaceClosed()
            }
            return true

        case GHOSTTY_ACTION_START_SEARCH:
            guard let surfaceView else { return false }
            let needle = action.action.start_search.needle.map { String(cString: $0) }
            DispatchQueue.main.async {
                var state = surfaceView.searchState
                state.isActive = true
                if let needle, !needle.isEmpty { state.needle = needle }
                surfaceView.searchFocusRequested = true
                surfaceView.searchState = state
                // Re-post even if unchanged so an already-open bar takes focus again on Cmd+F.
                NotificationCenter.default.post(name: .arctyTerminalSearchChanged, object: surfaceView)
            }
            return true

        case GHOSTTY_ACTION_END_SEARCH:
            guard let surfaceView else { return false }
            DispatchQueue.main.async {
                surfaceView.searchState = TerminalSearchState()
            }
            return true

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            guard let surfaceView else { return false }
            let total = Int(action.action.search_total.total)
            DispatchQueue.main.async {
                surfaceView.searchState.total = total >= 0 ? total : nil
            }
            return true

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            guard let surfaceView else { return false }
            let selected = Int(action.action.search_selected.selected)
            DispatchQueue.main.async {
                surfaceView.searchState.selected = selected >= 0 ? selected : nil
            }
            return true

        case GHOSTTY_ACTION_OPEN_CONFIG:
            DispatchQueue.main.async {
                GhosttyRuntime.shared.openConfigFile()
            }
            return true

        case GHOSTTY_ACTION_RELOAD_CONFIG:
            DispatchQueue.main.async {
                GhosttyRuntime.shared.reloadConfig()
            }
            return true

        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
            DispatchQueue.main.async {
                GhosttyRuntime.shared.onWindowCommand?(.toggleFullscreen)
            }
            return true

        case GHOSTTY_ACTION_CLOSE_TAB:
            DispatchQueue.main.async {
                GhosttyRuntime.shared.onWindowCommand?(.closeTab)
            }
            return true

        case GHOSTTY_ACTION_GOTO_SPLIT:
            let direction = action.action.goto_split
            let delta: Int
            switch direction {
            case GHOSTTY_GOTO_SPLIT_PREVIOUS, GHOSTTY_GOTO_SPLIT_UP, GHOSTTY_GOTO_SPLIT_LEFT: delta = -1
            default: delta = 1
            }
            DispatchQueue.main.async {
                GhosttyRuntime.shared.onWindowCommand?(.focusSplit(delta: delta))
            }
            return true

        default:
            return false
        }
    }

    nonisolated static func handleReadClipboard(
        userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLen: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard let userdata else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        let view = Unmanaged<TerminalSurfaceView>.fromOpaque(userdata).takeUnretainedValue()
        guard let surface = view.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }

        let pb = NSPasteboard.general
        guard let str = pb.string(forType: .string) else {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }

        let mimeCStr = strdup("text/plain")
        let dataBytes = Array(str.utf8)
        defer { free(mimeCStr) }

        dataBytes.withUnsafeBufferPointer { buf in
            var content = ghostty_clipboard_content_s(
                mime: mimeCStr,
                data: buf.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                len: buf.count
            )
            withUnsafePointer(to: &content) { contentPtr in
                var complete = ghostty_clipboard_complete_s(
                    contents: contentPtr,
                    contents_len: 1,
                    available: nil,
                    available_len: 0,
                    confirmed: true,
                    remember: true
                )
                ghostty_surface_complete_clipboard_request(surface, &complete, state)
            }
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    nonisolated static func handleWriteClipboard(
        contents: UnsafePointer<ghostty_clipboard_content_s>?,
        len: Int
    ) {
        guard let contents, len > 0 else { return }
        for i in 0..<len {
            let entry = contents[i]
            let mime = entry.mime.map { String(cString: $0) } ?? ""
            if mime.hasPrefix("text/"), let ptr = entry.data, entry.len > 0 {
                let data = Data(bytes: ptr, count: entry.len)
                if let str = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(str, forType: .string)
                    }
                    return
                }
            }
        }
    }

    @MainActor
    @discardableResult
    public static func openLinkOrLocalPath(_ raw: String, fallbackCwd: String? = nil) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]<>\"'`,;")))
        guard !trimmed.isEmpty else { return false }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https") {
            NSWorkspace.shared.open(url)
            return true
        }

        // Support file://, OpenAI Codex's sandbox:/..., @path, and raw absolute/relative paths
        var candidatePath = trimmed
        if candidatePath.hasPrefix("@") {
            candidatePath.removeFirst()
        }
        if candidatePath.hasPrefix("file://") {
            candidatePath = URL(string: candidatePath)?.path ?? String(candidatePath.dropFirst("file://".count))
        } else if candidatePath.hasPrefix("sandbox://") {
            candidatePath = "/" + String(candidatePath.dropFirst("sandbox://".count))
        } else if candidatePath.hasPrefix("sandbox:") {
            candidatePath = String(candidatePath.dropFirst("sandbox:".count))
        }
        // Strip optional #L10-20 or :line or :line:col suffix
        if let hashLine = candidatePath.range(of: #"#L\d+(?:-L?\d+)?$"#, options: .regularExpression) {
            candidatePath.removeSubrange(hashLine)
        }
        if let lineSuffix = candidatePath.range(of: #":\d+(?::\d+)?$"#, options: .regularExpression) {
            candidatePath.removeSubrange(lineSuffix)
        }
        candidatePath = (candidatePath as NSString).expandingTildeInPath

        if !candidatePath.hasPrefix("/") {
            let base = fallbackCwd ?? WorkspaceStore.shared.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
            candidatePath = URL(fileURLWithPath: base).appendingPathComponent(candidatePath).standardizedFileURL.path
        }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidatePath, isDirectory: &isDir) {
            // Files and folders both open in the Inspector's Files tab: a folder of screenshots
            // shows as a grid there instead of another Finder window.
            // (the window's onOpenLocalFile does the reveal and shows the inspector)
            let fileURL = URL(fileURLWithPath: candidatePath)
            if let open = GhosttyRuntime.shared.onOpenLocalFile {
                open(fileURL, nil)
            } else {
                WorkspaceStore.shared.revealInFiles(fileURL)
            }
            return true
        }
        return false
    }
}
