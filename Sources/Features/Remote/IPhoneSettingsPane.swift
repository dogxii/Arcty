import AppKit
import ArctyRemoteKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings › iPhone: turn Arcty Remote on, pair with a QR code, manage paired phones.
struct IPhoneSettingsPane: View {
    @ObservedObject var settings: ArctySettings
    @ObservedObject private var server = RemoteServer.shared
    @State private var tailnetAddress: String?

    var body: some View {
        Form {
            Section {
                Toggle("Allow iPhone to connect", isOn: $settings.remoteEnabled)
                if settings.remoteEnabled {
                    LabeledContent("Status") {
                        HStack(spacing: DS.Space.sm) {
                            Circle().fill(statusColor).frame(width: 7, height: 7)
                            Text(statusText).foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                        .help(statusDetail ?? "")
                    }
                }
            } footer: {
                Footnote("Arcty Remote shows your agents on your iPhone, tells you which one needs you, and lets you answer it. Only phones you pair can connect, and everything is end-to-end encrypted.")
            }

            if settings.remoteEnabled {
                Section {
                    TailscaleRow(address: tailnetAddress)
                    Toggle(isOn: $settings.remoteRelayEnabled) {
                        Text("Your own relay")
                        if settings.remoteRelayEnabled { Text(relayText) }
                    }
                    if settings.remoteRelayEnabled {
                        if !hasRelay {
                            LabeledContent {
                                Button("Set Up on Cloudflare…") { NSWorkspace.shared.open(RemoteServer.relaySetupURL) }
                            } label: {
                                Text("Cloudflare")
                                Text("Free, and takes a few minutes. When it's deployed, paste its address below.")
                            }
                        }
                        LabeledContent("Relay address") {
                            TextField("Relay address", text: $settings.remoteRelayURL,
                                      prompt: Text(verbatim: "https://arcty-relay.…workers.dev"))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(maxWidth: 280)
                        }
                    }
                } header: {
                    Text("Connect from anywhere")
                } footer: {
                    Footnote("On the same Wi-Fi your iPhone connects to this Mac directly. Anywhere else it goes through Tailscale or your relay, whichever answers first. Neither can read or change anything: the connection is end-to-end encrypted.")
                }
                // Tailscale can come up or go down while Settings is open.
                .task {
                    while !Task.isCancelled {
                        tailnetAddress = RemoteServer.reachableHosts().first(where: RemoteServer.isTailnet)
                        try? await Task.sleep(for: .seconds(3))
                    }
                }

                Section("Pair an iPhone") {
                    if let link = server.pairing {
                        PairingCard(link: link, expiresAt: server.pairingExpiresAt)
                    } else {
                        LabeledContent {
                            Button("Show Pairing Code") { server.beginPairing() }
                        } label: {
                            Text("Add a new iPhone")
                            Text("Shows a QR code to scan with Arcty Remote.")
                        }
                    }
                }

                Section("Paired iPhones") {
                    if server.devices.isEmpty {
                        Text("No paired iPhones. Click Show Pairing Code to add one.").foregroundStyle(.secondary)
                    }
                    ForEach(server.devices) { device in
                        DeviceRow(device: device, connected: server.connectedDeviceIDs.contains(device.id)) {
                            server.removeDevice(device.id)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var statusText: String {
        switch server.status {
        case .off: return String(localized: "Off")
        case .starting: return String(localized: "Starting…")
        case .listening:
            let n = server.connectedDeviceIDs.count
            if n == 0 { return server.devices.isEmpty ? String(localized: "Ready to pair") : String(localized: "Waiting for your iPhone") }
            return n == 1 ? String(localized: "1 iPhone connected") : String(localized: "\(n) iPhones connected")
        case .failed:
            return String(localized: "Can't accept connections. Another app may be using the network port. Turn this off and on again.")
        }
    }

    private var relayText: String {
        switch server.relayStatus {
        case .off: return hasRelay ? String(localized: "Off") : String(localized: "Not set up yet.")
        case .connecting: return String(localized: "Connecting to the relay…")
        case .connected: return String(localized: "Your iPhone can reach this Mac from any network.")
        case .unreachable: return String(localized: "Can't reach the relay. Trying again…")
        }
    }

    private var hasRelay: Bool {
        !settings.remoteRelayURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Technical detail, as a tooltip only.
    private var statusDetail: String? {
        switch server.status {
        case .listening(let port): return String(localized: "Listening on port \(port)")
        case .failed(let message): return message
        default: return nil
        }
    }

    private var statusColor: Color {
        switch server.status {
        case .listening: return server.connectedDeviceIDs.isEmpty ? Color(nsColor: .systemBlue) : Color(nsColor: .systemGreen)
        case .failed: return Color(nsColor: .systemRed)
        default: return Color(nsColor: .tertiaryLabelColor)
        }
    }
}

/// Tailscale needs nothing from Arcty: the phone already tries this Mac's Tailscale address
/// (it's in the pairing code and refreshed on every connection). This row says whether it's there.
private struct TailscaleRow: View {
    let address: String?

    /// The standalone download and the App Store build.
    private static let bundleIDs = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]
    private static let download = URL(string: "https://tailscale.com/download")!

    var body: some View {
        LabeledContent {
            if let address {
                Text(verbatim: address).foregroundStyle(.secondary).textSelection(.enabled)
            } else if let app = installedApp {
                Button("Open Tailscale") { NSWorkspace.shared.open(app) }
            } else {
                Button("Get Tailscale…") { NSWorkspace.shared.open(Self.download) }
            }
        } label: {
            Text(verbatim: "Tailscale")
            if address != nil {
                Text("Connected. Your iPhone can reach this Mac through it while Tailscale is running on the iPhone.")
            } else if installedApp != nil {
                Text("Not connected on this Mac.")
            } else {
                Text("A free private network between your own devices. Sign in to it on this Mac and your iPhone.")
            }
        }
    }

    private var installedApp: URL? {
        Self.bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }
}

private struct PairingCard: View {
    let link: PairingLink
    let expiresAt: Date?
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.xl) {
            if let image = Self.qrImage(link.url.absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 164, height: 164)
                    .padding(DS.Space.lg)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: DS.radius, style: .continuous))
                    .accessibilityLabel("Pairing QR code")
            }
            VStack(alignment: .leading, spacing: DS.Space.md) {
                Text("Scan with Arcty Remote").font(DS.ui(DS.Text.body, .semibold))
                Text("Open Arcty Remote on your iPhone and point it at this code. It works once.")
                    .font(DS.ui(DS.Text.small))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let expiresAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(expiresAt.timeIntervalSince(context.date)))
                        Text(left > 0 ? "Expires in \(left / 60):\(String(format: "%02d", left % 60))" : "Expired")
                            .font(DS.ui(DS.Text.caption).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .onChange(of: left == 0) { _, expired in
                                if expired { RemoteServer.shared.endPairing() }
                            }
                    }
                }
                Spacer(minLength: DS.Space.xs)
                HStack(spacing: DS.Space.md) {
                    Button(copied ? "Copied" : "Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
                        copied = true
                    }
                    Button("Cancel") { RemoteServer.shared.endPairing() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.sm)
    }

    static func qrImage(_ string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: output.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

private struct DeviceRow: View {
    let device: RemoteDevice
    let connected: Bool
    let remove: () -> Void
    @State private var confirm = false

    var body: some View {
        HStack(spacing: DS.Space.md) {
            Image(systemName: "iphone")
                .font(.system(size: 18))
                .foregroundStyle(connected ? Color(nsColor: .systemGreen) : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(device.name)
                Text(detail).font(DS.ui(DS.Text.caption)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove iPhone…") { confirm = true }
        }
        .confirmationDialog("Remove “\(device.name)”?", isPresented: $confirm) {
            Button("Remove iPhone", role: .destructive, action: remove)
        } message: {
            Text("It disconnects now and has to be paired again to reconnect.")
        }
    }

    private var detail: String {
        if connected { return String(localized: "Connected") }
        guard let seen = device.lastSeenAt else { return String(localized: "Paired") }
        return String(localized: "Last seen \(seen.formatted(.relative(presentation: .named)))")
    }
}
