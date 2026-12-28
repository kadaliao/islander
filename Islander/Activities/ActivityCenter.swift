import AppKit
import Observation
import SwiftUI
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "activities")

/// 排版要用的尺寸。只在内容的"结构"变了的时候才变（多了按钮、槽位换了东西）：
/// 进度、文字这些勤变的字段不影响它，岛的外形和窗口就不用跟着重算
struct ActivityMetrics: Equatable {
    /// 收起时两个槽位里内容的宽度
    var leading: CGFloat
    var trailing: CGFloat
    /// 展开时卡片的高度
    var cardHeight: CGFloat

    static let cardWidth: CGFloat = 340
    static let cardHeader: CGFloat = 36
    static let cardPadding: CGFloat = 10
    static let cardSpacing: CGFloat = 8
    static let barHeight: CGFloat = 4
    static let actionHeight: CGFloat = 24
    static let compactFontSize: CGFloat = 12
    static let maxSlotText: CGFloat = 84

    init(_ content: ActivityContent, now: Date = Date()) {
        leading = Self.width(of: content.leadingElement, now: now)
        trailing = Self.width(of: content.trailingElement, now: now)
        var height = Self.cardHeader + 2 * Self.cardPadding
        if content.showsBar { height += Self.barHeight + Self.cardSpacing }
        if !content.actions.isEmpty { height += Self.actionHeight + Self.cardSpacing }
        cardHeight = height
    }

    private static func width(of element: SlotElement, now: Date) -> CGFloat {
        switch element {
        case .icon: 18
        case .ring: 15
        case .spinner: 14
        case .bars: 16
        case .dot: 8
        case .timer(let timer): textWidth(timer.widestText(now: now))
        case .text(let text): min(textWidth(text), maxSlotText)
        case .none: 0
        }
    }

    private static func textWidth(_ text: String) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: compactFontSize, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1
    }
}

extension ActivityTimer {
    /// 这个计时器接下来会显示的最宽的样子，按它留位置
    func widestText(now: Date) -> String {
        switch mode {
        case .countdown:
            let remaining = date.timeIntervalSince(now)
            return remaining >= 3600 ? "0:00:00" : remaining >= 600 ? "00:00" : "0:00"
        case .stopwatch:
            // 快到一小时的先把位置留出来
            return now.timeIntervalSince(date) >= 3000 ? "0:00:00" : "00:00"
        }
    }
}

/// 活动给整座岛带来的持续特效
struct AmbientEffect: Equatable {
    var effect: IslandEffect
    /// 变了就重新播放
    var stamp: Int
    var tint: IslandTint?

    init?(_ content: ActivityContent) {
        guard let effect = content.effect else { return nil }
        self.effect = effect
        stamp = content.effectStamp
        tint = content.tint
    }
}

/// 收起的岛上两只耳朵里画的东西
struct CompactContent: Equatable {
    var leading: SlotElement
    var trailing: SlotElement
    var icon: ActivityIcon?
    var tint: IslandTint?

    init(_ content: ActivityContent) {
        leading = content.leadingElement
        trailing = content.trailingElement
        icon = content.icon
        tint = content.tint
    }
}

/// 岛上的一个活动。同一份内容拆成几份存，界面各自只跟自己用到的那份：
/// - content：全部内容，只有展开的卡片和横幅读
/// - compact：收起时耳朵里画的东西
/// - progress：进度的数值，进度环、进度条的图层自己读，不经过 SwiftUI
/// - metrics、ambient：排版尺寸、整座岛的特效，岛的外形和窗口读
///
/// 最勤的更新是进度：它只动 progress，收起的岛上除了那个环，谁都不会被叫醒
@MainActor
@Observable
final class LiveActivity: Identifiable {
    nonisolated let key: ActivityKey
    let client: ActivityClient
    private(set) var content: ActivityContent
    private(set) var compact: CompactContent
    private(set) var progress: Double
    private(set) var metrics: ActivityMetrics
    private(set) var ambient: AmbientEffect?

