import SwiftUI
import UserNotifications

struct SettingsView: View {
    var initialMacID: String? = nil

    @EnvironmentObject private var library: MacLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = false
    @State private var forgetting: PairedMac?
    @State private var editingMacID: String?
    @State private var openedInitial = false
    @AppStorage("terminalFontSize") private var fontSize: Double = 12
    @AppStorage(Notifier.enabledKey) private var notify = true
    @State private var notificationsDenied = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Macs") {
                    ForEach(library.macs) { mac in
                        HStack(spacing: 12) {
                            Button {
                                library.select(mac.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mac.name).foregroundStyle(.primary)
                                        Text("Paired \(mac.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if mac.id == library.selectedID, library.demo == nil {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                editingMacID = mac.id
                            } label: {
                                Image(systemName: "info.circle")
                                    .foregroundStyle(Theme.accent)
                                    .padding(.vertical, 6)
                                    .padding(.leading, 4)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Connection Settings")
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { forgetting = mac }
                        }
                        .contextMenu {
                            Button("Connection Settings…", systemImage: "network") { editingMacID = mac.id }
                            Button("Forget This Mac…", systemImage: "trash", role: .destructive) { forgetting = mac }
                        }
                    }
                    Button("Pair Another Mac…", systemImage: "plus") { pairing = true }
                }

                Section {
                    Toggle("Alerts and Badge", isOn: $notify)
                    if notify, notificationsDenied {
                        Button("Allow Notifications in Settings…") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("An alert when an agent needs you or is done, and their number on the app icon. Arcty Remote hears from your Mac while it's open, for half a minute after you leave it, and now and then in the background when iOS allows.")
                }

                Section("Screen") {
                    Stepper(value: $fontSize, in: 8...18, step: 1) {
                        LabeledContent("Terminal Text Size", value: "\(Int(fontSize)) pt")
                    }
                }

                if library.demo != nil {
                    Section {
                        Button("Leave the Demo", role: .destructive) {
                            library.endDemo()
                            dismiss()
                        }
                    }
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    Link("Arcty on GitHub", destination: URL(string: "https://github.com/dogxii/Arcty")!)
                } footer: {
                    Text("Arcty Remote talks only to Macs you pair, end-to-end encrypted. It collects no data. Agent logos are trademarks of their owners.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .navigationDestination(item: $editingMacID) { id in
                MacConnectionSettingsView(macID: id)
            }
            .sheet(isPresented: $pairing) { PairingSheet() }
            .task {
                notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
                if !openedInitial, let initialMacID, library.mac(for: initialMacID) != nil {
                    openedInitial = true
                    editingMacID = initialMacID
                }
            }
            .onChange(of: notify) { _, on in
                guard on else { return Notifier.shared.turnedOff() }
                Task {
                    await Notifier.shared.askIfNeeded()
                    Notifier.shared.updateBadge()
                    notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
                }
            }
            .confirmationDialog("Forget \(forgetting?.name ?? "this Mac")?", isPresented: Binding(
                get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }
            ), titleVisibility: .visible, presenting: forgetting) { mac in
                Button("Forget Mac", role: .destructive) { library.forget(mac.id) }
            } message: { _ in
                Text("To use it again, pair from Arcty › Settings › iPhone on your Mac.")
            }
        }
    }
}

/// Per-Mac connection overrides: edit the relay URL or add a direct host (e.g. Tailscale) without re-pairing.
struct MacConnectionSettingsView: View {
    let macID: String

    @EnvironmentObject private var library: MacLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var relayURL = ""
    @State private var customHost = ""
    @State private var loaded = false
    @State private var confirmForget = false

    private var mac: PairedMac? { library.mac(for: macID) }

    private var normalizedRelayOverride: String? {
        guard let mac else { return nil }
        guard let entered = PairedMac.normalizeRelayURL(relayURL) else { return nil }
        return entered == mac.relay?.url ? nil : entered
    }

    private var normalizedHost: String? {
        PairedMac.normalizeHost(customHost)
    }

    private var relayValid: Bool {
        PairedMac.isValidRelayURL(relayURL)
    }

    private var hasChanges: Bool {
        guard let mac else { return false }
        let relayChanged = mac.relay != nil && normalizedRelayOverride != mac.customRelayURL
        let hostChanged = normalizedHost != mac.customHost
        return relayChanged || hostChanged
    }

    private var enteredIsWorkersDev: Bool {
        guard let normalized = PairedMac.normalizeRelayURL(relayURL),
              let host = URLComponents(string: normalized)?.host?.lowercased() else { return false }
        return host == "workers.dev" || host.hasSuffix(".workers.dev")
    }

    var body: some View {
        Form {
            if let mac {
                Section {
                    if let relay = mac.relay {
                        TextField("", text: $relayURL, prompt: Text(verbatim: "https://relay.example.com"))
                            .labelsHidden()
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !relayValid {
                            Text("Enter a valid https:// address.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        if normalizedRelayOverride != nil {
                            Button("Use Mac's Address") {
                                relayURL = relay.url
                            }
                        }
                    } else {
                        Text("Not configured on this Mac")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Relay Address")
                } footer: {
                    if mac.relay != nil {
                        if enteredIsWorkersDev {
                            Text("Overrides the relay URL while keeping this iPhone's pairing token. workers.dev may require a proxy or custom domain on some networks.")
                        } else {
                            Text("Overrides the relay URL while keeping this iPhone's pairing token — useful if you move your Cloudflare relay to a custom domain while away from home.")
                        }
                    } else {
                        Text("Turn on Your own relay in Arcty › Settings › iPhone on your Mac, then connect once on the same Wi-Fi (or paste a new pairing link) to receive its relay token.")
                    }
                }

                Section {
                    TextField("100.x.y.z or hostname", text: $customHost)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !mac.hosts.isEmpty {
                        LabeledContent("From Mac") {
                            Text(mac.hosts.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } header: {
                    Text("Direct Address")
                } footer: {
                    Text("Optional IP or hostname (such as a Tailscale address) tried on port \(String(mac.port)) before the relay. Leave blank to use only the addresses your Mac sends.")
                }

                Section {
                    Button("Forget This Mac…", role: .destructive) { confirmForget = true }
                }
            }
        }
        .navigationTitle(mac?.name ?? String(localized: "Connection"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard let mac else { return }
                    library.updateConnection(
                        for: mac.id,
                        customRelayURL: mac.relay != nil ? relayURL : mac.customRelayURL,
                        customHost: customHost
                    )
                    dismiss()
                }
                .disabled(!hasChanges || !relayValid)
            }
        }
        .onAppear {
            guard !loaded, let mac else { return }
            loaded = true
            relayURL = mac.customRelayURL ?? mac.relay?.url ?? ""
            customHost = mac.customHost ?? ""
        }
        .confirmationDialog("Forget \(mac?.name ?? "this Mac")?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget Mac", role: .destructive) {
                library.forget(macID)
                dismiss()
            }
        } message: {
            Text("To use it again, pair from Arcty › Settings › iPhone on your Mac.")
        }
    }
}
