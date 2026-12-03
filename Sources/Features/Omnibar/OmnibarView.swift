import SwiftUI

/// Commands the Omnibar can run; executed by MainWindowController.
public enum OmnibarCommand: String, CaseIterable, Identifiable, Sendable {
    case newTab, newSpace, newWorktree, splitRight, splitDown, closePane, reopenClosedTab, renameTab, renamePane, jumpToAttention
    case saveBlueprint, toggleSidebar, toggleInspector, toggleComposer
    case biggerText, smallerText, resetText, openConfig, reloadConfig

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .newTab: return "New Tab"
        case .newSpace: return "New Space from Folder…"
        case .newWorktree: return "New Git Worktree…"
        case .splitRight: return "Split Right"
        case .splitDown: return "Split Down"
        case .closePane: return "Close Pane / Tab"
        case .reopenClosedTab: return "Reopen Closed Tab"
        case .renameTab: return "Rename Tab…"
        case .renamePane: return "Rename Pane…"
        case .jumpToAttention: return "Jump to Agent Needing Attention"
        case .saveBlueprint: return "Save Layout as Blueprint…"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleInspector: return "Toggle Review Inspector"
        case .toggleComposer: return "Prompt Composer"
        case .biggerText: return "Bigger Text"
        case .smallerText: return "Smaller Text"
        case .resetText: return "Actual Text Size"
        case .openConfig: return "Open Ghostty Config"
        case .reloadConfig: return "Reload Ghostty Config"
        }
    }

    var symbol: String {
        switch self {
        case .newTab: return "plus.square"
        case .newSpace: return "folder.badge.plus"
        case .newWorktree: return "arrow.triangle.branch"
        case .splitRight: return "rectangle.split.2x1"
        case .splitDown: return "rectangle.split.1x2"
        case .closePane: return "xmark.square"
        case .reopenClosedTab: return "arrow.uturn.backward"
        case .renameTab: return "pencil"
        case .renamePane: return "character.cursor.ibeam"
        case .jumpToAttention: return "bell.badge"
        case .saveBlueprint: return "square.split.2x2"
        case .toggleSidebar: return "sidebar.left"
        case .toggleInspector: return "sidebar.right"
        case .toggleComposer: return "text.bubble"
        case .biggerText: return "textformat.size.larger"
        case .smallerText: return "textformat.size.smaller"
        case .resetText: return "textformat.size"
        case .openConfig: return "gearshape"
        case .reloadConfig: return "arrow.clockwise"
        }
    }

    var shortcut: String? {
        switch self {
        case .newTab: return "⌘T"
        case .newSpace: return "⇧⌘N"
        case .splitRight: return "⌘D"
        case .splitDown: return "⇧⌘D"
        case .closePane: return "⌘W"
        case .reopenClosedTab: return "⇧⌘T"
        case .renameTab: return "⇧⌘R"
        case .renamePane: return "⌥⌘R"
        case .jumpToAttention: return "⌘J"
        case .toggleSidebar: return "⌘B"
        case .toggleInspector: return "⌘\\"
        case .toggleComposer: return "⌘E"
        case .biggerText: return "⌘="
        case .smallerText: return "⌘-"
        case .resetText: return "⌘0"
        case .openConfig: return "⌘,"
        case .reloadConfig: return "⇧⌘,"
        case .newWorktree: return "⌥⌘N"
        case .saveBlueprint: return nil
        }
    }

    /// Extra words that should find the command ("theme" → config, "pane" → split…).
    var keywords: String {
        switch self {
        case .newTab: return "terminal shell open"
        case .newSpace: return "project workspace folder"
        case .newWorktree: return "git branch checkout parallel agent"
        case .splitRight, .splitDown: return "pane split vertical horizontal"
        case .closePane: return "kill exit quit"
        case .reopenClosedTab: return "undo restore trash"
        case .renameTab: return "title name"
        case .renamePane: return "split title name label agent"
        case .jumpToAttention: return "waiting done finished claude codex agent next notification"
        case .saveBlueprint: return "layout template"
        case .toggleInspector: return "diff review git preview changes"
        case .toggleComposer: return "prompt multiline input"
        case .biggerText, .smallerText, .resetText: return "font zoom"
        case .openConfig, .reloadConfig: return "settings preferences theme ghostty"
        case .toggleSidebar: return "tabs"
        }
    }
}