    /// 事件发给哪条连接。内置活动、连接已断的留着的活动没有
    @ObservationIgnored var connection: Int?
    /// 连接断了也留着
    @ObservationIgnored var detached = false
    @ObservationIgnored var ttl = ActivityCenter.defaultTTL
    /// 到这个时刻自己结束
    @ObservationIgnored var expiresAt: Date?
    /// 留着的活动超过这个时刻还没更新就算过期
    @ObservationIgnored var staleAt: Date?
    /// 是对方自己说要结束的（延迟拿掉）：到时不用再通知它
    @ObservationIgnored var endedByClient = false
    /// 排序用：上一次被推到前面的时刻
    @ObservationIgnored var promotedAt = Date()
    @ObservationIgnored var timerAlerted = false

    nonisolated var id: ActivityKey { key }

    init(key: ActivityKey, client: ActivityClient, content: ActivityContent) {
        self.key = key
        self.client = client
        self.content = content
        compact = CompactContent(content)
        progress = content.progress ?? 0
        metrics = ActivityMetrics(content)
        ambient = AmbientEffect(content)
    }

    func apply(_ new: ActivityContent) {
        guard new != content else { return }
        if new.timer != content.timer { timerAlerted = false }
        content = new
        let compact = CompactContent(new)
        if compact != self.compact { self.compact = compact }
        let progress = new.progress ?? 0
        if progress != self.progress { self.progress = progress }
        let measured = ActivityMetrics(new)
        if measured != metrics { metrics = measured }
        let effect = AmbientEffect(new)
        if effect != ambient { ambient = effect }
    }
}

enum ActivityEvent: Sendable {
    case action(id: String, action: String)
    case tap(id: String)
    case dismissed(id: String, reason: String)
    case timer(id: String)

    var json: [String: Any] {
        switch self {
        case .action(let id, let action): ["type": "action", "id": id, "action": action]
        case .tap(let id): ["type": "tap", "id": id]
        case .dismissed(let id, let reason): ["type": "dismissed", "id": id, "reason": reason]
        case .timer(let id): ["type": "timer", "id": id]
        }
    }
}

struct ActivityError: Error {
    let message: String
}

/// 岛上所有的活动：谁排在前面、哪个正弹出来、什么时候过期。只在主线程上用。
///
/// 这里不轮询：所有"到时间"的事（过期、横幅收回、倒计时到点）合成一个最近的时刻，只睡到那时。
/// 没有活动时什么都不跑。
@MainActor
@Observable
final class ActivityCenter {
    static let shared = ActivityCenter()

    static let maxPerClient = 8
    static let maxTotal = 24
    /// 展开时最多排几张卡片
    static let maxCards = 4
    nonisolated static let defaultBanner: TimeInterval = 3.5
    nonisolated static let defaultNotify: TimeInterval = 4
    nonisolated static let defaultTTL: TimeInterval = 600
    nonisolated static let maxTTL: TimeInterval = 86400

    /// 显示顺序，最前面的那个收起时占着刘海两侧
    private(set) var activities: [LiveActivity] = []
    /// 正自己弹出来的那个
    private(set) var bannerKey: ActivityKey?

    @ObservationIgnored private var index: [ActivityKey: LiveActivity] = [:]
    @ObservationIgnored private var bannerEnd: Date?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    /// deadline 这个闹钟定在什么时候
    @ObservationIgnored private var deadlineDate: Date?
    @ObservationIgnored private var notifyCount = 0
    /// 把事件送回对方（对外接口接上）
    @ObservationIgnored var sendEvent: ((ActivityEvent, Int) -> Void)?
    /// 订阅了自己名下所有活动的事件的连接（命令行的 listen：活动是别的进程放的，放完就走了）
    @ObservationIgnored private var subscribers: [String: Set<Int>] = [:]

