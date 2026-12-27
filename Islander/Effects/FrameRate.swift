import QuartzCore

/// 岛上一直在放的动画用的帧率。
///
/// 不指定帧率的图层动画，系统按屏幕的刷新率合成（MacBook 的屏是 120 Hz，有的外接屏 144 Hz）：
/// 岛民自己的进程不费事，但窗口服务（WindowServer）每一帧都要重新合成一遍。
/// 实测（Mac mini、144 Hz）：屏幕顶上只放一个 14 点大的转圈，
///
///     不限帧率    WindowServer 多用 44% 的一个核
///     限到 60     多 9%
///     限到 30     多 1.4%
///     限到 15     量不出差别
///
/// 跟窗口多大、透不透明都没关系，只跟帧率有关。所以凡是会一直放下去的动画都要指定帧率：
/// 岛上这些东西只有十几个点大，30 帧看不出不顺。
enum IslandFrameRate {
    /// 位置、角度在变的：转圈、音量条、扫过去的光
    static let motion: Float = 30
    /// 只是明暗在慢慢变的：呼吸的圆点、发光
    static let fade: Float = 20
}

extension CAAnimation {
    /// 指定这个动画的帧率。一直在放的动画都要调（见 IslandFrameRate）
    @discardableResult
    func paced(_ framesPerSecond: Float) -> Self {
        preferredFrameRateRange = CAFrameRateRange(minimum: framesPerSecond, maximum: framesPerSecond,
                                                   preferred: framesPerSecond)
        return self
    }
}
