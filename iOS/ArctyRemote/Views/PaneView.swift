import ArctyRemoteKit
import PhotosUI
import SwiftUI

/// One pane: its live screen, one-tap answers to the menu it shows, the keys a phone lacks,
/// and a composer for replies.
struct PaneView: View {
    @ObservedObject var connection: MacConnection
    let paneID: String

    /// The screen revision an answer was sent for: the menu stays disabled until the agent reacts,
    /// so a second tap can't type a stray digit into whatever comes next.
    @State private var answeredRevision: Int?
    @State private var sentTick = 0
    @State private var failedTick = 0
    @FocusState private var composing: Bool
    @AppStorage("terminalFontSize") private var fontSize: Double = 12
    /// Agents whose conversation the Mac can read open as a chat, unless the terminal was picked.
    @AppStorage("preferChat") private var preferChat = true
    /// Follows Dynamic Type: the chosen terminal size grows with the system text size.
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var pane: RemotePane? { connection.state?.panes.first { $0.id == paneID } }
    private var screen: PaneScreen? { connection.screens[paneID] }
    private var prompt: ScreenPrompt? { pane?.agent.isEmpty == false ? screen?.prompt : nil }
    private var online: Bool { connection.canSend }
    private var palette: TerminalPalette { TerminalPalette(connection.state?.theme) }
    private var chatAvailable: Bool {
        connection.features.contains(RemoteFeature.chat) && ["claude", "codex"].contains(pane?.agent ?? "")
    }
    private var showingChat: Bool { chatAvailable && preferChat }
    /// Width the terminal text has, for separators drawn across it.
    @State private var screenWidth: CGFloat = 360

