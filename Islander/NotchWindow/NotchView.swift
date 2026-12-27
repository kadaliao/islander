import SwiftUI

/// 岛的 SwiftUI 根视图。画布 = 整个窗口，外形贴顶居中。
///
/// 从下到上：发光（特效）→ 岛的底色 → 内容（按外形裁剪）→ 沿边走的特效。
/// 外形在几种形态之间用同一个弹簧连续变形；跟着外形走的 AppKit 图层（毛玻璃、特效）每一帧拿到的都是插值后的外形。
struct NotchView: View {
    let model: NotchViewModel

    var body: some View {
        let layout = model.layout
        let style = model.style
        let presentation = model.presentation
        let shape = layout.shape(for: presentation).bumped(by: model.bump)
        let ambient = model.ambientEffect

        ZStack(alignment: .top) {
            if let ambient, ambient.effect == .glow {
                IslandEffectLayer(shape: shape, ambient: ambient)
            }

            if style == .light {
                // 阴影让浅色的岛从浅色菜单栏上浮起来
                shape.fill(Color.white.opacity(0.35))
                    .shadow(color: .black.opacity(Self.shadowOpacity(presentation)), radius: 18, y: 8)
                // 从头到尾都是毛玻璃：收起时外形整个藏在刘海后面，看不见，不需要先盖一层黑色再淡出
                GlassBackground(shape: shape)
                shape.stroke(Color.black.opacity(0.1), lineWidth: 0.5)
            } else {
                shape.fill(Color.black)
            }

            ZStack(alignment: .top) {
                NotchContentView(model: model, content: model.content, layout: layout, style: style)

                if presentation == .compact, let activity = model.frontActivity {
                    CompactActivityView(activity: activity, layout: layout, style: style)
                        .id(activity.key)
                        .transition(.islandContent(delay: 0.16))
                }
                if presentation == .banner, let activity = model.bannerActivity {
                    ActivityCardView(activity: activity, style: style, model: model, isBanner: true)
                        .padding(.top, layout.notchSize.height + NotchLayout.cardsTopPadding)
                        .id(activity.key)
                        .transition(.islandContent(delay: 0.1))
                }
            }
            .clipShape(shape)
            .contentShape(shape)

            if let ambient, ambient.effect != .glow {
                IslandEffectLayer(shape: shape, ambient: ambient)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, style == .light ? .light : .dark)
    }

    private static func shadowOpacity(_ presentation: IslandPresentation) -> Double {
        switch presentation {
        case .hidden: 0
        case .compact: 0.12
        case .banner, .expanded: 0.22
        }
    }
}

private extension AnyTransition {
    /// 耳朵、横幅里的内容：等外形差不多到位了再淡入，离开时马上淡出
    static func islandContent(delay: Double) -> AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22).delay(delay)),
                    removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

/// 刘海下方的内容区：活动的卡片在上，菜单栏图标在下
private struct NotchContentView: View {
    let model: NotchViewModel
    let content: IslandContent
    let layout: NotchLayout
    let style: IslandStyle

    private static let symbols = [
        "wifi", "battery.75percent", "speaker.wave.2.fill", "moon.fill", "bell.fill",
        "cloud.fill", "music.note", "camera.fill", "lock.fill", "bolt.fill",
    ]

    private struct Entry: Identifiable {
        let index: Int
        let id: String
    }

    var body: some View {
        let tuning = model.tuning
        let visible = model.showsContent
        let cards = model.cards

        VStack(spacing: 0) {
            if !cards.isEmpty {
                VStack(spacing: NotchLayout.cardGap) {
                    ForEach(Array(cards.enumerated()), id: \.element.key) { index, activity in
                        ActivityCardView(activity: activity, style: style, model: model, isLive: model.cardsAreLive)
                            .appearing(index: index, visible: visible, tuning: tuning,
                                       immediately: activity.key == model.handoffKey)
                    }
                    if layout.hiddenCardCount > 0 {
                        Text("还有 \(layout.hiddenCardCount) 个活动")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle((style == .light ? Color.black : Color.white).opacity(0.45))
                            .frame(height: NotchLayout.moreHeight - NotchLayout.cardGap)
                            .appearing(index: cards.count, visible: visible, tuning: tuning)
                    }
                }
                .padding(.top, NotchLayout.cardsTopPadding)
                .frame(height: layout.cardsHeight, alignment: .top)
            }

            if layout.iconsHeight > 0 {
                // 图标跟在卡片后面错峰出现
                let offset = cards.count
                Group {
                    switch content {
                    case .items(let entries):
                        rows(ids: entries.map(\.id)) { index in
                            Group {
                                switch entries[index] {
                                case .item(let item):
                                    IslandItemButton(item: item, style: style, model: model)
                                case .divider:
                                    IslandDivider(style: style)
                                }
                            }
                            .appearing(index: index + offset, visible: visible, tuning: tuning)
                        }
                    case .placeholders(let count):
                        rows(ids: (0..<count).map { "placeholder-\($0)" }) { index in
                            PlaceholderIcon(symbol: Self.symbols[index % Self.symbols.count], style: style)
                                .appearing(index: index + offset, visible: visible, tuning: tuning)
                        }
                    case .message(let message):
                        IslandMessageView(message: message, style: style)
                            .appearing(index: offset, visible: visible, tuning: tuning)
                    }
                }
                .frame(height: layout.iconsHeight)
            }
        }
        .frame(width: layout.expanded.width, height: layout.contentHeight, alignment: .top)
        .padding(.top, layout.notchSize.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func rows<Cell: View>(ids: [String], @ViewBuilder cell: @escaping (Int) -> Cell) -> some View {
        VStack(spacing: NotchLayout.rowSpacing) {
            ForEach(layout.rows, id: \.lowerBound) { row in
                HStack(spacing: NotchLayout.iconSpacing) {
                    ForEach(row.filter { $0 < ids.count }.map { Entry(index: $0, id: ids[$0]) }) { entry in
                        cell(entry.index)
                    }
                }
            }
        }
    }
}

// MARK: - 条目

private struct IslandItemButton: View {
    let item: HiddenItemsStore.Item
    let style: IslandStyle
    let model: NotchViewModel

    var body: some View {
        let size = item.displaySize
        // 右键在 NotchHostingView 里接；按住 ⌃ 点照样走到这里（SwiftUI 的按钮在 mouseDown 之前就拿到了事件），当右键处理
        Button {
            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            model.open(item, button: flags.contains(.control) ? .right : .left)
        } label: {
            if let icon = item.icon {
                Image(nsImage: icon.image(for: style))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
            } else if let appIcon = item.appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: 18, height: 18)
            }
        }
        .buttonStyle(IslandIconButtonStyle(width: size.width, style: style,
                                           isActive: model.openMenuItemID == item.id,
                                           isPressed: model.pressedItemID == item.id,
                                           isHovered: model.hoveredItemID == item.id))
        .help(item.source.displayName)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.itemFrames[item.id] = $0 }
        .onDisappear { model.itemFrames[item.id] = nil }
    }
}

