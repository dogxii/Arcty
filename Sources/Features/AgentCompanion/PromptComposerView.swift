import AppKit
import SwiftUI

/// Native AppKit NSTextView-backed multi-line Prompt Composer Drawer (Cmd+E).
/// Fixes SwiftUI TextEditor's Esc/Cmd+Enter/auto-focus issues:
/// - Immediately focuses on open with smooth CJK IME support
/// - Enter inserts a normal newline
/// - Cmd+Enter sends bracketed paste + CR cleanly to active claude / agy / opencode CLI
/// - Esc immediately closes Composer and returns focus to the terminal
public struct PromptComposerView: View {
    @ObservedObject var theme: ThemeEngine
    @State private var draft: String = ""
    public var targetLabel: String
    public var onSend: (String, Bool) -> Void
    public var onDismiss: () -> Void
    /// Reports every edit so an unsent draft survives closing and reopening the Composer.
    public var onDraftChange: (String) -> Void

    public init(
        theme: ThemeEngine = .shared,
        initialDraft: String = "",
        targetLabel: String,
        onSend: @escaping (String, Bool) -> Void,
        onDismiss: @escaping () -> Void,
        onDraftChange: @escaping (String) -> Void = { _ in }
    ) {
        self.theme = theme
        self._draft = State(initialValue: initialDraft)
        self.targetLabel = targetLabel
        self.onSend = onSend
        self.onDismiss = onDismiss
        self.onDraftChange = onDraftChange
    }

    public var body: some View {
        let p = theme.palette
        VStack(spacing: 0) {
            Rectangle()
                .fill(p.hairlineBorder.swiftUIColor)
                .frame(height: 1)

            HStack(spacing: 8) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 10.5))
                    .foregroundColor(p.accent.swiftUIColor)
                Text(verbatim: "Composer → \(targetLabel)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                Spacer()
                Text("↩ Newline · ⌘↩ Send · Esc Close")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(p.textMuted.swiftUIColor)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 7)
            .padding(.bottom, 5)

            ZStack(alignment: .topLeading) {
                NativeComposerTextView(
                    text: $draft,
                    palette: p,
                    onSubmit: {
                        let content = draft
                        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        onSend(content, true)
                        draft = ""
                    },
                    onCancel: onDismiss
                )
                .frame(minHeight: 74, maxHeight: 110)

                if draft.isEmpty {
                    Text("Type a multi-line prompt or paste code blocks…")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .background(p.surfaceElevated.swiftUIColor)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(p.hairlineBorder.swiftUIColor, lineWidth: 1)
            )
            .cornerRadius(6)
            .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Spacer()
                Button("Paste Only") {
                    let content = draft
                    guard !content.isEmpty else { return }
                    onSend(content, false)
                    draft = ""
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(p.textSecondary.swiftUIColor)

                Button("Send ⌘↩") {
                    let content = draft
                    guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    onSend(content, true)
                    draft = ""
                }
                .buttonStyle(.borderedProminent)
                .tint(p.accent.swiftUIColor)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(p.surfaceBase.swiftUIColor)
        .onChange(of: draft) { _, newValue in onDraftChange(newValue) }
    }
}

private final class ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }

    override func keyDown(with event: NSEvent) {
        // Esc (keyCode 53) closes Composer
        if event.keyCode == 53 && !hasMarkedText() {
            onCancel?()
            return
        }
        // Cmd+Return (keyCode 36) sends prompt
        if event.keyCode == 36 && event.modifierFlags.contains(.command) && !hasMarkedText() {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}

private struct NativeComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let palette: ThemeEngine.Palette
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = ComposerNSTextView()
        tv.delegate = context.coordinator
        tv.onSubmit = onSubmit
        tv.onCancel = onCancel
        tv.drawsBackground = false
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        tv.textColor = palette.textPrimary
        tv.insertionPointColor = palette.accent
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.string = text

        scroll.documentView = tv
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? ComposerNSTextView else { return }
        if tv.string != text {
            tv.string = text
        }
        tv.textColor = palette.textPrimary
        tv.insertionPointColor = palette.accent
        tv.onSubmit = onSubmit
        tv.onCancel = onCancel
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: NativeComposerTextView
        init(_ parent: NativeComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}
