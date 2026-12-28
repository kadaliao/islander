import AppKit
import CoreAudio
import CoreMediaIO

/// 有 App 在用麦克风或摄像头时，挂在岛上，带着用了多久。
///
/// 麦克风：CoreAudio 记着每个连进来的进程有没有在录（kAudioProcessPropertyIsRunningInput），所以知道是哪个 App。
/// 光看输入设备"有没有在跑"不行：耳机这类又能录又能放的设备，放歌时也算在跑。
/// 太旧的系统上没有这份进程名单，读出来是空的，麦克风这一半就不显示。
/// 摄像头：CoreMediaIO 只说设备有没有在用，不说是谁。
/// 两边都是读属性、等通知，不采集声音和画面，不需要麦克风、摄像头权限。
@MainActor
final class CaptureActivity {
    static let shared = CaptureActivity()
    static let id = "capture"

    private struct State: Equatable {
        /// 正在用麦克风的 App 的名字
        var microphone: [String] = []
        var camera = false
        var isIdle: Bool { microphone.isEmpty && !camera }
    }

    private var audioBlock: AudioObjectPropertyListenerBlock?
    private var restartBlock: AudioObjectPropertyListenerBlock?
    private var cameraBlock: CMIOObjectPropertyListenerBlock?
    private var watchedProcesses: Set<AudioObjectID> = []
    private var watchedCameras: Set<CMIOObjectID> = []
    private var settle: Task<Void, Never>?
    /// 岛上现在挂着的
    private var shown: State?
    /// 这一次是从什么时候开始用的
    private var since: Date?
    /// 用户把它关掉了：这一次用完之前不再挂出来
    private var hidden = false
    #if DEBUG
    /// 调试用：把"正在放声音"也算作在用麦克风，这样不用真的录音也能走一遍
    private var countsOutput = false
    private var simulated: State?
    #endif

    private init() {}

    // MARK: - 开关

