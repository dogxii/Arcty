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
            HStack(spacing: DS.Space.sm) {
                Text("Prompt Composer")
                    .font(DS.ui(DS.Text.small, .semibold))
                    .foregroundColor(p.textPrimary.swiftUIColor)
                Image(systemName: "arrow.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(p.textMuted.swiftUIColor)
                Text(verbatim: targetLabel)
                    .font(DS.ui(DS.Text.small))
                    .foregroundColor(p.textSecondary.swiftUIColor)
                    .lineLimit(1)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(GhostButtonStyle(palette: p))
                .help("Close (Esc) — the draft is kept")
                .accessibilityLabel("Close Prompt Composer")
            }
            .padding(.horizontal, DS.Space.lg)
            .padding(.top, DS.Space.md)
            .padding(.bottom, DS.Space.sm)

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
                        .font(DS.code(DS.Text.small))
                        .foregroundColor(p.textMuted.swiftUIColor)
                        // Same origin as the text view's first glyph (see textContainerInset below).
                        .padding(.horizontal, DS.Space.lg)
                        .padding(.top, DS.Space.md)
                        .allowsHitTesting(false)
                }
            }
            .padding(DS.Space.xs)
            .background(
                RoundedRectangle(cornerRadius: DS.radiusMedium, style: .continuous)
                    .fill(p.field.swiftUIColor)
            )
            .padding(.horizontal, DS.Space.lg)

            HStack(spacing: DS.Space.md) {
                HStack(spacing: DS.Space.xs) {
                    KeyCap(text: "↩", palette: p)
                    Text("newline").font(DS.ui(DS.Text.caption)).foregroundColor(p.textMuted.swiftUIColor)
                    KeyCap(text: "⌘↩", palette: p).padding(.leading, DS.Space.sm)
                    Text("send").font(DS.ui(DS.Text.caption)).foregroundColor(p.textMuted.swiftUIColor)
                }
                Spacer()
                Button {
                    let content = draft
                    guard !content.isEmpty else { return }
                    onSend(content, false)
                    draft = ""
                } label: {
                    Text("Paste only")
                        .font(DS.ui(DS.Text.small, .medium))
                        .padding(.horizontal, DS.Space.lg)
                        .frame(height: 26)
                }
                .buttonStyle(GhostButtonStyle(palette: p, cornerRadius: DS.radiusSmall))
                .help("Insert into the terminal without pressing Return")

                Button {
                    let content = draft
                    guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    onSend(content, true)
                    draft = ""
                } label: {
                    Text("Send")
                        .font(DS.ui(DS.Text.small, .semibold))
                        .foregroundColor(p.onAccent.swiftUIColor)
                        .padding(.horizontal, DS.Space.xl)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: DS.radiusSmall, style: .continuous)
                                .fill(p.accent.swiftUIColor)
                        )
                        .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                }
                .buttonStyle(PressableStyle())
            }
            .padding(.horizontal, DS.Space.lg)
            .padding(.vertical, DS.Space.md)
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
        tv.font = NSFont.monospacedSystemFont(ofSize: DS.Text.small, weight: .regular)
        tv.textColor = palette.textPrimary
        tv.insertionPointColor = palette.accent
        tv.textContainerInset = NSSize(width: DS.Space.lg, height: DS.Space.md)
        tv.textContainer?.lineFragmentPadding = 0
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
