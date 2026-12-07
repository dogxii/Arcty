import AppKit
import ArctyRemoteKit
import Combine
import Foundation
import ImageIO
import Network
import SystemConfiguration

/// A phone that paired with this Mac (its Noise static key is its identity).
struct RemoteDevice: Codable, Identifiable, Equatable {
    /// Base64url of the phone's static public key.
    var id: String
    var name: String
    var pairedAt: Date
    var lastSeenAt: Date?
    /// Lets this phone knock on the relay room; dropped with the device.
    var relayToken: String?
}

/// Lets paired iPhones (Arcty Remote) see the agents and answer them. See docs/remote/PLAN.md.
///
/// Off unless Settings › iPhone turns it on. Costs nothing while no phone is connected; while one
/// is, the state is pushed on change and only the pane the phone looks at is polled for its screen.
@MainActor
final class RemoteServer: ObservableObject {
    static let shared = RemoteServer()

    enum Status: Equatable {
        case off
        case starting
        case listening(UInt16)
        case failed(String)
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var devices: [RemoteDevice] = []
    /// IDs of devices connected right now.
    @Published private(set) var connectedDeviceIDs: Set<String> = []
    /// Shown as a QR code while pairing; single use.
    @Published private(set) var pairing: PairingLink?
    @Published private(set) var pairingExpiresAt: Date?
    @Published private(set) var relayStatus: RemoteRelayLink.Status = .off

    /// One-click deploy of relay/ to the user's own Cloudflare account (free plan). Each person
    /// runs their own relay; Arcty ships none, so nobody spends someone else's quota.
    static let relaySetupURL = URL(string: "https://deploy.workers.cloudflare.com/?url=https://github.com/dogxii/Arcty/tree/main/relay")!

    let macID: String
    let macName: String
    private let identity: Noise.PrivateKey
    private var listener: NWListener?
    private var running = false
    private var relay: RemoteRelayLink!
    /// Lets the phone scanning the current pairing code in through the relay.
    private var pairingToken: String?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var lastState: RemoteState?
    private var statePushPending = false
    private var failedPairingAttempts = 0
    private var cancellables: Set<AnyCancellable> = []

    private static let pairingLifetime: TimeInterval = 10 * 60
    private static let screenInterval: Duration = .milliseconds(450)

    /// The dev profile listens on the next port, so it never collides with your everyday Arcty.
    static var port: UInt16 { RemoteProtocol.defaultPort + (AppProfile.name == nil ? 0 : 1) }

    private final class Peer {
        let channel: SecureChannel
        let deviceID: String
        var watchedPane: String?
        var lastScreen: String?
        var screenTask: Task<Void, Never>?
        var capturing = false
        /// The pane whose conversation the phone shows as a chat.
        var chatPane: String?
        var chatTask: Task<Void, Never>?
        var chatSignature: String?
        var chatReading = false
        var lastChatMatch = Date.distantPast

        init(channel: SecureChannel, deviceID: String) {
            self.channel = channel
            self.deviceID = deviceID
        }
    }

    private init() {
        let stored = Self.loadIdentity()
        identity = stored.key
        macID = stored.macID
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        macName = AppProfile.name.map { "\(name) (\($0))" } ?? name
        devices = Self.load([RemoteDevice].self, from: "devices.json") ?? []
        relay = RemoteRelayLink(secret: Self.loadRelaySecret(), onStatus: { status in
            RemoteServer.shared.relayStatus = status
        }, onIncoming: { connection in
            RemoteServer.shared.accept(connection)
        })
    }

    /// Follows Settings › iPhone. Call once at launch.
    func bind() {
        ArctySettings.shared.$remoteEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in on ? self?.start() : self?.stop() }
            .store(in: &cancellables)

        let settings = ArctySettings.shared
        settings.$remoteRelayEnabled.removeDuplicates().map { _ in () }
            .merge(with: settings.$remoteRelayURL.removeDuplicates().map { _ in () })
            .dropFirst(2)
            .debounce(for: .milliseconds(600), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.updateRelay() }
            .store(in: &cancellables)

        WorkspaceStore.shared.$state.map { _ in () }
            .merge(with: AgentLauncher.shared.$offered.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleStatePush() }
            .store(in: &cancellables)
    }

