import AppKit
import SwiftUI

/// The Files tab: the tree on top, what's selected underneath, so browsing never leaves the
/// tree. A file shows its preview; a folder with images shows them all as a grid. ↑ / ↓ move
/// through the tree (the preview follows), ← / → close and open folders, Space is Quick Look,
/// a double-click opens the file in its own app.
///
/// Files git sees as changed are tinted like the Changes tab, and their folders carry a dot, so
/// "what did the agent touch?" is visible at a glance.
struct FileTreeView: View {
    @ObservedObject var model: FileTreeModel
    let palette: ThemeEngine.Palette
    /// Repo-relative path → git status ("M", "A", "??"…), from the Changes tab's snapshot.
    let changes: [String: String]
    let repoRoot: String?
    let onSendToAgent: (URL) -> Void

    @FocusState private var treeFocused: Bool
    @AppStorage("filesTreeFraction") private var treeFraction: Double = 0.42
    @State private var dragStartFraction: Double?
    /// "1440 × 900" for the previewed image, read off the main thread: (path, label).
    @State private var imageSize: (path: String, label: String)?
    private static let rowHeight: CGFloat = 28

    private enum Detail {
        case file(URL)
        case images(folder: URL, [URL])
    }

    /// What the lower half shows, if anything.
    private var detail: Detail? {
        _ = model.contentVersion
        if let selected = model.selected {
            let isDirectory = model.selectedRow?.isDirectory
                ?? ((try? selected.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false)
            if !isDirectory { return .file(selected) }
            if let images = model.images(in: selected), !images.isEmpty { return .images(folder: selected, images) }
            return nil
        }
        // A revealed folder with nothing selected: its images, if it has any.
        if model.isAway, let root = model.root, let images = model.images(in: root), !images.isEmpty {
            return .images(folder: root, images)
        }
        return nil
    }

    var body: some View {
        let p = palette
        VStack(spacing: 0) {
            if let root = model.root { header(root, palette: p) }
            GeometryReader { geo in
                let detail = detail
                // A short tree hugs its rows instead of leaving a gap above the preview.
                let rowsHeight = CGFloat(model.rows.count) * Self.rowHeight + DS.Space.md
                VStack(spacing: 0) {
                    tree(palette: p)
                        .frame(height: detail == nil ? geo.size.height : min(rowsHeight, max(80, geo.size.height * treeFraction)))
                    if let detail {
                        divider(totalHeight: geo.size.height, palette: p)
                        detailView(detail, palette: p)
                            .frame(maxHeight: .infinity)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    // MARK: Header

    private func header(_ root: URL, palette p: ThemeEngine.Palette) -> some View {
        HStack(spacing: DS.Space.sm) {
            if model.isAway {
                Button {
                    withAnimation(DS.ease) { model.backToProject() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(GhostButtonStyle(palette: p))
                .help("Back to \(model.projectRoot?.lastPathComponent ?? "the project")")
                .accessibilityLabel("Back to project")
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundColor(p.textMuted.swiftUIColor)
            }
            Text(root.lastPathComponent)
                .font(DS.ui(DS.Text.body, .semibold))
                .foregroundColor(p.textPrimary.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(root.path)
            Spacer()
            iconButton("arrow.up.forward.app", help: "Show in Finder", palette: p) {
                NSWorkspace.shared.activateFileViewerSelecting([root])
            }
        }
        .padding(.horizontal, DS.Space.lg)
        .frame(height: 32)
    }

    // MARK: Tree

    private func tree(palette p: ThemeEngine.Palette) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.rows) { row in
                        rowView(row, palette: p).id(row.id)
                    }
                }
                .padding(.horizontal, DS.Space.xs)
                .padding(.bottom, DS.Space.md)
            }
            .onChange(of: model.selected) { _, url in
                guard let url else { return }
                withAnimation(DS.quickEase) { proxy.scrollTo(url.path) }
            }
            // A ⌘-clicked file: scroll to it once its row exists (the tree may still be loading,
            // or only just appearing).
            .onAppear { scrollToTarget(proxy) }
            .onChange(of: model.rows) { _, _ in scrollToTarget(proxy) }
            .onChange(of: model.scrollTarget) { _, _ in scrollToTarget(proxy) }
        }
        .focusable()
        .focused($treeFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
        .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
        .onKeyPress(.rightArrow) {
            if let row = model.selectedRow { withAnimation(DS.quickEase) { model.setExpanded(row, true) } }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard let row = model.selectedRow else { return .handled }
            if row.isDirectory, model.expanded.contains(row.id) {
                withAnimation(DS.quickEase) { model.setExpanded(row, false) }
            } else {
                model.selectParent()
            }
            return .handled
        }
        .onKeyPress(.space) { quickLookSelection(); return .handled }
        .onKeyPress(.return) {
            if let url = model.selected { NSWorkspace.shared.open(url) }
            return .handled
        }
    }

    private func rowView(_ row: FileTreeModel.Row, palette p: ThemeEngine.Palette) -> some View {
        let name = row.url.lastPathComponent
        let status = status(of: row)
        let isSelected = model.selected?.path == row.url.path
        let dimmed = name.hasPrefix(".")
        return HStack(spacing: DS.Space.sm) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundColor(p.textMuted.swiftUIColor)
                .rotationEffect(.degrees(model.expanded.contains(row.id) ? 90 : 0))
                .opacity(row.isDirectory ? 1 : 0)
                .frame(width: 10)
            Image(systemName: row.isDirectory ? "folder.fill" : Self.icon(for: row.url))
                .font(.system(size: 12))
                .foregroundColor(row.isDirectory ? p.textSecondary.swiftUIColor.opacity(0.8) : p.textMuted.swiftUIColor)
                .frame(width: 16)
            Text(name)
                .font(DS.ui(DS.Text.small))
                .foregroundColor(status.map { Self.color($0, palette: p) } ?? (dimmed ? p.textMuted.swiftUIColor : p.textPrimary.swiftUIColor))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: DS.Space.xs)
            if let status {
                if row.isDirectory {
                    Circle().fill(Self.color(status, palette: p)).frame(width: 6, height: 6)
                } else {
                    Text(status == "??" ? "U" : String(status.prefix(1)))
                        .font(DS.ui(DS.Text.caption, .semibold).monospaced())
                        .foregroundColor(Self.color(status, palette: p))
                }
            }
        }
        // Each level indents by one chevron + gap, so a child's chevron sits under its parent's icon.
        .padding(.leading, CGFloat(row.depth) * DS.Space.xl + DS.Space.md)
        .padding(.trailing, DS.Space.md)
        .frame(height: Self.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                .fill(isSelected ? (treeFocused ? p.surfaceSelected.swiftUIColor : p.surfaceHover.swiftUIColor) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { click(row) }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if !row.isDirectory { NSWorkspace.shared.open(row.url) }
        })
        .onDrag { NSItemProvider(object: row.url as NSURL) }
        .contextMenu {
            if !row.isDirectory {
                Button("Quick Look") { quickLook(row.url) }
            }
            Button("Send to Agent") { onSendToAgent(row.url) }
            Divider()
            Button("Open with Default App") { NSWorkspace.shared.open(row.url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.url.path, forType: .string)
            }
        }
        .help(row.url.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([name, row.isDirectory ? "folder" : nil, status.map(Self.statusWord)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { click(row) }
    }

    private func scrollToTarget(_ proxy: ScrollViewProxy) {
        guard let target = model.scrollTarget, model.rows.contains(where: { $0.id == target }) else { return }
        model.scrollTarget = nil
        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .center) }
    }

    private func click(_ row: FileTreeModel.Row) {
        treeFocused = true
        model.selected = row.url
        if row.isDirectory { withAnimation(DS.quickEase) { model.toggle(row) } }
    }

    // MARK: Detail

    private func divider(totalHeight: CGFloat, palette p: ThemeEngine.Palette) -> some View {
        Rectangle()
            .fill(p.hairlineBorder.swiftUIColor)
            .frame(height: 1)
            .padding(.vertical, DS.Space.xs)
            .contentShape(Rectangle())
            // set(), not push/pop: the divider can vanish under the pointer and never get the exit.
            .onHover { inside in (inside ? NSCursor.resizeUpDown : NSCursor.arrow).set() }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let start = dragStartFraction ?? treeFraction
                    dragStartFraction = start
                    treeFraction = min(0.8, max(0.15, start + value.translation.height / max(1, totalHeight)))
                }
                .onEnded { _ in dragStartFraction = nil })
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func detailView(_ detail: Detail, palette p: ThemeEngine.Palette) -> some View {
        switch detail {
        case .file(let url):
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.sm) {
                    Text(url.lastPathComponent)
                        .font(DS.ui(DS.Text.small, .semibold))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let size = imageSize, size.path == url.path {
                        Text(verbatim: size.label)
                            .font(DS.ui(DS.Text.caption).monospacedDigit())
                            .foregroundColor(p.textMuted.swiftUIColor)
                            .lineLimit(1)
                    }
                    Spacer(minLength: DS.Space.xs)
                    iconButton("at", help: "Send to Agent", palette: p) { onSendToAgent(url) }
                    iconButton("eye", help: "Quick Look (Space)", palette: p) { quickLook(url) }
                    iconButton("arrow.up.forward.app", help: "Open with Default App", palette: p) { NSWorkspace.shared.open(url) }
                }
                .padding(.horizontal, DS.Space.lg)
                .frame(height: 32)
                .task(id: url) {
                    let label = await Task.detached(priority: .utility) { FilePreviewView.pixelSize(of: url) }.value
                    imageSize = label.map { (url.path, $0) }
                }
                FilePreviewView(url: url, palette: p) { quickLook(url) }
            }
        case .images(let folder, let images):
            VStack(spacing: 0) {
                HStack(spacing: DS.Space.sm) {
                    Text(folder.lastPathComponent)
                        .font(DS.ui(DS.Text.small, .semibold))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)
                    Text(verbatim: images.count == 1 ? "1 image" : "\(images.count) images")
                        .font(DS.ui(DS.Text.caption))
                        .foregroundColor(p.textMuted.swiftUIColor)
                    Spacer(minLength: DS.Space.xs)
                    iconButton("eye", help: "Quick Look All (Space)", palette: p) { QuickLook.shared.toggle(images, at: 0) }
                }
                .padding(.horizontal, DS.Space.lg)
                .frame(height: 32)
                ImageGridView(images: images, palette: p, onSelect: { url in
                    treeFocused = true
                    model.reveal(url)
                }, onQuickLook: { url in
                    QuickLook.shared.toggle(images, at: images.firstIndex(of: url) ?? 0)
                })
            }
        }
    }

