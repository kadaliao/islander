import CoreGraphics

/// 岛此刻的形态
enum IslandPresentation: Equatable {
    /// 整个藏在刘海里
    case hidden
    /// 有实时活动：刘海两侧各伸出一只"耳朵"，放着排最前面那个活动的图标和状态
    case compact
    /// 某个活动自己弹出来亮一下（像通知），只显示它那一张卡片
    case banner
    /// 鼠标移上来：活动的卡片 + 藏起来的菜单栏图标
    case expanded
}

/// 由刘海尺寸 + 手感参数 + 内容尺寸算出各个形态的外形和画布大小。
struct NotchLayout: Equatable {
    /// 行高，也是占位图标的边长
    static let iconSize: CGFloat = 28
    static let iconSpacing: CGFloat = 6
    static let dividerWidth: CGFloat = 9
    static let rowSpacing: CGFloat = 8
    static let contentPadding: CGFloat = 20
    /// 一行最宽多少；单个图标也不超过它
    static let maxRowWidth: CGFloat = 720
    /// 画布给弹簧回弹留的余量：外形冲过头时不能被窗口边缘裁掉
    static let overshootMargin: CGFloat = 40

    /// 卡片离外形两边多远
    static let cardInset: CGFloat = 10
    static let cardsTopPadding: CGFloat = 8
    static let cardGap: CGFloat = 6
    /// 卡片下面没有图标区时留的边
    static let cardsBottomPadding: CGFloat = 10
    /// "还有 N 个活动"那一行
    static let moreHeight: CGFloat = 20
    /// 没有内容的耳朵也露出这么一点，让人知道岛上有东西
    static let minimumEar: CGFloat = 14

    /// 岛上的实时活动占多大地方。没有活动时全空
    struct Activities: Equatable {
        /// 排最前面的活动在收起时两个槽位内容的宽度
        var compactLeading: CGFloat?
        var compactTrailing: CGFloat?
        /// 展开时每张卡片的高度
        var cardHeights: [CGFloat] = []
        /// 排不下、没画出来的活动数
        var hiddenCount = 0
        /// 正弹出来的那张卡片的高度
        var bannerHeight: CGFloat?
    }

    let notchSize: CGSize
    let collapsed: NotchShape
    let compact: NotchShape?
    let banner: NotchShape?
    let expanded: NotchShape
    /// 每一行包含哪些条目（下标区间）。图标太多时换行
    let rows: [Range<Int>]
    /// 紧凑形态下每只耳朵的宽度（两边一样宽，刘海才在正中间）
    let earWidth: CGFloat
    /// 展开后卡片区、图标区各自的高度
    let cardsHeight: CGFloat
    let iconsHeight: CGFloat
    let hiddenCardCount: Int