    // MARK: - Listener

    private func start() {
        guard listener == nil else { return }
        running = true
        updateRelay()
        status = .starting
        do {
            let params = SecureChannel.parameters()
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
            var txt = NWTXTRecord()
            txt["id"] = macID
            txt["v"] = String(RemoteProtocol.version)
            listener.service = NWListener.Service(name: macName, type: RemoteProtocol.bonjourType, txtRecord: txt)
            listener.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.listenerChanged(state) }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.accept(connection) }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        running = false
        relay.stop()
        listener?.cancel()
        listener = nil
        for peer in peers.values { peer.channel.close() }
        peers.removeAll()
        connectedDeviceIDs = []
        endPairing()
        status = .off
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            status = .listening(listener?.port?.rawValue ?? Self.port)
        case .failed(let error):
            status = .failed(error.localizedDescription)
            listener?.cancel()
            listener = nil
        default:
            break
        }
    }

    /// A phone on the same network (listener) or through the relay: same handshake either way.
    private func accept(_ connection: NWConnection) {
        SecureChannel.accept(connection, identity: identity, authorize: { key, hello, answer in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let server = RemoteServer.shared
                    answer(server.authorize(phoneKey: key, hello: hello) ? server.serverHello(for: key) : nil)
                }
            }
        }, completion: { result in
            guard case .success(let (channel, _)) = result else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { RemoteServer.shared.connected(channel) }
            }
        })
    }

    /// Tells a connecting phone where else to find this Mac: current addresses, and its own
    /// relay token (nil when the relay is off, so the phone stops trying it).
    private func serverHello(for phoneKey: Data) -> ServerHello {
        let token = devices.first { $0.id == phoneKey.base64URLEncoded }?.relayToken
        return ServerHello(macID: macID, macName: macName, appVersion: Self.appVersion, hosts: Self.reachableHosts(),
                           relay: token.flatMap(relayAddress(token:)), features: [RemoteFeature.tabs, RemoteFeature.chat])
    }

    // MARK: - Relay

    private var relayURL: String {
        ArctySettings.shared.remoteRelayURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var relayWanted: Bool {
        running && ArctySettings.shared.remoteRelayEnabled && !relayURL.isEmpty
    }

    private func relayAddress(token: String) -> RelayAddress? {
        relayWanted ? RelayAddress(url: relayURL, room: relay.room, token: token) : nil
    }

    private func updateRelay() {
        guard relayWanted else { return relay.stop() }
        // Phones paired before the relay existed get a token now, and learn it when they next
        // connect on the same Wi-Fi.
        var changed = false
        for i in devices.indices where devices[i].relayToken == nil {
            devices[i].relayToken = Relay.makeSecret()
            changed = true
        }
        if changed { save(devices, to: "devices.json") }
        updateAllowed()
        relay.start(url: relayURL)
    }

    private func updateAllowed() {
        relay.setAllowed((devices.compactMap(\.relayToken) + [pairingToken].compactMap { $0 }).map(Relay.tokenHash))
    }

    /// The Mac's relay secret: the room is derived from it, and only its holder can open it.
    private static func loadRelaySecret() -> String {
        struct Stored: Codable { var secret: String }
        if let stored = load(Stored.self, from: "relay.json"), stored.secret.count == 64 { return stored.secret }
        let secret = Relay.makeSecret()
        if let data = try? JSONEncoder().encode(Stored(secret: secret)) {
            let url = directory.appendingPathComponent("relay.json")
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
        return secret
    }

    // MARK: - Pairing & devices

    /// Shows a fresh one-time code for the next phone.
    func beginPairing() {
        failedPairingAttempts = 0
        pairingToken = relayWanted ? Relay.makeSecret() : nil
        pairing = PairingLink(
            macID: macID, macName: macName, macKey: identity.publicKey.rawRepresentation,
            code: PairingLink.makeCode(), port: Self.port, hosts: Self.reachableHosts(),
            relay: pairingToken.flatMap(relayAddress(token:))
        )
        updateAllowed()
        pairingExpiresAt = Date().addingTimeInterval(Self.pairingLifetime)
    }

    func endPairing() {
        pairing = nil
        pairingExpiresAt = nil
        if pairingToken != nil {
            pairingToken = nil
            updateAllowed()
        }
    }

    func removeDevice(_ id: String) {
        devices.removeAll { $0.id == id }
        save(devices, to: "devices.json")
        updateAllowed()
        for (key, peer) in peers where peer.deviceID == id {
            peer.channel.close()
            peers[key] = nil
        }
        connectedDeviceIDs.remove(id)
    }

    private func authorize(phoneKey: Data, hello: ClientHello) -> Bool {
        guard running else { return false }
        let id = phoneKey.base64URLEncoded
        if let index = devices.firstIndex(where: { $0.id == id }) {
            devices[index].name = hello.deviceName
            devices[index].lastSeenAt = Date()
            save(devices, to: "devices.json")
            return true
        }
        guard let code = hello.pairingCode, let link = pairing,
              let expires = pairingExpiresAt, expires > Date() else { return false }
        guard constantTimeEquals(code, link.code) else {
            // Guessing a 128-bit code is hopeless anyway; still, don't let anyone keep trying.
            failedPairingAttempts += 1
            if failedPairingAttempts >= 5 { endPairing() }
            return false
        }
        devices.append(RemoteDevice(id: id, name: hello.deviceName, pairedAt: Date(), lastSeenAt: Date(), relayToken: Relay.makeSecret()))
        save(devices, to: "devices.json")
        endPairing() // single use
        return true
    }

    // MARK: - Sessions

    private func connected(_ channel: SecureChannel) {
        let deviceID = channel.remoteStatic.base64URLEncoded
        // Removed while the handshake was in flight, or the server was turned off.
        guard running, devices.contains(where: { $0.id == deviceID }) else {
            channel.close()
            return
        }
        let peer = Peer(channel: channel, deviceID: deviceID)
        let key = ObjectIdentifier(peer)
        peers[key] = peer
        connectedDeviceIDs.insert(deviceID)

        channel.start(onMessage: { data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { RemoteServer.shared.received(data, from: key) }
            }
        }, onClose: { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { RemoteServer.shared.disconnected(key) }
            }
        })
        // Fresh: nothing refreshes the last state while no phone is connected.
        let state = makeState()
        lastState = state
        channel.send(ServerMessage.state(state))
    }

    private func disconnected(_ key: ObjectIdentifier) {
        guard let peer = peers.removeValue(forKey: key) else { return }
        peer.screenTask?.cancel()
        peer.chatTask?.cancel()
        if !peers.values.contains(where: { $0.deviceID == peer.deviceID }) {
            connectedDeviceIDs.remove(peer.deviceID)
        }
    }

    private func received(_ data: Data, from key: ObjectIdentifier) {
        guard let peer = peers[key] else { return }
        guard let message = try? RemoteCoding.decode(ClientMessage.self, from: data) else {
            peer.channel.send(ServerMessage.error("Unsupported message. Update Arcty Remote."))
            return
        }
        let store = WorkspaceStore.shared
        switch message {
        case .ping:
            peer.channel.send(ServerMessage.pong)

        case .watch(let paneID):
            peer.watchedPane = paneID
            peer.lastScreen = nil
            peer.screenTask?.cancel()
            peer.screenTask = nil
            guard let paneID, store.state.panes[paneID] != nil else { return }
            // Seen on the phone counts as seen.
            store.clearAttention(for: [paneID])
            AgentProcessMonitor.withdrawNotification(for: paneID)
            peer.screenTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.refreshScreen(key)
                    try? await Task.sleep(for: Self.screenInterval)
                }
            }

        case .input(let paneID, let text):
            type(text, into: paneID, for: key)

        case .key(let paneID, let remoteKey):
            type(remoteKey.bytes, into: paneID, for: key)

        case .image(let paneID, let data):
            attach(data, to: paneID, for: key)

        case .newTab(let spaceID, let agent):
            openTab(in: spaceID, agent: agent, for: key)

        case .closeTab(let tabID):
            guard let tab = store.state.tabs.first(where: { $0.id == tabID }) else {
                return peer.channel.send(ServerMessage.error("That tab is already closed."))
            }
            // Like ⌘W on the Mac: into the ⇧⌘T trash, processes still running for a while.
            for paneID in tab.rootNode.allTerminalPaneIDs {
                TabSleepingController.shared.detachSurface(for: paneID)
            }
            store.closeTab(tabID)

        case .watchChat(let paneID):
            peer.chatPane = paneID
            peer.chatSignature = nil
            peer.chatTask?.cancel()
            peer.chatTask = nil
            guard let paneID, store.state.panes[paneID] != nil else { return }
            peer.chatTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.refreshChat(key)
                    try? await Task.sleep(for: Self.chatInterval)
                }
            }
        }
    }

    // MARK: - Tabs from the phone

    private func openTab(in spaceID: String?, agent: String, for key: ObjectIdentifier) {
        let store = WorkspaceStore.shared
        let space = spaceID ?? store.state.activeSpaceID
        guard store.state.spaces.contains(where: { $0.id == space }) else {
            peers[key]?.channel.send(ServerMessage.error("That space is gone."))
            return
        }
        let folder = Self.newTabFolder(in: space)
        let tab: WorkspaceTab?
        if agent.isEmpty {
            tab = store.createTab(in: space, cwd: folder)
        } else if let cli = AgentCLI(rawValue: agent), AgentLauncher.shared.installed.contains(cli) {
            tab = store.createAgentTab(cli, in: space, cwd: folder)
        } else {
            tab = nil
        }
        guard let paneID = tab?.rootNode.allTerminalPaneIDs.first else {
            peers[key]?.channel.send(ServerMessage.error("That agent isn't installed on the Mac."))
            return
        }
        peers[key]?.channel.send(ServerMessage.opened(paneID: paneID))
    }

    /// Where a tab opened from the phone starts, following Settings › General like ⌘T: the
    /// folder of the space's most recently used pane, the space's folder, or home.
    private static func newTabFolder(in spaceID: String) -> String? {
        let store = WorkspaceStore.shared
        switch ArctySettings.shared.newTabLocation {
        case .home:
            return FileManager.default.homeDirectoryForCurrentUser.path
        case .spaceFolder:
            return nil
        case .currentFolder:
            let ids = store.state.tabs.filter { $0.spaceID == spaceID }.flatMap(\.rootNode.allTerminalPaneIDs)
            return ids.compactMap { store.state.panes[$0] }.max { $0.lastActiveAt < $1.lastActiveAt }?.cwd
        }
    }

    // MARK: - Chat

    private static let chatInterval: Duration = .milliseconds(800)

    /// Sends the pane's conversation when its transcript changed. A conversation that hasn't been
    /// matched to the pane yet (an agent that just started) is looked for every few seconds.
    private func refreshChat(_ key: ObjectIdentifier) {
        guard let peer = peers[key], !peer.chatReading, let paneID = peer.chatPane,
              let pane = WorkspaceStore.shared.state.panes[paneID] else { return }
        let retryDue = Date().timeIntervalSince(peer.lastChatMatch) > 4
        // Claude Code says which conversation its process is having; other agents are matched
        // by folder (ConversationKeeper), which a fresh conversation needs a moment for.
        let agent = pane.agentCLI
        let pid = agent == .claude ? AgentProcessMonitor.shared.agentPID(for: paneID) : nil
        let matched = pane.agentSession.flatMap { $0.agent == agent ? $0 : nil }
        guard AgentTranscript.agents.contains(agent), pid != nil || matched != nil else {
            chatNotFound(peer, paneID)
            if retryDue {
                peer.lastChatMatch = Date()
                ConversationKeeper.track()
            }
            return
        }
        // A conversation whose file wasn't there is looked for again only now and then.
        if peer.chatSignature == Self.chatMissing, !retryDue { return }
        peer.chatReading = true
        let last = peer.chatSignature
        Task.detached(priority: .userInitiated) {
            let exact = pid.flatMap(AgentSessionHistory.claudeLiveSession(pid:)).map {
                AgentSessionRef(agent: .claude, sessionID: $0, title: "")
            }
            let ref = exact ?? matched
            let signature = ref.flatMap(AgentTranscript.signature)
            let items = signature != nil && signature != last ? ref.flatMap { AgentTranscript.items($0) } : nil
            await MainActor.run {
                let server = RemoteServer.shared
                guard let peer = server.peers[key] else { return }
                peer.chatReading = false
                guard peer.chatPane == paneID else { return }
                guard let signature else {
                    peer.lastChatMatch = Date()
                    return server.chatNotFound(peer, paneID)
                }
                guard let items else { return }
                peer.chatSignature = signature
                peer.channel.send(ServerMessage.chat(RemoteChat(paneID: paneID, found: true, items: items)))
            }
        }
    }

    private static let chatMissing = "missing"

    private func chatNotFound(_ peer: Peer, _ paneID: String) {
        guard peer.chatSignature != Self.chatMissing else { return }
        peer.chatSignature = Self.chatMissing
        peer.channel.send(ServerMessage.chat(RemoteChat(paneID: paneID, found: false, items: [])))
    }

    /// Saves a photo from the phone next to clipboard captures and pastes its path into the pane,
    /// as dropping a file on the terminal would: Claude Code, Codex and the like attach it.
    private func attach(_ data: Data, to paneID: String, for key: ObjectIdentifier) {
        guard let pane = WorkspaceStore.shared.state.panes[paneID] else {
            peers[key]?.channel.send(ServerMessage.error("That pane is gone."))
            return
        }
        let ext: String
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            ext = "jpg"
        } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            ext = "png"
        } else {
            peers[key]?.channel.send(ServerMessage.error("That isn't a JPEG or PNG image."))
            return
        }
        guard data.count <= RemoteProtocol.maxImageSize,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            peers[key]?.channel.send(ServerMessage.error("Couldn't read that image."))
            return
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/arcty/captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let file = dir.appendingPathComponent("phone-\(formatter.string(from: Date())).\(ext)")
        guard (try? data.write(to: file, options: .atomic)) != nil else {
            peers[key]?.channel.send(ServerMessage.error("Couldn't save the image on the Mac."))
            return
        }
        let path = file.path.replacingOccurrences(of: " ", with: "\\ ") + " "
        if let view = TabSleepingController.shared.existingSurface(for: paneID), view.surface != nil {
            // Ghostty brackets the paste only if the program asked for it.
            view.pasteText(path)
            refreshScreen(key)
        } else {
            let session = pane.zmxSessionName
            Task.detached(priority: .userInitiated) {
                ZmxSessionManager.shared.sendText(path, to: session, bracketedPaste: true)
                try? await Task.sleep(for: .milliseconds(60))
                await MainActor.run { RemoteServer.shared.refreshScreen(key) }
            }
        }
    }

    private func type(_ text: String, into paneID: String, for key: ObjectIdentifier) {
        guard let pane = WorkspaceStore.shared.state.panes[paneID] else {
            peers[key]?.channel.send(ServerMessage.error("That pane is gone."))
            return
        }
        let session = pane.zmxSessionName
        Task.detached(priority: .userInitiated) {
            ZmxSessionManager.shared.sendText(text, to: session)
            // Show the effect right away instead of at the next poll.
            try? await Task.sleep(for: .milliseconds(60))
            await MainActor.run { RemoteServer.shared.refreshScreen(key) }
        }
    }

    private func refreshScreen(_ key: ObjectIdentifier) {
        guard let peer = peers[key], !peer.capturing, let paneID = peer.watchedPane,
              let session = WorkspaceStore.shared.state.panes[paneID]?.zmxSessionName else { return }
        peer.capturing = true
        Task.detached(priority: .userInitiated) {
            let vt = ZmxSessionManager.shared.captureScreen(sessionName: session, vt: true)
            await MainActor.run {
                guard let peer = RemoteServer.shared.peers[key] else { return }
                peer.capturing = false
                guard let vt, peer.watchedPane == paneID, vt != peer.lastScreen else { return }
                peer.lastScreen = vt
                peer.channel.send(ServerMessage.screen(RemoteScreen(paneID: paneID, vt: vt)))
            }
        }
    }

    // MARK: - State

    private func scheduleStatePush() {
        guard !peers.isEmpty, !statePushPending else { return }
        statePushPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.statePushPending = false
            let state = self.makeState()
            guard state != self.lastState else { return }
            self.lastState = state
            for peer in self.peers.values { peer.channel.send(ServerMessage.state(state)) }
        }
    }

    private func makeState() -> RemoteState {
        let store = WorkspaceStore.shared
        let spaces = store.state.spaces.map { RemoteSpace(id: $0.id, name: $0.name, colorHex: $0.accentHex) }
        var panes: [RemotePane] = []
        for space in store.state.spaces {
            for tab in store.state.tabs where tab.spaceID == space.id {
                let ids = tab.rootNode.allTerminalPaneIDs
                let names = store.paneNames(in: tab)
                for id in ids {
                    guard let pane = store.state.panes[id] else { continue }
                    var name = names[id] ?? pane.displayName
                    if ids.count == 1, let custom = tab.customTitle, !custom.isEmpty { name = custom }
                    panes.append(RemotePane(
                        id: id, spaceID: space.id, tabID: tab.id, name: name,
                        agent: pane.agentCLI == .none ? "" : pane.agentCLI.rawValue,
                        activity: RemoteActivity(pane.activity),
                        topic: pane.agentTopic,
                        folder: WorkspaceStore.folderLabel(for: pane.cwd),
                        branch: pane.gitBranch,
                        command: pane.agentCLI == .none ? pane.runningCommand : nil,
                        order: panes.count
                    ))
                }
            }
        }
        let theme = ThemeEngine.shared.terminalColors.flatMap { colors in
            colors.ansi.count == 16 ? RemoteTheme(background: colors.background, foreground: colors.foreground, ansi: colors.ansi) : nil
        }
        return RemoteState(spaces: spaces, panes: panes, theme: theme, agents: AgentLauncher.shared.offered.map(\.rawValue))
    }

    // MARK: - Storage & environment

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppProfile.supportDirectoryName, isDirectory: true)
            .appendingPathComponent("Remote", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    private struct StoredIdentity: Codable {
        var key: String
        var macID: String
    }

    /// The Mac's long-term key. Kept in a 0600 file: a Keychain item would prompt on every
    /// rebuild of an ad-hoc signed app.
    private static func loadIdentity() -> (key: Noise.PrivateKey, macID: String) {
        if let stored = load(StoredIdentity.self, from: "identity.json"),
           let raw = Data(base64URLEncoded: stored.key),
           let key = try? Noise.PrivateKey(rawRepresentation: raw) {
            return (key, stored.macID)
        }
        let key = Noise.PrivateKey()
        let macID = UUID().uuidString.lowercased()
        let stored = StoredIdentity(key: key.rawRepresentation.base64URLEncoded, macID: macID)
        if let data = try? JSONEncoder().encode(stored) {
            let url = directory.appendingPathComponent("identity.json")
            FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
        return (key, macID)
    }

    private static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: Self.directory.appendingPathComponent(name), options: .atomic)
    }

    /// Tailscale's CGNAT range, 100.64.0.0/10.
    static func isTailnet(_ ip: String) -> Bool {
        let octets = ip.split(separator: ".").compactMap { Int($0) }
        return octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
    }

    /// Addresses a phone can try when Bonjour doesn't find the Mac: LAN and Tailscale IPv4
    /// addresses, then the .local name.
    static func reachableHosts() -> [String] {
        var lan: [String] = [], tailnet: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let octets = ip.split(separator: ".").compactMap { Int($0) }
            guard octets.count == 4,
                  octets[0] != 169, // link-local
                  !(octets[0] == 198 && (18...19).contains(octets[1])) // proxy tools' virtual TUN (fake-IP)
            else { continue }
            if isTailnet(ip) {
                tailnet.append(ip)
            } else {
                lan.append(ip)
            }
        }
        var hosts = lan + tailnet
        if let local = SCDynamicStoreCopyLocalHostName(nil) as String? { hosts.append(local + ".local") }
        var seen = Set<String>()
        return hosts.filter { seen.insert($0).inserted }
    }
}

extension RemoteActivity {
    init(_ activity: PaneActivity) {
        switch activity {
        case .idle: self = .idle
        case .busy: self = .busy
        case .working: self = .working
        case .waiting: self = .waiting
        case .finished: self = .finished
        }
    }
}
