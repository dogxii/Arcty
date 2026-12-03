import AppKit
import ArctyRemoteKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings › iPhone: turn Arcty Remote on, pair with a QR code, manage paired phones.
struct IPhoneSettingsPane: View {
    @ObservedObject var settings: ArctySettings
    @ObservedObject private var server = RemoteServer.shared

    var body: some View {
        Form {
            Section {
                Toggle("Allow iPhone to connect", isOn: $settings.remoteEnabled)
                if settings.remoteEnabled {
                    LabeledContent("Status") {
                        HStack(spacing: 6) {
                            Circle().fill(statusColor).frame(width: 7, height: 7)
                            Text(statusText).foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                        .help(statusDetail ?? "")
                    }
                }
            } footer: {
                Footnote("Arcty Remote shows your agents on your iPhone, tells you which one needs you, and lets you answer it. Only phones you pair can connect, and everything is end-to-end encrypted. Works on the same Wi-Fi, or from anywhere with Tailscale.")
            }

            if settings.remoteEnabled {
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
        case .off: return "Off"
        case .starting: return "Starting…"
        case .listening:
            let n = server.connectedDeviceIDs.count
            if n == 0 { return server.devices.isEmpty ? "Ready to pair" : "Waiting for your iPhone" }
            return n == 1 ? "1 iPhone connected" : "\(n) iPhones connected"
        case .failed:
            return "Can't accept connections. Another app may be using the network port. Turn this off and on again."
        }
    }

    /// Technical detail, as a tooltip only.
    private var statusDetail: String? {
        switch server.status {
        case .listening(let port): return "Listening on port \(port)"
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

private struct PairingCard: View {
    let link: PairingLink
    let expiresAt: Date?
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            if let image = Self.qrImage(link.url.absoluteString) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 164, height: 164)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel("Pairing QR code")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Scan with Arcty Remote").font(.system(size: 13, weight: .semibold))
                Text("Open Arcty Remote on your iPhone and point it at this code. It works once.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let expiresAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(expiresAt.timeIntervalSince(context.date)))
                        Text(left > 0 ? "Expires in \(left / 60):\(String(format: "%02d", left % 60))" : "Expired")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .onChange(of: left == 0) { _, expired in
                                if expired { RemoteServer.shared.endPairing() }
                            }
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {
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
        .padding(.vertical, 6)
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
        HStack(spacing: 10) {
            Image(systemName: "iphone")
                .font(.system(size: 18))
                .foregroundStyle(connected ? Color(nsColor: .systemGreen) : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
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
        if connected { return "Connected" }
        guard let seen = device.lastSeenAt else { return "Paired" }
        return "Last seen " + seen.formatted(.relative(presentation: .named))
    }
}