    var body: some View {
        let prompt = self.prompt
        VStack(spacing: 0) {
            if showingChat {
                ChatView(chat: connection.chats[paneID], agent: pane?.agent ?? "", activity: pane?.activity ?? .idle) {
                    preferChat = false
                }
                if pane?.activity == .working, prompt == nil, !composing {
                    StopBar { if connection.press(.escape, in: paneID) { sentTick += 1 } else { failedTick += 1 } }
                        .disabled(!online)
                }
            } else {
                screenView
            }
            if let prompt, !composing {
                ChoicePanel(prompt: prompt, maxHeight: verticalSizeClass == .compact ? 120 : 300) { choice in
                    guard connection.send("\(choice.number)", submit: false, to: paneID) else { return failedTick += 1 }
                    answeredRevision = screen?.revision
                    sentTick += 1
                }
                .disabled(!online || answeredRevision == screen?.revision)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !showingChat {
                KeyBar { key in
                    if connection.press(key, in: paneID) { sentTick += 1 } else { failedTick += 1 }
                }
                .disabled(!online)
            }
            Composer(placeholder: placeholder, focused: $composing, sendImage: { data in
                let sent = connection.sendImage(data, to: paneID)
                if sent { sentTick += 1 } else { failedTick += 1 }
                return sent
            }) { text in
                let sent = connection.send(text, submit: true, to: paneID)
                if sent { sentTick += 1 } else { failedTick += 1 }
                return sent
            }
        }
        .background(showingChat ? Theme.background : palette.background)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !online, pane != nil { OfflineStrip(connection: connection) }
        }
        .overlay(alignment: .top) { NoticeToast(connection: connection) }
        .animation(.snappy, value: prompt?.choices.count)
        .animation(.snappy, value: composing)
        .animation(.snappy, value: online)
        .navigationBarTitleDisplayMode(.inline)
        // Solid bar: terminal text scrolling under a translucent title is hard to read.
        .toolbarBackground(showingChat ? Theme.background : palette.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            if chatAvailable {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        preferChat.toggle()
                    } label: {
                        Image(systemName: showingChat ? "terminal" : "text.bubble")
                    }
                    .accessibilityLabel(showingChat ? "Show Terminal" : "Show Chat")
                }
            }
            if !showingChat {
                ToolbarItem(placement: .topBarTrailing) {
                    textSizeMenu
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sentTick)
        .sensoryFeedback(.error, trigger: failedTick)
        .onAppear {
            connection.watch(paneID)
            if showingChat { connection.watchChat(paneID) }
        }
        .onDisappear {
            connection.unwatch(paneID)
            connection.unwatchChat(paneID)
        }
        // Done while you watch it here: nothing left to tell you about.
        .onChange(of: pane?.activity) { _, activity in
            if activity == .finished, UIApplication.shared.applicationState == .active { connection.seen(paneID) }
        }
        .onChange(of: showingChat) { _, chat in
            if chat { connection.watchChat(paneID) } else { connection.unwatchChat(paneID) }
        }
        .onChange(of: prompt?.choices.map(\.label)) { _, labels in
            guard labels != nil, let pane else { return }
            AccessibilityNotification.Announcement(String(localized: "\(AgentInfo.name(pane.agent)) is asking: \(prompt?.question ?? String(localized: "choose an option"))")).post()
        }
        #if DEBUG
        .task {
            // Simulator testing: `ARCTY_DEBUG_INPUT=<text>` types it (control characters too).
            guard let text = ProcessInfo.processInfo.environment["ARCTY_DEBUG_INPUT"] else { return }
            try? await Task.sleep(for: .seconds(2))
            connection.send(text, submit: false, to: paneID)
        }
        .task {
            // Simulator testing: `ARCTY_DEBUG_IMAGE=<path>` sends that picture as if picked.
            guard let path = ProcessInfo.processInfo.environment["ARCTY_DEBUG_IMAGE"],
                  let data = FileManager.default.contents(atPath: path) else { return }
            try? await Task.sleep(for: .seconds(2))
            if let jpeg = PhotoPreparation.jpeg(from: data) { _ = connection.sendImage(jpeg, to: paneID) }
        }
        .task {
            // Simulator testing: `ARCTY_DEBUG_PICK=<n>` taps choice n once the menu shows.
            guard let n = ProcessInfo.processInfo.environment["ARCTY_DEBUG_PICK"].flatMap(Int.init) else { return }
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                if let choice = self.prompt?.choices.first(where: { $0.number == n }) {
                    connection.send("\(choice.number)", submit: false, to: paneID)
                    answeredRevision = screen?.revision
                    sentTick += 1
                    return
                }
            }
        }
        #endif
        .overlay {
            if pane == nil, connection.state != nil {
                ContentUnavailableView("Pane Closed", systemImage: "xmark.square",
                                       description: Text("It was closed on your Mac. Go back to see your other agents."))
                    .background(Theme.background)
            }
        }
    }

    private var textSizeMenu: some View {
        Menu {
            Button("Larger Text", systemImage: "textformat.size.larger") { fontSize = min(18, fontSize + 1) }
            Button("Smaller Text", systemImage: "textformat.size.smaller") { fontSize = max(8, fontSize - 1) }
        } label: {
            Image(systemName: "textformat.size")
        }
        .accessibilityLabel("Text Size")
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let pane {
                AgentAvatar(agent: pane.agent, activity: pane.activity, size: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(pane.topic ?? pane.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(pane.activity == .idle ? pane.name : "\(pane.name) · \(pane.activity.label)")
                        .font(.caption2)
                        .foregroundStyle(pane.activity == .idle ? Color.secondary : pane.activity.tint)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var screenView: some View {
        ScrollView {
            if let screen {
                TerminalScreen(
                    lines: screen.display,
                    fontSize: terminalSize,
                    palette: palette,
                    // One short: a separator that comes out a hair too wide wraps a stray dash.
                    columns: Int((screenWidth - 24) / (terminalSize * TerminalScreen.advance)) - 1
                )
                    .equatable()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else if online {
                ProgressView().padding(.top, 80).frame(maxWidth: .infinity)
            }
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { screenWidth = $0 }
    }

    private var terminalSize: CGFloat {
        CGFloat(fontSize) * min(1.8, max(1, bodySize / 17))
    }

    private var placeholder: String {
        guard let pane, !pane.agent.isEmpty else { return String(localized: "Type a command…") }
        return String(localized: "Message \(AgentInfo.name(pane.agent))…")
    }
}

/// Reply field. Owns its own text, so typing doesn't redraw the screen above it.
private struct Composer: View {
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    /// A photo for the agent (JPEG); false when offline.
    let sendImage: (Data) -> Bool
    /// Sends; false when offline, and the text stays for another try.
    let send: (String) -> Bool

    @State private var draft = ""
    @State private var photo: PhotosPickerItem?
    @State private var preparingPhoto = false
    @ScaledMetric(relativeTo: .body) private var sendSize: CGFloat = 32
    @ScaledMetric(relativeTo: .body) private var attachSize: CGFloat = 22

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            // The Mac saves the photo and pastes its path, which agents attach as an image.
            PhotosPicker(selection: $photo, matching: .images) {
                Group {
                    if preparingPhoto {
                        ProgressView()
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: attachSize))
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(preparingPhoto)
            .accessibilityLabel("Attach Photo")
            .onChange(of: photo) { _, item in
                guard let item else { return }
                preparingPhoto = true
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    let jpeg = await Task.detached(priority: .userInitiated) { data.flatMap(PhotoPreparation.jpeg) }.value
                    if let jpeg { _ = sendImage(jpeg) }
                    preparingPhoto = false
                    photo = nil
                }
            }
            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused(focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.control, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .submitLabel(.send)
                .onSubmit(submit)
                .onChange(of: draft) { old, new in
                    // A multi-line field inserts Return instead of submitting: a typed Return sends.
                    if new.hasSuffix("\n"), new.count == old.count + 1 {
                        draft = String(new.dropLast())
                        submit()
                    }
                }
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: sendSize))
                    .symbolRenderingMode(.hierarchical)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(trimmed.isEmpty)
            .accessibilityLabel("Send")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background(.bar)
    }

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit() {
        let text = trimmed
        guard !text.isEmpty else { return }
        if send(text) { draft = "" }
    }
}

/// While the agent works, in the chat: stops it (Esc, as on the Mac).
private struct StopBar: View {
    let stop: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: stop) {
                Label("Stop", systemImage: "stop.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.control, in: Capsule())
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            Spacer()
        }
        .background(Theme.background)
    }
}

/// Shown over a pane while the Mac is out of reach: input is off, so nothing is silently lost.
private struct OfflineStrip: View {
    @ObservedObject var connection: MacConnection

    var body: some View {
        HStack(spacing: 8) {
            if connection.status == .connecting {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "wifi.slash")
            }
            Text(connection.status == .connecting ? String(localized: "Reconnecting to \(connection.macName)…") : String(localized: "Offline — replies are off until \(connection.macName) is back."))
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(Theme.waiting)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Theme.card)
        .transition(.move(edge: .top).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }
}

/// The Mac's error for the last action ("That pane is gone."), for a few seconds.
struct NoticeToast: View {
    @ObservedObject var connection: MacConnection

    var body: some View {
        Group {
            if let notice = connection.notice {
                Label(notice, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Theme.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.waiting.opacity(0.5), lineWidth: 1))
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(3))
                        connection.notice = nil
                    }
            }
        }
        .animation(.snappy, value: connection.notice)
    }
}

