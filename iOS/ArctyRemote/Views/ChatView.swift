import ArctyRemoteKit
import SwiftUI

/// An agent's conversation as a chat, read from the transcript the agent keeps on the Mac.
/// The terminal is still where it runs: replies, menus and keys go there as before.
struct ChatView: View {
    let chat: RemoteChat?
    let agent: String
    let activity: RemoteActivity
    let showTerminal: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let chat, chat.found {
                        if chat.items.isEmpty {
                            Text("No messages yet.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                        }
                        let rows = ChatRow.group(chat.items)
                        ForEach(rows) { row in
                            row.view(pending: activity == .waiting && row.id == rows.last?.id)
                        }
                    } else if chat != nil {
                        ContentUnavailableView {
                            Label("No Conversation Yet", systemImage: "text.bubble")
                        } description: {
                            Text("It shows up here once \(AgentInfo.name(agent)) saves it, usually after your first message.")
                        } actions: {
                            Button("Show Terminal", action: showTerminal)
                        }
                        .padding(.top, 40)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                    }
                    if activity == .working, chat?.found == true {
                        WorkingDots().accessibilityLabel("\(AgentInfo.name(agent)) is working")
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat?.items.last?.id) {
                withAnimation(.snappy) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            }
            .onChange(of: activity) {
                withAnimation(.snappy) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            }
        }
        .background(Theme.background)
    }

    private static let bottom = "bottom"
}

/// A message, or a run of tool calls shown together.
private struct ChatRow: Identifiable {
    enum Kind {
        case message(RemoteChatItem)
        case tools([RemoteChatItem])
    }

    let id: String
    let kind: Kind

    static func group(_ items: [RemoteChatItem]) -> [ChatRow] {
        var rows: [ChatRow] = []
        var tools: [RemoteChatItem] = []
        func flush() {
            guard let first = tools.first else { return }
            rows.append(ChatRow(id: first.id, kind: .tools(tools)))
            tools = []
        }
        for item in items {
            if item.role == .tool {
                tools.append(item)
            } else {
                flush()
                rows.append(ChatRow(id: item.id, kind: .message(item)))
            }
        }
        flush()
        return rows
    }

    /// `pending`: the agent waits for an answer about this row (its last tool call).
    @ViewBuilder
    func view(pending: Bool) -> some View {
        switch kind {
        case .message(let item) where item.role == .user:
            UserBubble(text: item.text)
        case .message(let item) where item.role == .note:
            Text(item.text == "Interrupted" ? String(localized: "Interrupted") : item.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        case .message(let item):
            MarkdownView(text: item.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { CopyButton(text: item.text) }
        case .tools(let items):
            ToolRun(items: items, pending: pending)
        }
    }
}

private struct CopyButton: View {
    let text: String

    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
    }
}

private struct UserBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(.body)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contextMenu { CopyButton(text: text) }
        }
    }
}

// MARK: - Tool calls

/// A run of tool calls: the last few, the rest a tap away. While the agent waits for an answer,
/// the call it asks about stands out.
private struct ToolRun: View {
    let items: [RemoteChatItem]
    let pending: Bool
    @State private var expanded = false
    private static let shown = 3

    var body: some View {
        let hidden = expanded ? 0 : max(0, items.count - Self.shown)
        VStack(alignment: .leading, spacing: 0) {
            if hidden > 0 {
                Button { withAnimation(.snappy) { expanded = true } } label: {
                    Label("\(hidden) more steps", systemImage: "ellipsis")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            ForEach(items.suffix(items.count - hidden)) { item in
                ToolLine(item: item, pending: pending && item.id == items.last?.id)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ToolLine: View {
    let item: RemoteChatItem
    let pending: Bool

    private var call: RemoteToolCall { item.tool ?? RemoteToolCall(name: item.text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: ToolStyle.symbol(call.name))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(call.failed == true ? Color.red : pending ? Theme.waiting : Color.secondary)
                    .frame(width: 16)
                (Text(ToolStyle.label(call.name)).fontWeight(.semibold)
                    + Text(call.detail.map { "  " + $0 } ?? "").foregroundColor(.secondary))
                    .font(.footnote)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if let added = call.added, added > 0 {
                    Text("+\(added)").foregroundStyle(Theme.working)
                }
                if let removed = call.removed, removed > 0 {
                    Text("−\(removed)").foregroundStyle(Color.red)
                }
                if call.failed == true {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.red)
                        .accessibilityLabel("Failed")
                }
            }
            .font(.caption.monospacedDigit().weight(.medium))
            if pending {
                Text("Waiting for your answer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.waiting)
                    .padding(.leading, 24)
            }
        }
        .padding(.vertical, 7)
        .contextMenu { CopyButton(text: call.detail ?? item.text) }
    }
}

/// How tool calls look: an icon per kind of tool, and friendlier names for the shell.
enum ToolStyle {
    static func symbol(_ name: String) -> String {
        switch name {
        case "Bash", "Shell", "exec", "shell", "BashOutput", "KillShell": return "terminal"
        case "Read", "NotebookRead": return "doc.text"
        case "Edit", "MultiEdit", "Write", "NotebookEdit", "apply_patch": return "pencil"
        case "Grep", "Glob", "LS", "ToolSearch": return "magnifyingglass"
        case "WebFetch", "WebSearch": return "globe"
        case "Task", "Agent": return "person.2"
        case "TodoWrite", "TaskCreate", "TaskUpdate": return "checklist"
        default: return "wrench.and.screwdriver"
        }
    }

    static func label(_ name: String) -> String {
        switch name {
        case "Bash", "Shell", "exec", "shell": return String(localized: "Run")
        case "Read": return String(localized: "Read")
        case "Edit", "MultiEdit", "apply_patch": return String(localized: "Edit")
        case "Write": return String(localized: "Write")
        case "Grep", "Glob": return String(localized: "Search")
        case "WebFetch": return String(localized: "Fetch")
        case "WebSearch": return String(localized: "Web Search")
        case "TodoWrite": return String(localized: "Update To-dos")
        default: return name
        }
    }
}

private struct WorkingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 5) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(Theme.working)
                        .frame(width: 7, height: 7)
                        .opacity(i == step ? 1 : 0.3)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Markdown

/// Agent replies as Markdown: headings, lists, quotes, tables, code blocks and inline styles.
/// Enough of CommonMark for what agents write, drawn natively.
struct MarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
    }
}

private struct BlockView: View {
    let block: Markdown.Block

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(Markdown.inline(text))
                .font(level == 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(Markdown.inline(text))
                .font(.body)
                .tint(Theme.accent)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 14, alignment: .trailing)
                        Text(Markdown.inline(item.text))
                            .font(.body)
                            .tint(Theme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .quote(let text):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.secondary.opacity(0.5)).frame(width: 3)
                Text(Markdown.inline(text))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let language, let code):
            CodeBlock(language: language, code: code)
        case .table(let rows):
            TableBlock(rows: rows)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }
}

