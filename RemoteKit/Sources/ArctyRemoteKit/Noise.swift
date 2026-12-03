import CryptoKit
import Foundation

/// `Noise_IK_25519_ChaChaPoly_SHA256` (https://noiseprotocol.org/noise.html), on CryptoKit.
///
/// IK fits pairing: the phone learns the Mac's static key from the QR code, so its first message
/// is already encrypted to the Mac and authenticates the phone (`es`, `s`, `ss`); the Mac's reply
/// (`e`, `ee`, `se`) completes forward secrecy. The pairing code travels inside message 1, so only
/// the real Mac can read it.
public enum Noise {
    public static let protocolName = "Noise_IK_25519_ChaChaPoly_SHA256"
    public static let keyLength = 32
    static let tagLength = 16

    public enum Failure: Error, Equatable {
        case badMessage
        case decryptFailed
        case badPublicKey
        case nonceExhausted
    }

    public typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey

    static func dh(_ priv: PrivateKey, _ pub: Data) throws -> Data {
        guard pub.count == keyLength,
              let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: pub) else { throw Failure.badPublicKey }
        let shared = try priv.sharedSecretFromKeyAgreement(with: key)
        return shared.withUnsafeBytes { Data($0) }
    }

    static func hmac(_ key: Data, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// Noise's two-output HKDF.
    static func hkdf(_ chainingKey: Data, _ ikm: Data) -> (Data, Data) {
        let temp = hmac(chainingKey, ikm)
        let out1 = hmac(temp, Data([1]))
        let out2 = hmac(temp, out1 + Data([2]))
        return (out1, out2)
    }
}

/// A Noise CipherState: one key, one 64-bit counter nonce.
public struct NoiseCipher: Sendable {
    private let key: SymmetricKey
    private(set) var nonce: UInt64 = 0

    init(key: Data) {
        self.key = SymmetricKey(data: key)
    }

    private static func chachaNonce(_ n: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: n.littleEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    mutating func encrypt(ad: Data, _ plaintext: Data) throws -> Data {
        guard nonce < .max else { throw Noise.Failure.nonceExhausted }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: Self.chachaNonce(nonce), authenticating: ad)
        nonce += 1
        return Data(box.ciphertext) + Data(box.tag) // fresh, zero-based storage
    }

    mutating func decrypt(ad: Data, _ ciphertext: Data) throws -> Data {
        guard nonce < .max else { throw Noise.Failure.nonceExhausted }
        guard ciphertext.count >= Noise.tagLength else { throw Noise.Failure.badMessage }
        let body = Data(ciphertext.prefix(ciphertext.count - Noise.tagLength))
        let tag = Data(ciphertext.suffix(Noise.tagLength))
        do {
            let box = try ChaChaPoly.SealedBox(nonce: Self.chachaNonce(nonce), ciphertext: body, tag: tag)
            let plaintext = try ChaChaPoly.open(box, using: key, authenticating: ad)
            nonce += 1
            return plaintext
        } catch {
            throw Noise.Failure.decryptFailed
        }
    }
}

/// Noise SymmetricState.
struct NoiseSymmetricState {
    private(set) var chainingKey: Data
    private(set) var hash: Data
    private var cipher: NoiseCipher?

    init(prologue: Data) {
        let name = Data(Noise.protocolName.utf8)
        hash = name.count <= 32 ? name + Data(count: 32 - name.count) : Data(SHA256.hash(data: name))
        chainingKey = hash
        mixHash(prologue)
    }

    mutating func mixHash(_ data: Data) {
        hash = Data(SHA256.hash(data: hash + data))
    }

    mutating func mixKey(_ ikm: Data) {
        let (ck, k) = Noise.hkdf(chainingKey, ikm)
        chainingKey = ck
        cipher = NoiseCipher(key: k)
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        guard var c = cipher else {
            mixHash(plaintext)
            return plaintext
        }
        let ciphertext = try c.encrypt(ad: hash, plaintext)
        cipher = c
        mixHash(ciphertext)
        return ciphertext
    }

    mutating func decryptAndHash(_ ciphertext: Data) throws -> Data {
        guard var c = cipher else {
            mixHash(ciphertext)
            return ciphertext
        }
        let plaintext = try c.decrypt(ad: hash, ciphertext)
        cipher = c
        mixHash(ciphertext)
        return plaintext
    }

    func split() -> (NoiseCipher, NoiseCipher) {
        let (k1, k2) = Noise.hkdf(chainingKey, Data())
        return (NoiseCipher(key: k1), NoiseCipher(key: k2))
    }
}

