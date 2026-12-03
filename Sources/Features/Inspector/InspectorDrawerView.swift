import AppKit
import PDFKit
import Quartz
import SwiftUI

public enum InspectorTab: String, CaseIterable {
    case diff = "Changes"
    case preview = "Preview"
    case files = "Files"
}

/// opencode-rune inspired collapsible right-side Review & Preview Inspector Drawer.
/// - Zero idle memory: only fetches Git Diff / loads NSImageView / QLPreviewView when open
/// - Supports clicking Diff lines to inject `@file#L<n>` directly into active claude/agy/opencode CLI!
public struct InspectorDrawerView: View {
    @ObservedObject var theme: ThemeEngine
    @ObservedObject var store: WorkspaceStore

    @State private var activeTab: InspectorTab = .diff
    @State private var repoSnapshot: GitInspectorService.RepoSnapshot?
    @State private var selectedDiffFile: String?
    @State private var diffLines: [DiffLine] = []
    @State private var diffLoaded = false
    @State private var refreshInFlight = false
    @State private var lastRefreshEnd = Date.distantPast
    @State private var lastRefreshCost: TimeInterval = 0
    @State private var selectionStartLine: Int?
    @State private var selectionEndLine: Int?
    @State private var filesListExpanded: Bool = true
    @State private var toastMessage: String?
    @State private var previewURL: URL?
    @StateObject private var fileTree = FileTreeModel()
    @Namespace private var tabNamespace

    /// Dense list row (UI-SPEC: panels).
    private static let fileRowHeight: CGFloat = 28

    public var onInjectReference: (String) -> Void
    public var onClose: () -> Void

    public init(
        theme: ThemeEngine = .shared,
        store: WorkspaceStore = .shared,
        onInjectReference: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.theme = theme
        self.store = store
        self.onInjectReference = onInjectReference
        self.onClose = onClose
    }

