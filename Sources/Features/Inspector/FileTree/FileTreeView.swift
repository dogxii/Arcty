import AppKit
import SwiftUI

/// The project's files, as a tree that loads a folder only when it is opened (a monorepo costs
/// what you look at, not what it holds). Files git sees as changed are tinted like the Changes
/// tab, and their folders carry a dot, so "what did the agent touch?" is visible at a glance.
@MainActor
final class FileTreeModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        let url: URL
        let depth: Int
        let isDirectory: Bool
        var id: String { url.path }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var root: URL?
    private(set) var expanded: Set<String> = []
    private var children: [String: [Row]] = [:]
    private var generation = 0

    /// Shows `path`'s tree; keeps what's open when it's the same root.
    func setRoot(_ path: String) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url != root else { return }
        root = url
        expanded = []
        children = [:]
        rows = []
        generation += 1
        load([url.path])
    }

    func toggle(_ row: Row) {
        guard row.isDirectory else { return }
        if expanded.remove(row.url.path) == nil {
            expanded.insert(row.url.path)
            if children[row.url.path] == nil { return load([row.url.path]) }
        }
        rebuild()
    }

    /// Re-reads the open folders (agents add and delete files behind our back).
    func refresh() {
        guard let root else { return }
        load([root.path] + expanded.sorted())
    }

    private func load(_ folders: [String]) {
        let gen = generation
        Task.detached(priority: .userInitiated) {
            var listed: [String: [URL: Bool]] = [:]
            for folder in folders { listed[folder] = Self.list(folder) }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                var changed = false
                for (folder, entries) in listed {
                    let depth = self.depth(of: folder)
                    let rows = entries
                        .map { Row(url: $0.key, depth: depth, isDirectory: $0.value) }
                        .sorted { a, b in
                            if a.isDirectory != b.isDirectory { return a.isDirectory }
                            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
                        }
                    if self.children[folder] != rows {
                        self.children[folder] = rows
                        changed = true
                    }
                }
                if changed || self.rows.isEmpty { self.rebuild() }
            }
        }
    }

    private func depth(of folder: String) -> Int {
        guard let root else { return 0 }
        return URL(fileURLWithPath: folder).pathComponents.count - root.pathComponents.count
    }

    private func rebuild() {
        guard let root else { return }
        var out: [Row] = []
        func add(_ folder: String) {
            for row in children[folder] ?? [] {
                out.append(row)
                if row.isDirectory, expanded.contains(row.url.path) { add(row.url.path) }
            }
        }
        add(root.path)
        if out != rows { rows = out }
    }

    /// One folder's entries: name → is a directory. Skips only what nobody browses.
    nonisolated private static func list(_ folder: String) -> [URL: Bool] {
        let url = URL(fileURLWithPath: folder)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else { return [:] }
        var out: [URL: Bool] = [:]
        for item in items where !hidden.contains(item.lastPathComponent) {
            let values = try? item.resourceValues(forKeys: Set(keys))
            out[item] = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
        }
        return out
    }

    nonisolated private static let hidden: Set<String> = [".git", ".DS_Store"]
}

struct FileTreeView: View {
    @ObservedObject var model: FileTreeModel
    let palette: ThemeEngine.Palette
    /// Repo-relative path → git status ("M", "A", "??"…), from the Changes tab's snapshot.
    let changes: [String: String]
    let repoRoot: String?
    let onOpen: (URL) -> Void
    let onSendToAgent: (URL) -> Void

    @State private var selected: String?

    var body: some View {
        let p = palette
        VStack(spacing: 0) {
            if let root = model.root {
                HStack(spacing: DS.Space.sm) {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundColor(p.textMuted.swiftUIColor)
                    Text(root.lastPathComponent)
                        .font(DS.ui(DS.Text.small, .semibold))
                        .foregroundColor(p.textPrimary.swiftUIColor)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([root])
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(GhostButtonStyle(palette: p))
                    .help("Show in Finder")
                    .accessibilityLabel("Show in Finder")
                }
                .padding(.horizontal, DS.Space.lg)
                .frame(height: 32)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.rows) { row in
                        rowView(row, palette: p)
                    }
                }
                .padding(.horizontal, DS.Space.xs)
                .padding(.bottom, DS.Space.md)
            }
        }
    }

    private func rowView(_ row: FileTreeModel.Row, palette p: ThemeEngine.Palette) -> some View {
        let name = row.url.lastPathComponent
        let status = status(of: row)
        let isSelected = selected == row.id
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
                    Circle().fill(Self.color(status, palette: p)).frame(width: 5, height: 5)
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
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                .fill(isSelected ? p.surfaceSelected.swiftUIColor : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selected = row.id
            if row.isDirectory {
                withAnimation(DS.quickEase) { model.toggle(row) }
            } else {
                onOpen(row.url)
            }
        }
        .onDrag { NSItemProvider(object: row.url as NSURL) }
        .contextMenu {
            if !row.isDirectory {
                Button("Preview") { onOpen(row.url) }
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
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap(row) }
    }

    private func onTap(_ row: FileTreeModel.Row) {
        if row.isDirectory { model.toggle(row) } else { onOpen(row.url) }
    }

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