/// The agent's menu as big buttons: "1. Yes" is one tap instead of arrow keys.
private struct ChoicePanel: View {
    let prompt: ScreenPrompt
    let maxHeight: CGFloat
    let pick: (ScreenChoice) -> Void
    @State private var contentHeight: CGFloat = 0
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let question = prompt.question {
                    Text(question)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(prompt.choices) { choice in
                    Button { pick(choice) } label: { row(choice) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Option \(choice.number), \(choice.label)")
                        .accessibilityAddTraits(choice.selected ? .isSelected : [])
                }
            }
            .padding(12)
            .background(GeometryReader { proxy in
                Color.clear.onAppear { contentHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, height in contentHeight = height }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(contentHeight, 1), maxHeight))
        .opacity(isEnabled ? 1 : 0.5)
        .background(Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.waiting.opacity(0.5)).frame(height: 1) }
    }

    private func row(_ choice: ScreenChoice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(choice.number)")
                .font(.footnote.weight(.bold).monospacedDigit())
                .frame(minWidth: 24, minHeight: 24)
                .background(choice.selected ? Theme.accent : Color.white.opacity(0.14), in: Circle())
            Text(choice.label)
                .font(.subheadline)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(minHeight: 44)
        .background(Color.white.opacity(choice.selected ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Keys the iOS keyboard doesn't have.
private struct KeyBar: View {
    let press: (RemoteKey) -> Void

    private let keys: [(key: RemoteKey, label: String, name: String, spoken: [String])] = [
        (.escape, "esc", String(localized: "Escape"), [String(localized: "Escape"), String(localized: "Esc")]),
        (.interrupt, "⌃C", String(localized: "Interrupt"), [String(localized: "Interrupt"), String(localized: "Control C")]),
        (.up, "↑", String(localized: "Up Arrow"), [String(localized: "Up")]),
        (.down, "↓", String(localized: "Down Arrow"), [String(localized: "Down")]),
        (.left, "←", String(localized: "Left Arrow"), [String(localized: "Left")]),
        (.right, "→", String(localized: "Right Arrow"), [String(localized: "Right")]),
        (.tab, "⇥", String(localized: "Tab"), [String(localized: "Tab")]),
        (.shiftTab, "⇧⇥", String(localized: "Shift Tab"), [String(localized: "Shift Tab"), String(localized: "Back Tab")]),
        (.backspace, "⌫", String(localized: "Delete"), [String(localized: "Delete"), String(localized: "Backspace")]),
        (.enter, "⏎", String(localized: "Return"), [String(localized: "Return"), String(localized: "Enter")])
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(keys, id: \.key) { item in
                    Button { press(item.key) } label: {
                        Text(item.label)
                            .font(.subheadline.weight(.medium))
                            .fontDesign(.rounded)
                            .frame(minWidth: 40, minHeight: 34)
                            .padding(.horizontal, 4)
                            .background(Theme.control, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.name)
                    .accessibilityInputLabels(item.spoken)
                }
            }
            .padding(.horizontal, 12)
        }
        .background(.bar)
    }
}

enum PhotoPreparation {
    /// At most 2048 px on the long side as JPEG, smaller until it fits a message: plenty for an
    /// agent to read a screenshot, a fraction of a 12 MP photo.
    nonisolated static func jpeg(from data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        for (side, quality) in [(2048.0, 0.85), (1600.0, 0.75), (1200.0, 0.65)] {
            let scale = min(1, side / max(image.size.width, image.size.height))
            let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            if let jpeg = resized.jpegData(compressionQuality: quality), jpeg.count <= RemoteProtocol.maxImageSize { return jpeg }
        }
        return nil
    }
}
