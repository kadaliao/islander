import Foundation
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "api")

/// 对方发来的一条指令，已经在后台解析好
enum APICommand: Sendable {
    case hello
    case show(id: String, patch: ActivityPatch)
    case update(id: String, patch: ActivityPatch)
    case end(id: String, after: TimeInterval?, patch: ActivityPatch?)
    case notify(patch: ActivityPatch)
    case effect(IslandEffect)
    case list
    /// 订阅自己名下所有活动的事件
    case subscribe
    case ping
    case invalid(String)
    case disconnected
}

/// 回复时对上号用：对方给的 seq 原样带回去
enum APISeq: Sendable {
    case int(Int)
    case string(String)

    var json: Any {
        switch self {
        case .int(let value): value
        case .string(let value): value
        }
    }
}

struct APIRequest: Sendable {
    let connection: Int
    let client: ActivityClient
    var command: APICommand
    /// 合并过的更新可能对应好几条消息，每条都要回
    var seqs: [APISeq]
}

/// 给其他 App 用的接口：一个 Unix 域套接字，一行一条 JSON（协议见 docs/API.md）。
///
/// 性能上的几条底线都在这里守着：
/// - 收、拆、解析（包括图片解码）全在一条后台队列上，主线程只拿到解析好的结果；
/// - 同一个活动连着来的更新在后台就合并成一条，主线程每秒最多被叫 30 次，对方发得再快也一样；
/// - 每条连接每 100 毫秒最多处理 100 条消息，超了就先不读它的套接字（对方的写会被内核挡住），不丢消息也不白耗 CPU；
/// - 一行最长 256 KB，最多 32 条连接；空闲时没有定时器，全靠内核的可读通知。
final class APIServer: @unchecked Sendable {
    static let shared = APIServer()

    static let maxLineLength = 256 * 1024
    static let maxConnections = 32
    /// 每条连接每个时间窗（100 毫秒）最多处理多少条消息
    private static let budgetPerWindow = 40
    /// 所有连接加起来，一个时间窗里最多处理多少条：接进来的 App 再多、再吵，岛民花在解析上的时间也有个顶
    private static let totalBudgetPerWindow = 120
    private static let window: DispatchTimeInterval = .milliseconds(100)
    /// 两次交给主线程之间至少隔多久
    private static let flushInterval: UInt64 = 33_000_000
    private static let maxOutbox = 1024 * 1024

    static var socketPath: String { Islander.socketPath }

    private let queue = DispatchQueue(label: "com.kadaliao.islander.api", qos: .utility)

    // 以下只在 queue 上碰
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var nextConnectionID = 1
    private var pending: [APIRequest] = []
    /// pending 里每个活动最后那条 update 的位置，新来的 update 并进去
    private var pendingUpdates: [UpdateSlot: Int] = [:]
    private var flushScheduled = false
    private var lastFlush: UInt64 = 0
    private var totalWindowStart = DispatchTime.now()
    private var totalHandledInWindow = 0
    /// 读套接字用的缓冲区，所有连接轮流用（都在同一条队列上）
    private var scratch = [UInt8](repeating: 0, count: 64 * 1024)
    /// 解析好的指令交给谁（在主线程上调用）
    private var handler: (@MainActor @Sendable ([APIRequest]) -> Void)?

    private struct UpdateSlot: Hashable {
        let connection: Int
        let id: String
    }

    /// 只在 queue 上碰
    private final class Connection: @unchecked Sendable {
        let id: Int
        let fd: Int32
        var client: ActivityClient
        var readSource: DispatchSourceRead?
        var writeSource: DispatchSourceWrite?
        /// 还盯着这个描述符的事件源有几个：全都取消完了才能关它
        var liveSources = 0
        var buffer = Data()
        var outbox = Data()
        var windowStart = DispatchTime.now()
        var handledInWindow = 0
        var isThrottled = false
        var isClosed = false

        init(id: Int, fd: Int32, client: ActivityClient) {
            self.id = id
            self.fd = fd
            self.client = client
        }

        func sourceCancelled() {
            liveSources -= 1
            if liveSources == 0 { Darwin.close(fd) }
        }
    }

