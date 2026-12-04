import Foundation

/// The project's files, as a tree that loads a folder only when it is opened (a monorepo costs
/// what you look at, not what it holds).
///
/// The tree normally shows the project (repo root, else the pane's folder). Revealing a path
/// outside it (⌘-clicking `/tmp/…/screenshots` in an agent's output) re-roots the tree there
/// until "back to project".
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
    @Published var selected: URL? {
        // For prompts' {{file}}.
        didSet { WorkspaceStore.shared.selectedFileInFiles = selected }
    }
    /// Bumped when loaded folder contents change, so views that read `images(in:)` refresh.
    @Published private(set) var contentVersion = 0
    /// A revealed row the tree should scroll to once it is on screen and loaded.
    @Published var scrollTarget: String?
    private(set) var projectRoot: URL?
    private(set) var expanded: Set<String> = []
    private var children: [String: [Row]] = [:]
    private var generation = 0

    /// True while showing a revealed folder outside the project.
    var isAway: Bool { root != nil && root?.path != projectRoot?.path }

    /// The project to show; ignored while a revealed folder is up.
    func setProjectRoot(_ path: String) {
        let url = Self.canonical(URL(fileURLWithPath: path))
        guard url.path != projectRoot?.path || root == nil else { return }
        let wasHome = !isAway
        projectRoot = url
        // The project root can arrive after a reveal (git answers later than the pane's folder,
        // or the old pane's root was used): keep what was revealed open and selected in the new
        // root, coming home if it turns out to be inside the project after all.
        let keep = selected
        let keepIsInside = keep.map { Self.contains(url, $0) } ?? false
        guard wasHome || root == nil || keepIsInside else { return }
        switchRoot(to: url)
        if let keep, Self.contains(url, keep) { reveal(keep) }
    }

    func backToProject() {
        guard let projectRoot else { return }
        selected = nil
        switchRoot(to: projectRoot)
    }

    /// Shows `url` in the tree: its folders opened, it selected. A folder outside the current
    /// root becomes the root; a file's folder does.
    func reveal(_ url: URL) {
        let url = Self.canonical(url)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if let root, Self.contains(root, url) {
            // Already in view.
        } else if let projectRoot, Self.contains(projectRoot, url) {
            switchRoot(to: projectRoot)
        } else {
            switchRoot(to: isDir.boolValue ? url : url.deletingLastPathComponent())
        }
        guard let root else { return }
        // Open every folder from the root down to the target (a folder opens itself too).
        var folders: [String] = []
        var cursor = isDir.boolValue ? url : url.deletingLastPathComponent()
        while Self.contains(root, cursor), cursor.path != root.path {
            folders.append(cursor.path)
            cursor = cursor.deletingLastPathComponent()
        }
        expanded.formUnion(folders)
        selected = url.path == root.path ? nil : url
        scrollTarget = selected?.path
        let missing = ([root.path] + folders).filter { children[$0] == nil }
        if !missing.isEmpty { load(missing) }
        rebuild()
    }

    func toggle(_ row: Row) {
        guard row.isDirectory else { return }
        if expanded.remove(row.url.path) == nil {
            expanded.insert(row.url.path)
            if children[row.url.path] == nil { return load([row.url.path]) }
        }
        rebuild()
    }

    func setExpanded(_ row: Row, _ open: Bool) {
        guard row.isDirectory, expanded.contains(row.url.path) != open else { return }
        toggle(row)
    }

    /// ↑ / ↓ through the visible rows.
    func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        let current = selected.flatMap { sel in rows.firstIndex { $0.url.path == sel.path } }
        let next = current.map { min(max(0, $0 + delta), rows.count - 1) } ?? (delta > 0 ? 0 : rows.count - 1)
        selected = rows[next].url
    }

    /// ← on a closed folder or a file: up to the parent folder.
    func selectParent() {
        guard let selected, let root else { return }
        let parent = selected.deletingLastPathComponent()
        if parent.path != root.path, Self.contains(root, parent) { self.selected = parent }
    }

    var selectedRow: Row? {
        guard let selected else { return nil }
        return rows.first { $0.url.path == selected.path }
    }

    /// Images directly inside `folder`, in tree order (nil until the folder has been listed).
    func images(in folder: URL) -> [URL]? {
        children[folder.path].map { $0.filter { !$0.isDirectory && Self.isImage($0.url) }.map(\.url) }
    }

    /// Files next to `url`, for Quick Look's ← / →.
    func siblingFiles(of url: URL) -> [URL] {
        let files = (children[url.deletingLastPathComponent().path] ?? []).filter { !$0.isDirectory }.map(\.url)
        return files.isEmpty ? [url] : files
    }

    /// Re-reads the open folders (agents add and delete files behind our back).
    func refresh() {
        guard let root else { return }
        // Only folders on screen: an open folder inside a closed one isn't listed again.
        let visible = expanded.filter { folder in
            var cursor = URL(fileURLWithPath: folder).deletingLastPathComponent()
            while cursor.path.count > root.path.count {
                guard expanded.contains(cursor.path) else { return false }
                cursor = cursor.deletingLastPathComponent()
            }
            return true
        }
        load([root.path] + visible.sorted())
    }

    /// One spelling per file: `/tmp/x` and `/private/tmp/x` (git reports the latter, shells
    /// the former) must land on the same row.
    nonisolated static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    nonisolated static func isImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg"].contains(url.pathExtension.lowercased())
    }

    private static func contains(_ folder: URL, _ url: URL) -> Bool {
        let base = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        return url.path == folder.path || url.path.hasPrefix(base)
    }

    private func switchRoot(to url: URL) {
        guard url.path != root?.path else { return }
        root = url
        expanded = []
        children = [:]
        rows = []
        if let selected, !Self.contains(url, selected) { self.selected = nil }
        generation += 1
        load([url.path])
    }

    private func load(_ folders: [String]) {
        guard let root else { return }
        let gen = generation
        let rootDepth = root.pathComponents.count
        Task.detached(priority: .userInitiated) {
            // Listing and sorting (slow for big folders) stay off the main thread.
            var listed: [String: [Row]] = [:]
            for folder in folders {
                let depth = URL(fileURLWithPath: folder).pathComponents.count - rootDepth
                listed[folder] = Self.list(folder)
                    .map { Row(url: $0.key, depth: depth, isDirectory: $0.value) }
                    .sorted { a, b in
                        if a.isDirectory != b.isDirectory { return a.isDirectory }
                        return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
                    }
            }
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                var changed = false
                for (folder, rows) in listed {
                    if self.children[folder] != rows {
                        self.children[folder] = rows
                        changed = true
                    }
                }
                if changed { self.contentVersion &+= 1 }
                if changed || self.rows.isEmpty { self.rebuild() }
            }
        }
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
            out[item.standardizedFileURL] = (values?.isDirectory ?? false) && !(values?.isPackage ?? false)
        }
        return out
    }

    nonisolated private static let hidden: Set<String> = [".git", ".DS_Store"]
}
