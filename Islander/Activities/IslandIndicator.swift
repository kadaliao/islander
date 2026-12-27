import AppKit
import Observation
import SwiftUI

/// 岛上会动的小零件：进度环、进度条、转圈、音量条、呼吸的圆点。
///
/// 全部用 Core Animation 画：动画交给系统的渲染服务跑，岛民自己的进程一帧都不用算。
/// 收起的岛上这些东西是一直在动的，用 SwiftUI 的动画做的话，主线程每一帧都要被叫醒一次。
/// 每个动画都指定了帧率（见 IslandFrameRate）：不指定的话，窗口服务要按屏幕的刷新率陪着合成
struct IslandIndicator: NSViewRepresentable {
    enum Kind: Equatable {
        case ring
        case bar
        case spinner
        case bars
        case dot
    }

    var kind: Kind
    var tint: IslandTint?
    var style: IslandStyle
    /// 进度环、进度条的数值跟哪个活动走。数值不经过 SwiftUI：图层自己盯着这个活动的进度，
    /// 别的 App 把进度更新得再勤，SwiftUI 这边也不用重新算一遍
    var source: LiveActivity?

    func makeNSView(context: Context) -> IndicatorView {
        IndicatorView()
    }

    func updateNSView(_ view: IndicatorView, context: Context) {
        let ink: CGFloat = style == .light ? 0 : 1
        view.apply(kind: kind,
                   color: tint?.cgColor() ?? CGColor(gray: ink, alpha: 0.92),
                   track: CGColor(gray: ink, alpha: 0.2))
        view.follow(source)
    }

    static func dismantleNSView(_ view: IndicatorView, coordinator: ()) {
        view.follow(nil)
    }
}