/// Keyboard-first Omnibar (⌘L): fuzzy search over tabs in every space, commands, directories
/// (with path completion), Git worktrees and saved blueprints.
public struct OmnibarView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var theme: ThemeEngine
    @State private var query: String = ""
    @State private var worktrees: [GitWorktreeInfo] = []
    @State private var selectedIndex: Int = 0
    @State private var hoverEnabled = false
    @FocusState private var isFocused: Bool

    public var onCommand: (OmnibarCommand) -> Void
    public var onDismiss: () -> Void

    public init(
        store: WorkspaceStore = .shared,
        theme: ThemeEngine = .shared,
        initialQuery: String = "",
        onCommand: @escaping (OmnibarCommand) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self._query = State(initialValue: initialQuery)
        self.store = store
        self.theme = theme
        self.onCommand = onCommand
        self.onDismiss = onDismiss
    }

    private enum Entry: Identifiable {
        case openDirectory(path: String)
        case tab(WorkspaceTab, title: String, detail: String, spaceName: String?, isActive: Bool)
        case command(OmnibarCommand)
        case blueprint(SplitBlueprint)
        case worktree(GitWorktreeInfo)

        var id: String {
            switch self {
            case .openDirectory(let p): return "dir:\(p)"
            case .tab(let t, _, _, _, _): return "tab:\(t.id)"
            case .command(let c): return "cmd:\(c.rawValue)"
            case .blueprint(let b): return "bp:\(b.id)"
            case .worktree(let w): return "wt:\(w.path)"
            }
        }
    }

    // MARK: - Results

    private var entries: [Entry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading ">" restricts results to commands, like VS Code.
        if trimmed.hasPrefix(">") {
            let q = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            return rankedCommands(q).map { .command($0) }
        }

        var scored: [(Entry, Int)] = []

        if looksLikePath(trimmed) {
            for dir in directoryCompletions(for: trimmed) {
                scored.append((.openDirectory(path: dir), 10_000))
            }
        }

        for tab in store.state.tabs {
            let title = store.displayTitle(for: tab)
            let pane = store.primaryPane(of: tab)
            let cwd = pane?.cwd ?? ""
            // Every pane counts: typing "login" finds the Claude working on "Fix login bug".
            let panes = tab.rootNode.allTerminalPaneIDs.compactMap { store.state.panes[$0] }
            let topics = panes.compactMap(\.agentTopic)
            let detail = topics.first.map { "\($0) · \(Self.tildify(cwd))" } ?? Self.tildify(cwd)
            let spaceName = store.state.spaces.count > 1
                ? store.state.spaces.first(where: { $0.id == tab.spaceID })?.name
                : nil
            let paneWords = panes.flatMap { p in
                [p.agentCLI == .none ? "" : p.agentCLI.rawValue, p.customName ?? "", p.runningCommand ?? ""]
            }
            let haystack = ([title, cwd, pane?.gitBranch ?? "", spaceName ?? ""] + topics + paneWords)
                .joined(separator: " ")
            let isActive = tab.id == store.state.activeTabID
            if trimmed.isEmpty {
                // Recently used tabs first; the current one last (you're already there).
                let recency = Int(tab.lastActiveAt.timeIntervalSince1970 / 10) % 100_000
                scored.append((.tab(tab, title: title, detail: detail, spaceName: spaceName, isActive: isActive),
                               isActive ? -1 : recency))
            } else if let score = FuzzyMatch.score(query: trimmed, in: title, extra: haystack) {
                scored.append((.tab(tab, title: title, detail: detail, spaceName: spaceName, isActive: isActive),
                               score + 300))
            }
        }

        if trimmed.isEmpty {
            // A few everyday commands so the empty palette is useful, not just a tab list.
            var suggested: [OmnibarCommand] = [.newTab, .splitRight, .toggleInspector, .newSpace]
            if !store.state.closedTabs.isEmpty { suggested.insert(.reopenClosedTab, at: 1) }
            if store.state.panes.values.contains(where: { $0.activity == .waiting || $0.activity == .finished }) {
                suggested.insert(.jumpToAttention, at: 0)
            }
            for (i, cmd) in suggested.enumerated() {
                scored.append((.command(cmd), -100 - i))
            }
        } else {
            for cmd in OmnibarCommand.allCases {
                if let score = FuzzyMatch.score(query: trimmed, in: cmd.title, extra: cmd.keywords) {
                    scored.append((.command(cmd), score + 200))
                }
            }
        }

        for bp in store.blueprints {
            if trimmed.isEmpty {
                scored.append((.blueprint(bp), -10))
            } else if let score = FuzzyMatch.score(query: trimmed, in: bp.name, extra: "blueprint layout") {
                scored.append((.blueprint(bp), score + 100))
            }
        }

        for wt in worktrees {
            if trimmed.isEmpty {
                scored.append((.worktree(wt), -20))
            } else if let score = FuzzyMatch.score(query: trimmed, in: wt.branch, extra: wt.path) {
                scored.append((.worktree(wt), score + 100))
            }
        }

        return scored
            .enumerated()
            .sorted { lhs, rhs in
                lhs.element.1 != rhs.element.1 ? lhs.element.1 > rhs.element.1 : lhs.offset < rhs.offset
            }
            .map(\.element.0)
    }

    private func rankedCommands(_ q: String) -> [OmnibarCommand] {
        guard !q.isEmpty else { return OmnibarCommand.allCases }
        return OmnibarCommand.allCases
            .compactMap { cmd in FuzzyMatch.score(query: q, in: cmd.title, extra: cmd.keywords).map { (cmd, $0) } }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    private func looksLikePath(_ text: String) -> Bool {
        text.hasPrefix("/") || text.hasPrefix("~") || text.hasPrefix("./") || text.hasPrefix("../")
    }

    /// The typed directory itself plus up to 6 subdirectories completing its last component.
    private func directoryCompletions(for text: String) -> [String] {
        let base = store.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
        var expanded = (text as NSString).expandingTildeInPath
        if !expanded.hasPrefix("/") {
            expanded = (base as NSString).appendingPathComponent(expanded)
        }
        let fm = FileManager.default
        var results: [String] = []
        var isDir: ObjCBool = false
        let standardized = (expanded as NSString).standardizingPath
        if fm.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue {
            results.append(standardized)
        }

        let parent: String
        let prefix: String
        if text.hasSuffix("/") {
            parent = standardized
            prefix = ""
        } else {
            parent = (standardized as NSString).deletingLastPathComponent
            prefix = (standardized as NSString).lastPathComponent.lowercased()
        }
        if let children = try? fm.contentsOfDirectory(atPath: parent) {
            let matches = children
                .filter { !$0.hasPrefix(".") || prefix.hasPrefix(".") }
                .filter { prefix.isEmpty || $0.lowercased().hasPrefix(prefix) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for name in matches {
                let full = (parent as NSString).appendingPathComponent(name)
                if full != standardized,
                   fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                    results.append(full)
                    if results.count >= 7 { break }
                }
            }
        }
        return results
    }

    // MARK: - View

    public var body: some View {
        let p = theme.palette
        let currentEntries = entries
        let clampedSelection = min(selectedIndex, max(0, currentEntries.count - 1))

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: query.hasPrefix(">") ? "command" : "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundColor(p.accent.swiftUIColor)
                    .frame(width: 16)
                TextField("Search tabs, folders, commands… (> for commands)", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .focused($isFocused)
                    .onSubmit {
                        executeSelected(currentEntries)
                    }
                    .onKeyPress(.upArrow) {
                        moveSelection(-1, count: currentEntries.count)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        moveSelection(1, count: currentEntries.count)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        completePath(currentEntries, selection: clampedSelection)
                    }
                Button(action: onDismiss) {
                    Text("esc")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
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

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(currentEntries.enumerated()), id: \.element.id) { idx, entry in
                            Button {
                                execute(entry)
                            } label: {
                                entryRow(entry, isSelected: idx == clampedSelection, palette: p)
                            }
                            .buttonStyle(.plain)
                            .id(entry.id)
                            .onHover { hovering in
                                // Ignore the synthetic hover caused by results moving under a still pointer.
                                if hovering && hoverEnabled { selectedIndex = idx }
                            }
                        }

                        if currentEntries.isEmpty {
                            Text(query.isEmpty ? "No open tabs" : "No matches for “\(query)”")
                                .font(.system(size: 12))
                                .foregroundColor(p.textMuted.swiftUIColor)
                                .padding(14)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 340)
                .onChange(of: clampedSelection) { _, newValue in
                    guard currentEntries.indices.contains(newValue) else { return }
                    proxy.scrollTo(currentEntries[newValue].id)
                }
            }
            .onContinuousHover { phase in
                if case .active = phase { hoverEnabled = true }
            }

            Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)

            HStack(spacing: 12) {
                hint("↑↓", "navigate", p)
                hint("↵", "open", p)
                if looksLikePath(query) { hint("⇥", "complete", p) }
                hint(">", "commands", p)
                Spacer()
                Text(verbatim: "\(currentEntries.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(p.textMuted.swiftUIColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .frame(width: 600)
        .background(p.surfaceBase.swiftUIColor)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(p.hairlineBorder.swiftUIColor, lineWidth: 1)
        )
        .cornerRadius(10)
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .onChange(of: query) { _, _ in
            selectedIndex = 0
            hoverEnabled = false
        }
        .onAppear {
            isFocused = true
            selectedIndex = 0
            let cwd = store.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
            DispatchQueue.global(qos: .userInitiated).async {
                let list = GitWorktreeService.listWorktrees(for: cwd)
                DispatchQueue.main.async {
                    // Only worth listing when the repo actually has more than one worktree.
                    self.worktrees = list.count > 1 ? list : []
                }
            }
        }
    }

    static func tildify(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    private func hint(_ key: String, _ label: String, _ p: ThemeEngine.Palette) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(p.textSecondary.swiftUIColor)
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(p.textMuted.swiftUIColor)
        }
    }

    private func moveSelection(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        hoverEnabled = false
        selectedIndex = (min(selectedIndex, count - 1) + delta + count) % count
    }

    /// Tab completes the selected directory into the field (shell-style).
    private func completePath(_ currentEntries: [Entry], selection: Int) -> KeyPress.Result {
        guard looksLikePath(query), currentEntries.indices.contains(selection),
              case .openDirectory(let dir) = currentEntries[selection] else { return .ignored }
        let display = Self.tildify(dir)
        query = display.hasSuffix("/") ? display : display + "/"
        return .handled
    }

    @ViewBuilder
    private func entryRow(_ entry: Entry, isSelected: Bool, palette p: ThemeEngine.Palette) -> some View {
        HStack(spacing: 9) {
            switch entry {
            case .openDirectory(let dir):
                icon("folder", p.accent, p)
                Text((dir as NSString).lastPathComponent)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                detailText(Self.tildify(dir), p)
                Spacer(minLength: 8)
                badge("open tab here", palette: p)

            case .tab(let tab, let title, let detail, let spaceName, let isActive):
                let pane = store.primaryPane(of: tab)
                icon(pane?.agentCLI != AgentCLI.none ? "sparkle" : "terminal", isActive ? p.accent : p.textSecondary, p)
                Text(title)
                    .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                if detail != title {
                    detailText(detail, p)
                }
                Spacer(minLength: 8)
                if pane?.agentState == .waitingForInput {
                    badge("waiting", palette: p, color: p.amberWaiting)
                }
                if let agent = pane?.agentCLI, agent != .none {
                    badge(agent.rawValue, palette: p, color: p.accent)
                }
                if let spaceName {
                    badge(spaceName, palette: p)
                }
                if isActive {
                    badge("current", palette: p)
                }

            case .command(let cmd):
                icon(cmd.symbol, p.textSecondary, p)
                Text(cmd.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                Spacer(minLength: 8)
                if let shortcut = cmd.shortcut {
                    Text(shortcut)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                }

            case .blueprint(let bp):
                icon("square.split.2x2", p.accent, p)
                Text(bp.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText("\(bp.root.paneCount) panes", p)
                Spacer(minLength: 8)
                badge("blueprint", palette: p)

            case .worktree(let wt):
                icon("arrow.triangle.branch", p.accent, p)
                Text(wt.branch)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText((wt.path as NSString).lastPathComponent, p)
                Spacer(minLength: 8)
                badge("worktree", palette: p)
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

    private func icon(_ name: String, _ color: NSColor, _ p: ThemeEngine.Palette) -> some View {
        Image(systemName: name)
            .font(.system(size: 11.5))
            .foregroundColor(color.swiftUIColor)
            .frame(width: 16)
    }

    private func detailText(_ text: String, _ p: ThemeEngine.Palette) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(p.textMuted.swiftUIColor)
            .lineLimit(1)
            .truncationMode(.head)
    }

    private func badge(_ text: String, palette p: ThemeEngine.Palette, color: NSColor? = nil) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundColor((color ?? p.textMuted).swiftUIColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background((color ?? p.surfaceHover).swiftUIColor.opacity(color == nil ? 0.8 : 0.15))
            .cornerRadius(4)
    }

    private func executeSelected(_ currentEntries: [Entry]) {
        guard !currentEntries.isEmpty else { return }
        let idx = min(max(0, selectedIndex), currentEntries.count - 1)
        execute(currentEntries[idx])
    }

    private func execute(_ entry: Entry) {
        // Dismiss first so commands that open sheets or move focus start from a clean state.
        onDismiss()
        switch entry {
        case .openDirectory(let dir):
            _ = store.createTab(cwd: dir, title: (dir as NSString).lastPathComponent)
        case .tab(let tab, _, _, _, _):
            store.selectTab(tab.id)
        case .command(let cmd):
            onCommand(cmd)
        case .blueprint(let bp):
            _ = store.launchBlueprint(bp)
        case .worktree(let wt):
            _ = store.openOrFocusWorktree(path: wt.path, branch: wt.branch)
        }
    }
}

/// Small fuzzy matcher: every query character must appear in order. Rewards consecutive runs,
/// matches at word starts and in the primary text; returns nil when there is no match.
enum FuzzyMatch {
    static func score(query: String, in primary: String, extra: String = "") -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return 0 }
        if let s = subsequenceScore(q, Array(primary.lowercased())) {
            return s + 50
        }
        // Secondary text (cwd, branch, keywords) must contain each typed word literally;
        // scattered-letter matches there produce too much noise.
        let haystack = (primary + " " + extra).lowercased()
        let words = query.lowercased().split(separator: " ")
        if !words.isEmpty, words.allSatisfy({ haystack.contains($0) }) {
            return 20
        }
        return nil
    }

    private static func subsequenceScore(_ q: [Character], _ text: [Character]) -> Int? {
        var score = 0
        var qi = 0
        var lastMatch = -2
        for (ti, ch) in text.enumerated() where qi < q.count {
            guard ch == q[qi] else { continue }
            score += 1
            if ti == lastMatch + 1 { score += 5 }
            if ti == 0 || " /-_.".contains(text[ti - 1]) { score += 8 }
            lastMatch = ti
            qi += 1
        }
        guard qi == q.count else { return nil }
        return score - text.count / 10
    }
}
