import SwiftUI

/// Commands the Omnibar can run; executed by MainWindowController.
public enum OmnibarCommand: String, CaseIterable, Identifiable, Sendable {
    case newTab, newSpace, newWorktree, splitRight, splitDown, closePane, reopenClosedTab, renameTab, renamePane, jumpToAttention
    case saveBlueprint, toggleSidebar, toggleInspector
    case settings, biggerText, smallerText, resetText, openConfig, reloadConfig, editPrompts

    public var id: String { rawValue }

    /// Title as shown for the current state ("Hide Sidebar" rather than "Show or Hide Sidebar").
    func label(sidebarVisible: Bool, inspectorVisible: Bool) -> String {
        switch self {
        case .toggleSidebar: return sidebarVisible ? "Hide Sidebar" : "Show Sidebar"
        case .toggleInspector: return inspectorVisible ? "Hide Inspector" : "Show Inspector"
        default: return title
        }
    }

    var title: String {
        switch self {
        case .newTab: return "New Tab"
        case .newSpace: return "New Space from Folder…"
        case .newWorktree: return "New Git Worktree…"
        case .splitRight: return "Split Right"
        case .splitDown: return "Split Down"
        case .closePane: return "Close Tab or Pane"
        case .reopenClosedTab: return "Reopen Closed Tab"
        case .renameTab: return "Rename Tab…"
        case .renamePane: return "Rename Pane…"
        case .jumpToAttention: return "Go to Agent That Needs You"
        case .saveBlueprint: return "Save Tab as Blueprint…"
        case .toggleSidebar: return "Show or Hide Sidebar"
        case .toggleInspector: return "Show or Hide Inspector"
        case .settings: return "Settings…"
        case .biggerText: return "Bigger Text"
        case .smallerText: return "Smaller Text"
        case .resetText: return "Actual Size"
        case .openConfig: return "Open Ghostty Config…"
        case .reloadConfig: return "Reload Ghostty Config"
        case .editPrompts: return "Edit Prompts…"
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
        case .settings: return "gearshape"
        case .biggerText: return "textformat.size.larger"
        case .smallerText: return "textformat.size.smaller"
        case .resetText: return "textformat.size"
        case .openConfig: return "doc.text"
        case .reloadConfig: return "arrow.clockwise"
        case .editPrompts: return "text.bubble"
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
        case .biggerText: return "⌘="
        case .smallerText: return "⌘-"
        case .resetText: return "⌘0"
        case .settings: return "⌘,"
        case .openConfig: return nil
        case .reloadConfig: return "⇧⌘,"
        case .newWorktree: return "⌥⌘N"
        case .saveBlueprint, .editPrompts: return nil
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
        case .toggleInspector: return "diff review git preview changes toggle show hide"
        case .biggerText, .smallerText, .resetText: return "font zoom"
        case .settings: return "preferences options configure notifications agents padding tint"
        case .openConfig, .reloadConfig: return "settings preferences theme font ghostty"
        case .toggleSidebar: return "tabs toggle show hide"
        case .editPrompts: return "prompt prompts template preset snippet folder"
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
    /// Directory completions for a typed path, read off the main thread as the query changes.
    @State private var pathCompletions: [String] = []
    @State private var selectedIndex: Int = 0
    @State private var appeared = false
    @State private var hoverEnabled = false
    @FocusState private var isFocused: Bool

    @ObservedObject private var launcher = AgentLauncher.shared
    /// esc caught by the window before it can reach a terminal.
    @ObservedObject var keys: OmnibarKeys
    /// Prompt files for the focused pane's project and yours, read as the palette opens.
    @State private var prompts: [AgentPrompt] = []
    /// A prompt waiting for its `{{input}}`: the field asks for it instead of searching.
    /// Conversations agents saved on this Mac (read as the palette opens; cached after that).
    @State private var sessions: [PastSession] = []
    @State private var pendingPrompt: AgentPrompt?
    @State private var pendingNewTab = false
    @State private var promptInput = ""
    public var onCommand: (OmnibarCommand) -> Void
    var onRunPrompt: (AgentPrompt, String?, Bool) -> Void
    public var onDismiss: () -> Void

    init(
        store: WorkspaceStore = .shared,
        theme: ThemeEngine = .shared,
        initialQuery: String = "",
        keys: OmnibarKeys,
        onCommand: @escaping (OmnibarCommand) -> Void,
        onRunPrompt: @escaping (AgentPrompt, String?, Bool) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.keys = keys
        self._query = State(initialValue: initialQuery)
        self.store = store
        self.theme = theme
        self.onCommand = onCommand
        self.onRunPrompt = onRunPrompt
        self.onDismiss = onDismiss
    }

    private enum Entry: Identifiable {
        case openDirectory(path: String)
        case tab(WorkspaceTab, title: String, detail: String, spaceName: String?, isActive: Bool)
        case command(OmnibarCommand)
        case blueprint(SplitBlueprint)
        case worktree(GitWorktreeInfo)
        case launchAgent(AgentCLI)
        case space(Space)
        case prompt(AgentPrompt)
        case session(PastSession)
        case continueAgent(AgentCLI)

        var id: String {
            switch self {
            case .session(let s): return "session:\(s.id)"
            case .continueAgent(let a): return "continue:\(a.rawValue)"
            case .prompt(let p): return "prompt:\(p.id)"
            case .space(let s): return "space:\(s.id)"
            case .launchAgent(let a): return "agent:\(a.rawValue)"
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
        // A leading "/" lists prompts, like an agent's slash commands; folders at the root that
        // match ("/Us") follow them, and a second "/" means it's a path after all.
        if Self.isPromptQuery(trimmed) {
            let q = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            let matches = prompts
                .compactMap { p in FuzzyMatch.score(query: q, in: p.title, extra: p.summary).map { (p, $0) } }
                .enumerated()
                .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
                .map { Entry.prompt($0.element.0) }
            let folders = q.isEmpty ? [] : pathCompletions.map { Entry.openDirectory(path: $0) }
            return matches + [.command(.editPrompts)] + folders
        }

        var scored: [(Entry, Int)] = []

        if Self.looksLikePath(trimmed) {
            for dir in pathCompletions {
                scored.append((.openDirectory(path: dir), 10_000))
            }
        }

        if !trimmed.isEmpty, store.state.spaces.count > 1 {
            for space in store.state.spaces where space.id != store.state.activeSpaceID {
                if let score = FuzzyMatch.score(query: trimmed, in: space.name, extra: "space switch go") {
                    scored.append((.space(space), score + 250))
                }
            }
        }

        for tab in store.state.tabs {
            let title = store.displayTitle(for: tab)
            let pane = store.primaryPane(of: tab)
            let cwd = pane?.cwd ?? ""
            // Every pane counts: typing "login" finds the Claude working on "Fix login bug".
            let panes = tab.rootNode.allTerminalPaneIDs.compactMap { store.state.panes[$0] }
            let topics = panes.compactMap(\.agentTopic)
            // What the agents are doing says more than a path; fall back to the folder.
            let detail = topics.isEmpty ? Self.tildify(cwd) : topics.prefix(2).joined(separator: " · ")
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

        if !trimmed.isEmpty {
            for prompt in prompts {
                if let score = FuzzyMatch.score(query: trimmed, in: prompt.title, extra: "prompt " + prompt.summary) {
                    scored.append((.prompt(prompt), score + 150))
                }
            }
            for agent in launcher.offered {
                if let score = FuzzyMatch.score(query: trimmed, in: "New \(agent.displayName) Tab", extra: "\(agent.executable ?? "") agent start launch") {
                    scored.append((.launchAgent(agent), score + 250))
                }
                if agent.continueCommand != nil,
                   let score = FuzzyMatch.score(query: trimmed, in: "Continue Last \(agent.displayName) Conversation", extra: "\(agent.executable ?? "") resume session history previous") {
                    scored.append((.continueAgent(agent), score + 240))
                }
            }
            // Past conversations by title: this project's first, at most eight.
            let here = store.focusedTerminalPane()?.cwd ?? ""
            let matched = sessions.compactMap { session -> (Entry, Int)? in
                guard let score = FuzzyMatch.score(query: trimmed, in: session.title,
                                                   extra: "\(session.agent.displayName) \(WorkspaceStore.folderLabel(for: session.cwd)) resume conversation session history")
                else { return nil }
                let local = !here.isEmpty && (here == session.cwd || here.hasPrefix(session.cwd + "/") || session.cwd.hasPrefix(here + "/"))
                return (.session(session), score + 60 + (local ? 40 : 0))
            }
            scored += matched.sorted { $0.1 > $1.1 }.prefix(8)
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

    private static func isPromptQuery(_ text: String) -> Bool {
        text.hasPrefix("/") && !text.dropFirst().contains("/")
    }

    private static func looksLikePath(_ text: String) -> Bool {
        text.hasPrefix("/") || text.hasPrefix("~") || text.hasPrefix("./") || text.hasPrefix("../")
    }

    /// The typed directory itself plus up to 6 subdirectories completing its last component.
    nonisolated private static func directoryCompletions(for text: String, base: String) -> [String] {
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
            HStack(spacing: DS.Space.md) {
                Image(systemName: headerSymbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(p.textMuted.swiftUIColor)
                    // Same column as the row icons below.
                    .frame(width: 20)
                // One field for both search and a prompt's question: swapping fields lost focus,
                // and keys (esc!) went to the terminal behind the palette.
                TextField(fieldPlaceholder, text: fieldText)
                    .textFieldStyle(.plain)
                    .font(DS.ui(DS.Text.title))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .focused($isFocused)
                    .onSubmit {
                        if pendingPrompt != nil { runPending(newTab: pendingNewTab) } else { executeSelected(currentEntries) }
                    }
                    // ⌘↩: a prompt in a new agent tab rather than the open agent.
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        if pendingPrompt != nil {
                            runPending(newTab: true)
                        } else if currentEntries.indices.contains(clampedSelection),
                                  case .prompt = currentEntries[clampedSelection] {
                            execute(currentEntries[clampedSelection], newTab: true)
                        }
                        return .handled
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
                Button(action: escape) {
                    KeyCap(text: "esc", palette: p)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, DS.Space.lg)
            .frame(height: 44)

            if let pendingPrompt {
                HStack(spacing: DS.Space.md) {
                    Color.clear.frame(width: 20)
                    Text(pendingPrompt.title)
                        .font(DS.ui(DS.Text.body, .medium))
                        .foregroundColor(p.textSecondary.swiftUIColor)
                    Spacer(minLength: DS.Space.md)
                    Text(destination(of: pendingPrompt, newTab: pendingNewTab))
                        .font(DS.ui(DS.Text.small))
                        .foregroundColor(p.textMuted.swiftUIColor)
                }
                .padding(.horizontal, DS.Space.lg)
                .padding(.bottom, DS.Space.md)
            }

            // Empty palette: start an agent in one click.
            if pendingPrompt == nil, query.isEmpty, !launcher.offered.isEmpty {
                HStack(spacing: DS.Space.sm) {
                    ForEach(launcher.offered.prefix(6), id: \.self) { agent in
                        AgentChip(agent: agent, palette: p) {
                            onDismiss()
                            store.createAgentTab(agent)
                        }
                        .contextMenu {
                            if agent.continueCommand != nil {
                                Button("Continue Last Conversation Here") {
                                    onDismiss()
                                    store.continueLastConversation(agent)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DS.Space.lg)
                .padding(.bottom, DS.Space.md)
            }

            if pendingPrompt == nil {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: DS.Space.xxs) {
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
                            Text(query.isEmpty ? "No open tabs" : "No matches for “\(query)”. Type > to search commands.")
                                .font(DS.ui(DS.Text.body))
                                .foregroundColor(p.textMuted.swiftUIColor)
                                .padding(DS.Space.md)
                        }
                    }
                    .padding(.horizontal, DS.Space.xs)
                    .padding(.bottom, DS.Space.xs)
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
            }

            HStack(spacing: DS.Space.lg) {
                if pendingPrompt != nil {
                    hint("↵", pendingNewTab || pendingPrompt?.opensTab == true ? "start" : "send", p)
                    if !pendingNewTab, pendingPrompt?.opensTab == false { hint("⌘↵", "new agent tab", p) }
                    hint("esc", "back", p)
                } else {
                    hint("↑↓", "navigate", p)
                    hint("↵", "open", p)
                    if currentEntries.indices.contains(clampedSelection), case .prompt = currentEntries[clampedSelection] {
                        hint("⌘↵", "new agent tab", p)
                    } else if Self.looksLikePath(query) && !Self.isPromptQuery(query) {
                        hint("⇥", "complete", p)
                    }
                    hint("/", "prompts", p)
                    hint(">", "commands", p)
                }
                Spacer()
            }
            .padding(.horizontal, DS.Space.lg)
            .padding(.vertical, DS.Space.md)
            .background(p.surfaceBase.swiftUIColor.opacity(p.isDark ? 0.35 : 0.5))
        }
        .frame(width: 620)
        .background(p.surfaceRaised.swiftUIColor)
        .clipShape(RoundedRectangle(cornerRadius: DS.radius, style: .continuous))
        .overlay(
            // 0.5 px contact ring instead of a border (PawKit shadow-float).
            RoundedRectangle(cornerRadius: DS.radius, style: .continuous)
                .stroke(Color.white.opacity(p.isDark ? 0.08 : 0), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(p.isDark ? 0.6 : 0.14), radius: 20, y: 14)
        .scaleEffect(appeared ? 1 : 0.96)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : -4)
        .onChange(of: query) { _, newValue in
            selectedIndex = 0
            hoverEnabled = false
            refreshPathCompletions(newValue)
        }
        .onChange(of: keys.escapes) { _, _ in escape() }
        .onAppear {
            withAnimation(DS.ease) { appeared = true }
            isFocused = true
            selectedIndex = 0
            refreshPathCompletions(query)
            let cwd = store.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
            DispatchQueue.global(qos: .userInitiated).async {
                let list = GitWorktreeService.listWorktrees(for: cwd)
                let found = PromptLibrary.load(repoRoot: GitWorktreeService.repoRoot(for: cwd))
                let past = AgentSessionHistory.load()
                DispatchQueue.main.async {
                    self.sessions = past
                    // Only worth listing when the repo actually has more than one worktree.
                    self.worktrees = list.count > 1 ? list : []
                    self.prompts = found
                }
            }
        }
    }

    private func refreshPathCompletions(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.looksLikePath(trimmed) else {
            if !pathCompletions.isEmpty { pathCompletions = [] }
            return
        }
        let base = store.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                Self.directoryCompletions(for: trimmed, base: base)
            }.value
            // Drop results for a query the user has since changed.
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            pathCompletions = found
        }
    }

    /// "5 min ago", "yesterday".
    static func ago(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func tildify(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    private func hint(_ key: String, _ label: String, _ p: ThemeEngine.Palette) -> some View {
        HStack(spacing: DS.Space.sm) {
            KeyCap(text: key, palette: p)
            Text(label)
                .font(DS.ui(DS.Text.caption))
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
        guard Self.looksLikePath(query), currentEntries.indices.contains(selection),
              case .openDirectory(let dir) = currentEntries[selection] else { return .ignored }
        let display = Self.tildify(dir)
        query = display.hasSuffix("/") ? display : display + "/"
        return .handled
    }

    @ViewBuilder
    private func entryRow(_ entry: Entry, isSelected: Bool, palette p: ThemeEngine.Palette) -> some View {
        HStack(spacing: DS.Space.md) {
            switch entry {
            case .openDirectory(let dir):
                icon("folder", p.textSecondary, p)
                Text((dir as NSString).lastPathComponent)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                detailText(Self.tildify(dir), p)
                Spacer(minLength: DS.Space.md)
                trailing("New tab here", p, show: isSelected)

            case .tab(let tab, let title, let detail, let spaceName, let isActive):
                let activity = store.aggregateActivity(of: tab)
                let agent = tab.rootNode.allTerminalPaneIDs.lazy
                    .compactMap { store.state.panes[$0]?.agentCLI }.first { $0 != .none }
                ZStack {
                    if let agent {
                        AgentGlyph(agent: agent, size: 18)
                    } else {
                        icon("terminal", p.textSecondary, p)
                    }
                    if activity == .waiting || activity == .finished || activity == .working {
                        Circle()
                            .fill(activity.dotColor(p))
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(p.surfaceRaised.swiftUIColor, lineWidth: 1.5))
                            .offset(x: 8, y: -7)
                    }
                }
                .frame(width: 20)
                Text(title)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                if detail != title {
                    detailText(detail, p)
                }
                Spacer(minLength: DS.Space.md)
                if let spaceName {
                    trailing(spaceName, p, show: true)
                }
                if isActive {
                    trailing("Current", p, show: true)
                }

            case .command(let cmd):
                icon(cmd.symbol, p.textSecondary, p)
                Text(cmd.label(sidebarVisible: store.state.sidebarVisible, inspectorVisible: store.state.inspectorVisible))
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                Spacer(minLength: DS.Space.md)
                if let shortcut = cmd.shortcut {
                    KeyCap(text: shortcut, palette: p)
                }

            case .blueprint(let bp):
                icon("square.split.2x2", p.textSecondary, p)
                Text(bp.name)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText("Blueprint · \(bp.root.paneCount == 1 ? "1 pane" : "\(bp.root.paneCount) panes")", p)
                Spacer(minLength: DS.Space.md)

            case .launchAgent(let agent):
                AgentGlyph(agent: agent, size: 18).frame(width: 20)
                Text("New \(agent.displayName) Tab")
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                detailText("Starts \(agent.executable ?? agent.rawValue) in \(WorkspaceStore.folderLabel(for: store.focusedTerminalPane()?.cwd ?? NSHomeDirectory()))", p)
                Spacer(minLength: DS.Space.md)

            case .space(let space):
                Circle()
                    .fill((NSColor(hex: space.accentHex) ?? p.accent).swiftUIColor)
                    .frame(width: 8, height: 8)
                    .frame(width: 20)
                Text(space.name)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText("Space", p)
                Spacer(minLength: DS.Space.md)
                trailing("Switch to space", p, show: isSelected)

            case .prompt(let prompt):
                if let agent = prompt.agent {
                    AgentGlyph(agent: agent, size: 18).frame(width: 20)
                } else {
                    icon("text.bubble", p.textSecondary, p)
                }
                Text(prompt.title)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText(prompt.summary, p)
                Spacer(minLength: DS.Space.md)
                trailing(destination(of: prompt, newTab: false), p, show: isSelected)

            case .session(let session):
                AgentGlyph(agent: session.agent, size: 18).frame(width: 20)
                Text(session.title)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText("\(WorkspaceStore.folderLabel(for: session.cwd)) · \(Self.ago(session.updated))", p)
                Spacer(minLength: DS.Space.md)
                trailing(store.livePane(for: session) == nil ? "Resume" : "Go to pane", p, show: isSelected)

            case .continueAgent(let agent):
                AgentGlyph(agent: agent, size: 18).frame(width: 20)
                Text("Continue Last \(agent.displayName) Conversation")
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                detailText("in \(WorkspaceStore.folderLabel(for: store.focusedTerminalPane()?.cwd ?? NSHomeDirectory()))", p)
                Spacer(minLength: DS.Space.md)

            case .worktree(let wt):
                icon("arrow.triangle.branch", p.textSecondary, p)
                Text(wt.branch)
                    .font(DS.ui(DS.Text.body, .medium))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                    .lineLimit(1)
                detailText("Worktree · \((wt.path as NSString).lastPathComponent)", p)
                Spacer(minLength: DS.Space.md)
            }
        }
        .padding(.horizontal, DS.Space.md)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                .fill(isSelected ? p.accentSoft.swiftUIColor : Color.clear)
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func trailing(_ text: String, _ p: ThemeEngine.Palette, show: Bool) -> some View {
        if show {
            Text(text)
                .font(DS.ui(DS.Text.small))
                .foregroundColor(p.textMuted.swiftUIColor)
                .lineLimit(1)
        }
    }

    private func icon(_ name: String, _ color: NSColor, _ p: ThemeEngine.Palette) -> some View {
        Image(systemName: name)
            .font(.system(size: 13))
            .foregroundColor(color.swiftUIColor)
            .frame(width: 20)
    }

    private func detailText(_ text: String, _ p: ThemeEngine.Palette) -> some View {
        Text(text)
            .font(DS.ui(DS.Text.small))
            .foregroundColor(p.textMuted.swiftUIColor)
            .lineLimit(1)
            // Paths keep their tail (the interesting part); prose keeps its head.
            .truncationMode(text.hasPrefix("/") || text.hasPrefix("~") ? .head : .tail)
    }

    private var fieldText: Binding<String> {
        pendingPrompt == nil ? $query : $promptInput
    }

    private var fieldPlaceholder: String {
        guard let pendingPrompt else { return "Search tabs, agents, folders — / for prompts, > for commands" }
        return pendingPrompt.worktree ? "Describe the task — it names the branch too" : "Describe the task"
    }

    /// esc: backs out of a prompt's question, else closes the palette.
    private func escape() {
        if pendingPrompt != nil {
            pendingPrompt = nil
            isFocused = true
        } else {
            onDismiss()
        }
    }

    private var headerSymbol: String {
        if pendingPrompt != nil || Self.isPromptQuery(query) { return "text.bubble" }
        return query.hasPrefix(">") ? "command" : "magnifyingglass"
    }

    /// Where a prompt will go: "Send to Claude 2", "New Codex tab", "New Claude tab in a worktree".
    private func destination(of prompt: AgentPrompt, newTab: Bool) -> String {
        let target = store.agentTarget()
        if !newTab, !prompt.opensTab, let target { return "Send to \(store.numberedName(of: target.id))" }
        let name = (prompt.agent ?? target?.agentCLI ?? launcher.offered.first)?.displayName ?? "agent"
        return prompt.worktree ? "New \(name) tab in a worktree" : "New \(name) tab"
    }

    private func runPending(newTab: Bool) {
        guard let prompt = pendingPrompt else { return }
        let input = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { NSSound.beep(); return }
        onDismiss()
        onRunPrompt(prompt, input, newTab)
    }

    private func executeSelected(_ currentEntries: [Entry]) {
        guard !currentEntries.isEmpty else { return }
        let idx = min(max(0, selectedIndex), currentEntries.count - 1)
        execute(currentEntries[idx])
    }

    private func execute(_ entry: Entry, newTab: Bool = false) {
        // A prompt that needs a few words from you asks for them here first.
        if case .prompt(let prompt) = entry, prompt.asksForInput {
            pendingPrompt = prompt
            pendingNewTab = newTab
            promptInput = ""
            isFocused = true
            return
        }
        // Dismiss first so commands that open sheets or move focus start from a clean state.
        onDismiss()
        switch entry {
        case .prompt(let prompt):
            onRunPrompt(prompt, nil, newTab)
        case .session(let session):
            store.resume(session)
        case .continueAgent(let agent):
            store.continueLastConversation(agent)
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
        case .launchAgent(let agent):
            store.createAgentTab(agent)
        case .space(let space):
            store.selectSpace(space.id)
        }
    }
}

/// "◆ Claude" pill that starts a new tab running that agent.
private struct AgentChip: View {
    let agent: AgentCLI
    let palette: ThemeEngine.Palette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.sm) {
                AgentGlyph(agent: agent, size: 16)
                Text(agent.displayName)
                    .font(DS.ui(DS.Text.small, .medium))
                    .foregroundColor(palette.textPrimary.swiftUIColor)
            }
            .padding(.leading, DS.Space.sm)
            .padding(.trailing, DS.Space.lg)
            .frame(height: 28)
            .background(
                Capsule(style: .continuous)
                    .fill(hovering ? Color(nsColor: AgentMark.tint(agent)).opacity(0.22) : palette.surfaceHover.swiftUIColor)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: 0.95))
        .onHover { h in withAnimation(DS.quickEase) { hovering = h } }
        .help("New \(agent.displayName) tab")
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

/// Keys the window controller takes for the palette before anything else sees them.
@MainActor
final class OmnibarKeys: ObservableObject {
    @Published var escapes = 0
}
