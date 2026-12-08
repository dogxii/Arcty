import AppKit
import CryptoKit
import Foundation
import UserNotifications

/// A release version such as `0.1.0-alpha.3` (tags carry a leading `v`), ordered like SemVer:
/// a release ranks above its prereleases, and numeric identifiers compare as numbers.
struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    let core: [Int]
    let prerelease: [String]
    let description: String

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let parts = text.split(separator: "-", maxSplits: 1).map(String.init)
        let fields = parts.first?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        let numbers = fields.compactMap { Int($0) }
        guard (1...3).contains(fields.count), numbers.count == fields.count else { return nil }
        core = numbers + Array(repeating: 0, count: 3 - numbers.count)
        prerelease = parts.count > 1 ? parts[1].split(separator: ".").map(String.init) : []
        description = text
    }

    var isPrerelease: Bool { !prerelease.isEmpty }

    static func == (a: AppVersion, b: AppVersion) -> Bool {
        a.core == b.core && a.prerelease == b.prerelease
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        if a.core != b.core { return a.core.lexicographicallyPrecedes(b.core) }
        if a.prerelease.isEmpty || b.prerelease.isEmpty { return a.isPrerelease && !b.isPrerelease }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (.some, nil): return true
            case (nil, .some): return false
            default: return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

/// Checks GitHub Releases once a day for newer Arcty builds and can download, verify (SHA-256 +
/// code signature + bundle ID), atomically replace, and relaunch the app in place. zmx keeps
/// every running terminal and agent session alive across the restart.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    /// Notification userInfo key marking an update notification.
    nonisolated static let releaseURLUserInfoKey = "arcty.releaseURL"
    private static let api = URL(string: "https://api.github.com/repos/dogxii/Arcty/releases?per_page=20")!
    private static let interval: TimeInterval = 24 * 3600

    struct Release: Equatable, Sendable {
        let version: AppVersion
        let page: URL
        let dmgURL: URL?
        /// Lower-case hex SHA-256 from GitHub's `asset.digest` (`sha256:…`), when provided.
        let sha256: String?
    }

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Release, progress: Double?)
        case installing(Release)
        case installFailed(Release, String)
        case failed
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastChecked: Date?
    @Published private(set) var dismissedVersion: String?
    /// This build's version (`ArctyVersion` in Info.plist); nil for `swift build` binaries.
    let current: AppVersion?

    private let settings = ArctySettings.shared
    private var timer: Timer?
    private var installTask: Task<Void, Never>?

    private enum Keys {
        static let lastChecked = "updates.lastChecked"
        static let available = "updates.availableVersion"
        static let availablePage = "updates.availablePage"
        static let availableDMG = "updates.availableDMG"
        static let availableSHA256 = "updates.availableSHA256"
        static let notified = "updates.notifiedVersion"
        static let dismissed = "updates.dismissedVersion"
    }

    /// True when running from an installed `.app` bundle in a writable directory (not a dev profile).
    var canInstallInPlace: Bool {
        guard AppProfile.name == nil, Bundle.main.bundlePath.hasSuffix(".app") else { return false }
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parent)
    }

    /// Whether the quiet bottom-left sidebar prompt should appear.
    var showsFooterPrompt: Bool {
        switch status {
        case .downloading, .installing:
            return true
        case .available(let release), .installFailed(let release, _):
            return dismissedVersion != release.version.description
        default:
            return false
        }
    }

    private init() {
        // Dev profiles can pretend to be an older build: ARCTY_DEBUG_VERSION=0.1.0-alpha.1.
        let override = AppProfile.name != nil ? ProcessInfo.processInfo.environment["ARCTY_DEBUG_VERSION"] : nil
        current = (override ?? Bundle.main.infoDictionary?["ArctyVersion"] as? String).flatMap(AppVersion.init)
        let defaults = settings.defaults
        lastChecked = defaults.object(forKey: Keys.lastChecked) as? Date
        dismissedVersion = defaults.string(forKey: Keys.dismissed)
        // What the last check found, until the user updates past it.
        if let current,
           let version = defaults.string(forKey: Keys.available).flatMap(AppVersion.init),
           let page = defaults.string(forKey: Keys.availablePage).flatMap(URL.init(string:)),
           version > current {
            let dmgURL = defaults.string(forKey: Keys.availableDMG).flatMap(URL.init(string:))
            let sha256 = defaults.string(forKey: Keys.availableSHA256)
            status = .available(Release(version: version, page: page, dmgURL: dmgURL, sha256: sha256))
        }
    }

    func start() {
        guard timer == nil, current != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard settings.checkForUpdates else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < Self.interval { return }
        check(userInitiated: false)
    }

    /// `userInitiated`: from Settings or the menu, where the result is on screen, so no notification.
    func check(userInitiated: Bool) {
        guard let current else { return }
        switch status {
        case .checking, .downloading, .installing: return
        default: break
        }
        let previous = status
        status = .checking
        var request = URLRequest(url: Self.api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Arcty", forHTTPHeaderField: "User-Agent")
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
                finish(Self.newest(in: releases, than: current), notify: !userInitiated)
            } catch {
                // A failed background check keeps what we knew; a manual one says it failed.
                status = userInitiated ? .failed : previous
            }
        }
    }

    /// Hides the bottom-left sidebar hint for this version (Settings › General still shows it).
    func dismissFooter(for version: AppVersion) {
        dismissedVersion = version.description
        settings.defaults.set(version.description, forKey: Keys.dismissed)
    }

    /// Downloads, verifies, atomically replaces this `.app` bundle, and relaunches. Falls back
    /// to opening the GitHub release page if in-place installation isn't possible.
    func install(_ release: Release) {
        guard canInstallInPlace, let dmgURL = release.dmgURL else {
            NSWorkspace.shared.open(release.page)
            return
        }
        switch status {
        case .downloading, .installing: return
        default: break
        }
        status = .downloading(release, progress: nil)
        let targetApp = Bundle.main.bundleURL
        let currentVersion = current
        let pid = ProcessInfo.processInfo.processIdentifier

        installTask = Task {
            do {
                let dmg = try await Self.downloadDMG(from: dmgURL, expectedSHA256: release.sha256) { progress in
                    Task { @MainActor in
                        if case .downloading(release, _) = self.status {
                            self.status = .downloading(release, progress: progress)
                        }
                    }
                }
                try Task.checkCancellation()
                status = .installing(release)
                try await Task.detached(priority: .userInitiated) {
                    try Self.stageAndSwap(dmg: dmg, targetApp: targetApp, current: currentVersion, pid: pid)
                }.value
                NSApp.terminate(nil)
            } catch is CancellationError {
                status = .available(release)
            } catch {
                status = .installFailed(release, error.localizedDescription)
            }
            installTask = nil
        }
    }

    func cancelInstall() {
        installTask?.cancel()
        installTask = nil
    }

    // MARK: - Release parsing

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }

        let tag_name: String
        let html_url: URL
        let draft: Bool
        let assets: [Asset]?
    }

    /// The newest published release above `current`. People on a stable build aren't offered prereleases.
    private static func newest(in releases: [GitHubRelease], than current: AppVersion) -> Release? {
        releases
            .filter { !$0.draft }
            .compactMap { r -> Release? in
                guard let version = AppVersion(r.tag_name) else { return nil }
                let asset = r.assets?.first { $0.name == "Arcty-arm64.dmg" }
                    ?? r.assets?.first { $0.name.lowercased().hasSuffix(".dmg") }
                let sha256 = asset?.digest.flatMap { d -> String? in
                    let trimmed = d.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard trimmed.hasPrefix("sha256:") else { return nil }
                    let hex = String(trimmed.dropFirst(7))
                    return hex.count == 64 ? hex : nil
                }
                return Release(version: version, page: r.html_url, dmgURL: asset?.browser_download_url, sha256: sha256)
            }
            .filter { current.isPrerelease || !$0.version.isPrerelease }
            .max { $0.version < $1.version }
            .flatMap { $0.version > current ? $0 : nil }
    }

    private func finish(_ release: Release?, notify: Bool) {
        let defaults = settings.defaults
        let now = Date()
        lastChecked = now
        defaults.set(now, forKey: Keys.lastChecked)
        guard let release else {
            status = .upToDate
            defaults.removeObject(forKey: Keys.available)
            defaults.removeObject(forKey: Keys.availablePage)
            defaults.removeObject(forKey: Keys.availableDMG)
            defaults.removeObject(forKey: Keys.availableSHA256)
            return
        }
        status = .available(release)
        defaults.set(release.version.description, forKey: Keys.available)
        defaults.set(release.page.absoluteString, forKey: Keys.availablePage)
        if let dmg = release.dmgURL { defaults.set(dmg.absoluteString, forKey: Keys.availableDMG) } else { defaults.removeObject(forKey: Keys.availableDMG) }
        if let sha = release.sha256 { defaults.set(sha, forKey: Keys.availableSHA256) } else { defaults.removeObject(forKey: Keys.availableSHA256) }
        // Once per version, whichever way it was found.
        guard defaults.string(forKey: Keys.notified) != release.version.description else { return }
        defaults.set(release.version.description, forKey: Keys.notified)
        if notify { post(release) }
    }

    private func post(_ release: Release) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let content = UNMutableNotificationContent()
        content.title = "Arcty \(release.version) is available"
        content.body = "Click to update in Settings — your running sessions stay alive."
        content.userInfo = [Self.releaseURLUserInfoKey: release.page.absoluteString]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "update-\(release.version)", content: content, trigger: nil)
        )
    }

    // MARK: - Download & atomic install

    private enum UpdateError: LocalizedError {
        case badResponse
        case checksumMismatch
        case invalidBundle(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .badResponse: return String(localized: "Couldn't download the update.")
            case .checksumMismatch: return String(localized: "Download verification failed.")
            case .invalidBundle(let why): return why
            case .commandFailed(let why): return why
            }
        }
    }

    /// Downloads the DMG at full native wire speed via `URLSessionDownloadDelegate` and verifies
    /// its SHA-256 digest before returning the local file URL.
    private nonisolated static func downloadDMG(
        from url: URL,
        expectedSHA256: String?,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> URL {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arcty-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let dmgURL = tmpDir.appendingPathComponent("Arcty-arm64.dmg")

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Arcty", forHTTPHeaderField: "User-Agent")

        let delegate = DMGDownloadDelegate(destination: dmgURL, onProgress: onProgress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: request)
        defer { session.finishTasksAndInvalidate() }

        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    delegate.start(continuation: continuation)
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpDir)
            throw Task.isCancelled ? CancellationError() : error
        }

        if let expectedSHA256 {
            let actual = try sha256Hex(of: dmgURL)
            guard actual == expectedSHA256 else {
                try? FileManager.default.removeItem(at: tmpDir)
                throw UpdateError.checksumMismatch
            }
        }
        return dmgURL
    }

    private nonisolated static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private final class DMGDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let destination: URL
        let onProgress: @Sendable (Double?) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var lastReport = Date.distantPast
        private var moved = false

        init(destination: URL, onProgress: @escaping @Sendable (Double?) -> Void) {
            self.destination = destination
            self.onProgress = onProgress
        }

        func start(continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }

        private func finish(_ result: Result<Void, Error>) {
            lock.lock()
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(with: result)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let now = Date()
            lock.lock()
            let shouldReport = now.timeIntervalSince(lastReport) >= 0.1
            if shouldReport { lastReport = now }
            lock.unlock()
            if shouldReport {
                let ratio = totalBytesExpectedToWrite > 0 ? min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) : nil
                onProgress(ratio)
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                finish(.failure(UpdateError.badResponse))
                return
            }
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: location, to: destination)
                lock.lock()
                moved = true
                lock.unlock()
                onProgress(1)
                finish(.success(()))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(.failure(error))
                return
            }
            lock.lock()
            let ok = moved
            lock.unlock()
            if !ok { finish(.failure(UpdateError.badResponse)) }
        }
    }

    /// Mounts `dmg`, verifies the app inside, stages it next to `targetApp`, and spawns a detached
    /// swap-and-relaunch script that takes over once the current Arcty process exits.
    private nonisolated static func stageAndSwap(dmg: URL, targetApp: URL, current: AppVersion?, pid: pid_t) throws {
        let fm = FileManager.default
        let workDir = dmg.deletingLastPathComponent()
        let mountDir = workDir.appendingPathComponent("mnt", isDirectory: true)
        try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer {
            _ = run("/usr/bin/hdiutil", ["detach", "-force", mountDir.path])
            try? fm.removeItem(at: workDir)
        }

        guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, dmg.path]) == 0 else {
            throw UpdateError.commandFailed(String(localized: "Couldn't open the downloaded disk image."))
        }

        let mountedApp = mountDir.appendingPathComponent("Arcty.app")
        guard fm.fileExists(atPath: mountedApp.path) else {
            throw UpdateError.invalidBundle(String(localized: "The update didn't contain Arcty.app."))
        }

        // Verify bundle identity and version before copying into place.
        let plistURL = mountedApp.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == "dev.arcty.terminal",
              let newVersion = (plist["ArctyVersion"] as? String).flatMap(AppVersion.init) else {
            throw UpdateError.invalidBundle(String(localized: "The downloaded app isn't a valid Arcty build."))
        }
        if let current, newVersion <= current {
            throw UpdateError.invalidBundle(String(localized: "The downloaded build isn't newer than this version."))
        }

        // Stage next to the installed app (same volume) so the final swap is an atomic rename.
        let stagedApp = targetApp.deletingLastPathComponent().appendingPathComponent(targetApp.lastPathComponent + ".updating")
        try? fm.removeItem(at: stagedApp)
        guard run("/usr/bin/ditto", [mountedApp.path, stagedApp.path]) == 0 else {
            try? fm.removeItem(at: stagedApp)
            throw UpdateError.commandFailed(String(localized: "Couldn't copy the update into place."))
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", stagedApp.path])
        guard run("/usr/bin/codesign", ["--verify", "--deep", stagedApp.path]) == 0 else {
            try? fm.removeItem(at: stagedApp)
            throw UpdateError.invalidBundle(String(localized: "Code signature verification failed."))
        }

        // Detached helper: wait for this PID to exit, swap atomically with rollback, then relaunch.
        let script = """
            pid="$1"; target="$2"; staged="$3"; backup="${target}.previous"
            i=0
            while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 75 ]; do
                sleep 0.2
                i=$((i + 1))
            done
            kill -0 "$pid" 2>/dev/null && exit 1
            rm -rf "$backup"
            if mv "$target" "$backup" && mv "$staged" "$target"; then
                rm -rf "$backup"
                env -u GHOSTTY_RESOURCES_DIR -u GHOSTTY_BIN_DIR -u GHOSTTY_SHELL_FEATURES -u TERMINFO -u XDG_DATA_DIRS -u ZMX_SESSION -u CLAUDE_CODE_CHILD_SESSION -u CLAUDECODE open -n "$target"
            else
                [ -d "$backup" ] && [ ! -d "$target" ] && mv "$backup" "$target"
                rm -rf "$staged"
                exit 1
            fi
            """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script, "arcty-updater", String(pid), targetApp.path, stagedApp.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private nonisolated static func run(_ path: String, _ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }
}
