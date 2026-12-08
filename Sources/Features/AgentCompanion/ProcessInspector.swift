import Darwin
import Foundation

/// In-process process-tree and socket inspection via libproc / sysctl.
///
/// Replaces spawning `ps -ax` and `lsof` every poll: those scan every process on the system and
/// cost ~80 ms of CPU per tick, while walking only the descendants of our own sessions this way
/// takes well under a millisecond.
enum ProcessInspector {
    struct Process: Sendable {
        let pid: pid_t
        let ppid: pid_t
        /// Lower-cased argv joined by spaces (argv[0] as typed, e.g. "claude", not the resolved binary).
        let command: String
    }

    /// All descendants of `root` (breadth-first, parents before children).
    static func descendants(of root: pid_t) -> [Process] {
        var result: [Process] = []
        var queue: [pid_t] = [root]
        var visited: Set<pid_t> = [root]
        var index = 0
        while index < queue.count {
            let parent = queue[index]
            index += 1
            for child in childPIDs(of: parent) where visited.insert(child).inserted {
                result.append(Process(pid: child, ppid: parent, command: arguments(of: child) ?? ""))
                queue.append(child)
            }
            if result.count > 512 { break } // runaway fork bomb guard
        }
        return result
    }

    static func childPIDs(of pid: pid_t) -> [pid_t] {
        var capacity = 64
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let count = Int(proc_listchildpids(pid, &buffer, Int32(capacity * MemoryLayout<pid_t>.size)))
            guard count > 0 else { return [] }
            if count < capacity || capacity >= 4096 {
                return Array(buffer.prefix(count))
            }
            capacity *= 4
        }
    }

    /// Whether the shell `shellPID` (the pid `zmx list` reports) is sitting in its line editor (zsh ZLE, readline,
    /// fish): those switch the tty to non-canonical mode while they wait for a command. Typing
    /// before that makes the terminal echo the text once more. nil when it can't be told.
    static func lineEditorActive(shellPID shell: pid_t) -> Bool? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(shell, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let dev = dev_t(bitPattern: info.e_tdev)
        guard dev != -1, let name = devname(dev, S_IFCHR) else { return nil }
        let fd = open("/dev/" + String(cString: name), O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var t = termios()
        guard tcgetattr(fd, &t) == 0 else { return nil }
        return (t.c_lflag & tcflag_t(ICANON)) == 0
    }

    /// When the process started.
    static func startTime(of pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// argv of a process (KERN_PROCARGS2), lower-cased and space-joined; nil if unreadable.
    static func arguments(of pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &data, &size, nil, 0) == 0 else { return nil }

        let argc = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        // Layout: argc, exec path, NUL padding, argv[0] … argv[argc-1], env…
        var i = MemoryLayout<Int32>.size
        while i < size, data[i] != 0 { i += 1 }
        while i < size, data[i] == 0 { i += 1 }
        var args: [String] = []
        var start = i
        // Only the first few arguments matter for naming the job.
        let wanted = min(Int(argc), 3)
        while i < size, args.count < wanted {
            if data[i] == 0 {
                args.append(String(decoding: data[start..<i], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        return args.isEmpty ? nil : args.joined(separator: " ").lowercased()
    }

    /// TCP ports `pid` is listening on.
    static func listeningPorts(of pid: pid_t) -> [Int] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 8)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }

        var ports: [Int] = []
        let socketInfoSize = Int32(MemoryLayout<socket_fdinfo>.size)
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, socketInfoSize) == socketInfoSize,
                  info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if port > 0, !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    /// Paths of open vnode file descriptors (files and directories) held by `pid`.
    /// Returns `nil` if the process's fd table couldn't be inspected.
    static func openFilePaths(of pid: pid_t) -> [String]? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 8)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return nil }

        var paths: [String] = []
        let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) == infoSize else { continue }
            let path = withUnsafePointer(to: &info.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if !path.isEmpty { paths.append(path) }
        }
        return paths
    }
}