    /// - Parameter hidesWhenCollapsed: 收起时什么都不画（见 NotchGeometry）。
    ///   外形缩成 0 高：展开时从屏幕上沿长出来，收起时缩回去，不用另外做淡入淡出
    init(notchSize: CGSize,
         hidesWhenCollapsed: Bool,
         tuning: AnimationTuning,
         itemWidths: [CGFloat],
         minimumContentWidth: CGFloat = 0,
         maxRowWidth: CGFloat,
         showsIcons: Bool = true,
         activities: Activities = Activities()) {
        self.notchSize = notchSize

        collapsed = NotchShape(
            width: notchSize.width + tuning.collapsedWidthAdjust,
            height: hidesWhenCollapsed ? 0 : notchSize.height + tuning.collapsedHeightAdjust,
            bottomRadius: tuning.collapsedBottomRadius,
            shoulderRadius: 0
        )

        // 紧凑
        if let leading = activities.compactLeading, let trailing = activities.compactTrailing {
            let slot = max(leading, trailing)
            let ear = slot > 0 ? slot + 2 * tuning.compactPadding : Self.minimumEar
            earWidth = ear
            compact = NotchShape(
                width: notchSize.width + 2 * ear,
                height: notchSize.height,
                bottomRadius: tuning.compactBottomRadius,
                shoulderRadius: tuning.compactShoulderRadius
            )
        } else {
            earWidth = 0
            compact = nil
        }

        // 横幅：只有一张卡片
        let cardWidth = ActivityMetrics.cardWidth + 2 * Self.cardInset
        banner = activities.bannerHeight.map { height in
            NotchShape(
                width: cardWidth,
                height: notchSize.height + Self.cardsTopPadding + height + Self.cardsBottomPadding,
                bottomRadius: tuning.expandedBottomRadius,
                shoulderRadius: tuning.shoulderRadius
            )
        }

        // 展开：卡片在上，图标在下
        let rows = Self.wrap(itemWidths, maxRowWidth: maxRowWidth)
        self.rows = rows
        let rowWidth = rows.map { row in
            row.reduce(0) { $0 + itemWidths[$1] } + CGFloat(max(row.count - 1, 0)) * Self.iconSpacing
        }.max() ?? 0
        let extraRows = CGFloat(max(rows.count - 1, 0))

        let cards = activities.cardHeights
        // 没有卡片时图标区一定在：岛展开总得有东西
        let hasIcons = showsIcons || cards.isEmpty
        var cardsHeight: CGFloat = 0
        if !cards.isEmpty {
            cardsHeight = Self.cardsTopPadding + cards.reduce(0, +) + CGFloat(cards.count - 1) * Self.cardGap
            if activities.hiddenCount > 0 { cardsHeight += Self.moreHeight }
            if !hasIcons { cardsHeight += Self.cardsBottomPadding }
        }
        self.cardsHeight = cardsHeight
        iconsHeight = hasIcons ? tuning.contentHeight + extraRows * (Self.iconSize + Self.rowSpacing) : 0
        hiddenCardCount = activities.hiddenCount

        let iconsWidth = hasIcons ? max(rowWidth, minimumContentWidth) + 2 * Self.contentPadding : 0
        expanded = NotchShape(
            width: max(notchSize.width + 2 * tuning.wingWidth, iconsWidth, cards.isEmpty ? 0 : cardWidth),
            height: notchSize.height + cardsHeight + iconsHeight,
            bottomRadius: tuning.expandedBottomRadius,
            shoulderRadius: tuning.shoulderRadius
        )
    }

    func shape(for presentation: IslandPresentation) -> NotchShape {
        switch presentation {
        case .hidden: collapsed
        case .compact: compact ?? collapsed
        case .banner: banner ?? compact ?? collapsed
        case .expanded: expanded
        }
    }

    /// 刘海下方内容区高度
    var contentHeight: CGFloat { expanded.height - notchSize.height }

    /// 展开后连同两侧肩部的总宽度
    var expandedOuterWidth: CGFloat { expanded.outerWidth }

    /// 窗口尺寸：装得下每一种形态的外形 + 回弹余量，动画期间不变
    var canvasSize: CGSize {
        let shapes = [expanded, compact, banner].compactMap { $0 }
        let width = shapes.map(\.outerWidth).max() ?? expanded.outerWidth
        let height = shapes.map(\.height).max() ?? expanded.height
        return CGSize(width: (width + 2 * Self.overshootMargin).rounded(.up),
                      height: (height + Self.overshootMargin).rounded(.up))
    }

    /// 按最大行宽贪心换行
    private static func wrap(_ widths: [CGFloat], maxRowWidth: CGFloat) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        var start = 0
        var current: CGFloat = 0
        for (index, width) in widths.enumerated() {
            let needed = index == start ? width : current + iconSpacing + width
            if index > start, needed > maxRowWidth {
                rows.append(start..<index)
                start = index
                current = width
            } else {
                current = needed
            }
        }
        if start < widths.count {
            rows.append(start..<widths.count)
        }
        return rows
    }
}
