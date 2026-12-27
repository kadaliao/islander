import AppKit
import SwiftUI

/// 整座岛的持续特效：发光（glow）、沿边的流光（border）、彩虹边（rainbow）、扫过的高光（shimmer）。
///
/// 性能上的安排：
/// - 全部是 Core Animation 图层 + CAAnimation，动画在系统的渲染服务里跑，岛民的进程不参与每一帧；
/// - 每次触发最多连着播 `EffectView.playTime` 秒，之后自己停在一个静止的样子（一圈安静的光 / 一条静止的边），
///   不会因为哪个 App 忘了关特效，就让屏幕顶上一直有东西在重绘。想再播一次，再发一次 effect 就行；
/// - 只有岛的外形在变的那零点几秒里，才需要每帧把新的外形交给图层（和毛玻璃同一个办法，见 GlassBackground）。
struct IslandEffectLayer: View {
    var shape: NotchShape
    var ambient: AmbientEffect

    var body: some View {
        Color.clear.modifier(AnimatedEffect(shape: shape, ambient: ambient))
    }
}

private struct AnimatedEffect: ViewModifier, @preconcurrency Animatable {
    var shape: NotchShape
    var ambient: AmbientEffect

    var animatableData: NotchShape.AnimatableData {
        get { shape.animatableData }
        set { shape.animatableData = newValue }
    }

    func body(content: Content) -> some View {
        content.overlay(EffectRepresentable(shape: shape, ambient: ambient))
    }
}

private struct EffectRepresentable: NSViewRepresentable {
    let shape: NotchShape
    let ambient: AmbientEffect

    func makeNSView(context: Context) -> EffectView {
        EffectView()
    }

    func updateNSView(_ view: EffectView, context: Context) {
        view.ambient = ambient
        view.shape = shape
    }
}

final class EffectView: NSView {
    /// 一次触发最多连着播多久（秒）
    static let playTime: CFTimeInterval = 24

    var shape: NotchShape? {
        didSet {
            if shape != oldValue { updatePaths() }
        }
    }

    var ambient: AmbientEffect? {
        didSet {
            if ambient != oldValue { rebuild() }
        }
    }

