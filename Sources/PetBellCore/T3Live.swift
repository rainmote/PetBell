import Foundation

private final class LocalSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public actor T3Live {
    public typealias Deliver = @Sendable ([Signal], FeedInfo) async -> Void
    private let home: Home
    private var ws: URLSessionWebSocketTask?
    private var token: (origin: String, key: String, valid: Date)?
    private let urlSession: URLSession
    private let deliver: Deliver
    private var connected = false
    private var busy = false
    private var syncDate: Date?
    private var lastTry: Date = .distantPast
    private var lastDBKey = ""
    private var initial = true
    private var liveRuns = [String: String]()
    private var requestedWebsocket: Bool?
    private var lastBase: URL?
    private var generation = 0
    private var job: Task<Void, Never>?
    private var ping: Task<Void, Never>?
    public init(_ home: Home, deliver: @escaping Deliver) {
        self.home = home
        self.deliver = deliver
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 7
        urlSession = URLSession(configuration: config, delegate: LocalSession(), delegateQueue: nil)
    }
    deinit { urlSession.invalidateAndCancel() }
    public static func loopback(_ runtime: Object) -> URL? {
        guard let spec = runtime["origin"] as? String, let url = URL(string: spec),
            ["127.0.0.1", "localhost", "[::1]", "::1"].contains(url.host),
            let port = url.port, (1...65535).contains(port), url.scheme == "http",
            url.user == nil, url.password == nil, url.path.isEmpty || url.path == "/",
            url.query == nil, url.fragment == nil
        else { return nil }
        if let pid = runtime["pid"] as? Int32, (pid < 1 || kill(pid, 0) != 0) { return nil }
        return url
    }
    private func runtime() -> URL? {
        guard let d = LocalFile.read(home.runtime, max: 262144), let obj = json(d) else { return nil }
        return Self.loopback(obj)
    }
    private func fileKey(_ url: URL) -> String {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "" }
        return String((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) + "/"
            + String((a[.size] as? Int) ?? 0)
    }
    private func reset() {
        generation &+= 1
        job?.cancel()
        ping?.cancel()
        ws?.cancel(with: .goingAway, reason: nil)
        job = nil
        ping = nil
        ws = nil
        busy = false
        connected = false
        syncDate = nil
        lastDBKey = ""
    }
    public func reconnect() {
        reset()
        lastTry = .distantPast
    }
    public func stop() {
        reset()
        token = nil
        initial = true
        liveRuns = [:]
        lastTry = .distantPast
        lastBase = nil
        requestedWebsocket = nil
    }
    // During a transport change, a running task can end before the next snapshot.
    // Only reopen the notification gate for a turn we were already following.
    private func reconcile(_ records: [Signal], entire: Bool, at now: Date) -> [Signal] {
        var output = records
        if entire {
            let incoming = Set(records.map(\.key.session))
            for id in Array(liveRuns.keys) where !incoming.contains(id) {
                output.append(Signal(.t3, id, .idle, at: now, baseline: true))
            }
        }
        for index in output.indices {
            let s = output[index]
            let key = s.key.session
            if let previous = liveRuns[key], !initial, previous == s.run {
                if s.phase.attention { output[index].baseline = false }
                if s.phase.terminal && s.at < now { output[index].at = now }
            }
            if s.phase.active { liveRuns[key] = s.run } else { liveRuns.removeValue(forKey: key) }
        }
        return output
    }
    // Runs in the background even if the pet window is hidden. Local SQLite is a read-only fallback.
    public func tick(allowWebsocket: Bool = true) async {
        let now = Date(), base = runtime()
        if allowWebsocket != requestedWebsocket || lastBase != base {
            if !allowWebsocket || lastBase != base { token = nil }
            requestedWebsocket = allowWebsocket
            lastBase = base
            lastTry = .distantPast
            reset()
        }
        if ws != nil || busy {
            if !allowWebsocket || base == nil || (token != nil && token!.origin != base?.absoluteString)
                || (connected && (token?.valid ?? .distantPast) < now)
                || (!connected && now.timeIntervalSince(lastTry) > 16)
            {
                reset()
            }
        }
        if connected { return }
        let hasDB = FileManager.default.fileExists(atPath: home.t3DB.path)
        let cli = home.cli(.t3)
        if let base, let cli, allowWebsocket, !busy, now.timeIntervalSince(lastTry) > 35 {
            lastTry = now
            busy = true
            let n = generation
            job = Task { [weak self] in await self?.subscribe(base, cli: cli, generation: n) }
        }
        if !hasDB {
            let unavailable = base != nil && (!allowWebsocket || cli == nil || !busy)
            let link = FeedInfo(
                unavailable ? .warning : cli == nil && base == nil ? .offline : .ready,
                unavailable ? "无法读取状态 · 等待重试" : base == nil ? (cli == nil ? "未检测到" : "等待 T3 Code 启动") : "正在连接本机服务")
            let events = base == nil ? reconcile([], entire: true, at: now) : []
            await deliver(events, link)
            return
        }
        let wal = URL(fileURLWithPath: home.t3DB.path + "-wal")
        let key = fileKey(wal) + fileKey(home.t3DB) + (base?.absoluteString ?? "") + String(allowWebsocket)
        if key == lastDBKey { return }
        guard let events = T3Database.read(home.t3DB, baseline: initial, now: now) else {
            await deliver(
                [], FeedInfo(base == nil ? .ready : .warning, base == nil ? "已识别 · 等待启动" : "暂时无法读取本机状态"))
            return
        }
        // A T3 process that crashed can leave a running projection on disk indefinitely.
        let offline = base == nil && !FileManager.default.fileExists(atPath: wal.path)
        let rows = reconcile(offline ? events.filter { !$0.phase.active } : events, entire: true, at: now)
        lastDBKey = key
        initial = false
        let link = base == nil && liveRuns.isEmpty ? FeedInfo(.ready, "已识别 · 等待启动") : FeedInfo(.active, "本机只读数据库")
        await deliver(rows, link)
    }
    private func subscribe(_ base: URL, cli: URL, generation n: Int) async {
        defer { if generation == n { reset() } }
        do {
            if token == nil || token!.origin != base.absoluteString || token!.valid < Date() {
                guard
                    let result = await Command.read(
                        cli,
                        [
                            "auth", "session", "issue", "--base-dir", home.t3.path,
                            "--scope", "orchestration:read", "--label", "PetBell (local read only)", "--ttl", "2h",
                            "--json",
                        ],
                        env: ["T3CODE_HOME": home.t3.path], timeout: 7),
                    let obj = json(result), let key = obj["token"] as? String,
                    let scopes = obj["scopes"] as? [String], scopes == ["orchestration:read"],
                    generation == n, runtime() == base
                else { return }
                token = (base.absoluteString, key, Date().addingTimeInterval(7100))
            }
            guard let token, generation == n else { return }
            var req = URLRequest(url: base.appendingPathComponent("api/auth/websocket-ticket/rpc"))
            req.httpMethod = "POST"
            req.setValue("Bearer " + token.key, forHTTPHeaderField: "Authorization")
            req.setValue("2", forHTTPHeaderField: "x-t3-orchestration-protocol")
            let (data, response) = try await urlSession.data(for: req)
            guard n == generation else { return }
            if let status = (response as? HTTPURLResponse)?.statusCode, status == 401 {
                self.token = nil
                return
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200, let ticket = json(data)?["ticket"] as? String,
                var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
            else { return }
            parts.scheme = "ws"
            parts.path = "/ws"
            parts.queryItems = [
                URLQueryItem(name: "orchestrationProtocol", value: "2"),
                URLQueryItem(name: "wsTicket", value: ticket),
            ]
            guard let url = parts.url, n == generation else { return }
            let socket = urlSession.webSocketTask(with: url)
            socket.maximumMessageSize = 32 * 1024 * 1024
            ws = socket
            socket.resume()
            func send(_ obj: Object) async throws {
                let d = try JSONSerialization.data(withJSONObject: obj)
                try await socket.send(.string(String(decoding: d, as: UTF8.self)))
            }
            try await send([
                "_tag": "Request", "id": "1", "tag": "orchestration.subscribeShell",
                "payload": ["requestCompletionMarker": true], "headers": [],
            ])
            var tracker = T3Tracker()
            ping = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 15_000_000_000)
                        try await socket.send(.string(#"{"_tag":"Ping"}"#))
                        await self?.checkLiveness(n)
                    } catch {
                        socket.cancel(with: .goingAway, reason: nil)
                        break
                    }
                }
            }
            while !Task.isCancelled && n == generation {
                let frame = try await socket.receive()
                guard generation == n else { return }
                let bytes: Data
                switch frame {
                case .string(let s): bytes = Data(s.utf8)
                case .data(let d): bytes = d
                @unknown default: return
                }
                guard let envelope = json(bytes) else { return }
                syncDate = Date()
                if envelope["_tag"] as? String == "Pong" { continue }
                guard envelope["_tag"] as? String == "Chunk", let items = envelope["values"] as? [Object] else {
                    return
                }
                var collected = [Signal]()
                for item in items {
                    if ["snapshot-required", "thread.patched"].contains(item["kind"] as? String ?? "") { return }
                    let now = Date()
                    let values = tracker.consume(item, at: now)
                    collected += reconcile(values, entire: item["kind"] as? String == "snapshot", at: now)
                }
                try await send(["_tag": "Ack", "requestId": "1"])
                guard n == generation else { return }
                connected = tracker.synchronized
                if connected {
                    busy = false
                    initial = false
                }
                await deliver(
                    collected, FeedInfo(connected ? .active : .ready, connected ? "WebSocket · 实时监听" : "正在同步"))
            }
        } catch { return }  // Deliberately omit errors containing a ticket or request body.
    }
    private func checkLiveness(_ n: Int) {
        guard generation == n else { return }
        if Date().timeIntervalSince(syncDate ?? lastTry) > 48 { reset() }
    }
}
