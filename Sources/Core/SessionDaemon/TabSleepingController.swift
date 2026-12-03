import Foundation

/// Browser-like Tab Sleeping (Memory Saver) controller.
/// Keeps Metal GPU surfaces allocated ONLY for active & recently-used panes;
/// automatically unloads `ghostty_surface_t` VRAM for background tabs idle > 5 minutes,
/// relying on `zmx` (~2MB per session) to preserve live PTY processes & scrollback.
/// When a sleeping pane wakes, a fresh detached TerminalSurfaceView is instantiated so
/// Ghostty's Metal IOSurfaceLayer always configures cleanly before `addSubview`.
@MainActor
public final class TabSleepingController {
    public static let shared = TabSleepingController()

    private var surfaces: [String: TerminalSurfaceView] = [:]
    private var lastVisibleAt: [String: Date] = [:]
    private var sweepTimer: Timer?
    /// 0 = never sleep (Settings › Advanced).
    private var sleepAfterSeconds: TimeInterval { TimeInterval(ArctySettings.shared.sleepBackgroundTabsMinutes * 60) }

    private init() {}

    public func start() {
        guard sweepTimer == nil else { return }
        sweepTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sweepInactiveSurfaces()
                WorkspaceStore.shared.purgeExpiredTrashSessions()
            }
        }
    }

    public func surfaceView(
        for paneID: String,
        spaceID: String,
        workingDirectory: String,
        initialCommand: String? = nil,
        initialInput: @autoclosure () -> String? = nil
    ) -> TerminalSurfaceView {
        lastVisibleAt[paneID] = Date()
        if let existing = surfaces[paneID], !existing.isSleeping, existing.surface != nil {
            existing.setVisible(true)
            return existing
        }
        // Always instantiate a fresh detached NSView so Metal.zig sets IOSurfaceLayer cleanly!
        let view = TerminalSurfaceView(
            paneID: paneID,
            spaceID: spaceID,
            workingDirectory: workingDirectory,
            initialCommand: initialCommand,
            initialInput: initialInput()
        )
        view.setVisible(true)
        surfaces[paneID] = view
        return view
    }

    public func existingSurface(for paneID: String) -> TerminalSurfaceView? {
        surfaces[paneID]
    }

    public func markVisiblePanes(_ visiblePaneIDs: Set<String>) {
        let now = Date()
        for (paneID, view) in surfaces {
            if visiblePaneIDs.contains(paneID) {
                lastVisibleAt[paneID] = now
                view.setVisible(true)
            } else {
                view.setVisible(false)
            }
        }
    }

    public func detachSurface(for paneID: String) {
        if let view = surfaces.removeValue(forKey: paneID) {
            view.removeFromSuperview()
            view.sleepSurface()
        }
        lastVisibleAt.removeValue(forKey: paneID)
        AgentProcessMonitor.shared.surfaceDetached(paneID: paneID)
    }

    private func sweepInactiveSurfaces() {
        let activeIDs = Set(WorkspaceStore.shared.activeTab?.rootNode.allTerminalPaneIDs ?? [])
        let now = Date()
        for (paneID, view) in surfaces {
            guard !activeIDs.contains(paneID) else { continue }
            let lastSeen = lastVisibleAt[paneID] ?? .distantPast
            if sleepAfterSeconds > 0, now.timeIntervalSince(lastSeen) > sleepAfterSeconds, !view.isSleeping {
                view.removeFromSuperview()
                view.sleepSurface()
                surfaces.removeValue(forKey: paneID)
                AgentProcessMonitor.shared.surfaceDetached(paneID: paneID)
            }
        }
    }
}