    private var activeCwd: String {
        store.focusedTerminalPane()?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    public var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            // Segmented control: a raised pill glides between tabs (PawKit Segmented).
            HStack(spacing: DS.Space.sm) {
                HStack(spacing: DS.Space.xxs) {
                    ForEach(InspectorTab.allCases, id: \.self) { tab in
                        let selected = activeTab == tab
                        Button {
                            withAnimation(DS.spring) { activeTab = tab }
                            refreshCurrentTab()
                        } label: {
                            Text(tab.rawValue)
                                .font(DS.ui(DS.Text.small, .medium))
                                .foregroundColor(selected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                                .padding(.horizontal, DS.Space.lg)
                                .frame(height: 24)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                                            .fill(p.surfaceRaised.swiftUIColor)
                                            .shadow(color: .black.opacity(p.isDark ? 0.3 : 0.08), radius: 1.5, y: 1)
                                            .matchedGeometryEffect(id: "inspector-tab", in: tabNamespace)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
                .padding(DS.Space.xxs)
                .background(
                    RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                        .fill(p.field.swiftUIColor)
                )
                Spacer(minLength: DS.Space.xs)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(GhostButtonStyle(palette: p))
                .help("Close Inspector")
                .accessibilityLabel("Close Inspector")
            }
            // Same as the sidebar's space strip: 28 tall, top flush with the terminal card.
            .padding(.horizontal, DS.Space.lg)
            .frame(height: DS.Sidebar.sectionHeaderHeight)
            .padding(.bottom, DS.Space.md)

            switch activeTab {
            case .diff:
                diffContent(palette: p)
            case .preview:
                previewContent(palette: p)
            case .files:
                filesContent(palette: p)
            }
        }
        .onAppear {
            if store.requestedInspectorTab == 2 { activeTab = .files }
            if let pending = store.activePreviewURL {
                previewURL = pending
                if store.requestedInspectorTab == 1 {
                    activeTab = .preview
                }
            }
            refreshCurrentTab()
        }
        .onChange(of: activeCwd) { _, _ in refreshCurrentTab() }
        // Agents edit files behind our back: keep the review list live while the app is in front.
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            guard NSApp.isActive, activeTab != .preview else { return }
            // Back off in big repos: never overlap, and wait at least 4× the last run's cost
            // so a 2 s `git status` in a monorepo doesn't run back-to-back.
            guard !refreshInFlight,
                  Date().timeIntervalSince(lastRefreshEnd) >= max(2.5, lastRefreshCost * 4) else { return }
            refreshCurrentTab()
        }
        // ...and catch up immediately when the user switches back to Arcty.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshCurrentTab()
        }
        .onChange(of: store.activePreviewURL) { _, newURL in
            if let newURL {
                previewURL = newURL
                activeTab = .preview
            }
        }
    }

    @ViewBuilder
    private func diffContent(palette p: ThemeEngine.Palette) -> some View {
        if let snap = repoSnapshot {
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.sm) {
                    Button {
                        filesListExpanded.toggle()
                    } label: {
                        HStack(spacing: DS.Space.sm) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(p.textMuted.swiftUIColor)
                                .rotationEffect(.degrees(filesListExpanded ? 90 : 0))
                            Text(snap.branch)
                                .font(DS.ui(DS.Text.small, .semibold))
                                .foregroundColor(p.textPrimary.swiftUIColor)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(PressableStyle())

                    Text(verbatim: "+\(snap.totalAdditions)")
                        .font(DS.ui(DS.Text.caption, .medium).monospacedDigit())
                        .foregroundColor(p.diffAddFg.swiftUIColor)
                    Text(verbatim: "−\(snap.totalDeletions)")
                        .font(DS.ui(DS.Text.caption, .medium).monospacedDigit())
                        .foregroundColor(p.diffDelFg.swiftUIColor)
                    Spacer()
                    if let selectedDiffFile {
                        Button {
                            injectWithToast("@\(selectedDiffFile) ")
                        } label: {
                            Label("Send to agent", systemImage: "arrow.up.forward")
                                .font(DS.ui(DS.Text.small, .medium))
                                .padding(.horizontal, DS.Space.md)
                                .frame(height: 22)
                        }
                        .buttonStyle(GhostButtonStyle(palette: p))
                        .help("Insert @\(selectedDiffFile) into the focused terminal")
                    } else {
                        Text(verbatim: snap.files.count == 1 ? "1 file" : "\(snap.files.count) files")
                            .font(DS.ui(DS.Text.caption))
                            .foregroundColor(p.textMuted.swiftUIColor)
                    }
                }
                .padding(.horizontal, DS.Space.lg)
                .frame(height: 32)

                if snap.files.isEmpty {
                    emptyState("No changes", detail: "Edits your agents make appear here as they happen.", icon: "checkmark.circle", palette: p)
                } else {
                    if filesListExpanded {
                        // opencode-rune style compact vertical changed-files list
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: DS.Space.xxs) {
                                ForEach(snap.files) { file in
                                    let isSelected = selectedDiffFile == file.path
                                    Button {
                                        if selectedDiffFile != file.path { diffLoaded = false }
                                        selectedDiffFile = file.path
                                        selectionStartLine = nil
                                        selectionEndLine = nil
                                        loadDiff(repoRoot: snap.repoRoot, path: file.path)
                                    } label: {
                                        HStack(spacing: DS.Space.md) {
                                            Circle()
                                                .fill(statusColor(file.status, palette: p))
                                                .frame(width: 6, height: 6)
                                                .help(statusLabel(file.status))
                                            Text((file.path as NSString).lastPathComponent)
                                                .font(DS.ui(DS.Text.small, isSelected ? .medium : .regular))
                                                .foregroundColor(isSelected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                                                .lineLimit(1)
                                                .layoutPriority(1)
                                            let dir = (file.path as NSString).deletingLastPathComponent
                                            if !dir.isEmpty {
                                                Text(dir)
                                                    .font(DS.ui(DS.Text.caption))
                                                    .foregroundColor(p.textMuted.swiftUIColor)
                                                    .lineLimit(1)
                                                    .truncationMode(.head)
                                            }
                                            Spacer(minLength: DS.Space.xs)
                                            if file.additions > 0 {
                                                Text(verbatim: "+\(file.additions)")
                                                    .font(DS.ui(DS.Text.caption).monospacedDigit())
                                                    .foregroundColor(p.diffAddFg.swiftUIColor)
                                            }
                                            if file.deletions > 0 {
                                                Text(verbatim: "−\(file.deletions)")
                                                    .font(DS.ui(DS.Text.caption).monospacedDigit())
                                                    .foregroundColor(p.diffDelFg.swiftUIColor)
                                            }
                                        }
                                        .padding(.horizontal, DS.Space.md)
                                        .frame(height: Self.fileRowHeight)
                                        .background(
                                            RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                                                .fill(isSelected ? p.surfaceSelected.swiftUIColor : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(HoverFillStyle(palette: p))
                                    .help(file.path)
                                    .contextMenu {
                                        Button("Send @\(file.path)") { injectWithToast("@\(file.path) ") }
                                        Button("Open Preview") {
                                            previewURL = URL(fileURLWithPath: snap.repoRoot).appendingPathComponent(file.path)
                                            activeTab = .preview
                                        }
                                        Button("Reveal in Finder") {
                                            NSWorkspace.shared.activateFileViewerSelecting(
                                                [URL(fileURLWithPath: snap.repoRoot).appendingPathComponent(file.path)]
                                            )
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, DS.Space.xs)
                            .padding(.vertical, DS.Space.sm)
                        }
                        // Hug the rows when there are few files instead of reserving a fixed block
                        // (caps at six and a half rows so the cut-off one hints at scrolling).
                        .frame(height: min(CGFloat(snap.files.count), 6.5) * (Self.fileRowHeight + DS.Space.xxs) + DS.Space.lg)

                        Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)
                            .padding(.horizontal, DS.Space.lg)
                    }

                    // Virtualized Full-Width Hunk Diff Lines — click any line to inject `@file#L<n>` into active CLI!
                    ZStack(alignment: .bottom) {
                        if diffLines.isEmpty, selectedDiffFile != nil, diffLoaded {
                            emptyState("No text changes to show", icon: "doc", palette: p)
                        } else {
                        GeometryReader { geo in
                            ScrollView([.vertical, .horizontal], showsIndicators: false) {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(diffLines) { line in
                                        diffLineRow(line, palette: p)
                                    }
                                }
                                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
                                .padding(.vertical, DS.Space.sm)
                            }
                        }
                        }

                        if let toast = toastMessage {
                            HStack(spacing: DS.Space.sm) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(p.greenRunning.swiftUIColor)
                                Text(toast)
                                    .foregroundColor(p.textPrimary.swiftUIColor)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .font(DS.ui(DS.Text.small, .medium))
                            .padding(.horizontal, DS.Space.lg)
                            .frame(height: 32)
                            .background(Capsule(style: .continuous).fill(p.surfaceRaised.swiftUIColor))
                            .shadow(color: .black.opacity(p.isDark ? 0.45 : 0.12), radius: 10, y: 6)
                            .padding(.bottom, DS.Space.lg)
                            .padding(.horizontal, DS.Space.lg)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                        }
                    }
                }
            }
        } else {
            emptyState("Not a Git repository", detail: "Changes appear here when the focused pane is inside a repo.", icon: "folder.badge.questionmark", palette: p)
        }
    }

    private func statusColor(_ code: String, palette p: ThemeEngine.Palette) -> Color {
        if code.contains("D") { return p.diffDelFg.swiftUIColor }
        if code.contains("A") || code == "??" { return p.diffAddFg.swiftUIColor }
        return p.amberWaiting.swiftUIColor
    }

    private func statusLabel(_ code: String) -> String {
        if code == "??" { return "Untracked" }
        if code.contains("D") { return "Deleted" }
        if code.contains("A") { return "Added" }
        if code.contains("R") { return "Renamed" }
        return "Modified"
    }

    private func injectWithToast(_ ref: String) {
        onInjectReference(ref)
        let msg = "Sent \(ref.trimmingCharacters(in: .whitespaces)) → terminal"
        withAnimation(DS.ease) {
            toastMessage = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMessage == msg {
                withAnimation(DS.ease) {
                    toastMessage = nil
                }
            }
        }
    }

    private var selectedLineRange: ClosedRange<Int>? {
        guard let start = selectionStartLine else { return nil }
        if let end = selectionEndLine {
            return min(start, end)...max(start, end)
        }
        return start...start
    }

    private func diffLineRow(_ line: DiffLine, palette p: ThemeEngine.Palette) -> some View {
        let lineNum = line.newLine ?? line.oldLine
        let isLineSelected = lineNum.map { selectedLineRange?.contains($0) ?? false } ?? false

        let baseBg: Color = {
            switch line.kind {
            case .addition: return p.diffAddBg.swiftUIColor
            case .deletion: return p.diffDelBg.swiftUIColor
            case .header: return p.surfaceHover.swiftUIColor.opacity(0.6)
            case .context: return Color.clear
            }
        }()
        let bg = isLineSelected ? p.accent.swiftUIColor.opacity(0.22) : baseBg
        let fg: Color = {
            switch line.kind {
            case .addition: return p.diffAddFg.swiftUIColor
            case .deletion: return p.diffDelFg.swiftUIColor
            case .header: return p.accent.swiftUIColor
            case .context: return p.textSecondary.swiftUIColor
            }
        }()
        let prefix: String = {
            switch line.kind {
            case .addition: return "+"
            case .deletion: return "-"
            case .header: return ""
            case .context: return " "
            }
        }()

        return HStack(spacing: DS.Space.sm) {
            Rectangle()
                .fill(isLineSelected ? p.accent.swiftUIColor : Color.clear)
                .frame(width: 2)

            Text(verbatim: lineNum.map(String.init) ?? "")
                .font(DS.code(DS.Text.caption))
                .foregroundColor(isLineSelected ? p.accent.swiftUIColor : p.textMuted.swiftUIColor)
                .frame(width: 32, alignment: .trailing)

            Text(verbatim: prefix)
                .font(DS.code(DS.Text.small))
                .foregroundColor(fg.opacity(0.8))
                .frame(width: 8)

            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(DS.code(DS.Text.small))
                .foregroundColor(fg)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: DS.Space.lg)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, DS.Space.xs)
        .padding(.trailing, DS.Space.md)
        .padding(.vertical, DS.Space.xxs)
        .background(bg)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let path = selectedDiffFile, let lineNum else { return }
            let isShift = NSEvent.modifierFlags.contains(.shift)
            if isShift, let anchor = selectionStartLine {
                selectionEndLine = lineNum
                let lo = min(anchor, lineNum)
                let hi = max(anchor, lineNum)
                if lo == hi {
                    injectWithToast("@\(path)#L\(lo) ")
                } else {
                    injectWithToast("@\(path)#L\(lo)-\(hi) ")
                }
            } else {
                selectionStartLine = lineNum
                selectionEndLine = nil
                injectWithToast("@\(path)#L\(lineNum) ")
            }
        }
        .contextMenu {
            if let path = selectedDiffFile, let lineNum {
                Button("Send @\(URL(fileURLWithPath: path).lastPathComponent)#L\(lineNum)") {
                    injectWithToast("@\(path)#L\(lineNum) ")
                }
            }
            Button("Copy Line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line.text, forType: .string)
            }
        }
        .help("Click to send @file#L\(lineNum ?? 1) · Shift+Click to send @file#L<start>-<end>")
    }

    @ViewBuilder
    private func previewContent(palette p: ThemeEngine.Palette) -> some View {
        if let url = previewURL {
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.sm) {
                    Image(systemName: iconForFile(url))
                        .font(.system(size: 12))
                        .foregroundColor(p.textMuted.swiftUIColor)
                    Text(url.lastPathComponent)
                        .font(DS.ui(DS.Text.small, .semibold))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        onInjectReference("@\(url.path) ")
                    } label: {
                        Label("Send to agent", systemImage: "arrow.up.forward")
                            .font(DS.ui(DS.Text.small, .medium))
                            .padding(.horizontal, DS.Space.md)
                            .frame(height: 22)
                    }
                    .buttonStyle(GhostButtonStyle(palette: p))
                }
                .padding(.horizontal, DS.Space.lg)
                .frame(height: 32)

                NativeFilePreviewHost(url: url, palette: p)
            }
        } else {
            emptyState("Nothing to preview", detail: "Pick a file in Files, or ⌘-click a path in the terminal.", icon: "doc.richtext", palette: p)
        }
    }

    private func filesContent(palette p: ThemeEngine.Palette) -> some View {
        FileTreeView(
            model: fileTree,
            palette: p,
            changes: Dictionary((repoSnapshot?.files ?? []).map { ($0.path, $0.status) }, uniquingKeysWith: { a, _ in a }),
            repoRoot: repoSnapshot?.repoRoot,
            onOpen: { url in
                previewURL = url
                withAnimation(DS.spring) { activeTab = .preview }
            },
            onSendToAgent: { url in injectWithToast("@\(relativePath(url)) ") }
        )
    }

    /// Repo-relative when inside the repo (what agents expect after "@"), else absolute.
    private func relativePath(_ url: URL) -> String {
        guard let root = repoSnapshot?.repoRoot else { return url.path }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
    }

    private func emptyState(_ text: String, detail: String? = nil, icon: String, palette p: ThemeEngine.Palette) -> some View {
        VStack(spacing: DS.Space.sm) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundColor(p.textSecondary.swiftUIColor)
                .frame(width: 44, height: 44)
                .background(Circle().fill(p.surfaceHover.swiftUIColor))
                .padding(.bottom, DS.Space.xs)
            Text(text)
                .font(DS.ui(DS.Text.title, .semibold))
                .foregroundColor(p.textPrimary.swiftUIColor)
            if let detail {
                Text(detail)
                    .font(DS.ui(DS.Text.small))
                    .foregroundColor(p.textMuted.swiftUIColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.horizontal, DS.Space.xxl)
        .frame(maxWidth: .infinity)
    }

    private func refreshCurrentTab() {
        let cwd = activeCwd
        refreshInFlight = true
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let snap = GitInspectorService.loadRepoSnapshot(at: cwd)
            DispatchQueue.main.async {
                self.refreshInFlight = false
                self.lastRefreshEnd = Date()
                self.lastRefreshCost = self.lastRefreshEnd.timeIntervalSince(started)
                guard cwd == self.activeCwd else { return }
                if self.repoSnapshot != snap { self.repoSnapshot = snap }
                if self.activeTab == .files {
                    self.fileTree.setRoot(snap?.repoRoot ?? cwd)
                    self.fileTree.refresh()
                }
                if let snap, let first = snap.files.first {
                    if self.selectedDiffFile == nil || !snap.files.contains(where: { $0.path == self.selectedDiffFile }) {
                        self.diffLoaded = false
                        self.selectedDiffFile = first.path
                    }
                    if let target = self.selectedDiffFile {
                        self.loadDiff(repoRoot: snap.repoRoot, path: target)
                    }
                } else if !self.diffLines.isEmpty {
                    self.diffLines = []
                }
            }
        }
    }

    private func loadDiff(repoRoot: String, path: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let lines = GitInspectorService.loadFileDiffLines(repoRoot: repoRoot, relativePath: path)
            DispatchQueue.main.async {
                // Ignore late results for a file the user already clicked away from.
                guard self.selectedDiffFile == path else { return }
                if self.diffLines != lines { self.diffLines = lines }
                self.diffLoaded = true
            }
        }
    }

    private func iconForFile(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "md": return "doc.text"
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "webp", "svg": return "photo"
        default: return "doc"
        }
    }
}

