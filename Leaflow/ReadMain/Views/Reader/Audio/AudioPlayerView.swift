import SwiftUI
import Combine
import AVKit

/// 听书播放器 — 根据皮肤切换不同的完整 UI
struct AudioPlayerView: View {
    @StateObject private var vm: AudioPlayerViewModel

    @State private var showChapterList = false
    @State private var showChangeSource = false
    @State private var showAddToBookshelfAlert = false
    @State private var loginSource: BookSource?

    @AppStorage("audioPlayerSkin") private var skinRaw = AudioPlayerSkin.classic.rawValue
    private var skin: AudioPlayerSkin { AudioPlayerSkin(rawValue: skinRaw) ?? .classic }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerCoverDismiss) private var readerCoverDismiss

    init(book: Book) {
        _vm = StateObject(wrappedValue: AudioPlayerSessionStore.shared.viewModel(for: book))
    }

    var body: some View {
        Group {
            switch skin {
            case .classic:
                AudioSkinClassic(vm: vm, skinRaw: $skinRaw,
                                 showChapterList: $showChapterList,
                                 showChangeSource: $showChangeSource,
                                 showAddToBookshelf: $showAddToBookshelfAlert,
                                 dismiss: { closeReaderPresentation() })
                    // 经典皮肤固定浅色外观，不随系统深浅色变化
                    .environment(\.appThemeColorSchemeOverride, .light)
                    .environment(\.colorScheme, .light)
            case .apple:
                AudioSkinApple(vm: vm, skinRaw: $skinRaw,
                               showChapterList: $showChapterList,
                               showChangeSource: $showChangeSource,
                               showAddToBookshelf: $showAddToBookshelfAlert,
                               dismiss: { closeReaderPresentation() })
            }
        }
        .navigationBarHidden(true)
        .task { await vm.initialLoad() }
        .onAppear { vm.onAppear() }
        .onDisappear { vm.onDisappear() }
        .sheet(isPresented: $showChapterList) {
            ReaderChapterListView(
                chapters: vm.chapters,
                currentIndex: vm.currentChapterIndex,
                loadedIndices: vm.cachedChapterIndices,
                bookName: vm.book.bookname,
                onRefresh: {
                    Task { await vm.refreshChapterList() }
                }
            ) { index in
                Task { await vm.jumpToChapter(index) }
            }
            .appAppearanceColorScheme()
        }
        .sheet(isPresented: $showChangeSource) {
            ChangeSourceView(book: vm.book, onSourceChanged: { newBook in
                vm.book = newBook
                Task { await vm.loadBook() }
            }, cache: vm.changeSourceCache)
            .appAppearanceColorScheme()
        }
        .sourceLogin(
            source: $loginSource,
            book: vm.book,
            chapter: vm.currentChapter
        )
        .alert("加入书架", isPresented: $showAddToBookshelfAlert) {
            Button("加入") { vm.addBookToBookshelf() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将「\(vm.book.bookname)」加入书架？")
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            vm.saveProgress()
        }
        .modifier(GlobalJSToastModifier())
    }

    private func closeReaderPresentation() {
        dismissReaderPresentation(dismiss, coverDismiss: readerCoverDismiss)
    }
}

// MARK: - 所有皮肤共用的环境对象

/// 皮肤子视图共享的操作回调
struct AudioSkinActions {
    var showChapterList: () -> Void = {}
    var showChangeSource: () -> Void = {}
    var showAddToBookshelf: () -> Void = {}
}

// MARK: - Shared Helpers

/// 格式化时间
func audioFormatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// 倍速标签
func audioSpeedLabel(_ speed: Double) -> String {
    if speed == 1.0 { return "1x" }
    if speed == floor(speed) { return "\(Int(speed))x" }
    return String(format: "%.2g", speed) + "x"
}

/// 当前章节序号
func audioChapterDisplay(index: Int, total: Int) -> String {
    let cur = min(index + 1, max(total, 1))
    return "第 \(cur)/\(max(total, 1)) 章"
}

/// 副标题
func audioSubtitle(author: String?, chapterIndex: Int, chapterCount: Int) -> String {
    let a = author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let ch = audioChapterDisplay(index: chapterIndex, total: chapterCount)
    return a.isEmpty ? ch : "\(a)  ·  \(ch)"
}

