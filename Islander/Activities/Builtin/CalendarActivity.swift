import AppKit
import EventKit
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "builtin")

/// 日程开始前提醒：开始前 10 分钟把它挂到岛上，带着倒计时；到点时岛弹出来；开始几分钟后自己收掉。
/// 日程里有会议链接的，卡片上多一个「加入」。
///
/// 要用户允许读取日历。不轮询：算出下一个该提醒的时刻，睡到那时；日历有改动时系统会通知，再重新算。
@MainActor
final class CalendarActivity {
    static let shared = CalendarActivity()
    static let prefix = "event-"

    /// 提前多久挂出来
    static let lead: TimeInterval = 10 * 60
    /// 开始以后再留多久
    private static let linger: TimeInterval = 5 * 60
    /// 同时最多挂几个
    private static let maxShown = 2

    /// 一个快要开始的日程
    struct Upcoming: Equatable {
        /// 这一次日程的标识（重复的日程每一次都不同）
        let key: String
        let title: String
        let start: Date
        var location: String?
        var join: URL?
        var tint: IslandTint?
    }

    private var store: EKEventStore?
    private var observer: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var nextPlan: Task<Void, Never>?
    private var shown: [String: Upcoming] = [:]
    /// 用户在岛上关掉的那些，不再挂出来
    private var dismissedKeys: Set<String> = []
    private var requesting = false
    #if DEBUG
    /// 调试用：不读日历，用这几个假的日程
    private var injected: [Upcoming]?
    #endif

    private init() {}

    // MARK: - 开关和授权

