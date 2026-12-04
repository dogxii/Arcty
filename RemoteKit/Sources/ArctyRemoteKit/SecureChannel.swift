import Foundation
import Network

/// An end-to-end encrypted, mutually authenticated message pipe, over TCP on the same network or
/// over a relay's WebSocket from anywhere (`Relay`).
///
/// Wire format: over TCP every frame is a 4-byte big-endian length followed by that many bytes;
/// over a WebSocket every frame is one binary message. The first two frames are the Noise IK
/// handshake; every later frame is one encrypted message (JSON inside).
/// All state lives on `queue`; callbacks run there too.
public final class SecureChannel: @unchecked Sendable {
    public enum Failure: Error, Equatable {
        case closed
        case timedOut
        case badFrame
        case rejected
        case incompatible(Int)
        case unreachable(String)
    }

    public let queue: DispatchQueue
    /// The other side's static public key (the phone's identity, on the Mac).
    public let remoteStatic: Data
    private let connection: NWConnection
    private var transport: NoiseTransport
    private var onMessage: (@Sendable (Data) -> Void)?
    private var onClose: (@Sendable (Error?) -> Void)?
    private var isClosed = false

    private init(connection: NWConnection, queue: DispatchQueue, transport: NoiseTransport, remoteStatic: Data) {
        self.connection = connection
        self.queue = queue
        self.transport = transport
        self.remoteStatic = remoteStatic
    }

