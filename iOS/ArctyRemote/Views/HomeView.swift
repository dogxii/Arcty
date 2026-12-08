import ArctyRemoteKit
import SwiftUI

/// Every agent on the Mac: the ones that need you first, then each space like Arcty's sidebar.
struct HomeView: View {
    @ObservedObject var connection: MacConnection
    @EnvironmentObject private var library: MacLibrary
    @State private var path: [String] = []
    @State private var showSettings = false
    @State private var settingsMacID: String?
    @State private var showNewTab = false
    @State private var closing: RemotePane?

    private var panes: [RemotePane] { connection.state?.panes ?? [] }
    private var needsYou: [RemotePane] { panes.filter { $0.activity.needsYou } }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if connection.status != .connected {
                    Section {
                        ConnectionBanner(connection: connection, openConnectionSettings: connection.isDemo ? nil : {
                            settingsMacID = connection.mac.id
                            showSettings = true
                        })
                    }
                }
                if !needsYou.isEmpty {
                    Section {
                        ForEach(needsYou) { pane in
                            NavigationLink(value: pane.id) { NeedsYouRow(pane: pane) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) { closeButton(pane) }
                        }
                    } header: {
                        Label("Needs you", systemImage: "bell.badge.fill")
                            .foregroundStyle(Theme.waiting)
                            .font(.footnote.weight(.semibold))
                    }
                }
                ForEach(connection.state?.spaces ?? []) { space in
                    let rows = panes.filter { $0.spaceID == space.id && !$0.activity.needsYou }
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows) { pane in
                                NavigationLink(value: pane.id) { PaneRow(pane: pane) }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) { closeButton(pane) }
                            }
                        } header: {
                            HStack(spacing: 6) {
                                Circle().fill(Color(hex: space.colorHex)).frame(width: 7, height: 7)
                                Text(space.name)
                            }
                            .font(.footnote.weight(.semibold))
                        }
                    }
                }
                if connection.status == .connected, connection.state != nil, panes.isEmpty {
                    ContentUnavailableView("No Tabs Open", systemImage: "rectangle.dashed",
                                           description: Text(canOpenTabs ? "Tap + to start an agent on your Mac." : "Open a tab in Arcty on your Mac and it shows up here."))
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .animation(.snappy, value: panes)
            .navigationTitle(connection.macName)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
                if canOpenTabs {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showNewTab = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("New Tab")
                    }
                }
            }
            .sheet(isPresented: $showNewTab) {
                NewTabSheet(connection: connection)
                    .presentationDetents([.medium, .large])
            }
            .confirmationDialog(closing.map { String(localized: "Close “\($0.topic ?? $0.name)”?") } ?? "",
                                isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                                titleVisibility: .visible, presenting: closing) { pane in
                Button("Close Tab", role: .destructive) { connection.closeTab(pane.tabID) }
            } message: { pane in
                let others = panes.filter { $0.tabID == pane.tabID }.count - 1
                Text(others > 0
                     ? String(localized: "Its tab on your Mac closes, with \(others) more panes in it. Running processes keep going for a while, and ⇧⌘T on the Mac brings the tab back.")
                     : String(localized: "Its tab on your Mac closes. Running processes keep going for a while, and ⇧⌘T on the Mac brings the tab back."))
            }
            .onChange(of: connection.openedPane) { _, paneID in
                guard let paneID else { return }
                connection.openedPane = nil
                showNewTab = false
                path = [paneID]
            }
            .refreshable { await connection.reconnectNow() }
            .navigationDestination(for: String.self) { paneID in
                PaneView(connection: connection, paneID: paneID)
            }
            .sheet(isPresented: $showSettings, onDismiss: { settingsMacID = nil }) {
                SettingsView(initialMacID: settingsMacID)
            }
            .overlay(alignment: .top) { NoticeToast(connection: connection) }
            .onReceive(library.$paneToOpen) { link in
                guard let link, link.macID == connection.id else { return }
                library.paneToOpen = nil
                path = [link.paneID]
            }
            .onOpenURL { url in
                // A notification or Shortcut can open a pane: arcty://pane/<id>
                if url.host == "pane", let id = url.pathComponents.dropFirst().first { path = [id] }
            }
        }
        .task {
            connection.activate()
            #if DEBUG
            if ProcessInfo.processInfo.environment["ARCTY_DEBUG_SHOW_SETTINGS"] != nil {
                try? await Task.sleep(for: .seconds(1))
                showSettings = true
            }
            if ProcessInfo.processInfo.environment["ARCTY_DEBUG_SHOW_CONNECTION_SETTINGS"] != nil {
                try? await Task.sleep(for: .seconds(1))
                settingsMacID = library.macs.first?.id
                showSettings = true
            }
            if ProcessInfo.processInfo.environment["ARCTY_DEBUG_NEW_TAB"] != nil {
                try? await Task.sleep(for: .seconds(2))
                showNewTab = true
            }
            if let id = ProcessInfo.processInfo.environment["ARCTY_OPEN_PANE"] {
                try? await Task.sleep(for: .seconds(1))
                path = [id]
            }
            #endif
        }
        // VoiceOver hears what sighted users see change: the link, and agents that need you.
        .onChange(of: connection.status) { old, new in
            if new == .connected, old != .connected {
                AccessibilityNotification.Announcement(String(localized: "Connected to \(connection.macName)")).post()
                if !connection.isDemo { Task { await Notifier.shared.askIfNeeded() } }
            } else if old == .connected, new != .connected {
                AccessibilityNotification.Announcement(String(localized: "Disconnected from \(connection.macName)")).post()
            }
        }
        .onChange(of: needsYou.map(\.id)) { old, new in
            for pane in needsYou where !old.contains(pane.id) {
                AccessibilityNotification.Announcement(NeedsYouRow.headline(pane)).post()
            }
        }
    }
}

