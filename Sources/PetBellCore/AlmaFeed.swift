import Foundation

/// Read-only subscriptions to the Alma desktop server. No client commands,
/// answers, tool decisions or authentication material are sent.
public actor AlmaFeed {
    public typealias Deliver = @Sendable ([Signal], Set<Key>) async -> Void
    private let home: Home
    private let deliver: Deliver
    private let session: URLSession
    private var host: AlmaHost?
    private var sockets = [AlmaChannel: URLSessionWebSocketTask]()
    private var threads: AlmaThreads
    private var panes = AlmaPanes()
    private var retrying = false

    public init(_ home: Home, deliver: @escaping Deliver) {
        self.home = home
        self.deliver = deliver
        threads = AlmaThreads(home)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 8
        session = URLSession(configuration: config, delegate: LocalSession(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func stop() {
        for socket in sockets.values { socket.cancel(with: .goingAway, reason: nil) }
        sockets.removeAll()
        host = nil
        retrying = false
    }

    public func tick(force: Bool = false) async -> FeedInfo {
        let server = AlmaHost.find(home)
        if server != host || force {
            stop()
            host = server
            let now = Date()
            let owned = panes.owned
            let removed = panes.reset(now: now) + threads.disconnected(.threads, now: now)
            if !removed.isEmpty || !owned.isEmpty { await deliver(removed, []) }
        }
        guard let server else {
            let installed = FileManager.default.fileExists(atPath: home.alma.path) || home.cli(.alma) != nil
            return installed ? FeedInfo(.ready, "已识别 · 等待启动") : FeedInfo(.offline, "未检测到")
        }
        for channel in AlmaChannel.allCases where sockets[channel] == nil {
            guard !Task.isCancelled,
                let url = URL(string: "ws://127.0.0.1:\(server.port)/ws/\(channel.rawValue)")
            else { continue }
            let socket = session.webSocketTask(with: url)
            socket.maximumMessageSize = 8 * 1024 * 1024
            sockets[channel] = socket
            socket.resume()
            Task { [weak self] in await self?.listen(socket, channel: channel) }
        }
        // The handoff streams stay silent until a request arrives. Check the
        // WebSocket upgrade itself instead of blocking reads on a ping reply.
        if sockets.count == AlmaChannel.allCases.count,
            sockets.values.allSatisfy({ ($0.response as? HTTPURLResponse)?.statusCode == 101 })
        {
            retrying = false
            return FeedInfo(.active, "对话与 herdr · 本机实时监听")
        }
        return retrying ? FeedInfo(.warning, "部分连接中断 · 正在重试") : FeedInfo(.ready, "正在连接本机服务")
    }

    private func listen(_ socket: URLSessionWebSocketTask, channel: AlmaChannel) async {
        let since = Date()
        do {
            while sockets[channel] === socket {
                let frame = try await socket.receive()
                guard sockets[channel] === socket else { return }
                let bytes: Data
                switch frame {
                case .string(let s): bytes = Data(s.utf8)
                case .data(let d): bytes = d
                @unknown default: continue
                }
                guard let message = json(bytes) else { continue }
                let now = Date(), previous = panes.owned
                let signals: [Signal]
                switch channel {
                case .herdr: signals = panes.consume(message, now: now)
                case .threads: signals = threads.consume(message, now: now)
                case .approval, .question:
                    signals = threads.handoff(message, channel: channel, since: since, now: now)
                }
                if !signals.isEmpty || previous != panes.owned { await deliver(signals, panes.owned) }
            }
        } catch {
            guard sockets[channel] === socket else { return }
            sockets.removeValue(forKey: channel)
            retrying = true
            socket.cancel(with: .goingAway, reason: nil)
            if channel == .threads {
                // Losing the turn stream clears its request map. Reconnect the
                // two handoff streams too so Alma replays any outstanding cards.
                for other in [AlmaChannel.approval, .question] {
                    sockets.removeValue(forKey: other)?.cancel(with: .goingAway, reason: nil)
                }
            }
            let now = Date()
            let removed = channel == .herdr ? panes.reset(now: now) : threads.disconnected(channel, now: now)
            await deliver(removed, panes.owned)
        }
    }
}
