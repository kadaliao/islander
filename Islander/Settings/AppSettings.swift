import AppKit
import Observation
import ServiceManagement
import os

private let log = Logger(subsystem: "com.kadaliao.islander", category: "settings")

/// 设置窗口里"通用""灵动岛"两页的开关。手感参数在 TuningStore，图标相关在 HiddenItemsStore。
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum IslandAppearance: String, CaseIterable, Identifiable {
        /// 跟随菜单栏：深色菜单栏上是黑色的岛，浅色菜单栏上是毛玻璃
        case automatic
        case dark
        case light

        var id: String { rawValue }

        var title: String {
            switch self {
            case .automatic: "跟随菜单栏"
            case .dark: "总是深色"
            case .light: "总是浅色"
            }
        }

        var fixedStyle: IslandStyle? {
            switch self {
            case .automatic: nil
            case .dark: .dark
            case .light: .light
            }
        }
    }

    private enum Key {
        static let showInDock = "showInDock"
        static let islandAppearance = "islandAppearance"
        static let showsOnExternalDisplays = "showsOnExternalDisplays"
        static let liveActivities = "liveActivitiesEnabled"
        static let effects = "effectsEnabled"
        static let api = "apiEnabled"
    }

    // MARK: - 实时活动

    /// 岛上显示实时活动（别的 App 放的、岛民自带的）。关掉后岛只管菜单栏图标
    var liveActivitiesEnabled: Bool {
        didSet {
            guard liveActivitiesEnabled != oldValue else { return }
            UserDefaults.standard.set(liveActivitiesEnabled, forKey: Key.liveActivities)
            if !liveActivitiesEnabled { ActivityCenter.shared.removeAll() }
            APIRouter.apply()
            BuiltinActivities.apply()
        }
    }

    /// 发光、流光、彩带这些特效
    var effectsEnabled: Bool {
        didSet { UserDefaults.standard.set(effectsEnabled, forKey: Key.effects) }
    }

    /// 让其他 App 通过本机的套接字往岛上放内容
    var apiEnabled: Bool {
        didSet {
            guard apiEnabled != oldValue else { return }
            UserDefaults.standard.set(apiEnabled, forKey: Key.api)
            APIRouter.apply()
        }
    }

    /// 开着的自带活动（充电提示、下载进度……）
    private(set) var builtinSources: Set<BuiltinSource>
    /// 「日程开始前提醒」开着，但用户没允许岛民读取日历
    var calendarAccessDenied = false

    func isOn(_ source: BuiltinSource) -> Bool {
        builtinSources.contains(source)
    }

    /// 这种自带活动现在该不该工作：实时活动的总开关和它自己的开关都开着
    func isActive(_ source: BuiltinSource) -> Bool {
        liveActivitiesEnabled && builtinSources.contains(source)
    }

    func set(_ source: BuiltinSource, on: Bool) {
        guard builtinSources.contains(source) != on else { return }
        if on { builtinSources.insert(source) } else { builtinSources.remove(source) }
        UserDefaults.standard.set(on, forKey: source.defaultsKey)
        BuiltinActivities.apply()
    }

    /// 现在能不能放特效：用户开着，而且系统没在省电、没开"减弱动态效果"
    var effectsAllowed: Bool {
        effectsEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// 在 Dock 里常驻一个图标：点它打开设置，右键是常用操作
    var showInDock: Bool {
        didSet {
            guard showInDock != oldValue else { return }
            UserDefaults.standard.set(showInDock, forKey: Key.showInDock)
            applyActivationPolicy()
        }
    }

    var islandAppearance: IslandAppearance {
        didSet {
            UserDefaults.standard.set(islandAppearance.rawValue, forKey: Key.islandAppearance)
        }
    }

    /// 没有刘海的外接显示器上也能展开岛（指针移到屏幕顶部中间）
    var showsOnExternalDisplays: Bool {
        didSet {
            guard showsOnExternalDisplays != oldValue else { return }
            UserDefaults.standard.set(showsOnExternalDisplays, forKey: Key.showsOnExternalDisplays)
            ScreenManager.shared.rebuild()
        }
    }

    /// 登录时自动启动（系统"登录项"里的岛民）
    private(set) var launchAtLogin = false
    /// 用户需要去系统设置里批准登录项
    private(set) var launchAtLoginNeedsApproval = false

    private init() {
        var defaults: [String: Any] = [
            Key.showInDock: true, Key.showsOnExternalDisplays: true,
            Key.liveActivities: true, Key.effects: true, Key.api: true,
        ]
        for source in BuiltinSource.allCases { defaults[source.defaultsKey] = source.enabledByDefault }
        UserDefaults.standard.register(defaults: defaults)
        showInDock = UserDefaults.standard.bool(forKey: Key.showInDock)
        showsOnExternalDisplays = UserDefaults.standard.bool(forKey: Key.showsOnExternalDisplays)
        liveActivitiesEnabled = UserDefaults.standard.bool(forKey: Key.liveActivities)
        effectsEnabled = UserDefaults.standard.bool(forKey: Key.effects)
        apiEnabled = UserDefaults.standard.bool(forKey: Key.api)
        builtinSources = Set(BuiltinSource.allCases.filter { UserDefaults.standard.bool(forKey: $0.defaultsKey) })
        islandAppearance = IslandAppearance(
            rawValue: UserDefaults.standard.string(forKey: Key.islandAppearance) ?? ""
        ) ?? .automatic
        refreshLaunchAtLogin()
    }

    // MARK: - Dock

    /// Info.plist 里是 LSUIElement（默认不进 Dock），启动时和切换开关时按设置改
    func applyActivationPolicy() {
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        // 切换策略时系统会把本 App 的窗口一起藏到后面，切完把前台的窗口拉回来
        let visible = NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }
        NSApp.setActivationPolicy(policy)
        if !visible.isEmpty {
            NSApp.activate()
            visible.forEach { $0.orderFrontRegardless() }
            visible.first?.makeKey()
        }
    }

    // MARK: - 登录时启动

    func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        launchAtLoginNeedsApproval = status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log.error("登录项\(enabled ? "注册" : "取消", privacy: .public)失败：\(error.localizedDescription, privacy: .public)")
        }
        refreshLaunchAtLogin()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
