import SwiftUI

/// Browser-like keyboard-first Omnibar (Cmd+L) with Up/Down arrow selection,
/// Enter execution, Esc dismissal, open tabs, directory jump, and Git Worktrees.
public struct OmnibarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var theme: ThemeEngine
    @State private var query: String = ""
    @State private var worktrees: [GitWorktreeInfo] = []
    @State private var selectedIndex: Int = 0
    @FocusState private var isFocused: Bool

    public var onDismiss: () -> Void

    public init(
        store: WorkspaceStore = .shared,
        theme: ThemeEngine = .shared,
        onDismiss: @escaping () -> Void
    ) {
        self.store = store
        self.theme = theme
        self.onDismiss = onDismiss
    }

    private enum Entry: Identifiable {
        case openDirectory(path: String)
        case tab(WorkspaceTab, cwd: String?, isActive: Bool)
        case blueprint(SplitBlueprint)
        case worktree(GitWorktreeInfo)

        var id: String {
            switch self {
            case .openDirectory(let p): return "dir:\(p)"
            case .tab(let t, _, _): return "tab:\(t.id)"
            case .blueprint(let b): return "bp:\(b.id)"
            case .worktree(let w): return "wt:\(w.path)"
            }
        }
    }

    private var entries: [Entry] {
        var list: [Entry] = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = trimmed.lowercased()

        // 1. Direct directory path candidate
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                list.append(.openDirectory(path: expanded))
            }
        }

        // 2. Open tabs
        let matchingTabs = store.state.tabs.filter { tab in
            if q.isEmpty { return true }
            if tab.title.lowercased().contains(q) { return true }
            for paneID in tab.rootNode.allTerminalPaneIDs {
                if let p = store.state.panes[paneID],
                   p.cwd.lowercased().contains(q) || (p.gitBranch?.lowercased().contains(q) ?? false) {
                    return true
                }
            }
            return false
        }
        for tab in matchingTabs {
            let cwd = tab.rootNode.allTerminalPaneIDs.first.flatMap { store.state.panes[$0]?.cwd }
            list.append(.tab(tab, cwd: cwd, isActive: tab.id == store.state.activeTabID))
        }

        // 3. Saved Split Blueprints
        for bp in store.blueprints {
            if q.isEmpty || bp.name.lowercased().contains(q) {
                list.append(.blueprint(bp))
            }
        }

        // 4. Git worktrees
        for wt in worktrees {
            if q.isEmpty || wt.branch.lowercased().contains(q) || wt.path.lowercased().contains(q) {
                list.append(.worktree(wt))
            }
        }

        return list
    }

    public var body: some View {
        let p = theme.palette
        let currentEntries = entries
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundColor(p.accent.swiftUIColor)
                TextField("Jump to tab, ~/path, or worktree…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .focused($isFocused)
                    .onSubmit {
                        executeSelected(currentEntries)
                    }
                    .onKeyPress(.upArrow) {
                        if !currentEntries.isEmpty {
                            selectedIndex = (selectedIndex - 1 + currentEntries.count) % currentEntries.count
                        }
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        if !currentEntries.isEmpty {
                            selectedIndex = (selectedIndex + 1) % currentEntries.count
                        }
                        return .handled
                    }
                Button(action: onDismiss) {
                    Text("ESC")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(p.hairlineBorder.swiftUIColor, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(currentEntries.enumerated()), id: \.element.id) { idx, entry in
                        let isSelected = idx == min(selectedIndex, max(0, currentEntries.count - 1))
                        Button {
                            execute(entry)
                        } label: {
                            entryRow(entry, isSelected: isSelected, palette: p)
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            if hovering { selectedIndex = idx }
                        }
                    }

                    if currentEntries.isEmpty {
                        Text("No matching tabs, directories, or worktrees")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(p.textMuted.swiftUIColor)
                            .padding(14)
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 300)

            Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)

            HStack(spacing: 12) {
                Text("↑↓ Navigate")
                Text("↵ Open")
                Text("Esc Close")
                Spacer()
                Text("\(currentEntries.count) results")
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(p.textMuted.swiftUIColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .frame(width: 580)
        .background(p.surfaceBase.swiftUIColor)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(p.hairlineBorder.swiftUIColor, lineWidth: 1)
        )
        .cornerRadius(10)
        .shadow(color: .black.opacity(0.48), radius: 26, y: 12)
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onAppear {
            isFocused = true
            selectedIndex = 0
            let cwd = store.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
            DispatchQueue.global(qos: .userInitiated).async {
                let list = GitWorktreeService.listWorktrees(for: cwd)
                DispatchQueue.main.async {
                    self.worktrees = list
                }
            }
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: Entry, isSelected: Bool, palette p: ThemeEngine.Palette) -> some View {
        HStack(spacing: 8) {
            switch entry {
            case .openDirectory(let dir):
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 11.5))
                    .foregroundColor(p.accent.swiftUIColor)
                Text("Open tab in \(dir)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                Spacer()
                badge("PATH", palette: p)

            case .tab(let tab, let cwd, let isActive):
                Image(systemName: "terminal")
                    .font(.system(size: 11))
                    .foregroundColor(isActive ? p.accent.swiftUIColor : p.textSecondary.swiftUIColor)
                Text(cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? tab.title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                if let cwd {
                    Text(cwd)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .lineLimit(1)
                }
                Spacer()
                if isActive {
                    badge("ACTIVE", palette: p, accent: true)
                }

            case .blueprint(let bp):
                Image(systemName: "square.split.2x2")
                    .font(.system(size: 11))
                    .foregroundColor(p.accent.swiftUIColor)
                Text(bp.name)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                Text("\(bp.root.paneCount) panes")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(p.textMuted.swiftUIColor)
                Spacer()
                badge("BLUEPRINT", palette: p)

            case .worktree(let wt):
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11))
                    .foregroundColor(p.accent.swiftUIColor)
                Text(wt.branch)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                Text(URL(fileURLWithPath: wt.path).lastPathComponent)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(p.textMuted.swiftUIColor)
                    .lineLimit(1)
                Spacer()
                badge("WORKTREE", palette: p)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? p.surfaceSelected.swiftUIColor : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private func badge(_ text: String, palette p: ThemeEngine.Palette, accent: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundColor(accent ? p.accent.swiftUIColor : p.textMuted.swiftUIColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background((accent ? p.accent : p.surfaceHover).swiftUIColor.opacity(accent ? 0.16 : 0.7))
            .cornerRadius(3.5)
    }

    private func executeSelected(_ currentEntries: [Entry]) {
        guard !currentEntries.isEmpty else { return }
        let idx = min(max(0, selectedIndex), currentEntries.count - 1)
        execute(currentEntries[idx])
    }

    private func execute(_ entry: Entry) {
        switch entry {
        case .openDirectory(let dir):
            _ = store.createTab(cwd: dir, title: URL(fileURLWithPath: dir).lastPathComponent)
        case .tab(let tab, _, _):
            store.selectTab(tab.id)
        case .blueprint(let bp):
            _ = store.launchBlueprint(bp)
        case .worktree(let wt):
            _ = store.openOrFocusWorktree(path: wt.path, branch: wt.branch)
        }
        onDismiss()
    }
}
