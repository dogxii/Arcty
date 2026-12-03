import AppKit
import ImageIO
import Quartz
import SwiftUI

/// One file, previewed natively and reloaded as agents rewrite it: images fit to the pane
/// (click for Quick Look), Markdown rendered, everything else through Quick Look.
struct FilePreviewView: View {
    let url: URL
    let palette: ThemeEngine.Palette
    var onQuickLook: () -> Void = {}

    @State private var reloadToken = UUID()
    @State private var watcher = FileChangeWatcher()

    var body: some View {
        let ext = url.pathExtension.lowercased()
        Group {
            if FileTreeModel.isImage(url), let image = NSImage(contentsOf: url) {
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
            } else if ext == "md", let text = try? String(contentsOf: url, encoding: .utf8) {
                MarkdownBlockView(markdown: text, palette: palette)
            } else {
                QuickLookRepresentable(url: url)
            }
        }
        .id(reloadToken)
        .onAppear(perform: startWatching)
        .onChange(of: url) { _, _ in startWatching() }
        .onDisappear { watcher.stop() }
    }

    private func startWatching() {
        watcher.watch(url: url) {
            DispatchQueue.main.async { reloadToken = UUID() }
        }
    }

    /// "1440 × 900" for images, nil otherwise; read from the header, not the pixels.
    static func pixelSize(of url: URL) -> String? {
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
    private var items: [URL] = []

    /// Opens on `items[index]`; a second press closes it, like Finder.
    func toggle(_ items: [URL], at index: Int) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        self.items = items
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = max(0, min(index, items.count - 1))
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { items[index] as NSURL }
    }
}
