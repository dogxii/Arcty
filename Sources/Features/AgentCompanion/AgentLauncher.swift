import Combine
import Foundation

/// Which agent CLIs this Mac has, so "new Claude tab" is one click and the launcher only offers
/// tools that will actually start.
///
/// GUI apps don't inherit the user's shell PATH (nvm, bun, ~/.local/bin…), so detection asks an
/// interactive login shell once, in the background, and caches the answer.
@MainActor
final class AgentLauncher: ObservableObject {
    static let shared = AgentLauncher()

    @Published private(set) var installed: [AgentCLI] = []
    /// What the launcher offers: installed agents minus the ones hidden in Settings.
    @Published private(set) var offered: [AgentCLI] = []
    @Published private(set) var isRefreshing = false

    private init() {
        $installed.combineLatest(ArctySettings.shared.$hiddenAgents)
            .map { installed, hidden in installed.filter { !hidden.contains($0.rawValue) } }
            .removeDuplicates()
            .assign(to: &$offered)
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task.detached(priority: .utility) {
            let found = Self.detect()
            await MainActor.run {
                AgentLauncher.shared.installed = AgentCLI.launchable.filter(found.contains)
                AgentLauncher.shared.isRefreshing = false
            }
        }
    }

    private nonisolated static func detect() -> Set<AgentCLI> {
        let names = AgentCLI.launchable.compactMap(\.executable)
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lic", "command -v \(names.joined(separator: " ")) 2>/dev/null; exit 0"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return [] }

        // A slow rc file must not hang detection.
        let deadline = Date().addingTimeInterval(8)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        if process.isRunning { process.terminate() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)

        var found = Set<AgentCLI>()
        let byExecutable = Dictionary(uniqueKeysWithValues: AgentCLI.launchable.compactMap { a in a.executable.map { ($0, a) } })
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            var name: String?
            if line.hasPrefix("/") {
                name = (line as NSString).lastPathComponent
            } else if line.hasPrefix("alias ") {
                // zsh: "alias claude=/path/to/claude"
                name = line.dropFirst(6).split(separator: "=").first.map(String.init)
            } else if byExecutable[line] != nil {
                // shell function / builtin name
                name = line
            }
            if let name, let agent = byExecutable[name] { found.insert(agent) }
        }
        return found
    }
}
