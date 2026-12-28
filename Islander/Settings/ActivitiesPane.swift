import AppKit
import SwiftUI

/// 设置里的「实时活动」页：总开关、特效、自带的活动、接进来的其他 App、演示
struct ActivitiesPane: View {
    @Bindable private var settings = AppSettings.shared
    private var registry: ClientRegistry { ClientRegistry.shared }
    @State private var copied = false

    private static let docs = URL(string: "https://github.com/kadaliao/islander/blob/main/docs/API.zh-CN.md")!
    private static let calendarPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!

    var body: some View {
        Form {
            Section {
                Toggle("在岛上显示实时活动", isOn: $settings.liveActivitiesEnabled)
                Toggle("特效", isOn: $settings.effectsEnabled)
                    .disabled(!settings.liveActivitiesEnabled)
            } footer: {
                Text("有活动时，刘海两侧会各伸出一小块，放着它的图标和状态；鼠标移上去，展开成卡片。发光、流光、彩带这些特效在低电量模式下、或者系统打开了「减弱动态效果」时自动停用。")
                    .foregroundStyle(.secondary)
            }

            Section("岛民自带") {
                ForEach(BuiltinSource.allCases) { source in
                    Toggle(isOn: Binding(get: { settings.isOn(source) }, set: { settings.set(source, on: $0) })) {
                        Text(source.title)
                        if let detail = source.detail {
                            Text(detail)
                        }
                    }
                    if source == .calendar, settings.isOn(.calendar), settings.calendarAccessDenied {
                        LabeledContent {
                            Button("打开系统设置") { NSWorkspace.shared.open(Self.calendarPrivacy) }
                        } label: {
                            Text("岛民还不能读取日历")
                            Text("在「系统设置 › 隐私与安全性 › 日历」里把岛民设成「完全访问」")
                        }
                    }
                }
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section {
                Toggle("允许其他 App 往岛上放内容", isOn: $settings.apiEnabled)
                ForEach(registry.clients) { client in
                    Toggle(isOn: Binding(get: { client.allowed }, set: { registry.setAllowed(client.id, $0) })) {
                        HStack(spacing: 8) {
                            if let icon = registry.appIcon(client.id) {
                                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                            } else {
                                Image(systemName: "terminal.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(client.name)
                                if client.id != client.name {
                                    Text(client.id).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .contextMenu {
                        Button("从列表里移除") { registry.forget(client.id) }
                    }
                }
                LabeledContent {
                    HStack {
                        Button(copied ? "已拷贝 ✓" : "拷贝命令行路径") { copyCommandLinePath() }
                        Button("接口文档") { NSWorkspace.shared.open(Self.docs) }
                    }
                } label: {
                    Text("接入方式")
                    Text("命令行、Swift 库，或者直接往套接字写 JSON")
                }
            } header: {
                Text("其他 App")
            } footer: {
                Text("其他 App 和脚本通过本机的一个套接字接进来，只有你这个用户能连。它们只给数据（标题、进度、图标……），画由岛民来画；接进来过的 App 会列在上面，可以单独关掉。")
                    .foregroundStyle(.secondary)
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section {
                LabeledContent("活动") {
                    HStack {
                        Button("下载") { ActivityDemo.download() }
                        Button("计时") { ActivityDemo.timer() }
                        Button("录音") { ActivityDemo.recording() }
                        Button("通知") { ActivityDemo.notification() }
                    }
                }
                LabeledContent("持续的特效") {
                    HStack {
                        Button("发光") { ActivityDemo.effect(.glow) }
                        Button("流光") { ActivityDemo.effect(.border) }
                        Button("彩虹") { ActivityDemo.effect(.rainbow) }
                        Button("高光") { ActivityDemo.effect(.shimmer) }
                    }
                }
                LabeledContent("一次性的特效") {
                    HStack {
                        Button("鼓一下") { ActivityDemo.effect(.pulse) }
                        Button("晃一晃") { ActivityDemo.effect(.shake) }
                        Button("彩带") { ActivityDemo.effect(.confetti) }
                    }
                }
                LabeledContent("") {
                    Button("全部收掉") { ActivityDemo.clear() }
                }
            } header: {
                Text("试一试")
            }
            .disabled(!settings.liveActivitiesEnabled)
        }
        .formStyle(.grouped)
        // 用户从系统设置里改完日历的授权回来：不用他再拨一次开关
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            CalendarActivity.shared.recheck()
        }
    }

    private func copyCommandLinePath() {
        let path = Bundle.main.executablePath ?? "/Applications/Islander.app/Contents/MacOS/Islander"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}
