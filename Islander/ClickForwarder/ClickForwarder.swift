import AppKit
import ApplicationServices
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "click")

/// 点击岛上的图标：
/// - 读得到菜单的（多数 App）：在被点图标的正下方弹出一份"镜像菜单"，选中后转给 App 执行。
///   不挪动任何图标，也不动光标，菜单紧贴着岛展开。
/// - 读不到菜单的（弹自己小窗口的，如 Wi‑Fi、专注模式）：藏着的图标先滑到展开的岛背后（见 slideBehindIsland），
///   再点一下，弹窗自己就开在岛下面；然后图标马上藏回去，弹窗留在原地。
///   能挪的弹窗再往下挪到岛的底边下面，岛保持展开；挪不动的（SwiftUI 的 MenuBarExtra 窗口）岛收起来，不挡着它。
/// 右键：读得到菜单的照样弹镜像菜单（状态栏图标挂着菜单时左右键都弹它）。读不到的（QQ：菜单是收到右键才临时挂上的）
/// 把右键直接交给 App（见 DirectClick），菜单在屏幕外弹出来，读出来关掉、在岛上弹一份一样的，选中哪项再打开一次替用户按下去；
/// 弹的是窗口就和左键一样挪到岛下面。交过去没反应的，是 App 自己就没做右键（实测微信、SwiftUI 的 MenuBarExtra，
/// 在菜单栏上右键它们也什么都不出）：当成左键打开它，不把图标露出来再试，那样只会白闪一下。
@MainActor
final class ClickForwarder {
    static let shared = ClickForwarder()

    enum Button: Sendable {
        case left, right
        /// 只用来探通行码（见 DirectClick.probe）
        case middle
    }

    private var session: Task<Void, Never>?
    private var generation = 0
    /// 退路里弹出的界面正开着、在等它关闭的那个图标。这期间点别的图标不该被吞掉
    private var watchedItemID: String?

    private init() {}

    /// - Parameters:
    ///   - button: 在岛上用的是左键还是右键（按住 ⌃ 点算右键）
    ///   - isHidden: 图标在隐藏区；不在的话（"显示全部图标"时）退路里不用先露出隐藏区
    ///   - needsFullReveal: 图标在永远隐藏分隔符左边，退路里要两条分隔符都缩回才能露出来
    ///   - model: 被点的那个岛
    ///   - anchor: 被点图标在岛窗口里的位置（SwiftUI 全局坐标，原点在左上）
    func open(_ item: MenuBarItem, button: Button = .left, isHidden: Bool, needsFullReveal: Bool = false,
              from model: NotchViewModel, anchor: CGRect) {
        let previous = session
        if previous != nil {
            // 正在打开的过程中：忽略。只是在等上一个弹窗关闭：不等了，直接换成新点的这个
            guard let watched = watchedItemID else { return }
            previous?.cancel()
            // 再点一次同一个图标是想关掉它（点在岛上，弹窗自己会关）
            if watched == item.id { return }
        }
        generation += 1
        let current = generation
        session = Task {
            await previous?.value
            defer { if generation == current { session = nil } }
            var item = item
            // macOS 27：藏着的图标收在「«」里，辅助功能元素已经失效（读不到菜单、按了没反应）。
            // 先放回菜单栏，等它重新出现、拿到新的元素；菜单 / 弹窗关掉以后再藏回去
            let hider = MenuBarHider.shared
            var revealedFirst = false
            if MenuBarHider.hidesByOverflow, isHidden, !hider.isTemporarilyRevealed {
                hider.beginTemporaryReveal(includingAlwaysHidden: needsFullReveal)
                revealedFirst = true
                guard let shown = await HiddenItemsStore.shared.waitUntilShown(item.id) else {
                    log.error("\(item.id, privacy: .public) 放出来以后还是找不到，放弃")
                    hider.endTemporaryReveal()
                    ScreenManager.shared.collapseAll()
                    return
                }
                item = shown
            }
            defer { if revealedFirst { hider.endTemporaryReveal() } }
            if let view = model.hostView, let entries = await MenuMirror.read(item) {
                await showMirror(entries, of: item, model: model, anchor: anchor, in: view) { choice in
                    let result = await MenuMirror.perform(choice.element)
                    log.info("转给 \(item.id, privacy: .public) 执行：AXError \(result.rawValue)")
                }
            } else {
                var button = button
                if button == .right, !revealedFirst, !Self.isSystemItem(item), let view = model.hostView {
                    switch await openDirectly(item, isHidden: isHidden, alwaysHidden: needsFullReveal,
                                              model: model, anchor: anchor, in: view) {
                    case .handled: return
                    case .ignored: button = .left
                    // 没藏着的可以按位置右键真实的图标；藏着的送不到，也当成左键
                    case .undeliverable: if isHidden { button = .left }
                    }
                }
                log.info("\(item.id, privacy: .public) 读不到菜单，改为在菜单栏里打开")
                await openInMenuBar(item, button: button, alwaysHidden: needsFullReveal, model: model, anchor: anchor)
            }
        }
    }

