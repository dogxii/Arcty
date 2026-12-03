import ArctyRemoteKit
import Foundation
import Security

/// This phone's long-term key: its identity toward every Mac it pairs with. Lives in the
/// Keychain, this device only (not in backups or iCloud Keychain), so a restored phone pairs anew.
enum PhoneIdentity {
    private static let service = "dev.arcty.remote.identity"
    private static let account = "phone"

    static let key: Noise.PrivateKey = {
        switch load() {
        case .found(let key): return key
        case .missing: return loadFile() ?? create()
        // The Keychain is there but failed (locked, interrupted): never replace the key then —
        // that would silently unpair this phone from every Mac. Use a throwaway key this launch.
        case .unavailable: return loadFile() ?? Noise.PrivateKey()
        }
    }()

    private enum Lookup { case found(Noise.PrivateKey), missing, unavailable }

    private static func load() -> Lookup {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data, let key = try? Noise.PrivateKey(rawRepresentation: data) else { return .unavailable }
            return .found(key)
        case errSecItemNotFound:
            return .missing
        case errSecMissingEntitlement, errSecNotAvailable:
            return .missing // no Keychain at all (unsigned simulator build): the file fallback
        default:
            return .unavailable
        }
    }

    private static func create() -> Noise.PrivateKey {
        let key = Noise.PrivateKey()
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: key.rawRepresentation
        ]
        SecItemDelete(attributes as CFDictionary)
        if SecItemAdd(attributes as CFDictionary, nil) != errSecSuccess {
            // No Keychain (unsigned simulator build): keep it in a protected file instead of
            // silently becoming a new phone on every launch.
            try? key.rawRepresentation.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return key
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("identity.key")
    }

    private static func loadFile() -> Noise.PrivateKey? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? Noise.PrivateKey(rawRepresentation: data)
    }
}
