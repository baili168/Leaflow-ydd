import Combine
import SwiftUI
import AVFoundation
import MediaPlayer

/// TTS 全屏播放器视图 — 根据皮肤切换不同的完整 UI（与听书 AudioPlayerView 共用 AudioPlayerSkin 枚举）
struct TtsPlayerView<VM: TtsPlayable>: View {
    @ObservedObject var vm: VM
    @Binding var isPresented: Bool
    @Binding var showChapterList: Bool
    @Binding var showSettings: Bool
    @StateObject private var sleepTimer = TtsSleepTimer.shared

    @AppStorage("ttsPlayerSkin") private var skinRaw = AudioPlayerSkin.classic.rawValue
    private var skin: AudioPlayerSkin { AudioPlayerSkin(rawValue: skinRaw) ?? .classic }

    var body: some View {
        Group {
            switch skin {
            case .classic:
                TtsSkinClassic(vm: vm, skinRaw: $skinRaw,
                               showChapterList: $showChapterList,
                               showSettings: $showSettings,
                               sleepTimer: sleepTimer,
                               onDismiss: { isPresented = false },
                               onClose: { vm.stopSpeech() })
                    // 经典皮肤固定浅色外观，不随系统深浅色变化
                    .environment(\.appThemeColorSchemeOverride, .light)
                    .environment(\.colorScheme, .light)
            case .apple:
                TtsSkinApple(vm: vm, skinRaw: $skinRaw,
                             showChapterList: $showChapterList,
                             showSettings: $showSettings,
                             sleepTimer: sleepTimer,
                             onDismiss: { isPresented = false },
                             onClose: { vm.stopSpeech() })
            }
        }
        .navigationBarHidden(true)
        .lfOnChange(of: sleepTimer.shouldStop) { _, shouldStop in
            if shouldStop {
                sleepTimer.shouldStop = false
                vm.stopSpeech()
            }
        }
    }
}

// MARK: - TTS 睡眠定时器
@MainActor
final class TtsSleepTimer: ObservableObject {
    static let shared = TtsSleepTimer()

    @Published var mode: SleepTimerMode = .off { didSet { configure() } }
    @Published var remaining: TimeInterval = 0
    @Published var shouldStop = false

    @Published private var timer: Timer?

    /// 步进调整的上限与每次增减的分钟数
    static let maxMinutes = 180
    static let stepMinutes = 5

    var timerLabel: String {
        switch mode {
        case .off: return "定时"
        case .endOfChapter: return "本章结束"
        case .minutes:
            if remaining > 0 {
                let m = Int(remaining) / 60
                let s = Int(remaining) % 60
                return String(format: "%d:%02d", m, s)
            }
            return "定时"
        }
    }

    /// 当前设定的分钟数（关闭或"本章结束"时为 0），供步进控件读取。
    var configuredMinutes: Int {
        if case .minutes(let m) = mode { return m }
        return 0
    }

    /// 运行中剩余时间的 mm:ss 文本，作为倒计时参考；未运行时返回 nil。
    var countdownText: String? {
        guard case .minutes = mode, remaining > 0 else { return nil }
        let m = Int(remaining) / 60
        let s = Int(remaining) % 60
        return String(format: "%d:%02d", m, s)
    }

    /// 直接设定分钟数（0 = 关闭），自动钳制到 [0, maxMinutes]。
    func setMinutes(_ minutes: Int) {
        let clamped = max(0, min(Self.maxMinutes, minutes))
        mode = clamped == 0 ? .off : .minutes(clamped)
    }

    /// 在当前设定基础上按分钟增减（从"关闭"或"本章结束"开始则以 0 为基准）。
    func adjustMinutes(by delta: Int) {
        setMinutes(configuredMinutes + delta)
    }

    /// 外部在章节结束时调用，处理"本章结束"模式
    func notifyChapterEnd() {
        _ = consumeChapterEndIfNeeded()
    }

    /// 自动跳章前调用：若处于"本章结束"模式，触发停止并返回 true（调用方应中止自动跳章）。
    @discardableResult
    func consumeChapterEndIfNeeded() -> Bool {
        if case .endOfChapter = mode {
            shouldStop = true
            mode = .off
            return true
        }
        return false
    }

