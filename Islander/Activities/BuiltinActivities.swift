import AppKit
import IOKit.ps

/// 岛民自带的活动：接上电源时，岛弹出来报一下电量。
/// 靠系统的电源变化通知，不轮询；没有电池的 Mac 上什么也不做。
@MainActor
final class PowerActivity {
    static let shared = PowerActivity()

    private var source: CFRunLoopSource?
    private var wasOnAC: Bool?

    private init() {}

    /// 按设置开关
    func apply() {
        let settings = AppSettings.shared
        let enabled = settings.liveActivitiesEnabled && settings.chargingActivityEnabled
        if enabled, source == nil {
            wasOnAC = Self.read()?.onAC
            guard let source = IOPSNotificationCreateRunLoopSource({ _ in
                Task { @MainActor in PowerActivity.shared.powerChanged() }
            }, nil)?.takeRetainedValue() else { return }
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            self.source = source
        } else if !enabled, let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            self.source = nil
        }
    }

    private struct State {
        var onAC: Bool
        var percent: Int
    }

    /// 内置电池的状态；没有电池返回 nil
    private static func read() -> State? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let capacity = description[kIOPSMaxCapacityKey] as? Int ?? 100
            return State(onAC: description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                         percent: capacity > 0 ? current * 100 / capacity : current)
        }
        return nil
    }

    private func powerChanged() {
        guard let state = Self.read() else { return }
        defer { wasOnAC = state.onAC }
        // 只在刚接上电源的那一下提示
        guard wasOnAC == false, state.onAC else { return }
        announce(state)
    }

    private func announce(_ state: State) {
        var patch = ActivityPatch()
        patch.title = .set(state.percent >= 100 ? "已充满" : "正在充电")
        patch.status = .set("\(state.percent)%")
        patch.icon = .set(.symbol("bolt.fill"))
        patch.tint = .set(IslandTint(red: 0.19, green: 0.82, blue: 0.35))
        patch.effect = .set(.glow)
        patch.duration = .set(4)
        _ = try? ActivityCenter.shared.notify(patch: patch, client: .builtin)
    }

    #if DEBUG
    /// 调试用：当作刚接上电源，走一遍提示。给了电量就按给的报（没有电池的 Mac 上也能看到），
    /// 没给就当作刚才还在用电池、读电源此刻的真实状态
    func replay(percent: Int?) {
        if let percent {
            announce(State(onAC: true, percent: percent))
        } else {
            wasOnAC = false
            powerChanged()
        }
    }
    #endif
}

/// 设置里「试一试」的演示：用的就是别的 App 接进来走的那一套
@MainActor
enum ActivityDemo {
    private static var tasks: [String: Task<Void, Never>] = [:]
    private static let client = ActivityClient.builtin