    private init() {}

    var front: LiveActivity? { activities.first }

    var banner: LiveActivity? {
        guard let bannerKey else { return nil }
        return activities.first { $0.key == bannerKey }
    }

    private var tuning: AnimationTuning { TuningStore.shared.tuning }

    // MARK: - 显示 / 更新 / 结束

    /// 显示一个活动；同一个 id 已经在的话整个换掉
    @discardableResult
    func show(id: String, patch: ActivityPatch, client: ActivityClient, connection: Int? = nil) throws -> LiveActivity {
        guard AppSettings.shared.liveActivitiesEnabled else { throw ActivityError(message: "live activities are turned off") }
        guard !id.isEmpty, id.count <= 128 else { throw ActivityError(message: "id must be 1–128 characters") }

        let key = ActivityKey(client: client.id, id: id)
        var content = ActivityContent()
        patch.apply(to: &content)
        if content.title.isEmpty { content.title = client.name }

        let activity: LiveActivity
        if let existing = index[key] {
            activity = existing
            activity.apply(content)
        } else {
            guard activities.count < Self.maxTotal else { throw ActivityError(message: "too many activities on the island") }
            guard activities.lazy.filter({ $0.client.id == client.id }).count < Self.maxPerClient else {
                throw ActivityError(message: "too many activities (limit \(Self.maxPerClient) per app)")
            }
            activity = LiveActivity(key: key, client: client, content: content)
            index[key] = activity
            withAnimation(tuning.expandAnimation) {
                activities = sorted(activities + [activity])
            }
        }

        let now = Date()
        activity.connection = connection
        activity.endedByClient = false
        activity.detached = patch.detached ?? false
        activity.ttl = patch.ttl ?? Self.defaultTTL
        activity.staleAt = activity.detached ? now.addingTimeInterval(activity.ttl) : nil
        if case .set(let seconds) = patch.duration {
            activity.expiresAt = now.addingTimeInterval(seconds)
        } else {
            activity.expiresAt = nil
        }
        present(activity, patch: patch)
        reorder()
        reschedule()
        return activity
    }

    /// 只改补丁里提到的字段
    func update(id: String, patch: ActivityPatch, client: ActivityClient, connection: Int? = nil) throws {
        guard let activity = index[ActivityKey(client: client.id, id: id)] else {
            throw ActivityError(message: "no activity with id \"\(id)\"")
        }
        var content = activity.content
        patch.apply(to: &content)
        activity.apply(content)

        let now = Date()
        if let connection { activity.connection = connection }
        if let detached = patch.detached { activity.detached = detached }
        if let ttl = patch.ttl { activity.ttl = ttl }
        activity.staleAt = activity.detached ? now.addingTimeInterval(activity.ttl) : nil
        switch patch.duration {
        case .set(let seconds): activity.expiresAt = now.addingTimeInterval(seconds)
        case .clear: activity.expiresAt = nil
        case .keep: break
        }
        present(activity, patch: patch)
        reorder()
        reschedule()
    }

    /// 对方结束自己的活动。`after` 秒后才拿掉，其间可以带上最后的样子（"完成 ✓"）
    func end(id: String, client: ActivityClient, after: TimeInterval? = nil, patch: ActivityPatch? = nil) throws {
        let key = ActivityKey(client: client.id, id: id)
        guard let activity = index[key] else { throw ActivityError(message: "no activity with id \"\(id)\"") }
        if let patch {
            var content = activity.content
            patch.apply(to: &content)
            activity.apply(content)
            present(activity, patch: patch)
        }
        if let after, after > 0 {
            activity.expiresAt = Date().addingTimeInterval(min(after, 60))
            activity.endedByClient = true
        } else {
            remove(key, reason: nil)
        }
        reschedule()
    }

