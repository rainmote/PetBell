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
                let pid = pid_t(line), pid > 1, isServer(executable(pid))
            else { continue }
            return Self(pid: pid, port: port)
        }
        return nil
    }

    private static func executable(_ pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return "" }
        return String(cString: path)
    }

    private static func isServer(_ name: String) -> Bool {
        return name.hasSuffix(".app/Contents/Resources/alma-server/go/alma-server")
            || name.hasSuffix(".app/Contents/Resources/alma-server/runtime/alma-server")
    }

    static func manages(_ pid: pid_t, includeHerdr: Bool = false) -> Bool {
        var current = pid
        for _ in 0..<12 {
            if current <= 1 { return false }
            let name = executable(current)
            if isServer(name) { return true }
            if includeHerdr && (name.hasSuffix("/herdr") || name.hasSuffix("/herdr-core")) { return true }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size,
                let parent = pid_t(exactly: info.pbi_ppid), parent != current
            else { return false }
            current = parent
        }
        return false
    }

    // codex-acp is shared with unrelated clients. Check the process holding this
    // rollout, without inspecting command lines, prompt content or environment.
    static func managesRollout(_ file: URL) -> Bool {
        var pids = [pid_t](repeating: 0, count: 32)
        let size = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let n = proc_listpidspath(
            UInt32(PROC_UID_ONLY), geteuid(), file.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &pids, size)
        guard n > 0 else { return false }
        return pids.prefix(Int(n) / MemoryLayout<pid_t>.stride).contains {
            $0 != getpid() && manages($0, includeHerdr: true)
        }
    }
}
