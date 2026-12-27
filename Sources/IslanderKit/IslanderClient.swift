import Foundation

/// 岛上的一个活动的内容。全部字段可选：`show` 时没给的用默认值，`update` 时没给的保持不变。
public struct IslanderActivity: Sendable, Equatable {
    /// 收起时刘海两侧各能放一样东西
    public enum Slot: String, Sendable {
        /// 岛民自己挑：左边图标；右边按有什么放什么（转圈 / 进度环 / 计时 / 状态文字）
        case auto
        case icon
        /// 进度环（用 `progress`）
        case progress
        case spinner
        /// 跳动的音量条
        case bars
        /// 呼吸的小圆点
        case dot
        case timer
        /// `status` 的文字
        case status
        case none
    }

    public enum Effect: String, Sendable {
        // 持续的（跟着活动，播一阵后自己安静下来）
        case glow, border, rainbow, shimmer
        // 一次性的
        case pulse, shake, confetti
    }

    public enum Timer: Sendable, Equatable {
        /// 倒计时到这个时刻。到点时岛民会把活动弹出来提醒一下
        case countdown(to: Date)
        /// 从这个时刻起正着数
        case stopwatch(from: Date)
    }

    public struct Action: Sendable, Equatable {
        public enum Style: String, Sendable { case normal, prominent, destructive }

        public var id: String
        public var title: String
        public var symbol: String?
        /// 点按钮时岛民替你打开的 URL（比如你的 App 的 URL scheme）。连接还在的话同时会收到 `action` 事件
        public var url: String?
        public var style: Style

        public init(id: String, title: String, symbol: String? = nil, url: String? = nil, style: Style = .normal) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.url = url
            self.style = style
        }
    }

    public var title: String?
    public var subtitle: String?
    /// 很短的状态文字（"12 MB/s""3 条"）
    public var status: String?

    /// 图标四选一：SF Symbol 名字、图片（文件路径或 `data:` URL）、某个 App 的图标（bundle id）、一个 emoji。
    /// 都不给时用你的 App 的图标
    public var symbol: String?
    public var image: String?
    public var appIcon: String?
    public var emoji: String?

    /// 主题色："#FF9F0A"，或者 red / orange / yellow / green / mint / teal / cyan / blue / indigo / purple / pink / white / gray
    public var tint: String?
    /// 0...1
    public var progress: Double?
    /// 不知道进度：转圈
    public var indeterminate: Bool?
    public var timer: Timer?

    public var leading: Slot?
    public var trailing: Slot?
    public var effect: Effect?
    /// 展开时卡片上的按钮，最多 3 个
    public var actions: [Action]?
    /// 点卡片时打开的 URL
    public var url: String?
    /// 同时有好几个活动时谁排前面：-1 / 0 / 1
    public var priority: Int?

    /// 多少秒后自己结束
    public var duration: TimeInterval?
    /// 让岛自己展开一下把这个活动亮出来（像通知）
    public var banner: Bool?
    /// 连接断开后活动还留着。留着的活动超过 `ttl` 秒没更新就过期
    public var detached: Bool?
    public var ttl: TimeInterval?

    public init(title: String? = nil, subtitle: String? = nil, status: String? = nil,
                symbol: String? = nil, image: String? = nil, appIcon: String? = nil, emoji: String? = nil,
                tint: String? = nil, progress: Double? = nil, indeterminate: Bool? = nil, timer: Timer? = nil,
                leading: Slot? = nil, trailing: Slot? = nil, effect: Effect? = nil,
                actions: [Action]? = nil, url: String? = nil, priority: Int? = nil,
                duration: TimeInterval? = nil, banner: Bool? = nil, detached: Bool? = nil, ttl: TimeInterval? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.symbol = symbol
        self.image = image
        self.appIcon = appIcon
        self.emoji = emoji
        self.tint = tint
        self.progress = progress
        self.indeterminate = indeterminate
        self.timer = timer
        self.leading = leading
        self.trailing = trailing
        self.effect = effect
        self.actions = actions
        self.url = url
        self.priority = priority
        self.duration = duration
        self.banner = banner
        self.detached = detached
        self.ttl = ttl
    }

    /// 协议里的字段（见 docs/API.md）
    public var fields: [String: Any] {
        var json: [String: Any] = [:]
        json["title"] = title
        json["subtitle"] = subtitle
        json["status"] = status
        json["symbol"] = symbol
        json["image"] = image
        json["appIcon"] = appIcon
        json["emoji"] = emoji
        json["tint"] = tint
        json["progress"] = progress
        json["indeterminate"] = indeterminate
        switch timer {
        case .countdown(let date): json["timer"] = ["end": date.timeIntervalSince1970]
        case .stopwatch(let date): json["timer"] = ["start": date.timeIntervalSince1970]
        case nil: break
        }
        json["leading"] = leading?.rawValue
        json["trailing"] = trailing?.rawValue
        json["effect"] = effect?.rawValue
        json["actions"] = actions?.map { action -> [String: Any] in
            var item: [String: Any] = ["id": action.id, "title": action.title, "style": action.style.rawValue]
            item["symbol"] = action.symbol
            item["url"] = action.url
            return item
        }
        json["url"] = url
        json["priority"] = priority
        json["duration"] = duration
        json["banner"] = banner
        json["detached"] = detached
        json["ttl"] = ttl
        return json
    }

    /// 把 `changes` 里给了的字段盖到自己身上（重连后重放用）
    mutating func merge(_ changes: IslanderActivity) {
        title = changes.title ?? title
        subtitle = changes.subtitle ?? subtitle
        status = changes.status ?? status
        if changes.symbol != nil || changes.image != nil || changes.appIcon != nil || changes.emoji != nil {
            symbol = changes.symbol
            image = changes.image
            appIcon = changes.appIcon
            emoji = changes.emoji
        }
        tint = changes.tint ?? tint
        progress = changes.progress ?? progress
        indeterminate = changes.indeterminate ?? indeterminate
        timer = changes.timer ?? timer
        leading = changes.leading ?? leading
        trailing = changes.trailing ?? trailing
        effect = changes.effect ?? effect
        actions = changes.actions ?? actions
        url = changes.url ?? url
        priority = changes.priority ?? priority
        duration = changes.duration ?? duration
        detached = changes.detached ?? detached
        ttl = changes.ttl ?? ttl
    }
}