    private init() {}

    // MARK: - 开关

    func start(handler: @escaping @MainActor @Sendable ([APIRequest]) -> Void) {
        queue.async {
            self.handler = handler
            guard self.listenFD < 0 else { return }
            self.listen()
        }
    }

    func stop() {
        queue.sync {
            guard self.listenFD >= 0 else { return }
            self.acceptSource?.cancel()
            self.acceptSource = nil
            for connection in self.connections.values {
                self.close(connection, notify: true)
            }
            self.listenFD = -1
            unlink(Self.socketPath)
        }
    }

    private func listen() {
        let path = Self.socketPath
        let directory = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            log.error("建不了套接字所在的文件夹：\(error.localizedDescription, privacy: .public)")
            return
        }
        // 已经有一个岛民在这个套接字上听着（比如同时开了正式版和调试版）：不抢它的
        if let other = try? IslanderConnection(path: path) {
            other.close()
            log.notice("已经有另一个岛民在提供对外接口，这一个不开")
            return
        }
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return log.error("socket() 失败：\(errno)") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(fd)
            return log.error("套接字路径太长，对外接口没开")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // 只有当前用户能连
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 16) == 0 else {
            log.error("对外接口没开：\(String(cString: strerror(errno)), privacy: .public)")
            Darwin.close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        listenFD = fd
        acceptSource = source
        log.info("对外接口开在 \(path, privacy: .public)")
    }

    // MARK: - 连接

    private func acceptPending() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            guard connections.count < Self.maxConnections else {
                Darwin.close(fd)
                continue
            }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

            let connection = Connection(id: nextConnectionID, fd: fd, client: Self.identify(fd))
            nextConnectionID += 1
            connections[connection.id] = connection

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self, weak connection] in
                guard let self, let connection else { return }
                self.readAvailable(connection)
            }
            source.setCancelHandler { connection.sourceCancelled() }
            connection.liveSources += 1
            source.resume()
            connection.readSource = source
        }
    }

    /// 连过来的是哪个 App：问内核对面的进程号，再顺着可执行文件找到它的 App 包
    private static func identify(_ fd: Int32) -> ActivityClient {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else {
            return ActivityClient(id: "unknown", name: "未知进程")
        }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else {
            return ActivityClient(id: "unknown", name: "未知进程")
        }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let executable = URL(fileURLWithPath: path)

        // 最外层的 .app（Electron 之类的辅助进程住在主 App 的包里面）
        var bundleURL: URL?
        var url = executable
        while url.path != "/" {
            if url.pathExtension == "app" { bundleURL = url }
            url.deleteLastPathComponent()
        }
        if let bundleURL, let identifier = Bundle(url: bundleURL)?.bundleIdentifier {
            // 岛民自己的可执行文件带参数运行就是命令行
            if identifier == ActivityClient.builtin.id { return .cli }
            var name = FileManager.default.displayName(atPath: bundleURL.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            return ActivityClient(id: identifier, name: name, bundlePath: bundleURL.path)
        }
        let name = executable.lastPathComponent
        return ActivityClient(id: name, name: name)
    }

    private func close(_ connection: Connection, notify: Bool) {
        guard !connection.isClosed else { return }
        connection.isClosed = true
        // 挂起的源要先恢复才能取消
        if connection.isThrottled { connection.readSource?.resume() }
        connection.readSource?.cancel()
        connection.readSource = nil
        connection.writeSource?.cancel()
        connection.writeSource = nil
        connections[connection.id] = nil
        if notify {
            enqueue(APIRequest(connection: connection.id, client: connection.client, command: .disconnected, seqs: []))
        }
    }

    // MARK: - 读

    private func readAvailable(_ connection: Connection) {
        guard !connection.isClosed else { return }
        let fd = connection.fd
        let count = scratch.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count > 0 {
            scratch.withUnsafeBufferPointer { connection.buffer.append($0.baseAddress!, count: count) }
            processBuffered(connection)
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            close(connection, notify: true)
        }
    }

    /// 把缓冲里完整的行处理掉；这个时间窗的额度用完就停，先不读这条连接
    private func processBuffered(_ connection: Connection) {
        // 处理过的行最后一起从缓冲里去掉：一行一挪的话，一大块里有几百行就要挪几百次
        var consumed = 0
        defer {
            if consumed > 0 { connection.buffer.removeSubrange(0..<min(consumed, connection.buffer.count)) }
        }
        while !connection.isClosed {
            let now = DispatchTime.now()
            if now >= connection.windowStart + Self.window {
                connection.windowStart = now
                connection.handledInWindow = 0
            }
            if now >= totalWindowStart + Self.window {
                totalWindowStart = now
                totalHandledInWindow = 0
            }
            guard connection.handledInWindow < Self.budgetPerWindow else {
                throttle(connection, until: connection.windowStart + Self.window)
                return
            }
            guard totalHandledInWindow < Self.totalBudgetPerWindow else {
                throttle(connection, until: totalWindowStart + Self.window)
                return
            }
            guard let newline = connection.buffer[consumed...].firstIndex(of: 0x0A) else {
                if connection.buffer.count - consumed > Self.maxLineLength {
                    reply(to: connection, ["type": "error", "message": "line too long (limit \(Self.maxLineLength) bytes)"])
                    close(connection, notify: true)
                }
                return
            }
            let line = connection.buffer.subdata(in: consumed..<newline)
            consumed = newline + 1
            guard !line.isEmpty else { continue }
            connection.handledInWindow += 1
            totalHandledInWindow += 1
            handle(line, from: connection)
        }
    }

    private func throttle(_ connection: Connection, until deadline: DispatchTime) {
        guard !connection.isThrottled else { return }
        connection.isThrottled = true
        connection.readSource?.suspend()
        queue.asyncAfter(deadline: deadline) { [weak self, weak connection] in
            guard let self, let connection, connection.isThrottled, !connection.isClosed else { return }
            connection.isThrottled = false
            connection.readSource?.resume()
            self.processBuffered(connection)
        }
    }

    private func handle(_ line: Data, from connection: Connection) {
        guard line.count <= Self.maxLineLength,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        else {
            return reply(to: connection, ["type": "error", "message": "not a JSON object"])
        }
        var seqs: [APISeq] = []
        if let seq = json["seq"] as? Int {
            seqs = [.int(seq)]
        } else if let seq = json["seq"] as? String {
            seqs = [.string(String(seq.prefix(64)))]
        }

        let command = Self.parse(json, connection: connection)
        let request = APIRequest(connection: connection.id, client: connection.client, command: command, seqs: seqs)

        // 同一个活动连着来的更新并成一条：主线程只看到最后的样子
        if case .update(let id, let patch) = command {
            let slot = UpdateSlot(connection: connection.id, id: id)
            if let position = pendingUpdates[slot], case .update(_, var merged) = pending[position].command {
                merged.merge(patch)
                pending[position].command = .update(id: id, patch: merged)
                pending[position].seqs += seqs
                return
            }
            pendingUpdates[slot] = pending.count
        } else if let id = command.activityID {
            // 中间插了 show / end：后面的更新不能越过它
            pendingUpdates[UpdateSlot(connection: connection.id, id: id)] = nil
        }
        enqueue(request)
    }

    private static func parse(_ json: [String: Any], connection: Connection) -> APICommand {
        guard let type = json["type"] as? String else { return .invalid("missing \"type\"") }
        let id = (json["id"] as? String) ?? (json["id"] as? Int).map(String.init)
        switch type {
        case "hello":
            // 活动归在谁名下、叫什么名字，对方可以自己报；不报就用按进程认出来的
            var client = connection.client
            let app = (json["app"] as? String).map { String($0.prefix(128)) }.flatMap { $0.isEmpty ? nil : $0 }
            let name = (json["name"] as? String).map { String($0.prefix(64)) }.flatMap { $0.isEmpty ? nil : $0 }
            if app != nil || name != nil {
                // 岛民自己的名字不让占
                let identifier = app == ActivityClient.builtin.id ? client.id : (app ?? client.id)
                client = ActivityClient(id: identifier, name: name ?? (app == nil ? client.name : identifier),
                                        bundlePath: client.bundlePath)
                connection.client = client
            }
            return .hello
        case "show":
            guard let id else { return .invalid("show needs an \"id\"") }
            return .show(id: id, patch: ActivityPatch(json: json))
        case "update":
            guard let id else { return .invalid("update needs an \"id\"") }
            return .update(id: id, patch: ActivityPatch(json: json))
        case "end":
            guard let id else { return .invalid("end needs an \"id\"") }
            // 除了 id / after 还带了别的字段：结束前最后的样子
            let hasFinalState = json.keys.contains { !["type", "id", "seq", "after"].contains($0) }
            return .end(id: id, after: json["after"] as? Double, patch: hasFinalState ? ActivityPatch(json: json) : nil)
        case "notify":
            return .notify(patch: ActivityPatch(json: json))
        case "effect":
            guard let name = json["name"] as? String, let effect = IslandEffect(rawValue: name), !effect.isAmbient else {
                return .invalid("effect needs \"name\": pulse, shake or confetti")
            }
            return .effect(effect)
        case "list":
            return .list
        case "subscribe":
            return .subscribe
        case "ping":
            return .ping
        default:
            return .invalid("unknown type \"\(type.prefix(32))\"")
        }
    }

    // MARK: - 交给主线程

    private func enqueue(_ request: APIRequest) {
        pending.append(request)
        guard !flushScheduled else { return }
        flushScheduled = true
        // 第一条立刻送（延迟低）；紧跟着来的攒到下一拍
        let now = DispatchTime.now().uptimeNanoseconds
        let earliest = lastFlush + Self.flushInterval
        if now >= earliest {
            flush()
        } else {
            queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: earliest)) { [weak self] in self?.flush() }
        }
    }

    private func flush() {
        flushScheduled = false
        lastFlush = DispatchTime.now().uptimeNanoseconds
        guard !pending.isEmpty, let handler else { return }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        pendingUpdates.removeAll(keepingCapacity: true)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(batch) }
        }
    }

    // MARK: - 写

    /// 给某条连接发一条消息。哪个线程调都行
    func send(_ message: [String: Any], to connection: Int) {
        guard let json = try? JSONSerialization.data(withJSONObject: message) else { return }
        let line = json + [0x0A]
        queue.async {
            guard let connection = self.connections[connection] else { return }
            self.write(line, to: connection)
        }
    }

    private func reply(to connection: Connection, _ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        write(data, to: connection)
    }

    private func write(_ data: Data, to connection: Connection) {
        guard !connection.isClosed else { return }
        connection.outbox.append(data)
        // 对方一直不读，攒太多了：断开
        guard connection.outbox.count <= Self.maxOutbox else { return close(connection, notify: true) }
        drainOutbox(connection)
    }

    private func drainOutbox(_ connection: Connection) {
        while !connection.outbox.isEmpty {
            let written = connection.outbox.withUnsafeBytes { Darwin.write(connection.fd, $0.baseAddress, $0.count) }
            if written > 0 {
                connection.outbox.removeSubrange(connection.outbox.startIndex..<connection.outbox.startIndex + written)
            } else if written < 0, errno == EINTR {
                continue
            } else if written < 0, errno == EAGAIN {
                // 对方的缓冲满了：等能写了再接着发
                if connection.writeSource == nil {
                    let source = DispatchSource.makeWriteSource(fileDescriptor: connection.fd, queue: queue)
                    source.setEventHandler { [weak self, weak connection] in
                        guard let self, let connection else { return }
                        self.drainOutbox(connection)
                    }
                    source.setCancelHandler { connection.sourceCancelled() }
                    connection.liveSources += 1
                    source.resume()
                    connection.writeSource = source
                }
                return
            } else {
                return close(connection, notify: true)
            }
        }
        connection.writeSource?.cancel()
        connection.writeSource = nil
    }
}

private extension APICommand {
    var activityID: String? {
        switch self {
        case .show(let id, _), .update(let id, _), .end(let id, _, _): id
        default: nil
        }
    }
}
