import AppKit
import ImageIO
import SwiftUI

/// 往岛上放内容的是谁：别的 App（对外接口），或者岛民自己（内置活动）
struct ActivityClient: Sendable, Hashable {
    /// 活动归在这个名字下面：一般是 bundle id
    let id: String
    let name: String
    /// App 包的路径，拿图标用
    var bundlePath: String?

    static let builtin = ActivityClient(id: "com.kadaliao.islander", name: "岛民")
    /// 命令行（`islander show …`）
    static let cli = ActivityClient(id: "cli", name: "命令行")
}

struct ActivityKey: Hashable, Sendable {
    let client: String
    let id: String

    /// 在岛上认这张卡片用（悬停、位置）
    var string: String { "activity:\(client)/\(id)" }
}

// MARK: - 内容的零件

struct IslandTint: Sendable, Hashable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// "#RRGGBB" / "#RGB" / 颜色名
    init?(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let named = Self.named[value] {
            self = named
            return
        }
        var hex = value
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let number = UInt32(hex, radix: 16) else { return nil }
        red = Double((number >> 16) & 0xFF) / 255
        green = Double((number >> 8) & 0xFF) / 255
        blue = Double(number & 0xFF) / 255
    }

    /// 系统那套颜色在深色下的样子：岛多半是黑的
    static let named: [String: IslandTint] = [
        "red": IslandTint(red: 1.00, green: 0.27, blue: 0.23),
        "orange": IslandTint(red: 1.00, green: 0.62, blue: 0.04),
        "yellow": IslandTint(red: 1.00, green: 0.84, blue: 0.04),
        "green": IslandTint(red: 0.19, green: 0.82, blue: 0.35),
        "mint": IslandTint(red: 0.39, green: 0.90, blue: 0.89),
        "teal": IslandTint(red: 0.25, green: 0.78, blue: 0.88),
        "cyan": IslandTint(red: 0.39, green: 0.82, blue: 1.00),
        "blue": IslandTint(red: 0.04, green: 0.52, blue: 1.00),
        "indigo": IslandTint(red: 0.37, green: 0.36, blue: 0.90),
        "purple": IslandTint(red: 0.75, green: 0.35, blue: 0.95),
        "pink": IslandTint(red: 1.00, green: 0.22, blue: 0.37),
        "white": IslandTint(red: 1, green: 1, blue: 1),
        "gray": IslandTint(red: 0.56, green: 0.56, blue: 0.58),
    ]

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    func cgColor(alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

/// 解码、缩小好的图片。CGImage 不可变，跨线程传没问题
final class DecodedImage: @unchecked Sendable {
    let image: CGImage
    let fingerprint: Int

    init(image: CGImage, fingerprint: Int) {
        self.image = image
        self.fingerprint = fingerprint
    }
}

enum ActivityIcon: Sendable, Equatable {
    case symbol(String)
    case emoji(String)
    /// 某个 App 的图标（bundle id）
    case app(String)
    case image(DecodedImage)

    static func == (lhs: ActivityIcon, rhs: ActivityIcon) -> Bool {
        switch (lhs, rhs) {
        case (.symbol(let a), .symbol(let b)), (.emoji(let a), .emoji(let b)), (.app(let a), .app(let b)): a == b
        case (.image(let a), .image(let b)): a.fingerprint == b.fingerprint
        default: false
        }
    }
}

/// 别的 App 给的图片：在后台解码，缩到岛上用得着的大小（最长边 128 像素）。
/// 同一张图反复发过来（每次更新都带着）只解一次
enum ActivityImageLoader {
    static let maxPixelSize = 128
    private static let maxFileSize = 8 * 1024 * 1024
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: DecodedImage] = [:]

    /// - Parameter source: 文件路径、file:// URL，或者 data:…;base64,… URL
    static func load(_ source: String) -> DecodedImage? {
        let key: String
        let read: () -> Data?
        if source.hasPrefix("data:") {
            key = "data:\(source.count):\(source.hashValue)"
            read = {
                guard let comma = source.firstIndex(of: ",") else { return nil }
                return Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters)
            }
        } else {
            let path = source.hasPrefix("file://") ? (URL(string: source)?.path ?? source)
                : (source as NSString).expandingTildeInPath
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? Int, size > 0, size <= maxFileSize
            else { return nil }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            key = "file:\(path):\(size):\(modified)"
            read = { try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) }
        }

        lock.lock()
        let cached = cache[key]
        lock.unlock()
        if let cached { return cached }

        guard let data = read(), let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else { return nil }
        let decoded = DecodedImage(image: image, fingerprint: key.hashValue)

        lock.lock()
        if cache.count >= 32 { cache.removeAll() }
        cache[key] = decoded
        lock.unlock()
        return decoded
    }
}

