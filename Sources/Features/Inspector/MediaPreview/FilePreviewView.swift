import AppKit
import ImageIO
import Quartz
import SwiftUI

/// One file, previewed natively and reloaded as agents rewrite it: images fit to the pane
/// (click for Quick Look), Markdown rendered, everything else through Quick Look.
///
/// Files are read and images decoded (downsampled) off the main thread, once per change of the
/// file, not on every render: the inspector re-renders whenever any pane's state changes.
struct FilePreviewView: View {
    let url: URL
    let palette: ThemeEngine.Palette
    var onQuickLook: () -> Void = {}

    private enum Content {
        case image(NSImage)
        case markdown(String)
        case other
    }

    private struct LoadKey: Equatable {
        let url: URL
        let version: Int
    }

    @State private var content: Content?
    @State private var loadedURL: URL?
    @State private var version = 0
    @State private var reloadScheduled = false
    @State private var watcher = FileChangeWatcher()

    var body: some View {
        Group {
            switch loadedURL == url ? content : nil {
            case .image(let image):
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .padding(DS.Space.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onQuickLook)
                    .help("Click or press Space for Quick Look")
            case .markdown(let text):
                MarkdownBlockView(markdown: text, palette: palette)
            case .other:
                QuickLookRepresentable(url: url)
            case nil:
                Color.clear
            }
        }
        .task(id: LoadKey(url: url, version: version)) {
            let target = url
            let loaded = await Task.detached(priority: .userInitiated) { Self.load(target) }.value
            guard !Task.isCancelled else { return }
            content = loaded
            loadedURL = target
        }
        .onAppear(perform: startWatching)
        .onChange(of: url) { _, _ in startWatching() }
        .onDisappear { watcher.stop() }
    }

    /// Agents often save by writing a new file and renaming it over the old one, which ends the
    /// watch on the old inode: every change re-arms the watch on whatever is at the path now.
    /// Bursts of events collapse into one reload.
    private func startWatching() {
        watcher.watch(url: url) {
            DispatchQueue.main.async {
                guard !reloadScheduled else { return }
                reloadScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    reloadScheduled = false
                    version &+= 1
                    startWatching()
                }
            }
        }
    }

    nonisolated private static func load(_ url: URL) -> Content {
        if FileTreeModel.isImage(url), let image = downsampled(url) { return .image(image) }
        if url.pathExtension.lowercased() == "md", let text = try? String(contentsOf: url, encoding: .utf8) {
            return .markdown(text)
        }
        return .other
    }

    /// At most 2560 px on the long side (plenty for the inspector; Quick Look has the original),
    /// at the image's own point size so a 2× screenshot shows at 1×, not doubled.
    nonisolated private static func downsampled(_ url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return NSImage(contentsOf: url) // SVG
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let dpi = (props[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
        let scale = 72 / dpi
        let oriented = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 // rotated 90°
        let size = NSSize(width: Double(oriented ? h : w) * scale, height: Double(oriented ? w : h) * scale)
        return NSImage(cgImage: cg, size: size)
    }

    /// "1440 × 900" for images, nil otherwise; read from the header, not the pixels.
    nonisolated static func pixelSize(of url: URL) -> String? {
        guard FileTreeModel.isImage(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return "\(w) × \(h)"
    }
}

/// Every image in a folder at once: what you want after an agent says "screenshots are in out/".
struct ImageGridView: View {
    let images: [URL]
    let palette: ThemeEngine.Palette
    let onSelect: (URL) -> Void
    let onQuickLook: (URL) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: DS.Space.md)], spacing: DS.Space.md) {
                ForEach(images, id: \.path) { url in
                    VStack(spacing: DS.Space.xs) {
                        Thumbnail(url: url, palette: palette)
                            .frame(height: 88)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                                    .fill(palette.surfaceHover.swiftUIColor)
                            )
                        Text(url.lastPathComponent)
                            .font(DS.ui(DS.Text.caption))
                            .foregroundColor(palette.textSecondary.swiftUIColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(url) }
                    .simultaneousGesture(TapGesture(count: 2).onEnded { onQuickLook(url) })
                    .help(url.lastPathComponent)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(url.lastPathComponent)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onSelect(url) }
                }
            }
            .padding(DS.Space.lg)
        }
    }
}

/// Downsampled off the main thread and cached; a new file at the same path gets a new thumbnail.
private struct Thumbnail: View {
    let url: URL
    let palette: ThemeEngine.Palette
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(DS.Space.xs)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 16))
                    .foregroundColor(palette.textMuted.swiftUIColor)
            }
        }
        .task(id: Self.key(url)) {
            let key = Self.key(url)
            if let cached = Self.cache.object(forKey: key as NSString) { image = cached; return }
            let made = await Task.detached(priority: .utility) { Self.make(url) }.value
            if let made { Self.cache.setObject(made, forKey: key as NSString) }
            image = made
        }
    }

    private static let cache = NSCache<NSString, NSImage>()

    private static func key(_ url: URL) -> String {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return url.path + "@" + String(date?.timeIntervalSince1970 ?? 0)
    }

    nonisolated private static func make(_ url: URL) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320
        ]
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSImage(contentsOf: url) // SVG
    }
}

struct QuickLookRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if (nsView.previewItem as? NSURL) as URL? != url { nsView.previewItem = url as NSURL }
    }
}

/// The system Quick Look panel over a set of files: full size, zoom, ← / → between them.
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLook()
    /// Read by the panel's callbacks, whatever thread they come on; only replaced while the
    /// panel is closed.
    nonisolated(unsafe) private var items: [URL] = []

    /// Opens on `items[index]`; a second press closes it, like Finder.
    func toggle(_ items: [URL], at index: Int) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        self.items = items
        // The main window takes control of the panel as it opens (beginPreviewPanelControl).
        panel.makeKeyAndOrderFront(nil)
        if panel.dataSource == nil { panel.dataSource = self } // no controller in the chain
        panel.reloadData()
        panel.currentPreviewItemIndex = max(0, min(index, items.count - 1))
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] as NSURL : nil
    }
}
