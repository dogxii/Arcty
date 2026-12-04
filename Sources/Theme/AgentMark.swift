import AppKit
import SwiftUI

/// Agent avatars: a small tile per agent CLI, so "which one is Claude, which one is Codex" reads at
/// a glance in the sidebar, pane headers, palette, top bar and notifications.
///
/// Sources, first match wins:
/// 1. the user's own icon in `customIconsDirectory`,
/// 2. the official logo bundled in `Resources/AgentIcons` (lobe-icons, see NOTICE.md) on a tile,
/// 3. a geometric mark drawn in code (e.g. `swift run` without the app bundle).
enum AgentMark {
    /// How a bundled logo sits on its tile.
    enum LogoStyle {
        /// The logo is an app-icon-style square already: fill the tile.
        case full
        /// Colored logo at `scale` of the tile.
        case color(CGFloat)
        /// Single-color logo painted in `tint` at `scale` of the tile.
        case mono(CGFloat, NSColor)
    }

    struct LogoSpec {
        let top: NSColor
        let bottom: NSColor
        let style: LogoStyle
        /// The brand's signature color (hover glows, chips).
        let accent: NSColor
        var isLightTile: Bool { (top.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.8 }
    }

    static func logoSpec(_ agent: AgentCLI) -> LogoSpec {
        func c(_ hex: String) -> NSColor { NSColor(hex: hex) ?? .gray }
        switch agent {
        case .claude: return LogoSpec(top: c("#34322E"), bottom: c("#1F1E1C"), style: .color(0.80), accent: c("#D97757"))
        case .codex: return LogoSpec(top: c("#FFFFFF"), bottom: c("#F1F1F6"), style: .full, accent: c("#7A6BFF"))
        case .gemini: return LogoSpec(top: c("#1E1F24"), bottom: c("#131418"), style: .full, accent: c("#4E8CF7"))
        case .opencode: return LogoSpec(top: c("#2A2A2E"), bottom: c("#111113"), style: .mono(0.60, .white), accent: c("#A1A1AA"))
        case .agy: return LogoSpec(top: c("#FFFFFF"), bottom: c("#EDF1F7"), style: .color(0.72), accent: c("#3B82F6"))
        case .copilot: return LogoSpec(top: c("#2A303A"), bottom: c("#0D1117"), style: .mono(0.70, .white), accent: c("#8957E5"))
        case .cursor: return LogoSpec(top: c("#2A2A30"), bottom: c("#0B0B0D"), style: .mono(0.62, .white), accent: c("#A1A1AA"))
        case .amp: return LogoSpec(top: c("#FFFFFF"), bottom: c("#F4EFED"), style: .color(0.66), accent: c("#F34E3F"))
        case .none: return LogoSpec(top: c("#4A4A52"), bottom: c("#2C2C33"), style: .full, accent: c("#8E8E93"))
        }
    }

    /// Bump when the artwork changes so cached notification PNGs are redrawn.
    private static let markVersion = 2

