import Foundation

/// User preferences (Settings window, ⌘,). Stored in UserDefaults; a non-default profile
/// (`ARCTY_PROFILE=dev`) keeps its own suite so testing never touches everyday settings.
@MainActor
public final class ArctySettings: ObservableObject {
    public static let shared = ArctySettings()

    public enum NewTabLocation: String, CaseIterable, Identifiable, Sendable {
        case currentFolder, spaceFolder, home
        public var id: String { rawValue }
        var title: String {
            switch self {
            case .currentFolder: return String(localized: "Current pane's folder")
            case .spaceFolder: return String(localized: "Space folder")
            case .home: return String(localized: "Home folder")
            }
        }
    }

    public enum TintStrength: String, CaseIterable, Identifiable, Sendable {
        case off, subtle, normal, vivid
        public var id: String { rawValue }
        var title: String {
            switch self {
            case .off: return String(localized: "Neutral")
            case .subtle: return String(localized: "Soft")
            case .normal: return String(localized: "Tinted")
            case .vivid: return String(localized: "Vivid")
            }
        }
        /// Opacity of the space color over the window chrome (dark appearance).
        var alpha: CGFloat {
            switch self {
            case .off: return 0
            case .subtle: return 0.07
            case .normal: return 0.13
            case .vivid: return 0.21
            }
        }
    }

    public enum Padding: String, CaseIterable, Identifiable, Sendable {
        case compact, comfortable, roomy
        public var id: String { rawValue }
        var title: String {
            switch self {
            case .compact: return String(localized: "Compact")
            case .comfortable: return String(localized: "Comfortable")
            case .roomy: return String(localized: "Roomy")
            }
        }
        var xy: (Int, Int) {
            switch self {
            case .compact: return (6, 4)
            case .comfortable: return (12, 10)
            case .roomy: return (20, 16)
            }
        }
    }

    // General
    @Published public var newTabLocation: NewTabLocation { didSet { set(newTabLocation.rawValue, "newTabLocation") } }
    @Published public var confirmClosingBusyPane: Bool { didSet { set(confirmClosingBusyPane, "confirmClosingBusyPane") } }
    /// Look for a newer release on GitHub about once a day.
    @Published public var checkForUpdates: Bool { didSet { set(checkForUpdates, "checkForUpdates") } }

    // Appearance
    @Published public var spaceTint: TintStrength { didSet { set(spaceTint.rawValue, "spaceTint") } }
    @Published public var dimInactiveSplits: Bool { didSet { set(dimInactiveSplits, "dimInactiveSplits") } }
    @Published public var showPaneHeaders: Bool { didSet { set(showPaneHeaders, "showPaneHeaders") } }
    @Published public var nameTabsByTopic: Bool { didSet { set(nameTabsByTopic, "nameTabsByTopic") } }

    // Agents
    /// Agents left out of the launcher (sidebar "New Tab" and Omnibar), by raw value.
    @Published public var hiddenAgents: Set<String> { didSet { set(Array(hiddenAgents).sorted(), "hiddenAgents") } }

    // Notifications
    @Published public var notifyWhenWaiting: Bool { didSet { set(notifyWhenWaiting, "notifyWhenWaiting") } }
    @Published public var notifyWhenFinished: Bool { didSet { set(notifyWhenFinished, "notifyWhenFinished") } }
    /// A turn shorter than this doesn't count as "finished" (slash commands, quick answers).
    @Published public var finishedMinimumSeconds: Int { didSet { set(finishedMinimumSeconds, "finishedMinimumSeconds") } }
    @Published public var notificationSound: Bool { didSet { set(notificationSound, "notificationSound") } }
    @Published public var dockBadge: Bool { didSet { set(dockBadge, "dockBadge") } }

    // Terminal
    @Published public var terminalPadding: Padding { didSet { set(terminalPadding.rawValue, "terminalPadding") } }
    /// A Ghostty theme name; a `theme =` line in the user's Ghostty config wins over it.
    @Published public var terminalTheme: String { didSet { set(terminalTheme, "terminalTheme") } }
    public static let defaultTerminalTheme = "Dogxi Misty"

    // iPhone
    /// Arcty Remote may connect (paired phones only). Off by default.
    @Published public var remoteEnabled: Bool { didSet { set(remoteEnabled, "remoteEnabled") } }
    /// Away from the Mac's network, phones connect through a relay (end-to-end encrypted).
    @Published public var remoteRelayEnabled: Bool { didSet { set(remoteRelayEnabled, "remoteRelayEnabled") } }
    /// The user's own relay (Settings › iPhone › Set Up on Cloudflare). Empty: same network only.
    @Published public var remoteRelayURL: String { didSet { set(remoteRelayURL, "remoteRelayURL") } }

    // Advanced
    /// Background tabs release their GPU surface after this many minutes (0 = never).
    @Published public var sleepBackgroundTabsMinutes: Int { didSet { set(sleepBackgroundTabsMinutes, "sleepBackgroundTabsMinutes") } }
    /// Closed tabs keep their sessions alive this long for ⇧⌘T.
    @Published public var keepClosedTabsMinutes: Int { didSet { set(keepClosedTabsMinutes, "keepClosedTabsMinutes") } }

    /// This profile's UserDefaults (also holds non-setting state such as the last update check).
    let defaults: UserDefaults