    /// - Parameter perform: 用户选中某一项以后怎么执行
    private func showMirror(_ entries: [MirroredMenuItem], of item: MenuBarItem, model: NotchViewModel, anchor: CGRect,
                            in view: NSView, perform: (MirrorChoice) async -> Void) async {
        // 菜单左上角对齐图标左下角，留一点间隙
        let gap: CGFloat = 6
        let y = view.isFlipped ? anchor.maxY + gap : view.bounds.height - anchor.maxY - gap
        let point = NSPoint(x: anchor.minX, y: y)

        model.menuDidOpen(item.id)
        let chosen = MirrorMenuPresenter().popUp(entries, at: point, in: view, style: model.style)
        model.menuDidClose(choseItem: chosen != nil)
        log.debug("\(item.id, privacy: .public) 的镜像菜单关了，\(chosen == nil ? "没选" : "选了「\(chosen!.path.joined(separator: " › "))」", privacy: .public)")

        if let chosen { await perform(chosen) }
    }

    // MARK: - 右键：直接交给 App

    /// 把右键直接交给 App（见 DirectClick），图标不用露出来。
    /// 有的图标藏着探不到通行码：让它到岛背后来探一次，马上藏回去（见 probeBehindIsland）。
    /// 通行码在 App 退出前不变，所以每次 App 启动后最多来这一次
    private func openDirectly(_ item: MenuBarItem, isHidden: Bool, alwaysHidden: Bool, model: NotchViewModel,
                              anchor: CGRect, in view: NSView) async -> DirectOutcome {
        let misses = ignoredRightClicks[item.id].flatMap { $0.pid == item.pid ? $0.count : nil } ?? 0
        if misses >= 2 { return .ignored }
        await MenuBarItemMover.shared.waitUntilIdle()
        let scanner = HiddenItemsStore.shared.scanner
        guard let frame = await scanner.frame(of: item.element),
              let window = Self.window(of: item, at: frame, in: StatusBarRows.current())
        else { return .undeliverable }
        let remembered = DirectClick.known(item)
        var route = remembered
        if route == nil {
            route = await DirectClick.probe(item, window: window)
        }
        let bars = PopupRelocator.menuBars()
        let offscreen = !bars.contains { $0.holds(frame) }
        if route == nil, isHidden, offscreen {
            log.info("\(item.id, privacy: .public) 藏着探不到通行码，到岛背后探一次")
            route = await probeBehindIsland(item, alwaysHidden: alwaysHidden, model: model, anchor: anchor)
        }
        guard var route else {
            log.error("\(item.id, privacy: .public) 拿不到通行码，右键交不过去")
            return .undeliverable
        }

        let pids = Self.relatedProcesses(of: item)
        var reaction = await deliver(route, to: item, pids: pids)
        if case .nothing = reaction, remembered != nil, misses == 0 {
            // 记着的通行码可能过期了（App 重建了图标）：重新探一次再交
            DirectClick.forget(item)
            if let now = await scanner.frame(of: item.element),
               let window = Self.window(of: item, at: now, in: StatusBarRows.current()),
               let fresh = await DirectClick.probe(item, window: window) {
                route = fresh
                reaction = await deliver(fresh, to: item, pids: pids)
            }
        }

        switch reaction {
        case .nothing:
            // 也可能只是 App 正忙，连着两次没反应才记住，以后不再等
            log.info("\(item.id, privacy: .public) 收到右键没有反应，当成左键")
            ignoredRightClicks[item.id] = (item.pid, misses + 1)
            return .ignored
        case .unreadableMenu:
            // 弹了菜单却读不到：开在屏幕外看不见、又一直接走键盘，按 Esc 关掉
            log.error("\(item.id, privacy: .public) 右键弹出的菜单读不到，关掉")
            await DirectClick.escape(pid: item.pid)
            ScreenManager.shared.collapseAll()
        case .menu(let entries):
            // 真实菜单开在屏幕外：读完就关，在岛上弹一份一样的
            log.info("\(item.id, privacy: .public) 的菜单读到 \(entries.count) 项，关掉，在岛上弹一份")
            await closeMenu(of: item)
            await showMirror(entries, of: item, model: model, anchor: anchor, in: view) { [route] choice in
                await self.choose(choice, in: item, route: route)
            }
        case .windows(let opened):
            if offscreen, !Self.isOnScreen(opened) {
                // 窗口开在屏幕外，多半挪不动（SwiftUI 的 MenuBarExtra）：关掉，图标滑到岛背后再点一次
                await DirectClick.rightClick(route, pid: item.pid)
                await InterfaceWatcher.waitUntilClosed(pids: pids, opened: opened, timeout: .milliseconds(500))
                await withItemOnScreen(item, alwaysHidden: alwaysHidden, from: frame, model: model, anchor: anchor) { itemFrame in
                    let baseline = await InterfaceWatcher.windows(of: pids)
                    await DirectClick.rightClick(route, pid: item.pid)
                    let opened = await InterfaceWatcher.waitUntilOpened(pids: pids, baseline: baseline, timeout: .milliseconds(500))
                    await self.relocate(opened, of: item, itemFrame: itemFrame, model: model, anchor: anchor, pids: pids)
                }
            } else {
                await relocate(opened, of: item, itemFrame: frame, model: model, anchor: anchor, pids: pids)
            }
        }
        ignoredRightClicks[item.id] = nil
        return .handled
    }