/// Native zero-bloat file viewer using Swift Markdown/NSImageView/PDFView/QLPreviewView
/// with zero-CPU kqueue hot-reload as claude / agy / opencode edit documents or images.
private struct NativeFilePreviewHost: View {
    let url: URL
    let palette: ThemeEngine.Palette

    @State private var reloadToken = UUID()
    @State private var watcher = FileChangeWatcher()
    @State private var imageZoom: CGFloat = 1.0

    var body: some View {
        let ext = url.pathExtension.lowercased()
        Group {
            if ["png", "jpg", "jpeg", "webp", "gif"].contains(ext), let nsImg = NSImage(contentsOf: url) {
                VStack(spacing: 0) {
                    GeometryReader { geo in
                        let availW = max(80, geo.size.width - DS.Space.lg * 2)
                        let availH = max(80, geo.size.height - DS.Space.lg * 2)
                        if imageZoom <= 1.01 {
                            VStack {
                                Spacer(minLength: 0)
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: availW, maxHeight: availH)
                                Spacer(minLength: 0)
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        } else {
                            ScrollView([.horizontal, .vertical]) {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: availW * imageZoom)
                                    .padding(DS.Space.lg)
                            }
                        }
                    }

                    Rectangle().fill(palette.hairlineBorder.swiftUIColor).frame(height: 1)
                    HStack(spacing: DS.Space.md) {
                        Text(verbatim: "\(Int(nsImg.size.width)) × \(Int(nsImg.size.height))")
                            .font(DS.ui(DS.Text.caption).monospacedDigit())
                            .foregroundColor(palette.textMuted.swiftUIColor)
                        Spacer()
                        Button("−") { imageZoom = max(1.0, imageZoom - 0.5) }
                            .buttonStyle(.borderless)
                        Button(imageZoom <= 1.01 ? "Fit" : "\(Int(imageZoom * 100))%") {
                            imageZoom = 1.0
                        }
                        .buttonStyle(.borderless)
                        Button("+") { imageZoom = min(4.0, imageZoom + 0.5) }
                            .buttonStyle(.borderless)
                    }
                    .font(DS.ui(DS.Text.small, .medium).monospacedDigit())
                    .foregroundColor(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, DS.Space.lg)
                    .padding(.vertical, DS.Space.sm)
                }
            } else if ext == "md", let rawText = try? String(contentsOf: url, encoding: .utf8) {
                MarkdownBlockView(markdown: rawText, palette: palette)
            } else {
                QuickLookRepresentable(url: url)
            }
        }
        .id(reloadToken)
        .onAppear {
            imageZoom = 1.0
            startWatching()
        }
        .onChange(of: url) { _, _ in
            imageZoom = 1.0
            startWatching()
        }
        .onDisappear { watcher.stop() }
    }

    private func startWatching() {
        watcher.watch(url: url) {
            DispatchQueue.main.async {
                reloadToken = UUID()
            }
        }
    }
}

private struct QuickLookRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        nsView.previewItem = url as NSURL
    }
}