    private func configure() {
        timer?.invalidate()
        timer = nil

        switch mode {
        case .off:
            remaining = 0
        case .minutes(let mins):
            remaining = TimeInterval(mins * 60)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.remaining -= 1
                    if self.remaining <= 0 {
                        self.shouldStop = true
                        self.mode = .off
                    }
                }
            }
        case .endOfChapter:
            remaining = 0
        }
    }
}

/// TTS 定时菜单（复用 SleepTimerMode 枚举）
struct TtsSleepTimerMenu<Label: View>: View {
    @ObservedObject var sleepTimer: TtsSleepTimer
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            Button { sleepTimer.mode = .off } label: {
                HStack {
                    Text("关闭")
                    if sleepTimer.mode == .off { Image(systemName: "checkmark") }
                }
            }
            ForEach([10, 15, 20, 30, 45, 60, 90, 120], id: \.self) { m in
                Button { sleepTimer.mode = .minutes(m) } label: {
                    HStack {
                        Text("\(m) 分钟")
                        if case .minutes(let v) = sleepTimer.mode, v == m {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Button { sleepTimer.mode = .endOfChapter } label: {
                HStack {
                    Text("本章结束")
                    if case .endOfChapter = sleepTimer.mode {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: { label() }
    }
}

// MARK: - TTS 进度条（视觉风格匹配 AudioProgressBar）

struct TtsProgressBar: View {
    let progress: Double
    let progressText: String
    let trackColor: Color
    let fillColor: Color
    let thumbColor: Color
    let textColor: Color
    var trackHeight: CGFloat = 4
    var showThumb: Bool = true

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let trackH: CGFloat = trackHeight
            let pct = min(max(progress, 0), 1)
            let filled = w * pct

            VStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Capsule().fill(trackColor).frame(width: w, height: trackH)
                    Capsule().fill(fillColor).frame(width: max(filled, trackH), height: trackH)
                    if showThumb {
                        Circle()
                            .fill(thumbColor)
                            .frame(width: 10, height: 10)
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                            .offset(x: max(0, filled - 5))
                    }
                }
                .frame(width: w, height: 20)

                HStack {
                    Text(progressText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(textColor)
                    Spacer()
                }
            }
        }
        .frame(height: 48)
    }
}

// MARK: - Shared TTS Player Helpers

struct TtsProgress {
    let ratio: Double
    let text: String
}

@MainActor
func ttsProgress(vm: some TtsPlayable) -> TtsProgress {
    let coordinator = vm.readAloudCoordinator
    let total = coordinator.totalSegmentCount
    let current = coordinator.currentSegmentIndex
    return TtsProgress(
        ratio: coordinator.progress,
        text: total > 0 ? "\(current + 1) / \(total) 段" : "未开始"
    )
}

// MARK: - 用户可见倍速（与朗读设置页保持单一真源）

/// 系统 TTS 原始 rate → 用户可见倍速的非线性映射。设置页与快捷面板共用此实现，避免两套刻度漂移。
func systemTtsRateToMultiplier(_ rate: Float) -> Float {
    ReadAloudPreferences.systemRateToMultiplier(rate)
}

/// 用户可见倍速 → 系统 TTS 原始 rate（`systemTtsRateToMultiplier` 的逆映射）。
func systemTtsMultiplierToRate(_ multiplier: Float) -> Float {
    ReadAloudPreferences.systemMultiplierToRate(multiplier)
}

/// 当前引擎下的用户可见倍速：在线 TTS 直接用 speechRate（0.1–3.0），系统 TTS 走非线性映射（0.5–5.0）。
@MainActor
func ttsUserSpeed(vm: some TtsPlayable) -> Float {
    switch vm.readAloudCoordinator.activeEngine ?? vm.readAloudPreferences.selectedEngine {
    case .http:
        vm.readAloudPreferences.httpRate
    case .system:
        systemTtsRateToMultiplier(vm.readAloudPreferences.systemRate)
    }
}

/// 写入用户可见倍速，按当前引擎换算。与设置页滑块行为一致。
@MainActor
func ttsSetUserSpeed(vm: some TtsPlayable, speed: Float) {
    switch vm.readAloudCoordinator.activeEngine ?? vm.readAloudPreferences.selectedEngine {
    case .http:
        vm.readAloudPreferences.setHTTPRate(speed)
    case .system:
        vm.readAloudPreferences.setSystemRate(systemTtsMultiplierToRate(speed))
    }
    vm.readAloudCoordinator.settingsDidChange()
}

/// 当前引擎下用户可见倍速的取值范围（在线 0.1–3.0，系统 0.5–5.0）。
@MainActor
func ttsUserSpeedRange(vm: some TtsPlayable) -> ClosedRange<Float> {
    return switch vm.readAloudCoordinator.activeEngine ?? vm.readAloudPreferences.selectedEngine {
    case .http: 0.1...3.0
    case .system: 0.5...5.0
    }
}

@MainActor
func ttsTogglePlayPause(vm: some TtsPlayable) {
    guard !vm.isSpeechPreparing else { return }
    let isPlaying = vm.isAnySpeaking && !vm.isAnyPaused
    let isPaused = vm.isAnySpeaking && vm.isAnyPaused
    if isPlaying {
        vm.readAloudCoordinator.pause()
    } else if isPaused {
        vm.readAloudCoordinator.resume()
    } else {
        vm.toggleSpeech()
    }
}

@MainActor
func ttsPrevChapter(vm: some TtsPlayable) {
    vm.readAloudCoordinator.changeChapter(by: -1)
}

@MainActor
func ttsNextChapter(vm: some TtsPlayable) {
    vm.readAloudCoordinator.changeChapter(by: 1)
}

// MARK: - 经典皮肤（浅色背景，匹配 AudioSkinClassic 布局）

struct TtsSkinClassic<VM: TtsPlayable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared
    @ObservedObject var vm: VM
    @Binding var skinRaw: String
    @Binding var showChapterList: Bool
    @Binding var showSettings: Bool
    @ObservedObject var sleepTimer: TtsSleepTimer
    var onDismiss: () -> Void
    var onClose: () -> Void

    private let accent = Color(red: 0.92, green: 0.28, blue: 0.25)
    private var isPreparing: Bool { vm.isSpeechPreparing }
    private var isPlaying: Bool { vm.isAnySpeaking && !vm.isAnyPaused }
    private var skin: AudioPlayerSkin { AudioPlayerSkin(rawValue: skinRaw) ?? .classic }
    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }
    private var primaryTextColor: Color { themeManager.primaryTextColor(for: themeColorScheme) }
    private var secondaryTextColor: Color { themeManager.secondaryTextColor(for: themeColorScheme) }

    var body: some View {
        GeometryReader { geometry in
            content(in: geometry)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background { playerBackground }
    }

    @ViewBuilder
    private func content(in geometry: GeometryProxy) -> some View {
        let progress = ttsProgress(vm: vm)
        let speed = ttsUserSpeed(vm: vm)
        let screenW = geometry.size.width
        let screenH = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
        let pad: CGFloat = 28
        let cw = screenW - pad * 2

        VStack(spacing: 0) {
            // 顶栏
            HStack(spacing: 4) {
                Button { onClose() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(primaryTextColor.opacity(0.5))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(primaryTextColor.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止朗读")
                .accessibilityIdentifier("tts.player.fullscreen.stop")
                Button { onDismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(primaryTextColor.opacity(0.6))
                        .frame(width: 36, height: 36)
                }.buttonStyle(.plain)
                Spacer()
                skinSwitcher
            }
            .padding(.top, 4)

            Spacer(minLength: 12)

            // 封面
            let coverSize = min(cw, screenH * 0.36)
            CachedAsyncImage(url: vm.ttsCoverUrl, book: vm.ttsCoverBook, placeholder: Image(systemName: "waveform"))
                .aspectRatio(contentMode: .fill)
                .frame(width: coverSize, height: coverSize)
                .clipShape(RoundedRectangle(cornerRadius: coverSize * 0.06, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 24, y: 12)

            Spacer(minLength: 24)

            // 信息
            VStack(spacing: 6) {
                Text(vm.ttsChapterName(at: vm.currentChapterIndex) ?? "")
                    .font(.system(size: 22, weight: .bold))
                    .appThemeText(.primary).lineLimit(1)
                Text(audioSubtitle(author: vm.ttsBookAuthor, chapterIndex: vm.currentChapterIndex, chapterCount: vm.ttsChapterCount))
                    .font(.system(size: 15, weight: .medium))
                    .appThemeText(.secondary).lineLimit(1)
            }

            // 倍速
            Menu {
                AudioSpeedMenu(currentSpeed: speed) { ttsSetUserSpeed(vm: vm, speed: $0) }
            } label: {
                Text(audioSpeedLabel(Double(speed)))
                    .font(.system(size: 13, weight: .semibold))
                    .appThemeText(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().fill(Color(.systemGray5)))
            }
            .padding(.top, 8)

            // 进度条（样式匹配 AudioProgressBar）
            TtsProgressBar(
                progress: progress.ratio,
                progressText: progress.text,
                trackColor: primaryTextColor.opacity(0.1),
                fillColor: accent,
                thumbColor: primaryTextColor,
                textColor: secondaryTextColor
            ).padding(.top, 24)

            Spacer(minLength: 16)

            // 播控
            HStack(spacing: 0) {
                skipBtn("backward.fill", fg: primaryTextColor) { ttsPrevChapter(vm: vm) }
                Button { ttsTogglePlayPause(vm: vm) } label: {
                    ZStack {
                        Circle().fill(primaryTextColor).frame(width: 72, height: 72)
                        if isPreparing {
                            ProgressView()
                                .controlSize(.regular)
                                .tint(Color(UIColor.systemBackground))
                        } else {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(Color(UIColor.systemBackground))
                                .offset(x: isPlaying ? 0 : 2)
                                .lfSymbolReplaceTransition()
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isPreparing)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(isPlaying ? "暂停朗读" : "继续朗读")
                .accessibilityIdentifier("tts.player.fullscreen.playPause")
                .accessibilityValue(isPreparing ? "preparing" : (isPlaying ? "playing" : "paused"))
                skipBtn("forward.fill", fg: primaryTextColor) { ttsNextChapter(vm: vm) }
            }

            Spacer(minLength: 12)

            // 底栏（同 AudioSkinClassic 风格，icon-only）
            let tint = primaryTextColor.opacity(0.5)
            let activeTint = primaryTextColor
            HStack(spacing: 0) {
                bottomBtn("gearshape", fg: tint) { showSettings = true }

                TtsSleepTimerMenu(sleepTimer: sleepTimer) {
                    Image(systemName: sleepTimer.mode == .off ? "moon" : "moon.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(sleepTimer.mode == .off ? tint : activeTint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }

                bottomBtn("list.bullet", fg: tint) { showChapterList = true }
            }.frame(height: 44)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, pad)
        .frame(width: screenW)
        .frame(maxHeight: .infinity)
    }

    private var playerBackground: some View {
        // 浅色封面模糊背景
        ZStack {
            Color(white: 0.96)
            CachedAsyncImage(url: vm.ttsCoverUrl, book: vm.ttsCoverBook, placeholder: Image(systemName: "waveform"))
                .aspectRatio(contentMode: .fill)
                .blur(radius: 100).scaleEffect(2.0).clipped()
                .saturation(0.6).opacity(0.45)
            LinearGradient(
                stops: [.init(color: .white.opacity(0.5), location: 0),
                        .init(color: .white.opacity(0.15), location: 0.5),
                        .init(color: .white.opacity(0.3), location: 1)],
                startPoint: .top, endPoint: .bottom)
        }.ignoresSafeArea()
    }

    private var skinSwitcher: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.4)) { skinRaw = skin.next.rawValue }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: skin.icon).font(.system(size: 13, weight: .semibold))
                Text(skin.displayName).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(primaryTextColor.opacity(0.6))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(.black.opacity(0.06)))
        }.buttonStyle(.plain)
    }

    private func skipBtn(_ icon: String, fg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 30, weight: .bold))
                .foregroundStyle(fg)
                .frame(maxWidth: .infinity).frame(height: 60)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func bottomBtn(_ icon: String, fg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 22))
                .foregroundStyle(fg)
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - Apple 皮肤（深色模糊背景，匹配 AudioSkinApple 布局）

struct TtsSkinApple<VM: TtsPlayable>: View {
    @ObservedObject var vm: VM
    @Binding var skinRaw: String
    @Binding var showChapterList: Bool
    @Binding var showSettings: Bool
    @ObservedObject var sleepTimer: TtsSleepTimer
    var onDismiss: () -> Void
    var onClose: () -> Void

    private var isPreparing: Bool { vm.isSpeechPreparing }
    private var isPlaying: Bool { vm.isAnySpeaking && !vm.isAnyPaused }
    private var skin: AudioPlayerSkin { AudioPlayerSkin(rawValue: skinRaw) ?? .apple }

    var body: some View {
        GeometryReader { geometry in
            content(in: geometry)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background { playerBackground }
    }

    @ViewBuilder
    private func content(in geometry: GeometryProxy) -> some View {
        let progress = ttsProgress(vm: vm)
        let screenW = geometry.size.width
        let pad: CGFloat = 28
        let progressToControlsGap: CGFloat = 32
        let controlsToVolumeGap: CGFloat = 32
        let bottomControlHeight: CGFloat = 60
        let bottomIconSize: CGFloat = 24
        let bottomIconFrame: CGFloat = 48
        let bottomBarOffset: CGFloat = 8

        VStack(spacing: 0) {
            // 顶栏
            HStack(spacing: 4) {
                Button { onClose() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止朗读")
                .accessibilityIdentifier("tts.player.fullscreen.stop")
                Button { onDismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                skinSwitcher
            }
            .padding(.horizontal, pad)

            Spacer(minLength: 20)

            // 大方形封面
            let coverW = screenW - pad * 2
            CachedAsyncImage(url: vm.ttsCoverUrl, book: vm.ttsCoverBook, placeholder: Image(systemName: "waveform"))
                .aspectRatio(contentMode: .fill)
                .frame(width: coverW, height: coverW)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
                .allowsHitTesting(false)

            Spacer(minLength: 24)

            // 标题
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vm.ttsChapterName(at: vm.currentChapterIndex) ?? "")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(audioSubtitle(author: vm.ttsBookAuthor, chapterIndex: vm.currentChapterIndex, chapterCount: vm.ttsChapterCount))
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, pad)

            // 进度条（样式匹配 AudioProgressBar 白色风格）
            TtsProgressBar(
                progress: progress.ratio,
                progressText: progress.text,
                trackColor: .white.opacity(0.2),
                fillColor: Color.white.opacity(0.85),
                thumbColor: .white,
                textColor: .white.opacity(0.45),
                trackHeight: 6,
                showThumb: false
            )
            .padding(.horizontal, pad)
            .padding(.top, 14)

            Spacer(minLength: progressToControlsGap)

            // 播控
            HStack(spacing: 0) {
                Button { ttsPrevChapter(vm: vm) } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)

                Button { ttsTogglePlayPause(vm: vm) } label: {
                    Group {
                        if isPreparing {
                            ProgressView()
                                .controlSize(.large)
                                .tint(.white)
                        } else {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 44, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: isPlaying ? 0 : 3)
                                .lfSymbolReplaceTransition()
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isPreparing)
                .accessibilityLabel(isPlaying ? "暂停朗读" : "继续朗读")
                .accessibilityIdentifier("tts.player.fullscreen.playPause")
                .accessibilityValue(isPreparing ? "preparing" : (isPlaying ? "playing" : "paused"))

                Button { ttsNextChapter(vm: vm) } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, pad + 16)

            Spacer(minLength: controlsToVolumeGap)

            // 音量条（纯 SwiftUI 替代 MPVolumeView）
            TtsVolumeSlider(trackHeight: 6, showThumb: false)
                .padding(.horizontal, pad)

            Spacer(minLength: 14)

            // 底栏（3 个图标）
            HStack(spacing: 0) {
                bottomIconBtn("quote.bubble", iconSize: bottomIconSize, iconFrame: bottomIconFrame, minHeight: bottomControlHeight) {
                    showChapterList = true
                }

                TtsSleepTimerMenu(sleepTimer: sleepTimer) {
                    Image(systemName: sleepTimer.mode == .off ? "moon" : "moon.fill")
                        .font(.system(size: bottomIconSize, weight: .medium))
                        .frame(width: bottomIconFrame, height: bottomIconFrame)
                    .foregroundStyle(sleepTimer.mode == .off ? .white.opacity(0.5) : .white)
                    .frame(maxWidth: .infinity, minHeight: bottomControlHeight)
                    .contentShape(Rectangle())
                }

                bottomIconBtn("gearshape", iconSize: bottomIconSize, iconFrame: bottomIconFrame, minHeight: bottomControlHeight) {
                    showSettings = true
                }
            }
            .padding(.horizontal, pad)
            .padding(.bottom, 0)
            .offset(y: bottomBarOffset)
        }
        .frame(width: screenW)
        .frame(maxHeight: .infinity)
    }

    private var playerBackground: some View {
        // 深色封面模糊背景
        CachedAsyncImage(url: vm.ttsCoverUrl, book: vm.ttsCoverBook, placeholder: Image(systemName: "waveform"))
            .aspectRatio(contentMode: .fill)
            .blur(radius: 80)
            .scaleEffect(1.4)
            .saturation(0.7)
            .drawingGroup()
            .overlay(Color.black.opacity(0.35))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private var skinSwitcher: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.4)) { skinRaw = skin.next.rawValue }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: skin.icon).font(.system(size: 13, weight: .semibold))
                Text(skin.displayName).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(.white.opacity(0.1)))
        }.buttonStyle(.plain)
    }

    private func bottomIconBtn(
        _ icon: String,
        iconSize: CGFloat,
        iconFrame: CGFloat,
        minHeight: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .frame(width: iconFrame, height: iconFrame)
                .foregroundStyle(.white.opacity(0.5))
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - 纯 SwiftUI 系统音量滑块（避免 MPVolumeView 的触摸冲突）

struct TtsVolumeSlider: View {
    var trackHeight: CGFloat = 4
    var showThumb: Bool = true
    @State private var volume: Float = AVAudioSession.sharedInstance().outputVolume
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.4))
            GeometryReader { geo in
                let w = geo.size.width
                let filled = w * CGFloat(volume)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.2))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(.white.opacity(0.85))
                        .frame(width: max(filled, trackHeight), height: trackHeight)
                    if showThumb {
                        Circle()
                            .fill(.white)
                            .frame(width: isDragging ? 14 : 8, height: isDragging ? 14 : 8)
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                            .offset(x: max(0, filled - (isDragging ? 7 : 4)))
                            .animation(.easeInOut(duration: 0.15), value: isDragging)
                    }
                }
                .frame(height: 32)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDragging = true
                            let pct = Float(max(0, min(1, value.location.x / w)))
                            volume = pct
                            setSystemVolume(pct)
                        }
                        .onEnded { _ in isDragging = false }
                )
            }
            .frame(height: 32)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.4))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SystemVolumeDidChange"))) { note in
            if !isDragging, let vol = note.userInfo?["Volume"] as? Float {
                volume = vol
            }
        }
        .onAppear {
            volume = AVAudioSession.sharedInstance().outputVolume
        }
    }

    private func setSystemVolume(_ vol: Float) {
        // 通过隐藏的 MPVolumeView 设置系统音量（不显示 HUD）
        let volumeView = MPVolumeView(frame: .zero)
        for subview in volumeView.subviews {
            if let slider = subview as? UISlider {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
                    slider.value = vol
                }
                break
            }
        }
    }
}