/// SF Symbol 的名字对不对。查一次要几十微秒到几百微秒，结果记下来；在后台线程解析消息时就查好，
/// 界面刷新时不再碰它
enum SymbolValidator {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Bool] = [:]

    static func isValid(_ name: String) -> Bool {
        lock.lock()
        let cached = known[name]
        lock.unlock()
        if let cached { return cached }
        let valid = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        lock.lock()
        if known.count >= 512 { known.removeAll() }
        known[name] = valid
        lock.unlock()
        return valid
    }

    /// 名字不对的换成一个通用的符号
    static func resolve(_ name: String, fallback: String = "app.fill") -> String {
        isValid(name) ? name : fallback
    }
}

struct ActivityTimer: Sendable, Equatable {
    enum Mode: Sendable {
        case countdown
        case stopwatch
    }

    var mode: Mode
    /// 倒计时：到点的时刻；正计时：开始的时刻
    var date: Date
}

/// 收起时刘海两侧的槽位放什么
enum CompactSlot: String, Sendable {
    case auto, icon, progress, spinner, bars, dot, timer, status, none
}

enum IslandEffect: String, Sendable, CaseIterable {
    // 持续的：跟着活动，整座岛一起动
    case glow, border, rainbow, shimmer
    // 一次性的
    case pulse, shake, confetti

    var isAmbient: Bool {
        switch self {
        case .glow, .border, .rainbow, .shimmer: true
        case .pulse, .shake, .confetti: false
        }
    }
}

struct ActivityAction: Sendable, Equatable, Identifiable {
    enum Style: String, Sendable {
        case normal, prominent, destructive
    }

    let id: String
    var title: String
    var symbol: String?
    var url: URL?
    var style: Style = .normal
}

// MARK: - 内容

/// 一个活动此刻显示的全部内容
struct ActivityContent: Sendable, Equatable {
    var title = ""
    var subtitle: String?
    var status: String?
    var icon: ActivityIcon?
    var tint: IslandTint?
    var progress: Double?
    var indeterminate = false
    var timer: ActivityTimer?
    var leading: CompactSlot = .auto
    var trailing: CompactSlot = .auto
    var effect: IslandEffect?
    /// 每次（重新）指定特效加一：同一个特效再发一次会重新播放
    var effectStamp = 0
    var actions: [ActivityAction] = []
    var url: URL?
    var priority = 0

    /// 展开的卡片上有没有进度条
    var showsBar: Bool { progress != nil && !indeterminate }
}

/// 槽位里实际画的东西。进度环的数值不在这里：它勤变，由进度环自己去跟（见 LiveActivity.progress）
enum SlotElement: Equatable {
    case icon
    case ring
    case spinner
    case bars
    case dot
    case timer(ActivityTimer)
    case text(String)
    case none
}

extension ActivityContent {
    var leadingElement: SlotElement { element(for: leading, fallback: .icon) }

    var trailingElement: SlotElement {
        let fallback: SlotElement = if indeterminate {
            .spinner
        } else if progress != nil {
            .ring
        } else if let timer {
            .timer(timer)
        } else if let status, !status.isEmpty {
            .text(status)
        } else {
            .none
        }
        return element(for: trailing, fallback: fallback)
    }

    private func element(for slot: CompactSlot, fallback: SlotElement) -> SlotElement {
        switch slot {
        case .auto: fallback
        case .icon: .icon
        case .progress: .ring
        case .spinner: .spinner
        case .bars: .bars
        case .dot: .dot
        case .timer: timer.map(SlotElement.timer) ?? .none
        case .status: (status?.isEmpty == false) ? .text(status!) : .none
        case .none: .none
        }
    }
}

// MARK: - 补丁

/// 补丁里的一个字段：没提、改成某个值、清掉
enum Change<Value: Sendable>: Sendable {
    case keep
    case set(Value)
    case clear

    func apply(to value: inout Value?) {
        switch self {
        case .keep: break
        case .set(let new): value = new
        case .clear: value = nil
        }
    }

