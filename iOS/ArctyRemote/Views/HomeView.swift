import ArctyRemoteKit
import SwiftUI

/// Every agent on the Mac: the ones that need you first, then each space like Arcty's sidebar.
struct HomeView: View {
    @ObservedObject var connection: MacConnection
    @EnvironmentObject private var library: MacLibrary
    @State private var path: [String] = []
    @State private var showSettings = false

    private var panes: [RemotePane] { connection.state?.panes ?? [] }
    private var needsYou: [RemotePane] { panes.filter { $0.activity.needsYou } }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if connection.status != .connected {
                    Section { ConnectionBanner(connection: connection) }
                }
                if !needsYou.isEmpty {
                    Section {
                        ForEach(needsYou) { pane in
                            NavigationLink(value: pane.id) { NeedsYouRow(pane: pane) }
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
                                           description: Text("Open a tab in Arcty on your Mac and it shows up here."))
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
            }
            .refreshable { await connection.reconnectNow() }
            .navigationDestination(for: String.self) { paneID in
                PaneView(connection: connection, paneID: paneID)
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .overlay(alignment: .top) { NoticeToast(connection: connection) }
            .onOpenURL { url in
                // A notification or Shortcut can open a pane: arcty://pane/<id>
                if url.host == "pane", let id = url.pathComponents.dropFirst().first { path = [id] }
            }
        }
        .task {
            connection.activate()
            #if DEBUG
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
            if connection.mac.relay != nil {
                return String(localized: "Open Arcty on your Mac and check that Settings › iPhone is on. Pull down to try again.")
            }
            return String(localized: "Open Arcty on your Mac, check that Settings › iPhone is on, and put this iPhone on the same Wi-Fi as your Mac. Pull down to try again.")
        }
    }
}
