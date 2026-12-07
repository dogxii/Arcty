import ArctyRemoteKit
import BackgroundTasks
import SwiftUI
import UserNotifications

/// Tells you when an agent on your Mac needs you or is done, and keeps the app icon's badge at
/// the number of agents waiting for you.
///
/// There is no push service yet (it needs a paid Apple developer account), so this hears from
/// the Mac only while Arcty Remote is connected: while it's open, for half a minute after you
/// leave it, and whenever iOS lets it check in the background.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    static let refreshTask = "dev.arcty.remote.refresh"
    static let enabledKey = "notifications"

    var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Mac → pane → activity last heard, so a check after a while reports only what changed.
    private var seen: [String: [String: String]]
    /// Mac → when its last state arrived.
    private var lastHeard: [String: Date] = [:]
    private var lingering: UIBackgroundTaskIdentifier = .invalid
    private var lingerTask: Task<Void, Never>?
    private static let seenKey = "notifiedActivity"

    private override init() {
        let data = UserDefaults.standard.data(forKey: Self.seenKey)
        seen = data.flatMap { try? JSONDecoder().decode([String: [String: String]].self, from: $0) } ?? [:]
        super.init()
    }

    func start() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks once, after the first connection: by then it's clear what the alerts are for.
    func askIfNeeded() async {
        guard enabled else { return }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        updateBadge()
    }

    // MARK: - State from the Mac

    /// Every state the Mac sends. Alerts only while the app isn't in front: in front, the
    /// Needs You list already shows it.
    func heard(_ state: RemoteState, from macID: String, macName: String) {
        lastHeard[macID] = Date()
        let before = seen[macID]
        var now: [String: String] = [:]
        for pane in state.panes { now[pane.id] = pane.activity.rawValue }
        guard now != before else { return }
        seen[macID] = now
        UserDefaults.standard.set(try? JSONEncoder().encode(seen), forKey: Self.seenKey)

        let center = UNUserNotificationCenter.current()
        // Withdraw alerts of panes that no longer need you (answered or closed).
        let settled = (before ?? [:]).keys.filter { id in state.panes.first { $0.id == id }?.activity.needsYou != true }
        if !settled.isEmpty { center.removeDeliveredNotifications(withIdentifiers: settled.map(Self.identifier)) }

        if enabled, let before, UIApplication.shared.applicationState != .active {
            let several = MacLibrary.shared.macs.count > 1
            for pane in state.panes where pane.activity.needsYou && before[pane.id] != pane.activity.rawValue {
                let content = UNMutableNotificationContent()
                content.title = NeedsYouRow.headline(pane)
                content.body = pane.topic ?? pane.folder
                if several { content.subtitle = macName }
                content.sound = .default
                content.threadIdentifier = pane.id
                content.userInfo = ["mac": macID, "pane": pane.id]
                center.add(UNNotificationRequest(identifier: Self.identifier(pane.id), content: content, trigger: nil))
            }
        }
        updateBadge()
    }

    /// The number of agents that need you, on every paired Mac.
    func updateBadge() {
        let macs = Set(MacLibrary.shared.macs.map(\.id))
        let count = enabled
            ? seen.filter { macs.contains($0.key) }.values.reduce(0) { total, panes in
                total + panes.values.filter { RemoteActivity(rawValue: $0)?.needsYou == true }.count
            }
            : 0
        UNUserNotificationCenter.current().setBadgeCount(count)
    }

    func turnedOff() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        updateBadge()
    }

    func forget(_ macID: String) {
        seen[macID] = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(seen), forKey: Self.seenKey)
        updateBadge()
    }

    private static func identifier(_ paneID: String) -> String { "pane-\(paneID)" }

    // MARK: - In the background

    /// Leaving the app: stays connected for a little while (an agent about to finish still
    /// reaches you), then lets go. Coming back before then just carries on.
    func linger(_ connection: MacConnection) {
        guard !connection.isDemo else { return connection.deactivate() }
        scheduleRefresh()
        stopLingering()
        lingering = UIApplication.shared.beginBackgroundTask(withName: "Hear from the Mac") { [weak self] in
            MainActor.assumeIsolated {
                connection.deactivate()
                self?.stopLingering()
            }
        }
        lingerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled else { return }
            connection.deactivate()
            self?.stopLingering()
        }
    }

    /// Back in front (or out of time).
    func stopLingering() {
        lingerTask?.cancel()
        lingerTask = nil
        if lingering != .invalid {
            UIApplication.shared.endBackgroundTask(lingering)
            lingering = .invalid
        }
    }

    /// Asks iOS for a background check in a while; it decides when, if at all.
    func scheduleRefresh() {
        guard enabled, !MacLibrary.shared.macs.isEmpty else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// A background check: connect, hear the state once, let go.
    func refresh() async {
        scheduleRefresh()
        guard enabled, UIApplication.shared.applicationState != .active,
              let connection = MacLibrary.shared.current, !connection.isDemo else { return }
        let start = Date()
        connection.activate()
        while Date().timeIntervalSince(start) < 20, (lastHeard[connection.id] ?? .distantPast) < start {
            try? await Task.sleep(for: .milliseconds(250))
        }
        if UIApplication.shared.applicationState != .active { connection.deactivate() }
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Tapping an alert opens its pane.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let macID = info["mac"] as? String, let paneID = info["pane"] as? String else { return }
        await MainActor.run {
            let library = MacLibrary.shared
            if library.demo == nil, library.selectedID != macID, library.macs.contains(where: { $0.id == macID }) {
                library.select(macID)
            }
            library.paneToOpen = PaneLink(macID: library.demo == nil ? macID : "demo", paneID: paneID)
        }
    }

    /// In front, the app itself shows what needs you.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }
}
