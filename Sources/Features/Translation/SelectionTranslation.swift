import AppKit
import ArctyRemoteKit
import SwiftUI
@preconcurrency import Translation

/// Translate Selection (⌃⌘T, or right-click): the selected output, translated on this Mac and
/// laid out like the original: paragraphs and lists read as text, tables stay tables, and
/// commands, code and paths come through untouched.
///
/// Display only: nothing is typed into the pane or sent anywhere, so the agent's context is
/// exactly what it was. Apple's on-device translation (macOS 15); languages download once.
@MainActor
enum SelectionTranslation {
    private static var popover: NSPopover?

    static var isAvailable: Bool {
        if #available(macOS 15, *) { return true }
        return false
    }

    /// Opens the translation of `text` beside `point` in `view`.
    static func show(_ text: String, in view: NSView, at point: NSPoint) {
        guard #available(macOS 15, *) else { return }
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let content = TranslationPopoverView(source: text) { [weak popover] in popover?.close() }
        popover.contentViewController = NSHostingController(rootView: content)
        // A popover is its own window, so it can point at the terminal's Metal view, which
        // can't hold subviews of its own.
        popover.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .maxY)
        self.popover = popover
    }

    static var isShown: Bool { popover?.isShown == true }
}

// MARK: - Popover

@available(macOS 15, *)
private struct TranslationPopoverView: View {
    let source: String
    let close: () -> Void

    @AppStorage("translationTarget") private var target = TranslationLanguage.defaultTarget
    @State private var blocks: [TerminalDocument.Block] = []
    @State private var translated: [String: String] = [:]
    @State private var configuration: TranslationSession.Configuration?
    @State private var phase: Phase = .translating
    @State private var showOriginal = false