private extension HomeView {
    var canOpenTabs: Bool {
        connection.status == .connected && connection.features.contains(RemoteFeature.tabs)
    }

    @ViewBuilder
    func closeButton(_ pane: RemotePane) -> some View {
        if canOpenTabs {
            Button("Close", systemImage: "xmark") { closing = pane }
                .tint(.red)
        }
    }
}

/// Starts an agent (or a shell) in a new tab on the Mac, in the space picked here.
struct NewTabSheet: View {
    @ObservedObject var connection: MacConnection
    @Environment(\.dismiss) private var dismiss
    @State private var spaceID: String?
    @State private var starting: String?

    private var spaces: [RemoteSpace] { connection.state?.spaces ?? [] }
    private var agents: [String] { connection.state?.agents ?? [] }

    var body: some View {
        NavigationStack {
            List {
                if spaces.count > 1 {
                    Section("Space") {
                        Picker("Space", selection: $spaceID) {
                            ForEach(spaces) { space in
                                Label {
                                    Text(space.name)
                                } icon: {
                                    Circle().fill(Color(hex: space.colorHex)).frame(width: 9, height: 9)
                                }
                                .tag(Optional(space.id))
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
                Section {
                    ForEach(agents + [""], id: \.self) { agent in
                        Button { start(agent) } label: {
                            HStack(spacing: 12) {
                                AgentAvatar(agent: agent, activity: .idle, size: 30)
                                Text(agent.isEmpty ? String(localized: "Terminal") : AgentInfo.name(agent))
                                Spacer()
                                if starting == agent { ProgressView() }
                            }
                        }
                        .tint(.primary)
                        .disabled(starting != nil)
                    }
                } header: {
                    Text("Start")
                } footer: {
                    Text("Opens a new tab in Arcty on your Mac, in the folder new tabs use there.")
                }
            }
            .navigationTitle("New Tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .overlay(alignment: .top) { NoticeToast(connection: connection) }
        .onAppear { if spaceID == nil { spaceID = spaces.first?.id } }
        // The Mac said no ("That agent isn't installed"): let the user pick again.
        .onChange(of: connection.notice) { _, notice in if notice != nil { starting = nil } }
    }

    private func start(_ agent: String) {
        guard connection.newTab(in: spaceID, agent: agent) else { return }
        starting = agent
    }
}

struct PaneRow: View {
    let pane: RemotePane
    @ScaledMetric(relativeTo: .body) private var avatar: CGFloat = 38

    var body: some View {
        HStack(spacing: 12) {
            AgentAvatar(agent: pane.agent, activity: pane.activity, size: min(avatar, 64))
                .padding(4)
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.topic ?? pane.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if pane.activity == .working || pane.activity == .busy {
                Text(pane.command ?? pane.activity.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(pane.activity.tint)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Topic, agent and state first, then where it runs.
    private var spoken: String {
        var parts = [pane.topic ?? pane.name]
        if pane.topic != nil || !pane.agent.isEmpty { parts.append(pane.agent.isEmpty ? pane.name : AgentInfo.name(pane.agent)) }
        if pane.activity != .idle { parts.append(pane.activity == .busy ? (pane.command ?? String(localized: "Running")) : pane.activity.label) }
        parts.append(pane.folder)
        if let branch = pane.branch { parts.append(String(localized: "branch \(branch)")) }
        return parts.joined(separator: ", ")
    }

    private var subtitle: String {
        var parts: [String] = []
        if pane.topic != nil { parts.append(pane.name) }
        parts.append(pane.folder)
        if let branch = pane.branch { parts.append(branch) }
        return parts.joined(separator: " · ")
    }
}

struct NeedsYouRow: View {
    let pane: RemotePane
    @ScaledMetric(relativeTo: .body) private var avatar: CGFloat = 44

    static func headline(_ pane: RemotePane) -> String {
        pane.activity == .waiting ? String(localized: "\(pane.name) needs you") : String(localized: "\(pane.name) is done")
    }

    var body: some View {
        HStack(spacing: 12) {
            AgentAvatar(agent: pane.agent, activity: pane.activity, size: min(avatar, 72))
                .padding(4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.headline(pane))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(pane.activity.tint)
                Text(pane.topic ?? pane.folder)
                    .font(.body)
                    .lineLimit(2)
                Text([pane.folder, pane.branch].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct ConnectionBanner: View {
    @ObservedObject var connection: MacConnection
    @EnvironmentObject private var library: MacLibrary
    var openConnectionSettings: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if connection.status == .connecting {
                    ProgressView()
                } else {
                    Image(systemName: connection.status == .unpaired ? "lock.slash" : "wifi.exclamationmark")
                        .foregroundStyle(Theme.waiting)
                }
                Text(title).font(.subheadline.weight(.semibold))
            }
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if connection.status == .unpaired {
                Button("Forget This Mac", role: .destructive) { library.forget(connection.mac.id) }
                    .font(.footnote.weight(.semibold))
            } else if case .unreachable = connection.status, let openConnectionSettings {
                Button("Connection Settings…", action: openConnectionSettings)
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        switch connection.status {
        case .connecting: return String(localized: "Connecting to \(connection.macName)…")
        case .unpaired: return String(localized: "\(connection.macName) removed this iPhone")
        case .unreachable(let why): return why
        default: return String(localized: "Not connected")
        }
    }

    private var detail: String {
        switch connection.status {
        case .unpaired: return String(localized: "Pair again from Arcty › Settings › iPhone on your Mac.")
        case .connecting: return String(localized: "Make sure Arcty is open on your Mac.")
        default:
            if connection.mac.usesWorkersDevRelay {
                return String(localized: "Open Arcty on your Mac and check Settings › iPhone. Away from home, workers.dev may be blocked on this network — try a custom relay domain, a proxy, or Tailscale.")
            }
            if connection.mac.effectiveRelay != nil {
                return String(localized: "Open Arcty on your Mac and check that Settings › iPhone is on and its relay address matches. Pull down to try again.")
            }
            return String(localized: "Open Arcty on your Mac, check that Settings › iPhone is on, and put this iPhone on the same Wi-Fi as your Mac. Pull down to try again.")
        }
    }
}
