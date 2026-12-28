import AppKit

/// 给每块需要的屏幕建一个岛窗口，显示器配置变化时重建。
/// 有真刘海的屏幕各一个；一个都没有时，在主屏画虚拟刘海兜底。
/// 其余屏幕（外接显示器）平时什么都不画，指针移到顶部中间才展开，可以在设置里关掉。
@MainActor
final class ScreenManager {
    static let shared = ScreenManager()

    private(set) var controllers: [NotchWindowController] = []
    /// 正在进行的 lettingClicksThrough 有几个
    private var clicksThrough = 0
    private let mouse = MouseMonitor()
    private var screenObserver: NSObjectProtocol?

    private init() {}

    func start() {
        rebuild()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { ScreenManager.shared.rebuild() }
        }

        mouse.onMove = { [weak self] point in
            guard let self, !self.isSuspended else { return }
            self.controllers.forEach { $0.pointerMoved(to: point) }
        }
        mouse.onFlagsChanged = { [weak self] flags in
            guard let self, !self.isSuspended else { return }
            self.controllers.forEach { $0.modifiersChanged(flags) }
        }
        mouse.start()
    }

    /// 哪些屏幕要有岛，真刘海的排在前面
    private static func targets() -> [NotchGeometry] {
        let screens = NSScreen.screens
        var targets = screens.compactMap(NotchGeometry.init(physicalNotchOn:))
        // 主屏要用 screens.first：NSScreen.main 跟着键盘焦点走，在设置里切开关时岛会跳到设置窗口所在的屏幕
        if targets.isEmpty, let primary = screens.first,
           let virtual = NotchGeometry(virtualNotchOn: primary, hidesWhenCollapsed: false) {
            targets = [virtual]
        }
        guard AppSettings.shared.showsOnExternalDisplays else { return targets }
        // 关掉「显示器具有单独的空间」时只有主屏有菜单栏，别的屏幕上打不开图标的菜单
        let withMenuBar = NSScreen.screensHaveSeparateSpaces ? screens : Array(screens.prefix(1))
        return targets + withMenuBar
            .compactMap { NotchGeometry(virtualNotchOn: $0, hidesWhenCollapsed: true) }
            .filter { virtual in !targets.contains { $0.displayID == virtual.displayID } }
    }

    func rebuild() {
        let targets = Self.targets()

        // 几何没变的窗口保留，避免插拔显示器时无关的岛闪一下
        var kept: [NotchWindowController] = []
        for controller in controllers {
            if targets.contains(controller.geometry) {
                kept.append(controller)
            } else {
                controller.close()
            }
        }
        for geometry in targets where !kept.contains(where: { $0.geometry == geometry }) {
            let controller = NotchWindowController(geometry: geometry)
            if isPinned { controller.setPinned(true) }
            kept.append(controller)
        }
        // 按 targets 的顺序排：合盖再开盖时内置屏的岛是后建的，也要排回最前面
        controllers = targets.compactMap { geometry in kept.first { $0.geometry == geometry } }
    }

    // MARK: - 菜单 / 设置用

    /// 做 body 期间岛不接点击，点击落到岛背后的菜单栏上
    func lettingClicksThrough(_ body: () async -> Void) async {
        clicksThrough += 1
        controllers.forEach { $0.letsClicksThrough = true }
        // 等窗口服务器用上新设置
        try? await Task.sleep(for: .milliseconds(30))
        await body()
        clicksThrough -= 1
        if clicksThrough == 0 { controllers.forEach { $0.letsClicksThrough = false } }
    }

    func expandAll() { controllers.forEach { $0.expand() } }
    func collapseAll() { controllers.forEach { $0.collapse() } }

    /// 菜单里的「展开 / 收起灵动岛」。只展开指针所在屏幕的，免得几块屏幕一起弹出来
    func toggleAll() {
        if controllers.contains(where: { $0.model.isExpanded }) {
            collapseAll()
        } else {
            let point = NSEvent.mouseLocation
            let current = controllers.first { NSMouseInRect(point, $0.geometry.screenFrame, false) }
            (current ?? controllers.first)?.expand()
        }
    }

    var isPinned = false {
        didSet { controllers.forEach { $0.setPinned(isPinned) } }
    }

    /// 在每座岛上放一次性的特效（pulse / shake / confetti）
    func play(_ effect: IslandEffect, tint: IslandTint?) {
        controllers.forEach { $0.play(effect, tint: tint) }
    }

    /// 替用户拖动菜单栏图标期间：岛收起，不响应悬停（合成的拖动会经过刘海附近）
    var isSuspended = false {
        didSet { if isSuspended { collapseAll() } }
    }
}
