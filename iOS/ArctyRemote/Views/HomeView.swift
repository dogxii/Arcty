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
                if connection.status == .connected, panes.isEmpty {
                    ContentUnavailableView("No tabs open", systemImage: "rectangle.dashed",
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
            .refreshable {
                connection.deactivate()
                connection.activate()
                try? await Task.sleep(for: .milliseconds(600))
            }
            .navigationDestination(for: String.self) { paneID in
                PaneView(connection: connection, paneID: paneID)
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .onOpenURL { url in
                // A notification or Shortcut can open a pane: arcty://pane/<id>
                if url.host == "pane", let id = url.pathComponents.dropFirst().first { path = [id] }
            }
        }
        .task {
            connection.activate()
            if let id = ProcessInfo.processInfo.environment["ARCTY_OPEN_PANE"] {
                try? await Task.sleep(for: .seconds(1))
                path = [id]
            }
        }
    }
}

struct PaneRow: View {
    let pane: RemotePane

    var body: some View {
        HStack(spacing: 12) {
            AgentAvatar(agent: pane.agent, activity: pane.activity, size: 38)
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

    var body: some View {
        HStack(spacing: 12) {
            AgentAvatar(agent: pane.agent, activity: pane.activity, size: 44)
                .padding(4)
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.activity == .waiting ? "\(pane.name) is waiting for you" : "\(pane.name) is done")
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
    }
}

struct StatusDot: View {
    let status: MacConnection.Status

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.6), radius: 3)
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch status {
        case .connected: return Theme.working
        case .connecting: return Theme.waiting
        default: return .red
        }
    }

    private var label: String {
        switch status {
        case .connected: return "Live"
        case .connecting: return "Connecting"
        case .offline: return "Offline"
        case .unpaired: return "Not paired"
        case .unreachable: return "Offline"
        }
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
        case .connecting: return "Connecting to \(connection.macName)…"
        case .unpaired: return "\(connection.macName) removed this iPhone"
        case .unreachable(let why): return why
        default: return "Not connected"
        }
    }

    private var detail: String {
        switch connection.status {
        case .unpaired: return "Pair again from Arcty › Settings › iPhone on your Mac."
        case .connecting: return "Looking on this network and at your Mac's addresses."
        default: return "Make sure Arcty is open on your Mac with Settings › iPhone turned on, and that this iPhone is on the same Wi-Fi — or both are on Tailscale."
        }
    }
}