final class IndicatorView: NSView {
    private var kind: IslandIndicator.Kind?
    private var color = CGColor(gray: 1, alpha: 1)
    private var track = CGColor(gray: 1, alpha: 0.2)
    /// 进度环、进度条画到哪（0...1）
    private var value: Double = 0
    private weak var source: LiveActivity?
    /// 每换一次要跟的活动、每离开一次窗口加一：旧的那一轮观察回来时对不上号，自己就停了
    private var followGeneration = 0
    private let trackLayer = CAShapeLayer()
    private let valueLayer = CAShapeLayer()
    private var pieces: [CALayer] = []
    private var builtSize = CGSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // 只是画，不接收点击
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        if bounds.size != builtSize { rebuild() }
    }

    /// 视图离开又回到窗口时，系统会把图层上的动画拿掉
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followGeneration += 1
        if window != nil {
            observeValue(followGeneration)
            rebuild()
        }
    }

    func apply(kind: IslandIndicator.Kind, color: CGColor, track: CGColor) {
        let recolored = color != self.color || track != self.track
        self.color = color
        self.track = track
        if kind != self.kind {
            self.kind = kind
            rebuild()
        } else if recolored {
            recolor()
        }
    }

    // MARK: - 数值

    func follow(_ activity: LiveActivity?) {
        guard activity !== source else { return }
        source = activity
        followGeneration += 1
        if window != nil { observeValue(followGeneration) }
    }

    /// 读一次进度，并登记"下次变了叫我"。Observation 的登记是一次性的，每次回来都要重新登记
    private func observeValue(_ generation: Int) {
        guard generation == followGeneration, let source else { return }
        let new = withObservationTracking {
            source.progress
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeValue(generation) }
        }
        guard new != value else { return }
        value = new
        if kind == .ring || kind == .bar, builtSize != .zero { animateValue(to: new) }
    }

    // MARK: - 搭图层

    private func rebuild() {
        guard let layer, let kind else { return }
        builtSize = bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.removeFromSuperlayer()
        valueLayer.removeFromSuperlayer()
        valueLayer.removeAllAnimations()
        pieces.forEach { $0.removeFromSuperlayer() }
        pieces = []

        let size = bounds.size
        switch kind {
        case .ring:
            let width = max(2, min(size.width, size.height) * 0.17)
            configureArc(lineWidth: width)
            layer.addSublayer(trackLayer)
            layer.addSublayer(valueLayer)
            valueLayer.strokeEnd = value

        case .bar:
            let path = CGMutablePath()
            path.move(to: CGPoint(x: size.height / 2, y: size.height / 2))
            path.addLine(to: CGPoint(x: size.width - size.height / 2, y: size.height / 2))
            for line in [trackLayer, valueLayer] {
                line.bounds = CGRect(origin: .zero, size: size)
                line.position = CGPoint(x: size.width / 2, y: size.height / 2)
                line.path = path
                line.fillColor = nil
                line.lineWidth = size.height
                line.lineCap = .round
            }
            layer.addSublayer(trackLayer)
            layer.addSublayer(valueLayer)
            valueLayer.strokeEnd = value

        case .spinner:
            let width = max(1.8, min(size.width, size.height) * 0.15)
            configureArc(lineWidth: width)
            layer.addSublayer(trackLayer)
            layer.addSublayer(valueLayer)
            valueLayer.strokeEnd = 0.28
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 0.85
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            valueLayer.add(spin.paced(IslandFrameRate.motion), forKey: "spin")

        case .bars:
            // 四根各跳各的
            let count = 4
            let gap: CGFloat = 2
            let width = (size.width - gap * CGFloat(count - 1)) / CGFloat(count)
            let durations = [0.43, 0.56, 0.37, 0.5]
            let floors = [0.35, 0.25, 0.4, 0.3]
            for index in 0..<count {
                let bar = CALayer()
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: size.height)
                bar.position = CGPoint(x: width / 2 + CGFloat(index) * (width + gap), y: size.height / 2)
                bar.cornerRadius = width / 2
                let bounce = CABasicAnimation(keyPath: "transform.scale.y")
                bounce.fromValue = floors[index]
                bounce.toValue = 1
                bounce.duration = durations[index]
                bounce.autoreverses = true
                bounce.repeatCount = .infinity
                bounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bounce.timeOffset = Double(index) * 0.13
                bounce.isRemovedOnCompletion = false
                bar.add(bounce.paced(IslandFrameRate.motion), forKey: "bounce")
                layer.addSublayer(bar)
                pieces.append(bar)
            }

        case .dot:
            let dot = CALayer()
            dot.frame = bounds
            dot.cornerRadius = min(size.width, size.height) / 2
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.3
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.isRemovedOnCompletion = false
            dot.add(breathe.paced(IslandFrameRate.fade), forKey: "breathe")
            layer.addSublayer(dot)
            pieces.append(dot)
        }
        recolor()
        CATransaction.commit()
    }

    /// 圆环：从十二点方向起顺时针
    private func configureArc(lineWidth: CGFloat) {
        let size = bounds.size
        let radius = (min(size.width, size.height) - lineWidth) / 2
        let path = CGMutablePath()
        // 路径画在以图层中心为原点的坐标里，转圈时绕的就是圆心
        path.addArc(center: .zero, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for arc in [trackLayer, valueLayer] {
            arc.bounds = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            arc.position = CGPoint(x: size.width / 2, y: size.height / 2)
            arc.path = path
            arc.fillColor = nil
            arc.lineWidth = lineWidth
            arc.lineCap = .round
        }
        trackLayer.strokeEnd = 1
    }

    private func recolor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.strokeColor = track
        valueLayer.strokeColor = color
        pieces.forEach { $0.backgroundColor = color }
        CATransaction.commit()
    }

    private func animateValue(to value: Double) {
        let from = valueLayer.presentation()?.strokeEnd ?? valueLayer.strokeEnd
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        valueLayer.strokeEnd = value
        CATransaction.commit()
        let slide = CABasicAnimation(keyPath: "strokeEnd")
        slide.fromValue = from
        slide.toValue = value
        slide.duration = 0.25
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // 进度更新得勤的时候，这个动画也是一个接一个不停的
        valueLayer.add(slide.paced(IslandFrameRate.motion), forKey: "value")
    }
}
