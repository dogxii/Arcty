import Foundation

public struct ZmxSessionInfo: Sendable, Equatable {
    public let name: String
    public let rawLine: String
}

/// Manages undying background terminal sessions via `zmx` (MIT, Zig + libghostty-vt).
/// Each Arcty terminal pane binds to a dedicated zmx session (`arcty-<shortID>`),
/// allowing GUI restarts, crashes, Tab Sleeping (GPU unload), and Cmd+Shift+T restore
/// without killing running shells or AI CLIs (claude / agy / opencode).
public final class ZmxSessionManager: Sendable {
    public static let shared = ZmxSessionManager()

    public let executablePath: String?

    private init() {
        self.executablePath = Self.resolveZmxBinary()
    }

    private static func resolveZmxBinary() -> String? {
        // 1. Bundled inside Arcty.app/Contents/Helpers/zmx
        if let bundleHelper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/zmx")
            .path as String?,
           FileManager.default.isExecutableFile(atPath: bundleHelper) {
            return bundleHelper
        }

        // 2. Common Homebrew / local installs
        let candidates = [
            "/opt/homebrew/bin/zmx",
            "/usr/local/bin/zmx",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/zmx").path
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func makeSessionName(paneID: String) -> String {
        let sanitized = paneID
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9_-]", with: "", options: .regularExpression)
        return AppProfile.sessionPrefix + String(sanitized.prefix(24))
    }

    /// Builds the shell-escaped attach command passed into `ghostty_surface_config_s.command`.
    /// Sets `ZMX_NO_DETACH_KEY=1` so Ctrl+\ never accidentally detaches a GUI pane.
    public func attachCommand(
        sessionName: String,
        spaceID: String,
        paneID: String,
        initialCommand: String? = nil
    ) -> String {
        guard let zmx = executablePath else {
            return initialCommand ?? (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        }

        let labels = "app=arcty space=\(shellSafeToken(spaceID)) pane=\(shellSafeToken(paneID))"
        let envPrefix = "env ZMX_NO_DETACH_KEY=1"
        if let initialCommand, !initialCommand.isEmpty {
            return "\(envPrefix) \(shellQuote(zmx)) attach --labels \(shellQuote(labels)) \(shellQuote(sessionName)) \(initialCommand)"
        }
        return "\(envPrefix) \(shellQuote(zmx)) attach --labels \(shellQuote(labels)) \(shellQuote(sessionName))"
    }

    /// Lists all live zmx sessions currently running in the background.
    public func listSessions() -> [ZmxSessionInfo] {
        guard let output = runZmx(arguments: ["list", "--short"]) else { return [] }
        return output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { ZmxSessionInfo(name: $0, rawLine: $0) }
    }

    /// PID of the process a session runs (the shell), from `zmx list`.
    public func sessionPID(_ sessionName: String) -> pid_t? {
        guard let output = runZmx(arguments: ["list"]) else { return nil }
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.contains(where: { $0 == "name=\(sessionName)" }),
                  let pidField = fields.first(where: { $0.hasPrefix("pid=") }) else { continue }
            return pid_t(pidField.dropFirst(4))
        }
        return nil
    }

    /// Sends raw bytes to a live zmx session (used by Diff `@file#L10-20` injection).
    @discardableResult
    public func sendText(_ text: String, to sessionName: String, bracketedPaste: Bool = false) -> Bool {
        guard let zmx = executablePath else { return false }
        let payload = bracketedPaste ? "\u{001B}[200~\(text)\u{001B}[201~" : text
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zmx)
        proc.arguments = ["send", sessionName]

        let stdinPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            if let data = payload.data(using: .utf8) {
                stdinPipe.fileHandleForWriting.write(data)
            }
            stdinPipe.fileHandleForWriting.closeFile()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Reads the current screen snapshot of a sleeping background session WITHOUT creating a GPU surface!
    /// `vt: true` keeps SGR colors (for Arcty Remote).
    public func captureScreen(sessionName: String, scrollbackLines: Int = 0, vt: Bool = false) -> String? {
        var args = ["history", sessionName, "--screen"]
        if vt { args.insert("--vt", at: 2) }
        if scrollbackLines > 0 {
            args.append(contentsOf: ["--scrollback", "\(scrollbackLines)"])
        }
        return runZmx(arguments: args)
    }

    /// The whole history (scrollback and screen), with colors when `vt`.
    public func captureHistory(sessionName: String, vt: Bool = true) -> String? {
        runZmx(arguments: vt ? ["history", sessionName, "--vt"] : ["history", sessionName])
    }

    /// Permanently kills a zmx session (closing a split, trash TTL expiry, or an explicit purge).
    /// Runs in the background: spawning zmx must never stall the main thread on Cmd+W.
    public func killSession(_ sessionName: String, force: Bool = false) {
        let args = force ? ["kill", sessionName, "--force"] : ["kill", sessionName]
        DispatchQueue.global(qos: .utility).async {
            _ = self.runZmx(arguments: args)
        }
    }

    private func runZmx(arguments: [String]) -> String? {
        guard let zmx = executablePath else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zmx)
        proc.arguments = arguments

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func shellSafeToken(_ value: String) -> String {
        value.replacingOccurrences(of: "[^a-zA-Z0-9._-]", with: "_", options: .regularExpression)
    }
}