    /// 临时通知：岛自己展开亮出来，过几秒消失
    @discardableResult
    func notify(patch: ActivityPatch, client: ActivityClient, connection: Int? = nil) throws -> String {
        notifyCount += 1
        let id = "notify-\(notifyCount)"
        var patch = patch
        var seconds = Self.defaultNotify
        if case .set(let given) = patch.duration { seconds = min(given, 15) }
        patch.duration = .set(seconds)
        patch.banner = patch.banner ?? seconds
        // 发通知的进程多半发完就走（命令行）：通知自己到时间消失，不跟着连接
        patch.detached = true
        try show(id: id, patch: patch, client: client, connection: connection)
        return id
    }

    /// 内置活动用：自己放、自己收
    func remove(id: String, client: ActivityClient) {
        remove(ActivityKey(client: client.id, id: id), reason: nil)
        reschedule()
    }

    // MARK: - 用户在岛上点

    func dismiss(_ activity: LiveActivity) {
        remove(activity.key, reason: "user")
        reschedule()
    }

    func tap(_ activity: LiveActivity) {
        emit(.tap(id: activity.key.id), for: activity)
        if let url = activity.content.url {
            Self.open(url)
            ScreenManager.shared.collapseAll()
        }
    }

    func perform(_ action: ActivityAction, on activity: LiveActivity) {
        emit(.action(id: activity.key.id, action: action.id), for: activity)
        if let url = action.url {
            Self.open(url)
        }
    }