// MARK: - 朗读快捷设置面板（朗读时从底部弹出，复用快捷设置页的液态玻璃风格）

/// 朗读时的快捷设置面板：定时、切换语音/引擎、倍速、播控等。
/// 视觉风格对齐 `ReaderQuickSettingsPanel`（外层液态玻璃卡片 + 内层次级面板）。
struct ReaderTtsQuickSettingsPanel<VM: TtsPlayable>: View {
    @ObservedObject var vm: VM
    @StateObject private var sleepTimer = TtsSleepTimer.shared
    @Environment(\.colorScheme) private var colorScheme

    let onOpenPlayer: () -> Void
    let onSettings: () -> Void
    let onStop: () -> Void

    private var isPreparing: Bool { vm.isSpeechPreparing }
    private var isPlaying: Bool { vm.isAnySpeaking && !vm.isAnyPaused }

    private func headerRow(progress: TtsProgress) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isPlaying ? "waveform" : "waveform.slash")
                .font(.system(size: 15, weight: .semibold))
                .lfVariableColorSymbolEffect(isActive: isPlaying)
                .appThemeAccent()
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(vm.ttsChapterName(at: vm.currentChapterIndex) ?? "朗读中")
                    .font(.readerUI(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .appThemeText(.primary)

                Text(progress.text)
                    .font(.readerUI(size: 11, weight: .medium))
                    .appThemeText(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onStop()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .appThemeText(.primary)
                    .frame(width: 30, height: 30)
                    .background(
                        Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("停止朗读")
            .accessibilityIdentifier("tts.player.stop")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tts.player.status")
        .accessibilityValue(isPreparing ? "preparing" : (isPlaying ? "playing" : "paused"))
    }

    private var playbackRow: some View {
        HStack(spacing: 0) {
            playbackButton(systemImage: "backward.fill", size: 22) {
                ttsPrevChapter(vm: vm)
            }

            Button {
                ttsTogglePlayPause(vm: vm)
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 52, height: 52)
                    if isPreparing {
                        ProgressView()
                            .controlSize(.regular)
                            .tint(.white)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: isPlaying ? 0 : 1.5)
                            .lfSymbolReplaceTransition()
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tts.player.playPause")
            .disabled(isPreparing)
            .frame(maxWidth: .infinity)

            playbackButton(systemImage: "forward.fill", size: 22) {
                ttsNextChapter(vm: vm)
            }
        }
    }

    private func playbackButton(systemImage: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .bold))
                .appThemeText(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var speedStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: "speedometer")
                .font(.system(size: 12, weight: .semibold))
                .appThemeText(.secondary)
                .frame(width: 18)

            Slider(
                value: Binding(
                    get: { Double(ttsUserSpeed(vm: vm)) },
                    set: { ttsSetUserSpeed(vm: vm, speed: Float($0)) }
                ),
                in: Double(speedRange.lowerBound)...Double(speedRange.upperBound),
                step: 0.1
            )
            .tint(.accentColor)

            Text(audioSpeedLabel(Double(currentSpeed)))
                .font(.readerUI(size: 13, weight: .semibold))
                .appThemeText(.primary)
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }

    private var currentSpeed: Float { ttsUserSpeed(vm: vm) }
    private var speedRange: ClosedRange<Float> { ttsUserSpeedRange(vm: vm) }

    private var timerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: sleepTimer.mode == .off ? "moon" : "moon.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(sleepTimer.mode == .off ? Color.secondary : Color.accentColor)
                .frame(width: 18)

            // 步进减
            timerStepButton(systemImage: "minus") {
                sleepTimer.adjustMinutes(by: -TtsSleepTimer.stepMinutes)
            }
            .disabled(sleepTimer.configuredMinutes == 0)

            // 中间状态：倒计时参考 / 已设定分钟数 / 本章结束 / 关闭
            VStack(spacing: 1) {
                Text(timerPrimaryText)
                    .font(.readerUI(size: 14, weight: .semibold))
                    .appThemeText(.primary)
                    .monospacedDigit()
                if let sub = timerSecondaryText {
                    Text(sub)
                        .font(.readerUI(size: 10, weight: .medium))
                        .appThemeText(.secondary)
                }
            }
            .frame(maxWidth: .infinity)

            // 步进加
            timerStepButton(systemImage: "plus") {
                sleepTimer.adjustMinutes(by: TtsSleepTimer.stepMinutes)
            }
            .disabled(sleepTimer.configuredMinutes >= TtsSleepTimer.maxMinutes)

            // 本章结束（切换）
            Button {
                sleepTimer.mode = (sleepTimer.mode == .endOfChapter) ? .off : .endOfChapter
            } label: {
                Text("本章")
                    .font(.readerUI(size: 12, weight: .medium))
                    .appThemeTextOrWhite(.primary, inverted: sleepTimer.mode == .endOfChapter)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        Capsule()
                            .fill(sleepTimer.mode == .endOfChapter ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var timerPrimaryText: String {
        switch sleepTimer.mode {
        case .off: return "定时关闭"
        case .endOfChapter: return "本章结束"
        case .minutes:
            return sleepTimer.countdownText ?? "\(sleepTimer.configuredMinutes) 分钟"
        }
    }

    private var timerSecondaryText: String? {
        // 运行中同时显示设定值作为参考
        if case .minutes = sleepTimer.mode, sleepTimer.countdownText != nil {
            return "共 \(sleepTimer.configuredMinutes) 分钟"
        }
        return nil
    }

    private func timerStepButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .appThemeText(.primary)
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
                )
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let progress = ttsProgress(vm: vm)
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                headerRow(progress: progress)

                Divider()
                    .overlay(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.1))

                playbackRow

                Divider()
                    .overlay(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.1))

                speedStrip

                Divider()
                    .overlay(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.1))

                timerRow
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
            )

            quickActionGrid
        }
        .padding(14)
        .readerToolbarCard(cornerRadius: 24)
        .frame(maxWidth: 500)
        .padding(.horizontal, 12)
    }

    private var quickActionGrid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
            spacing: 8
        ) {
            voiceMenu

            tileButton(title: "播放器", systemImage: "play.rectangle.on.rectangle", action: onOpenPlayer)
            tileButton(title: "朗读设置", systemImage: "gearshape", action: onSettings)
        }
    }

    private var voiceMenu: some View {
        Menu {
            Picker("切换语音", selection: voiceSelectionBinding) {
                Section("系统语音") {
                    ForEach(vm.readAloudPreferences.availableSystemVoices) { voice in
                        Text(vm.readAloudPreferences.voiceDisplayName(voice))
                            .tag("system:\(voice.id)")
                    }
                }
                if !vm.httpTtsSources.isEmpty {
                    Section("在线引擎") {
                        ForEach(vm.httpTtsSources, id: \.numericId) { source in
                            Text(source.name)
                                .tag("http:\(source.numericId)")
                        }
                    }
                }
            }
        } label: {
            tileLabel(title: "切换语音", systemImage: "person.wave.2", isActive: false)
        }
    }

    /// 统一的语音/引擎选择绑定：system:<id> = 系统 TTS 某语音，http:<name> = 在线引擎源。
    private var voiceSelectionBinding: Binding<String> {
        Binding(
            get: {
                if case .http(let sourceID) = vm.readAloudPreferences.selectedEngine {
                    return "http:\(sourceID)"
                }
                return "system:\(vm.readAloudPreferences.systemVoiceIdentifier)"
            },
            set: { newValue in
                if newValue.hasPrefix("http:") {
                    guard let sourceID = Int64(newValue.dropFirst("http:".count)),
                          vm.httpTtsSources.contains(where: { $0.numericId == sourceID }) else { return }
                    vm.readAloudCoordinator.selectEngine(.http(sourceID: sourceID))
                } else if newValue.hasPrefix("system:") {
                    let voiceId = String(newValue.dropFirst("system:".count))
                    vm.readAloudCoordinator.selectEngine(.system(voiceIdentifier: voiceId))
                }
            }
        )
    }

    private func tileButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            tileLabel(title: title, systemImage: systemImage, isActive: false)
        }
        .buttonStyle(.plain)
    }

    private func tileLabel(title: String, systemImage: String, isActive: Bool) -> some View {
        VStack(spacing: 5) {
            Group {
                if isActive {
                    Image(systemName: systemImage)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Image(systemName: systemImage)
                }
            }
            .font(.system(size: 16, weight: .semibold))
            .frame(height: 18)

            Text(title)
                .font(.readerUI(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .appThemeText(.primary)
        .frame(maxWidth: .infinity)
        .frame(height: 54)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