    private enum Phase: Equatable { case translating, done, failed(String) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer
        }
        .frame(width: 480)
        .onAppear(perform: start)
        .onChange(of: target) { _, _ in start() }
        .translationTask(configuration) { session in
            await translate(with: session)
        }
        // esc closes, like any popover.
        .background(Button("", action: close).keyboardShortcut(.cancelAction).hidden())
    }

    // MARK: Blocks

    @ViewBuilder
    private func blockView(_ block: TerminalDocument.Block) -> some View {
        switch block {
        case .prose(let text, let heading):
            VStack(alignment: .leading, spacing: 3) {
                Text(translated[text] ?? text)
                    .font(.system(size: 13, weight: heading ? .semibold : .regular))
                    .textSelection(.enabled)
                original(text)
            }
        case .item(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(translated[text] ?? text).textSelection(.enabled)
                    original(text)
                }
            }
            .font(.system(size: 13))
            .padding(.leading, CGFloat(depth) * 14)
        case .verbatim(let lines):
            Text(lines.map(\.text).joined(separator: "\n"))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .table(let rows, let header):
            table(rows, header: header)
        case .rule:
            Divider()
        case .blank:
            Color.clear.frame(height: 2)
        }
    }

    @ViewBuilder
    private func original(_ text: String) -> some View {
        if showOriginal, let t = translated[text], t != text {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
    }

    private func table(_ rows: [[String]], header: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        cellView(cell, bold: header && index == 0)
                    }
                }
                if index < rows.count - 1 {
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    @ViewBuilder
    private func cellView(_ cell: String, bold: Bool) -> some View {
        if TerminalDocument.isProse(cell) {
            Text(translated[cell] ?? cell)
                .font(.system(size: 12, weight: bold ? .semibold : .regular))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(cell)
                .font(.system(size: 11.5, weight: bold ? .semibold : .regular, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            switch phase {
            case .translating:
                ProgressView().controlSize(.small)
                Text("Translating on this Mac…").foregroundStyle(.secondary)
            case .done:
                Image(systemName: "lock.fill").foregroundStyle(.tertiary)
                Text("On this Mac").foregroundStyle(.tertiary)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).foregroundStyle(.secondary).lineLimit(2)
                Button("Languages…", action: TranslationLanguage.openSettings)
            }
            Spacer(minLength: 0)
            Toggle("Original", isOn: $showOriginal)
                .toggleStyle(.button)
                .controlSize(.small)
                .disabled(translated.isEmpty)
            Menu {
                Picker("Translate to", selection: $target) {
                    ForEach(TranslationLanguage.targets, id: \.id) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(TranslationLanguage.name(of: target))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Button("Copy") { copy() }
                .controlSize(.small)
                .disabled(phase != .done)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: Translating

    /// Text that carries language: prose, items, and table cells that are sentences, unless
    /// already in the target script.
    private var units: [String] {
        var out: [String] = []
        for block in blocks {
            switch block {
            case .prose(let t, _): out.append(t)
            case .item(_, let t, _): out.append(t)
            case .table(let rows, _): out += rows.flatMap { $0 }.filter { TerminalDocument.isProse($0) }
            default: break
            }
        }
        var seen = Set<String>()
        return out.filter { !TranslationLanguage.isAlready(target, $0) && seen.insert($0).inserted }
    }

    private func start() {
        let lines = source.components(separatedBy: "\n").map {
            TerminalLine(runs: $0.isEmpty ? [] : [TerminalRun(text: $0, style: .plain)])
        }
        blocks = TerminalDocument.blocks(lines)
        translated = [:]
        guard !units.isEmpty else {
            phase = .done
            return
        }
        phase = .translating
        let config = TranslationSession.Configuration(source: Locale.Language(identifier: "en"), target: Locale.Language(identifier: target))
        if configuration?.target == config.target {
            configuration?.invalidate()
        } else {
            configuration = config
        }
    }

    private func translate(with session: TranslationSession) async {
        let pending = units
        let protected = pending.map(TranslationText.protect)
        do {
            try await session.prepareTranslation()
            var result: [String: String] = [:]
            for response in try await session.translations(from: Self.requests(protected.map(\.text))) {
                guard let id = response.clientIdentifier, let index = Int(id), pending.indices.contains(index) else { continue }
                // A placeholder the translator mangled: keep that line in the original.
                result[pending[index]] = TranslationText.restore(response.targetText, protected[index].tokens) ?? pending[index]
            }
            translated = result
            phase = .done
        } catch {
            phase = .failed(TranslationLanguage.message(for: error))
        }
    }

    /// Made outside the main actor, so they can be handed to the session.
    nonisolated private static func requests(_ texts: [String]) -> sending [TranslationSession.Request] {
        texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
    }

    /// The translation as plain text, in the original's shape (tables as Markdown).
    private func copy() {
        var out: [String] = []
        for block in blocks {
            switch block {
            case .prose(let t, _): out.append(translated[t] ?? t)
            case .item(let m, let t, let d): out.append(String(repeating: "  ", count: d) + m + " " + (translated[t] ?? t))
            case .verbatim(let lines): out += lines.map(\.text)
            case .table(let rows, let header):
                for (i, row) in rows.enumerated() {
                    out.append("| " + row.map { translated[$0] ?? $0 }.joined(separator: " | ") + " |")
                    if header, i == 0 { out.append("|" + row.map { _ in " --- |" }.joined()) }
                }
            case .rule: out.append("---")
            case .blank: out.append("")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
    }
}

// MARK: - Languages

enum TranslationLanguage {
    struct Target { let id: String; let name: String }

    static let targets: [Target] = [
        Target(id: "zh-Hans", name: "简体中文"),
        Target(id: "zh-Hant", name: "繁體中文"),
        Target(id: "ja", name: "日本語"),
        Target(id: "ko", name: "한국어")
    ]

    /// The first of the user's languages Arcty translates into, else Simplified Chinese.
    static var defaultTarget: String {
        for language in Locale.preferredLanguages {
            if language.hasPrefix("zh-Hant") || language.hasPrefix("zh-TW") || language.hasPrefix("zh-HK") { return "zh-Hant" }
            if language.hasPrefix("zh") { return "zh-Hans" }
            if language.hasPrefix("ja") { return "ja" }
            if language.hasPrefix("ko") { return "ko" }
        }
        return "zh-Hans"
    }

    static func name(of id: String) -> String {
        targets.first { $0.id == id }?.name ?? id
    }

    /// Already written in the target's script (Chinese stays Chinese).
    static func isAlready(_ target: String, _ text: String) -> Bool {
        let scalars = text.unicodeScalars
        let ranges: [ClosedRange<UInt32>]
        switch target {
        case "ja": ranges = [0x3040...0x30FF, 0x4E00...0x9FFF]
        case "ko": ranges = [0xAC00...0xD7A3]
        default: ranges = [0x4E00...0x9FFF]
        }
        let hits = scalars.filter { s in ranges.contains { $0.contains(s.value) } }.count
        return hits * 3 >= max(1, scalars.filter { !$0.properties.isWhitespace }.count)
    }

    @available(macOS 15, *)
    static func message(for error: Error) -> String {
        if TranslationError.unsupportedSourceLanguage ~= error || TranslationError.unsupportedTargetLanguage ~= error
            || TranslationError.unsupportedLanguagePairing ~= error {
            return "This language pair isn't supported."
        }
        return "Couldn't translate. The languages may still need downloading."
    }

    /// System Settings › General › Language & Region, where translation languages download.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