    /// 下载：进度从 0 走到 100%，走完弹一条通知
    static func download() {
        let id = "demo-download"
        var patch = ActivityPatch()
        patch.title = .set("正在下载")
        patch.subtitle = .set("Xcode_27.2.xip")
        patch.icon = .set(.symbol("arrow.down.circle.fill"))
        patch.tint = .set(IslandTint(red: 0.04, green: 0.52, blue: 1))
        patch.progress = .set(0)
        patch.status = .set("0 MB/s")
        patch.banner = 2.5
        var cancel = ActivityAction(id: "cancel", title: "取消")
        cancel.symbol = "xmark"
        patch.actions = .set([cancel])
        guard (try? ActivityCenter.shared.show(id: id, patch: patch, client: client)) != nil else { return }

        tasks[id]?.cancel()
        tasks[id] = Task {
            for step in 1...80 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                var update = ActivityPatch()
                update.progress = .set(Double(step) / 80)
                update.status = .set("\(Int.random(in: 18...42)) MB/s")
                guard (try? ActivityCenter.shared.update(id: id, patch: update, client: client)) != nil else { return }
            }
            ActivityCenter.shared.remove(id: id, client: client)
            var done = ActivityPatch()
            done.title = .set("下载完成")
            done.subtitle = .set("Xcode_27.2.xip")
            done.icon = .set(.symbol("checkmark.circle.fill"))
            done.tint = .set(IslandTint(red: 0.19, green: 0.82, blue: 0.35))
            done.oneShot = .confetti
            _ = try? ActivityCenter.shared.notify(patch: done, client: client)
        }
    }

    /// 十秒的倒计时：到点时岛自己弹出来
    static func timer() {
        var patch = ActivityPatch()
        patch.title = .set("泡面")
        patch.subtitle = .set("计时器")
        patch.icon = .set(.symbol("timer"))
        patch.tint = .set(IslandTint(red: 1, green: 0.62, blue: 0.04))
        patch.timer = .set(ActivityTimer(mode: .countdown, date: Date().addingTimeInterval(10)))
        _ = try? ActivityCenter.shared.show(id: "demo-timer", patch: patch, client: client)
    }

    /// 录音：跳动的音量条 + 正计时，带一个停止按钮
    static func recording() {
        var patch = ActivityPatch()
        patch.title = .set("正在录音")
        patch.subtitle = .set("新录音 12")
        patch.icon = .set(.symbol("mic.fill"))
        patch.tint = .set(IslandTint(red: 1, green: 0.27, blue: 0.23))
        patch.leading = .set(.bars)
        patch.trailing = .set(.timer)
        patch.timer = .set(ActivityTimer(mode: .stopwatch, date: Date()))
        patch.duration = .set(20)
        var stop = ActivityAction(id: "stop", title: "停止")
        stop.symbol = "stop.fill"
        stop.style = .destructive
        patch.actions = .set([stop])
        _ = try? ActivityCenter.shared.show(id: "demo-recording", patch: patch, client: client)
    }

    /// 点了演示活动上的按钮
    static func perform(_ action: String, on id: String) {
        guard id.hasPrefix("demo-") else { return }
        tasks[id]?.cancel()
        tasks[id] = nil
        ActivityCenter.shared.remove(id: id, client: client)
    }

    static func notification() {
        var patch = ActivityPatch()
        patch.title = .set("构建成功")
        patch.subtitle = .set("Islander · 用时 42 秒")
        patch.icon = .set(.symbol("hammer.fill"))
        patch.tint = .set(IslandTint(red: 0.19, green: 0.82, blue: 0.35))
        patch.oneShot = .pulse
        _ = try? ActivityCenter.shared.notify(patch: patch, client: client)
    }

    /// 放一个带着这种特效的活动；一次性的特效直接放
    static func effect(_ effect: IslandEffect) {
        guard effect.isAmbient else { return ActivityCenter.shared.play(effect) }
        let tints: [IslandEffect: IslandTint] = [
            .glow: IslandTint(red: 0.19, green: 0.82, blue: 0.35),
            .border: IslandTint(red: 0.39, green: 0.82, blue: 1),
            .shimmer: IslandTint(red: 1, green: 0.84, blue: 0.04),
        ]
        var patch = ActivityPatch()
        patch.title = .set("特效：\(effect.rawValue)")
        patch.subtitle = .set("鼠标移到刘海上，展开后也跟着走")
        patch.icon = .set(.symbol("sparkles"))
        if let tint = tints[effect] { patch.tint = .set(tint) }
        patch.leading = .set(.icon)
        patch.trailing = .set(.dot)
        patch.effect = .set(effect)
        patch.duration = .set(12)
        // 用 update 才会重播；第一次没有这个活动就 show
        if (try? ActivityCenter.shared.update(id: "demo-effect", patch: patch, client: client)) == nil {
            _ = try? ActivityCenter.shared.show(id: "demo-effect", patch: patch, client: client)
        }
    }

    static func clear() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        for activity in ActivityCenter.shared.activities(of: client.id) where activity.key.id.hasPrefix("demo-") {
            ActivityCenter.shared.remove(id: activity.key.id, client: client)
        }
    }
}
