import AppKit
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
        guard let numbers = parts.first?.split(separator: ".").map({ Int($0) }),
              (1...3).contains(numbers.count), numbers.allSatisfy({ $0 != nil }) else { return nil }
        core = numbers.compactMap { $0 } + Array(repeating: 0, count: 3 - numbers.count)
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

/// Tells the user when a newer Arcty is on GitHub. It only reads the public list of releases,
/// about once a day (Settings › General); it never downloads or installs anything. A new version
/// is announced once, by notification, and stays visible in Settings until the user updates.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let releasesPage = URL(string: "https://github.com/dogxii/Arcty/releases")!
    /// Notification userInfo key holding the release page to open.
    nonisolated static let releaseURLUserInfoKey = "arcty.releaseURL"
    private static let api = URL(string: "https://api.github.com/repos/dogxii/Arcty/releases?per_page=20")!
    private static let interval: TimeInterval = 20 * 3600

    struct Release: Equatable, Sendable {
        let version: AppVersion
        let page: URL
    }

    enum Status: Equatable {
        case idle, checking, upToDate, available(Release), failed
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var lastChecked: Date?
    /// This build's version (`ArctyVersion` in Info.plist); nil for `swift build` binaries.
    let current: AppVersion?

    private let settings = ArctySettings.shared
    private var timer: Timer?

    private enum Keys {
        static let lastChecked = "updates.lastChecked"
        static let available = "updates.availableVersion"
        static let availablePage = "updates.availablePage"
        static let notified = "updates.notifiedVersion"
    }

    private init() {
        // Dev profiles can pretend to be an older build: ARCTY_DEBUG_VERSION=0.1.0-alpha.1.
        let override = AppProfile.name != nil ? ProcessInfo.processInfo.environment["ARCTY_DEBUG_VERSION"] : nil
        current = (override ?? Bundle.main.infoDictionary?["ArctyVersion"] as? String).flatMap(AppVersion.init)
        let defaults = settings.defaults
        lastChecked = defaults.object(forKey: Keys.lastChecked) as? Date
        // What the last check found, until the user updates past it.
        if let current,
           let version = defaults.string(forKey: Keys.available).flatMap(AppVersion.init),
           let page = defaults.string(forKey: Keys.availablePage).flatMap(URL.init(string:)),
           version > current {
            status = .available(Release(version: version, page: page))
        }
    }

    func start() {
        guard timer == nil, current != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.checkIfDue() }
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
        guard let current, status != .checking else { return }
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

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: URL
        let draft: Bool
    }

    /// The newest published release above `current`. People on a stable build aren't offered prereleases.
    private static func newest(in releases: [GitHubRelease], than current: AppVersion) -> Release? {
        releases
            .filter { !$0.draft }
            .compactMap { r in AppVersion(r.tag_name).map { Release(version: $0, page: r.html_url) } }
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
            return
        }
        status = .available(release)
        defaults.set(release.version.description, forKey: Keys.available)
        defaults.set(release.page.absoluteString, forKey: Keys.availablePage)
        // Once per version, whichever way it was found.
        guard defaults.string(forKey: Keys.notified) != release.version.description else { return }
        defaults.set(release.version.description, forKey: Keys.notified)
        if notify { post(release) }
    }

    private func post(_ release: Release) {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let content = UNMutableNotificationContent()
        content.title = "Arcty \(release.version) is available"
        content.body = "Click to see what's new and download it."
        content.userInfo = [Self.releaseURLUserInfoKey: release.page.absoluteString]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "update-\(release.version)", content: content, trigger: nil)
        )
    }
}
