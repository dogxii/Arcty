import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: MacLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var pairing = false
    @AppStorage("terminalFontSize") private var fontSize: Double = 12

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
                            Button("Forget", role: .destructive) { library.forget(mac.id) }
                        }
                    }
                    Button("Pair Another Mac…", systemImage: "plus") { pairing = true }
                }

                Section("Screen") {
                    Stepper(value: $fontSize, in: 8...18, step: 1) {
                        LabeledContent("Text size", value: "\(Int(fontSize)) pt")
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
        }
    }
}
