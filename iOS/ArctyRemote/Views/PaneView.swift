import ArctyRemoteKit
import SwiftUI

/// One pane: its live screen, one-tap answers to the menu it shows, the keys a phone lacks,
/// and a composer for replies.
struct PaneView: View {
    @ObservedObject var connection: MacConnection
    let paneID: String

    @State private var draft = ""
    @State private var sentTick = 0
    @FocusState private var composing: Bool
    @AppStorage("terminalFontSize") private var fontSize: Double = 12

    private var pane: RemotePane? { connection.state?.panes.first { $0.id == paneID } }
    private func parse() -> (lines: [TerminalLine], prompt: ScreenPrompt?) {
        let lines = connection.screens[paneID].map { TerminalText.parse($0.vt) } ?? []
        let prompt = pane?.agent.isEmpty == false ? ScreenChoices.detect(in: lines.map(\.text)) : nil
        return (lines, prompt)
    }

    var body: some View {
        let (lines, prompt) = parse()
        VStack(spacing: 0) {
            screen(lines)
            if let prompt {
                ChoicePanel(prompt: prompt) { choice in
                    connection.send("\(choice.number)", submit: false, to: paneID)
                    sentTick += 1
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            KeyBar { key in
                connection.press(key, in: paneID)
                sentTick += 1
            }
            composer
        }
        .background(Theme.terminalBackground)
        .animation(.snappy, value: prompt?.choices.count)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Bigger Text", systemImage: "textformat.size.larger") { fontSize = min(18, fontSize + 1) }
                    Button("Smaller Text", systemImage: "textformat.size.smaller") { fontSize = max(8, fontSize - 1) }
                } label: {
                    Image(systemName: "textformat.size")
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sentTick)
        .onAppear { connection.watch(paneID) }
        #if DEBUG
        .task {
            // Simulator testing: `ARCTY_DEBUG_PICK=<n>` taps choice n once the menu shows.
            guard let n = ProcessInfo.processInfo.environment["ARCTY_DEBUG_PICK"].flatMap(Int.init) else { return }
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                if let choice = parse().prompt?.choices.first(where: { $0.number == n }) {
                    connection.send("\(choice.number)", submit: false, to: paneID)
                    sentTick += 1
                    return
                }
            }
        }
        #endif
        .onDisappear { connection.watch(nil) }
        .overlay {
            if pane == nil, connection.state != nil {
                ContentUnavailableView("Tab closed", systemImage: "xmark.square", description: Text("This pane was closed on your Mac."))
                    .background(Theme.background)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let pane {
                AgentAvatar(agent: pane.agent, activity: pane.activity, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(pane.topic ?? pane.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(pane.activity == .idle ? pane.name : "\(pane.name) · \(pane.activity.label)")
                        .font(.caption2)
                        .foregroundStyle(pane.activity == .idle ? Color.secondary : pane.activity.tint)
                        .lineLimit(1)
                }
            }
        }
    }

    private func screen(_ lines: [TerminalLine]) -> some View {
        ScrollView {
            if lines.isEmpty {
                ProgressView().padding(.top, 80).frame(maxWidth: .infinity)
            } else {
                TerminalScreen(lines: lines, fontSize: fontSize)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .frame(maxHeight: .infinity)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($composing)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .submitLabel(.send)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 32))
                    .symbolRenderingMode(.hierarchical)
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private var placeholder: String {
        guard let pane, !pane.agent.isEmpty else { return "Type a command…" }
        return "Message \(AgentInfo.name(pane.agent))…"
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        connection.send(text, submit: true, to: paneID)
        draft = ""
        sentTick += 1
    }
}

/// The agent's menu as big buttons: "1. Yes" is one tap instead of arrow keys.
private struct ChoicePanel: View {
    let prompt: ScreenPrompt
    let pick: (ScreenChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let question = prompt.question {
                Text(question).font(.subheadline.weight(.semibold))
            }
            ForEach(prompt.choices) { choice in
                Button { pick(choice) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(choice.number)")
                            .font(.footnote.weight(.bold).monospacedDigit())
                            .frame(width: 22, height: 22)
                            .background(choice.selected ? Theme.accent : Color.white.opacity(0.12), in: Circle())
                        Text(choice.label)
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(choice.selected ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.waiting.opacity(0.5)).frame(height: 1) }
    }
}

/// Keys the iOS keyboard doesn't have.
private struct KeyBar: View {
    let press: (RemoteKey) -> Void

    private let keys: [(RemoteKey, String, String)] = [
        (.escape, "esc", "Escape"),
        (.interrupt, "⌃C", "Interrupt"),
        (.up, "↑", "Up"),
        (.down, "↓", "Down"),
        (.left, "←", "Left"),
        (.right, "→", "Right"),
        (.tab, "⇥", "Tab"),
        (.shiftTab, "⇧⇥", "Shift Tab"),
        (.backspace, "⌫", "Delete"),
        (.enter, "⏎", "Return")
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(keys, id: \.0) { key, label, name in
                    Button { press(key) } label: {
                        Text(label)
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .frame(minWidth: 40, minHeight: 32)
                            .padding(.horizontal, 4)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}