    /// 图标到了岛背后再探通行码
    private func probeBehindIsland(_ item: MenuBarItem, alwaysHidden: Bool, model: NotchViewModel,
                                   anchor: CGRect) async -> DirectClick.Route? {
        let bars = PopupRelocator.menuBars()
        let destination = PopupRelocator.Destination(under: anchor, of: model)
        let (_, activated) = await activateMenuBar(at: destination, in: bars)
        let measured = activated ? await settledFrame(of: item) : await HiddenItemsStore.shared.scanner.frame(of: item.element)
        guard let frame = measured else { return nil }
        func probe(at shown: CGRect, attempts: Int) async -> DirectClick.Route? {
            // 刚停下时偶尔还探不到，隔一会儿再试
            for _ in 0..<attempts where bars.contains(where: { $0.holds(shown) }) {
                // 临时切过来的活动行，一秒左右就自己切回去，切回去就点不到了
                if await activateMenuBar(at: destination, in: bars).activated {
                    try? await Task.sleep(for: .milliseconds(350))
                }
                if let window = Self.window(of: item, at: shown, in: StatusBarRows.current()),
                   let route = await DirectClick.probe(item, window: window, byPosition: true) { return route }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }

        // 这期间岛不能收，不然就露馅了
        model.menuDidOpen(item.id)
        defer { model.menuDidClose(choseItem: false) }
        // 有刘海时滑过来的图标停在刘海后面或者左边，系统不画那里的图标，点不到
        if !model.geometry.isPhysical {
            var route: DirectClick.Route?
            if let slid = await slideBehindIsland(item, alwaysHidden: alwaysHidden, from: frame, model: model, anchor: anchor) {
                // 停在前台 App 的菜单上就点不到，不多试
                route = await probe(at: slid, attempts: 1)
            }
            MenuBarHider.shared.endTemporaryReveal()
            if let route { return route }
            // 等它藏回去：还在屏幕上时后面的步骤会以为它本来就露着，弹窗就开到屏幕外去了
            for _ in 0..<25 {
                guard let now = await HiddenItemsStore.shared.scanner.frame(of: item.element),
                      bars.contains(where: { $0.holds(now) }) else { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        let notchEdge = model.geometry.isPhysical ? model.geometry.notchRect.maxX : nil
        return await MenuBarItemMover.shared.borrow(item.id, coveredTo: Self.rightEdge(of: model), notchEdge: notchEdge) { window in
            await probe(at: window.frame, attempts: 3)
        }
    }

    private enum DirectOutcome {
        /// App 有反应，已经处理完了
        case handled
        /// 交过去了，App 没有反应
        case ignored
        /// 没能交过去
        case undeliverable
    }

    /// 收到右键没有反应的图标：哪个进程、连着几次
    private var ignoredRightClicks: [String: (pid: pid_t, count: Int)] = [:]

    private enum Reaction {
        case nothing
        /// 弹了菜单，辅助功能却读不到
        case unreadableMenu
        case menu([MirroredMenuItem])
        case windows(Set<CGWindowID>)
    }

    /// 交一次右键，看 App 有什么反应。
    /// 菜单：辅助功能里图标下面（或者旁边）挂出一个菜单。弹的是窗口：这个 App 多出新窗口。
    /// 菜单本身也是个窗口（弹出菜单层级），可能比辅助功能里的菜单先出来，那种接着等
    private func deliver(_ route: DirectClick.Route, to item: MenuBarItem, pids: Set<pid_t>) async -> Reaction {
        let baseline = await InterfaceWatcher.windows(of: pids)
        log.info("\(item.id, privacy: .public) 右键直接交给 App")
        await DirectClick.rightClick(route, pid: item.pid)
        var opened: Set<CGWindowID> = []
        for _ in 0..<40 {
            if let entries = await MenuMirror.read(item, justOpened: true) { return .menu(entries) }
            opened = await InterfaceWatcher.windows(of: pids).subtracting(baseline)
            if !opened.isEmpty, !Self.containsMenuWindow(opened) { return .windows(opened) }
            try? await Task.sleep(for: .milliseconds(25))
        }
        if Self.containsMenuWindow(opened) { return .unreadableMenu }
        return opened.isEmpty ? .nothing : .windows(opened)
    }

    /// 镜像菜单里选中了一项：再把真实菜单打开一次（屏幕外），按标题找到那一项按下去
    private func choose(_ choice: MirrorChoice, in item: MenuBarItem, route: DirectClick.Route) async {
        // 有的 App（实测 magpie）菜单关掉以后还挂在图标上：不用再打开，直接按。
        // 这时再发一次右键，菜单会在按完以后才弹出来，留在屏幕外
        if let entries = await MenuMirror.read(item, justOpened: true), let target = MenuMirror.find(choice.path, in: entries) {
            let result = await MenuMirror.perform(target.element)
            log.info("转给 \(item.id, privacy: .public) 执行「\(choice.path.joined(separator: " › "), privacy: .public)」（菜单还挂着）：AXError \(result.rawValue)")
            return
        }
        await DirectClick.rightClick(route, pid: item.pid)
        for _ in 0..<40 {
            if let entries = await MenuMirror.read(item, justOpened: true) {
                guard let target = MenuMirror.find(choice.path, in: entries) else {
                    log.error("\(item.id, privacy: .public) 重新打开的菜单里找不到「\(choice.path.joined(separator: " › "), privacy: .public)」")
                    await closeMenu(of: item)
                    return
                }
                let result = await MenuMirror.perform(target.element)
                log.info("转给 \(item.id, privacy: .public) 执行「\(choice.path.joined(separator: " › "), privacy: .public)」：AXError \(result.rawValue)")
                return
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        log.error("\(item.id, privacy: .public) 重新打开菜单没成功")
    }

    /// 关掉屏幕外开着的真实菜单，等它真的关了（开着的菜单会一直接走键盘）。
    /// 看菜单的窗口在不在，不看辅助功能里还读不读得到：有的 App（实测 magpie）菜单关掉以后还挂在图标上，一直读得到
    private func closeMenu(of item: MenuBarItem) async {
        // 菜单先挂到图标上、窗口后出来：没等到窗口就去关，关不着，它随后才弹出来
        for _ in 0..<12 where !Self.hasOpenMenu(item.pid) {
            try? await Task.sleep(for: .milliseconds(25))
        }
        // 没等到窗口也关一次：没开着的菜单，关它没有影响
        for attempt in 0..<3 {
            guard attempt == 0 || Self.hasOpenMenu(item.pid), await MenuMirror.cancel(item) else { return }
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(25))
                if !Self.hasOpenMenu(item.pid) { return }
            }
            log.error("\(item.id, privacy: .public) 菜单没关上（第 \(attempt + 1) 次）")
        }
    }

    /// 这个 App 有菜单开着
    private static func hasOpenMenu(_ pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.contains {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == menuLayer
        }
    }

    /// 这些窗口里至少有一个看得见（在某块屏幕上，不是 1×1 的占位窗口）
    private static func isOnScreen(_ windows: Set<CGWindowID>) -> Bool {
        let screens = StatusBarRows.activeScreens()
        return InterfaceWatcher.placements(of: windows).values.contains { placement in
            placement.frame.width > 8 && screens.contains { $0.intersects(placement.frame) }
        }
    }

    /// 这些窗口里有弹出菜单（NSMenu 开着时的窗口在弹出菜单层级）
    private static func containsMenuWindow(_ windows: Set<CGWindowID>) -> Bool {
        guard !windows.isEmpty, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.contains { info in
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return false }
            return windows.contains(number) && (info[kCGWindowLayer as String] as? Int) == menuLayer
        }
    }

    /// 右键弹出的是窗口：和左键一样挪到岛下面，等它关掉
    private func relocate(_ opened: Set<CGWindowID>, of item: MenuBarItem, itemFrame: CGRect, model: NotchViewModel,
                          anchor: CGRect, pids: Set<pid_t>) async {
        let bars = PopupRelocator.menuBars()
        let destination = PopupRelocator.Destination(under: anchor, of: model)
        // 图标所在的那一行：窗口服务器给的图标位置在哪块屏幕的菜单栏高度上。
        // 屏幕顶边对齐时光看高度分不出来（图标还可能在屏幕外），看活动行在哪块屏幕上
        let candidates = bars.filter { abs(itemFrame.midY - $0.screen.minY) < 45 }
        var bar = candidates.first
        if candidates.count > 1, let active = await activeBar(in: candidates) { bar = active }
        var moved = false
        if let destination, let bar {
            moved = await PopupRelocator.relocate(opened, of: item.element, pid: item.pid, anchoredTo: itemFrame,
                                                  in: bar, to: destination)
        }
        // 滑到岛背后的图标可以藏回去了，弹窗留在原地
        if isSlidBehindIsland { MenuBarHider.shared.endTemporaryReveal() }
        log.info("\(item.id, privacy: .public) 右键弹出的窗口\(moved ? "已挪到岛下面" : "挪不动，留在原处", privacy: .public)")
        watchedItemID = item.id
        defer { watchedItemID = nil }
        if moved {
            model.menuDidOpen(item.id)
        } else {
            model.menuDidClose(choseItem: false)
            ScreenManager.shared.collapseAll()
        }
        await InterfaceWatcher.waitUntilClosed(pids: pids, opened: opened)
        if moved { model.menuDidClose(choseItem: false) }
    }

    // MARK: - 退路：点一下真实图标，弹出的窗口挪到岛下面

    /// 藏着的图标先滑到展开的岛背后再点，弹窗自己就开在岛下面。
    /// 不能在屏幕外点开再挪：有的弹窗挪不动（SwiftUI 的 MenuBarExtra 窗口，改位置回成功却不动），
    /// 会留在屏幕外看不见；挪得动的气泡也要从屏幕外飞进来，半秒才停稳。
    private func openInMenuBar(_ item: MenuBarItem, button: Button, alwaysHidden: Bool,
                               model: NotchViewModel, anchor: CGRect) async {
        await MenuBarItemMover.shared.waitUntilIdle()
        let scanner = HiddenItemsStore.shared.scanner
        let destination = PopupRelocator.Destination(under: anchor, of: model)
        let bars = PopupRelocator.menuBars()
        let (activeBar, activated) = await activateMenuBar(at: destination, in: bars)
        // 刚切过活动行时图标还在挪，读早了会把滑得到屏幕上的当成滑不到
        let measured = activated ? await settledFrame(of: item) : await scanner.frame(of: item.element)
        guard let itemFrame = measured else {
            log.error("\(item.id, privacy: .public) 读不到位置，放弃")
            ScreenManager.shared.collapseAll()
            return
        }
        let pids = Self.relatedProcesses(of: item)

        // 藏着的先让它到屏幕上来
        let follow = { (frame: CGRect) in
            await self.clickAndFollow(item, button, at: frame, pids: pids, model: model,
                                      activeBar: activeBar, destination: destination)
        }
        if !MenuBarHider.hidesByOverflow, !Self.isSystemItem(item), !bars.contains(where: { $0.holds(itemFrame) }) {
            await withItemOnScreen(item, alwaysHidden: alwaysHidden, from: itemFrame, model: model, anchor: anchor, follow)
        } else {
            await follow(itemFrame)
        }
    }

    /// 点一下图标，弹出来的窗口挪到岛下面，等它关掉
    private func clickAndFollow(_ item: MenuBarItem, _ button: Button, at itemFrame: CGRect, pids: Set<pid_t>,
                                model: NotchViewModel, activeBar: PopupRelocator.MenuBar?,
                                destination: PopupRelocator.Destination?) async {
        let baseline = await InterfaceWatcher.windows(of: pids)
        await click(item, button, at: itemFrame)
        watchedItemID = item.id
        defer { watchedItemID = nil }

        // 弹窗一般 0.1～0.3 秒就出来。半秒还没有：多半只是切换状态 / 唤起主窗口
        var opened = await InterfaceWatcher.waitUntilOpened(pids: pids, baseline: baseline, timeout: .milliseconds(500))
        var moved = false
        if !opened.isEmpty, let destination, let activeBar {
            moved = await PopupRelocator.relocate(opened, of: item.element, pid: item.pid, anchoredTo: itemFrame, in: activeBar, to: destination)
        }

        // 弹窗已经开好了（或者根本不弹窗），滑到岛背后的图标藏回去：弹窗留在原地，不跟着走
        if isSlidBehindIsland { MenuBarHider.shared.endTemporaryReveal() }
        if !MenuBarHider.hidesByOverflow, !moved, !opened.isEmpty {
            // 有的 App 先放一个 1×1 的占位窗口，真正的弹窗晚一点才出来
            for _ in 0..<10 where !Self.isOnScreen(opened) {
                try? await Task.sleep(for: .milliseconds(40))
                opened.formUnion(await InterfaceWatcher.windows(of: pids).subtracting(baseline))
            }
        }
        if !MenuBarHider.hidesByOverflow, !moved, !opened.isEmpty, !Self.isOnScreen(opened) {
            // 还是开在了看不见的地方（图标没能到屏幕上来）：再点一下关掉，不留一个看不见的弹窗在那里
            log.error("\(item.id, privacy: .public) 的弹窗开在屏幕外，关掉")
            await click(item, button, at: itemFrame)
            opened = []
        }
        if !opened.isEmpty {
            let outcome = moved ? "已挪到岛下面" : "挪不动，留在原处"
            log.info("\(item.id, privacy: .public) 的弹窗\(outcome, privacy: .public)")
        }

        if moved {
            // 和镜像菜单一样：岛保持展开、图标保持高亮，直到弹窗关闭
            model.menuDidOpen(item.id)
        } else {
            if model.openMenuItemID == item.id { model.menuDidClose(choseItem: false) }
            ScreenManager.shared.collapseAll()
        }
        if opened.isEmpty {
            opened = await InterfaceWatcher.waitUntilOpened(pids: pids, baseline: baseline, timeout: .seconds(1))
        }
        if !opened.isEmpty {
            await InterfaceWatcher.waitUntilClosed(pids: pids, opened: opened)
        }
        if moved { model.menuDidClose(choseItem: false) }
    }

    /// 图标正滑在岛背后（见 slideBehindIsland），弹窗开好以后要藏回去
    private var isSlidBehindIsland = false

    /// 让藏着的图标到屏幕上来，做完 `body` 再回去。先试着整排滑到岛背后；
    /// 屏幕窄、图标多，滑到底它还在屏幕外时，只把它一个借到常显的图标中间（那里也在岛背后）
    /// - Parameter body: 参数是图标现在的位置
    private func withItemOnScreen(_ item: MenuBarItem, alwaysHidden: Bool, from frame: CGRect, model: NotchViewModel,
                                  anchor: CGRect, _ body: (CGRect) async -> Void) async {
        // 这期间岛不能收，不然就露馅了
        model.menuDidOpen(item.id)
        if let slid = await slideBehindIsland(item, alwaysHidden: alwaysHidden, from: frame, model: model, anchor: anchor) {
            isSlidBehindIsland = true
            await body(slid)
            isSlidBehindIsland = false
            MenuBarHider.shared.endTemporaryReveal()
            return
        }
        MenuBarHider.shared.endTemporaryReveal()
        let borrowed: Bool? = await MenuBarItemMover.shared.borrow(item.id, coveredTo: Self.rightEdge(of: model)) { window in
            await body(window.frame)
            return true
        }
        // 也借不出来：在屏幕外点，弹窗开在看不见的地方时会关掉
        if borrowed == nil { await body(frame) }
    }

    /// 展开的岛盖到哪（CG x）
    private static func rightEdge(of model: NotchViewModel) -> CGFloat {
        model.geometry.notchRect.midX + model.layout.expanded.width / 2
    }

    /// 把藏着的图标滑到展开的岛背后，尽量停在岛上被点的那个图标正后面，等它停稳。
    /// 藏着的图标停在哪由分隔符伸多长决定，缩短分隔符它们就整排滑回来；岛在菜单栏上面一层，正好盖住。
    /// 用完调用 MenuBarHider.endTemporaryReveal
    /// - Returns: 图标停下来的位置；滑不到屏幕上时为 nil
    private func slideBehindIsland(_ item: MenuBarItem, alwaysHidden: Bool, from frame: CGRect,
                                   model: NotchViewModel, anchor: CGRect) async -> CGRect? {
        let hider = MenuBarHider.shared
        let target = PopupRelocator.Destination(under: anchor, of: model)?.midX ?? model.geometry.notchRect.midX
        // 分隔符缩到最短时停在这里；比岛上的图标靠右，就少缩一点
        let nearest = frame.midX + hider.revealShift(at: frame.midX, includingAlwaysHidden: alwaysHidden)
        let screen = model.geometry.cgScreenFrame
        guard nearest - frame.width / 2 >= screen.minX else {
            log.info("\(item.id, privacy: .public) 滑到底也在屏幕外（x=\(Int(nearest))），不滑")
            return nil
        }
        let stretch = max(nearest - target, 0)
        hider.beginTemporaryReveal(includingAlwaysHidden: alwaysHidden, stretch: stretch)
        let start = ContinuousClock.now
        var last: CGRect?
        while ContinuousClock.now - start < .milliseconds(800) {
            try? await Task.sleep(for: .milliseconds(15))
            guard let now = await HiddenItemsStore.shared.scanner.frame(of: item.element) else { return nil }
            // 停稳：到了算好的位置，或者连着两次一样（中间有图标宽度变了，会差一点）
            if now.minX >= screen.minX, now.maxX <= screen.maxX, now == last || abs(now.midX - nearest + stretch) < 2 {
                log.info("\(item.id, privacy: .public) 滑到岛背后 x=\(Int(now.midX))（岛上 \(Int(target))），\((ContinuousClock.now - start).description, privacy: .public)")
                return now
            }
            last = now
        }
        log.error("\(item.id, privacy: .public) 没能滑到岛背后，现在在 x=\(Int(last?.midX ?? 0))")
        return nil
    }

    /// 切换活动行以后，等图标的位置变成真的（最多约 0.8 秒）。
    /// 头 0.3 秒辅助功能报的是临时停放的位置：藏着的图标全都紧贴在屏幕左边外面，连读几次都不变，看着像停稳了。
    /// 窗口服务器的位置是真的，两边对上才算；没有图标窗口可对时，连着三次一样就算
    private func settledFrame(of item: MenuBarItem) async -> CGRect? {
        var last: CGRect?
        var same = 0
        for _ in 0..<20 {
            let now = await HiddenItemsStore.shared.scanner.frame(of: item.element)
            same = now != nil && now == last ? same + 1 : 0
            last = now ?? last
            let rows = StatusBarRows.current()
            if rows.windows.isEmpty {
                if same == 2 { break }
            } else if let now, let window = Self.window(of: item, at: now, in: rows), abs(window.frame.midX - now.midX) < 10 {
                break
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return last
    }

    /// 点一下真实图标。
    ///
    /// 平时用辅助功能的"按下"：让按钮执行它自己的动作，多数 App 都认。
    /// 有两种情况改成往图标的窗口发一次定向点击（光标点完放回原处，图标在屏幕外也收得到），由控制中心当成用户的点击转给 App：
    /// - 右键：辅助功能只有"按下"，没有右键（#8 的 QQ：右键菜单是 App 收到右键以后才弹的）；
    /// - Tauri 的托盘图标：自己接鼠标事件，"按下"回成功却什么也不做（#8 的 CC Switch）。
    /// 其余的左键不发定向点击：有的 App 对它和对"按下"反应不一样（实测 pap.er：定向点击以后面板没出来）。
    /// 系统图标、找不到窗口的（macOS 27 上没有单个图标的窗口）只能"按下"，右键也只好当左键按
    private func click(_ item: MenuBarItem, _ button: Button, at frame: CGRect) async {
        let viaEvents = button == .right ? true : await usesTrayIcon(item)
        let rows = StatusBarRows.current()
        if viaEvents, !Self.isSystemItem(item), let window = Self.window(of: item, at: frame, in: rows) {
            log.debug("\(item.id, privacy: .public) 定向\(button == .right ? "右键" : "左键", privacy: .public)点击窗口 \(window.id) \(String(describing: window.frame), privacy: .public)")
            await Self.postClick(button, at: window.frame.center, window: window.id, pid: window.ownerPID)
            return
        }
        // 有的图标自己接鼠标事件（实测 Neat Download Manager），辅助功能里列着"按下"却回"不支持"：也改发定向点击
        let result = await HiddenItemsStore.shared.scanner.press(item.element)
        guard result == .actionUnsupported else { return }
        guard let window = Self.window(of: item, at: frame, in: rows) else {
            log.error("\(item.id, privacy: .public) 不支持辅助功能的按下，也找不到它的窗口")
            return
        }
        log.info("\(item.id, privacy: .public) 不支持辅助功能的按下，改发定向点击")
        await Self.postClick(.left, at: window.frame.center, window: window.id, pid: window.ownerPID)
    }

    /// 系统图标（控制中心、时钟这些）：辅助功能的按下一直好用，不发鼠标事件
    private static func isSystemItem(_ item: MenuBarItem) -> Bool {
        item.bundleID?.hasPrefix("com.apple.") ?? false
    }

    /// 查过的可执行文件：是不是用 Tauri 的托盘图标
    private var trayIconExecutables: [String: Bool] = [:]

    /// Tauri（tray-icon）的托盘图标在按钮上盖一层自己接鼠标事件的视图，按钮本身没有动作。
    /// 这层视图的类名是 TaoTrayTarget，看 App 的可执行文件里有没有这个名字（每个 App 只查一次）
    private func usesTrayIcon(_ item: MenuBarItem) async -> Bool {
        guard !Self.isSystemItem(item),
              let url = NSRunningApplication(processIdentifier: item.pid)?.executableURL
        else { return false }
        if let known = trayIconExecutables[url.path] { return known }
        let found = await Self.file(at: url, contains: "TaoTrayTarget")
        trayIconExecutables[url.path] = found
        if found { log.info("\(item.id, privacy: .public) 是 Tauri 的托盘图标，改发定向点击") }
        return found
    }

    @concurrent
    private static func file(at url: URL, contains marker: String) async -> Bool {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        let needle = Array(marker.utf8)
        return data.withUnsafeBytes { bytes in
            needle.withUnsafeBytes { memmem(bytes.baseAddress, bytes.count, $0.baseAddress, $0.count) != nil }
        }
    }

    /// 图标现在所在的窗口。优先用扫描时认准的窗口（岛上的图标就是从它截的），按窗口服务器的实时位置点：
    /// 刚露出来时辅助功能报告的位置会晚一拍，按它去找可能点到旁边的图标上
    private static func window(of item: MenuBarItem, at frame: CGRect, in rows: StatusBarRows) -> StatusBarRows.Window? {
        let known = item.windowID ?? HiddenItemsStore.shared.itemWindows[item.id]
        if let known, let window = rows.windows.first(where: { $0.id == known && $0.frame.width < 1000 }) {
            // 多屏时每块屏幕都有一份，点活动行（辅助功能报告的那一行）里的。顶边对齐的屏幕高度一样，再按横向取最近的
            let sameRow = abs(window.frame.midY - frame.midY) < window.frame.height / 2
            let top = sameRow ? window.frame.minY : frame.minY
            let copies = (sameRow ? [window] : [])
                + rows.screens.compactMap { rows.counterpart(of: window, on: $0, rowTop: top) }
            if let nearest = copies.min(by: { abs($0.frame.midX - frame.midX) < abs($1.frame.midX - frame.midX) }) {
                return nearest
            }
        }
        return rows.window(containing: frame.center)
    }

    /// 图标所在的进程，加上同一个 App 的其他进程：有的 App 图标挂在辅助进程上，弹窗却是主进程开的
    /// （飞书：com.electron.lark.helper 的图标，com.electron.lark 的弹窗）。按 bundle ID 的前缀关系认
    private static func relatedProcesses(of item: MenuBarItem) -> Set<pid_t> {
        var pids: Set<pid_t> = [item.pid]
        guard let bundleID = item.bundleID, !bundleID.hasPrefix("com.apple.") else { return pids }
        for app in NSWorkspace.shared.runningApplications {
            guard let other = app.bundleIdentifier else { continue }
            if other.hasPrefix(bundleID + ".") || bundleID.hasPrefix(other + ".") {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    // MARK: - 多屏：切换活动菜单栏

    /// 活动的那一行菜单栏在哪块屏幕上：时钟永远在屏幕上，它报告的位置在哪一行，哪一行就是活动行
    private func activeBar(in bars: [PopupRelocator.MenuBar]) async -> PopupRelocator.MenuBar? {
        let store = HiddenItemsStore.shared
        guard let clock = store.allItems.first(where: { $0.id.hasSuffix("|com.apple.menuextra.clock") })?.source.element,
              let frame = await store.scanner.frame(of: clock)
        else { return nil }
        return bars.first { $0.holds(frame) }
    }

    /// 多屏时图标的位置、点开的位置都跟着活动的那一行菜单栏走：活动行不在岛所在的屏幕上，就先切过来
    /// （跨屏挪过来的系统面板不显示，只能让它一开始就弹在这块屏幕上）
    /// - Returns: 现在活动的那一行，以及有没有切过（刚切过的话图标还在挪，位置要等一等）
    private func activateMenuBar(at destination: PopupRelocator.Destination?, in bars: [PopupRelocator.MenuBar]) async
        -> (bar: PopupRelocator.MenuBar?, activated: Bool) {
        let home = bars.first { $0.screen == destination?.screen }
        guard bars.count > 1, let home else { return (home, false) }
        var active: PopupRelocator.MenuBar? = home
        var activated = false
        for _ in 0..<25 {
            guard let bar = await activeBar(in: bars) else { break }
            active = bar
            if bar.screen == home.screen { break }
            if !activated {
                activated = true
                guard await activateMenuBar(of: home) else {
                    log.error("活动菜单栏在另一块屏幕上，找不到岛民的开关，切不过来")
                    break
                }
                log.info("活动菜单栏在另一块屏幕上，先切到岛所在的屏幕")
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return (active, activated)
    }

    /// 让某块屏幕的菜单栏变成活动行：往那一行里岛民自己的开关图标发一次定向点击（不动光标）。
    /// 实测（macOS 26.7）：点非活动行里的状态栏图标，系统只是把那一行变成活动行，点击本身不会送到图标；
    /// 大约一秒内没有菜单 / 弹窗打开就又切回去。保险起见这期间开关忽略点击。
    private func activateMenuBar(of bar: PopupRelocator.MenuBar) async -> Bool {
        guard let window = MenuBarHider.shared.toggleWindow(on: bar.screen) else { return false }
        MenuBarHider.shared.ignoreToggleClicks(for: 0.6)
        await Self.postClick(.left, at: window.frame.center, window: window.id, pid: window.ownerPID)
        return true
    }

    private nonisolated static let eventQueue = DispatchQueue(label: "com.kadaliao.islander.click", qos: .userInteractive)

    /// 往图标的窗口发一次定向点击，由控制中心当成用户的点击转给 App
    /// - Parameter byPosition: 只指定控制中心，由它按位置找图标（只能点屏幕上的）；否则指名发给图标的窗口（屏幕外也点得到）。
    ///   默认右键按位置，其余的指名
    nonisolated static func postClick(_ button: Button, at point: CGPoint, window: CGWindowID, pid: pid_t,
                                      byPosition: Bool? = nil) async {
        let byPosition = byPosition ?? (button == .right)
        let post: @Sendable () async -> Void = {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                eventQueue.async {
                    postClickNow(button, at: point, window: window, pid: pid, byPosition: byPosition)
                    continuation.resume()
                }
            }
        }
        // 用户的指针这时就在岛上，岛收着点击；按位置的点击会落在岛上，到不了背后的图标
        if byPosition {
            await ScreenManager.shared.lettingClicksThrough(post)
        } else {
            await post()
        }
    }

    private nonisolated static func postClickNow(_ button: Button, at point: CGPoint, window: CGWindowID, pid: pid_t,
                                                 byPosition: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        // 发完事件以后系统默认压住真实鼠标 0.25 秒：用户点完接着移鼠标，光标会卡一下
        source?.localEventsSuppressionInterval = 0
        let permitted: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        source?.setLocalEventsFilterDuringSuppressionState(permitted, state: .eventSuppressionStateSuppressionInterval)
        source?.setLocalEventsFilterDuringSuppressionState(permitted, state: .eventSuppressionStateRemoteMouseDrag)
        let saved = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        defer {
            if let saved { CGWarpMouseCursorPosition(saved) }
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        let types: [CGEventType] = switch button {
        case .left: [.leftMouseDown, .leftMouseUp]
        case .right: [.rightMouseDown, .rightMouseUp]
        case .middle: [.otherMouseDown, .otherMouseUp]
        }
        for type in types {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                mouseButton: button == .right ? .right : button == .middle ? .center : .left)
            // 单击：Electron 只认 clickCount 为 1 的点击
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            // 不带用户正按着的修饰键（按住 ⌥ 打开的岛），和辅助功能的按下一样
            event?.flags = .maskNonCoalesced
            event?.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
            // 记号：DirectClick 的事件开关凭它认出岛民自己的点击
            event?.setIntegerValueField(.eventSourceUserData, value: DirectClick.marker)
            // 按位置的只指定进程，由控制中心按位置找图标（所以只能点屏幕上的）。右键都这样发：
            // 实测（macOS 26.7）带上窗口编号的右键有时整个被丢掉，图标在屏幕上也一样；不带就总能送到
            if !byPosition {
                event?.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
                event?.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
                // 0x33 是事件里的窗口编号字段（没有公开名字）：靠它，屏幕外的图标也点得到
                if let field = CGEventField(rawValue: 0x33) { event?.setIntegerValueField(field, value: Int64(window)) }
            }
            event?.post(tap: .cgSessionEventTap)
            usleep(60_000)
        }
    }
}
