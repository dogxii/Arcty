import AppKit
import SwiftUI

@MainActor
public final class TopBarUIState: ObservableObject {
    @Published public var isComposerVisible: Bool = false
    public init() {}
}

/// 38 px unified title bar. Transparent so the space tint shows through.
/// - Left: traffic lights, sidebar toggle, search (⌘L)
/// - Center: the focused pane's agent, folder, branch and dev-server ports
/// - Right: agents that need you, split / composer / inspector toggles
public struct TopBarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var theme: ThemeEngine
    @ObservedObject var uiState: TopBarUIState

    public var onToggleSidebar: () -> Void
    public var onOpenOmnibar: () -> Void
    public var onSplitHorizontal: () -> Void
    public var onSplitVertical: () -> Void
    public var onToggleComposer: () -> Void
    public var onToggleInspector: () -> Void
    public var onJumpToAttention: () -> Void = {}

    /// Panes outside the current tab whose agent waits for input or finished unseen, waiting first.
    private var attentionPanes: [PaneMetadata] {
        let visible = store.visiblePaneIDs
        return store.state.panes.values
            .filter { !visible.contains($0.id) && ($0.activity == .waiting || $0.activity == .finished) }
            .sorted { a, b in
                if (a.activity == .waiting) != (b.activity == .waiting) { return a.activity == .waiting }
                return a.lastActiveAt > b.lastActiveAt
            }
    }

    private static func attentionLabel(_ panes: [PaneMetadata]) -> String {
        guard let first = panes.first else { return "" }
        if panes.count == 1 {
            let name = first.customName ?? first.agentCLI.displayName
            return first.activity == .waiting ? "\(name) needs you" : "\(name) is done"
        }
        return panes.contains(where: { $0.activity == .waiting }) ? "\(panes.count) agents need you" : "\(panes.count) agents are done"
    }

    /// In full screen the traffic lights are hidden, so their gap goes too.
    @State private var isFullScreen = false

    public init(
        store: WorkspaceStore = .shared,
        theme: ThemeEngine = .shared,
        uiState: TopBarUIState,
        onToggleSidebar: @escaping () -> Void,
        onOpenOmnibar: @escaping () -> Void,
        onSplitHorizontal: @escaping () -> Void,
        onSplitVertical: @escaping () -> Void,
        onToggleComposer: @escaping () -> Void,
        onToggleInspector: @escaping () -> Void
    ) {
        self.store = store
        self.theme = theme
        self.uiState = uiState
        self.onToggleSidebar = onToggleSidebar
        self.onOpenOmnibar = onOpenOmnibar
        self.onSplitHorizontal = onSplitHorizontal
        self.onSplitVertical = onSplitVertical
        self.onToggleComposer = onToggleComposer
        self.onToggleInspector = onToggleInspector
    }

    private var activePane: PaneMetadata? {
        store.focusedTerminalPane()
    }

    /// Dev-server ports opened by any pane of the active tab.
    private var activeTabPorts: [Int] {
        guard let tab = store.activeTab else { return [] }
        let ports = tab.rootNode.allTerminalPaneIDs.flatMap { store.state.panes[$0]?.listeningPorts ?? [] }
        return Array(Set(ports)).sorted()
    }

    private var activeFolderLabel: String {
        guard let cwd = activePane?.cwd else { return "Arcty" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if cwd == home { return "~" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    public var body: some View {
        let p = theme.palette
        let attention = attentionPanes
        ZStack {
            // Where you are, centered like a window title: agent · folder · branch · ports.
            HStack(spacing: DS.Space.md) {
                Text(activeFolderLabel)
                    .font(DS.ui(DS.Text.body, .semibold))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                if let branch = activePane?.gitBranch, !branch.isEmpty {
                    HStack(spacing: DS.Space.xs) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10, weight: .medium))
                        Text(branch)
                            .font(DS.ui(DS.Text.small))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundColor(p.textSecondary.swiftUIColor)
                    .frame(maxWidth: 180, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                }
                ForEach(activeTabPorts.prefix(3), id: \.self) { port in
                    PortPill(port: port, palette: p)
                }
            }
            .frame(maxWidth: 520)

            HStack(spacing: DS.Space.xs) {
                // Room for the traffic lights (centered at y=19 in the 38 px unified titlebar).
                Spacer().frame(width: isFullScreen ? DS.Space.md : 76)

                TopBarIconButton(
                    systemName: "sidebar.left",
                    isActive: false,
                    palette: p,
                    helpText: store.state.sidebarVisible ? "Hide Sidebar (⌘B)" : "Show Sidebar (⌘B)",
                    accessibilityName: "Sidebar",
                    isToggle: true,
                    isOn: store.state.sidebarVisible,
                    action: onToggleSidebar
                )
                TopBarIconButton(
                    systemName: "magnifyingglass",
                    isActive: false,
                    palette: p,
                    helpText: "Search tabs, agents and commands (⌘L)",
                    accessibilityName: "Omnibar",
                    action: onOpenOmnibar
                )

                Spacer(minLength: DS.Space.lg)

                // Agents elsewhere that wait for you or finished unseen; click cycles to them (⌘J).
                if !attention.isEmpty {
                    let waiting = attention.contains { $0.activity == .waiting }
                    let tint = waiting ? p.amberWaiting : p.accent
                    Button(action: onJumpToAttention) {
                        HStack(spacing: DS.Space.md) {
                            HStack(spacing: -5) {
                                ForEach(Array(attention.prefix(3).enumerated()), id: \.element.id) { idx, pane in
                                    AgentGlyph(agent: pane.agentCLI, size: 16)
                                        .padding(DS.Space.xxs)
                                        .background(
                                            RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                                                .fill(p.surfaceBase.swiftUIColor)
                                        )
                                        .zIndex(Double(10 - idx))
                                }
                            }
                            Text(verbatim: Self.attentionLabel(attention))
                                .font(DS.ui(DS.Text.small, .medium))
                                .foregroundColor(tint.swiftUIColor)
                        }
                        .padding(.leading, DS.Space.xs)
                        .padding(.trailing, DS.Space.lg)
                        .frame(height: 28)
                        .background(
                            Capsule(style: .continuous)
                                .fill(tint.withAlphaComponent(p.isDark ? 0.14 : 0.12).swiftUIColor)
                        )
                    }
                    .buttonStyle(PressableStyle())
                    .help("Go to the agent that needs you (⌘J)")
                    .accessibilityLabel(Self.attentionLabel(attention))
                    .accessibilityHint("Goes to the agent")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .padding(.trailing, DS.Space.sm)
                }

                TopBarIconButton(
                    systemName: "rectangle.split.2x1",
                    isActive: false,
                    palette: p,
                    helpText: "Split Right (⌘D)",
                    accessibilityName: "Split Right",
                    action: onSplitHorizontal
                )
                TopBarIconButton(
                    systemName: "rectangle.split.1x2",
                    isActive: false,
                    palette: p,
                    helpText: "Split Down (⇧⌘D)",
                    accessibilityName: "Split Down",
                    action: onSplitVertical
                )
                TopBarIconButton(
                    systemName: "text.bubble",
                    isActive: uiState.isComposerVisible,
                    palette: p,
                    helpText: "Prompt Composer (⌘E)",
                    accessibilityName: "Prompt Composer",
                    isToggle: true,
                    isOn: uiState.isComposerVisible,
                    action: onToggleComposer
                )
                TopBarIconButton(
                    systemName: "sidebar.right",
                    isActive: store.state.inspectorVisible,
                    palette: p,
                    helpText: store.state.inspectorVisible ? "Hide Inspector (⌘\\)" : "Show Inspector (⌘\\)",
                    accessibilityName: "Inspector",
                    isToggle: true,
                    isOn: store.state.inspectorVisible,
                    action: onToggleInspector
                )
                Spacer().frame(width: DS.Space.md)
            }
            .animation(DS.spring, value: attention.map(\.id))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            isFullScreen = false
        }
    }
}

private struct TopBarIconButton: View {
    let systemName: String
    let isActive: Bool
    let palette: ThemeEngine.Palette
    let helpText: String
    /// What VoiceOver calls it (not the SF Symbol name).
    let accessibilityName: String
    var isToggle = false
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .regular))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(GhostButtonStyle(palette: palette, isActive: isActive))
        .help(helpText)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(isToggle ? (isOn ? "On" : "Off") : "")
    }
}