    func apply() {
        let enabled = AppSettings.shared.isActive(.calendar)
        guard enabled else { return stop() }
        guard store == nil, !requesting else { return }

        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            start()
        case .notDetermined:
            // 第一次打开这个开关：系统这时问用户
            requesting = true
            let asking = EKEventStore()
            asking.requestFullAccessToEvents { granted, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { CalendarActivity.shared.answered(granted) }
                }
            }
        default:
            AppSettings.shared.calendarAccessDenied = true
        }
    }

    /// 用户可能刚在系统设置里改了授权：再看一眼
    func recheck() {
        guard AppSettings.shared.calendarAccessDenied else { return }
        apply()
    }

    private func answered(_ granted: Bool) {
        requesting = false
        AppSettings.shared.calendarAccessDenied = !granted
        if granted, AppSettings.shared.isActive(.calendar) { start() }
    }

    private func start() {
        AppSettings.shared.calendarAccessDenied = false
        let store = EKEventStore()
        self.store = store
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { CalendarActivity.shared.planSoon() }
        }
        // 睡了一觉，原来定的时刻可能已经过了
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { CalendarActivity.shared.planSoon() }
        }
        plan()
    }

    private func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        observer = nil
        wakeObserver = nil
        nextPlan?.cancel()
        nextPlan = nil
        store = nil
        for key in shown.keys {
            ActivityCenter.shared.remove(id: Self.prefix + key, client: BuiltinActivities.client)
        }
        shown = [:]
        dismissedKeys = []
        AppSettings.shared.calendarAccessDenied = false
    }

    // MARK: - 排期

    /// 日历同步时改动的通知会连着来好几条：攒一下再算
    private func planSoon() {
        schedulePlan(after: 2)
    }

    private func schedulePlan(after seconds: TimeInterval) {
        nextPlan?.cancel()
        nextPlan = Task {
            try? await Task.sleep(for: .seconds(max(seconds, 0.05)))
            guard !Task.isCancelled else { return }
            self.plan()
        }
    }

    private func plan() {
        let now = Date()
        var events: [Upcoming] = []
        if let store {
            // 往后看一天；已经开始不到一分钟的也算
            let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-60), end: now.addingTimeInterval(86400), calendars: nil)
            events = store.events(matching: predicate).compactMap(Self.upcoming)
        }
        #if DEBUG
        if let injected { events = injected }
        #endif
        guard store != nil || !events.isEmpty || !shown.isEmpty else { return }
        present(events.sorted { $0.start < $1.start }, now: now)
    }

    private func present(_ events: [Upcoming], now: Date) {
        let client = BuiltinActivities.client
        let byKey = Dictionary(events.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        // 被删掉、挪走的日程：从岛上拿掉
        for (key, old) in shown where byKey[key] != old {
            ActivityCenter.shared.remove(id: Self.prefix + key, client: client)
            shown[key] = nil
        }
        dismissedKeys = dismissedKeys.filter { byKey[$0] != nil }

        for event in events where shown[event.key] == nil && !dismissedKeys.contains(event.key) {
            guard shown.count < Self.maxShown else { break }
            guard event.start.timeIntervalSince(now) <= Self.lead, now.timeIntervalSince(event.start) < 60 else { continue }
            var patch = ActivityPatch()
            patch.title = .set(event.title)
            patch.subtitle = .set(Self.subtitle(event, started: false))
            patch.icon = .set(.symbol("calendar"))
            patch.tint = .set(event.tint ?? IslandTint(red: 1, green: 0.27, blue: 0.23))
            patch.timer = .set(ActivityTimer(mode: .countdown, date: event.start))
            patch.leading = .set(.icon)
            patch.trailing = .set(.timer)
            patch.banner = 4
            patch.duration = .set(max(event.start.timeIntervalSince(now), 0) + Self.linger)
            if let join = event.join {
                var action = ActivityAction(id: "join", title: "加入")
                action.symbol = "video.fill"
                action.url = join
                action.style = .prominent
                patch.actions = .set([action])
            }
            guard (try? ActivityCenter.shared.show(id: Self.prefix + event.key, patch: patch, client: client)) != nil else { continue }
            shown[event.key] = event
        }

        // 下一次该看的时刻：最近一个还没到提醒时间的日程；没有的话半天后再看一眼（往后只看了一天）
        let next = events.lazy.map { $0.start.addingTimeInterval(-Self.lead) }.filter { $0 > now }.min()
        schedulePlan(after: min(next?.timeIntervalSince(now) ?? 43200, 43200))
    }

    // MARK: - 岛上的事

    /// 倒计时到点了：岛已经自己弹出来，这里把副标题换成"现在开始"
    func began(_ id: String) {
        let key = String(id.dropFirst(Self.prefix.count))
        guard let event = shown[key] else { return }
        var patch = ActivityPatch()
        patch.subtitle = .set(Self.subtitle(event, started: true))
        patch.timer = .clear
        patch.trailing = .set(CompactSlot.none)
        try? ActivityCenter.shared.update(id: id, patch: patch, client: BuiltinActivities.client)
    }

    /// 点卡片：打开「日历」
    func tapped(_ id: String) {
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: "/System/Applications/Calendar.app"), configuration: NSWorkspace.OpenConfiguration()
        )
        ScreenManager.shared.collapseAll()
    }

    func dismissed(_ id: String, reason: String) {
        let key = String(id.dropFirst(Self.prefix.count))
        guard shown.removeValue(forKey: key) != nil else { return }
        // 自己到时间收掉的也记着：这个日程还在"刚开始"的那一分钟里，别又挂出来
        dismissedKeys.insert(key)
    }

    #if DEBUG
    /// 调试用：不读日历，假装有一个 seconds 秒后开始的日程；title 为空时清掉假的
    func inject(title: String, startsIn seconds: TimeInterval, location: String?, join: URL?) {
        if title.isEmpty {
            injected = nil
        } else {
            let start = Date().addingTimeInterval(seconds)
            injected = (injected ?? []) + [Upcoming(key: "debug-\(Int(start.timeIntervalSince1970))", title: title, start: start, location: location, join: join)]
        }
        plan()
    }

    /// 调试用：造一个没存进日历的日程，看它会被读成什么
    static func debugDescribe(title: String, location: String?, notes: String?, url: URL?) -> String {
        let event = EKEvent(eventStore: EKEventStore())
        event.title = title
        event.location = location
        event.notes = notes
        event.url = url
        event.startDate = Date().addingTimeInterval(300)
        event.endDate = Date().addingTimeInterval(3900)
        guard let upcoming = upcoming(event) else { return "nil" }
        return "title=\(upcoming.title) location=\(upcoming.location ?? "-") join=\(upcoming.join?.absoluteString ?? "-") key=\(upcoming.key)"
    }
    #endif

    // MARK: - 从日历里读

    private static func upcoming(_ event: EKEvent) -> Upcoming? {
        guard !event.isAllDay, event.status != .canceled, let start = event.startDate else { return nil }
        // 自己拒绝了的不提醒
        if let me = event.attendees?.first(where: \.isCurrentUser), me.participantStatus == .declined { return nil }
        let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let location = event.location?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
        var tint: IslandTint?
        if let color = event.calendar?.color?.usingColorSpace(.sRGB) {
            tint = IslandTint(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
        }
        return Upcoming(
            key: key(for: event, start: start),
            title: title.isEmpty ? "日程" : title,
            start: start,
            location: location?.isEmpty == false && location.flatMap(URL.init(string:))?.scheme == nil ? location : nil,
            join: meetingURL(in: event),
            tint: tint
        )
    }

    /// 活动 id 里只能放不长的字符串：把日程的标识和开始时间揉成一个短的
    private static func key(for event: EKEvent, start: Date) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(event.eventIdentifier ?? event.title ?? "")|\(start.timeIntervalSince1970)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    private static let meetingHosts = [
        "zoom.us", "zoom.com", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
        "meeting.tencent.com", "voovmeeting.com", "feishu.cn", "larksuite.com", "meeting.dingtalk.com",
        "whereby.com", "facetime.apple.com",
    ]

    /// 日程里的会议链接：先看日程自己的链接，再从地点、备注里找
    static func meetingURL(in event: EKEvent) -> URL? {
        var candidates: [URL] = []
        if let url = event.url { candidates.append(url) }
        let texts = [event.location, event.notes].compactMap { $0 }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for text in texts {
                let range = NSRange(text.startIndex..., in: text)
                candidates += detector.matches(in: text, range: range).compactMap(\.url)
            }
        }
        return candidates.first(where: isMeeting)
    }

    static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return meetingHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static func subtitle(_ event: Upcoming, started: Bool) -> String {
        let time = started ? "现在开始" : timeFormatter.string(from: event.start)
        return [time, event.location].compactMap { $0 }.joined(separator: " · ")
    }
}
