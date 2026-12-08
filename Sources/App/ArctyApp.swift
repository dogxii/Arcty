import AppKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var mainWindowController: MainWindowController?

    /// Arcty opened from a shell inside Claude Code (`open Arcty.app`) inherits that session's
    /// markers, and every terminal would pass them on: a Claude started there believes it is a
    /// sub-agent ("Transcript saving is off — inherited CLAUDE_CODE_CHILD_SESSION marker").
    /// Only the per-session markers go; user configuration (`CLAUDE_CODE_USE_BEDROCK`…) stays.
    static func dropInheritedAgentSession() {
        let markers = [
            "CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT",
            "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_SESSION_ID",
            "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_CHILD_NOTES_DIR",
            "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN",
            // Started from a shell inside an Arcty pane: zmx would take every new pane for a
            // client nested in that session and fail to start it.
            "ZMX_SESSION"
        ]
        for name in markers { unsetenv(name) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Self.dropInheritedAgentSession()
        // Reads agents' saved conversations once, so the Omnibar's first search is instant.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { _ = AgentSessionHistory.load() }

        if let resPath = Bundle.main.resourcePath {
            let ghosttyRes = (resPath as NSString).appendingPathComponent("ghostty")
            // Always our own (overwrite): launched from a Ghostty shell, the inherited value points
            // at Ghostty.app, and terminals would quietly depend on another app being installed.
            if FileManager.default.fileExists(atPath: ghosttyRes) {
                setenv("GHOSTTY_RESOURCES_DIR", ghosttyRes, 1)
            }
        }

        // Before any terminal attaches (attaching recreates a missing session): panes whose
        // session died with a conversation in it offer to resume it.
        ConversationKeeper.findInterrupted()

        // Bootstrap libghostty runtime & background managers
        GhosttyRuntime.shared.bootstrap()
        TabSleepingController.shared.start()
        AgentProcessMonitor.shared.start()
        ConversationKeeper.start()
        UpdateChecker.shared.start()

        // Notifications (agent waiting for input, OSC 9/777) only work inside a real .app bundle.
        if Bundle.main.bundlePath.hasSuffix(".app") {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        let controller = MainWindowController()
        self.mainWindowController = controller
        NSApp.mainMenu = MainMenuBuilder.build(controller: controller)

        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.layoutZones()
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async {
            controller.focusActiveTerminal()
            Self.applyDebugHooks(controller)
        }
        AgentLauncher.shared.refresh()
        RemoteServer.shared.bind()
    }

    private static func debugType(_ keys: String, in window: NSWindow?) {
        guard let window, let view = window.firstResponder as? NSView else { return }
        FileHandle.standardError.write(Data("ARCTY_DEBUG_TYPE → \(type(of: view))\n".utf8))
        let letters = "asdfhgzxcv_bqweryt123465=97-80]ou[ip_lj'k;\\,/nm."
        for (i, ch) in keys.enumerated() {
            let (chars, code): (String, UInt16) = {
                switch ch {
                case "⌫": return ("\u{7f}", 51)
                case "⏎": return ("\r", 36)
                case " ": return (" ", 49)
                default:
                    let idx = letters.firstIndex(of: ch).map { letters.distance(from: letters.startIndex, to: $0) } ?? 0
                    return (String(ch), UInt16(idx))
                }
            }()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(i)) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, characters: chars,
                                                       charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { continue }
                    if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
                }
            }
        }
    }

    /// Development aid for screenshot-based UI checks, only honoured in a non-default profile:
    /// `ARCTY_DEBUG_SHOW=omnibar,inspector,files` opens those panels at launch (`jump` runs ⌘J
    /// after 14 s) and
    /// `ARCTY_DEBUG_QUERY` pre-fills the Omnibar.
    private static func applyDebugHooks(_ controller: MainWindowController) {
        guard AppProfile.name != nil else { return }
        let env = ProcessInfo.processInfo.environment
        let panels = Set((env["ARCTY_DEBUG_SHOW"] ?? "").split(separator: ",").map(String.init))
        if panels.contains("files") { WorkspaceStore.shared.requestedInspectorTab = 1 }
        // `ARCTY_DEBUG_REVEAL=<path>` acts like ⌘-clicking that path in the terminal.
        if let path = env["ARCTY_DEBUG_REVEAL"], !path.isEmpty {
            _ = GhosttyRuntime.openLinkOrLocalPath(path)
        }
        if panels.contains("inspector") || panels.contains("files"), !WorkspaceStore.shared.state.inspectorVisible { controller.toggleInspector() }
        if panels.contains("rename") { controller.renameActiveTab() }
        if panels.contains("split") { controller.splitHorizontal() }
        if panels.contains("omnibar") { controller.toggleOmnibar(initialQuery: env["ARCTY_DEBUG_QUERY"] ?? "") }
        if let path = env["ARCTY_DEBUG_MARKS"], !path.isEmpty {
            AgentMark.writeContactSheet(to: URL(fileURLWithPath: path))
        }
        // `ARCTY_DEBUG_LAUNCH="<command>"` opens a Claude tab running <command> (e.g. the fake agent).
        // `ARCTY_DEBUG_AGENTS="agy,opencode"` opens a tab per agent (its real CLI).
        if let cmd = env["ARCTY_DEBUG_LAUNCH"], !cmd.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { controller.newAgentTab(.claude, command: cmd) }
        }
        // `ARCTY_DEBUG_TYPE="echo hi⌫⌫ok⏎"` feeds those keys to the focused terminal's keyDown /
        // keyUp after 3 s — Arcty's real key path, inside this process only (⌫ delete, ⏎ return).
        if let keys = env["ARCTY_DEBUG_TYPE"], !keys.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Self.debugType(keys, in: controller.window) }
        }
        // `ARCTY_DEBUG_STEPS="3:split,6:send,9:prompt=review,12:prompt=task=Fix login!"` runs
        // steps at those seconds: split, sidebar (show/hide), space (next space), size=<w>x<h>,
        // close, reopen (Dock click), settings=<section>, snapshot=<png>, settingsshot=<png>, spaces=<name>+<name>,
        // send (select all in the focused pane, Send to Agent),
        // prompt=<file name>[=<input>] (a trailing ! starts a new agent tab).
        for step in (env["ARCTY_DEBUG_STEPS"] ?? "").split(separator: ",") {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let at = Double(parts[0]) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { controller.debugStep(parts[1]) }
        }
        for (i, name) in (env["ARCTY_DEBUG_AGENTS"] ?? "").split(separator: ",").enumerated() {
            guard let agent = AgentCLI(rawValue: String(name)) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(i)) { controller.newAgentTab(agent) }
        }
        if let section = panels.lazy.compactMap({ $0.hasPrefix("settings") ? $0 : nil }).first {
            // "settings" or "settings:agents"
            let name = section.split(separator: ":").dropFirst().first.map(String.init)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                SettingsWindowController.shared.show(name.flatMap(SettingsSection.init(rawValue:)))
            }
            // "settings:tour" steps through every section, 3 s each, for screenshots.
            if name == "tour" {
                for (i, s) in SettingsSection.allCases.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + 3.0 * Double(i)) {
                        SettingsWindowController.shared.show(s)
                    }
                }
            }
        }
        // `ARCTY_DEBUG_REMOTE_LINK=<file>` starts pairing and writes the arcty://pair link there.
        if let path = env["ARCTY_DEBUG_REMOTE_LINK"], !path.isEmpty {
            ArctySettings.shared.remoteEnabled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                RemoteServer.shared.beginPairing()
                try? RemoteServer.shared.pairing?.url.absoluteString.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
        if let spec = env["ARCTY_DEBUG_SETTINGS"], !spec.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { ArctySettings.shared.applyDebugOverrides(spec) }
        }
        if panels.contains("jump") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) { controller.jumpToAttention() }
        }
        if panels.contains("search") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                controller.findInTerminal()
                controller.debugSearch(env["ARCTY_DEBUG_QUERY"] ?? "")
            }
        }
    }

    @objc func showAbout(_ sender: Any?) {
        let credits = NSMutableAttributedString(
            string: "Built on libghostty and zmx.\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        )
        credits.append(NSAttributedString(
            string: "github.com/dogxii/Arcty",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .link: URL(string: "https://github.com/dogxii/Arcty")!]
        ))
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: credits.length))
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.credits: credits]
        if let version = UpdateChecker.shared.current { options[.applicationVersion] = version.description }
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func checkForUpdates(_ sender: Any?) {
        SettingsWindowController.shared.show(.general)
        UpdateChecker.shared.check(userInitiated: true)
    }

    /// Closing the window only hides it: agents keep being watched (notifications, Dock badge,
    /// Arcty Remote) and the Dock, a notification or ⌘T brings it back. ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Dock click with no window on screen (the main window was closed while Settings stayed open).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if mainWindowController?.window?.isVisible != true {
            mainWindowController?.bringToFront()
        }
        return true
    }

    /// Tabs normally outlive Arcty (zmx keeps them running). Without zmx they end with the app,
    /// so quitting asks first — the one case where ⌘Q loses work.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let tabs = WorkspaceStore.shared.state.tabs.count
        guard ZmxSessionManager.shared.executablePath == nil, tabs > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = tabs == 1 ? "Quit Arcty and Close Your Tab?" : "Quit Arcty and Close \(tabs) Tabs?"
        alert.informativeText = "Arcty can't keep tabs running after it quits on this Mac, so anything running in them will stop."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        WorkspaceStore.shared.saveNow()
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Show banners even while Arcty is frontmost: they are only posted for panes the user isn't looking at.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let paneID = userInfo[AgentProcessMonitor.paneIDUserInfoKey] as? String
        let releasePage = (userInfo[UpdateChecker.releaseURLUserInfoKey] as? String).flatMap(URL.init(string:))
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if releasePage != nil {
                    NSApp.activate(ignoringOtherApps: true)
                    SettingsWindowController.shared.show(.general)
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
                if let paneID {
                    self.mainWindowController?.revealPane(paneID)
                }
            }
        }
        completionHandler()
    }
}

