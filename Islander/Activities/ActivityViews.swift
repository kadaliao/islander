import AppKit
import SwiftUI

/// 收起时刘海两侧的内容：左边一样，右边一样，中间空出刘海
struct CompactActivityView: View {
    let activity: LiveActivity
    let layout: NotchLayout
    let style: IslandStyle

    var body: some View {
        // 只读 compact：进度、卡片上才有的文字怎么变，这里都不用重算
        let content = activity.compact
        HStack(spacing: 0) {
            slot(content.leading, content)
                .frame(width: layout.earWidth)
            Color.clear
                .frame(width: layout.notchSize.width)
            slot(content.trailing, content)
                .frame(width: layout.earWidth)
        }
        .frame(height: layout.notchSize.height)
    }

    @ViewBuilder
    private func slot(_ element: SlotElement, _ content: CompactContent) -> some View {
        let ink: Color = style == .light ? .black : .white
        switch element {
        case .icon:
            ActivityIconView(activity: activity, icon: content.icon, tint: content.tint, size: 18, style: style)
                .equatable()
        case .ring:
            IslandIndicator(kind: .ring, tint: content.tint, style: style, source: activity)
                .frame(width: 15, height: 15)
        case .spinner:
            IslandIndicator(kind: .spinner, tint: content.tint, style: style)
                .frame(width: 14, height: 14)
        case .bars:
            IslandIndicator(kind: .bars, tint: content.tint, style: style)
                .frame(width: 16, height: 13)
        case .dot:
            IslandIndicator(kind: .dot, tint: content.tint, style: style)
                .frame(width: 8, height: 8)
        case .timer(let timer):
            ActivityTimerText(timer: timer)
                .font(.system(size: ActivityMetrics.compactFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(content.tint?.color ?? ink.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        case .text(let text):
            Text(text)
                .font(.system(size: ActivityMetrics.compactFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(content.tint?.color ?? ink.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: ActivityMetrics.maxSlotText)
        case .none:
            EmptyView()
        }
    }
}

/// 展开时的一张卡片（横幅里也是它，只是没有底板）：图标、标题、右侧的状态，下面可以有进度条和按钮。
/// 版式是固定的：别的 App 只给数据，画是岛民自己画，所以不管谁接进来，岛的开销都是可预期的
struct ActivityCardView: View {
    let activity: LiveActivity
    let style: IslandStyle
    let model: NotchViewModel
    var isBanner = false
    /// false：只占位置，不读活动的内容（岛收着时展开区是透明的，见 NotchViewModel.cardsAreLive）
    var isLive = true

    var body: some View {
        if isLive {
            card.transition(.identity)
        } else {
            Color.clear
                .frame(width: ActivityMetrics.cardWidth, height: activity.metrics.cardHeight)
                .transition(.identity)
        }
    }

    private var card: some View {
        let content = activity.content
        let ink: Color = style == .light ? .black : .white
        let hovered = !isBanner && model.hoveredItemID == activity.key.string

        return VStack(alignment: .leading, spacing: ActivityMetrics.cardSpacing) {
            HStack(spacing: 10) {
                ActivityIconView(activity: activity, icon: content.icon, tint: content.tint, size: 32, style: style)
                    .equatable()
                VStack(alignment: .leading, spacing: 1) {
                    Text(content.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink.opacity(0.95))
                        .lineLimit(1)
                    if let subtitle = content.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(ink.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                accessory(content, ink: ink)
            }
            .frame(height: ActivityMetrics.cardHeader)

            if content.showsBar {
                IslandIndicator(kind: .bar, tint: content.tint, style: style, source: activity)
                    .frame(height: ActivityMetrics.barHeight)
            }

            if !content.actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(content.actions) { action in
                        Button {
                            ActivityCenter.shared.perform(action, on: activity)
                        } label: {
                            HStack(spacing: 4) {
                                if let symbol = action.symbol {
                                    Image(systemName: symbol)
                                }
                                Text(action.title).lineLimit(1)
                            }
                        }
                        .buttonStyle(ActivityActionButtonStyle(style: style, kind: action.style, tint: content.tint))
                    }
                }
                .frame(height: ActivityMetrics.actionHeight)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, ActivityMetrics.cardPadding)
        .frame(width: ActivityMetrics.cardWidth, height: activity.metrics.cardHeight)
        .background {
            if !isBanner {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ink.opacity((hovered ? 0.12 : 0.07) * (style == .light ? 0.7 : 1)))
            }
        }
        .overlay(alignment: .topLeading) {
            if hovered {
                Button {
                    ActivityCenter.shared.dismiss(activity)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .heavy))
                        .foregroundStyle(style == .light ? Color.white : Color.black)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(ink.opacity(0.85)))
                }
                .buttonStyle(.plain)
                .offset(x: -5, y: -5)
                .help("关闭")
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .contentShape(Rectangle())
        .onTapGesture { ActivityCenter.shared.tap(activity) }
        .modifier(CardFrameReporter(key: isBanner ? nil : activity.key.string, model: model))
    }

    /// 卡片右侧：计时 > 状态文字 > 转圈 > 百分比
    @ViewBuilder
    private func accessory(_ content: ActivityContent, ink: Color) -> some View {
        if let timer = content.timer {
            ActivityTimerText(timer: timer)
                .font(.system(size: 19, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(content.tint?.color ?? ink.opacity(0.95))
                .lineLimit(1)
        } else if let status = content.status, !status.isEmpty {
            Text(status)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ink.opacity(0.7))
                .lineLimit(1)
        } else if content.indeterminate {
            IslandIndicator(kind: .spinner, tint: content.tint, style: style)
                .frame(width: 16, height: 16)
        } else if let progress = content.progress {
            Text("\(Int((progress * 100).rounded()))%")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ink.opacity(0.7))
        }
    }
}

/// 把卡片在岛窗口里的位置报给视图模型：悬停高亮靠全局鼠标位置判断（和图标一样，见 NotchViewModel.hoveredItemID）
private struct CardFrameReporter: ViewModifier {
    let key: String?
    let model: NotchViewModel

    func body(content: Content) -> some View {
        if let key {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.itemFrames[key] = $0 }
                .onDisappear { model.itemFrames[key] = nil }
        } else {
            content
        }
    }
}

/// 活动的图标：SF Symbol、emoji、图片、某个 App 的图标；没给就用放这个活动的 App 的图标
struct ActivityIconView: View, Equatable {
    let icon: ActivityIcon?
    let tint: IslandTint?
    /// 没给图标时用谁的 App 图标
    let clientID: String
    /// 18：耳朵里；32：卡片上（符号带一块底色）
    let size: CGFloat
    let style: IslandStyle

    init(activity: LiveActivity, icon: ActivityIcon?, tint: IslandTint?, size: CGFloat, style: IslandStyle) {
        self.icon = icon
        self.tint = tint
        clientID = activity.client.id
        self.size = size
        self.style = style
    }

    var body: some View {
        let ink: Color = style == .light ? .black : .white
        let tint = tint?.color ?? ink
        let isTile = size >= 28

        Group {
            switch icon {
            case .symbol(let name):
                symbol(name, tint: tint, isTile: isTile)
            case .emoji(let emoji):
                Text(emoji).font(.system(size: isTile ? 21 : 13))
            case .image(let decoded):
                Image(decorative: decoded.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            case .app(let identifier):
                appIcon(identifier, tint: tint, isTile: isTile)
            case nil:
                appIcon(clientID, tint: tint, isTile: isTile)
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func symbol(_ name: String, tint: Color, isTile: Bool) -> some View {
        // 名字对不对在收到消息时就查过了（SymbolValidator），这里直接画
        Image(systemName: name)
            .font(.system(size: isTile ? 16 : 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background {
                if isTile {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.18))
                }
            }
    }

    @ViewBuilder
    private func appIcon(_ identifier: String, tint: Color, isTile: Bool) -> some View {
        if let icon = ClientRegistry.shared.appIcon(identifier) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            symbol("app.fill", tint: tint, isTile: isTile)
        }
    }
}

/// 计时的数字。交给系统的计时文本每秒刷新一次：不用别的 App 一秒一秒地发更新，岛民自己也不用开定时器
struct ActivityTimerText: View {
    let timer: ActivityTimer

    var body: some View {
        switch timer.mode {
        case .countdown:
            Text(timerInterval: min(Date.now, timer.date)...timer.date, countsDown: true)
        case .stopwatch:
            Text(timer.date, style: .timer)
        }
    }
}

private struct ActivityActionButtonStyle: ButtonStyle {
    let style: IslandStyle
    let kind: ActivityAction.Style
    let tint: IslandTint?

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = style == .light ? .black : .white
        let accent = tint?.color ?? ink
        let fill: Color = switch kind {
        case .normal: ink.opacity(configuration.isPressed ? 0.26 : 0.13)
        case .prominent: accent.opacity(configuration.isPressed ? 0.75 : 1)
        case .destructive: Color.red.opacity(configuration.isPressed ? 0.45 : 0.28)
        }
        let text: Color = switch kind {
        case .normal: ink.opacity(0.92)
        // 主题色上面的字：浅的主题色配黑字
        case .prominent: (tint?.isLight ?? (style == .dark)) ? .black : .white
        case .destructive: style == .light ? Color(red: 0.75, green: 0.1, blue: 0.1) : Color(red: 1, green: 0.5, blue: 0.47)
        }
        return configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(text)
            .padding(.horizontal, 11)
            .frame(height: ActivityMetrics.actionHeight)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

extension IslandTint {
    /// 够亮：上面该放黑字
    var isLight: Bool { 0.299 * red + 0.587 * green + 0.114 * blue > 0.6 }
}