    func apply(to value: inout Value, default fallback: Value) {
        switch self {
        case .keep: break
        case .set(let new): value = new
        case .clear: value = fallback
        }
    }

    /// 后来的盖掉先来的
    mutating func merge(_ newer: Change<Value>) {
        if case .keep = newer { return }
        self = newer
    }
}

/// 一次 show / update 带来的改动。在后台线程从 JSON 解出来（图片也在那时解码），再送到主线程
struct ActivityPatch: Sendable {
    var title: Change<String> = .keep
    var subtitle: Change<String> = .keep
    var status: Change<String> = .keep
    var icon: Change<ActivityIcon> = .keep
    var tint: Change<IslandTint> = .keep
    var progress: Change<Double> = .keep
    var indeterminate: Change<Bool> = .keep
    var timer: Change<ActivityTimer> = .keep
    var leading: Change<CompactSlot> = .keep
    var trailing: Change<CompactSlot> = .keep
    var effect: Change<IslandEffect> = .keep
    var actions: Change<[ActivityAction]> = .keep
    var url: Change<URL> = .keep
    var priority: Change<Int> = .keep

    /// 多少秒后自己结束
    var duration: Change<TimeInterval> = .keep
    /// 让岛自己展开亮出来多少秒
    var banner: TimeInterval?
    var detached: Bool?
    var ttl: TimeInterval?
    /// 这次顺带放一次的特效
    var oneShot: IslandEffect?

    mutating func merge(_ newer: ActivityPatch) {
        title.merge(newer.title)
        subtitle.merge(newer.subtitle)
        status.merge(newer.status)
        icon.merge(newer.icon)
        tint.merge(newer.tint)
        progress.merge(newer.progress)
        indeterminate.merge(newer.indeterminate)
        timer.merge(newer.timer)
        leading.merge(newer.leading)
        trailing.merge(newer.trailing)
        effect.merge(newer.effect)
        actions.merge(newer.actions)
        url.merge(newer.url)
        priority.merge(newer.priority)
        duration.merge(newer.duration)
        banner = newer.banner ?? banner
        detached = newer.detached ?? detached
        ttl = newer.ttl ?? ttl
        oneShot = newer.oneShot ?? oneShot
    }

    func apply(to content: inout ActivityContent) {
        title.apply(to: &content.title, default: "")
        subtitle.apply(to: &content.subtitle)
        status.apply(to: &content.status)
        icon.apply(to: &content.icon)
        tint.apply(to: &content.tint)
        progress.apply(to: &content.progress)
        indeterminate.apply(to: &content.indeterminate, default: false)
        timer.apply(to: &content.timer)
        leading.apply(to: &content.leading, default: .auto)
        trailing.apply(to: &content.trailing, default: .auto)
        effect.apply(to: &content.effect)
        if case .set = effect { content.effectStamp += 1 }
        actions.apply(to: &content.actions, default: [])
        url.apply(to: &content.url)
        priority.apply(to: &content.priority, default: 0)
    }
}

// MARK: - 从 JSON 解

extension ActivityPatch {
    static let maxTitle = 80
    static let maxSubtitle = 160
    static let maxStatus = 16
    static let maxActions = 3
    static let maxActionTitle = 24

