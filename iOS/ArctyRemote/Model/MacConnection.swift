import ArctyRemoteKit
import Foundation
import Network
import SwiftUI

/// The live link to one Mac: connects (Bonjour first, then the addresses from the QR code),
/// keeps the state the Mac pushes, streams the screen of the pane on display, sends input.
@MainActor
final class MacConnection: ObservableObject, Identifiable {
    enum Status: Equatable {
        case offline
        case connecting
        case connected
        /// The Mac no longer knows this phone (removed in Settings › iPhone).
        case unpaired
        case unreachable(String)
    }

    @Published private(set) var status: Status = .offline
    @Published private(set) var state: RemoteState?
    /// Screens of watched panes, parsed once on arrival (not on every redraw).
    @Published private(set) var screens: [String: PaneScreen] = [:]
    @Published private(set) var macName: String
    /// Last error message from the Mac ("That pane is gone."), shown briefly.
    @Published var notice: String?
    /// What the Mac can do beyond the first protocol version (`RemoteFeature`).
    @Published private(set) var features: Set<String> = []
    /// Conversations of panes shown as a chat.
    @Published private(set) var chats: [String: RemoteChat] = [:]
    /// The pane of a tab this phone just opened, to show it.
    @Published var openedPane: String?

    /// Updated when the Mac reports new addresses or relay details, or when edited in Settings.
    @Published private(set) var mac: PairedMac
    nonisolated let id: String
    var isDemo: Bool { demoEngine != nil }

    private var channel: SecureChannel?
    private var watched: String?
    private var watchedChat: String?
    private var wanted = false
    private var retryTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var failures = 0
    /// Bumped by every connect; a slower, older attempt must not overwrite a newer outcome.
    private var attempt = 0
    private var demoEngine: DemoEngine?

    init(mac: PairedMac) {
        self.mac = mac
        self.id = mac.id
        macName = mac.name
    }

    static func demo() -> MacConnection {
        let connection = MacConnection(mac: PairedMac(id: "demo", name: String(localized: "Demo Mac"), key: Data(), hosts: [], port: 0, pairedAt: Date()))
        connection.demoEngine = DemoEngine { [weak connection] message in connection?.handle(message) }
        connection.features = [RemoteFeature.chat]
        return connection
    }

    // MARK: - Lifecycle

    /// Wants to be connected (app in front, this Mac on screen). Reconnects on its own.
    func activate() {
        wanted = true
        if let demoEngine {
            status = .connected
            demoEngine.start()
            return
        }
        guard channel == nil, status != .connecting else { return }
        status = .connecting // synchronously, so a second activate() in the same turn is a no-op
        Task { try? await connect() }
    }

    func deactivate() {
        wanted = false
        retryTask?.cancel()
        pingTask?.cancel()
        demoEngine?.stop()
        channel?.close()
        channel = nil
        if status != .unpaired { status = .offline }
    }

    /// Pull to refresh: reconnects now if not connected, and waits for the outcome.
    func reconnectNow() async {
        guard !isDemo, channel == nil else { return }
        wanted = true
        failures = 0
        try? await connect()
    }

    /// Applies phone-side connection edits (custom relay URL or direct host) and reconnects right away.
    func apply(_ updated: PairedMac) {
        guard updated != mac else { return }
        mac = updated
        guard wanted, !isDemo else { return }
        channel?.close()
        channel = nil
        pingTask?.cancel()
        failures = 0
        Task { try? await connect() }
    }

    /// Connects now. With `pairingCode`, this is the first connection (pairing).
    func connect(pairingCode: String? = nil) async throws {
        retryTask?.cancel()
        attempt += 1
        let mine = attempt
        status = .connecting
        let hello = ClientHello(deviceName: Self.deviceName, appVersion: Self.appVersion, pairingCode: pairingCode)
        do {
            let (channel, server) = try await Self.race(mac: mac, hello: hello)
            guard mine == attempt, wanted || pairingCode != nil, self.channel == nil else {
                channel.close()
                if mine == attempt, self.channel == nil { status = .offline }
                return
            }
            features = Set(server.features ?? [])
            attach(channel)
            macName = server.macName
            var updated = mac
            updated.name = server.macName
            if let hosts = server.hosts, !hosts.isEmpty { updated.hosts = hosts }
            updated.relay = server.relay
            if let custom = updated.customRelayURL, server.relay?.url == custom {
                updated.customRelayURL = nil
            }
            if updated != mac {
                mac = updated
                MacLibrary.shared.update(updated)
            }
            failures = 0
            status = .connected
        } catch SecureChannel.Failure.rejected {
            if mine == attempt, channel == nil { status = .unpaired }
            throw SecureChannel.Failure.rejected
        } catch {
            if mine == attempt, channel == nil {
                status = wanted ? .unreachable(Self.describe(error)) : .offline
                scheduleRetry()
            }
            throw error
        }
    }

