import ArctyRemoteKit
import Foundation

/// A pretend Mac for App Review and first-run curiosity: a few agents in two spaces that react to
/// what you send them. Speaks the same `ServerMessage`s as a real Mac.
@MainActor
final class DemoEngine {
    private struct Pane {
        var remote: RemotePane
        var lines: [String]
        var startedAt = Date()
    }

    private let deliver: (ServerMessage) -> Void
    private var panes: [Pane] = []
    private var watched: String?
    private var watchedChat: String?
    /// Conversations of the Claude and Codex panes, as their chat shows them.
    private var chats: [String: [RemoteChatItem]] = [:]
    private var ticker: Task<Void, Never>?

    private static let esc = "\u{1B}["
    private static func c(_ code: String, _ text: String) -> String { "\(esc)\(code)m\(text)\(esc)0m" }

    init(deliver: @escaping (ServerMessage) -> Void) {
        self.deliver = deliver
        reset()
    }

    func start() {
        pushState()
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
    }

    func watch(_ paneID: String?) {
        watched = paneID
        if let paneID, let index = panes.firstIndex(where: { $0.remote.id == paneID }) {
            if panes[index].remote.activity == .finished { panes[index].remote.activity = .idle }
            pushScreen(index)
            pushState()
        }
    }

    func watchChat(_ paneID: String?) {
        watchedChat = paneID
        if let paneID { pushChat(paneID) }
    }