    /// 认得的字段才收；类型不对的当没给。文字超长的截断
    init(json: [String: Any], now: Date = Date()) {
        title = Self.text(json, "title", limit: Self.maxTitle)
        subtitle = Self.text(json, "subtitle", limit: Self.maxSubtitle)
        status = Self.text(json, "status", limit: Self.maxStatus)

        // 图标四选一；哪个给了 null 都算清掉
        if let symbol = json["symbol"] as? String, !symbol.isEmpty {
            icon = .set(.symbol(SymbolValidator.resolve(String(symbol.prefix(80)))))
        } else if let emoji = json["emoji"] as? String, let first = emoji.first {
            icon = .set(.emoji(String(first)))
        } else if let app = json["appIcon"] as? String, !app.isEmpty {
            icon = .set(.app(String(app.prefix(200))))
        } else if let image = json["image"] as? String, !image.isEmpty {
            if let decoded = ActivityImageLoader.load(image) { icon = .set(.image(decoded)) }
        } else if ["symbol", "emoji", "appIcon", "image"].contains(where: { json[$0] is NSNull }) {
            icon = .clear
        }

        switch json["tint"] {
        case let value as String: if let parsed = IslandTint(value) { tint = .set(parsed) }
        case is NSNull: tint = .clear
        default: break
        }

        switch json["progress"] {
        case let value as Double where value.isFinite: progress = .set(min(max(value, 0), 1))
        case is NSNull: progress = .clear
        default: break
        }

        if let value = json["indeterminate"] as? Bool { indeterminate = .set(value) }

        // timer: {"end": 时间戳} / {"start": 时间戳} / {"in": 秒}；顶层的 countdown: 秒、stopwatch: true 是简写
        if let spec = json["timer"] as? [String: Any] {
            if let end = spec["end"] as? Double {
                timer = .set(ActivityTimer(mode: .countdown, date: Date(timeIntervalSince1970: end)))
            } else if let seconds = spec["in"] as? Double {
                timer = .set(ActivityTimer(mode: .countdown, date: now.addingTimeInterval(max(seconds, 0))))
            } else if let start = spec["start"] as? Double {
                timer = .set(ActivityTimer(mode: .stopwatch, date: Date(timeIntervalSince1970: start)))
            }
        } else if json["timer"] is NSNull {
            timer = .clear
        } else if let seconds = json["countdown"] as? Double {
            timer = .set(ActivityTimer(mode: .countdown, date: now.addingTimeInterval(max(seconds, 0))))
        } else if json["stopwatch"] as? Bool == true {
            timer = .set(ActivityTimer(mode: .stopwatch, date: now))
        }

        leading = Self.slot(json, "leading")
        trailing = Self.slot(json, "trailing")

        switch json["effect"] {
        case let value as String:
            if let parsed = IslandEffect(rawValue: value) {
                if parsed.isAmbient { effect = .set(parsed) } else { oneShot = parsed }
            }
        case is NSNull: effect = .clear
        default: break
        }

        switch json["actions"] {
        case let list as [[String: Any]]:
            actions = .set(list.prefix(Self.maxActions).compactMap { item in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let title = (item["title"] as? String).map { String($0.prefix(Self.maxActionTitle)) } ?? id
                var action = ActivityAction(id: String(id.prefix(64)), title: title)
                action.symbol = (item["symbol"] as? String).flatMap { SymbolValidator.isValid($0) ? $0 : nil }
                action.url = (item["url"] as? String).flatMap { Self.openableURL($0) }
                action.style = (item["style"] as? String).flatMap { ActivityAction.Style(rawValue: $0) } ?? .normal
                return action
            })
        case is NSNull: actions = .clear
        default: break
        }

        switch json["url"] {
        case let value as String: if let parsed = Self.openableURL(value) { url = .set(parsed) }
        case is NSNull: url = .clear
        default: break
        }

        if let value = json["priority"] as? Int { priority = .set(min(max(value, -1), 1)) }

        switch json["duration"] {
        case let value as Double where value.isFinite: duration = .set(min(max(value, 0.5), 86400))
        case is NSNull: duration = .clear
        default: break
        }

        // banner: true（默认时长）或者秒数。JSON 的 1 和 true 到了这边都是 NSNumber，互相能转，得看它本来是哪种
        if let number = json["banner"] as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                if number.boolValue { banner = ActivityCenter.defaultBanner }
            } else if number.doubleValue > 0 {
                banner = min(number.doubleValue, 15)
            }
        }
        detached = json["detached"] as? Bool
        if let value = json["ttl"] as? Double, value.isFinite {
            ttl = min(max(value, 5), ActivityCenter.maxTTL)
        }
    }

    private static func text(_ json: [String: Any], _ key: String, limit: Int) -> Change<String> {
        switch json[key] {
        case let value as String: .set(String(value.prefix(limit)))
        case is NSNull: .clear
        default: .keep
        }
    }

    private static func slot(_ json: [String: Any], _ key: String) -> Change<CompactSlot> {
        if json[key] is NSNull { return .clear }
        guard let value = json[key] as? String, let slot = CompactSlot(rawValue: value) else { return .keep }
        return .set(slot)
    }

    /// 点了才会打开，但也只开带 scheme 的 URL
    private static func openableURL(_ text: String) -> URL? {
        guard text.count <= 2048, let url = URL(string: text), let scheme = url.scheme, !scheme.isEmpty else { return nil }
        return url
    }
}
