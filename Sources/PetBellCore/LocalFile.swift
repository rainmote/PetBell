import Darwin
import Foundation

/// Local integration files may be replaced while being inspected. Check the descriptor,
/// reject devices and FIFOs, and don't follow the last component if it's a symlink.
package enum LocalFile {
    package static func regular(_ url: URL) -> (FileHandle, stat)? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            close(fd)
            return nil
        }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), info)
    }
    package static func read(_ url: URL, max: Int) -> Data? {
        guard let (file, info) = regular(url) else { return nil }
        defer { try? file.close() }
        guard info.st_size <= max else { return nil }
        do {
            var data = Data()
            while data.count <= max, let block = try file.read(upToCount: min(max - data.count + 1, 65536)),
                !block.isEmpty
            {
                data.append(block)
            }
            return data.count <= max ? data : nil
        } catch { return nil }
    }
    package static func privateFolder(_ url: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid() else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if st.st_mode & 0o077 != 0 {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }
    /// Keep the temporary file private even before the final rename.
    package static func write(_ data: Data, to url: URL) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".petbell-" + UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? handle.close()
            unlink(temp.path)
        }
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
