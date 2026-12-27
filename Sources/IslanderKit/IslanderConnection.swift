import Foundation

/// 岛民（Islander）对外接口的约定。
///
/// 岛民在一个 Unix 域套接字上收发 JSON：每行一条消息，UTF-8，以 `\n` 结尾。
/// 任何语言都能接：连上套接字、写一行 JSON 就行。这个库只是替 Swift 把这件事包好。
public enum Islander {
    public static let protocolVersion = 1

    /// 岛民的套接字。环境变量 `ISLANDER_SOCKET` 可以改掉它（测试用）
    public static var socketPath: String {
        if let custom = ProcessInfo.processInfo.environment["ISLANDER_SOCKET"], !custom.isEmpty {
            return custom
        }
        return realHomeDirectory + "/Library/Application Support/Islander/islander.sock"
    }

    /// 真正的家目录。沙盒里的 App 问 `NSHomeDirectory()` 拿到的是自己的容器
    static var realHomeDirectory: String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return String(cString: directory)
        }
        return NSHomeDirectory()
    }
}

public struct IslanderError: Error, CustomStringConvertible, Sendable {
    public enum Code: Sendable {
        /// 连不上：岛民没在运行，或者关掉了对外接口
        case notRunning
        /// 连接断了
        case closed
        /// 等回复超时
        case timeout
        /// 岛民拒绝了这条消息（`message` 里是原因）
        case rejected
        case invalid
    }

    public let code: Code
    public let message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { message }
}

/// 一条到岛民的连接：同步收发。给命令行、脚本，以及 `IslanderClient` 内部用。
/// 不是线程安全的，一条连接只在一个线程（或一个串行队列）上用。
public final class IslanderConnection {
    public let fileDescriptor: Int32
    private var buffer = Data()
    private var nextSeq = 1
    private var isClosed = false
    /// `request` 等回复时顺带收到的其他消息（事件），按到达顺序
    public private(set) var backlog: [[String: Any]] = []

    /// 一行消息最长多少字节，和岛民那边的上限一致
    public static let maxLineLength = 256 * 1024

    public init(path: String = Islander.socketPath) throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IslanderError(.notRunning, "socket() 失败：\(String(cString: strerror(errno)))") }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            Darwin.close(fd)
            throw IslanderError(.invalid, "套接字路径太长：\(path)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            throw IslanderError(.notRunning, "连不上岛民（它在运行吗？设置里开着「允许其他 App 接入」吗？）")
        }
        fileDescriptor = fd
    }

    deinit {
        if !isClosed { Darwin.close(fileDescriptor) }
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        Darwin.close(fileDescriptor)
    }

    // MARK: - 发

    public func send(_ message: [String: Any]) throws {
        guard !isClosed else { throw IslanderError(.closed, "连接已经关了") }
        guard JSONSerialization.isValidJSONObject(message),
              var data = try? JSONSerialization.data(withJSONObject: message)
        else { throw IslanderError(.invalid, "这条消息编不成 JSON") }
        guard data.count < Self.maxLineLength else {
            throw IslanderError(.invalid, "消息太大（\(data.count) 字节，上限 \(Self.maxLineLength)）")
        }
        data.append(0x0A)
        try write(data)
    }

    private func write(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fileDescriptor, raw.baseAddress! + offset, raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else if written < 0, errno == EAGAIN {
                    // 岛民在限流（发得太快）：等它腾出地方
                    var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&descriptor, 1, 1000)
                } else {
                    throw IslanderError(.closed, "写不进去：\(String(cString: strerror(errno)))")
                }
            }
        }
    }

    // MARK: - 收

    /// 读下一条消息。
    /// - Parameter timeout: 最多等多久（秒）。nil 一直等；0 只取已经到了的
    /// - Returns: 超时返回 nil
    public func receive(timeout: TimeInterval? = nil) throws -> [String: Any]? {
        if !backlog.isEmpty { return backlog.removeFirst() }
        return try read(timeout: timeout)
    }

    private func read(timeout: TimeInterval?) throws -> [String: Any]? {
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while true {
            if let message = try nextBufferedMessage() { return message }
            guard !isClosed else { throw IslanderError(.closed, "连接已经关了") }

            let wait: Int32
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0, timeout != 0 { return nil }
                wait = Int32(max(remaining, 0) * 1000)
            } else {
                wait = -1
            }
            var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, wait)
            if ready < 0, errno == EINTR { continue }
            if ready == 0 { return nil }

            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(fileDescriptor, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                throw IslanderError(.closed, "岛民断开了连接")
            } else if errno != EINTR, errno != EAGAIN {
                throw IslanderError(.closed, "读不出来：\(String(cString: strerror(errno)))")
            }
        }
    }

    private func nextBufferedMessage() throws -> [String: Any]? {
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty else { continue }
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                return object
            }
        }
        return nil
    }

    // MARK: - 一问一答

    /// 发一条消息并等它的回复。岛民对带 `seq` 的消息一定会回一条 `re` 相同的 `ok` 或 `error`
    /// - Throws: 被拒绝（`.rejected`）、超时、断开
    @discardableResult
    public func request(_ message: [String: Any], timeout: TimeInterval = 3) throws -> [String: Any] {
        let seq = nextSeq
        nextSeq += 1
        var message = message
        message["seq"] = seq
        try send(message)

        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, let reply = try read(timeout: remaining) else {
                throw IslanderError(.timeout, "岛民没有回复")
            }
            guard (reply["re"] as? Int) == seq else {
                backlog.append(reply)
                continue
            }
            if reply["type"] as? String == "error" {
                throw IslanderError(.rejected, reply["message"] as? String ?? "被拒绝了")
            }
            return reply
        }
    }
}
