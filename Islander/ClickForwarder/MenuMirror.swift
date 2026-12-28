import AppKit
import ApplicationServices
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "mirror")

/// 通过辅助功能读出的一个菜单项
struct MirroredMenuItem: Sendable {
    let title: String
    let isSeparator: Bool
    let isEnabled: Bool
    let isChecked: Bool
    let keyEquivalent: String
    /// 辅助功能的修饰键位：bit0 Shift、bit1 Option、bit2 Control、bit3 不含 Command
    let axModifiers: Int
    let submenu: [MirroredMenuItem]
    /// 按住 ⌥ 等修饰键时顶替上一项的变体，平时不显示
    var isAlternate = false
    /// 选中以后"按下"谁：菜单项自己，或者嵌在它里面的开关、按钮
    let element: AXRef
}

/// "镜像菜单"：读出菜单栏图标的菜单（不需要打开它），由岛民在岛上被点的图标正下方弹出一份同样的菜单，
/// 用户选中某项后，对真实菜单里对应的那一项执行辅助功能"按下"。
///
/// 实测（macOS 26.7）：多数 App 的菜单不打开也能完整读到，对没打开的菜单项"按下"会照常执行。
/// 有的菜单项里嵌着控件（实测 Tailscale 的总开关）：按菜单项没反应，要按里面的控件，同样不用打开菜单。
/// 读不到菜单的（弹自己小窗口的 App，如微信）返回 nil，由调用方改用别的办法打开。
enum MenuMirror {
    /// - Parameter justOpened: 刚让 App 弹出菜单：连它临时弹在图标旁边的也算。平时不算，
    ///   那种菜单关掉以后还会留在辅助功能里（实测 Neat Download Manager），左键点图标时会被当成它的菜单
    @concurrent
    static func read(_ item: MenuBarItem, justOpened: Bool = false) async -> [MirroredMenuItem]? {
        let element = item.element.element
        AXUIElementSetMessagingTimeout(element, 0.3)
        guard let menu = menu(of: element, justOpened: justOpened) else { return nil }
        let items = readItems(menu, depth: 0)
        return items.contains(where: { !$0.isSeparator }) ? items : nil
    }

    /// 图标的菜单：挂在图标下面（NSStatusItem.menu），或者 App 收到点击才临时弹出来的，
    /// 那种和图标并排挂在菜单栏下面（实测 macOS 26.7）
    private static func menu(of element: AXUIElement, justOpened: Bool) -> AXUIElement? {
        func first(in parent: AXUIElement) -> AXUIElement? {
            AX.elements(parent, kAXChildrenAttribute).first { AX.string($0, kAXRoleAttribute) == kAXMenuRole }
        }
        if let menu = first(in: element) { return menu }
        guard justOpened, let bar = AX.element(element, kAXParentAttribute) else { return nil }
        return first(in: bar)
    }

    private static func readItems(_ menu: AXUIElement, depth: Int) -> [MirroredMenuItem] {
        var items: [MirroredMenuItem] = []
        for element in AX.elements(menu, kAXChildrenAttribute).prefix(200) {
            let title = AX.string(element, kAXTitleAttribute) ?? ""
            let enabled = AX.bool(element, kAXEnabledAttribute) ?? true
            let children = AX.elements(element, kAXChildrenAttribute)
            var submenu: [MirroredMenuItem] = []
            if depth < 3, let child = children.first(where: { AX.string($0, kAXRoleAttribute) == kAXMenuRole }) {
                submenu = readItems(child, depth: depth + 1)
            }
            if submenu.isEmpty, enabled, !children.isEmpty {
                let controls = controls(in: element, itemTitle: title)
                if !controls.isEmpty {
                    items += controls
                    continue
                }
            }
            if title.isEmpty && submenu.isEmpty {
                // 没有标题：灰的是分隔线；能点的是画不出来的自定义视图（滑块、图表等），跳过
                guard !enabled else { continue }
                items.append(MirroredMenuItem(title: "", isSeparator: true, isEnabled: false, isChecked: false,
                                              keyEquivalent: "", axModifiers: 0, submenu: [], element: AXRef(element: element)))
                continue
            }
            let key = AX.string(element, kAXMenuItemCmdCharAttribute) ?? ""
            let modifiers = AX.int(element, kAXMenuItemCmdModifiersAttribute) ?? 0
            // 没有快捷键却带着 ⇧⌥⌃：只有顶替上一项的变体才会这样（辅助功能不直接说它是变体）
            let isAlternate = key.isEmpty && modifiers & 7 != 0
                && items.last.map { !$0.isSeparator && $0.keyEquivalent.isEmpty && $0.axModifiers != modifiers } ?? false
            items.append(MirroredMenuItem(
                title: title,
                isSeparator: false,
                isEnabled: enabled,
                isChecked: !(AX.string(element, kAXMenuItemMarkCharAttribute) ?? "").isEmpty,
                keyEquivalent: key,
                axModifiers: modifiers,
                submenu: submenu,
                isAlternate: isAlternate,
                element: AXRef(element: element)
            ))
        }
        return items
    }