    private func attach(_ channel: SecureChannel) {
        self.channel = channel
        channel.start(onMessage: { [weak self] data in
            guard let message = try? RemoteCoding.decode(ServerMessage.self, from: data) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(message) } }
        }, onClose: { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.closed(channel) } }
        })
        if let watched { channel.send(ClientMessage.watch(paneID: watched)) }
        if let watchedChat, features.contains(RemoteFeature.chat) { channel.send(ClientMessage.watchChat(paneID: watchedChat)) }
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                self?.channel?.send(ClientMessage.ping)
            }
        }
    }

    private func closed(_ old: SecureChannel) {
        guard channel === old else { return }
        channel = nil
        pingTask?.cancel()
        guard wanted else { status = .offline; return }
        status = .unreachable(String(localized: "Connection lost. Reconnecting…"))
        scheduleRetry(immediately: true)
    }

    private func scheduleRetry(immediately: Bool = false) {
        guard wanted, status != .unpaired else { return }
        failures += 1
        let delay = immediately ? 0.5 : min(15, pow(2, Double(min(failures, 4))))
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.wanted, self.channel == nil else { return }
            try? await self.connect()
        }
    }

    // MARK: - Messages

    private func handle(_ message: ServerMessage) {
        switch message {
        case .state(let state):
            self.state = state
            if !isDemo { Notifier.shared.heard(state, from: id, macName: macName) }
            // Drop screens of panes that closed.
            let alive = Set(state.panes.map(\.id))
            if screens.keys.contains(where: { !alive.contains($0) }) {
                screens = screens.filter { alive.contains($0.key) }
            }
            if chats.keys.contains(where: { !alive.contains($0) }) {
                chats = chats.filter { alive.contains($0.key) }
            }
        case .screen(let screen):
            guard screens[screen.paneID]?.vt != screen.vt else { return }
            screens[screen.paneID] = PaneScreen(screen, revision: (screens[screen.paneID]?.revision ?? 0) + 1)
        case .error(let text):
            notice = text
            AccessibilityNotification.Announcement(text).post()
        case .pong:
            break
        case .opened(let paneID):
            openedPane = paneID
        case .chat(let chat):
            if chats[chat.paneID] != chat { chats[chat.paneID] = chat }
        }
    }

    /// Stream this pane's screen while it is on display (nil: stop).
    /// Stops streaming `paneID` — unless another pane took over meanwhile.
    func unwatch(_ paneID: String) {
        if watched == paneID { watch(nil) }
    }

    func watch(_ paneID: String?) {
        guard watched != paneID else { return }
        watched = paneID
        if let demoEngine {
            demoEngine.watch(paneID)
        } else {
            channel?.send(ClientMessage.watch(paneID: paneID))
        }
    }

    /// Tells the Mac the pane on screen was seen (watching it again does).
    func seen(_ paneID: String) {
        guard watched == paneID, !isDemo else { return }
        channel?.send(ClientMessage.watch(paneID: paneID))
    }

    /// Stream this pane's conversation while it is shown as a chat (nil: stop).
    func watchChat(_ paneID: String?) {
        guard watchedChat != paneID else { return }
        watchedChat = paneID
        if let demoEngine { return demoEngine.watchChat(paneID) }
        guard features.contains(RemoteFeature.chat) else { return }
        channel?.send(ClientMessage.watchChat(paneID: paneID))
    }

    func unwatchChat(_ paneID: String) {
        if watchedChat == paneID { watchChat(nil) }
    }

    /// A new tab on the Mac running `agent` (empty: a shell); `openedPane` tells which pane it is.
    @discardableResult
    func newTab(in spaceID: String?, agent: String) -> Bool {
        guard let channel, features.contains(RemoteFeature.tabs) else { return false }
        channel.send(ClientMessage.newTab(spaceID: spaceID, agent: agent))
        return true
    }

    /// Closes a tab like ⌘W on the Mac (⇧⌘T there brings it back).
    @discardableResult
    func closeTab(_ tabID: String) -> Bool {
        guard let channel, features.contains(RemoteFeature.tabs) else { return false }
        channel.send(ClientMessage.closeTab(tabID: tabID))
        return true
    }

    /// Whether input can reach the Mac right now.
    var canSend: Bool { isDemo || channel != nil }

    /// Types `text` (and Return) into the pane. False when offline: nothing was sent.
    @discardableResult
    func send(_ text: String, submit: Bool, to paneID: String) -> Bool {
        if let demoEngine {
            demoEngine.input(text + (submit ? "\r" : ""), paneID: paneID)
            return true
        }
        guard let channel else { return false }
        if !text.isEmpty { channel.send(ClientMessage.input(paneID: paneID, text: text)) }
        if submit { channel.send(ClientMessage.key(paneID: paneID, key: .enter)) }
        return true
    }

    /// A photo for the agent; the Mac pastes its saved path into the pane.
    func sendImage(_ data: Data, to paneID: String) -> Bool {
        if let demoEngine {
            demoEngine.input("~/.cache/arcty/captures/phone-photo.jpg ", paneID: paneID)
            return true
        }
        guard let channel else { return false }
        channel.send(ClientMessage.image(paneID: paneID, data: data))
        return true
    }

    @discardableResult
    func press(_ key: RemoteKey, in paneID: String) -> Bool {
        if let demoEngine {
            demoEngine.input(key.bytes, paneID: paneID)
            return true
        }
        guard let channel else { return false }
        channel.send(ClientMessage.key(paneID: paneID, key: key))
        return true
    }

    // MARK: - Connecting

    /// Tries Bonjour and every known address at once, and the relay a moment later (on the same
    /// Wi-Fi a direct connection answers first); the first Mac that answers wins.
    private static func race(mac: PairedMac, hello: ClientHello) async throws -> (SecureChannel, ServerHello) {
        let identity = PhoneIdentity.key
        let port = NWEndpoint.Port(rawValue: mac.port) ?? NWEndpoint.Port(rawValue: RemoteProtocol.defaultPort)!
        var endpoints: [@Sendable () async -> NWEndpoint?] = [{ await BonjourFinder.find(macID: mac.id, timeout: 3) }]
        for host in mac.effectiveHosts {
            endpoints.append { .hostPort(host: NWEndpoint.Host(host), port: port) }
        }

        let relay = mac.effectiveRelay
        return try await withCheckedThrowingContinuation { continuation in
            let race = Race(attempts: endpoints.count + (relay == nil ? 0 : 1), continuation: continuation)
            if let relay {
                Task.detached {
                    try? await Task.sleep(for: .milliseconds(1200))
                    guard !race.decided else { return race.miss() }
                    do {
                        race.win(try await SecureChannel.connect(relay: relay, identity: identity, macKey: mac.key, hello: hello))
                    } catch {
                        race.fail(error)
                    }
                }
            }
            for endpoint in endpoints {
                Task.detached {
                    guard let target = await endpoint() else { return race.miss() }
                    do {
                        race.win(try await SecureChannel.connect(to: target, identity: identity, macKey: mac.key, hello: hello, timeout: 6))
                    } catch {
                        race.fail(error)
                    }
                }
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SecureChannel.Failure.timedOut: return String(localized: "Your Mac didn't answer")
        case SecureChannel.Failure.unreachable: return String(localized: "Can't reach your Mac")
        case SecureChannel.Failure.incompatible: return String(localized: "Update Arcty and Arcty Remote")
        case SecureChannel.Failure.rejected: return String(localized: "This iPhone isn't paired anymore")
        default: return String(localized: "Can't reach your Mac")
        }
    }

    static var deviceName: String { UIDevice.current.name }
    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0" }
}

