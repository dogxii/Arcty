import AppKit

/// Clean helper extension for opening localhost dev ports or revealing files in Finder.
public extension URL {
    static func localhost(port: Int) -> URL? {
        URL(string: "http://localhost:\(port)")
    }
}