    private var root: CALayer?
    /// 沿边的特效：只在外形的边线上露出来
    private var strokeMask: CAShapeLayer?
    /// 盖在岛面上的特效：只在外形里面露出来
    private var fillMask: CAShapeLayer?
    private var glow: CALayer?
    /// 彩虹边的锥形渐变，圆心跟着外形走
    private var wheel: CALayer?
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
        if bounds.size != builtSize { rebuild() } else { updatePaths() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rebuild() }
    }

    // MARK: - 搭图层

    private func rebuild() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        root?.removeFromSuperlayer()
        root = nil
        strokeMask = nil
        fillMask = nil
        glow = nil
        wheel = nil
        builtSize = bounds.size
        guard let ambient, bounds.width > 0, bounds.height > 0 else { return }

        let tint = ambient.tint ?? IslandTint(red: 1, green: 1, blue: 1)
        let root = CALayer()
        root.frame = bounds
        switch ambient.effect {
        case .glow: buildGlow(in: root, tint: tint)
        case .border: buildBorder(in: root, tint: tint)
        case .rainbow: buildRainbow(in: root)
        case .shimmer: buildShimmer(in: root)
        case .pulse, .shake, .confetti: return
        }
        layer.addSublayer(root)
        self.root = root

        // 出现时淡入
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        appear.duration = 0.35
        root.add(appear, forKey: "appear")
        updatePaths()
    }

    /// 岛的四周一圈跟着主题色呼吸的光。画在岛的底色下面，只有外面那一圈看得见
    private func buildGlow(in root: CALayer, tint: IslandTint) {
        let glow = CALayer()
        glow.frame = root.bounds
        glow.shadowColor = tint.cgColor()
        glow.shadowOffset = .zero
        glow.shadowRadius = 13
        // 播完以后停在这里：一圈安静的光
        glow.shadowOpacity = 0.5
        root.addSublayer(glow)
        self.glow = glow

        let period = 1.3
        var values: [Float] = [0]
        for _ in 0..<Int(Self.playTime / (2 * period)) { values += [1, 0.4] }
        values[values.count - 1] = glow.shadowOpacity
        let breathe = CAKeyframeAnimation(keyPath: "shadowOpacity")
        breathe.values = values
        breathe.duration = Double(values.count - 1) * period
        breathe.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
        glow.add(breathe.paced(IslandFrameRate.fade), forKey: "breathe")
    }

    /// 一条暗的边线，上面有一段亮光来回走
    private func buildBorder(in root: CALayer, tint: IslandTint) {
        root.mask = makeStrokeMask(in: root, lineWidth: 2)

        let base = CALayer()
        base.frame = root.bounds
        base.backgroundColor = tint.cgColor(alpha: 0.3)
        root.addSublayer(base)

        let size = root.bounds.size
        let width = max(size.width * 0.3, 110)
        let spot = CAGradientLayer()
        spot.startPoint = CGPoint(x: 0, y: 0.5)
        spot.endPoint = CGPoint(x: 1, y: 0.5)
        let core = CGColor(srgbRed: (tint.red + 1) / 2, green: (tint.green + 1) / 2, blue: (tint.blue + 1) / 2, alpha: 1)
        spot.colors = [tint.cgColor(alpha: 0), tint.cgColor(), core, tint.cgColor(), tint.cgColor(alpha: 0)]
        spot.locations = [0, 0.3, 0.5, 0.7, 1]
        spot.bounds = CGRect(x: 0, y: 0, width: width, height: size.height)
        // 播完以后停在画面外面，只剩那条暗线
        spot.position = CGPoint(x: -width / 2, y: size.height / 2)
        root.addSublayer(spot)

        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -width / 2
        sweep.toValue = size.width + width / 2
        sweep.duration = 1.7
        sweep.autoreverses = true
        sweep.repeatDuration = Self.playTime
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        spot.add(sweep.paced(IslandFrameRate.motion), forKey: "sweep")
    }

    /// 一圈转动的彩虹边
    private func buildRainbow(in root: CALayer) {
        root.mask = makeStrokeMask(in: root, lineWidth: 2.5)

        let size = root.bounds.size
        let side = hypot(size.width, size.height) * 1.1
        let wheel = CAGradientLayer()
        wheel.type = .conic
        wheel.startPoint = CGPoint(x: 0.5, y: 0.5)
        wheel.endPoint = CGPoint(x: 0.5, y: 0)
        let stops: [(Double, Double, Double)] = [
            (1.00, 0.27, 0.23), (1.00, 0.62, 0.04), (1.00, 0.84, 0.04), (0.19, 0.82, 0.35),
            (0.39, 0.82, 1.00), (0.04, 0.52, 1.00), (0.75, 0.35, 0.95), (1.00, 0.22, 0.37), (1.00, 0.27, 0.23),
        ]
        wheel.colors = stops.map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }
        wheel.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        root.addSublayer(wheel)
        self.wheel = wheel

        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 3.2
        spin.repeatDuration = Self.playTime
        wheel.add(spin.paced(IslandFrameRate.motion), forKey: "spin")
    }

    /// 一道斜的高光隔一会儿从岛面上扫过去
    private func buildShimmer(in root: CALayer) {
        let mask = CAShapeLayer()
        mask.frame = root.bounds
        mask.fillColor = CGColor(gray: 1, alpha: 1)
        root.mask = mask
        fillMask = mask

        let size = root.bounds.size
        let width: CGFloat = 150
        let band = CAGradientLayer()
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 0.26), CGColor(gray: 1, alpha: 0)]
        band.bounds = CGRect(x: 0, y: 0, width: width, height: size.height * 1.6)
        band.position = CGPoint(x: -width, y: size.height / 2)
        band.setAffineTransform(CGAffineTransform(a: 1, b: 0, c: -0.4, d: 1, tx: 0, ty: 0))
        root.addSublayer(band)

        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -width
        sweep.toValue = size.width + width
        sweep.duration = 1.1
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // 扫一次，歇一会儿
        let cycle = CAAnimationGroup()
        cycle.animations = [sweep]
        cycle.duration = 2.6
        cycle.repeatDuration = Self.playTime
        sweep.paced(IslandFrameRate.motion)
        band.add(cycle.paced(IslandFrameRate.motion), forKey: "sweep")
    }

    private func makeStrokeMask(in root: CALayer, lineWidth: CGFloat) -> CAShapeLayer {
        let mask = CAShapeLayer()
        mask.frame = root.bounds
        mask.fillColor = nil
        mask.strokeColor = CGColor(gray: 1, alpha: 1)
        mask.lineWidth = lineWidth
        mask.lineCap = .round
        strokeMask = mask
        return mask
    }

    // MARK: - 跟着外形走

    private func updatePaths() {
        guard let shape, root != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // SwiftUI 的路径原点在左上；这个视图的图层原点在左下，翻转一下
        var flip = CGAffineTransform(translationX: 0, y: bounds.height).scaledBy(x: 1, y: -1)
        if let strokeMask {
            strokeMask.path = shape.outline(in: bounds, inset: strokeMask.lineWidth / 2)?.cgPath.copy(using: &flip)
        }
        if let fillMask {
            fillMask.path = shape.path(in: bounds).cgPath.copy(using: &flip)
        }
        if let glow {
            glow.shadowPath = shape.path(in: bounds).cgPath.copy(using: &flip)
        }
        if let wheel {
            wheel.position = CGPoint(x: bounds.midX, y: bounds.height - max(shape.height, 0) / 2)
        }
        CATransaction.commit()
    }
}
