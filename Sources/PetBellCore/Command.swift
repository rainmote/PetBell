import Darwin
import Foundation
import os

public enum Command {
    private static let limit = 16 * 1024 * 1024
    // No shell or ambient provider credentials. Command arguments are application-owned.
    public static func read(
        _ executable: URL, _ args: [String], env: [String: String] = [:],
        timeout: TimeInterval = 4
    ) async -> Data? {
        guard !Task.isCancelled, timeout.isFinite, (0.01...120).contains(timeout) else { return nil }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let value = run(executable, args, env: env, timeout: timeout, cancelled: cancelled)
                    continuation.resume(returning: value)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func run(
        _ executable: URL, _ args: [String], env: [String: String],
        timeout: TimeInterval, cancelled: OSAllocatedUnfairLock<Bool>
    ) -> Data? {
        guard !cancelled.withLock({ $0 }) else { return nil }
        let task = Process(), pipe = Pipe()
        task.executableURL = executable
        task.arguments = args
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let keys = [
            "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
        ]
        var environment = ProcessInfo.processInfo.environment.filter { keys.contains($0.key) }
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["DO_NOT_TRACK"] = "1"
        environment["T3CODE_TELEMETRY_ENABLED"] = "false"
        for (k, v) in env { environment[k] = v }
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        do { try task.run() } catch { return nil }
        var captured = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var eof = false
        while clock.now < deadline && !cancelled.withLock({ $0 }) {
            if eof {
                if !task.isRunning { return task.terminationStatus == 0 ? captured : nil }
                usleep(5_000)
                continue
            }
            let ready = poll(&descriptor, 1, 50)
            if ready < 0 && errno != EINTR { break }
            if ready <= 0 { continue }
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n == 0 {
                eof = true
                continue
            }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                break
            }
            guard captured.count + n <= limit else { break }
            captured.append(buffer, count: n)
        }
        // A child may survive the CLI and keep stdout open. Never wait on EOF or
        // waitUntilExit on this path, and never signal a different process group.
        if task.isRunning {
            task.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(300)) {
                if task.isRunning { kill(task.processIdentifier, SIGKILL) }
            }
        }
        return nil
    }
}