private struct CodeBlock: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .frame(minWidth: 32, minHeight: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(copied ? "Copied" : "Copy Code")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Columns as wide as their content up to a point; wide tables scroll sideways.
private struct TableBlock: View {
    let rows: [[String]]

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 {
                        // Spans the whole table: a line under the header, fainter between rows.
                        Rectangle()
                            .fill(Color.white.opacity(index == 1 ? 0.16 : 0.07))
                            .frame(height: 1)
                            .gridCellUnsizedAxes(.horizontal)
                    }
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            Text(Markdown.inline(column < row.count ? row[column] : ""))
                                .font(index == 0 ? .footnote.weight(.semibold) : .footnote)
                                .foregroundStyle(index == 0 ? .primary : .secondary)
                                .frame(maxWidth: 220, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                        }
                    }
                }
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

enum Markdown {
    enum Block: Equatable {
        case heading(Int, String)
        case paragraph(String)
        case list([ListItem])
        case quote(String)
        case code(String?, String)
        case table([[String]])
        case rule
    }

    struct ListItem: Equatable {
        var depth: Int
        var marker: String
        var text: String
    }

    static func blocks(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var paragraph: [String] = []
        var i = 0
        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(language.isEmpty ? nil : language, code.joined(separator: "\n")))
                i += 1
                continue
            }
            if trimmed.isEmpty {
                flush()
                i += 1
                continue
            }
            if let match = trimmed.firstMatch(of: /^(#{1,6})\s+(.+)$/) {
                flush()
                blocks.append(.heading(match.1.count, String(match.2)))
                i += 1
                continue
            }
            if trimmed.wholeMatch(of: /(\*\s*){3,}|(-\s*){3,}|(_\s*){3,}/) != nil {
                flush()
                blocks.append(.rule)
                i += 1
                continue
            }
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flush()
                var rows = [cells(trimmed)]
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[i].trimmingCharacters(in: .whitespaces)))
                    i += 1
                }
                blocks.append(.table(rows))
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                var quoted: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quoted.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            if listItem(line) != nil {
                flush()
                var items: [ListItem] = []
                while i < lines.count {
                    if let item = listItem(lines[i]) {
                        items.append(item)
                    } else if !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, lines[i].hasPrefix("  "), !items.isEmpty {
                        // A wrapped item continues on an indented line.
                        items[items.count - 1].text += " " + lines[i].trimmingCharacters(in: .whitespaces)
                    } else {
                        break
                    }
                    i += 1
                }
                blocks.append(.list(items))
                continue
            }
            paragraph.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    private static func listItem(_ line: String) -> ListItem? {
        guard let match = line.firstMatch(of: /^(\s*)([-*+]|\d{1,3}[.)])\s+(.*)$/) else { return nil }
        let marker = String(match.2)
        let bullet = ["-", "*", "+"].contains(marker)
        var text = String(match.3)
        // Task lists: - [ ] / - [x]
        var symbol = bullet ? "•" : marker
        if bullet, let task = text.firstMatch(of: /^\[([ xX])\]\s+(.*)$/) {
            symbol = task.1 == " " ? "○" : "✓"
            text = String(task.2)
        }
        return ListItem(depth: min(3, match.1.count / 2), marker: symbol, text: text)
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).wholeMatch(of: /\|?(\s*:?-{2,}:?\s*\|)+\s*(:?-{2,}:?\s*)?\|?/) != nil
    }

    private static func cells(_ line: String) -> [String] {
        var row = line
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Bold, italics, `code`, ~~strikethrough~~ and links; line breaks kept.
    static func inline(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}
