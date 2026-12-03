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
            // Centered Omnibar pill (true horizontal center regardless of left/right content width)
            Button(action: onOpenOmnibar) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                    Text("Search tabs, folders, commands…")
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("⌘L")
                        .font(.system(size: 9.5, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(p.surfaceBase.swiftUIColor.opacity(0.85))
                        .cornerRadius(3.5)
                }
                .foregroundColor(p.textSecondary.swiftUIColor)
                .padding(.horizontal, 10)
                .frame(width: 316, height: 24)
                .background(p.surfaceHover.swiftUIColor.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(p.hairlineBorder.swiftUIColor, lineWidth: 1)
                )
                .cornerRadius(6)
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                // Safe inset for macOS traffic lights (centered at y=19 in 38px unifiedCompact titlebar)
                Spacer().frame(width: 72)

                TopBarIconButton(
                    systemName: "sidebar.left",
                    isActive: store.state.sidebarVisible,
                    palette: p,
                    helpText: "Toggle Sidebar (⌘B)",
                    action: onToggleSidebar
                )

                // Current directory & git branch pill
                HStack(spacing: 6) {
                    Text(activeFolderLabel)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)

                    if let branch = activePane?.gitBranch, !branch.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 9))
                            Text(branch)
                                .font(.system(size: 10.5, design: .monospaced))
                        }
                        .foregroundColor(p.textSecondary.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(p.surfaceHover.swiftUIColor.opacity(0.8))
                        .cornerRadius(4)
                    }

                    if let pane = activePane, pane.agentCLI != .none {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(pane.activity.dotColor(p))
                                .frame(width: 5, height: 5)
                            Text(pane.agentCLI.rawValue)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                        .foregroundColor(p.accent.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(p.accent.swiftUIColor.opacity(0.14))
                        .cornerRadius(4)
                    }

                    ForEach(activeTabPorts.prefix(4), id: \.self) { port in
                        PortPill(port: port, palette: p)
                    }

                    // Agents elsewhere that wait for you or finished unseen; click cycles to them (⌘J).
                    if attentionCount > 0 {
                        Button(action: onJumpToAttention) {
                            HStack(spacing: 4) {
                                Image(systemName: "bell.badge.fill")
                                    .font(.system(size: 9))
                                Text(verbatim: attentionCount == 1 ? "1 agent needs you" : "\(attentionCount) agents need you")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundColor(p.amberWaiting.swiftUIColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(p.amberWaiting.swiftUIColor.opacity(0.14))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        .help("Jump to it (⌘J)")
                    }
                }

                Spacer(minLength: 12)

                // Right utility actions
                HStack(spacing: 4) {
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
                        helpText: "Multi-line Prompt Composer (⌘E)",
                        action: onToggleComposer
                    )
                    TopBarIconButton(
                        systemName: "sidebar.right",
                        isActive: store.state.inspectorVisible,
                        palette: p,
                        helpText: "Git Diff & Artifact Inspector (⌘\\)",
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

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isActive ? palette.accent.swiftUIColor : (hovered ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor))
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isActive ? palette.accent.swiftUIColor.opacity(0.14) : (hovered ? palette.surfaceHover.swiftUIColor : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovered = $0 }
    }
}

/// `● :5173` — click opens http://localhost:<port>; right-click to copy the URL or stop the server.
private struct PortPill: View {
    let port: Int
    let palette: ThemeEngine.Palette
    @State private var hovered = false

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
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            }
            .foregroundColor(hovered ? palette.textPrimary.swiftUIColor : palette.textSecondary.swiftUIColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.surfaceHover.swiftUIColor.opacity(hovered ? 1 : 0.7))
            .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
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
