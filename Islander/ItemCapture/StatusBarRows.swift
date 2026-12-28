import AppKit
import CoreGraphics
import Foundation

/// 菜单栏图标窗口按"行"分组：开了"显示器具有单独的空间"时，每块屏幕都有一份菜单栏，
/// 每个图标在每一行里各有一个窗口（macOS 26 上都归 Control Center）。坐标为 CG 全局坐标（原点在主屏左上）。
///
/// 同一时刻只有一行是"活动的"：辅助功能报告的位置、"按下"打开菜单的位置都跟着活动行走，
/// 也只有活动行里的窗口截得到内容（其他行截出来是透明的）。
struct StatusBarRows: Sendable {
    struct Window: Sendable, Equatable {
        let id: CGWindowID
        let frame: CGRect
        let ownerPID: pid_t
        let isOnScreen: Bool
        /// 窗口标题：macOS 26 上是状态栏图标的 autosaveName（"Item-0"、"IslanderSeparator"……）。
        /// 要屏幕录制权限才读得到
        var name: String? = nil
    }

    let windows: [Window]
    /// 读窗口时的各块屏幕
    let screens: [CGRect]

    static func current() -> StatusBarRows {
        let screens = activeScreens()
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return StatusBarRows(windows: [], screens: screens)
        }
        let statusLayer = Int(CGWindowLevelForKey(.statusWindow))
        let windows: [Window] = list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == statusLayer,
                  let number = info[kCGWindowNumber as String] as? NSNumber,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds)
            else { return nil }
            let onScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
            return Window(id: number.uint32Value, frame: frame, ownerPID: pid, isOnScreen: onScreen,
                          name: info[kCGWindowName as String] as? String)
        }
        return StatusBarRows(windows: droppingStaleCopies(windows), screens: screens)
    }

    /// 两块屏幕的菜单栏高度不一样时（带刘海的 33，外接屏 30），同一行里偶尔会留下一整套按另一个高度建的旧窗口：
    /// 系统不画它们，位置也和真的错开，混在一起就数不清图标、对不上位置（实测 macOS 26.7，一屏带刘海一屏不带）。
    /// 某个高度的窗口左右和画着的窗口完全重合、高度却不同，就是旧的；这个高度在这一行一个都没画，就整套不要
    private static func droppingStaleCopies(_ windows: [Window]) -> [Window] {
        struct Kind: Hashable { let top, height: CGFloat }
        struct Slot: Hashable { let top, x, width: CGFloat }
        func kind(_ window: Window) -> Kind { Kind(top: window.frame.minY, height: window.frame.height) }
        func slot(_ window: Window) -> Slot { Slot(top: window.frame.minY, x: window.frame.minX, width: window.frame.width) }
        var drawnHeight: [Slot: CGFloat] = [:]
        for window in windows where window.isOnScreen { drawnHeight[slot(window)] = window.frame.height }
        func isCopy(_ window: Window) -> Bool {
            !window.isOnScreen && drawnHeight[slot(window)].map { $0 != window.frame.height } ?? false
        }
        let stale = Set(windows.filter(isCopy).map(kind)).subtracting(windows.filter(\.isOnScreen).map(kind))
        return windows.filter { !isCopy($0) && !stale.contains(kind($0)) }
    }

    /// 系统这会儿在不在画这个窗口。藏在屏幕外的图标，过一会儿就不画了
    static func isOnScreen(_ id: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
        return list?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// 每块屏幕的位置（CG 全局坐标）。CG 接口在后台线程也能用
    static func activeScreens() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    /// 某一行（菜单栏顶边 y）的所有窗口，从左到右。
    /// 同一位置偶尔有两个完全重叠的窗口（实测内置屏那一行会出现），只留一个，优先留在屏幕上的
    func row(top: CGFloat) -> [Window] {
        var byFrame: [String: Window] = [:]
        for window in windows where abs(window.frame.minY - top) < 1 {
            let key = "\(window.frame)"
            if let existing = byFrame[key], existing.isOnScreen || !window.isOnScreen { continue }
            byFrame[key] = window
        }
        return byFrame.values.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// 菜单栏在这个高度上的屏幕。菜单栏自动收起时图标停在屏幕顶边上方一点，也算
    private func screens(near top: CGFloat) -> [CGRect] {
        screens.filter { abs($0.minY - top) <= 50 }
    }

    /// 某一行里属于某块屏幕的窗口。几块屏幕顶边对齐时它们的菜单栏在同一个 y 上，要靠横向位置分开。
    /// 藏起来的图标被挤到所有屏幕外面，看位置分不出是哪块屏幕的：分隔符的右边缘还在屏幕上，
    /// 从它开始沿着首尾相接的边往左找
    private func row(top: CGFloat, on screen: CGRect) -> [Window] {
        let all = row(top: top)
        func holds(_ screen: CGRect, _ window: Window) -> Bool {
            window.frame.maxX > screen.minX + 1 && window.frame.maxX <= screen.maxX + 1
        }
        let owners = screens(near: top).filter { screen in all.contains { holds(screen, $0) } }
        guard owners.count > 1 else {
            // 只有一块屏幕的：整行都是它的，不用分
            return owners.first.map { $0.contains(screen.center) } ?? true ? all : []
        }
        var result = all.filter { holds(screen, $0) }
        var offscreen = all.filter { window in !owners.contains { holds($0, window) } }
        while let index = offscreen.firstIndex(where: { window in
            result.contains { abs($0.frame.minX - window.frame.maxX) < 1 }
        }) {
            result.append(offscreen.remove(at: index))
        }
        return result
    }

    /// 一行里真正排在菜单栏上的图标窗口，从左到右：从最右边（时钟）开始，沿着首尾相接的边一路往左。
    /// 窗口服务器的位置是实时的，比辅助功能报告的位置可靠。不在这条链上的是还没排好的占位窗口
    /// （实测 (0, 0) 处会挂着岛民自己图标的几个副本）
    func chain(top: CGFloat) -> [Window] {
        let candidates = row(top: top)
        guard var current = candidates.max(by: { $0.frame.minX < $1.frame.minX }) else { return [] }
        var result = [current]
        while let next = candidates.first(where: { window in
            abs(window.frame.maxX - current.frame.minX) < 1 && !result.contains { $0.id == window.id }
        }) {
            result.insert(next, at: 0)
            current = next
        }
        return result
    }

    /// 包含某点的图标窗口（排除隐藏状态下超宽的分隔符）
    func window(containing point: CGPoint) -> Window? {
        windows
            .filter { $0.frame.contains(point) && $0.frame.width < 1000 }
            .min { $0.frame.width < $1.frame.width }
    }

    /// 同一个图标在某块屏幕（CG 全局坐标）的菜单栏里的窗口：各块屏幕上图标顺序相同、右对齐，
    /// 按"从右数第几个"对应，宽度必须一致。本来就在这块屏幕上的原样返回
    /// - Parameter rowTop: 那一行的顶边，默认贴着屏幕顶边；菜单栏自动收起时在屏幕上方一点，要另外给
    func counterpart(of window: Window, on screen: CGRect, rowTop: CGFloat? = nil) -> Window? {
        func isSame(_ other: Window) -> Bool { other.frame == window.frame }
        let targetRow = row(top: rowTop ?? screen.minY, on: screen)
        if targetRow.contains(where: isSame) { return window }
        let top = window.frame.minY
        let homes = screens(near: top)
        let sourceRows = homes.isEmpty ? [row(top: top)] : homes.map { row(top: top, on: $0) }
        // 屏幕顶边对齐、又认不出它是哪块屏幕的：不猜，对错了会点到别的图标上
        guard let sourceRow = sourceRows.first(where: { $0.contains(where: isSame) }) else { return nil }
        // 隐藏状态下超宽的分隔符右边缘远在屏幕外，会把排名带偏，不参与排名
        func ranked(_ row: [Window]) -> [Window] {
            row.filter { $0.frame.width < 1000 }.sorted { $0.frame.maxX > $1.frame.maxX }
        }
        let source = ranked(sourceRow)
        let target = ranked(targetRow)
        guard let rank = source.firstIndex(where: isSame) else { return nil }
        // 偶尔有只出现在某一行的系统图标（比如录屏指示），允许错开一两位
        for offset in [0, -1, 1, -2, 2] {
            let index = rank + offset
            guard target.indices.contains(index) else { continue }
            if abs(target[index].frame.width - window.frame.width) < 1 {
                return target[index]
            }
        }
        return nil
    }
}

extension StatusBarRows {
    /// macOS 27：窗口服务器里没有单个图标的窗口了，MenuBarAgent 把整条菜单栏的图标画在和屏幕一样宽的窗口里
    /// （主菜单层级、透明底，实测截得到被画出来的图标）。每块屏幕的菜单栏一个（同一位置偶尔有几个，内容一样）
    static func agentBarWindows() -> [Window] {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first,
              let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let pid = agent.processIdentifier
        let layer = Int(CGWindowLevelForKey(.mainMenuWindow))
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == layer,
                  let number = info[kCGWindowNumber as String] as? NSNumber,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.height <= 60
            else { return nil }
            return Window(id: number.uint32Value, frame: frame, ownerPID: pid,
                          isOnScreen: (info[kCGWindowIsOnscreen as String] as? Bool) ?? false)
        }
    }
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
