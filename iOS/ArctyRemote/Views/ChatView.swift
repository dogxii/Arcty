import ArctyRemoteKit
import SwiftUI

/// An agent's conversation as a chat, read from the transcript the agent keeps on the Mac.
/// The terminal is still where it runs: replies, menus and keys go there as before.
struct ChatView: View {
    let chat: RemoteChat?
    let agent: String
    let working: Bool
    let showTerminal: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let chat, chat.found {
                        if chat.items.isEmpty {
                            Text("No messages yet.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                        }
                        ForEach(ChatRow.group(chat.items)) { row in
                            row.view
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
                    if working, chat?.found == true {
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
            .onChange(of: working) {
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

    @ViewBuilder
    var view: some View {
        switch kind {
        case .message(let item) where item.role == .user:
            UserBubble(text: item.text)
        case .message(let item):
            AgentMessage(text: item.text)
        case .tools(let items):
            ToolRun(items: items)
        }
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
                .textSelection(.enabled)
        }
    }
}

/// The agent's reply: Markdown, with code blocks set apart.
private struct AgentMessage: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlocks.split(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let markdown):
                    Text(MarkdownBlocks.inline(markdown))
                        .font(.body)
                        .tint(Theme.accent)
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(.footnote, design: .monospaced))
                            .padding(12)
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Ran 5 steps": the last few tool calls, the rest a tap away.
private struct ToolRun: View {
    let items: [RemoteChatItem]
    @State private var expanded = false
    private static let shown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let hidden = expanded ? 0 : max(0, items.count - Self.shown)
            if hidden > 0 {
                Button { withAnimation(.snappy) { expanded = true } } label: {
                    Text("\(hidden) more steps").font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            ForEach(items.suffix(items.count - hidden)) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                    Text(item.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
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

/// Just enough Markdown for agent replies: fenced code blocks apart, the rest inline
/// (bold, italics, `code`, links) with headings made bold.
enum MarkdownBlocks {
    enum Block: Equatable {
        case text(String)
        case code(String)
    }

    static func split(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var prose: [Substring] = []
        var code: [Substring]?
        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { blocks.append(.text(joined)) }
            prose = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flushProse()
                    code = []
                }
            } else if code != nil {
                code!.append(line)
            } else {
                prose.append(line)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flushProse()
        return blocks
    }

    static func inline(_ markdown: String) -> AttributedString {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let range = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) else { return String(line) }
            return "**" + line[range.upperBound...] + "**"
        }
        let source = lines.joined(separator: "\n")
        return (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
    }
}
