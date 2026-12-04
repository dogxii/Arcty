import AppKit
import ArctyRemoteKit
import SwiftUI
import Translation

/// Translate Selection (⌃⌘T, or right-click): the system's on-device translation popover over
/// the terminal, for a line of output you can't read. Nothing leaves the Mac.
@MainActor
enum SelectionTranslation {
    private static var host: NSView?

    static var isAvailable: Bool {
        if #available(macOS 14.4, *) { return true }
        return false
    }

    /// Shows the popover for `text` at `point` (in `view`'s coordinates).
    static func show(_ text: String, in view: NSView, at point: NSPoint) {
        guard #available(macOS 14.4, *) else { return }
        dismiss()
        let anchor = NSHostingView(rootView: TranslationAnchor(text: prepared(text)) { dismiss() })
        anchor.frame = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        view.addSubview(anchor)
        host = anchor
    }

    static func dismiss() {
        host?.removeFromSuperview()
        host = nil
    }

    /// Lines the terminal broke only because they were full become one sentence again; a
    /// translator given half-sentences translates halves.
    static func prepared(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n").map {
            TerminalLine(runs: $0.isEmpty ? [] : [TerminalRun(text: $0, style: .plain)])
        }
        return TerminalLayout.reflow(lines).map(\.text).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@available(macOS 14.4, *)
private struct TranslationAnchor: View {
    let text: String
    let onDone: () -> Void
    @State private var shown = false

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationPresentation(isPresented: $shown, text: text)
            // Presented once the anchor is on screen; closing it removes the anchor.
            .onAppear { shown = true }
            .onChange(of: shown) { _, isShown in if !isShown { onDone() } }
    }
}
