import AppKit

/// 正在播放：Music 和 Spotify 正在放的歌挂在岛上，可以暂停、切歌。
///
/// 这两个 App 每次换歌、播放、暂停都会向全系统广播一条通知，带着歌名、歌手和状态。这里只是听着，
/// 不轮询，不用任何权限。别的播放器、浏览器里的视频不广播这种通知，看不到：
/// 系统里"现在在放什么"的总接口是私有的，新系统上只有 Apple 自己的进程能用。
@MainActor
final class NowPlayingActivity {
    static let shared = NowPlayingActivity()
    static let id = "now-playing"

    struct Player: Sendable {
        let notification: String
        let bundleID: String
        let tint: IslandTint
    }

    nonisolated static let players: [Player] = {
        var players = [
            Player(notification: "com.apple.Music.playerInfo", bundleID: "com.apple.Music",
                   tint: IslandTint(red: 1, green: 0.22, blue: 0.37)),
            Player(notification: "com.spotify.client.PlaybackStateChanged", bundleID: "com.spotify.client",
                   tint: IslandTint(red: 0.19, green: 0.82, blue: 0.35)),
        ]
        #if DEBUG
        // 调试用：内容和 Music 的广播一样，名字不同。测试时发这个，别的在听 Music 广播的 App 不会收到假的
        players.append(Player(notification: "com.kadaliao.islander.debug.playerInfo", bundleID: "com.apple.Music",
                              tint: IslandTint(red: 1, green: 0.22, blue: 0.37)))
        #endif
        return players
    }()

    /// 播放器广播出来的一条状态
    struct Info: Sendable {
        var state: String
        var title: String?
        var artist: String?
        var album: String?
    }

    /// 音量条跳多久就换成静止的音符：挂着听一下午的歌，不该一直有东西在动
    private static let barsDuration: TimeInterval = 20
    /// 暂停以后留多久
    private static let pausedLinger: TimeInterval = 30

    private var receiver: BroadcastReceiver?
    /// 岛上挂着的是哪个播放器的哪首歌
    private var shown: (player: String, track: String)?
    /// 用户把这首歌关掉了：换歌之前不再挂出来
    private var hiddenTrack: String?
    private var calm: Task<Void, Never>?

    private init() {}

    func apply() {
        let enabled = AppSettings.shared.isActive(.nowPlaying)
        if enabled, receiver == nil {
            receiver = BroadcastReceiver(names: Self.players.map(\.notification)) { name, _, values in
                guard let player = Self.players.first(where: { $0.notification == name }) else { return }
                let info = Info(
                    state: values["Player State"] ?? "Stopped",
                    title: values["Name"], artist: values["Artist"], album: values["Album"]
                )
                NowPlayingActivity.shared.received(info, from: player)
            }
        } else if !enabled, receiver != nil {
            receiver = nil
            calm?.cancel()
            if shown != nil { ActivityCenter.shared.remove(id: Self.id, client: BuiltinActivities.client) }
            shown = nil
            hiddenTrack = nil
        }
    }

    // MARK: - 播放器说了什么

    func received(_ info: Info, from player: Player) {
        guard receiver != nil else { return }
        let client = BuiltinActivities.client
        let track = "\(info.title ?? "")\u{1F}\(info.artist ?? "")"

        switch info.state {
        case "Playing":
            if hiddenTrack == track { return }
            hiddenTrack = nil
            var patch = content(info, player: player)
            patch.trailing = .set(.bars)
            patch.actions = .set(actions(playing: true))
            patch.duration = .clear
            if shown == nil {
                guard (try? ActivityCenter.shared.show(id: Self.id, patch: patch, client: client)) != nil else { return }
            } else {
                try? ActivityCenter.shared.update(id: Self.id, patch: patch, client: client)
            }
            shown = (player.bundleID, track)
            calmDown()

        case "Paused":
            // 没挂着的（比如被用户关掉了）暂停时不用冒出来
            guard let shown, shown.player == player.bundleID else { return }
            calm?.cancel()
            var patch = content(info, player: player)
            patch.trailing = .set(CompactSlot.none)
            patch.actions = .set(actions(playing: false))
            patch.duration = .set(Self.pausedLinger)
            try? ActivityCenter.shared.update(id: Self.id, patch: patch, client: client)

        default:
            // Stopped，或者播放器退出了
            guard let shown, shown.player == player.bundleID else { return }
            calm?.cancel()
            ActivityCenter.shared.remove(id: Self.id, client: client)
            self.shown = nil
        }
    }

    private func content(_ info: Info, player: Player) -> ActivityPatch {
        var patch = ActivityPatch()
        patch.title = .set(info.title?.isEmpty == false ? info.title! : "正在播放")
        let details = [info.artist, info.album].compactMap { $0?.isEmpty == false ? $0 : nil }
        patch.subtitle = details.isEmpty ? .clear : .set(details.joined(separator: " — "))
        patch.icon = .set(.app(player.bundleID))
        patch.tint = .set(player.tint)
        patch.leading = .set(.icon)
        patch.status = .clear
        // 一放可能就是一下午：别的活动排在它前面
        patch.priority = .set(-1)
        return patch
    }

    private func actions(playing: Bool) -> [ActivityAction] {
        var toggle = ActivityAction(id: "toggle", title: playing ? "暂停" : "播放")
        toggle.symbol = playing ? "pause.fill" : "play.fill"
        var next = ActivityAction(id: "next", title: "下一首")
        next.symbol = "forward.fill"
        return [toggle, next]
    }

    /// 过一阵把跳动的音量条换成静止的音符
    private func calmDown() {
        calm?.cancel()
        calm = Task {
            try? await Task.sleep(for: .seconds(Self.barsDuration))
            guard !Task.isCancelled, self.shown != nil else { return }
            var patch = ActivityPatch()
            patch.status = .set("♫")
            patch.trailing = .set(.status)
            try? ActivityCenter.shared.update(id: Self.id, patch: patch, client: BuiltinActivities.client)
        }
    }

    // MARK: - 用户在岛上点

    func perform(_ action: String) {
        switch action {
        case "toggle": MediaKey.playPause.press()
        case "next": MediaKey.next.press()
        default: break
        }
    }

    /// 活动没了：用户关掉的，这首歌不再挂；暂停太久自己收掉的，下次播放再挂
    func dismissed(reason: String) {
        calm?.cancel()
        if reason == "user" { hiddenTrack = shown?.track }
        shown = nil
    }
}

/// 键盘上的播放键。按一下等于用户按了键盘上那个键：系统把它交给当前在放东西的 App
enum MediaKey: Int {
    // IOKit 里 NX_KEYTYPE_PLAY / NX_KEYTYPE_NEXT / NX_KEYTYPE_PREVIOUS 的值
    case playPause = 16
    case next = 17
    case previous = 18

    @MainActor
    func press() {
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (rawValue << 16) | (state << 8), data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