/// `● :5173` — click opens http://localhost:<port>; right-click to copy the URL or stop the server.
private struct PortPill: View {
    let port: Int
    let palette: ThemeEngine.Palette

    private func confirmStop() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Stop the Server on Port \(port)?"
        alert.informativeText = "The process listening on :\(port) will be ended."
        alert.addButton(withTitle: "Stop Server").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let port = port
        let done: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { PortSniffer.stopListener(onPort: port) }
        }
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(alert.runModal())
        }
    }

    private var url: URL? { URL.localhost(port: port) }

    var body: some View {
        Button {
            if let url { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: DS.Space.xs) {
                Circle()
                    .fill(palette.greenRunning.swiftUIColor)
                    .frame(width: 5, height: 5)
                Text(verbatim: ":\(port)")
                    .font(DS.ui(DS.Text.small, .medium).monospacedDigit())
            }
            .padding(.horizontal, DS.Space.sm)
            .frame(height: 24)
        }
        .buttonStyle(GhostButtonStyle(palette: palette))
        .help("Open http://localhost:\(port) · Right-click for more")
        .contextMenu {
            Button("Open in Browser") {
                if let url { NSWorkspace.shared.open(url) }
            }
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("http://localhost:\(port)", forType: .string)
            }
            Divider()
            Button("Stop Server on :\(port)…", role: .destructive) {
                confirmStop()
            }
        }
    }
}