    /// Dev aid: every avatar at real sizes on dark and light chrome, written as a PNG.
    @MainActor
    static func writeContactSheet(to url: URL) {
        let agents = AgentCLI.launchable
        let sizes: [CGFloat] = [14, 18, 24, 40, 64]
        let cellW: CGFloat = 96, rowH: CGFloat = 84, scale: CGFloat = 2
        let w = cellW * CGFloat(agents.count), h = rowH * 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        (NSColor(hex: "#16161A") ?? .black).setFill(); NSRect(x: 0, y: rowH, width: w, height: rowH).fill()
        (NSColor(hex: "#F4F4F7") ?? .white).setFill(); NSRect(x: 0, y: 0, width: w, height: rowH).fill()
        for (i, agent) in agents.enumerated() {
            for row in 0..<2 {
                var x = CGFloat(i) * cellW + 6
                let y0 = CGFloat(row) * rowH + 10
                for size in sizes.prefix(3) {
                    image(agent, size: size).draw(in: NSRect(x: x, y: y0, width: size, height: size))
                    x += size + 4
                }
                image(agent, size: 40).draw(in: NSRect(x: CGFloat(i) * cellW + 28, y: y0 + 30, width: 40, height: 40))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    @MainActor private static var bundledCache: [AgentCLI: NSImage?] = [:]

    @MainActor
    static func bundledLogo(_ agent: AgentCLI) -> NSImage? {
        if let hit = bundledCache[agent] { return hit }
        let image = Bundle.main.url(forResource: agent.rawValue, withExtension: "svg", subdirectory: "AgentIcons")
            .flatMap { NSImage(contentsOf: $0) }
        bundledCache[agent] = image
        return image
    }

    struct Brand {
        let top: NSColor
        let bottom: NSColor
        let glyph: NSColor
    }

    static func brand(_ agent: AgentCLI) -> Brand {
        func c(_ hex: String) -> NSColor { NSColor(hex: hex) ?? .gray }
        switch agent {
        case .claude: return Brand(top: c("#E58C6B"), bottom: c("#C8613F"), glyph: .white)
        case .codex: return Brand(top: c("#2E2E33"), bottom: c("#0B0B0D"), glyph: .white)
        case .gemini: return Brand(top: c("#4B8DFF"), bottom: c("#A66CF0"), glyph: .white)
        case .opencode: return Brand(top: c("#FAF8F4"), bottom: c("#E4DFD6"), glyph: c("#18181B"))
        case .agy: return Brand(top: c("#3FA2FF"), bottom: c("#2F5BEA"), glyph: .white)
        case .copilot: return Brand(top: c("#8A5CF6"), bottom: c("#5B2BC9"), glyph: .white)
        case .cursor: return Brand(top: c("#3A3A44"), bottom: c("#16161C"), glyph: c("#EDEDF2"))
        case .amp: return Brand(top: c("#3EDBC4"), bottom: c("#0E9F8E"), glyph: .white)
        case .none: return Brand(top: c("#4A4A52"), bottom: c("#2C2C33"), glyph: c("#D8D8DE"))
        }
    }

    /// Brand color for accents next to the avatar (e.g. tints).
    static func tint(_ agent: AgentCLI) -> NSColor {
        logoSpec(agent).accent
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// Your own icons win: put `claude.png` (or .svg / .pdf; named after the agent: claude, codex,
    /// gemini, opencode, agy, copilot, cursor, amp) in this folder and restart Arcty.
    static var customIconsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Arcty/AgentIcons", isDirectory: true)
    }

    @MainActor private static var customCache: [AgentCLI: NSImage?] = [:]

    @MainActor
    static func customImage(_ agent: AgentCLI) -> NSImage? {
        if let hit = customCache[agent] { return hit }
        var found: NSImage?
        for ext in ["svg", "pdf", "png", "icns", "jpg"] {
            let url = customIconsDirectory.appendingPathComponent("\(agent.rawValue).\(ext)")
            if FileManager.default.fileExists(atPath: url.path), let img = NSImage(contentsOf: url) {
                found = img
                break
            }
        }
        customCache[agent] = found
        return found
    }

    /// Resolution-independent image (redrawn at the backing scale it's displayed at).
    @MainActor
    static func image(_ agent: AgentCLI, size: CGFloat) -> NSImage {
        let key = "\(agent.rawValue)-\(size)"
        if let hit = cache[key] { return hit }
        let custom = customImage(agent)
        let logo = bundledLogo(agent)
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            AgentMark.draw(agent, in: rect, custom: custom, logo: logo)
            return true
        }
        cache[key] = img
        return img
    }

    /// PNG for notification attachments.
    @MainActor
    static func pngURL(_ agent: AgentCLI) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arcty-agent-marks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(agent.rawValue)-\(markVersion).png")
        if FileManager.default.fileExists(atPath: url.path) { return url }  // callers copy it before attaching
        let px = 128
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(agent, in: CGRect(x: 0, y: 0, width: px, height: px), custom: customImage(agent), logo: bundledLogo(agent))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        try? data.write(to: url)
        return url
    }

    // MARK: Drawing

    static func draw(_ agent: AgentCLI, in rect: CGRect, custom: NSImage? = nil, logo: NSImage? = nil) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let s = min(rect.width, rect.height)
        let tile = CGRect(x: rect.midX - s / 2, y: rect.midY - s / 2, width: s, height: s)
        if let custom {
            // User-supplied icon, shown as-is inside the same rounded tile.
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: tile, cornerWidth: s * 0.27, cornerHeight: s * 0.27, transform: nil))
            ctx.clip()
            custom.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
            ctx.restoreGState()
            return
        }
        if let logo {
            drawLogoTile(agent, logo: logo, tile: tile, ctx: ctx)
            return
        }
        let b = brand(agent)
        let path = CGPath(roundedRect: tile, cornerWidth: s * 0.27, cornerHeight: s * 0.27, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: space, colors: [b.top.cgColor, b.bottom.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
        }
        // Soft top light.
        if let gloss = CGGradient(colorsSpace: space, colors: [NSColor.white.withAlphaComponent(0.16).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gloss, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.midY), options: [])
        }
        ctx.restoreGState()