/// Standard macOS menu bar. Tab and pane commands target the window controller directly so their
/// shortcuts work no matter which view has focus (its `validateMenuItem` turns them off while
/// another window, like Settings, is in front); Edit/Window items go through the responder chain
/// so text fields (Omnibar, rename sheets) get Undo/Cut/Copy/Paste as expected.
@MainActor
enum MainMenuBuilder {
    static func build(controller: MainWindowController) -> NSMenu {
        let mainMenu = NSMenu()

        func item(
            _ title: String,
            _ action: Selector?,
            _ key: String = "",
            _ mods: NSEvent.ModifierFlags = [.command],
            target: AnyObject? = nil,
            tag: Int = 0
        ) -> NSMenuItem {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
            menuItem.keyEquivalentModifierMask = mods
            menuItem.target = target
            menuItem.tag = tag
            return menuItem
        }

        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            mainMenu.addItem(holder)
            return menu
        }

        let c = controller
        typealias MWC = MainWindowController

        // App
        let services = NSMenu(title: "Services")
        NSApp.servicesMenu = services
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        _ = submenu("Arcty", [
            item("About Arcty", #selector(AppDelegate.showAbout(_:)), target: NSApp.delegate),
            item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)), target: NSApp.delegate),
            .separator(),
            item("Settings…", #selector(MWC.showSettings(_:)), ",", target: c),
            .separator(),
            item("Open Ghostty Config…", #selector(MWC.openGhosttyConfig(_:)), target: c),
            item("Reload Ghostty Config", #selector(MWC.reloadGhosttyConfig(_:)), ",", [.command, .shift], target: c),
            .separator(),
            servicesItem,
            .separator(),
            item("Hide Arcty", #selector(NSApplication.hide(_:)), "h", target: NSApp),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp),
            .separator(),
            item("Quit Arcty", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        ])

        // File
        var fileItems: [NSMenuItem] = [
            item("New Tab", #selector(MWC.newTab(_:)), "t", target: c),
            item("New Space from Folder…", #selector(MWC.newSpace(_:)), "n", [.command, .shift], target: c),
            item("New Git Worktree…", #selector(MWC.newWorktree(_:)), "n", [.command, .option], target: c),
            .separator(),
            item("Rename Tab…", #selector(MWC.renameActiveTab(_:)), "r", [.command, .shift], target: c),
            item("Rename Pane…", #selector(MWC.renameFocusedPane(_:)), "r", [.command, .option], target: c),
            .separator(),
            // Retitled by validateMenuItem: Close Pane / Close Tab / Close Window.
            item("Close Tab", #selector(MWC.closeActiveTab(_:)), "w", target: c),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
            item("Reopen Closed Tab", #selector(MWC.reopenClosedTab(_:)), "t", [.command, .shift], target: c),
            .separator(),
            item("Split Right", #selector(MWC.splitHorizontal(_:)), "d", target: c),
            item("Split Down", #selector(MWC.splitVertical(_:)), "d", [.command, .shift], target: c),
            item("Select Previous Pane", #selector(MWC.focusPrevSplit(_:)), "[", target: c),
            item("Select Next Pane", #selector(MWC.focusNextSplit(_:)), "]", target: c),
            .separator(),
            item("Go to Agent That Needs You", #selector(MWC.jumpToAttention(_:)), "j", target: c),
            .separator(),
            item("Select Previous Tab", #selector(MWC.selectPrevTab(_:)), "[", [.command, .shift], target: c),
            item("Select Next Tab", #selector(MWC.selectNextTab(_:)), "]", [.command, .shift], target: c),
            item("Select Previous Space", #selector(MWC.selectPrevSpace(_:)), String(utf16CodeUnits: [unichar(NSUpArrowFunctionKey)], count: 1), [.command, .control], target: c),
            item("Select Next Space", #selector(MWC.selectNextSpace(_:)), String(utf16CodeUnits: [unichar(NSDownArrowFunctionKey)], count: 1), [.command, .control], target: c)
        ]
        // ⌘1…⌘9: shortcuts only, kept out of sight so the menu stays short.
        for n in 1...9 {
            let tabItem = item("Tab \(n)", #selector(MWC.selectTabByNumber(_:)), "\(n)", target: c, tag: n)
            tabItem.isHidden = true
            tabItem.allowsKeyEquivalentWhenHidden = true
            fileItems.append(tabItem)
        }
        fileItems += [
            .separator(),
            item("Omnibar…", #selector(MWC.toggleOmnibar(_:)), "l", target: c),
            item("Prompts…", #selector(MWC.showPrompts(_:)), "p", target: c),
        ]
        _ = submenu("File", fileItems)

        // Edit — nil target: routed through the responder chain
        _ = submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            item("Send Selection to Agent", #selector(MWC.sendSelectionToAgent(_:)), "a", [.command, .shift], target: c),
            .separator(),
            item("Find…", #selector(MWC.findInTerminal(_:)), "f", target: c),
            item("Find Next", #selector(MWC.findNext(_:)), "g", target: c),
            item("Find Previous", #selector(MWC.findPrevious(_:)), "g", [.command, .shift], target: c)
        ])

        // View — toggles are retitled Show/Hide by validateMenuItem.
        _ = submenu("View", [
            item("Hide Sidebar", #selector(MWC.toggleSidebar(_:)), "b", target: c),
            item("Show Inspector", #selector(MWC.toggleInspector(_:)), "\\", target: c),
            .separator(),
            item("Bigger Text", #selector(MWC.increaseFontSize(_:)), "=", target: c),
            item("Smaller Text", #selector(MWC.decreaseFontSize(_:)), "-", target: c),
            item("Actual Size", #selector(MWC.resetFontSize(_:)), "0", target: c),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        ])

        // Window
        let windowMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), target: NSApp)
        ])
        NSApp.windowsMenu = windowMenu

        // Help
        let helpMenu = submenu("Help", [
            item("Arcty on GitHub", #selector(MWC.openProjectPage(_:)), target: c)
        ])
        NSApp.helpMenu = helpMenu

        return mainMenu
    }
}

@main
@MainActor
enum ArctyMain {
    // Must be retained strongly: NSApplication.delegate is weak and Swift Release (-O)
    // otherwise releases a local variable before NSApplication.run() starts!
    private static let appDelegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = appDelegate
        app.run()
    }
}
