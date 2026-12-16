import QuartzCore
import UIKit

/// 翻页动画期间向系统申请高刷。
///
/// UIKit 的仿真卷页自己不声明帧率，Core Animation 就按需推断：实测常常只跑在 60fps，
/// 连点密集时还会掉到 30/20fps——这正是"卷页发涩、卡一帧"的主要来源。显示链接是文档里
/// 申请刷新率的方式：只要还有一条请求在屏上，Core Animation 就会把刷新率抬到最高。
///
/// 它每帧什么都不做，只负责在翻页期间占住这个请求，翻完立刻释放；翻页动画本身一点没改。
@MainActor
final class ReaderPageTurnFrameRate {
    /// 翻页期间希望跑到的帧率区间（ProMotion 屏为 80–120fps，非高刷屏自动退回 60fps）
    static let frameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    private let cooldown: RuntimeDuration
    private var link: CADisplayLink?
    private var cooldownTask: Task<Void, Never>?
    private var holds = 0

    init(cooldown: RuntimeDuration = .zero) {
        self.cooldown = cooldown
    }

    /// 当前是否有请求在屏上（测试用）
    var isActive: Bool { link != nil }

    /// 每次 `begin()` 配一次 `end()`：还有别的翻页占着时请求不会提前放掉。
    func begin() {
        holds += 1
        cooldownTask?.cancel()
        cooldownTask = nil
        guard link == nil else { return }
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = Self.frameRateRange
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func end() {
        guard holds > 0 else { return }
        holds -= 1
        guard holds == 0, link != nil else { return }
        if cooldown == .zero {
            invalidateLink()
            return
        }
        cooldownTask?.cancel()
        let delay = cooldown
        cooldownTask = Task { @MainActor [weak self] in
            try? await RuntimeSleep.sleep(for: delay)
            guard !Task.isCancelled, let self, self.holds == 0 else { return }
            self.cooldownTask = nil
            self.invalidateLink()
        }
    }

    /// 阅读器被拆掉时强制释放（可能正好停在翻页中间）。
    func reset() {
        holds = 0
        cooldownTask?.cancel()
        cooldownTask = nil
        invalidateLink()
    }

    private func invalidateLink() {
        link?.invalidate()
        link = nil
    }
}

/// CADisplayLink 会强引用 target，这里改用弱引用代理，避免阅读器被链接留住。
private final class DisplayLinkProxy: NSObject {
    private weak var target: ReaderPageTurnFrameRate?

    init(target: ReaderPageTurnFrameRate) {
        self.target = target
        super.init()
    }

    @objc func tick(_ link: CADisplayLink) {
        guard target != nil else {
            link.invalidate()
            return
        }
    }
}
