import AppKit
import PDFKit
import Quartz
import SwiftUI

public enum InspectorTab: String, CaseIterable {
    case diff = "Changes"
    case preview = "Preview"
    case artifacts = "Artifacts"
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
    @State private var discoveredArtifacts: [URL] = []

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
            // Segmented header
            HStack(spacing: 4) {
                ForEach(InspectorTab.allCases, id: \.self) { tab in
                    let selected = activeTab == tab
                    Button {
                        activeTab = tab
                        refreshCurrentTab()
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular, design: .monospaced))
                            .foregroundColor(selected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(selected ? p.surfaceHover.swiftUIColor : Color.clear)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button(action: refreshCurrentTab) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundColor(p.textMuted.swiftUIColor)
                }
                .buttonStyle(.plain)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundColor(p.textMuted.swiftUIColor)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(height: 36)

            Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)

            switch activeTab {
            case .diff:
                diffContent(palette: p)
            case .preview:
                previewContent(palette: p)
            case .artifacts:
                artifactsContent(palette: p)
            }
        }
        .background(p.surfaceBase.swiftUIColor)
        .onAppear {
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
                HStack(spacing: 6) {
                    Button {
                        filesListExpanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: filesListExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text(snap.branch)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                        .foregroundColor(p.textPrimary.swiftUIColor)
                    }
                    .buttonStyle(.plain)

                    Text(verbatim: "+\(snap.totalAdditions)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(p.diffAddFg.swiftUIColor)
                    Text(verbatim: "-\(snap.totalDeletions)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(p.diffDelFg.swiftUIColor)
                    Spacer()
                    if let selectedDiffFile {
                        Button("Send @file") {
                            injectWithToast("@\(selectedDiffFile) ")
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(p.accent.swiftUIColor)
                    }
                    Text(verbatim: snap.files.count == 1 ? "1 file" : "\(snap.files.count) files")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)

                Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)

                if snap.files.isEmpty {
                    emptyState("Working tree clean", icon: "checkmark.circle", palette: p)
                } else {
                    if filesListExpanded {
                        // opencode-rune style compact vertical changed-files list
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(snap.files) { file in
                                    let isSelected = selectedDiffFile == file.path
                                    Button {
                                        if selectedDiffFile != file.path { diffLoaded = false }
                                        selectedDiffFile = file.path
                                        selectionStartLine = nil
                                        selectionEndLine = nil
                                        loadDiff(repoRoot: snap.repoRoot, path: file.path)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Text(file.status)
                                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                                .foregroundColor(statusColor(file.status, palette: p))
                                                .frame(width: 18, alignment: .leading)
                                            Text((file.path as NSString).lastPathComponent)
                                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
                                                .foregroundColor(isSelected ? p.textPrimary.swiftUIColor : p.textSecondary.swiftUIColor)
                                                .lineLimit(1)
                                                .layoutPriority(1)
                                            let dir = (file.path as NSString).deletingLastPathComponent
                                            if !dir.isEmpty {
                                                Text(dir)
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundColor(p.textMuted.swiftUIColor)
                                                    .lineLimit(1)
                                                    .truncationMode(.head)
                                            }
                                            Spacer(minLength: 4)
                                            if file.additions > 0 {
                                                Text(verbatim: "+\(file.additions)")
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundColor(p.diffAddFg.swiftUIColor)
                                            }
                                            if file.deletions > 0 {
                                                Text(verbatim: "-\(file.deletions)")
                                                    .font(.system(size: 9.5, design: .monospaced))
                                                    .foregroundColor(p.diffDelFg.swiftUIColor)
                                            }
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(isSelected ? p.surfaceSelected.swiftUIColor : Color.clear)
                                        .cornerRadius(4)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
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
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                        }
                        // Hug the rows when there are few files instead of reserving a fixed block.
                        .frame(height: min(CGFloat(snap.files.count) * 24 + 12, 180))

                        Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)
                    }

                    // Virtualized Full-Width Hunk Diff Lines — click any line to inject `@file#L<n>` into active CLI!
                    ZStack(alignment: .bottom) {
                        if diffLines.isEmpty, selectedDiffFile != nil, diffLoaded {
                            emptyState("Binary file or no textual changes", icon: "doc", palette: p)
                        } else {
                        GeometryReader { geo in
                            ScrollView([.vertical, .horizontal], showsIndicators: false) {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(diffLines) { line in
                                        diffLineRow(line, palette: p)
                                    }
                                }
                                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
                                .padding(.vertical, 6)
                            }
                        }
                        }

                        if let toast = toastMessage {
                            Text(toast)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(p.textPrimary.swiftUIColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(p.surfaceSelected.swiftUIColor)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(p.accent.swiftUIColor.opacity(0.5), lineWidth: 1)
                                )
                                .cornerRadius(6)
                                .padding(.bottom, 10)
                                .transition(.opacity)
                        }
                    }
                }
            }
        } else {
            emptyState("Not a Git repository", icon: "folder.badge.questionmark", palette: p)
        }
    }

    private func statusColor(_ code: String, palette p: ThemeEngine.Palette) -> Color {
        if code.contains("D") { return p.diffDelFg.swiftUIColor }
        if code.contains("A") || code == "??" { return p.diffAddFg.swiftUIColor }
        return p.accent.swiftUIColor
    }

    private func injectWithToast(_ ref: String) {
        onInjectReference(ref)
        let msg = "Sent \(ref.trimmingCharacters(in: .whitespaces)) → terminal"
        withAnimation(.easeOut(duration: 0.15)) {
            toastMessage = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if toastMessage == msg {
                withAnimation(.easeIn(duration: 0.2)) {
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

        return HStack(spacing: 5) {
            Rectangle()
                .fill(isLineSelected ? p.accent.swiftUIColor : Color.clear)
                .frame(width: 2)

            Text(verbatim: lineNum.map(String.init) ?? "")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(isLineSelected ? p.accent.swiftUIColor : p.textMuted.swiftUIColor)
                .frame(width: 32, alignment: .trailing)

            Text(verbatim: prefix)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(fg.opacity(0.8))
                .frame(width: 8)

            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(fg)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .padding(.vertical, 1.5)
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
                HStack {
                    Text(url.lastPathComponent)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)
                    Spacer()
                    Button("Send @path") {
                        onInjectReference("@\(url.path) ")
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(p.accent.swiftUIColor)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                Rectangle().fill(p.hairlineBorder.swiftUIColor).frame(height: 1)

                NativeFilePreviewHost(url: url, palette: p)
            }
        } else {
            emptyState("Select a doc/image from Artifacts or Cmd+Click a path", icon: "doc.richtext", palette: p)
        }
    }

    @ViewBuilder
    private func artifactsContent(palette p: ThemeEngine.Palette) -> some View {
        if discoveredArtifacts.isEmpty {
            emptyState("No recent Markdown or image artifacts", icon: "sparkles.rectangle.stack", palette: p)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(discoveredArtifacts, id: \.path) { url in
                        Button {
                            previewURL = url
                            activeTab = .preview
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: iconForFile(url))
                                    .font(.system(size: 11))
                                    .foregroundColor(p.accent.swiftUIColor)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(url.lastPathComponent)
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundColor(p.textPrimary.swiftUIColor)
                                        .lineLimit(1)
                                    Text(url.deletingLastPathComponent().lastPathComponent)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(p.textMuted.swiftUIColor)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(p.surfaceHover.swiftUIColor.opacity(0.45))
                            .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
        }
    }

    private func emptyState(_ text: String, icon: String, palette p: ThemeEngine.Palette) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundColor(p.textMuted.swiftUIColor)
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(p.textMuted.swiftUIColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func refreshCurrentTab() {
        let cwd = activeCwd
        refreshInFlight = true
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let snap = GitInspectorService.loadRepoSnapshot(at: cwd)
            let artifacts = Self.scanRecentArtifacts(cwd: cwd)
            DispatchQueue.main.async {
                self.refreshInFlight = false
                self.lastRefreshEnd = Date()
                self.lastRefreshCost = self.lastRefreshEnd.timeIntervalSince(started)
                guard cwd == self.activeCwd else { return }
                if self.repoSnapshot != snap { self.repoSnapshot = snap }
                if self.discoveredArtifacts != artifacts { self.discoveredArtifacts = artifacts }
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

    private nonisolated static func scanRecentArtifacts(cwd: String) -> [URL] {
        let fm = FileManager.default
        let exts: Set<String> = ["md", "png", "jpg", "jpeg", "webp", "svg", "pdf"]
        var urls: [URL] = []

        // 1. Top-level & docs/ inside current workspace
        let searchRoots = [
            URL(fileURLWithPath: cwd),
            URL(fileURLWithPath: cwd).appendingPathComponent("docs"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/plans")
        ]

        for root in searchRoots {
            guard let items = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items where exts.contains(item.pathExtension.lowercased()) {
                urls.append(item)
            }
        }

        // 2. Recent agy CLI artifacts (~/.gemini/antigravity-cli/brain/*/*.md)
        let agyBrain = fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli/brain")
        if let sessions = try? fm.contentsOfDirectory(
            at: agyBrain,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let latestSessions = sessions
                .sorted { modDate($0) > modDate($1) }
                .prefix(4)
            for sessionDir in latestSessions {
                if let items = try? fm.contentsOfDirectory(at: sessionDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                    urls.append(contentsOf: items.filter { exts.contains($0.pathExtension.lowercased()) })
                }
            }
        }

        return urls
            .sorted { modDate($0) > modDate($1) }
            .prefix(25)
            .map { $0 }
    }

    private nonisolated static func modDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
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
                        let availW = max(80, geo.size.width - 24)
                        let availH = max(80, geo.size.height - 24)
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
                                    .padding(12)
                            }
                        }
                    }

                    Rectangle().fill(palette.hairlineBorder.swiftUIColor).frame(height: 1)
                    HStack(spacing: 8) {
                        Text(verbatim: "\(Int(nsImg.size.width))×\(Int(nsImg.size.height))")
                            .font(.system(size: 10, design: .monospaced))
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
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(palette.textSecondary.swiftUIColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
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
