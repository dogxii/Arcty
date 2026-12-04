import AppKit
import ArctyRemoteKit
import Foundation
import Network

/// The Mac's standing connection to its relay room (see `Relay` and relay/src/index.js).
///
/// Kept open while Settings › iPhone allows it: the relay holds it for free while nothing
/// happens, and it is how a phone elsewhere knocks. Each knock becomes its own WebSocket, which
/// `RemoteServer` accepts exactly like a phone on the same Wi-Fi.
@MainActor
final class RemoteRelayLink {
    enum Status: Equatable {
        case off
        case connecting
        case connected
        case unreachable
    }

    private(set) var status: Status = .off { didSet { if status != oldValue { onStatus(status) } } }
    let room: String
    private(set) var url = ""
    private let secret: String
    private var allowed: [String] = []
    private var control: NWConnection?
    private var retryDelay: TimeInterval = 2
    private var retry: DispatchWorkItem?
    private var keepalive: Timer?
    private var pathMonitor: NWPathMonitor?
    private var seenPath = false
    private var wakeObserver: NSObjectProtocol?
    private let onStatus: (Status) -> Void
    private let onIncoming: (NWConnection) -> Void

    init(secret: String, onStatus: @escaping (Status) -> Void, onIncoming: @escaping (NWConnection) -> Void) {
        self.secret = secret
        self.room = Relay.room(forSecret: secret)
        self.onStatus = onStatus
        self.onIncoming = onIncoming
    }

    func start(url: String) {
        if self.url == url, status != .off { return }
        stop()
        self.url = url
        retryDelay = 2
        connect()
        // A new network or waking up: the old socket is likely dead, don't wait to find out.
        let monitor = NWPathMonitor()
        seenPath = false
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // The first update is the current path, not a change.
                    guard self.seenPath else { self.seenPath = true; return }
                    if path.status == .satisfied { self.reconnectNow() }
                }
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnectNow() }
        }
    }

    func stop() {
        retry?.cancel()
        retry = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        teardown()
        url = ""
        status = .off
    }

    /// Token hashes of the phones that may knock (paired phones, plus a pairing code's token).
    func setAllowed(_ hashes: [String]) {
        guard hashes != allowed else { return }
        allowed = hashes
        if status == .connected { sendAllowed() }
    }

    private func connect() {
        guard !url.isEmpty, let connection = Relay.connection(
            base: url, path: "mac", headers: [("x-arcty-room", room), ("x-arcty-secret", secret)]
        ) else {
            status = .unreachable
            return
        }
        status = .connecting
        control = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, connection === self.control else { return }
                switch state {
                case .ready:
                    self.status = .connected
                    self.retryDelay = 2
                    self.sendAllowed()
                    self.receive(on: connection)
                    self.startKeepalive()
                case .waiting, .failed:
                    self.failed()
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func receive(on connection: NWConnection) {
        Relay.receiveText(on: connection) { [weak self] text in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, connection === self.control else { return }
                    guard let text else { return self.failed() }
                    if let data = text.data(using: .utf8),
                       let message = try? JSONDecoder().decode(Incoming.self, from: data) {
                        self.pickUp(message.incoming)
                    }
                    self.receive(on: connection)
                }
            }
        }
    }

    private struct Incoming: Decodable { let incoming: String }

    private func pickUp(_ session: String) {
        guard let connection = Relay.connection(base: url, path: "accept", headers: [
            ("x-arcty-room", room), ("x-arcty-secret", secret), ("x-arcty-session", session)
        ]) else { return }
        onIncoming(connection)
    }

    private func sendAllowed() {
        guard let control, let data = try? JSONEncoder().encode(["allow": allowed]) else { return }
        Relay.sendText(String(decoding: data, as: UTF8.self), on: control)
    }

    private func startKeepalive() {
        keepalive?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let control = self?.control else { return }
                Relay.sendText("ping", on: control)
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        keepalive = timer
    }

    private func failed() {
        teardown()
        status = .unreachable
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.connect() }
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 60)
    }

    private func reconnectNow() {
        guard !url.isEmpty else { return }
        retry?.cancel()
        teardown()
        retryDelay = 2
        connect()
    }

    private func teardown() {
        keepalive?.invalidate()
        keepalive = nil
        control?.stateUpdateHandler = nil
        control?.cancel()
        control = nil
    }
}
