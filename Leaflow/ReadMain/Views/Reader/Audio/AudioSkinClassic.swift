import SwiftUI
import AVKit

/// 经典皮肤 — Apple Music 风格，浅色背景，方形封面，红色进度条
struct AudioSkinClassic: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject var vm: AudioPlayerViewModel
    @Binding var skinRaw: String
    @Binding var showChapterList: Bool
    @Binding var showChangeSource: Bool
    @Binding var showAddToBookshelf: Bool
    let dismiss: DismissAction

    private let accent = Color(red: 0.92, green: 0.28, blue: 0.25)

    private var isPlaying: Bool { vm.audioService.isPlaying && !vm.audioService.isPaused }
    private var skin: AudioPlayerSkin { AudioPlayerSkin(rawValue: skinRaw) ?? .classic }
    @ObservedObject private var themeManager = AppThemeManager.shared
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
        Group {
            if let error = vm.loadError {
                ReaderErrorView(textColor: primaryTextColor, message: error, onDismiss: { dismiss() }) {
                    ReaderRetryButton { vm.loadError = nil; Task { await vm.loadBook() } }
                }
            } else {
                let screenW = geometry.size.width
                let screenH = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
                let pad: CGFloat = 28
                let cw = screenW - pad * 2

                VStack(spacing: 0) {
                    // Top bar
                    HStack {
                        Button { vm.saveProgress(); dismiss() } label: {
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

                    // 封面 — 大方形圆角
                    let coverSize = min(cw, screenH * 0.36)
                    CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book, placeholder: Image(systemName: "waveform"))
                        .aspectRatio(contentMode: .fill)
                        .frame(width: coverSize, height: coverSize)
                        .clipShape(RoundedRectangle(cornerRadius: coverSize * 0.06, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 24, y: 12)
                        .overlay { loadingOverlay(size: coverSize, cornerRadius: coverSize * 0.06) }

                    Spacer(minLength: 24)

                    // 信息
                    VStack(spacing: 6) {
                        Text(vm.chapterTitle)
                            .font(.system(size: 22, weight: .bold))
                            .appThemeText(.primary).lineLimit(1)
                        Text(audioSubtitle(author: vm.book.author, chapterIndex: vm.currentChapterIndex, chapterCount: vm.chapters.count))
                            .font(.system(size: 15, weight: .medium))
                            .appThemeText(.secondary).lineLimit(1)
                    }

                    // 倍速
                    speedBadge(fg: secondaryTextColor, bg: Color(.systemGray5))
                        .padding(.top, 8)

                    // 进度条
                    AudioProgressBar(
                        progress: vm.audioService.progressRatio,
                        buffered: vm.audioService.bufferedTime,
                        duration: vm.audioService.duration,
                        currentTime: vm.audioService.currentTime,
                        trackColor: primaryTextColor.opacity(0.1),
                        bufferColor: primaryTextColor.opacity(0.15),
                        fillColor: accent,
                        thumbColor: primaryTextColor,
                        timeColor: secondaryTextColor,
                        onSeek: { vm.audioService.seek(to: $0) }
                    ).padding(.top, 24)

                    Spacer(minLength: 16)

                    // 播控
                    HStack(spacing: 0) {
                        skipBtn("backward.fill", size: 30) { Task { await vm.previousChapter() } }
                        playPauseBtn(filled: true, bg: primaryTextColor, fg: Color(UIColor.systemBackground), size: 72, iconSize: 28)
                        skipBtn("forward.fill", size: 30) { Task { await vm.nextChapter() } }
                    }

                    Spacer(minLength: 12)

                    // 底栏
                    bottomBar(tint: primaryTextColor.opacity(0.5), activeTint: accent,
                              airplayTint: UIColor(primaryTextColor).withAlphaComponent(0.5),
                              airplayActive: UIColor(red: 0.92, green: 0.28, blue: 0.25, alpha: 1))
                        .padding(.bottom, 8)
                }
                .padding(.horizontal, pad)
                .frame(width: screenW)
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var playerBackground: some View {
        // 浅色封面模糊背景
        ZStack {
            Color(white: 0.96)
            CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book, placeholder: Image(systemName: "waveform"))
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

    // MARK: - 子组件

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

    private func speedBadge(fg: Color, bg: Color) -> some View {
        Menu {
            AudioSpeedMenu(currentSpeed: vm.audioService.playbackSpeed) { vm.audioService.playbackSpeed = $0 }
        } label: {
            Text(audioSpeedLabel(Double(vm.audioService.playbackSpeed)))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(fg)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(bg))
        }
    }

    private func skipBtn(_ icon: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .bold))
                .appThemeText(.primary)
                .frame(maxWidth: .infinity).frame(height: 60)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func playPauseBtn(filled: Bool, bg: Color, fg: Color, size: CGFloat, iconSize: CGFloat) -> some View {
        Button { vm.togglePlayPause() } label: {
            ZStack {
                Circle().fill(bg).frame(width: size, height: size)
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(fg)
                    .offset(x: isPlaying ? 0 : 2)
                    .lfSymbolReplaceTransition()
            }
        }.buttonStyle(.plain).frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func loadingOverlay(size: CGFloat, cornerRadius: CGFloat) -> some View {
        if vm.audioService.isLoading || vm.loadingMessage != nil {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AppThemeSurface.fill(opacity: 0.72)).frame(width: size, height: size)
                .overlay {
                    VStack(spacing: 10) {
                        ProgressView().tint(primaryTextColor).scaleEffect(1.1)
                        Text(vm.loadingMessage ?? "正在处理").font(.system(size: 13, weight: .medium)).appThemeText(.secondary)
                    }
                }
        }
    }

    private func bottomBar(tint: Color, activeTint: Color, airplayTint: UIColor, airplayActive: UIColor) -> some View {
        HStack(spacing: 0) {
            Menu {
                if !vm.isBookInBookshelf {
                    Button { showAddToBookshelf = true } label: { Label("加入书架", systemImage: "plus") }
                }
                Button { showChangeSource = true } label: { Label("换源", systemImage: "arrow.triangle.2.circlepath") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 22)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }

            Button {
                if !vm.isBookInBookshelf { showAddToBookshelf = true }
            } label: {
                Image(systemName: vm.isBookInBookshelf ? "heart.fill" : "heart").font(.system(size: 22))
                    .foregroundStyle(vm.isBookInBookshelf ? activeTint : tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain)

            Button { showChangeSource = true } label: {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 22)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain)

            AudioTimerMenu(audioService: vm.audioService) {
                Image(systemName: vm.audioService.sleepTimerMode == .off ? "moon" : "moon.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(vm.audioService.sleepTimerMode == .off ? tint : activeTint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }

            AudioAirPlayButton(tintColor: airplayTint, activeTintColor: airplayActive)
                .frame(maxWidth: .infinity).frame(height: 44)

            Button { showChapterList = true } label: {
                Image(systemName: "list.bullet").font(.system(size: 22)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.frame(height: 44)
    }
}
