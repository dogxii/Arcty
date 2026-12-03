import Foundation

/// Optional isolated runtime profile, selected with the `ARCTY_PROFILE` environment variable.
///
/// A development build launched with `ARCTY_PROFILE=dev` keeps its own state file
/// (`~/Library/Application Support/Arcty-dev/`) and its own zmx session namespace (`arctydev-…`),
/// so it never reattaches to, or kills, the sessions of the Arcty you use day to day.
///
///     open --env ARCTY_PROFILE=dev build/Arcty.app
public enum AppProfile {
    public static let name: String? = {
        let raw = ProcessInfo.processInfo.environment["ARCTY_PROFILE"] ?? ""
        let sanitized = raw.lowercased().replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression)
        return sanitized.isEmpty ? nil : sanitized
    }()

    public static var supportDirectoryName: String {
        name.map { "Arcty-\($0)" } ?? "Arcty"
    }

    public static var sessionPrefix: String {
        name.map { "arcty\($0)-" } ?? "arcty-"
    }
}
