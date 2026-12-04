import ArctyRemoteKit
import SwiftUI
import VisionKit

/// First run: what this is, and the one step to pair.
struct WelcomeView: View {
    @EnvironmentObject private var library: MacLibrary
    @State private var pairing = false

    var body: some View {
        // Scrolls only when it must (landscape, the largest text sizes).
        GeometryReader { proxy in
            ScrollView {
                content.frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Theme.background)
        .sheet(isPresented: $pairing) { PairingSheet() }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            AvatarCluster()
                .padding(.bottom, 36)
            VStack(spacing: 12) {
                Text("Your agents,\nin your pocket")
                    .font(.largeTitle.bold())
                    .fontDesign(.rounded)
                    .multilineTextAlignment(.center)
                Text("See which agent on your Mac needs you, read what it's doing, and answer it — from anywhere.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            Spacer(minLength: 32)
            VStack(spacing: 8) {
                Button { pairing = true } label: {
                    Label("Pair with Your Mac", systemImage: "qrcode.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 16))

                Button("Try the Demo") { library.startDemo() }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)

                Text("On your Mac: Arcty › Settings › iPhone")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }
}

/// The agents Arcty knows, orbiting — the app's promise in one picture.
private struct AvatarCluster: View {
    @State private var appear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let items: [(String, RemoteActivity, CGFloat, CGFloat, CGFloat)] = [
        ("claude", .waiting, 0, -8, 76),
        ("codex", .working, -92, 30, 52),
        ("opencode", .finished, 92, 34, 52),
        ("agy", .idle, -58, -92, 40),
        ("gemini", .working, 62, -88, 40)
    ]

    var body: some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                AgentAvatar(agent: item.0, activity: item.1, size: item.4)
                    .offset(x: item.2, y: appear || reduceMotion ? item.3 : item.3 + 20)
                    .opacity(appear ? 1 : 0)
                    .animation(reduceMotion ? .easeOut(duration: 0.3) : .spring(response: 0.6, dampingFraction: 0.7).delay(Double(index) * 0.07), value: appear)
            }
        }
        .frame(height: 200)
        .onAppear { appear = true }
        .accessibilityHidden(true)
    }
}

/// Scan (or paste) the Mac's pairing code, then pair.
struct PairingSheet: View {
    @EnvironmentObject private var library: MacLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .scanning
    @State private var pasted = ""
    @State private var task: Task<Void, Never>?
    var initialLink: PairingLink?

    enum Phase: Equatable {
        case scanning
        case pairing(String)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                switch phase {
                case .scanning:
                    scanner
                case .pairing(let name):
                    Spacer()
                    ProgressView().controlSize(.large)
                    Text("Pairing with \(name)…").font(.headline)
                    Spacer()
                case .failed(let message):
                    Spacer()
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(Theme.waiting)
                    Text(message).font(.headline).multilineTextAlignment(.center)
                    Button("Try Again") { phase = .scanning }.buttonStyle(.borderedProminent)
                    Spacer()
                }
            }
            .padding()
            .navigationTitle("Pair with Your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        task?.cancel()
                        dismiss()
                    }
                }
            }
            .task {
                if let initialLink { pair(initialLink) }
            }
        }
    }

    @ViewBuilder
    private var scanner: some View {
        Text("In Arcty on your Mac, open **Settings › iPhone**, turn on **Allow iPhone to connect**, then click **Show Pairing Code**.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
            QRScanner { text in
                if let link = PairingLink(string: text) { pair(link) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .frame(maxHeight: 360)
        } else {
            ContentUnavailableView("Camera Unavailable", systemImage: "camera.fill",
                                   description: Text("Paste the link instead: click Copy Link next to the code on your Mac."))
        }
        HStack {
            TextField("arcty://pair?…", text: $pasted)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Pair") {
                if let link = PairingLink(string: pasted) { pair(link) } else { phase = .failed(String(localized: "That isn't an Arcty pairing link.")) }
            }
            .disabled(pasted.isEmpty)
        }
        Spacer(minLength: 0)
    }

    private func pair(_ link: PairingLink) {
        guard phase == .scanning || initialLink != nil else { return }
        phase = .pairing(link.macName)
        task = Task {
            do {
                try await library.pair(link)
                guard !Task.isCancelled else { return }
                dismiss()
            } catch SecureChannel.Failure.rejected {
                phase = .failed(String(localized: "Your Mac didn't accept this code. It may have expired or been used already: show a new code on your Mac and scan it."))
            } catch SecureChannel.Failure.incompatible {
                phase = .failed(String(localized: "This version of Arcty Remote doesn't match Arcty on \(link.macName). Update both to the latest version."))
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(link.relay != nil
                    ? String(localized: "Can't reach \(link.macName). Check that Arcty is open on your Mac and that this iPhone is online.")
                    : String(localized: "Can't reach \(link.macName). Check that Arcty is open, and that this iPhone is on the same Wi-Fi as your Mac."))
            }
        }
    }
}

/// VisionKit QR scanner.
private struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                if let text = code.payloadStringValue, text.hasPrefix("arcty://") {
                    scanner.stopScanning()
                    found(text)
                    return
                }
            }
        }
    }
}