        // Contact ring keeps dark tiles visible on dark chrome.
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 0.25, dy: 0.25), cornerWidth: s * 0.27, cornerHeight: s * 0.27, transform: nil))
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(agent == .opencode ? 0 : 0.14).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: tile.minX, y: tile.minY)
        ctx.setFillColor(b.glyph.cgColor)
        ctx.setStrokeColor(b.glyph.cgColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        drawGlyph(agent, ctx: ctx, s: s)
        ctx.restoreGState()
    }

    private static func drawLogoTile(_ agent: AgentCLI, logo: NSImage, tile: CGRect, ctx: CGContext) {
        let spec = logoSpec(agent)
        let s = tile.width
        let radius = s * 0.27
        let path = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        if let grad = CGGradient(colorsSpace: space, colors: [spec.top.cgColor, spec.bottom.cgColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        }
        switch spec.style {
        case .full:
            logo.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1)
        case .color(let scale):
            logo.draw(in: centered(tile, scale), from: .zero, operation: .sourceOver, fraction: 1)
        case .mono(let scale, let tint):
            let r = centered(tile, scale)
            ctx.beginTransparencyLayer(in: r, auxiliaryInfo: nil)
            logo.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            ctx.setBlendMode(.sourceIn)
            ctx.setFillColor(tint.cgColor)
            ctx.fill(r)
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()

        // Contact ring: keeps dark tiles visible on dark chrome and white tiles on light chrome.
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 0.25, dy: 0.25), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setStrokeColor((spec.isLightTile ? NSColor.black.withAlphaComponent(0.10) : NSColor.white.withAlphaComponent(0.14)).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func centered(_ tile: CGRect, _ scale: CGFloat) -> CGRect {
        let side = tile.width * scale
        return CGRect(x: tile.midX - side / 2, y: tile.midY - side / 2, width: side, height: side)
    }

    private static func drawGlyph(_ agent: AgentCLI, ctx: CGContext, s: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        switch agent {
        case .claude:
            // Sunburst: twelve rounded rays, alternating length.
            ctx.setLineWidth(s * 0.08)
            for i in 0..<12 {
                let a = CGFloat(i) * .pi / 6 + .pi / 12
                let r1 = s * 0.07
                let r2 = s * (i % 2 == 0 ? 0.33 : 0.25)
                ctx.move(to: CGPoint(x: s / 2 + cos(a) * r1, y: s / 2 + sin(a) * r1))
                ctx.addLine(to: CGPoint(x: s / 2 + cos(a) * r2, y: s / 2 + sin(a) * r2))
            }
            ctx.strokePath()
        case .codex, .none:
            // Prompt: ">_"
            ctx.setLineWidth(s * 0.085)
            ctx.move(to: p(0.28, 0.66))
            ctx.addLine(to: p(0.45, 0.50))
            ctx.addLine(to: p(0.28, 0.34))
            ctx.move(to: p(0.53, 0.33))
            ctx.addLine(to: p(0.72, 0.33))
            ctx.strokePath()
        case .gemini:
            // Four-point sparkle with concave sides.
            let c = p(0.5, 0.5)
            ctx.move(to: p(0.5, 0.84))
            ctx.addQuadCurve(to: p(0.84, 0.5), control: c)
            ctx.addQuadCurve(to: p(0.5, 0.16), control: c)
            ctx.addQuadCurve(to: p(0.16, 0.5), control: c)
            ctx.addQuadCurve(to: p(0.5, 0.84), control: c)
            ctx.fillPath()
        case .opencode:
            // Open block: a square frame with a filled cursor block inside.
            ctx.setLineWidth(s * 0.08)
            ctx.addPath(CGPath(roundedRect: CGRect(x: s * 0.27, y: s * 0.27, width: s * 0.46, height: s * 0.46),
                               cornerWidth: s * 0.05, cornerHeight: s * 0.05, transform: nil))
            ctx.strokePath()
            ctx.fill(CGRect(x: s * 0.42, y: s * 0.36, width: s * 0.16, height: s * 0.20))
        case .agy:
            // Lift-off: two stacked chevrons pointing up.
            ctx.setLineWidth(s * 0.085)
            ctx.move(to: p(0.30, 0.44)); ctx.addLine(to: p(0.50, 0.64)); ctx.addLine(to: p(0.70, 0.44))
            ctx.move(to: p(0.34, 0.28)); ctx.addLine(to: p(0.50, 0.44)); ctx.addLine(to: p(0.66, 0.28))
            ctx.strokePath()
        case .copilot:
            // Goggles.
            let w = s * 0.25, h = s * 0.22, y = s * 0.40
            ctx.addPath(CGPath(roundedRect: CGRect(x: s * 0.20, y: y, width: w, height: h), cornerWidth: s * 0.08, cornerHeight: s * 0.08, transform: nil))
            ctx.addPath(CGPath(roundedRect: CGRect(x: s * 0.55, y: y, width: w, height: h), cornerWidth: s * 0.08, cornerHeight: s * 0.08, transform: nil))
            ctx.fillPath()
            ctx.setLineWidth(s * 0.06)
            ctx.move(to: p(0.42, 0.53)); ctx.addLine(to: p(0.58, 0.53))
            ctx.move(to: p(0.34, 0.27)); ctx.addLine(to: p(0.66, 0.27))
            ctx.strokePath()
        case .cursor:
            // Isometric cube outline.
            ctx.setLineWidth(s * 0.065)
            let top = p(0.5, 0.80), ur = p(0.76, 0.65), lr = p(0.76, 0.35), bot = p(0.5, 0.20), ll = p(0.24, 0.35), ul = p(0.24, 0.65), mid = p(0.5, 0.50)
            ctx.addLines(between: [top, ur, lr, bot, ll, ul, top])
            ctx.move(to: ul); ctx.addLine(to: mid); ctx.addLine(to: ur)
            ctx.move(to: mid); ctx.addLine(to: bot)
            ctx.strokePath()
        case .amp:
            // Bold "A" chevron with a crossbar.
            ctx.setLineWidth(s * 0.09)
            ctx.move(to: p(0.28, 0.24)); ctx.addLine(to: p(0.50, 0.76)); ctx.addLine(to: p(0.72, 0.24))
            ctx.move(to: p(0.37, 0.42)); ctx.addLine(to: p(0.63, 0.42))
            ctx.strokePath()
        }
    }
}

/// Avatar with live status, drawn with Core Animation so spinners and pulses cost the app no CPU:
/// - working: a bright arc chases around the tile
/// - waiting: amber ring that breathes
/// - finished: a blue check badge pops in
/// - busy (plain command running): thin gray ring
@MainActor
final class AgentAvatarView: NSView {
    private let tileLayer = CALayer()
    private let ringLayer = CAShapeLayer()
    private let badgeLayer = CAShapeLayer()
    private let checkLayer = CAShapeLayer()
    private(set) var agent: AgentCLI = .none
    private(set) var activity: PaneActivity = .idle
    private var palette: ThemeEngine.Palette = .defaultDark
    let tileSize: CGFloat

    /// Room around the tile for the ring.
    static let ringInset: CGFloat = 3

    init(tileSize: CGFloat) {
        self.tileSize = tileSize
        Self.created += 1
        super.init(frame: NSRect(x: 0, y: 0, width: tileSize + Self.ringInset * 2, height: tileSize + Self.ringInset * 2))
        wantsLayer = true
        layer?.masksToBounds = false
        ringLayer.fillColor = nil
        ringLayer.lineCap = .round
        badgeLayer.lineWidth = 1.5
        checkLayer.fillColor = nil
        checkLayer.strokeColor = NSColor.white.cgColor
        checkLayer.lineCap = .round
        checkLayer.lineJoin = .round
        layer?.addSublayer(ringLayer)
        layer?.addSublayer(tileLayer)
        layer?.addSublayer(badgeLayer)
        badgeLayer.addSublayer(checkLayer)
        // Selector-based: unregistered automatically when the view goes away.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged), name: Motion.didChange, object: nil)
    }

    /// Debug counters: avatars made, and status animations (re)started.
    nonisolated(unsafe) static var created = 0
    nonisolated(unsafe) static var animationStarts = 0

    /// Debug: what the bug looks like, a ring whose animation is gone.
    func dropAnimationForTesting() { ringLayer.removeAllAnimations() }

    /// The status animation is on the layer (debug checks).
    var isAnimatingStatus: Bool {
        ringLayer.animation(forKey: "chase") != nil || ringLayer.animation(forKey: "pulse") != nil
    }

    @objc private func displayOptionsChanged() {
        updateStatus(animated: false)
    }

    // VoiceOver: "Claude, needs you".
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? {
        let name = agent == .none ? "Terminal" : agent.displayName
        return activity.statusWord.map { "\(name), \($0)" } ?? name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: tileSize + Self.ringInset * 2, height: tileSize + Self.ringInset * 2)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(agent: AgentCLI, activity: PaneActivity, palette: ThemeEngine.Palette, chrome: NSColor? = nil) {
        let agentChanged = agent != self.agent || tileLayer.contents == nil
        let activityChanged = activity != self.activity
        let paletteChanged = palette != self.palette
        self.agent = agent
        self.activity = activity
        self.palette = palette
        badgeLayer.strokeColor = (chrome ?? palette.surfaceBase).cgColor
        if agentChanged { updateTile() }
        if activityChanged || agentChanged || paletteChanged { updateStatus(animated: activityChanged) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateTile()
    }

    private func updateTile() {
        let scale = window?.backingScaleFactor ?? 2
        let image = AgentMark.image(agent, size: tileSize)
        tileLayer.contents = image.layerContents(forContentsScale: scale)
        tileLayer.contentsScale = scale
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = Self.ringInset
        let tile = CGRect(x: (bounds.width - tileSize) / 2, y: (bounds.height - tileSize) / 2, width: tileSize, height: tileSize)
        tileLayer.frame = tile
        let ringRect = tile.insetBy(dx: -inset + 0.75, dy: -inset + 0.75)
        let radius = tileSize * 0.27 + inset - 0.75
        ringLayer.frame = bounds
        ringLayer.path = CGPath(roundedRect: ringRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let d = max(8, round(tileSize * 0.5))
        badgeLayer.frame = CGRect(x: tile.maxX - d * 0.62, y: tile.minY - d * 0.38, width: d, height: d)
        badgeLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: d, height: d), transform: nil)
        let cp = CGMutablePath()
        cp.move(to: CGPoint(x: d * 0.28, y: d * 0.52))
        cp.addLine(to: CGPoint(x: d * 0.44, y: d * 0.36))
        cp.addLine(to: CGPoint(x: d * 0.72, y: d * 0.66))
        checkLayer.frame = badgeLayer.bounds
        checkLayer.path = cp
        checkLayer.lineWidth = max(1.2, d * 0.13)
        CATransaction.commit()
        if ringLayer.animation(forKey: "chase") == nil, activity == .working, !Motion.reduced { updateStatus(animated: false) }
    }

    private func perimeter() -> CGFloat {
        let side = tileSize + Self.ringInset * 2 - 1.5
        return side * 4 * 0.92
    }

    // MARK: Keeping the animation alive

    /// Avatars that should be animating. Something outside the status (AppKit, the window
    /// server) can drop a layer's animation while the status stays "working", leaving a still
    /// arc: a check every 1.5 s puts it back, seamlessly thanks to `lockToClock`.
    private static let animated = NSHashTable<AgentAvatarView>.weakObjects()
    private static var healTimer: Timer?

    private func watchAnimation() {
        let wants = (activity == .working || activity == .waiting) && !Motion.reduced
        if wants { Self.animated.add(self) } else { Self.animated.remove(self) }
        guard wants, Self.healTimer == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                for view in Self.animated.allObjects where view.window != nil && !view.isAnimatingStatus {
                    view.updateStatus(animated: false)
                    ActivityLog.record("ring healed: \(view.agent.rawValue) \(view.activity) window visible=\(view.window?.isVisible == true)"
                        + " occluded=\(view.window?.occlusionState.contains(.visible) == false) app active=\(NSApp.isActive)"
                        + " key=\(view.window?.isKeyWindow == true)")
                }
                if Self.animated.allObjects.isEmpty {
                    Self.healTimer?.invalidate()
                    Self.healTimer = nil
                }
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        Self.healTimer = timer
    }

    /// Starts a looping animation where the shared clock says it is, not at its beginning: a
    /// ring whose status is set again (or whose view is made again) keeps turning instead of
    /// jumping back, which a status refreshed every second made look frozen. Every ring on
    /// screen turns in step, too.
    private func lockToClock(_ animation: CABasicAnimation, period: CFTimeInterval) {
        let now = CACurrentMediaTime()
        animation.beginTime = ringLayer.convertTime(now, from: nil) - now.truncatingRemainder(dividingBy: period)
    }

    private func updateStatus(animated: Bool) {
        defer { watchAnimation() }
        ringLayer.removeAllAnimations()
        ringLayer.opacity = 1
        ringLayer.lineDashPattern = nil
        switch activity {
        case .working:
            ringLayer.strokeColor = palette.greenRunning.cgColor
            ringLayer.lineWidth = 1.75
            let len = perimeter()
            if Motion.reduced {
                // Still: a dashed ring (waiting is solid), so the two differ without motion or colour.
                ringLayer.lineDashPattern = [NSNumber(value: Double(len * 0.06)), NSNumber(value: Double(len * 0.04))]
                break
            }
            ringLayer.lineDashPattern = [NSNumber(value: Double(len * 0.3)), NSNumber(value: Double(len * 0.7))]
            let chase = CABasicAnimation(keyPath: "lineDashPhase")
            chase.fromValue = 0
            chase.toValue = -len
            chase.duration = 1.3
            chase.repeatCount = .infinity
            lockToClock(chase, period: chase.duration)
            ringLayer.add(chase, forKey: "chase")
            Self.animationStarts += 1
        case .waiting:
            ringLayer.strokeColor = palette.amberWaiting.cgColor
            ringLayer.lineWidth = Motion.reduced ? 2.25 : 1.75
            if Motion.reduced { break }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.25
            pulse.duration = 0.85
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            lockToClock(pulse, period: pulse.duration * 2)
            ringLayer.add(pulse, forKey: "pulse")
        case .busy:
            ringLayer.strokeColor = palette.textMuted.withAlphaComponent(0.6).cgColor
            ringLayer.lineWidth = 1
        case .idle, .finished:
            ringLayer.strokeColor = NSColor.clear.cgColor
        }

        let showBadge = activity == .finished
        badgeLayer.fillColor = palette.accent.cgColor
        if showBadge, animated, !Motion.reduced, badgeLayer.isHidden || badgeLayer.opacity == 0 {
            badgeLayer.isHidden = false
            badgeLayer.opacity = 1
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.2
            pop.toValue = 1
            pop.damping = 11
            pop.initialVelocity = 6
            pop.duration = pop.settlingDuration
            badgeLayer.add(pop, forKey: "pop")
        } else {
            badgeLayer.isHidden = !showBadge
        }
    }
}

/// SwiftUI wrapper for `AgentAvatarView`.
struct AgentAvatar: NSViewRepresentable {
    let agent: AgentCLI
    var activity: PaneActivity = .idle
    let size: CGFloat
    let palette: ThemeEngine.Palette
    /// Color behind the avatar (outlines the status badge).
    var chrome: NSColor?

    func makeNSView(context: Context) -> AgentAvatarView {
        AgentAvatarView(tileSize: size)
    }

    func updateNSView(_ view: AgentAvatarView, context: Context) {
        view.configure(agent: agent, activity: activity, palette: palette, chrome: chrome)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AgentAvatarView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

/// Static avatar (no status) for lists and stacks.
struct AgentGlyph: View {
    let agent: AgentCLI
    let size: CGFloat

    var body: some View {
        Image(nsImage: AgentMark.image(agent, size: size))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}
