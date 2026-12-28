import AppKit
import CoreAudio

/// 耳机、音箱连上时，岛弹出来报一下名字。
///
/// 靠 CoreAudio 的"设备名单变了"通知，不轮询。只读设备的名字和接法，不用蓝牙权限。
/// 只提示蓝牙的输出设备和插进耳机孔的耳机：显示器、USB 声卡在睡醒时会重新冒出来一遍，不提示它们
@MainActor
final class AudioDeviceActivity {
    static let shared = AudioDeviceActivity()

    private struct Device {
        let name: String
        let transport: UInt32
        let hasOutput: Bool
        /// 机器自带的设备里，插进耳机孔的那个（另一个是扬声器）
        let isHeadphoneJack: Bool
    }

    private var listener: AudioObjectPropertyListenerBlock?
    /// 现在连着的设备，按设备自己的 UID 记（系统给的编号在音频服务重启后会变）
    private var present: [String: Device] = [:]
    /// 刚不见的设备和不见的时刻。音频服务重启时所有设备会一起消失再回来，这种不算"连上"
    private var gone: [String: Date] = [:]
    /// 刚提示过的名字：同一副耳机有时先后冒出两个设备
    private var announced: [String: Date] = [:]
    #if DEBUG
    /// 调试用：新冒出来的输出设备不管什么接法都提示
    var announcesAnyDevice = false
    #endif

    private init() {}

    func apply() {
        let enabled = AppSettings.shared.isActive(.audioDevices)
        var address = AudioHAL.address(kAudioHardwarePropertyDevices)
        if enabled, listener == nil {
            present = Self.snapshot()
            let block: AudioObjectPropertyListenerBlock = { _, _ in
                MainActor.assumeIsolated { AudioDeviceActivity.shared.devicesChanged() }
            }
            guard AudioObjectAddPropertyListenerBlock(AudioHAL.system, &address, DispatchQueue.main, block) == noErr else { return }
            listener = block
        } else if !enabled, let listener {
            AudioObjectRemovePropertyListenerBlock(AudioHAL.system, &address, DispatchQueue.main, listener)
            self.listener = nil
            present = [:]
            gone = [:]
        }
    }

    private func devicesChanged() {
        let now = Date()
        let current = Self.snapshot()
        for uid in present.keys where current[uid] == nil {
            gone[uid] = now
        }
        for (uid, device) in current where present[uid] == nil {
            let flickered = gone.removeValue(forKey: uid).map { now.timeIntervalSince($0) < 5 } ?? false
            if !flickered, shouldAnnounce(device) { announce(device.name) }
        }
        present = current
        gone = gone.filter { now.timeIntervalSince($0.value) < 60 }
    }

    private func shouldAnnounce(_ device: Device) -> Bool {
        guard device.hasOutput else { return false }
        #if DEBUG
        if announcesAnyDevice { return true }
        #endif
        switch device.transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return true
        case kAudioDeviceTransportTypeBuiltIn: return device.isHeadphoneJack
        default: return false
        }
    }

    func announce(_ name: String) {
        let now = Date()
        if let last = announced[name], now.timeIntervalSince(last) < 3 { return }
        announced = announced.filter { now.timeIntervalSince($0.value) < 3 }
        announced[name] = now

        var patch = ActivityPatch()
        patch.title = .set(name)
        patch.subtitle = .set("已连接")
        patch.icon = .set(.symbol(Self.symbol(for: name)))
        patch.tint = .set(IslandTint(red: 0.04, green: 0.52, blue: 1))
        patch.duration = .set(3.5)
        _ = try? ActivityCenter.shared.notify(patch: patch, client: BuiltinActivities.client)
    }

    private static func snapshot() -> [String: Device] {
        var result: [String: Device] = [:]
        for id in AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyDevices) {
            guard AudioHAL.uint32(id, kAudioDevicePropertyIsHidden) != 1,
                  let uid = AudioHAL.string(id, kAudioDevicePropertyDeviceUID),
                  let name = AudioHAL.string(id, kAudioObjectPropertyName)
            else { continue }
            // Apple 芯片的 Mac 上，扬声器和耳机孔是两个设备（BuiltInSpeakerDevice / BuiltInHeadphoneOutputDevice），
            // 插上耳机时后一个才出现。Intel 的 Mac 上是同一个设备换了出口，不会走到这里
            var source: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var sourceAddress = AudioHAL.address(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
            let hasSource = AudioObjectGetPropertyData(id, &sourceAddress, 0, nil, &size, &source) == noErr
            result[uid] = Device(
                name: name,
                transport: AudioHAL.uint32(id, kAudioDevicePropertyTransportType) ?? 0,
                hasOutput: AudioHAL.channels(id, scope: kAudioObjectPropertyScopeOutput) > 0,
                isHeadphoneJack: uid.contains("Headphone") || (hasSource && source == 0x6864_706E)  // 'hdpn'
            )
        }
        return result
    }

    /// 按名字挑个图标
    private static func symbol(for name: String) -> String {
        let lowered = name.lowercased()
        let candidates: [(keywords: [String], symbol: String)] = [
            (["airpods max"], "airpodsmax"),
            (["airpods pro"], "airpodspro"),
            (["airpods"], "airpods"),
            (["beats"], "beats.headphones"),
            (["homepod"], "homepod.fill"),
            (["speaker", "音箱", "音响", "soundlink", "soundbar", "boom", "sonos", "jbl"], "hifispeaker.fill"),
        ]
        for candidate in candidates where candidate.keywords.contains(where: lowered.contains) {
            return SymbolValidator.resolve(candidate.symbol, fallback: "headphones")
        }
        return "headphones"
    }
}
