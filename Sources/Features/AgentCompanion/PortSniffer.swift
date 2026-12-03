import Foundation

public struct ListeningPortInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(pid):\(port)" }
    public let pid: Int32
    public let port: Int
    public let processName: String
}

/// Detects locally listening TCP dev-server ports (e.g. :3000, :5173, :8080)
/// and supports one-click browser open or killing stuck zombie dev servers.
public enum PortSniffer {
    public static func listLocalDevPorts() -> [ListeningPortInfo] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else {
                return []
            }
            return parseLsofFieldOutput(text)
        } catch {
            return []
        }
    }

    public static func killProcess(pid: Int32) {
        kill(pid, SIGTERM)
    }

    /// Sends SIGTERM to whatever currently listens on `port` (looked up fresh, so a stale PID
    /// from the last poll can never hit an unrelated process).
    public static func stopListener(onPort port: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            for info in listLocalDevPorts() where info.port == port {
                killProcess(pid: info.pid)
            }
        }
    }

    private static func parseLsofFieldOutput(_ text: String) -> [ListeningPortInfo] {
        var results: [ListeningPortInfo] = []
        var seen = Set<String>()
        var currentPid: Int32 = 0
        var currentCmd = ""

        for rawLine in text.split(whereSeparator: \.isNewline) {
            guard let prefix = rawLine.first else { continue }
            let val = String(rawLine.dropFirst())
            switch prefix {
            case "p":
                currentPid = Int32(val) ?? 0
            case "c":
                currentCmd = val
            case "n":
                // Examples: "*:5173", "127.0.0.1:3000", "[::1]:8080"
                if let colon = val.lastIndex(of: ":"),
                   let port = Int(val[val.index(after: colon)...]),
                   port >= 1024 && port <= 65535,
                   currentPid > 0 {
                    let key = "\(currentPid):\(port)"
                    if seen.insert(key).inserted {
                        results.append(ListeningPortInfo(pid: currentPid, port: port, processName: currentCmd))
                    }
                }
            default:
                break
            }
        }
        return results.sorted { $0.port < $1.port }
    }
}
