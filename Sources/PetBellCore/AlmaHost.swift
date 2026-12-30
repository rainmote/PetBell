import Darwin
import Foundation

/// The native desktop app writes the server PID and executable path to this file.
/// Use only the port number from its filename, never a host or URL from a process.
struct AlmaHost: Equatable, Sendable {
    let pid: pid_t
    let port: Int

    static func find(_ home: Home) -> Self? {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: home.alma.path) else { return nil }
        for file in files.sorted() where file.hasPrefix("native-server-") && file.hasSuffix(".pid") {
            guard let port = Int(file.dropFirst("native-server-".count).dropLast(4)),
                (1024...65535).contains(port),
                let bytes = LocalFile.read(home.alma.appendingPathComponent(file), max: 8192),
                let line = String(decoding: bytes, as: UTF8.self).split(separator: "\n").first,
                let pid = pid_t(line), pid > 1, CLIHost.identify(CLIHost.executable(pid)) == .alma
            else { continue }
            return Self(pid: pid, port: port)
        }
        return nil
    }
}

/// Identify the launcher from executable paths only. A Codex Desktop header
/// can also be written by the ACP adapter bundled with a different client.
enum CLIHost {
    case alma, herdr, orca

    fileprivate static func executable(_ pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return "" }
        return String(cString: path)
    }

    static func identify(_ name: String) -> Self? {
        if name.hasSuffix(".app/Contents/Resources/alma-server/go/alma-server")
            || name.hasSuffix(".app/Contents/Resources/alma-server/runtime/alma-server")
        {
            return .alma
        }
        if name.hasSuffix("/herdr") || name.hasSuffix("/herdr-core") { return .herdr }
        if name.hasSuffix("/Orca.app/Contents/MacOS/Orca")
            || name.hasSuffix("/Orca.app/Contents/Resources/runtime/bun-aot/orca-runtime")
            || name.hasSuffix("/Orca Agents.app/Contents/MacOS/Orca Agents")
            || name.hasSuffix("/Orca Agents.app/Contents/Resources/daemon/bin/orca-terminal-host")
        {
            return .orca
        }
        return nil
    }

    static func owner(of pid: pid_t) -> Self? {
        var current = pid
        for _ in 0..<12 {
            if current <= 1 { return nil }
            if let host = identify(executable(current)) { return host }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size,
                let parent = pid_t(exactly: info.pbi_ppid), parent != current
            else { return nil }
            current = parent
        }
        return nil
    }

    // An app inspecting the same file is not evidence of ownership. Only
    // follow the ancestry of a Codex process holding this particular rollout.
    static func managesRollout(_ file: URL, home: Home) -> Bool {
        var pids = [pid_t](repeating: 0, count: 32)
        let size = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let n = proc_listpidspath(
            UInt32(PROC_UID_ONLY), geteuid(), file.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &pids, size)
        guard n > 0 else { return false }
        return pids.prefix(Int(n) / MemoryLayout<pid_t>.stride).contains { pid in
            guard pid != getpid(), executable(pid).hasSuffix("/codex"), let host = owner(of: pid) else {
                return false
            }
            return host != .herdr || AlmaHost.find(home) != nil
        }
    }
}
