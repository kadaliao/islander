import Foundation

/// 岛民自带的活动：不用别的 App 接进来，岛民自己看着系统里的某件事，往岛上放。
/// 每一种在设置里有自己的开关。都是等系统来通知，不轮询。
enum BuiltinSource: String, CaseIterable, Identifiable, Sendable {
    case charging
    case downloads
    case audioDevices
    case nowPlaying
    case capture
    case calendar

    var id: String { rawValue }

    /// 存设置用的名字
    var defaultsKey: String {
        switch self {
        // 0.3.0 就有的开关，沿用原来的名字
        case .charging: "chargingActivityEnabled"
        default: "builtin.\(rawValue)"
        }
    }

    /// 默认开着的：不用另外授权，系统自己也不会一直提示同一件事
    var enabledByDefault: Bool {
        switch self {
        case .charging, .downloads, .audioDevices, .nowPlaying: true
        case .capture, .calendar: false
        }
    }

    var title: String {
        switch self {
        case .charging: "接上电源时提示电量"
        case .downloads: "下载进度"
        case .audioDevices: "耳机、音箱连上时提示"
        case .nowPlaying: "正在播放"
        case .capture: "麦克风、摄像头使用中"
        case .calendar: "日程开始前提醒"
        }
    }

    var detail: String? {
        switch self {
        case .charging: nil
        case .downloads: "「下载」文件夹里正在下载的文件。Safari、Chrome 这些会向系统报告进度的 App 才看得到"
        case .audioDevices: "蓝牙耳机、蓝牙音箱，还有插进耳机孔的耳机"
        case .nowPlaying: "Music 和 Spotify 正在放的歌，可以在岛上暂停、切歌"
        case .capture: "有 App 在用麦克风或摄像头时挂在岛上。系统自己也会在菜单栏提示，所以默认关着"
        case .calendar: "开始前 10 分钟挂上倒计时，到点提醒。要允许岛民读取日历"
        }
    }
}

/// 自带活动的总入口：按设置开关各个来源，把用户在岛上点的东西分给它们
@MainActor
enum BuiltinActivities {
    static let client = ActivityClient.builtin

    /// 按设置开或关。启动时、任何一个开关变了都调
    static func apply() {
        PowerActivity.shared.apply()
        DownloadActivity.shared.apply()
        AudioDeviceActivity.shared.apply()
        NowPlayingActivity.shared.apply()
        CaptureActivity.shared.apply()
        CalendarActivity.shared.apply()
    }

    /// 用户在自带的活动上点了什么、哪个活动没了。
    /// 活动没了（dismissed）是在活动中心改动自己的名单时通知过来的：这里只记账，不要回头再改活动
    static func handle(_ event: ActivityEvent) {
        switch event {
        case .action(let id, let action):
            if id.hasPrefix("demo-") {
                ActivityDemo.perform(action, on: id)
            } else if id == NowPlayingActivity.id {
                NowPlayingActivity.shared.perform(action)
            }
        case .dismissed(let id, let reason):
            if id.hasPrefix(DownloadActivity.prefix) {
                DownloadActivity.shared.dismissed(id, reason: reason)
            } else if id == NowPlayingActivity.id {
                NowPlayingActivity.shared.dismissed(reason: reason)
            } else if id == CaptureActivity.id {
                CaptureActivity.shared.dismissed(reason: reason)
            } else if id.hasPrefix(CalendarActivity.prefix) {
                CalendarActivity.shared.dismissed(id, reason: reason)
            }
        case .tap(let id):
            if id.hasPrefix(CalendarActivity.prefix) {
                CalendarActivity.shared.tapped(id)
            }
        case .timer(let id):
            // 倒计时到点是活动中心正在逐个处理到期的事时通知的：等它处理完再改这个活动
            if id.hasPrefix(CalendarActivity.prefix) {
                Task { CalendarActivity.shared.began(id) }
            }
        }
    }
}
