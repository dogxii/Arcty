import ArctyRemoteKit
import Foundation
import SwiftUI

/// A Mac this phone paired with.
struct PairedMac: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    /// The Mac's static public key (from the QR code).
    var key: Data
    var hosts: [String]
    var port: UInt16
    var pairedAt: Date
    /// How to reach the Mac from other networks; the Mac sends it (and this phone's token).
    var relay: RelayAddress?
    /// Optional phone-side override for the relay base URL (keeps the pairing's room and token).
    var customRelayURL: String?
    /// Optional phone-side direct host (e.g. Tailscale IP or custom hostname) tried before `hosts`.
    var customHost: String?

    /// The relay address this phone dials: `customRelayURL` overrides the Mac's URL while keeping
    /// the room and token from pairing.
    var effectiveRelay: RelayAddress? {
        guard let relay else { return nil }
        guard let custom = customRelayURL, !custom.isEmpty else { return relay }
        return RelayAddress(url: custom, room: relay.room, token: relay.token)
    }

    /// Direct hosts to try: user-entered host first, then the ones reported by the Mac.
    var effectiveHosts: [String] {
        guard let custom = customHost, !custom.isEmpty else { return hosts }
        return [custom] + hosts.filter { $0 != custom }
    }

    /// Whether the active relay uses Cloudflare's default `*.workers.dev` domain.
    var usesWorkersDevRelay: Bool {
        guard let url = effectiveRelay?.url, let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        return host == "workers.dev" || host.hasSuffix(".workers.dev")
    }

    /// Normalizes a user-entered relay base URL (`https://…` or `http://…`). Empty input returns `nil`.
    static func normalizeRelayURL(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Empty input is valid (clears the override); non-empty input must be an `http(s)://host` URL.
    static func isValidRelayURL(_ raw: String) -> Bool {
        guard let normalized = normalizeRelayURL(raw) else { return true }
        guard let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else { return false }
        return true
    }

    static func normalizeHost(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Paired Macs and their connections. Only the Mac on screen is connected, and only while the
/// app is in the foreground.
@MainActor
final class MacLibrary: ObservableObject {
    static let shared = MacLibrary()

    @Published private(set) var macs: [PairedMac]
    @Published var selectedID: String?
    /// The App Review / first-run demo instead of a real Mac.
    @Published private(set) var demo: MacConnection?
    /// A pane to show (a tapped notification), once its Mac is on screen.
    @Published var paneToOpen: PaneLink?

    private var connections: [String: MacConnection] = [:]
    private static let storageKey = "pairedMacs"

    private init() {
        let data = UserDefaults.standard.data(forKey: Self.storageKey)
        macs = data.flatMap { try? JSONDecoder().decode([PairedMac].self, from: $0) } ?? []
        selectedID = UserDefaults.standard.string(forKey: "selectedMac") ?? macs.first?.id
    }

    var current: MacConnection? {
        if let demo { return demo }
        guard let mac = macs.first(where: { $0.id == selectedID }) ?? macs.first else { return nil }
        return connection(for: mac)
    }

    func connection(for mac: PairedMac) -> MacConnection {
        if let existing = connections[mac.id] { return existing }
        let created = MacConnection(mac: mac)
        connections[mac.id] = created
        return created
    }

    func select(_ id: String) {
        guard id != selectedID else { return }
        current?.deactivate()
        selectedID = id
        UserDefaults.standard.set(id, forKey: "selectedMac")
        current?.activate()
    }

    /// Pairs with the Mac in the link (scanned or pasted). Throws if the Mac refuses.
    func pair(_ link: PairingLink) async throws {
        let mac = PairedMac(id: link.macID, name: link.macName, key: link.macKey, hosts: link.hosts, port: link.port, pairedAt: Date(), relay: link.relay)
        let connection = MacConnection(mac: mac)
        try await connection.connect(pairingCode: link.code)
        if Task.isCancelled { // Cancel tapped while the Mac was answering
            connection.deactivate()
            throw CancellationError()
        }
        current?.deactivate()
        connections[mac.id]?.deactivate()
        connections[mac.id] = connection
        macs.removeAll { $0.id == mac.id }
        macs.append(mac)
        save()
        endDemo()
        selectedID = mac.id
        UserDefaults.standard.set(mac.id, forKey: "selectedMac")
        connection.activate()
    }

    /// The Mac sent new addresses or a new name (it moved networks, got renamed).
    func update(_ mac: PairedMac) {
        guard let index = macs.firstIndex(where: { $0.id == mac.id }), macs[index] != mac else { return }
        macs[index] = mac
        save()
    }

    func mac(for id: String) -> PairedMac? {
        macs.first { $0.id == id }
    }

    /// Saves phone-side relay URL / direct host overrides and reconnects immediately if active.
    func updateConnection(for id: String, customRelayURL: String?, customHost: String?) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        var updated = macs[index]
        updated.customRelayURL = PairedMac.normalizeRelayURL(customRelayURL)
        updated.customHost = PairedMac.normalizeHost(customHost)
        if let custom = updated.customRelayURL, updated.relay?.url == custom {
            updated.customRelayURL = nil
        }
        guard updated != macs[index] else { return }
        macs[index] = updated
        save()
        connections[id]?.apply(updated)
    }

    func forget(_ id: String) {
        Notifier.shared.forget(id)
        connections[id]?.deactivate()
        connections[id] = nil
        macs.removeAll { $0.id == id }
        save()
        if selectedID == id {
            selectedID = macs.first?.id
            UserDefaults.standard.set(selectedID, forKey: "selectedMac")
            current?.activate()
        }
    }

    func startDemo() {
        current?.deactivate()
        demo = MacConnection.demo()
        demo?.activate()
    }

    func endDemo() {
        demo?.deactivate()
        demo = nil
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(macs), forKey: Self.storageKey)
    }
}

struct PaneLink: Equatable {
    let macID: String
    let paneID: String
}