/// 岛民发回来的消息
public struct IslanderEvent: Sendable {
    public enum Kind: String, Sendable {
        /// 用户点了卡片上的按钮（`action` 是按钮的 id）
        case action
        /// 用户点了卡片
        case tap
        /// 活动没了，不是你结束的：`reason` 是 user（用户关的）/ expired（到时间）/ stale（太久没更新）/ muted（用户不让你显示了）
        case dismissed
        /// 倒计时到点
        case timer
        /// 岛民拒绝了一条消息
        case error
        case other
    }

    public let kind: Kind
    /// 活动的 id
    public let id: String?
    public let action: String?
    public let reason: String?
    public let message: String?
}

/// 往岛民的灵动岛上放东西。
///
/// ```swift
/// let island = IslanderClient(name: "我的 App")
/// island.show(id: "export", .init(title: "正在导出", subtitle: "影片.mov", symbol: "square.and.arrow.up", progress: 0))
/// island.update(id: "export", .init(progress: 0.42))
/// island.end(id: "export")
/// island.notify(.init(title: "导出完成", symbol: "checkmark.circle.fill", tint: "green", effect: .confetti))
/// ```
///
/// 所有方法立即返回，不会卡住调用的线程，哪个线程调都行。岛民没在运行时什么也不会发生：
/// 活动记在这边，岛民出现后自动补上。连接断开（你的 App 退出、崩溃）时，没设 `detached` 的活动自动从岛上消失。
///
/// 更新可以随便发：岛民那边会合并，界面每秒最多刷新 30 次，多发的不会拖慢它。
public final class IslanderClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kadaliao.islander.kit")
    private let app: String?
    private let name: String?
    private let path: String

    // 以下只在 queue 上碰
    private var connection: IslanderConnection?
    private var readSource: DispatchSourceRead?
    private var live: [String: IslanderActivity] = [:]
    private var handler: (@Sendable (IslanderEvent) -> Void)?
    private var retryScheduled = false
    private var retryDelay: TimeInterval = 2

    /// - Parameters:
    ///   - app: 活动归在谁名下，一般是你的 bundle id。不给的话岛民按连过来的进程认
    ///   - name: 显示在岛民设置里的名字
    public init(app: String? = nil, name: String? = nil, socketPath: String? = nil) {
        self.app = app
        self.name = name
        self.path = socketPath ?? Islander.socketPath
    }

    deinit {
        readSource?.cancel()
    }

    /// 收岛民发回来的事件（用户点了按钮、关掉了活动……）。在这个库自己的后台队列上调用
    public func onEvent(_ handler: @escaping @Sendable (IslanderEvent) -> Void) {
        queue.async { self.handler = handler }
    }

    /// 显示一个活动；同一个 id 再 show 一次是整个替换
    public func show(id: String, _ activity: IslanderActivity) {
        queue.async {
            // 一会儿就自己消失的，重连后不用补
            self.live[id] = activity.duration == nil ? activity : nil
            self.post("show", id: id, activity.fields)
        }
    }

    /// 只改给了的字段
    public func update(id: String, _ changes: IslanderActivity) {
        queue.async {
            self.live[id]?.merge(changes)
            self.post("update", id: id, changes.fields)
        }
    }

    /// 结束活动。`after` 秒后才从岛上拿掉（让用户看一眼最后的状态）
    public func end(id: String, after: TimeInterval = 0) {
        queue.async {
            self.live[id] = nil
            self.post("end", id: id, after > 0 ? ["after": after] : [:])
        }
    }

    /// 弹一条临时通知：岛自己展开亮出来，过几秒消失
    public func notify(_ activity: IslanderActivity) {
        queue.async { self.post("notify", id: nil, activity.fields) }
    }

    /// 只放一次特效（pulse / shake / confetti）
    public func effect(_ effect: IslanderActivity.Effect) {
        queue.async { self.post("effect", id: nil, ["name": effect.rawValue]) }
    }

    /// 断开连接。没设 `detached` 的活动随之消失
    public func disconnect() {
        queue.async {
            self.live.removeAll()
            self.drop()
        }
    }

    // MARK: - 连接

    private func post(_ type: String, id: String?, _ fields: [String: Any]) {
        var message = fields
        message["type"] = type
        message["id"] = id
        // 正要 show 的这个不用补发，马上就发
        guard let connection = connect(skipping: type == "show" ? id : nil) else { return scheduleRetry() }
        do {
            try connection.send(message)
        } catch {
            drop()
            scheduleRetry()
        }
    }

    /// 现成的连接，或者新连一条。新连上的（岛民刚启动，或者重启过）先把还挂着的活动补上：
    /// 不管是谁触发的重连（定时重试，或者正好有一条更新要发），岛上都先有这些活动，后面的更新才对得上
    private func connect(skipping skipped: String? = nil) -> IslanderConnection? {
        if let connection { return connection }
        guard let connection = try? IslanderConnection(path: path) else { return nil }
        var hello: [String: Any] = ["type": "hello", "version": Islander.protocolVersion]
        hello["app"] = app
        hello["name"] = name
        do {
            try connection.send(hello)
            for (id, activity) in live where id != skipped {
                var message = activity.fields
                message["type"] = "show"
                message["id"] = id
                // 补发的不用再弹一次
                message["banner"] = nil
                try connection.send(message)
            }
        } catch {
            connection.close()
            return nil
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: connection.fileDescriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        // 描述符要等读事件源真的取消完了才能关，不然它可能还挂在一个已经被别人复用的描述符上
        source.setCancelHandler { connection.close() }
        source.resume()
        self.connection = connection
        readSource = source
        retryDelay = 2
        return connection
    }

    private func drop() {
        // 连接由事件源的取消回调来关
        readSource?.cancel()
        readSource = nil
        connection = nil
    }

    /// 岛民不在（或者重启了）：还有活动挂着的话，过一会儿再连
    private func scheduleRetry() {
        guard !retryScheduled, !live.isEmpty else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            self.retryDelay = min(self.retryDelay * 2, 30)
            guard self.connection == nil, !self.live.isEmpty else { return }
            if self.connect() == nil { self.scheduleRetry() }
        }
    }

    private func drain() {
        guard let connection else { return }
        do {
            while let message = try connection.receive(timeout: 0) {
                deliver(message)
            }
        } catch {
            drop()
            scheduleRetry()
        }
    }

    private func deliver(_ message: [String: Any]) {
        guard let type = message["type"] as? String, let kind = IslanderEvent.Kind(rawValue: type) else { return }
        if kind == .dismissed, let id = message["id"] as? String {
            live[id] = nil
        }
        handler?(IslanderEvent(kind: kind,
                               id: message["id"] as? String,
                               action: message["action"] as? String,
                               reason: message["reason"] as? String,
                               message: message["message"] as? String))
    }
}
