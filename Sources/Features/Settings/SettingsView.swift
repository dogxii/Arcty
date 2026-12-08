import AppKit
import Combine
import SwiftUI

/// Settings window (⌘,). One window, reused; follows Arcty's light/dark theme.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private let model = SettingsNavigation()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.title = String(localized: "Settings")
        // Centered the first time; afterwards the autosaved position wins.
        window.center()
        window.setFrameAutosaveName("ArctySettings")
        super.init(window: window)
        window.contentViewController = NSHostingController(rootView: SettingsView(nav: model))
        window.delegate = self
        // Follow light/dark changes while the window is open.
        themeSubscription = ThemeEngine.shared.$palette
            .map(\.isDark)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak window] isDark in
                window?.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            }
    }

    private var themeSubscription: AnyCancellable?

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ section: SettingsSection? = nil) {
        if let section { model.section = section }
        // Rescan on open: the user may have just installed an agent.
        AgentLauncher.shared.refresh()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, agents, notifications, iphone, terminal, advanced, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .appearance: return String(localized: "Appearance")
        case .agents: return String(localized: "Agents")
        case .notifications: return String(localized: "Notifications")
        case .iphone: return String(localized: "iPhone")
        case .terminal: return String(localized: "Terminal")
        case .advanced: return String(localized: "Advanced")
        case .about: return String(localized: "About Arcty")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintpalette.fill"
        case .agents: return "sparkles"
        case .notifications: return "bell.badge.fill"
        case .iphone: return "iphone"
        case .terminal: return "terminal.fill"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle.fill"
        }
    }

    var tile: Color {
        switch self {
        case .general: return Color(nsColor: .systemGray)
        case .appearance: return Color(nsColor: .systemPurple)
        case .agents: return Color(red: 0.85, green: 0.47, blue: 0.34) // Claude orange
        case .notifications: return Color(nsColor: .systemRed)
        case .iphone: return Color(nsColor: .systemGreen)
        case .terminal: return Color(white: 0.18)
        case .advanced: return Color(nsColor: .systemBlue)
        case .about: return Color(nsColor: .systemTeal)
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var section: SettingsSection = .general
}

struct SettingsView: View {
    @ObservedObject var nav: SettingsNavigation
    @ObservedObject private var settings = ArctySettings.shared

    var body: some View {
        NavigationSplitView {
            // A plain stack, not a List: eight rows never need to scroll, and a List's top margin
            // got scrolled away and back as the selection changed, so the column jumped.
            VStack(spacing: DS.Space.xxs) {
                ForEach(SettingsSection.allCases) { section in
                    SectionRow(section: section, selected: nav.section == section) { nav.section = section }
                }
                Spacer()
            }
            .padding(.horizontal, DS.Space.md)
            // There is no toolbar, so without this the first row hugs the traffic lights.
            .padding(.top, DS.Space.md)
            .navigationSplitViewColumnWidth(196)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .navigationTitle(nav.section.title)
                .frame(minWidth: 480, minHeight: 420)
        }
        .frame(width: 720, height: 520)
    }

    @ViewBuilder
    private var detail: some View {
        switch nav.section {
        case .general: GeneralPane(settings: settings)
        case .appearance: AppearancePane(settings: settings)
        case .agents: AgentsPane(settings: settings)
        case .notifications: NotificationsPane(settings: settings)
        case .iphone: IPhoneSettingsPane(settings: settings)
        case .terminal: TerminalPane(settings: settings)
        case .advanced: AdvancedPane(settings: settings)
        case .about: AboutPane()
        }
    }
}

/// A sidebar row, drawn like a native one: accent fill when selected in the key window, gray otherwise.
private struct SectionRow: View {
    let section: SettingsSection
    let selected: Bool
    let select: () -> Void
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        Button(action: select) {
            HStack(spacing: DS.Space.sm) {
                SectionTile(section: section)
                Text(section.title)
                Spacer(minLength: 0)
            }
            // 32 pt rows, like the main window's sidebar.
            .frame(height: 32)
            .padding(.horizontal, DS.Space.sm)
            .foregroundStyle(selected && activeState == .key ? Color.white : Color.primary)
            .background(selection, in: RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selection: Color {
        guard selected else { return .clear }
        return activeState == .key ? Color.accentColor : Color.primary.opacity(0.1)
    }
}

private struct SectionTile: View {
    let section: SettingsSection

    var body: some View {
        RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
            .fill(section.tile.gradient)
            .frame(width: 20, height: 20)
            .overlay(
                Image(systemName: section.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}

// MARK: - Panes

private struct GeneralPane: View {
    @ObservedObject var settings: ArctySettings

    var body: some View {
        Form {
            Section {
                Picker("New tabs open in", selection: $settings.newTabLocation) {
                    ForEach(ArctySettings.NewTabLocation.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Footnote("Applies to ⌘T and to new agent tabs. Spaces without a folder fall back to your home folder.")
            }
            Section {
                Toggle("Ask before closing a pane with a running process", isOn: $settings.confirmClosingBusyPane)
            } footer: {
                Footnote("Closing a whole tab never asks: ⇧⌘T brings it back with its processes still running.")
            }
            UpdatesSection(settings: settings)
        }
        .formStyle(.grouped)
    }
}

private struct UpdatesSection: View {
    @ObservedObject var settings: ArctySettings
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $settings.checkForUpdates)
            switch updates.status {
            case .available(let release):
                LabeledContent {
                    HStack(spacing: DS.Space.md) {
                        if updates.canInstallInPlace, release.dmgURL != nil {
                            Button("Release Notes…") { NSWorkspace.shared.open(release.page) }
                            Button("Update Now") { updates.install(release) }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        } else {
                            Button("Download…") { NSWorkspace.shared.open(release.page) }
                        }
                    }
                } label: {
                    Text("Arcty \(release.version.description) is available")
                    if let current = updates.current { Text("You have \(current.description).") }
                }
            case .downloading(let release, let progress):
                LabeledContent {
                    HStack(spacing: DS.Space.md) {
                        if let progress {
                            ProgressView(value: progress)
                                .frame(width: 90)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Button("Cancel") { updates.cancelInstall() }
                    }
                } label: {
                    Text("Downloading Arcty \(release.version.description)…")
                    if let progress {
                        Text("\(Int(progress * 100))%")
                            .monospacedDigit()
                    }
                }
            case .installing(let release):
                LabeledContent {
                    ProgressView().controlSize(.small)
                } label: {
                    Text("Installing Arcty \(release.version.description)…")
                    Text("Arcty will reopen automatically with your sessions intact.")
                }
            case .installFailed(let release, let reason):
                LabeledContent {
                    HStack(spacing: DS.Space.md) {
                        Button("Download…") { NSWorkspace.shared.open(release.page) }
                        Button("Retry") { updates.install(release) }
                    }
                } label: {
                    Text("Update failed")
                    Text(reason)
                }
            default:
                LabeledContent {
                    Button("Check Now") { updates.check(userInitiated: true) }
                        .disabled(updates.current == nil || updates.status == .checking)
                } label: {
                    Text(statusTitle)
                    if let detail = statusDetail { Text(detail) }
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Footnote("Checks GitHub Releases once a day. Installing an update restarts Arcty while keeping your tabs and running sessions.")
        }
    }

    private var statusTitle: String {
        guard let current = updates.current else { return String(localized: "Development build") }
        switch updates.status {
        case .checking: return String(localized: "Checking…")
        case .failed: return String(localized: "Couldn't reach GitHub")
        case .upToDate: return String(localized: "Arcty \(current.description) is up to date")
        default: return "Arcty \(current)"
        }
    }

    private var statusDetail: String? {
        guard updates.current != nil else { return String(localized: "Builds from source don't check for updates.") }
        if updates.status == .failed { return String(localized: "Check your connection and try again.") }
        guard let checked = updates.lastChecked else { return nil }
        return String(localized: "Last checked \(checked.formatted(.relative(presentation: .named)))")
    }
}

private struct AppearancePane: View {
    @ObservedObject var settings: ArctySettings

    var body: some View {
        Form {
            Section {
                Picker("Window background", selection: $settings.spaceTint) {
                    ForEach(ArctySettings.TintStrength.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Footnote("Tints the window around the terminal in the active space's color, so you can tell spaces apart at a glance. Right-click a space to change its color.")
            }
            Section("Splits") {
                Toggle("Dim unfocused splits", isOn: $settings.dimInactiveSplits)
                Toggle("Show a title bar on each split", isOn: $settings.showPaneHeaders)
            }
            Section {
                Toggle("Name agent tabs after their task", isOn: $settings.nameTabsByTopic)
            } footer: {
                Footnote("A tab running Claude Code shows “Fix login bug” instead of the folder name. Tabs you renamed keep your name.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AgentsPane: View {
    @ObservedObject var settings: ArctySettings
    @ObservedObject private var launcher = AgentLauncher.shared
    @ObservedObject private var theme = ThemeEngine.shared
    /// Read from the agents' own instruction files, which are the source of truth.
    @State private var replyLanguage: String? = AgentReplyLanguage.current()?.id
    @State private var replyLanguageError: String?

    var body: some View {
        Form {
            Section {
                ForEach(AgentCLI.launchable, id: \.self) { agent in
                    AgentRow(agent: agent, installed: launcher.installed.contains(agent), shown: binding(for: agent))
                }
            } header: {
                HStack {
                    Text("Show in the New Tab launcher")
                    Spacer()
                    if launcher.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Rescan") { launcher.refresh() }
                            .buttonStyle(.link)
                            .font(DS.ui(DS.Text.caption))
                    }
                }
            } footer: {
                Footnote("Arcty finds agents on your shell's PATH and tracks them however you start them: from the launcher or by typing the command.")
            }
            Section {
                Picker("Agents reply in", selection: $replyLanguage) {
                    Text("Their default").tag(String?.none)
                    ForEach(AgentReplyLanguage.languages) { Text($0.name).tag(Optional($0.id)) }
                }
                .onChange(of: replyLanguage) { _, id in
                    do {
                        try AgentReplyLanguage.apply(AgentReplyLanguage.languages.first { $0.id == id })
                    } catch {
                        replyLanguageError = error.localizedDescription
                        replyLanguage = AgentReplyLanguage.current()?.id
                    }
                }
            } footer: {
                let files = AgentReplyLanguage.installedTargets().map { "~/" + $0.target.path }
                Footnote(files.isEmpty
                    ? "Applies to Claude Code, Codex, Gemini and opencode once they're set up on this Mac."
                    : "Adds one marked block to each agent's own instructions (\(files.joined(separator: ", "))), so it holds however you start them. Code, commands and errors stay as they are. New sessions pick it up.")
            }
            .alert("Couldn't Change the Reply Language", isPresented: Binding(get: { replyLanguageError != nil }, set: { if !$0 { replyLanguageError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(replyLanguageError ?? "")
            }
            Section {
                LabeledContent {
                    Button("Open Folder") { openIconsFolder() }
                } label: {
                    Text("Custom agent icons")
                    Text("Drop claude.png (or .svg, .pdf) in this folder and restart Arcty.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func binding(for agent: AgentCLI) -> Binding<Bool> {
        Binding(
            get: { !settings.hiddenAgents.contains(agent.rawValue) },
            set: { show in
                if show { settings.hiddenAgents.remove(agent.rawValue) } else { settings.hiddenAgents.insert(agent.rawValue) }
            }
        )
    }

    private func openIconsFolder() {
        let dir = AgentMark.customIconsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

private struct AgentRow: View {
    let agent: AgentCLI
    let installed: Bool
    @Binding var shown: Bool

    var body: some View {
        HStack(spacing: DS.Space.md) {
            AgentGlyph(agent: agent, size: 26)
                .saturation(installed ? 1 : 0)
                .opacity(installed ? 1 : 0.55)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(agent.displayName)
                Text(installed ? (agent.executable ?? "") : String(localized: "Not installed"))
                    .font(.system(size: DS.Text.caption, design: installed ? .monospaced : .default))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if installed {
                Toggle("", isOn: $shown)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, DS.Space.xxs)
    }
}

private struct NotificationsPane: View {
    @ObservedObject var settings: ArctySettings

    var body: some View {
        Form {
            Section {
                Toggle("When an agent needs you", isOn: $settings.notifyWhenWaiting)
                Toggle("When an agent is done", isOn: $settings.notifyWhenFinished)
                LabeledContent("Only after turns longer than") {
                    HStack(spacing: DS.Space.sm) {
                        Text("\(settings.finishedMinimumSeconds) s").monospacedDigit()
                        Stepper("", value: $settings.finishedMinimumSeconds, in: 1...120).labelsHidden()
                    }
                }
                .disabled(!settings.notifyWhenFinished)
            } header: {
                Text("Banners")
            } footer: {
                Footnote("Only for panes you can't see. The sidebar and title bar still mark them either way.")
            }
            Section {
                Toggle("Play a sound", isOn: $settings.notificationSound)
                Toggle("Show a count on the Dock icon", isOn: $settings.dockBadge)
            }
            Section {
                LabeledContent("Banner style, Focus, Lock Screen") {
                    Button("System Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct TerminalPane: View {
    @ObservedObject var settings: ArctySettings
    @State private var themes: [String] = []
    @State private var configTheme: String?

    var body: some View {
        Form {
            Section {
                Picker("Theme", selection: $settings.terminalTheme) {
                    ForEach(themes, id: \.self) { name in
                        Text(name == ArctySettings.defaultTerminalTheme ? String(localized: "\(name) (Default)") : name).tag(name)
                    }
                }
                .disabled(configTheme != nil)
            } footer: {
                if let configTheme {
                    Footnote("Your Ghostty config sets theme = \(configTheme), which wins over this.")
                }
            }
            Section {
                Picker("Padding", selection: $settings.terminalPadding) {
                    ForEach(ArctySettings.Padding.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Footnote("Space between the text and the edge of each pane. A window-padding line in your Ghostty config wins over this.")
            }
            Section {
                LabeledContent {
                    HStack(spacing: DS.Space.md) {
                        Button("Reload") {
                            GhosttyRuntime.shared.reloadConfig()
                            configTheme = GhosttyRuntime.userConfigTheme()
                        }
                        Button("Open Config…") { GhosttyRuntime.shared.openConfigFile() }
                    }
                } label: {
                    Text("Ghostty config")
                    Text("Fonts, colors, cursor and key bindings come from your Ghostty config, shared with Ghostty.app. Anything set there wins over the settings above.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if themes.isEmpty { themes = GhosttyRuntime.availableThemes() }
            configTheme = GhosttyRuntime.userConfigTheme()
        }
    }
}

private struct AdvancedPane: View {
    @ObservedObject var settings: ArctySettings
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                Picker("Put background tabs to sleep after", selection: $settings.sleepBackgroundTabsMinutes) {
                    Text("1 minute").tag(1)
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("1 hour").tag(60)
                    Divider()
                    Text("Never").tag(0)
                }
            } footer: {
                Footnote("A sleeping tab frees its GPU memory; its shell and agent keep running and it wakes instantly.")
            }
            Section {
                Picker("Keep closed tabs restorable for", selection: $settings.keepClosedTabsMinutes) {
                    Text("5 minutes").tag(5)
                    Text("30 minutes").tag(30)
                    Text("2 hours").tag(120)
                    Text("1 day").tag(1440)
                }
            } footer: {
                Footnote("⇧⌘T reopens a closed tab with its processes still alive until then.")
            }
            Section {
                LabeledContent("Restore every setting to its default") {
                    Button("Reset…") { confirmReset = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset All Settings", role: .destructive) { settings.resetToDefaults() }
        } message: {
            Text("Your spaces, tabs and Ghostty config are not affected.")
        }
    }
}

private struct AboutPane: View {
    @ObservedObject private var updates = UpdateChecker.shared

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = updates.current?.description ?? info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { String(localized: "Version \(short) (\($0))") } ?? String(localized: "Version \(short)")
    }

    var body: some View {
        VStack(spacing: DS.Space.lg) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            VStack(spacing: DS.Space.xs) {
                // App name under the icon: a one-off display size, deliberately off the UI ramp.
                Text("Arcty").font(.system(size: 22, weight: .semibold))
                Text(version).font(DS.ui(DS.Text.small)).foregroundStyle(.secondary).textSelection(.enabled)
                if case .available(let release) = updates.status {
                    Link("Arcty \(release.version.description) is available", destination: release.page)
                        .font(DS.ui(DS.Text.small))
                }
            }
            Text("A terminal for living with coding agents.")
                .font(DS.ui(DS.Text.body))
                .foregroundStyle(.secondary)
            HStack(spacing: DS.Space.sm) {
                ForEach([AgentCLI.claude, .codex, .gemini, .opencode, .agy], id: \.self) { AgentGlyph(agent: $0, size: 22) }
            }
            .padding(.top, DS.Space.xxs)
            HStack(spacing: DS.Space.xl) {
                Link("GitHub", destination: URL(string: "https://github.com/dogxii/Arcty")!)
                Link("Report an Issue", destination: URL(string: "https://github.com/dogxii/Arcty/issues")!)
            }
            .font(DS.ui(DS.Text.small))
            Spacer()
            Text("Built on libghostty and zmx. Agent logos from lobe-icons (MIT); trademarks belong to their owners.")
                .font(DS.ui(DS.Text.caption))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DS.Space.xxl)
                .padding(.bottom, DS.Space.xl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Footnote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(DS.ui(DS.Text.caption))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