/// Keys for the encrypted session after the handshake. Each direction has its own key and
/// counter; a dropped, reordered or replayed message fails to decrypt.
public struct NoiseTransport: Sendable {
    var sender: NoiseCipher
    var receiver: NoiseCipher
    /// Unique per session; both sides see the same value.
    public let handshakeHash: Data

    public mutating func seal(_ plaintext: Data) throws -> Data {
        try sender.encrypt(ad: Data(), plaintext)
    }

    public mutating func open(_ ciphertext: Data) throws -> Data {
        try receiver.decrypt(ad: Data(), ciphertext)
    }
}

/// The phone's side: knows the Mac's static key in advance.
public struct NoiseIKInitiator {
    private var state: NoiseSymmetricState
    private let localStatic: Noise.PrivateKey
    private let localEphemeral: Noise.PrivateKey
    private let remoteStatic: Data

    public init(localStatic: Noise.PrivateKey, remoteStatic: Data, prologue: Data, ephemeral: Noise.PrivateKey = .init()) {
        self.localStatic = localStatic
        self.remoteStatic = remoteStatic
        self.localEphemeral = ephemeral
        state = NoiseSymmetricState(prologue: prologue)
        state.mixHash(remoteStatic) // pre-message: <- s
    }

    /// -> e, es, s, ss
    public mutating func writeMessage1(payload: Data) throws -> Data {
        let e = localEphemeral.publicKey.rawRepresentation
        var out = e
        state.mixHash(e)
        state.mixKey(try Noise.dh(localEphemeral, remoteStatic))
        out += try state.encryptAndHash(localStatic.publicKey.rawRepresentation)
        state.mixKey(try Noise.dh(localStatic, remoteStatic))
        out += try state.encryptAndHash(payload)
        return out
    }

    /// <- e, ee, se
    public mutating func readMessage2(_ message: Data) throws -> (payload: Data, transport: NoiseTransport) {
        guard message.count >= Noise.keyLength + Noise.tagLength else { throw Noise.Failure.badMessage }
        let re = Data(message.prefix(Noise.keyLength))
        state.mixHash(re)
        state.mixKey(try Noise.dh(localEphemeral, re))
        state.mixKey(try Noise.dh(localStatic, re))
        let payload = try state.decryptAndHash(Data(message.dropFirst(Noise.keyLength)))
        let (c1, c2) = state.split()
        return (payload, NoiseTransport(sender: c1, receiver: c2, handshakeHash: state.hash))
    }
}

/// The Mac's side: learns (and must then authorize) the phone's static key from message 1.
public struct NoiseIKResponder {
    private var state: NoiseSymmetricState
    private let localStatic: Noise.PrivateKey
    private let localEphemeral: Noise.PrivateKey
    private var remoteEphemeral = Data()
    private var remoteStatic = Data()

    public init(localStatic: Noise.PrivateKey, prologue: Data, ephemeral: Noise.PrivateKey = .init()) {
        self.localStatic = localStatic
        self.localEphemeral = ephemeral
        state = NoiseSymmetricState(prologue: prologue)
        state.mixHash(localStatic.publicKey.rawRepresentation) // pre-message: <- s
    }

    /// -> e, es, s, ss. Returns the initiator's static public key: authorize it before replying.
    public mutating func readMessage1(_ message: Data) throws -> (remoteStatic: Data, payload: Data) {
        let sealedStatic = Noise.keyLength + Noise.tagLength
        guard message.count >= Noise.keyLength + sealedStatic + Noise.tagLength else { throw Noise.Failure.badMessage }
        remoteEphemeral = Data(message.prefix(Noise.keyLength))
        state.mixHash(remoteEphemeral)
        state.mixKey(try Noise.dh(localStatic, remoteEphemeral))
        let rest = Data(message.dropFirst(Noise.keyLength))
        remoteStatic = try state.decryptAndHash(Data(rest.prefix(sealedStatic)))
        state.mixKey(try Noise.dh(localStatic, remoteStatic))
        let payload = try state.decryptAndHash(Data(rest.dropFirst(sealedStatic)))
        return (remoteStatic, payload)
    }

    /// <- e, ee, se
    public mutating func writeMessage2(payload: Data) throws -> (message: Data, transport: NoiseTransport) {
        let e = localEphemeral.publicKey.rawRepresentation
        var out = e
        state.mixHash(e)
        state.mixKey(try Noise.dh(localEphemeral, remoteEphemeral))
        state.mixKey(try Noise.dh(localEphemeral, remoteStatic))
        out += try state.encryptAndHash(payload)
        let (c1, c2) = state.split()
        return (out, NoiseTransport(sender: c2, receiver: c1, handshakeHash: state.hash))
    }
}
