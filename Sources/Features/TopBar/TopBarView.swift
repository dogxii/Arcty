import AppKit
import SwiftUI

@MainActor
public final class TopBarUIState: ObservableObject {
    @Published public var isComposerVisible: Bool = false
    public init() {}
}

/// Sleek 38px unified top chrome bar (opencode-rune × Arc aesthetic).
/// - Leaves clean 78px safe zone on the left for macOS traffic lights even when sidebar is collapsed
/// - Centered Omnibar trigger pill (Cmd+L)
/// - Crisp right-side split, composer, and review inspector toggles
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

    /// Panes outside the current tab whose agent waits for input or finished unseen.
    private var attentionCount: Int {
        let visible = store.visiblePaneIDs
        return store.state.panes.values.filter {
            !visible.contains($0.id) && ($0.activity == .waiting || $0.activity == .finished)
        }.count
    }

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
        ZStack {
            // Search field, truly centered regardless of the left/right content width.
            Button(action: onOpenOmnibar) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                    Text("Search or run a command")
                        .font(DS.ui(12))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    KeyCap(text: "⌘L", palette: p)
                }
                .foregroundColor(p.textMuted.swiftUIColor)
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(width: 300, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(p.field.swiftUIColor)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .help("Tabs, folders, agents and commands (⌘L)")

            HStack(spacing: 6) {
                // Room for the traffic lights (centered at y=19 in the 38 px unified titlebar).
                Spacer().frame(width: 72)

                TopBarIconButton(
                    systemName: "sidebar.left",
                    isActive: false,
                    palette: p,
                    helpText: "Toggle Sidebar (⌘B)",
                    action: onToggleSidebar
                )

                // Where you are: folder, then branch as quiet secondary text.
                HStack(spacing: 8) {
                    Text(activeFolderLabel)
                        .font(DS.ui(13, .semibold))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)

                    if let branch = activePane?.gitBranch, !branch.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 10, weight: .medium))
                            Text(branch)
                                .font(DS.ui(12))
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

                    // Agents elsewhere that wait for you or finished unseen; click cycles to them (⌘J).
                    if attentionCount > 0 {
                        Button(action: onJumpToAttention) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(p.amberWaiting.swiftUIColor)
                                    .frame(width: 6, height: 6)
                                Text(verbatim: attentionCount == 1 ? "1 agent needs you" : "\(attentionCount) agents need you")
                                    .font(DS.ui(12, .medium))
                            }
                            .foregroundColor(p.textPrimary.swiftUIColor)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                                    .fill(p.surfaceHover.swiftUIColor)
                            )
                        }
                        .buttonStyle(PressableStyle())
                        .help("Jump to it (⌘J)")
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .animation(DS.ease, value: attentionCount)

                Spacer(minLength: 12)

                HStack(spacing: 2) {
                    TopBarIconButton(
                        systemName: "rectangle.split.2x1",
                        isActive: false,
                        palette: p,
                        helpText: "Split Right (⌘D)",
                        action: onSplitHorizontal
                    )
                    TopBarIconButton(
                        systemName: "rectangle.split.1x2",
                        isActive: false,
                        palette: p,
                        helpText: "Split Down (⇧⌘D)",
                        action: onSplitVertical
                    )
                    TopBarIconButton(
                        systemName: "text.bubble",
                        isActive: uiState.isComposerVisible,
                        palette: p,
                        helpText: "Prompt Composer (⌘E)",
                        action: onToggleComposer
                    )
                    TopBarIconButton(
                        systemName: "sidebar.right",
                        isActive: store.state.inspectorVisible,
                        palette: p,
                        helpText: "Review Inspector (⌘\\)",
                        action: onToggleInspector
                    )
                }
                .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(p.surfaceTopbar.swiftUIColor)
        .ignoresSafeArea()
    }
}

private struct TopBarIconButton: View {
    let systemName: String
    let isActive: Bool
    let palette: ThemeEngine.Palette
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .regular))
                .frame(width: 28, height: 26)
        }
        .buttonStyle(GhostButtonStyle(palette: palette, isActive: isActive))
        .help(helpText)
    }
}

/// `● :5173` — click opens http://localhost:<port>; right-click to copy the URL or stop the server.
private struct PortPill: View {
    let port: Int
    let palette: ThemeEngine.Palette

    private var url: URL? { URL.localhost(port: port) }

    var body: some View {
        Button {
            if let url { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(palette.greenRunning.swiftUIColor)
                    .frame(width: 5, height: 5)
                Text(verbatim: ":\(port)")
                    .font(DS.ui(12, .medium).monospacedDigit())
            }
            .padding(.horizontal, 6)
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
            Button("Stop Server on :\(port)", role: .destructive) {
                PortSniffer.stopListener(onPort: port)
            }
        }
    }
}