    private func iconButton(_ symbol: String, help: String, palette p: ThemeEngine.Palette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(GhostButtonStyle(palette: p))
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Quick Look

    private func quickLookSelection() {
        switch detail {
        case .file(let url): quickLook(url)
        case .images(_, let images): QuickLook.shared.toggle(images, at: 0)
        case nil: break
        }
    }

    /// The file and its neighbours, so ← / → in Quick Look keeps going through the folder.
    private func quickLook(_ url: URL) {
        let files = model.siblingFiles(of: url)
        QuickLook.shared.toggle(files, at: files.firstIndex { $0.path == url.path } ?? 0)
    }

    // MARK: Status

    /// A file's own status, or for a folder the status of anything changed inside it.
    private func status(of row: FileTreeModel.Row) -> String? {
        guard let repoRoot, !changes.isEmpty else { return nil }
        let prefix = repoRoot.hasSuffix("/") ? repoRoot : repoRoot + "/"
        guard row.url.path.hasPrefix(prefix) else { return nil }
        let rel = String(row.url.path.dropFirst(prefix.count))
        if !row.isDirectory { return changes[rel] }
        let folder = rel + "/"
        return changes.first(where: { $0.key.hasPrefix(folder) })?.value
    }

    static func color(_ code: String, palette p: ThemeEngine.Palette) -> Color {
        if code.contains("D") { return p.diffDelFg.swiftUIColor }
        if code.contains("A") || code == "??" { return p.diffAddFg.swiftUIColor }
        return p.amberWaiting.swiftUIColor
    }

    static func statusWord(_ code: String) -> String {
        if code == "??" { return "untracked" }
        if code.contains("D") { return "deleted" }
        if code.contains("A") { return "added" }
        return "modified"
    }

    static func icon(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "md", "txt", "rst": return "doc.text"
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic": return "photo"
        case "pdf": return "doc.richtext"
        case "json", "yml", "yaml", "toml", "plist", "xml": return "curlybraces"
        case "swift", "ts", "tsx", "js", "jsx", "py", "rs", "go", "rb", "java", "kt", "c", "h", "m", "cpp", "zig", "sh":
            return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}
