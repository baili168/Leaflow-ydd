import SwiftUI

/// 悬浮迷你播放器 — 液体玻璃横条，悬浮在页面导航栏上方
struct AudioMiniPlayerOverlay: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    @ObservedObject private var audioService = AudioBookService.shared
    @State private var showFullPlayer = false
    @Environment(\.colorScheme) private var colorScheme

    /// 音频是否活跃（正在播放或暂停中）
    private var isActive: Bool {
        audioService.currentBook != nil && (audioService.isPlaying || audioService.isPaused)
    }

    var body: some View {
        if isActive {
            GeometryReader { _ in
                miniBar
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isActive)
                    .fullScreenCover(isPresented: $showFullPlayer) {
                        if let book = audioService.currentBook {
                            AudioPlayerView(book: book)
                                .appAppearanceColorScheme()
                        }
                    }
            }
        }
    }

    // MARK: - Mini Bar

    private var miniBar: some View {
        HStack(spacing: 0) {
            // 左侧：点击打开全屏播放器
            Button {
                showFullPlayer = true
            } label: {
                HStack(spacing: 10) {
                    // 封面
                    coverImage
                    // 书名
                    Text(audioService.currentBookName.isEmpty ? "正在播放" : audioService.currentBookName)
                        .font(.system(size: 14, weight: .medium))
                        .appThemeText(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            // 右侧控制按钮
            HStack(spacing: 4) {
                // 暂停/播放
                Button {
                    audioService.togglePlayPause()
                } label: {
                    Image(systemName: audioService.isPlaying && !audioService.isPaused ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .appThemeText(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // 目录（打开全屏播放器）
                Button {
                    showFullPlayer = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 14, weight: .medium))
                        .appThemeText(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // 关闭
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        audioService.stop()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .appThemeText(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .overlay(alignment: .bottomLeading) {
            // 底部进度条
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.tint)
                    .frame(width: max(0, geo.size.width * audioService.progressRatio), height: 3)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .frame(height: 3)
            .padding(.horizontal, 14)
        }
        .miniBarGlass()
        .padding(.horizontal, 8)
        .padding(.bottom, 56)
    }

    // MARK: - Cover Image

    private var coverImage: some View {
        Group {
            if showsCoverImage {
                CachedAsyncImage(
                    url: audioService.currentCoverUrl,
                    book: audioService.currentBook,
                    placeholder: Image(systemName: "waveform")
                )
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "waveform")
                            .font(.system(size: 14, weight: .medium))
                            .appThemeText(.secondary)
                    }
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var showsCoverImage: Bool {
        if let coverUrl = audioService.currentCoverUrl, !coverUrl.isEmpty {
            return true
        }
        return audioService.currentBook != nil
            && AppThemeManager.shared.defaultCoverImageCount(colorScheme: colorScheme) > 0
    }
}

// MARK: - Glass Modifier

private extension View {
    @ViewBuilder
    func miniBarGlass() -> some View {
        self.lfGlassEffect(in: .capsule)
    }
}