    private init() {
        let d = AppProfile.name.flatMap { UserDefaults(suiteName: "dev.arcty.terminal.\($0)") } ?? .standard
        defaults = d
        func bool(_ k: String, _ fallback: Bool) -> Bool { d.object(forKey: "settings." + k) as? Bool ?? fallback }
        func int(_ k: String, _ fallback: Int) -> Int { d.object(forKey: "settings." + k) as? Int ?? fallback }
        func str(_ k: String) -> String? { d.string(forKey: "settings." + k) }

        newTabLocation = str("newTabLocation").flatMap(NewTabLocation.init) ?? .currentFolder
        confirmClosingBusyPane = bool("confirmClosingBusyPane", true)
        checkForUpdates = bool("checkForUpdates", true)
        spaceTint = str("spaceTint").flatMap(TintStrength.init) ?? .subtle
        dimInactiveSplits = bool("dimInactiveSplits", true)
        showPaneHeaders = bool("showPaneHeaders", true)
        nameTabsByTopic = bool("nameTabsByTopic", true)
        hiddenAgents = Set(d.stringArray(forKey: "settings.hiddenAgents") ?? [])
        notifyWhenWaiting = bool("notifyWhenWaiting", true)
        notifyWhenFinished = bool("notifyWhenFinished", true)
        finishedMinimumSeconds = int("finishedMinimumSeconds", 3)
        notificationSound = bool("notificationSound", true)
        dockBadge = bool("dockBadge", true)
        terminalPadding = str("terminalPadding").flatMap(Padding.init) ?? .comfortable
        terminalTheme = str("terminalTheme") ?? Self.defaultTerminalTheme
        sleepBackgroundTabsMinutes = int("sleepBackgroundTabsMinutes", 5)
        keepClosedTabsMinutes = int("keepClosedTabsMinutes", 30)
        remoteEnabled = bool("remoteEnabled", false)
        remoteRelayEnabled = bool("remoteRelayEnabled", true)
        remoteRelayURL = str("remoteRelayURL") ?? ""
    }

    private func set(_ value: Any, _ key: String) {
        defaults.set(value, forKey: "settings." + key)
    }

    public func resetToDefaults() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("settings.") {
            defaults.removeObject(forKey: key)
        }
        let fresh = ArctySettings(defaults: defaults)
        newTabLocation = fresh.newTabLocation
        confirmClosingBusyPane = fresh.confirmClosingBusyPane
        checkForUpdates = fresh.checkForUpdates
        spaceTint = fresh.spaceTint
        dimInactiveSplits = fresh.dimInactiveSplits
        showPaneHeaders = fresh.showPaneHeaders
        nameTabsByTopic = fresh.nameTabsByTopic
        hiddenAgents = fresh.hiddenAgents
        notifyWhenWaiting = fresh.notifyWhenWaiting
        notifyWhenFinished = fresh.notifyWhenFinished
        finishedMinimumSeconds = fresh.finishedMinimumSeconds
        notificationSound = fresh.notificationSound
        dockBadge = fresh.dockBadge
        terminalPadding = fresh.terminalPadding
        terminalTheme = fresh.terminalTheme
        sleepBackgroundTabsMinutes = fresh.sleepBackgroundTabsMinutes
        keepClosedTabsMinutes = fresh.keepClosedTabsMinutes
        remoteEnabled = fresh.remoteEnabled
        remoteRelayEnabled = fresh.remoteRelayEnabled
        remoteRelayURL = fresh.remoteRelayURL
    }

    /// Dev profile only: `ARCTY_DEBUG_SETTINGS="spaceTint=vivid,terminalPadding=roomy,dimInactiveSplits=false"`
    /// sets values through the same path as the Settings window, to test live application.
    func applyDebugOverrides(_ spec: String) {
        for pair in spec.split(separator: ",") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let (k, v) = (kv[0], kv[1])
            switch k {
            case "newTabLocation": if let x = NewTabLocation(rawValue: v) { newTabLocation = x }
            case "spaceTint": if let x = TintStrength(rawValue: v) { spaceTint = x }
            case "terminalPadding": if let x = Padding(rawValue: v) { terminalPadding = x }
            case "terminalTheme": terminalTheme = v
            case "dimInactiveSplits": dimInactiveSplits = v == "true"
            case "showPaneHeaders": showPaneHeaders = v == "true"
            case "nameTabsByTopic": nameTabsByTopic = v == "true"
            case "dockBadge": dockBadge = v == "true"
            case "remoteEnabled": remoteEnabled = v == "true"
            case "remoteRelayEnabled": remoteRelayEnabled = v == "true"
            case "remoteRelayURL": remoteRelayURL = v
            case "hiddenAgents": hiddenAgents = Set(v.split(separator: "+").map(String.init))
            default: break
            }
        }
    }

    /// Defaults-only instance used by `resetToDefaults`.
    private init(defaults: UserDefaults) {
        self.defaults = defaults
        newTabLocation = .currentFolder
        confirmClosingBusyPane = true
        checkForUpdates = true
        spaceTint = .subtle
        dimInactiveSplits = true
        showPaneHeaders = true
        nameTabsByTopic = true
        hiddenAgents = []
        notifyWhenWaiting = true
        notifyWhenFinished = true
        finishedMinimumSeconds = 3
        notificationSound = true
        dockBadge = true
        terminalPadding = .comfortable
        terminalTheme = Self.defaultTerminalTheme
        sleepBackgroundTabsMinutes = 5
        keepClosedTabsMinutes = 30
        remoteEnabled = false
        remoteRelayEnabled = true
        remoteRelayURL = ""
    }
}
