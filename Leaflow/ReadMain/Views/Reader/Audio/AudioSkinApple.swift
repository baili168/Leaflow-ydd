import SwiftUI
import AVKit

/// Apple Music 风格皮肤 — 封面模糊背景、大方形封面、简洁白色播控、音量条
struct AudioSkinApple: View {
    @ObservedObject var vm: AudioPlayerViewModel
    @Binding var skinRaw: String
    @Binding var showChapterList: Bool
    @Binding var showChangeSource: Bool
    @Binding var showAddToBookshelf: Bool
    let dismiss: DismissAction

    private var isPlaying: Bool { vm.audioService.isPlaying && !vm.audioService.isPaused }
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
        let screenW = geometry.size.width
        let pad: CGFloat = 28
        let progressToControlsGap: CGFloat = 32
        let controlsToVolumeGap: CGFloat = 32
        let bottomControlHeight: CGFloat = 60
        let bottomIconSize: CGFloat = 24
        let bottomIconFrame: CGFloat = 48
        let bottomBarOffset: CGFloat = 8

        Group {
            if let error = vm.loadError {
                ReaderErrorView(textColor: .white, message: error, onDismiss: { dismiss() }) {
                    ReaderRetryButton { vm.loadError = nil; Task { await vm.loadBook() } }
                }
            } else {
                VStack(spacing: 0) {
                    // MARK: 顶栏
                    HStack {
                        Button { vm.saveProgress(); dismiss() } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.7))
                                .frame(width: 36, height: 36)
                        }.buttonStyle(.plain)

                        Spacer()
                        skinSwitcher
                    }
                    .padding(.horizontal, pad)

                    Spacer(minLength: 20)

                    // MARK: 大方形封面
                    let coverW = screenW - pad * 2
                    CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book, placeholder: Image(systemName: "waveform"))
                        .aspectRatio(contentMode: .fill)
                        .frame(width: coverW, height: coverW)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
                        .overlay {
                            if vm.audioService.isLoading || vm.loadingMessage != nil {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(AppThemeSurface.fill(opacity: 0.72))
                                    .overlay {
                                        VStack(spacing: 10) {
                                            ProgressView().tint(.white).scaleEffect(1.1)
                                            Text(vm.loadingMessage ?? "正在处理")
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.7))
                                        }
                                    }
                            }
                        }
                        .allowsHitTesting(false)

                    Spacer(minLength: 24)

                    // MARK: 标题 + 收藏/更多
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(vm.chapterTitle)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)

                            Text(audioSubtitle(author: vm.book.author, chapterIndex: vm.currentChapterIndex, chapterCount: vm.chapters.count))
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 12)

                        Button {
                            if !vm.isBookInBookshelf { showAddToBookshelf = true }
                        } label: {
                            Image(systemName: vm.isBookInBookshelf ? "star.fill" : "star")
                                .font(.system(size: 20))
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(.white.opacity(0.1)))
                        }.buttonStyle(.plain)

                        Button { showChangeSource = true } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 20))
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(.white.opacity(0.1)))
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, pad)

                    // MARK: 进度条
                    AudioProgressBar(
                        progress: vm.audioService.progressRatio,
                        buffered: vm.audioService.bufferedTime,
                        duration: vm.audioService.duration,
                        currentTime: vm.audioService.currentTime,
                        trackColor: .white.opacity(0.2),
                        bufferColor: .white.opacity(0.3),
                        fillColor: Color.white.opacity(0.85),
                        thumbColor: .white,
                        timeColor: .white.opacity(0.45),
                        trackHeight: 6,
                        showThumb: false,
                        onSeek: { vm.audioService.seek(to: $0) }
                    )
                    .padding(.horizontal, pad)
                    .padding(.top, 14)

                    Spacer(minLength: progressToControlsGap)

                    // MARK: 播控
                    HStack(spacing: 0) {
                        Button { Task { await vm.previousChapter() } } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 34, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)

                        Button { vm.togglePlayPause() } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 44, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .contentShape(Rectangle())
                                .offset(x: isPlaying ? 0 : 3)
                                .lfSymbolReplaceTransition()
                        }.buttonStyle(.plain)

                        Button { Task { await vm.nextChapter() } } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 34, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, pad + 16)

                    Spacer(minLength: controlsToVolumeGap)

                    // MARK: 音量条
                    TtsVolumeSlider(trackHeight: 6, showThumb: false)
                    .padding(.horizontal, pad)

                    Spacer(minLength: 14)

                    // MARK: 底栏
                    HStack(spacing: 0) {
                        bottomIconBtn("quote.bubble", iconSize: bottomIconSize, iconFrame: bottomIconFrame, minHeight: bottomControlHeight) {
                            showChapterList = true
                        }

                        Menu {
                            AudioSpeedMenu(currentSpeed: vm.audioService.playbackSpeed) {
                                vm.audioService.playbackSpeed = $0
                            }
                        } label: {
                            Image(systemName: "speedometer")
                                .font(.system(size: bottomIconSize, weight: .medium))
                                .frame(width: bottomIconFrame, height: bottomIconFrame)
                                .foregroundStyle(vm.audioService.playbackSpeed == 1 ? .white.opacity(0.5) : .white)
                            .frame(maxWidth: .infinity, minHeight: bottomControlHeight)
                            .contentShape(Rectangle())
                        }

                        AudioTimerMenu(audioService: vm.audioService) {
                            Image(systemName: vm.audioService.sleepTimerMode == .off ? "moon" : "moon.fill")
                                .font(.system(size: bottomIconSize, weight: .medium))
                                .frame(width: bottomIconFrame, height: bottomIconFrame)
                            .foregroundStyle(vm.audioService.sleepTimerMode == .off ? .white.opacity(0.5) : .white)
                            .frame(maxWidth: .infinity, minHeight: bottomControlHeight)
                            .contentShape(Rectangle())
                        }

                        AudioAirPlayButton(tintColor: UIColor.white.withAlphaComponent(0.5), size: bottomIconFrame)
                            .frame(maxWidth: .infinity, minHeight: bottomControlHeight)
                    }
                    .padding(.horizontal, pad)
                    .padding(.bottom, 0)
                    .offset(y: bottomBarOffset)
                }
                .frame(width: screenW)
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var playerBackground: some View {
        // MARK: 背景 — 封面模糊铺满
        CachedAsyncImage(url: vm.book.effectiveCoverUrl, book: vm.book, placeholder: Image(systemName: "waveform"))
            .aspectRatio(contentMode: .fill)
            .blur(radius: 80)
            .scaleEffect(1.4)
            .saturation(0.7)
            .overlay(Color.black.opacity(0.35))
            .ignoresSafeArea()
            .allowsHitTesting(false)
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

    private var timerLabel: String {
        switch vm.audioService.sleepTimerMode {
        case .off: "定时"
        case .minutes(let m): "\(m)min"
        case .endOfChapter: "本章末"
        }
    }
}
