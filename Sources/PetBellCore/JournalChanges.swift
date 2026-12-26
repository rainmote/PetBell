import CoreServices
import Foundation

/// Event-driven tailing for session files. A low-frequency poll repairs dropped events,
/// follows changes to an old Codex thread and finds tools installed after launch.
public final class JournalChanges {
    public enum Kind: Sendable { case file, directory, poll }
    public let changes: AsyncStream<Kind>
    private let sink: AsyncStream<Kind>.Continuation
    private let queue = DispatchQueue(label: "io.petbell.journal", qos: .utility)
    private let timer: DispatchSourceTimer
    private var stream: FSEventStreamRef?

    private final class Receiver {
        let sink: AsyncStream<Kind>.Continuation
        init(_ sink: AsyncStream<Kind>.Continuation) { self.sink = sink }
    }

    public init(_ home: Home, source: Source) {
        let (sequence, continuation) = AsyncStream<Kind>.makeStream(bufferingPolicy: .bufferingNewest(4))
        changes = sequence
        sink = continuation
        timer = DispatchSource.makeTimerSource(queue: queue)
        let dirs =
            source == .codex
            ? [home.codex.appendingPathComponent("sessions")]
            : ["projects", "sessions"].map { home.claude.appendingPathComponent($0) }
        let receiver = Receiver(continuation)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(receiver).toOpaque(),
            retain: { p in
                guard let p else { return nil }
                return UnsafeRawPointer(Unmanaged<Receiver>.fromOpaque(p).retain().toOpaque())
            },
            release: { p in
                if let p { Unmanaged<Receiver>.fromOpaque(p).release() }
            }, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(
            nil,
            { _, info, count, _, flags, _ in
                guard let info else { return }
                let receiver = Unmanaged<Receiver>.fromOpaque(info).takeUnretainedValue()
                let changed = FSEventStreamEventFlags(
                    kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagItemRenamed
                        | kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                        | kFSEventStreamEventFlagRootChanged)
                let discover = (0..<count).contains { flags[$0] & changed != 0 }
                receiver.sink.yield(discover ? .directory : .file)
            }, &context, dirs.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.16,
            flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            if !FSEventStreamStart(stream) {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
        timer.setEventHandler { continuation.yield(.poll) }
        timer.schedule(
            deadline: .now(), repeating: stream == nil ? .milliseconds(640) : .milliseconds(1800),
            leeway: .milliseconds(110))
        timer.resume()
    }

    public var notifier: @Sendable (Kind) -> Void {
        let writer = sink
        return { value in writer.yield(value) }
    }
    public func requestScan() { sink.yield(.directory) }
    deinit {
        timer.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        sink.finish()
    }
}

/// FSEvents coalesces changes to a continuously open JSONL file. A vnode
/// notification also fires while the writer still holds its descriptor.
/// The feed owns only a bounded set of these and retains polling as a fallback.
final class JournalFileWatch {
    private let watch: DispatchSourceFileSystemObject
    private let inode: ino_t
    private static let queue = DispatchQueue(label: "io.petbell.append", qos: .utility)
    typealias Send = @Sendable (JournalChanges.Kind) -> Void
    init?(_ url: URL, notify: @escaping Send) {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return nil
        }
        inode = st.st_ino
        watch = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .revoke], queue: Self.queue)
        watch.setCancelHandler { close(fd) }
        watch.setEventHandler { [weak self] in
            guard let self else { return }
            let gone = !self.watch.data.intersection([.delete, .rename, .revoke]).isEmpty
            if gone { self.watch.cancel() }
            notify(gone ? .directory : .file)
        }
        watch.resume()
    }
    func matches(_ url: URL) -> Bool {
        var info = stat()
        return !watch.isCancelled && lstat(url.path, &info) == 0 && inode == info.st_ino
    }
    deinit { watch.cancel() }
}