/// First connection to succeed resumes the caller; later winners are closed. If none succeeds,
/// "rejected" beats other errors (the Mac is there but won't take this phone).
private final class Race: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Int
    private var continuation: CheckedContinuation<(SecureChannel, ServerHello), Error>?
    private var rejected = false
    private var firstError: Error?

    init(attempts: Int, continuation: CheckedContinuation<(SecureChannel, ServerHello), Error>) {
        pending = attempts
        self.continuation = continuation
    }

    var decided: Bool {
        lock.lock()
        defer { lock.unlock() }
        return continuation == nil
    }

    func win(_ pair: (SecureChannel, ServerHello)) {
        lock.lock()
        let c = continuation
        continuation = nil
        pending -= 1
        lock.unlock()
        if let c { c.resume(returning: pair) } else { pair.0.close() }
    }

    func fail(_ error: Error) {
        lock.lock()
        if case SecureChannel.Failure.rejected = error { rejected = true }
        firstError = firstError ?? error
        lock.unlock()
        miss()
    }

    func miss() {
        lock.lock()
        pending -= 1
        guard pending == 0, let c = continuation else { lock.unlock(); return }
        continuation = nil
        let error: Error = rejected ? SecureChannel.Failure.rejected : (firstError ?? SecureChannel.Failure.unreachable("Mac not found"))
        lock.unlock()
        c.resume(throwing: error)
    }
}

/// Finds a Mac on the local network by the ID in its Bonjour TXT record.
enum BonjourFinder {
    static func find(macID: String, timeout: TimeInterval) async -> NWEndpoint? {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteProtocol.bonjourType, domain: nil), using: .tcp)
        let once = OnceFlag()
        return await withCheckedContinuation { continuation in
            @Sendable func finish(_ endpoint: NWEndpoint?) {
                guard once.claim() else { return }
                browser.cancel()
                continuation.resume(returning: endpoint)
            }
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case .bonjour(let txt) = result.metadata, txt["id"] == macID {
                        return finish(result.endpoint)
                    }
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state { finish(nil) }
            }
            browser.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// A pane's screen, parsed: styled lines plus the menu it shows, if any. `revision` changes with
/// every new screen, so a tapped answer can wait for the agent to react.
struct PaneScreen: Equatable {
    let vt: String
    let lines: [TerminalLine]
    /// `lines` laid out for the phone: lines broken at the Mac's width joined again.
    let display: [TerminalLine]
    let prompt: ScreenPrompt?
    let revision: Int

    init(_ screen: RemoteScreen, revision: Int) {
        vt = screen.vt
        lines = TerminalText.parse(screen.vt)
        display = TerminalLayout.reflow(lines)
        prompt = ScreenChoices.detect(in: lines.map(\.text))
        self.revision = revision
    }
}