    func input(_ text: String, paneID: String) {
        guard let index = panes.firstIndex(where: { $0.remote.id == paneID }) else { return }
        var pane = panes[index]
        let agent = pane.remote.agent
        switch (pane.remote.activity, text) {
        case (.waiting, "1"), (.waiting, "1\r"), (.waiting, "\r"), (.waiting, "2"), (.waiting, "2\r"):
            pane.remote.activity = .working
            pane.startedAt = Date()
            pane.lines = Self.header(agent) + ["", Self.c("2", "$ npm test -- auth"), "", Self.spinner(agent, "Running tests", 0)]
            addChat(paneID, after: 3.6, .assistant, """
                Fixed. The login page now keeps the page you came from and sends you back after signing in.

                | Test | Result |
                | --- | --- |
                | redirects to the page you came from | ✓ passed |
                | keeps the session after refresh | ✓ passed |
                | rejects open redirects | ✓ passed |

                **42 tests passed.**
                """)
            schedule(after: 3.5, paneID: paneID) { p in
                p.remote.activity = .finished
                p.lines = Self.header(agent) + [
                    "", Self.c("2", "$ npm test -- auth"),
                    Self.c("32", " ✓ ") + "redirects to the page you came from",
                    Self.c("32", " ✓ ") + "keeps the session after refresh",
                    Self.c("32", " ✓ ") + "rejects open redirects",
                    "", Self.c("1", "Tests: ") + Self.c("32", "42 passed"), "",
                    "The login redirect is fixed and covered by tests.", "", Self.prompt()
                ]
            }
        case (.waiting, "3"), (.waiting, "3\r"), (_, "\u{1B}"):
            pane.remote.activity = .idle
            pane.lines = Self.header(agent) + ["", Self.c("2", "  ⎿ Cancelled. What should I do instead?"), "", Self.prompt()]
            addChat(paneID, after: 0, .assistant, "Cancelled. What should I do instead?")
        case (_, "\u{03}"):
            pane.remote.activity = .idle
            pane.lines += ["", Self.c("31", "Interrupted by user"), Self.prompt()]
            addChat(paneID, after: 0, .note, "Interrupted")
        case (.working, _):
            break
        default:
            let message = text.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces)
            guard text.hasSuffix("\r"), !message.isEmpty, !agent.isEmpty else { break }
            pane.remote.activity = .working
            pane.remote.topic = message.count > 40 ? String(message.prefix(40)) + "…" : message
            pane.startedAt = Date()
            pane.lines = Self.header(agent) + ["", Self.c("2", "> ") + message, "", Self.spinner(agent, "Thinking", 0)]
            addChat(paneID, after: 0, .user, message)
            addChat(paneID, after: 4.1, .assistant, "Done. This is the demo — pair your Mac to talk to real agents.")
            schedule(after: 4, paneID: paneID) { p in
                p.remote.activity = .finished
                p.lines = Self.header(agent) + ["", Self.c("2", "> ") + message, "",
                                                 Self.c("1", "●") + " Done. This is the demo — pair your Mac to talk to real agents.", "", Self.prompt()]
            }
        }
        panes[index] = pane
        pushScreen(index)
        pushState()
    }

    // MARK: - Script

    private func reset() {
        let arcty = RemoteSpace(id: "space-arcty", name: "Arcty", colorHex: "#2B8FFF")
        let web = RemoteSpace(id: "space-web", name: "Website", colorHex: "#30D158")
        func pane(_ id: String, _ space: RemoteSpace, _ name: String, _ agent: String, _ activity: RemoteActivity,
                  _ topic: String?, _ folder: String, _ branch: String?, _ command: String? = nil, _ lines: [String]) -> Pane {
            Pane(remote: RemotePane(id: id, spaceID: space.id, tabID: "tab-\(id)", name: name, agent: agent, activity: activity,
                                    topic: topic, folder: folder, branch: branch, command: command, order: panes.count),
                 lines: lines)
        }
        panes = []
        chats = Self.demoChats()
        panes.append(pane("claude", web, "Claude", "claude", .waiting, "Fix the login redirect", "arcty-web", "fix/login", nil,
                          Self.header("claude") + [
                            "", Self.c("1", "●") + " The redirect loses the return URL. I'll fix it and run the auth tests.", "",
                            Self.c("2", "╭─ Bash command ──────────────────────╮"),
                            "  npm test -- auth",
                            "  Run the authentication test suite",
                            Self.c("2", "╰─────────────────────────────────────╯"),
                            "Do you want to proceed?",
                            Self.c("36", "❯ 1. Yes"),
                            "  2. Yes, and don't ask again for npm test",
                            "  3. No, and tell Claude what to do differently " + Self.c("2", "(esc)")
                          ]))
        panes.append(pane("codex", arcty, "Codex", "codex", .working, "Migrate settings to SQLite", "arcty", "main", nil,
                          Self.header("codex") + ["", Self.c("2", "› ") + "Move settings from JSON files to SQLite", "",
                                                  Self.c("1", "•") + " Explored " + Self.c("2", "Sources/Core/Storage"),
                                                  Self.c("1", "•") + " Edited " + Self.c("32", "ArctySettings.swift") + Self.c("2", " (+48 -12)"), "",
                                                  Self.spinner("codex", "Working", 12)]))
        panes.append(pane("opencode", arcty, "opencode", "opencode", .finished, "Write release notes", "arcty", "main", nil,
                          Self.header("opencode") + ["", "Release notes are in " + Self.c("1", "CHANGELOG.md") + ":", "",
                                                     "  • Settings window", "  • Arcty Remote for iPhone", "  • Calmer sidebar", "", Self.prompt()]))
        panes.append(pane("dev", web, "arcty-web", "", .busy, nil, "arcty-web", "fix/login", "npm",
                          [Self.c("32", "  VITE v6.0.3") + "  ready in 412 ms", "",
                           "  " + Self.c("32", "➜") + "  Local:   " + Self.c("36", "http://localhost:5173/"),
                           "  " + Self.c("2", "➜  Network: use --host to expose")]))
        panes.append(pane("agy", arcty, "Antigravity", "agy", .idle, "Docs for the remote protocol", "arcty", "docs/remote", nil,
                          Self.header("agy") + ["", "I wrote docs/remote/PROTOCOL.md. Anything else?", "", Self.prompt()]))
    }

    private static func demoChats() -> [String: [RemoteChatItem]] {
        var n = 0
        func item(_ role: RemoteChatItem.Role, _ text: String, _ tool: RemoteToolCall? = nil) -> RemoteChatItem {
            n += 1
            return RemoteChatItem(id: "demo-\(n)", role: role, text: tool.map { [$0.name, $0.detail].compactMap { $0 }.joined(separator: ": ") } ?? text, tool: tool)
        }
        return [
            "claude": [
                item(.user, "After signing in I always land on the dashboard, even when I opened a link to a project. Can you fix it?"),
                item(.assistant, "I'll look at how the login page handles the return URL."),
                item(.tool, "", RemoteToolCall(name: "Read", detail: "LoginPage.tsx")),
                item(.tool, "", RemoteToolCall(name: "Grep", detail: "returnTo")),
                item(.tool, "", RemoteToolCall(name: "Read", detail: "auth.ts")),
                item(.tool, "", RemoteToolCall(name: "Read", detail: "middleware.ts")),
                item(.assistant, """
                    ## What's wrong
                    The middleware sends you to `/login?returnTo=…`, but the login page **ignores** it:

                    1. `LoginPage` calls `signIn()` and then always does `router.push("/")`.
                    2. `returnTo` is never validated, so passing it straight through would allow *open redirects*.

                    I'll read it, allow only paths on this site, and redirect there:

                    ```ts
                    const target = safeReturnTo(params.get("returnTo")) ?? "/"
                    router.push(target)
                    ```
                    """),
                item(.tool, "", RemoteToolCall(name: "Edit", detail: "LoginPage.tsx", added: 4, removed: 1)),
                item(.tool, "", RemoteToolCall(name: "Edit", detail: "auth.ts", added: 14, removed: 2)),
                item(.tool, "", RemoteToolCall(name: "Bash", detail: "Run the authentication test suite"))
            ],
            "codex": [
                item(.user, "Move settings from JSON files to SQLite"),
                item(.tool, "", RemoteToolCall(name: "Shell", detail: "rg -l 'settings.json' Sources")),
                item(.assistant, """
                    Settings are read in three places today:

                    | File | Reads | Writes |
                    | --- | --- | --- |
                    | `ArctySettings.swift` | on launch | every change |
                    | `WorkspaceStore.swift` | on launch | — |
                    | `Migrations.swift` | once | once |

                    Plan:
                    - [x] Add a `settings` table with a schema version
                    - [ ] Import the JSON file once, then keep it as a backup
                    - [ ] Switch reads and writes to SQLite
                    """),
                item(.tool, "", RemoteToolCall(name: "Edit", detail: "ArctySettings.swift", added: 48, removed: 12)),
                item(.tool, "", RemoteToolCall(name: "Shell", detail: "swift build", failed: true)),
                item(.assistant, "The build failed on a missing `import SQLite3`. Fixing it and building again.")
            ]
        ]
    }

    private func addChat(_ paneID: String, after seconds: Double, _ role: RemoteChatItem.Role, _ text: String) {
        guard chats[paneID] != nil else { return }
        Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard let self else { return }
            self.chats[paneID, default: []].append(RemoteChatItem(id: UUID().uuidString, role: role, text: text))
            self.pushChat(paneID)
        }
    }

    private func pushChat(_ paneID: String) {
        guard watchedChat == paneID, let items = chats[paneID] else { return }
        deliver(.chat(RemoteChat(paneID: paneID, found: true, items: items)))
    }

    private static func header(_ agent: String) -> [String] {
        switch agent {
        case "claude": return [c("38;5;209", "✻") + c("1", " Claude Code"), c("2", "  ~/code/arcty-web")]
        case "codex": return [c("1", ">_ OpenAI Codex"), c("2", "  ~/code/arcty")]
        case "opencode": return [c("1", "opencode"), c("2", "  ~/code/arcty")]
        case "agy": return [c("1;34", "Antigravity"), c("2", "  ~/code/arcty")]
        default: return []
        }
    }

    private static func spinner(_ agent: String, _ label: String, _ seconds: Int) -> String {
        let frames = ["✻", "✽", "✶", "✳"]
        return c("38;5;209", frames[seconds % frames.count]) + " \(label)… " + c("2", "(\(seconds)s · esc to interrupt)")
    }

    private static func prompt() -> String {
        c("2", "> ") + c("7", " ")
    }

    private func schedule(after seconds: Double, paneID: String, _ change: @escaping (inout Pane) -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, let index = self.panes.firstIndex(where: { $0.remote.id == paneID }),
                  self.panes[index].remote.activity == .working else { return }
            change(&self.panes[index])
            if self.watched == paneID, self.panes[index].remote.activity == .finished {
                self.panes[index].remote.activity = .idle // seen
            }
            self.pushScreen(index)
            self.pushState()
        }
    }

    private func tick() {
        for index in panes.indices where panes[index].remote.activity == .working {
            let seconds = Int(Date().timeIntervalSince(panes[index].startedAt)) + (panes[index].remote.id == "codex" ? 12 : 0)
            guard let last = panes[index].lines.indices.last else { continue }
            let label = panes[index].remote.id == "codex" ? "Working" : "Running"
            panes[index].lines[last] = Self.spinner(panes[index].remote.agent, label, seconds)
            if watched == panes[index].remote.id { pushScreen(index) }
        }
    }

    private func pushState() {
        deliver(.state(RemoteState(
            spaces: [RemoteSpace(id: "space-arcty", name: "Arcty", colorHex: "#2B8FFF"),
                     RemoteSpace(id: "space-web", name: "Website", colorHex: "#30D158")],
            panes: panes.map(\.remote)
        )))
    }

    private func pushScreen(_ index: Int) {
        guard watched == panes[index].remote.id else { return }
        deliver(.screen(RemoteScreen(paneID: panes[index].remote.id, vt: panes[index].lines.joined(separator: "\r\n"))))
    }
}