    /// 打开活动带来的链接。网址、别的 App 的链接照常打开；本机的文件不直接打开，只在访达里指给用户看：
    /// 标题是对方写的，"点一下卡片就运行了某个脚本或者 App"这种事不能发生。普通文件夹可以直接打开
    private static func open(_ url: URL) {
        guard url.isFileURL else {
            NSWorkspace.shared.open(url)
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            // 文件不在了（改了名、挪走了）：打开它原来待的文件夹
            let parent = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue,
               !NSWorkspace.shared.isFilePackage(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
            return
        }
        if isDirectory.boolValue, !NSWorkspace.shared.isFilePackage(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// 事件发给放这个活动的连接，以及订阅了这个 App 名下事件的连接；岛民自带的活动交给它们自己
    private func emit(_ event: ActivityEvent, for activity: LiveActivity) {
        if activity.client.id == ActivityClient.builtin.id { BuiltinActivities.handle(event) }
        var targets = subscribers[activity.client.id] ?? []
        if let connection = activity.connection { targets.insert(connection) }
        for target in targets { sendEvent?(event, target) }
    }

    func subscribe(_ connection: Int, to client: String) {
        subscribers[client, default: []].insert(connection)
    }

    // MARK: - 连接断开、被关掉

    /// 一条连接断了：它的活动跟着消失，说了要留着的除外
    func connectionClosed(_ connection: Int) {
        for client in Array(subscribers.keys) {
            subscribers[client]?.remove(connection)
            if subscribers[client]?.isEmpty == true { subscribers[client] = nil }
        }
        for activity in activities where activity.connection == connection {
            if activity.detached || activity.expiresAt != nil {
                activity.connection = nil
            } else {
                remove(activity.key, reason: nil)
            }
        }
        reschedule()
    }

    /// 用户在设置里不让这个 App 显示了
    func removeAll(client id: String) {
        for activity in activities where activity.client.id == id {
            remove(activity.key, reason: "muted")
        }
        reschedule()
    }

    /// 实时活动整个关掉了
    func removeAll() {
        for activity in activities {
            remove(activity.key, reason: "muted")
        }
        reschedule()
    }

    func activities(of client: String) -> [LiveActivity] {
        activities.filter { $0.client.id == client }
    }

    // MARK: - 特效

    /// 放一次性的特效（pulse / shake / confetti）
    func play(_ effect: IslandEffect, tint: IslandTint? = nil) {
        guard !effect.isAmbient, AppSettings.shared.effectsAllowed else { return }
        ScreenManager.shared.play(effect, tint: tint)
    }

    // MARK: - 内部

    private func present(_ activity: LiveActivity, patch: ActivityPatch) {
        if let seconds = patch.banner {
            activity.promotedAt = Date()
            bannerEnd = Date().addingTimeInterval(seconds)
            if bannerKey != activity.key {
                withAnimation(tuning.expandAnimation) { bannerKey = activity.key }
            }
        }
        if let effect = patch.oneShot {
            play(effect, tint: activity.content.tint)
        }
    }

    private func sorted(_ list: [LiveActivity]) -> [LiveActivity] {
        list.sorted { a, b in
            if a.content.priority != b.content.priority { return a.content.priority > b.content.priority }
            return a.promotedAt > b.promotedAt
        }
    }

    /// 优先级变了、有活动被推到前面：顺序真的变了才动（动了界面要重排）
    private func reorder() {
        let ordered = sorted(activities)
        guard ordered.map(\.key) != activities.map(\.key) else { return }
        withAnimation(tuning.expandAnimation) { activities = ordered }
    }

    private func remove(_ key: ActivityKey, reason: String?) {
        guard let activity = index.removeValue(forKey: key) else { return }
        // 最后一个活动走了，岛缩回刘海：用收起的手感
        withAnimation(activities.count <= 1 ? tuning.collapseAnimation : tuning.expandAnimation) {
            activities.removeAll { $0.key == key }
            if bannerKey == key { bannerKey = nil }
        }
        if bannerKey == nil { bannerEnd = nil }
        if let reason {
            emit(.dismissed(id: key.id, reason: reason), for: activity)
        }
    }

    /// 睡到最近的一件"到时间"的事
    private func reschedule() {
        var next = bannerEnd
        func consider(_ date: Date?) {
            guard let date else { return }
            if next == nil || date < next! { next = date }
        }
        for activity in activities {
            consider(activity.expiresAt)
            consider(activity.staleAt)
            if let timer = activity.content.timer, timer.mode == .countdown, !activity.timerAlerted {
                consider(timer.date)
            }
        }
        guard let next else {
            deadline?.cancel()
            deadline = nil
            deadlineDate = nil
            return
        }
        // 已经有一个不晚于它的闹钟在等：不动。活动每更新一次，"多久没动静算过期"就往后推一次，
        // 每次都拆掉闹钟重设是白忙；让旧闹钟照常响，响的时候没事可做再重新定
        if deadline != nil, let deadlineDate, deadlineDate <= next { return }
        deadline?.cancel()
        deadlineDate = next
        let wait = max(next.timeIntervalSinceNow, 0) + 0.02
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.deadline = nil
            self.deadlineDate = nil
            self.processDeadlines()
        }
    }

    private func processDeadlines() {
        let now = Date()
        for activity in activities {
            if let expires = activity.expiresAt, expires <= now {
                remove(activity.key, reason: activity.endedByClient ? nil : "expired")
            } else if let stale = activity.staleAt, stale <= now {
                remove(activity.key, reason: "stale")
            } else if let timer = activity.content.timer, timer.mode == .countdown, !activity.timerAlerted, timer.date <= now {
                // 倒计时到点：弹出来提醒一下；没说什么时候结束的话，过一会儿自己收掉
                activity.timerAlerted = true
                // 到时会告诉对方（dismissed / expired）：对方那边记着的活动也该跟着清掉
                if activity.expiresAt == nil {
                    activity.expiresAt = now.addingTimeInterval(8)
                }
                var alert = ActivityPatch()
                alert.banner = 5
                alert.oneShot = .pulse
                present(activity, patch: alert)
                reorder()
                emit(.timer(id: activity.key.id), for: activity)
            }
        }
        if let end = bannerEnd, end <= now {
            bannerEnd = nil
            withAnimation(tuning.collapseAnimation) { bannerKey = nil }
        }
        reschedule()
    }
}