// MARK: - 倍速菜单

struct AudioSpeedMenu: View {
    let currentSpeed: Float
    let onSelect: (Float) -> Void

    var body: some View {
        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { speed in
            Button {
                onSelect(Float(speed))
            } label: {
                HStack {
                    Text(audioSpeedLabel(speed))
                    if abs(Double(currentSpeed) - speed) < 0.01 {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }
}

// MARK: - 定时菜单

struct AudioTimerMenu<Label: View>: View {
    @ObservedObject var audioService: AudioBookService
    @ViewBuilder let label: () -> Label

    var body: some View {
        Menu {
            Button { audioService.sleepTimerMode = .off } label: {
                HStack {
                    Text("关闭")
                    if audioService.sleepTimerMode == .off { Image(systemName: "checkmark") }
                }
            }
            ForEach([15, 30, 45, 60], id: \.self) { m in
                Button { audioService.sleepTimerMode = .minutes(m) } label: {
                    HStack {
                        Text("\(m) 分钟")
                        if case .minutes(let v) = audioService.sleepTimerMode, v == m {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Button { audioService.sleepTimerMode = .endOfChapter } label: {
                HStack {
                    Text("本章结束")
                    if case .endOfChapter = audioService.sleepTimerMode {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: { label() }
    }
}

// MARK: - AirPlay Button (UIKit)

struct AudioAirPlayButton: UIViewRepresentable {
    var tintColor: UIColor = .label.withAlphaComponent(0.5)
    var activeTintColor: UIColor = .systemBlue
    var size: CGFloat = 36

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            picker.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            picker.widthAnchor.constraint(equalToConstant: size),
            picker.heightAnchor.constraint(equalToConstant: size),
        ])
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let picker = uiView.subviews.first as? AVRoutePickerView {
            picker.tintColor = tintColor
            picker.activeTintColor = activeTintColor
        }
    }
}

// MARK: - 通用进度条

struct AudioProgressBar: View {
    let progress: Double
    let buffered: Double
    let duration: TimeInterval
    let currentTime: TimeInterval
    let trackColor: Color
    let bufferColor: Color
    let fillColor: Color
    let thumbColor: Color
    let timeColor: Color
    var glowColor: Color? = nil
    var trackHeight: CGFloat = 4
    var showThumb: Bool = true
    let onSeek: (Double) -> Void

    @State private var isDragging = false
    @State private var seekValue: Double = 0

    private var displayProgress: Double { isDragging ? seekValue : progress }
    private var displayTime: TimeInterval { isDragging ? seekValue * duration : currentTime }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let baseH: CGFloat = trackHeight
            let trackH: CGFloat = isDragging ? baseH + 2 : baseH
            let pct = min(max(displayProgress, 0), 1)
            let filled = w * pct

            VStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    Capsule().fill(trackColor).frame(width: w, height: trackH)
                    if buffered > 0 && duration > 0 {
                        Capsule().fill(bufferColor)
                            .frame(width: w * min(buffered / duration, 1), height: trackH)
                    }
                    Capsule().fill(fillColor).frame(width: max(filled, trackH), height: trackH)
                    if showThumb {
                        Circle()
                            .fill(thumbColor)
                            .frame(width: isDragging ? 14 : 10, height: isDragging ? 14 : 10)
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                            .shadow(color: glowColor ?? .clear, radius: 6, y: 0)
                            .offset(x: filled - (isDragging ? 7 : 5))
                    }
                }
                .frame(width: w, height: 20)
                .contentShape(Rectangle().inset(by: -16))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if !isDragging { isDragging = true; seekValue = progress }
                            seekValue = min(max(v.location.x / w, 0), 1)
                        }
                        .onEnded { v in
                            seekValue = min(max(v.location.x / w, 0), 1)
                            onSeek(seekValue * duration)
                            withAnimation(.easeOut(duration: 0.18)) { isDragging = false }
                        }
                )
                .animation(.easeInOut(duration: 0.12), value: isDragging)
                .shadow(color: glowColor ?? .clear, radius: 8, y: 0)

                HStack {
                    Text(audioFormatTime(displayTime)).monospacedDigit()
                    Spacer()
                    Text(audioFormatTime(duration)).monospacedDigit()
                }
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(timeColor)
            }
        }
        .frame(height: 48)
    }
}
