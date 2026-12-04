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

    let macID: String
    let macName: String
    private let identity: Noise.PrivateKey
    private var listener: NWListener?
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
    }

    /// Follows Settings › iPhone. Call once at launch.
    func bind() {
        ArctySettings.shared.$remoteEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in on ? self?.start() : self?.stop() }
            .store(in: &cancellables)

        WorkspaceStore.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleStatePush() }
            .store(in: &cancellables)
    }

    // MARK: - Listener

    private func start() {
        guard listener == nil else { return }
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

    private func accept(_ connection: NWConnection) {
        let reply = ServerHello(macID: macID, macName: macName, appVersion: Self.appVersion)
        SecureChannel.accept(connection, identity: identity, authorize: { key, hello, answer in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let ok = RemoteServer.shared.authorize(phoneKey: key, hello: hello)
                    answer(ok ? reply : nil)
                }
            }
        }, completion: { result in
            guard case .success(let (channel, _)) = result else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { RemoteServer.shared.connected(channel) }
            }
        })
    }

    // MARK: - Pairing & devices

    /// Shows a fresh one-time code for the next phone.
    func beginPairing() {
        failedPairingAttempts = 0
        pairing = PairingLink(
            macID: macID, macName: macName, macKey: identity.publicKey.rawRepresentation,
            code: PairingLink.makeCode(), port: Self.port, hosts: Self.reachableHosts()
        )
        pairingExpiresAt = Date().addingTimeInterval(Self.pairingLifetime)
    }

    func endPairing() {
        pairing = nil
        pairingExpiresAt = nil
    }

    func removeDevice(_ id: String) {
        devices.removeAll { $0.id == id }
        save(devices, to: "devices.json")
        for (key, peer) in peers where peer.deviceID == id {
            peer.channel.close()
            peers[key] = nil
        }
        connectedDeviceIDs.remove(id)
    }

    private func authorize(phoneKey: Data, hello: ClientHello) -> Bool {
        guard listener != nil else { return false }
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
        devices.append(RemoteDevice(id: id, name: hello.deviceName, pairedAt: Date(), lastSeenAt: Date()))
        save(devices, to: "devices.json")
        endPairing() // single use
        return true
    }

    // MARK: - Sessions

    private func connected(_ channel: SecureChannel) {
        let deviceID = channel.remoteStatic.base64URLEncoded
        // Removed while the handshake was in flight, or the server was turned off.
        guard listener != nil, devices.contains(where: { $0.id == deviceID }) else {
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
        channel.send(ServerMessage.state(lastState ?? makeState()))
    }

    private func disconnected(_ key: ObjectIdentifier) {
        guard let peer = peers.removeValue(forKey: key) else { return }
        peer.screenTask?.cancel()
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
        }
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
        return RemoteState(spaces: spaces, panes: panes, theme: theme)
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
            if octets[0] == 100, (64...127).contains(octets[1]) {
                tailnet.append(ip) // Tailscale CGNAT range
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