    /// 嵌在菜单项里的开关、按钮，每个当成一项。只有一个时用菜单项的标题，没有标题就用旁边的文字
    private static func controls(in item: AXUIElement, itemTitle: String) -> [MirroredMenuItem] {
        var found: [AXUIElement] = []
        var texts: [String] = []
        var queue = AX.elements(item, kAXChildrenAttribute).map { ($0, 0) }
        while !queue.isEmpty, found.count < 20 {
            let (element, depth) = queue.removeFirst()
            switch AX.string(element, kAXRoleAttribute) {
            case kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole:
                found.append(element)
            case kAXStaticTextRole:
                if let text = AX.string(element, kAXValueAttribute) ?? AX.string(element, kAXTitleAttribute) { texts.append(text) }
            default:
                if depth < 4 { queue += AX.elements(element, kAXChildrenAttribute).map { ($0, depth + 1) } }
            }
        }
        return found.compactMap { control in
            let own = AX.string(control, kAXTitleAttribute) ?? AX.string(control, kAXDescriptionAttribute)
            let single = itemTitle.isEmpty ? own ?? texts.first : itemTitle
            guard let title = found.count == 1 ? single : own else { return nil }
            return MirroredMenuItem(
                title: title,
                isSeparator: false,
                isEnabled: AX.bool(control, kAXEnabledAttribute) ?? true,
                isChecked: AX.int(control, kAXValueAttribute) == 1,
                keyEquivalent: "",
                axModifiers: 8,
                submenu: [],
                element: AXRef(element: control)
            )
        }
    }

    /// 对真实菜单里的那一项执行"按下"
    @concurrent
    static func perform(_ ref: AXRef) async -> AXError {
        AXUIElementSetMessagingTimeout(ref.element, 1.0)
        return AXUIElementPerformAction(ref.element, kAXPressAction as CFString)
    }

    /// 关掉图标下正开着的菜单（右键临时弹出来的那种）。返回 false 表示没有开着的菜单
    @concurrent
    static func cancel(_ item: MenuBarItem) async -> Bool {
        let element = item.element.element
        AXUIElementSetMessagingTimeout(element, 0.5)
        guard let menu = menu(of: element, justOpened: true) else { return false }
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        return true
    }

    /// 按标题一层层找：路径是从最外层到这一项的标题
    static func find(_ path: [String], in items: [MirroredMenuItem]) -> MirroredMenuItem? {
        guard let first = path.first, let match = items.first(where: { !$0.isSeparator && $0.title == first }) else {
            return nil
        }
        return path.count == 1 ? match : find(Array(path.dropFirst()), in: match.submenu)
    }
}

/// 在镜像菜单里选中的一项：真实菜单里对应的元素，和从最外层到它的标题（真实菜单关掉又重开后元素失效，按标题再找）
struct MirrorChoice {
    let element: AXRef
    let path: [String]
}

/// 把镜像菜单画成 NSMenu，弹在指定位置，返回用户选中的那一项
@MainActor
final class MirrorMenuPresenter: NSObject {
    private final class Box: NSObject {
        let choice: MirrorChoice
        init(_ choice: MirrorChoice) { self.choice = choice }
    }

    private var chosen: MirrorChoice?

    /// 弹出菜单并等它关闭（NSMenu 的弹出是模态的，期间主线程在菜单的事件循环里）
    /// - Parameter point: 菜单左上角，`view` 的坐标系
    func popUp(_ items: [MirroredMenuItem], at point: NSPoint, in view: NSView, style: IslandStyle) -> MirrorChoice? {
        chosen = nil
        let menu = makeMenu(items, path: [])
        menu.appearance = NSAppearance(named: style == .light ? .aqua : .darkAqua)
        menu.popUp(positioning: nil, at: point, in: view)
        return chosen
    }

    private func makeMenu(_ items: [MirroredMenuItem], path: [String]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            if item.isSeparator {
                // 开头、结尾、连续的分隔线不要
                if menu.items.last.map({ !$0.isSeparatorItem }) ?? false {
                    menu.addItem(.separator())
                }
                continue
            }
            let entry = NSMenuItem(title: item.title,
                                   action: item.submenu.isEmpty ? #selector(choose(_:)) : nil,
                                   keyEquivalent: item.keyEquivalent.lowercased())
            entry.keyEquivalentModifierMask = Self.modifiers(item.axModifiers)
            entry.isAlternate = item.isAlternate
            entry.target = self
            entry.isEnabled = item.isEnabled
            entry.state = item.isChecked ? .on : .off
            entry.representedObject = Box(MirrorChoice(element: item.element, path: path + [item.title]))
            if !item.submenu.isEmpty {
                entry.submenu = makeMenu(item.submenu, path: path + [item.title])
            }
            menu.addItem(entry)
        }
        while menu.items.last?.isSeparatorItem == true {
            menu.removeItem(at: menu.items.count - 1)
        }
        return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
        chosen = (sender.representedObject as? Box)?.choice
        log.info("选中镜像菜单项「\(sender.title, privacy: .public)」")
    }

    private static func modifiers(_ ax: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if ax & 8 == 0 { flags.insert(.command) }
        if ax & 1 != 0 { flags.insert(.shift) }
        if ax & 2 != 0 { flags.insert(.option) }
        if ax & 4 != 0 { flags.insert(.control) }
        return flags
    }
}
