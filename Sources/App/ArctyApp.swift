import AppKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        if let resPath = Bundle.main.resourcePath {
            let ghosttyRes = (resPath as NSString).appendingPathComponent("ghostty")
            if FileManager.default.fileExists(atPath: ghosttyRes) {
                setenv("GHOSTTY_RESOURCES_DIR", ghosttyRes, 0)
            }
        }

        // Bootstrap libghostty runtime & background managers
        GhosttyRuntime.shared.bootstrap()
        TabSleepingController.shared.start()
        AgentProcessMonitor.shared.start()

        // Request macOS notification permission for background Agent approval alerts (only when running inside .app bundle)
        if Bundle.main.bundlePath.hasSuffix(".app") {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        let controller = MainWindowController()
        self.mainWindowController = controller
        buildMainMenu(controller: controller)

        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.layoutZones()
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async {
            controller.focusActiveTerminal()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        WorkspaceStore.shared.save()
    }

    private func buildMainMenu(controller: MainWindowController) {
        let mainMenu = NSMenu()

        func makeItem(
            _ title: String,
            action: Selector,
            key: String,
            mods: NSEvent.ModifierFlags = [.command],
            target: AnyObject? = nil
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            return item
        }

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Arcty")
        appMenu.addItem(makeItem("About Arcty", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), key: "", mods: [], target: NSApp))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("Quit Arcty", action: #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // Shell / Browser Session Menu (bound directly to MainWindowController so shortcuts always work!)
        let shellItem = NSMenuItem()
        let shellMenu = NSMenu(title: "Sessions")
        shellMenu.addItem(makeItem("New Tab", action: #selector(MainWindowController.newTab(_:)), key: "t", target: controller))
        shellMenu.addItem(makeItem("Reopen Closed Tab", action: #selector(MainWindowController.reopenClosedTab(_:)), key: "t", mods: [.command, .shift], target: controller))
        shellMenu.addItem(makeItem("Close Tab", action: #selector(MainWindowController.closeActiveTab(_:)), key: "w", target: controller))
        shellMenu.addItem(.separator())
        shellMenu.addItem(makeItem("Split Right", action: #selector(MainWindowController.splitHorizontal(_:)), key: "d", target: controller))
        shellMenu.addItem(makeItem("Split Down", action: #selector(MainWindowController.splitVertical(_:)), key: "d", mods: [.command, .shift], target: controller))
        shellMenu.addItem(makeItem("Previous Split", action: #selector(MainWindowController.focusPrevSplit(_:)), key: "[", target: controller))
        shellMenu.addItem(makeItem("Next Split", action: #selector(MainWindowController.focusNextSplit(_:)), key: "]", target: controller))
        shellMenu.addItem(.separator())
        shellMenu.addItem(makeItem("Previous Tab", action: #selector(MainWindowController.selectPrevTab(_:)), key: "[", mods: [.command, .shift], target: controller))
        shellMenu.addItem(makeItem("Next Tab", action: #selector(MainWindowController.selectNextTab(_:)), key: "]", mods: [.command, .shift], target: controller))
        for n in 1...9 {
            let item = makeItem("Tab \(n)", action: #selector(MainWindowController.selectTabByNumber(_:)), key: "\(n)", target: controller)
            item.tag = n
            shellMenu.addItem(item)
        }
        shellMenu.addItem(.separator())
        shellMenu.addItem(makeItem("Omnibar…", action: #selector(MainWindowController.toggleOmnibar(_:)), key: "l", target: controller))
        shellMenu.addItem(makeItem("Prompt Composer…", action: #selector(MainWindowController.toggleComposer(_:)), key: "e", target: controller))
        shellItem.submenu = shellMenu
        mainMenu.addItem(shellItem)

        // Edit Menu (routes via FirstResponder to TerminalSurfaceView / NSTextView)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(makeItem("Copy", action: #selector(NSText.copy(_:)), key: "c"))
        editMenu.addItem(makeItem("Paste", action: #selector(NSText.paste(_:)), key: "v"))
        editMenu.addItem(makeItem("Select All", action: #selector(NSText.selectAll(_:)), key: "a"))
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // View Menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(makeItem("Toggle Sidebar", action: #selector(MainWindowController.toggleSidebar(_:)), key: "b", target: controller))
        viewMenu.addItem(makeItem("Toggle Review Inspector", action: #selector(MainWindowController.toggleInspector(_:)), key: "\\", target: controller))
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        NSApp.mainMenu = mainMenu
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
