import AppKit

/// 彩带：从刘海下面喷出来，落下去。
///
/// 粒子要飞出岛的窗口好远，所以单开一个透明的窗口装它（不接收鼠标，压在岛的下面一层），
/// 粒子落完就把窗口撤掉：平时这个窗口根本不存在。粒子由 CAEmitterLayer 在渲染服务里算。
@MainActor
enum ConfettiBurst {
    private static var windows: [CGDirectDisplayID: NSWindow] = [:]
    private static let size = CGSize(width: 840, height: 520)

    static func play(over geometry: NotchGeometry, tint: IslandTint?) {
        // 上一把还没落完就不叠了
        guard windows[geometry.displayID] == nil else { return }

        let frame = CGRect(x: geometry.notchRect.midX - size.width / 2, y: geometry.screenTop - size.height,
                           width: size.width, height: size.height)
        let window = NotchPanel()
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        window.contentView = view
        window.setFrame(frame, display: false)

        // 刘海底边上左、中、右三个喷口，两边的稍微朝外。
        // 用点状的喷口：线状喷口的发射角不是按图层坐标算的（实测 -π/2 朝左），点状的才是 0 朝右、-π/2 朝下
        let emitters = [-1.0, 0, 1].map { side -> CAEmitterLayer in
            let emitter = CAEmitterLayer()
            emitter.frame = view.bounds
            emitter.emitterShape = .point
            emitter.emitterPosition = CGPoint(x: size.width / 2 + side * geometry.notchSize.width * 0.36,
                                              y: size.height - geometry.notchSize.height)
            emitter.emitterCells = cells(tint: tint, lean: side * 0.4)
            emitter.seed = UInt32.random(in: 0...UInt32.max)
            emitter.beginTime = CACurrentMediaTime()
            view.layer?.addSublayer(emitter)
            return emitter
        }

        window.orderFrontRegardless()
        windows[geometry.displayID] = window

        let id = geometry.displayID
        Task {
            // 喷一下就停，等粒子落完
            try? await Task.sleep(for: .milliseconds(240))
            emitters.forEach { $0.birthRate = 0 }
            try? await Task.sleep(for: .seconds(3.4))
            window.orderOut(nil)
            window.close()
            windows[id] = nil
        }
    }

    /// - Parameter lean: 往右偏多少弧度（负的往左）
    private static func cells(tint: IslandTint?, lean: Double) -> [CAEmitterCell] {
        var palette: [CGColor] = [
            CGColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1),
            CGColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1),
            CGColor(srgbRed: 1.00, green: 0.84, blue: 0.04, alpha: 1),
            CGColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1),
            CGColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1),
            CGColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1),
        ]
        if let tint {
            // 指定了主题色：以它为主，掺一点白和它的深浅变化
            palette = [
                tint.cgColor(),
                tint.cgColor(),
                CGColor(srgbRed: (tint.red + 1) / 2, green: (tint.green + 1) / 2, blue: (tint.blue + 1) / 2, alpha: 1),
                CGColor(srgbRed: tint.red * 0.7, green: tint.green * 0.7, blue: tint.blue * 0.7, alpha: 1),
                CGColor(gray: 1, alpha: 1),
                CGColor(srgbRed: 1.00, green: 0.84, blue: 0.04, alpha: 1),
            ]
        }
        let shapes = [piece(CGSize(width: 9, height: 5), round: false), piece(CGSize(width: 6, height: 6), round: true)]

        return palette.enumerated().flatMap { index, color in
            shapes.map { shape in
                let cell = CAEmitterCell()
                cell.contents = shape
                cell.color = color
                cell.birthRate = 11
                cell.lifetime = 3
                cell.lifetimeRange = 0.6
                cell.velocity = 250
                cell.velocityRange = 170
                // 图层坐标 y 朝上：朝下喷（-π/2），重力往下。emissionRange 是整个扇面的张角
                cell.emissionLongitude = -.pi / 2 + lean
                cell.emissionRange = 2.3
                cell.yAcceleration = -430
                cell.spin = index.isMultiple(of: 2) ? 3 : -3
                cell.spinRange = 8
                cell.scale = 0.9
                cell.scaleRange = 0.35
                cell.alphaSpeed = -0.3
                return cell
            }
        }
    }

    /// 一小片纸：白色的，颜色由粒子自己染
    private static func piece(_ size: CGSize, round: Bool) -> CGImage? {
        let scale: CGFloat = 2
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        if round {
            context.fillEllipse(in: rect)
        } else {
            context.fill(rect)
        }
        return context.makeImage()
    }
}
