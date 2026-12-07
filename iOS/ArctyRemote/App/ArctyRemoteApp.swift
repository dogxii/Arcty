import ArctyRemoteKit
import SwiftUI

@main
struct ArctyRemoteApp: App {
    @StateObject private var library = MacLibrary.shared
    @Environment(\.scenePhase) private var phase

    init() {
        Notifier.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: phase) { _, phase in
            // Connected while on screen, and for a little while after (see Notifier).
            switch phase {
            case .active:
                Notifier.shared.stopLingering()
                library.current?.activate()
            case .background:
                if let current = library.current { Notifier.shared.linger(current) }
            default: break
            }
        }
        .backgroundTask(.appRefresh(Notifier.refreshTask)) {
            await Notifier.shared.refresh()
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var library: MacLibrary
    @State private var scannedLink: PairingLink?

    var body: some View {
        Group {
            if let connection = library.current {
                HomeView(connection: connection)
                    .id(connection.id)
            } else {
                WelcomeView()
            }
        }
        .background(Theme.background.ignoresSafeArea())
        // The camera app opens arcty://pair links straight into the app.
        .onOpenURL { url in
            if let link = PairingLink(url: url) { scannedLink = link }
        }
        .sheet(item: $scannedLink) { link in
            PairingSheet(initialLink: link)
        }
        .task { debugHooks() }
    }

    /// Simulator testing: `ARCTY_DEMO=1`, or `ARCTY_PAIR_LINK=<link>` to pair at launch.
    private func debugHooks() {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["ARCTY_DEMO"] == "1", library.demo == nil { library.startDemo() }
        if let link = env["ARCTY_PAIR_LINK"].flatMap(PairingLink.init(string:)), !library.macs.contains(where: { $0.id == link.macID }) {
            scannedLink = link
        }
        #endif
    }
}

extension PairingLink: @retroactive Identifiable {
    public var id: String { code }
}
