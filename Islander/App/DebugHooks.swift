#if DEBUG
import AppKit
import ImageIO
import SwiftUI
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "debug")

/// 仅调试构建：从终端用分布式通知驱动岛民，做自动化测试。
///
///     com.kadaliao.islander.debug.open      object = 图标 id 的一部分（如 "Alfred"），前面加 "right:" 是右键，
///                                           末尾加 "@1" 指第 2 块屏幕上的岛（默认第 1 块）：模拟点击岛上的这个图标
///     com.kadaliao.islander.debug.style     object = "light" / "dark" / "auto"：强制配色
///     com.kadaliao.islander.debug.pin       object = "on" / "off"：展开并锁定岛
///     com.kadaliao.islander.debug.snapshot  object = PNG 路径[@高度]：把岛所在区域截图存下来
///     com.kadaliao.islander.debug.settings  object = 页面名（general / layout / island / permissions / about）：打开设置
///     com.kadaliao.islander.debug.window    object = PNG 路径：把设置窗口截图存下来
///     com.kadaliao.islander.debug.move      object = "图标>always / hidden / visible[@放在它前面的图标]"：移动菜单栏图标
///     com.kadaliao.islander.debug.layout    打印当前菜单栏布局
///     com.kadaliao.islander.debug.diagnostics  object = 文件路径：把「拷贝诊断信息」的内容写到文件
///     com.kadaliao.islander.debug.showall   object = "on" / "off"：岛上显示全部图标
///     com.kadaliao.islander.debug.reveal    object = "on[:往左多挪多少]" / "off"：临时把隐藏的图标（连永远隐藏的）放回菜单栏 / 收回去
///     com.kadaliao.islander.debug.windows   打印菜单栏图标窗口（编号、位置、标题）
///     com.kadaliao.islander.debug.chain     打印每个图标认的是哪个窗口（记着的 / 现在认的 / 合起来认的）
///     com.kadaliao.islander.debug.capture   object = 窗口编号：截一张，打印耗时和不透明像素数
///     com.kadaliao.islander.debug.slow      object = 倍数：动画慢放（会存进手感参数，用完改回 1）
///     com.kadaliao.islander.debug.pane      object = "页面名>PNG 路径"：不开窗口，把设置里的一页离屏画成图片（目前只有 activities）
///     com.kadaliao.islander.debug.power     当作刚接上电源，走一遍充电提示。object = 电量（如 "80"）时按它报，没有电池的 Mac 上也能看；
///                                           不给时读电源此刻的真实状态（接着电源才会弹出来）
///     com.kadaliao.islander.debug.activities object = 文件路径：把岛上所有活动的现状写进去，一行一个
///                                           （App、id、标题、副标题、状态、进度、是不是正弹出来、按钮、收起时两侧放的东西）
///     com.kadaliao.islander.debug.source    object = "名字:on" / "名字:off"：开关一种自带的活动（downloads、audioDevices、nowPlaying、capture、calendar、charging）
///     com.kadaliao.islander.debug.audio     object = 设备名：像刚连上这个耳机那样提示；"any"：之后新冒出来的输出设备不管什么接法都提示
///     com.kadaliao.islander.debug.capture   object = "mic:App1,App2" / "camera" / "both:App" / "idle"：假装麦克风、摄像头在用；
///                                           "real" 回到真实状态；"output"：把正在放声音的进程也算作在用麦克风
///     com.kadaliao.islander.debug.calendar  object = "标题|几秒后开始|地点|会议链接"：不读日历，假装有这么一个日程；空的清掉
///     com.kadaliao.islander.debug.activity  object = "tap:活动id" / "dismiss:活动id" / "action:活动id:按钮id"：
///                                           像用户那样点卡片、关掉活动、点卡片上的按钮；
///                                           "mute:App 名" / "unmute:App 名"：像在设置里那样关掉 / 打开某个接进来的 App
///     com.kadaliao.islander.debug.update    像后台那样检查更新（开着自动安装时会下载）；object = "install" 时接着装上并重新打开。
///                                           只有 Developer ID 签名的构建会更新
enum DebugHooks {
    @MainActor
    static func install() {
        observe("open") { value in
            // 末尾的 "@1" 指第几块屏幕上的岛
            let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
            let island = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            let button: ClickForwarder.Button = value.hasPrefix("right:") ? .right : .left
            let query = button == .right ? String(parts[0].dropFirst(6)) : parts[0]
            let controllers = ScreenManager.shared.controllers
            guard let item = HiddenItemsStore.shared.items.first(where: { $0.id.localizedCaseInsensitiveContains(query) }),
                  controllers.indices.contains(island), case let controller = controllers[island],
                  controller.model.hostView != nil
            else {
                log.error("调试点击：没找到 \(query, privacy: .public)")
                return
            }
            log.info("调试点击：\(item.id, privacy: .public)")
            controller.expand()
            Task {
                // 等图标排好、位置报上来
                try? await Task.sleep(for: .milliseconds(500))
                controller.model.open(item, button: button)
            }
        }
        observe("style") { value in
            HiddenItemsStore.shared.debugStyleOverride = switch value {
            case "light": .light
            case "dark": .dark
            default: nil
            }
        }
        observe("reveal") { value in
            let parts = value.split(separator: ":").map(String.init)
            if parts.first == "on" {
                MenuBarHider.shared.beginTemporaryReveal(includingAlwaysHidden: true,
                                                         stretch: parts.count > 1 ? CGFloat(Double(parts[1]) ?? 0) : 0)
            } else {
                MenuBarHider.shared.endTemporaryReveal()
            }
        }
        observe("pin") { value in
            ScreenManager.shared.isPinned = value == "on"
        }
        observe("pane") { value in
            let parts = value.split(separator: ">", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == "activities" else { return }
            let size = CGSize(width: 520, height: 860)
            let host = NSHostingView(rootView: ActivitiesPane().frame(width: size.width, height: size.height))
            host.frame = CGRect(origin: .zero, size: size)
            // 不显示的窗口：只为了让视图有个地方排版、画
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                host.layoutSubtreeIfNeeded()
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts[1]))
                }
                window.close()
            }
        }
        observe("power") { value in
            PowerActivity.shared.replay(percent: Int(value))
        }
        observe("activities") { path in
            let banner = ActivityCenter.shared.banner?.key
            let lines = ActivityCenter.shared.activities.map { activity -> String in
                let content = activity.content
                let fields: [String] = [
                    activity.client.id, activity.key.id, content.title, content.subtitle ?? "", content.status ?? "",
                    content.indeterminate ? "indeterminate" : content.progress.map { String(format: "%.2f", $0) } ?? "",
                    activity.key == banner ? "banner" : "",
                    content.actions.map(\.title).joined(separator: ","),
                    "\(content.leadingElement)/\(content.trailingElement)",
                ]
                return fields.joined(separator: "\t")
            }
            try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        observe("source") { value in
            let parts = value.split(separator: ":").map(String.init)
            guard parts.count == 2, let source = BuiltinSource(rawValue: parts[0]) else { return }
            AppSettings.shared.set(source, on: parts[1] == "on")
        }
        observe("audio") { value in
            if value == "any" {
                AudioDeviceActivity.shared.announcesAnyDevice = true
            } else {
                AudioDeviceActivity.shared.announce(value)
            }
        }
        observe("capture") { value in
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            let apps = parts.count > 1 ? parts[1].split(separator: ",").map(String.init) : []
            switch parts.first {
            case "output": CaptureActivity.shared.countOutput(true)
            case "mic": CaptureActivity.shared.simulate(microphone: apps, camera: false)
            case "camera": CaptureActivity.shared.simulate(microphone: [], camera: true)
            case "both": CaptureActivity.shared.simulate(microphone: apps, camera: true)
            case "idle": CaptureActivity.shared.simulate(microphone: [], camera: false)
            default: CaptureActivity.shared.simulate(microphone: nil, camera: false)
            }
        }
        observe("calendar-map") { value in
            // "文件路径|标题|地点|备注|链接"
            let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 5 else { return }
            let line = CalendarActivity.debugDescribe(
                title: parts[1], location: parts[2].isEmpty ? nil : parts[2],
                notes: parts[3].isEmpty ? nil : parts[3], url: URL(string: parts[4])
            )
            try? (line + "\n").write(toFile: parts[0], atomically: true, encoding: .utf8)
        }
        observe("calendar") { value in
            let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            CalendarActivity.shared.inject(
                title: parts.first ?? "", startsIn: parts.count > 1 ? Double(parts[1]) ?? 60 : 60,
                location: parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil,
                join: parts.count > 3 ? URL(string: parts[3]) : nil
            )
        }
        observe("activity") { value in
            let parts = value.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 2, parts[0] == "mute" || parts[0] == "unmute" {
                return ClientRegistry.shared.setAllowed(parts[1], parts[0] == "unmute")
            }
            guard parts.count >= 2,
                  let activity = ActivityCenter.shared.activities.first(where: { $0.key.id == parts[1] })
            else {
                log.error("调试活动：没找到 \(value, privacy: .public)")
                return
            }
            switch parts[0] {
            case "tap":
                ActivityCenter.shared.tap(activity)
            case "dismiss":
                ActivityCenter.shared.dismiss(activity)
            case "action":
                guard parts.count == 3, let action = activity.content.actions.first(where: { $0.id == parts[2] }) else {
                    log.error("调试活动：没有这个按钮 \(value, privacy: .public)")
                    return
                }
                ActivityCenter.shared.perform(action, on: activity)
            default:
                break
            }
        }
        observe("settings") { value in
            SettingsController.shared.show(SettingsController.Pane(rawValue: value))
        }
        observe("window") { path in
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title != "" && $0.contentViewController != nil
                && !($0 is NSPanel) }) else { return }
            let id = CGWindowID(window.windowNumber)
            DispatchQueue.global().async {
                guard let image = captureWindow(id) else { return log.error("设置窗口截图失败") }
                save(image, to: path)
            }
        }
        observe("move") { value in
            let parts = value.split(separator: ">", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return }
            let target = parts[1].split(separator: "@", maxSplits: 1).map(String.init)
            let items = HiddenItemsStore.shared.allItems
            guard let item = items.first(where: { $0.id.localizedCaseInsensitiveContains(parts[0]) }) else {
                return log.error("调试移动：没找到 \(parts[0], privacy: .public)")
            }
            let before = target.count > 1 ? items.first { $0.id.localizedCaseInsensitiveContains(target[1]) }?.id : nil
            let section: MenuBarItemMover.Section = switch target[0] {
            case "always": .alwaysHidden
            case "hidden": .hidden
            default: .visible
            }
            let destination = MenuBarItemMover.Destination(section: section, beforeID: before)
            Task {
                let ok = await MenuBarItemMover.shared.move(item.id, to: destination)
                log.notice("调试移动 \(item.id, privacy: .public)：\(ok ? "成功" : MenuBarItemMover.shared.lastError ?? "失败", privacy: .public)")
            }
        }
        observe("diagnostics") { path in
            Task {
                let report = await MoveDiagnostics.report()
                try? report.write(toFile: path, atomically: true, encoding: .utf8)
                log.notice("诊断信息已写到 \(path, privacy: .public)")
            }
        }
        observe("windows") { _ in
            guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return }
            let layer = Int(CGWindowLevelForKey(.statusWindow))
            for info in list where (info[kCGWindowLayer as String] as? Int) == layer {
                let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
                guard let bounds, bounds.minY < 40 else { continue }
                log.notice("""
                    窗口 \(info[kCGWindowNumber as String] as? Int ?? 0) \(String(describing: bounds), privacy: .public) \
                    名字=\(info[kCGWindowName as String] as? String ?? "-", privacy: .public) \
                    属于=\(info[kCGWindowOwnerName as String] as? String ?? "-", privacy: .public)
                    """)
            }
        }
        observe("chain") { _ in
            let store = HiddenItemsStore.shared
            let known = store.itemWindows
            Task {
                let own = MenuBarScanner.AppInfo(NSRunningApplication.current)
                let result = await store.scanner.scan(adding: [], own: own, isFull: false)
                let fresh = try? MenuBarSnapshot(mapping: result)
                let withKnown = try? MenuBarSnapshot(mapping: result, knownWindows: known)
                for item in result.items {
                    let ax = Int(item.frame.minX)
                    log.notice("""
                        链 \(item.id, privacy: .public) ax=\(ax) 记着=\(known[item.id].map(String.init) ?? "-", privacy: .public) \
                        现认=\(fresh?.itemWindows[item.id].map(String.init) ?? "-", privacy: .public) \
                        合用=\(withKnown?.itemWindows[item.id].map(String.init) ?? "-", privacy: .public)
                        """)
                }
            }
        }
        observe("capture") { value in
            guard let id = UInt32(value) else { return }
            DispatchQueue.global().async {
                let start = Date()
                typealias Create = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
                guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return }
                let create = unsafeBitCast(symbol, to: Create.self)
                var values: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id))]
                let array = CFArrayCreate(kCFAllocatorDefault, &values, 1, nil)!
                let options: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]
                let image = create(.null, array, options.rawValue)?.takeRetainedValue()
                let created = Date()
                var alpha = 0
                if let image, let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                    let pixels = context.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
                    for i in stride(from: 3, to: image.width * image.height * 4, by: 4) where pixels[i] > 0 { alpha += 1 }
                }
                log.notice("""
                    截图窗口 \(id)：\(image.map { "\($0.width)×\($0.height)" } ?? "nil", privacy: .public)，\
                    创建 \(Int(created.timeIntervalSince(start) * 1000)) ms，画出来 \(Int(Date().timeIntervalSince(created) * 1000)) ms，\
                    不透明像素 \(alpha)
                    """)
            }
        }
        observe("showall") { value in
            HiddenItemsStore.shared.showAllItems = value == "on"
        }
        observe("update") { value in
            Task {
                await Updater.shared.check(userInitiated: false)
                log.notice("调试更新：\(String(describing: Updater.shared.state), privacy: .public)")
                if value == "install" { await Updater.shared.update() }
            }
        }
        observe("slow") { value in
            TuningStore.shared.tuning.slowMotion = Double(value) ?? 1
        }
        observe("layout") { _ in
            let items = HiddenItemsStore.shared.allItems
            let always = items.filter(\.isAlwaysHidden).map(\.source.appName).joined(separator: " ")
            let hidden = items.filter { $0.isHidden && !$0.isAlwaysHidden }.map(\.source.appName).joined(separator: " ")
            let visible = items.filter { !$0.isHidden }.map(\.source.appName).joined(separator: " ")
            log.notice("布局 永远隐藏：\(always, privacy: .public) ｜ 岛上：\(hidden, privacy: .public) ｜ 菜单栏：\(visible, privacy: .public)")
        }
        observe("snapshot") { value in
            guard let geometry = ScreenManager.shared.controllers.first?.geometry else { return }
            // 岛周围一块区域（CG 坐标）；"路径@高度" 可以截得更高（看岛下面的弹窗）
            let parts = value.split(separator: "@", maxSplits: 1).map(String.init)
            let path = parts.first ?? value
            let height = parts.count > 1 ? CGFloat(Double(parts[1]) ?? 160) : 160
            let area = CGRect(x: geometry.notchRect.midX - 400, y: geometry.menuBarRowTop, width: 800, height: height)
            DispatchQueue.global().async {
                guard let image = captureScreen(area) else { return }
                save(image, to: path)
            }
        }
    }

    @MainActor
    private static func observe(_ name: String, _ handler: @escaping @MainActor (String) -> Void) {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kadaliao.islander.debug.\(name)"), object: nil, queue: .main
        ) { note in
            let value = (note.object as? String) ?? ""
            MainActor.assumeIsolated { handler(value) }
        }
    }

    private static func save(_ image: CGImage, to path: String) {
        let url = URL(fileURLWithPath: path)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    private typealias CreateImage = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?

    private static func captureScreen(_ rect: CGRect) -> CGImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        return create(rect, CGWindowListOption.optionOnScreenOnly.rawValue, kCGNullWindowID,
                      CGWindowImageOption.bestResolution.rawValue)?.takeRetainedValue()
    }

    private static func captureWindow(_ id: CGWindowID) -> CGImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        return create(.null, CGWindowListOption.optionIncludingWindow.rawValue, id,
                      CGWindowImageOption.bestResolution.rawValue)?.takeRetainedValue()
    }
}
#endif
