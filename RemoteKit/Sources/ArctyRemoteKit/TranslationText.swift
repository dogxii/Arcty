import Foundation

/// Keeps what must not be translated out of a translator's hands: `code`, paths, URLs, flags,
/// file names and identifiers inside a sentence are swapped for placeholders before
/// translation and put back after, so "run `claude --resume <id>` in ~/app" stays runnable.
public enum TranslationText {
    public struct Protected: Equatable, Sendable {
        public let text: String
        public let tokens: [String]
    }

    /// Placeholders are short, unlikely words a translator leaves alone ("X0", "X1"…) with
    /// spaces around them; `restore` also accepts them without.
    public static func protect(_ text: String) -> Protected {
        var tokens: [String] = []
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            out += "X\(tokens.count)"
            tokens.append(ns.substring(with: match.range))
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)
        return Protected(text: out, tokens: tokens)
    }

    /// Puts the originals back; nil if the translator lost one (then show the original line).
    public static func restore(_ translated: String, _ tokens: [String]) -> String? {
        var out = translated
        // Highest first, so X1 doesn't eat the start of X10.
        for index in tokens.indices.reversed() {
            let placeholder = "X\(index)"
            guard let range = out.range(of: placeholder) else { return nil }
            out.replaceSubrange(range, with: tokens[index])
        }
        return out
    }

    private static let pattern: NSRegularExpression = {
        let parts = [
            "`[^`]+`",                                  // `code`
            "https?://[^\\s)\\]>]+",                    // URLs
            "(?<![\\w/])(?:~|\\.{1,2})?/[\\w.@~+-]+(?:/[\\w.@*~+-]*)*", // paths, not "and/or"
            "<[A-Za-z][\\w-]*>",                        // <placeholders>
            "(?<![\\w-])--?[A-Za-z][\\w-]*",              // --flags, -c, not "built-in"
            "\\b[\\w-]+\\.(?:swift|md|json|jsonl|ya?ml|toml|db|py|js|ts|tsx|sh|txt|log|png|jpg|plist)\\b", // file names
            "\\b[A-Za-z_]\\w*(?:\\.[A-Za-z_]\\w*)+\\(?\\)?",  // a.b.c, foo.bar()
            "\\b[a-z]+[A-Z]\\w*\\b",                    // camelCase
            "\\b\\w+_\\w+\\b",                          // snake_case
            "[⌘⌥⇧⌃]+\\S*"                               // ⇧⌘A
        ]
        return try! NSRegularExpression(pattern: parts.joined(separator: "|"))
    }()
}
