import SwiftUI
import UserNotifications

struct SettingsView: View {
    @EnvironmentObject private var library: MacLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = false
    @State private var forgetting: PairedMac?
    @AppStorage("terminalFontSize") private var fontSize: Double = 12
    @AppStorage(Notifier.enabledKey) private var notify = true
    @State private var notificationsDenied = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Macs") {
                    ForEach(library.macs) { mac in
                        Button {
                            library.select(mac.id)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
                                VStack(alignment: .leading) {
                                    Text(mac.name).foregroundStyle(.primary)
                                    Text("Paired \(mac.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if mac.id == library.selectedID, library.demo == nil {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { forgetting = mac }
                        }
                        .contextMenu {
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
            .sheet(isPresented: $pairing) { PairingSheet() }
            .task {
                notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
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