    func apply() {
        let enabled = AppSettings.shared.isActive(.capture)
        if enabled, audioBlock == nil {
            let audio: AudioObjectPropertyListenerBlock = { _, _ in
                MainActor.assumeIsolated { CaptureActivity.shared.changed() }
            }
            let camera: CMIOObjectPropertyListenerBlock = { _, _ in
                MainActor.assumeIsolated { CaptureActivity.shared.changed() }
            }
            audioBlock = audio
            cameraBlock = camera
            var processes = AudioHAL.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectAddPropertyListenerBlock(AudioHAL.system, &processes, DispatchQueue.main, audio)
            // 音频服务重启后，进程的编号从头排：原来记的那些作废，重新挂一遍
            let restarted: AudioObjectPropertyListenerBlock = { _, _ in
                MainActor.assumeIsolated {
                    CaptureActivity.shared.watchedProcesses = []
                    CaptureActivity.shared.changed()
                }
            }
            restartBlock = restarted
            var restart = AudioHAL.address(kAudioHardwarePropertyServiceRestarted)
            AudioObjectAddPropertyListenerBlock(AudioHAL.system, &restart, DispatchQueue.main, restarted)
            var cameras = Self.cameraAddress(kCMIOHardwarePropertyDevices)
            CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameras, DispatchQueue.main, camera)
            evaluate()
        } else if !enabled, let audioBlock, let cameraBlock {
            var processes = AudioHAL.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(AudioHAL.system, &processes, DispatchQueue.main, audioBlock)
            if let restartBlock {
                var restart = AudioHAL.address(kAudioHardwarePropertyServiceRestarted)
                AudioObjectRemovePropertyListenerBlock(AudioHAL.system, &restart, DispatchQueue.main, restartBlock)
            }
            restartBlock = nil
            for selector in watchedSelectors {
                var running = AudioHAL.address(selector)
                for process in watchedProcesses {
                    AudioObjectRemovePropertyListenerBlock(process, &running, DispatchQueue.main, audioBlock)
                }
            }
            var cameras = Self.cameraAddress(kCMIOHardwarePropertyDevices)
            CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameras, DispatchQueue.main, cameraBlock)
            var inUse = Self.cameraAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
            for device in watchedCameras {
                CMIOObjectRemovePropertyListenerBlock(device, &inUse, DispatchQueue.main, cameraBlock)
            }
            self.audioBlock = nil
            self.cameraBlock = nil
            watchedProcesses = []
            watchedCameras = []
            settle?.cancel()
            settle = nil
            publish(State())
        }
    }

    /// 每个进程身上听哪几个属性
    private var watchedSelectors: [AudioObjectPropertySelector] {
        #if DEBUG
        if countsOutput { return [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput] }
        #endif
        return [kAudioProcessPropertyIsRunningInput]
    }

    // MARK: - 状态

    /// 有东西变了。App 开始、结束录音时状态会来回跳几下，等它稳下来再看
    private func changed() {
        settle?.cancel()
        settle = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self.evaluate()
        }
    }

    private func evaluate() {
        guard let audioBlock, let cameraBlock else { return }
        var state = State()

        // 麦克风：每个连着音频系统的进程
        let processes = AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyProcessObjectList)
        for selector in watchedSelectors {
            var running = AudioHAL.address(selector)
            for process in processes where !watchedProcesses.contains(process) {
                AudioObjectAddPropertyListenerBlock(process, &running, DispatchQueue.main, audioBlock)
            }
        }
        watchedProcesses = Set(processes)
        let me = getpid()
        for process in processes {
            guard watchedSelectors.contains(where: { AudioHAL.uint32(process, $0) == 1 }),
                  let pid = AudioHAL.pid(process), pid != me
            else { continue }
            let bundleID = AudioHAL.string(process, kAudioProcessPropertyBundleID)
            // 等着听"嘿 Siri"的那个系统进程：系统自己不为它亮提示，这里也不算
            if bundleID == "com.apple.CoreSpeech" { continue }
            let shownName = OwningApp.name(pid: pid, bundleID: bundleID) ?? "某个进程"
            if !state.microphone.contains(shownName) { state.microphone.append(shownName) }
        }

        // 摄像头
        let cameras = Self.cameras()
        var inUse = Self.cameraAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for device in cameras where !watchedCameras.contains(device) {
            CMIOObjectAddPropertyListenerBlock(device, &inUse, DispatchQueue.main, cameraBlock)
        }
        watchedCameras = Set(cameras)
        state.camera = cameras.contains { Self.isRunning($0) }

        #if DEBUG
        if let simulated { state = simulated }
        #endif
        publish(state)
    }

    private func publish(_ state: State) {
        let client = BuiltinActivities.client
        if state.isIdle {
            if shown != nil { ActivityCenter.shared.remove(id: Self.id, client: client) }
            shown = nil
            since = nil
            hidden = false
            return
        }
        guard !hidden, state != shown else { return }
        let start = since ?? Date()
        since = start

        var patch = ActivityPatch()
        switch (state.camera, state.microphone.isEmpty) {
        case (true, false): patch.title = .set("摄像头和麦克风使用中")
        case (true, true): patch.title = .set("摄像头使用中")
        default: patch.title = .set("麦克风使用中")
        }
        patch.subtitle = state.microphone.isEmpty ? .clear : .set(state.microphone.prefix(3).joined(separator: "、"))
        // 颜色跟系统的提示一致：摄像头绿，麦克风橙
        patch.icon = .set(.symbol(state.camera ? "video.fill" : "mic.fill"))
        patch.tint = .set(state.camera ? IslandTint(red: 0.19, green: 0.82, blue: 0.35) : IslandTint(red: 1, green: 0.62, blue: 0.04))
        patch.timer = .set(ActivityTimer(mode: .stopwatch, date: start))
        patch.leading = .set(.icon)
        patch.trailing = .set(.timer)
        // 一挂可能就是一整场会：别的活动排在它前面
        patch.priority = .set(-1)
        if shown == nil {
            guard (try? ActivityCenter.shared.show(id: Self.id, patch: patch, client: client)) != nil else { return }
        } else {
            try? ActivityCenter.shared.update(id: Self.id, patch: patch, client: client)
        }
        shown = state
    }

    /// 用户在岛上把它关掉了
    func dismissed(reason: String) {
        shown = nil
        if reason == "user" { hidden = true }
    }

    #if DEBUG
    /// 调试用：假装有这些 App 在用麦克风 / 摄像头在用；传 nil 回到真实状态
    func simulate(microphone: [String]?, camera: Bool) {
        simulated = microphone.map { State(microphone: $0, camera: camera) }
        evaluate()
    }

    /// 调试用：把"正在放声音"的进程也算作在用麦克风
    func countOutput(_ on: Bool) {
        guard on != countsOutput, let audioBlock else { return }
        countsOutput = on
        var running = AudioHAL.address(kAudioProcessPropertyIsRunningOutput)
        for process in watchedProcesses {
            if on {
                AudioObjectAddPropertyListenerBlock(process, &running, DispatchQueue.main, audioBlock)
            } else {
                AudioObjectRemovePropertyListenerBlock(process, &running, DispatchQueue.main, audioBlock)
            }
        }
        evaluate()
    }
    #endif

    // MARK: - CoreMediaIO

    private static func cameraAddress(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func cameras() -> [CMIOObjectID] {
        var address = cameraAddress(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func isRunning(_ device: CMIOObjectID) -> Bool {
        var address = cameraAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var value: UInt32 = 0
        var used: UInt32 = 0
        let status = CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
        return status == noErr && value != 0
    }
}
