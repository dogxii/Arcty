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
