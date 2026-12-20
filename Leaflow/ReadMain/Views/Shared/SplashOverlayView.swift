import SwiftUI
import UIKit

/// 主题启动图（开屏图）覆盖层
///
/// 在 App 冷启动后、主界面之上全屏覆盖一张当前主题的启动图，停留主题设定的时长后淡出。
/// iOS 系统 `UILaunchScreen` 在进程就绪前渲染、无法主题化/轮换，所以这里用 SwiftUI 覆盖实现。
///
/// 为消除「系统启动屏消失 → 主界面首帧渲染完成」之间的空白：
/// - 选图在 `init()` 同步完成，可见状态直接作为 `@State` 初值，第一帧即有内容，不等 `onAppear`。
/// - 可见时铺满不透明黑底 + 图，挡住身后尚未绘制完成的主界面。
///
/// 仅冷启动显示一次：用进程级标志 `Self.hasShownThisLaunch` 保证从后台恢复（warm）不再弹出。
struct SplashOverlayView: View {
    /// 进程生命周期内是否已展示过（避免从后台恢复时重复弹出）
    @MainActor private static var hasShownThisLaunch = false

    private let splashImage: UIImage?
    private let duration: Double
    @State private var isVisible: Bool

    @MainActor
    init() {
        // 在视图初始化阶段同步决定是否展示、展示哪张，使第一帧即可见，避免空白等待。
        let resolved = Self.resolveSplash()
        self.splashImage = resolved?.image
        self.duration = resolved?.duration ?? 0
        _isVisible = State(initialValue: resolved != nil)
    }

    var body: some View {
        ZStack {
            if isVisible, let image = splashImage {
                Color.black
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
                    .ignoresSafeArea()
            }
        }
        .allowsHitTesting(isVisible)
        .onAppear { startTimerIfNeeded() }
    }

    /// 已确定要显示后，在上屏时启动倒计时并淡出。
    @MainActor
    private func startTimerIfNeeded() {
        guard isVisible, splashImage != nil else { return }
        let hold = max(0.25, duration)
        Task { @MainActor in
            try? await RuntimeSleep.sleep(for: .seconds(hold))
            isVisible = false
        }
    }

    /// 同步解析当前主题的启动图：返回选中的图与停留时长，不满足条件返回 nil。
    /// 顺序游标直接读写 UserDefaults，避免依赖 @AppStorage 的视图更新时机。
    @MainActor
    private static func resolveSplash() -> (image: UIImage, duration: Double)? {
        // UI automation validates the app's interactive first frame and must
        // not let a user-configured launch image mask the controls or consume
        // the first tap. This is confined to the diagnostic UI-test launch.
        guard ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] != "1" else { return nil }
        guard !hasShownThisLaunch else { return nil }

        let themeManager = AppThemeManager.shared
        let theme = themeManager.currentTheme
        let colorScheme = themeManager.appAppearanceColorScheme
        let splashImages = theme.splashImageDatas(for: colorScheme)
        guard theme.splashEnabled, !splashImages.isEmpty else { return nil }

        let image: UIImage?
        switch theme.splashRotation {
        case .random:
            image = theme.randomSplashImage(colorScheme: colorScheme)
        case .sequential:
            let key = "appThemeSplashSequentialIndex"
            let index = UserDefaults.standard.integer(forKey: key)
            image = theme.splashImage(forIndex: index, colorScheme: colorScheme)
            UserDefaults.standard.set((index + 1) % splashImages.count, forKey: key)
        }
        guard let image else { return nil }

        hasShownThisLaunch = true
        return (image, theme.splashDuration)
    }
}