/// "显示全部图标"时隐藏区和可见区之间的细线
private struct IslandDivider: View {
    let style: IslandStyle

    var body: some View {
        Capsule()
            .fill((style == .light ? Color.black : Color.white).opacity(0.25))
            .frame(width: 1.5, height: 16)
            .frame(width: NotchLayout.dividerWidth, height: NotchLayout.iconSize)
    }
}

private struct PlaceholderIcon: View {
    let symbol: String
    let style: IslandStyle

    var body: some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(style == .light ? Color.black.opacity(0.8) : .white)
        }
        .buttonStyle(IslandIconButtonStyle(width: NotchLayout.iconSize, style: style))
    }
}

private struct IslandMessageView: View {
    let message: IslandMessage
    let style: IslandStyle

    var body: some View {
        HStack(spacing: 8) {
            switch message {
            case .needsPermission:
                Image(systemName: "lock.fill")
                Text("授权后，被隐藏的图标会出现在这里")
                Button("去授权") { SettingsController.shared.show(.permissions) }
                    .buttonStyle(IslandCapsuleButtonStyle(style: style))
            case .noHiddenItems:
                Image(systemName: "eye.slash")
                Text("还没有藏起来的图标")
                Button("整理菜单栏") { SettingsController.shared.show(.layout) }
                    .buttonStyle(IslandCapsuleButtonStyle(style: style))
            case .loading:
                ProgressView().controlSize(.small)
                Text("正在读取菜单栏…")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(style == .light ? Color.black.opacity(0.75) : Color.white.opacity(0.85))
        .lineLimit(1)
    }
}

// MARK: - 动画与样式

private extension View {
    /// 内容分层出现：透明度 + 轻微缩放 + 模糊，按序号错峰。
    /// `immediately`：出现时不做动画（从横幅展开时，那张卡片本来就在屏幕上）
    func appearing(index: Int, visible: Bool, tuning: AnimationTuning, immediately: Bool = false) -> some View {
        self
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible || immediately ? 1 : tuning.contentScale, anchor: .top)
            .blur(radius: visible || immediately ? 0 : tuning.contentBlur)
            .animation(visible ? (immediately ? nil : tuning.contentInAnimation(index: index)) : tuning.contentOutAnimation,
                       value: visible)
    }
}

struct IslandIconButtonStyle: ButtonStyle {
    var width: CGFloat = NotchLayout.iconSize
    var style: IslandStyle = .dark
    /// 它的菜单正开着
    var isActive = false
    /// 右键（或按住 ⌃ 点）正按着：SwiftUI 的按钮只管左键
    var isPressed = false
    /// 指针在它上面。nil：自己用 onHover 判断（调试面板的占位图标）
    var isHovered: Bool? = nil

    func makeBody(configuration: Configuration) -> some View {
        IslandIconButton(configuration: configuration, width: width, style: style, isActive: isActive,
                         isPressed: isPressed, isHovered: isHovered)
    }
}

private struct IslandIconButton: View {
    let configuration: ButtonStyleConfiguration
    let width: CGFloat
    let style: IslandStyle
    let isActive: Bool
    let isPressed: Bool
    let isHovered: Bool?
    @State private var hovering = false

    var body: some View {
        let ink: Color = style == .light ? .black : .white
        let strength = style == .light ? 0.6 : 1.0
        let hovered = isHovered ?? hovering
        let pressed = configuration.isPressed || isPressed
        let level = pressed || isActive ? 0.24 : hovered ? 0.12 : 0
        configuration.label
            .frame(width: width, height: NotchLayout.iconSize)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(ink.opacity(level * strength))
            )
            .scaleEffect(pressed ? 0.88 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: pressed)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .contentShape(Rectangle())
            .onHover { if isHovered == nil { hovering = $0 } }
    }
}

private struct IslandCapsuleButtonStyle: ButtonStyle {
    let style: IslandStyle

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = style == .light ? .black : .white
        return configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .foregroundStyle(ink)
            .background(Capsule().fill(ink.opacity(configuration.isPressed ? 0.25 : 0.12)))
    }
}
