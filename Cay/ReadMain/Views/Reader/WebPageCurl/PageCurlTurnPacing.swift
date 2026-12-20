import QuartzCore

/// 快速连点时卷页的播放速度。
///
/// `UIPageViewController` 的原生卷页转场时长不可调，而且一次卷页没结束时 UIKit 会丢弃新的
/// `setViewControllers`，所以点按只能排队。排队之后连点就会变成“一次一次慢慢卷”，手感发木。
/// 这里参考 Yuedu-reader 的做法（`ReaderTurnBurstPacer` / `ReaderTurnLayerClock`）：不改转场
/// 本身，只改承载卷页的图层时钟——连点节奏越快，卷页（包括已经在卷的那一次）跑得越快。
///
/// - **速度是渐变的**：每次点按只把当前速度往节奏要求的速度挪一半，所以 1× → 1.5× → 1.8×
///   这样加速，慢下来时也按同样方式回落，不会一跳一档。
/// - **正在卷的那一次也会加速**：下一次点按落下时立刻提速，不必等它按原速卷完。
struct PageCurlBurstPacer {
    /// 1× 时一次卷页的大致时长。按这个节奏连点就是 1×，快一倍就要求 2×。
    static let naturalTurnDuration: CFTimeInterval = 0.3
    static let maximumSpeed: Float = 3
    /// 每次点按把当前速度和节奏要求的速度拉近多少。1 就是“下一次直接跳到目标速度”。
    static let rampFraction: Float = 0.5
    /// 间隔超过这个时长就不算同一串连点，下一次点按回到 1×。
    static let pauseDuration: CFTimeInterval = 0.6

    private(set) var speed: Float = 1
    private var lastTapTime: CFTimeInterval?

    /// 记录一次用户点按，返回接下来卷页该用的速度。
    @discardableResult
    mutating func registerTap(at now: CFTimeInterval) -> Float {
        defer { lastTapTime = now }
        guard let lastTapTime else {
            speed = 1
            return speed
        }
        let gap = now - lastTapTime
        guard gap < Self.pauseDuration else {
            speed = 1
            return speed
        }
        // 同一瞬间落下的两次点按（例如连着点两下）：直接拉满。
        let rhythm = gap > 0.0001
            ? min(max(Float(Self.naturalTurnDuration / gap), 1), Self.maximumSpeed)
            : Self.maximumSpeed
        speed += (rhythm - speed) * Self.rampFraction
        return speed
    }
}

/// 在一层动画运行期间改变它的速度。
///
/// 只设 `CALayer.speed` 会整体缩放这一层的时间轴，正在跑的动画会瞬间跳到另一个进度点。
/// 在改动前后重新对齐一次时钟（`timeOffset` / `beginTime`），动画就能停在原处、只改变之后
/// 播放的快慢。卷页动画正是挂在这一层下的，所以连点提速走这里。
enum PageCurlLayerClock {
    static func setSpeed(_ speed: Float, on layer: CALayer, at now: CFTimeInterval = CACurrentMediaTime()) {
        let localNow = layer.convertTime(now, from: nil)
        let parentNow = layer.superlayer?.convertTime(now, from: nil) ?? now
        layer.timeOffset = localNow
        layer.beginTime = parentNow
        layer.speed = speed
    }

    /// 回到父层时钟。必须等这一层下没有动画在跑时再调用，否则动画会跟着时钟一起跳。
    static func reset(_ layer: CALayer) {
        layer.speed = 1
        layer.timeOffset = 0
        layer.beginTime = 0
    }
}