    public static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 6
        return NWParameters(tls: nil, tcp: tcp)
    }

    /// Starts delivering decrypted messages. Call once, right after the handshake.
    public func start(onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        queue.async {
            self.onMessage = onMessage
            self.onClose = onClose
            self.receiveLoop()
        }
    }

    public func send(_ plaintext: Data) {
        queue.async {
            guard !self.isClosed else { return }
            do {
                Self.writeFrame(try self.transport.seal(plaintext), on: self.connection) { [weak self] error in
                    if let error { self?.close(error) }
                }
            } catch {
                self.close(error)
            }
        }
    }

    public func send<T: Encodable>(_ message: T) {
        guard let data = try? RemoteCoding.encode(message) else { return }
        send(data)
    }

    public func close(_ error: Error? = nil) {
        queue.async {
            guard !self.isClosed else { return }
            self.isClosed = true
            self.connection.cancel()
            let handler = self.onClose
            self.onClose = nil
            self.onMessage = nil
            handler?(error)
        }
    }

    private func receiveLoop() {
        Self.readFrame(on: connection) { [weak self] result in
            guard let self, !self.isClosed else { return }
            switch result {
            case .failure(let error):
                self.close(error)
            case .success(let frame):
                do {
                    let plaintext = try self.transport.open(frame)
                    self.onMessage?(plaintext)
                    self.receiveLoop()
                } catch {
                    // Tampered, replayed or out of order: the session is no longer trustworthy.
                    self.close(error)
                }
            }
        }
    }

    // MARK: - Phone side

    /// Connects to a Mac and runs the handshake. Fails with `.rejected` if the Mac doesn't
    /// accept this phone (not paired, or a wrong / expired pairing code).
    public static func connect(
        to endpoint: NWEndpoint,
        identity: Noise.PrivateKey,
        macKey: Data,
        hello: ClientHello,
        timeout: TimeInterval = 8
    ) async throws -> (SecureChannel, ServerHello) {
        try await handshake(NWConnection(to: endpoint, using: parameters()), viaRelay: false,
                            identity: identity, macKey: macKey, hello: hello, timeout: timeout)
    }

    /// Connects to a Mac through its relay room. The relay answers "ready" once the Mac has
    /// picked up; the handshake runs end to end after that.
    public static func connect(
        relay: RelayAddress,
        identity: Noise.PrivateKey,
        macKey: Data,
        hello: ClientHello,
        timeout: TimeInterval = 10
    ) async throws -> (SecureChannel, ServerHello) {
        guard let connection = Relay.connection(base: relay.url, path: "phone",
                                                headers: [("x-arcty-room", relay.room), ("x-arcty-token", relay.token)])
        else { throw Failure.unreachable("Bad relay address") }
        return try await handshake(connection, viaRelay: true, identity: identity, macKey: macKey, hello: hello, timeout: timeout)
    }

    private static func handshake(
        _ connection: NWConnection,
        viaRelay: Bool,
        identity: Noise.PrivateKey,
        macKey: Data,
        hello: ClientHello,
        timeout: TimeInterval
    ) async throws -> (SecureChannel, ServerHello) {
        let queue = DispatchQueue(label: "arcty.remote.channel")
        let once = Once<Result<(SecureChannel, ServerHello), Error>>()

        return try await withCheckedThrowingContinuation { continuation in
            @Sendable func finish(_ result: Result<(SecureChannel, ServerHello), Error>) {
                guard once.claim() else { return }
                if case .failure = result { connection.cancel() }
                connection.stateUpdateHandler = nil
                continuation.resume(with: result)
            }

            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(Failure.timedOut)) }

            @Sendable func start() {
                let initiator = Box(NoiseIKInitiator(localStatic: identity, remoteStatic: macKey, prologue: RemoteProtocol.prologue))
                do {
                    let message1 = try initiator.value.writeMessage1(payload: RemoteCoding.encode(hello))
                    writeFrame(message1, on: connection) { error in
                        if let error { finish(.failure(error)) }
                    }
                    readFrame(on: connection) { result in
                        switch result {
                        case .failure:
                            // The Mac hangs up instead of answering phones it doesn't accept.
                            finish(.failure(Failure.rejected))
                        case .success(let message2):
                            do {
                                let (payload, transport) = try initiator.value.readMessage2(message2)
                                let server = try RemoteCoding.decode(ServerHello.self, from: payload)
                                guard server.protocolVersion == RemoteProtocol.version else {
                                    throw Failure.incompatible(server.protocolVersion)
                                }
                                let channel = SecureChannel(connection: connection, queue: queue, transport: transport, remoteStatic: macKey)
                                finish(.success((channel, server)))
                            } catch {
                                finish(.failure(error))
                            }
                        }
                    }
                } catch {
                    finish(.failure(error))
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard viaRelay else { return start() }
                    Relay.receiveText(on: connection) { text in
                        // Anything else: the Mac didn't pick up (offline, or this phone isn't allowed).
                        text == "ready" ? start() : finish(.failure(Failure.unreachable("Mac not reachable through the relay")))
                    }
                case .waiting(let error), .failed(let error):
                    finish(.failure(Failure.unreachable(error.localizedDescription)))
                case .cancelled:
                    finish(.failure(Failure.closed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    // MARK: - Mac side

    /// Runs the responder handshake on an incoming connection. `authorize` decides (and may hop
    /// threads to do so) whether this phone gets in; refused connections are dropped silently.
    public static func accept(
        _ connection: NWConnection,
        identity: Noise.PrivateKey,
        timeout: TimeInterval = 10,
        authorize: @escaping @Sendable (_ phoneKey: Data, _ hello: ClientHello, _ reply: @escaping @Sendable (ServerHello?) -> Void) -> Void,
        completion: @escaping @Sendable (Result<(SecureChannel, ClientHello), Error>) -> Void
    ) {
        let queue = DispatchQueue(label: "arcty.remote.peer")
        let once = Once<Result<(SecureChannel, ClientHello), Error>>()
        @Sendable func finish(_ result: Result<(SecureChannel, ClientHello), Error>) {
            guard once.claim() else { return }
            if case .failure = result { connection.cancel() }
            connection.stateUpdateHandler = nil
            completion(result)
        }
        queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(Failure.timedOut)) }

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                readFrame(on: connection) { result in
                    guard case .success(let message1) = result else { return finish(.failure(Failure.closed)) }
                    var responder = NoiseIKResponder(localStatic: identity, prologue: RemoteProtocol.prologue)
                    do {
                        let (phoneKey, payload) = try responder.readMessage1(message1)
                        let hello = try RemoteCoding.decode(ClientHello.self, from: payload)
                        guard hello.protocolVersion == RemoteProtocol.version else { throw Failure.incompatible(hello.protocolVersion) }
                        let box = Box(responder)
                        authorize(phoneKey, hello) { server in
                            queue.async {
                                guard let server else { return finish(.failure(Failure.rejected)) }
                                do {
                                    let (message2, transport) = try box.value.writeMessage2(payload: RemoteCoding.encode(server))
                                    writeFrame(message2, on: connection) { error in
                                        if let error { finish(.failure(error)) }
                                    }
                                    let channel = SecureChannel(connection: connection, queue: queue, transport: transport, remoteStatic: phoneKey)
                                    finish(.success((channel, hello)))
                                } catch {
                                    finish(.failure(error))
                                }
                            }
                        }
                    } catch {
                        finish(.failure(error))
                    }
                }
            case .failed(let error):
                finish(.failure(error))
            case .cancelled:
                finish(.failure(Failure.closed))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    // MARK: - Framing

    static func writeFrame(_ data: Data, on connection: NWConnection, completion: @escaping @Sendable (Error?) -> Void) {
        if Relay.isWebSocket(connection) {
            let context = NWConnection.ContentContext(identifier: "frame", metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
            connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { completion($0) })
            return
        }
        var length = UInt32(data.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(data)
        connection.send(content: frame, completion: .contentProcessed { completion($0) })
    }

    static func readFrame(on connection: NWConnection, completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
        if Relay.isWebSocket(connection) {
            connection.receiveMessage { data, context, _, error in
                if let error { return completion(.failure(error)) }
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                guard meta?.opcode == .binary, let data, !data.isEmpty else {
                    return completion(.failure(meta?.opcode == .close || data == nil ? Failure.closed : Failure.badFrame))
                }
                guard data.count <= RemoteProtocol.maxFrameSize else { return completion(.failure(Failure.badFrame)) }
                completion(.success(data))
            }
            return
        }
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, error in
            if let error { return completion(.failure(error)) }
            guard let header, header.count == 4 else { return completion(.failure(Failure.closed)) }
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            guard length > 0, length <= RemoteProtocol.maxFrameSize else { return completion(.failure(Failure.badFrame)) }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                if let error { return completion(.failure(error)) }
                guard let body, body.count == length else { return completion(.failure(Failure.closed)) }
                completion(.success(body))
            }
        }
    }
}

/// First caller wins (timeouts vs. results).
final class Once<T>: @unchecked Sendable {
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

/// Mutable holder for a value used across a callback hop on one queue.
final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
