import Foundation
@preconcurrency import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// 睡眠定时模式
enum SleepTimerMode: Equatable {
    case off
    case minutes(Int)       // 15, 30, 45, 60
    case endOfChapter
}

/// 听书播放服务
/// 基于 AVPlayer 实现远程音频 URL 流式播放，支持后台播放、锁屏控制、倍速、睡眠定时
@MainActor
class AudioBookService: NSObject, ObservableObject {

    static let shared = AudioBookService()

    // MARK: - Playback State

    @Published var isPlaying = false
    @Published var isPaused = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var bufferedTime: TimeInterval = 0

    /// 播放速度（0.5 ~ 3.0）
    @Published var playbackSpeed: Float = 1.0 {
        didSet {
            player?.rate = isPlaying && !isPaused ? playbackSpeed : 0
            UserDefaults.standard.set(playbackSpeed, forKey: speedKey)
            updateNowPlayingPlaybackState()
        }
    }

    /// 是否正在加载音频
    @Published var isLoading = false

    // MARK: - Sleep Timer

    @Published var sleepTimerMode: SleepTimerMode = .off {
        didSet { configureSleepTimer() }
    }
    @Published var sleepTimerRemaining: TimeInterval = 0

    // MARK: - Callbacks

    @Published var onTrackFinished: (() -> Void)?
    @Published var onNextChapter: (() -> Void)?
    @Published var onPreviousChapter: (() -> Void)?
    @Published var onError: ((String) -> Void)?

    // MARK: - Private

    @Published private var player: AVPlayer?
    private var timeObserver: Any?
    private var itemObserver: NSKeyValueObservation?
    private var statusObserver: NSKeyValueObservation?
    private var durationObserver: NSKeyValueObservation?
    private var sleepTimer: Timer?
    private var didPlayToEndObserver: NSObjectProtocol?
    private let audioCoordinator: any AppAudioPlaybackCoordinating
    private var audioLease: AppAudioPlaybackLease?
    private let audioClientID = UUID()
    private var playTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var playbackGeneration = 0

    /// 是否因音频中断而暂停（来电、其他 app 播放等）
    @Published private var wasInterrupted = false

    // Now Playing (公开供 mini player 使用)
    @Published private(set) var currentBookName: String = ""
    @Published private(set) var currentChapterName: String = ""
    @Published private(set) var currentCoverUrl: String?
    /// 当前正在播放的书（用于 mini player 点击恢复全屏）
    @Published var currentBook: Book?
    private var cachedArtwork: MPMediaItemArtwork?

    private let speedKey = "AudioBookPlaybackSpeed"

    // MARK: - Init

    init(audioCoordinator: any AppAudioPlaybackCoordinating = AppAudioPlaybackCoordinator.shared) {
        self.audioCoordinator = audioCoordinator
        super.init()

        if let savedSpeed = UserDefaults.standard.object(forKey: speedKey) as? Float {
            playbackSpeed = savedSpeed
        }

    }

    // MARK: - Remote Command Center

    private func remoteCommands() -> AppAudioRemoteCommands {
        AppAudioRemoteCommands(
            onPlay: { [weak self] in self?.resume() },
            onPause: { [weak self] in self?.pause() },
            onToggle: { [weak self] in self?.togglePlayPause() },
            onStop: { [weak self] in self?.stop() },
            onNext: { [weak self] in self?.onNextChapter?() },
            onPrevious: { [weak self] in self?.onPreviousChapter?() },
            onSeek: { [weak self] time in self?.seek(to: time) },
            onSkipForward: { [weak self] interval in
                guard let self else { return }
                self.seek(to: self.currentTime + interval)
            },
            onSkipBackward: { [weak self] interval in
                guard let self else { return }
                self.seek(to: max(0, self.currentTime - interval))
            }
        )
    }

    private func handleAudioInterruption(_ interruption: ReadAloudAudioInterruption) {
        switch interruption {
        case .began:
            guard isPlaying, !isPaused else { return }
            wasInterrupted = true
            pause()
        case .ended(let shouldResume):
            let resumeAfterInterruption = wasInterrupted && shouldResume
            wasInterrupted = false
            if resumeAfterInterruption { resume() }
        }
    }

    // MARK: - Now Playing

    func updateNowPlayingInfo(bookName: String, chapterName: String, coverUrl: String? = nil) {
        currentBookName = bookName
        currentChapterName = chapterName
        if let u = coverUrl { currentCoverUrl = u }

        var info = [String: Any]()
        info[MPMediaItemPropertyTitle] = chapterName
        info[MPMediaItemPropertyArtist] = bookName
        info[MPMediaItemPropertyAlbumTitle] = "栖读"
        info[MPMediaItemPropertyMediaType] = MPMediaType.audioBook.rawValue
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPaused ? 0.0 : Double(playbackSpeed)
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime

        if let artwork = loadOrCacheArtwork() {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        guard let audioLease else { return }
        audioCoordinator.publishNowPlaying(info, for: audioLease)
    }

    private func updateNowPlayingPlaybackState() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPaused ? 0.0 : Double(playbackSpeed)
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        guard let audioLease else { return }
        audioCoordinator.publishNowPlaying(info, for: audioLease)
    }

    private func updateNowPlayingTime() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPaused ? 0.0 : Double(playbackSpeed)
        guard let audioLease else { return }
        audioCoordinator.publishNowPlaying(info, for: audioLease)
    }

    private func clearNowPlayingInfo() {
        guard let audioLease else { return }
        audioCoordinator.clearNowPlaying(for: audioLease)
    }

    private func loadOrCacheArtwork() -> MPMediaItemArtwork? {
        if let cached = cachedArtwork { return cached }
        guard let urlStr = currentCoverUrl, !urlStr.isEmpty else { return nil }
        let descriptor = ImageRequestDescriptor(urlString: urlStr, book: currentBook)
        let cachedImg = descriptor.flatMap { ImageCacheService.shared.memoryCachedImage(for: $0) }
            ?? ImageCacheService.shared.memoryCachedImage(for: urlStr)
        guard let image = cachedImg else {
            artworkTask?.cancel()
            let bookSnapshot = currentBook
            let generation = playbackGeneration
            artworkTask = Task { @MainActor [weak self] in
                let img: UIImage?
                if let desc = ImageRequestDescriptor(urlString: urlStr, book: bookSnapshot) {
                    if let diskImg = await ImageCacheService.shared.getImage(for: desc) {
                        img = diskImg
                    } else {
                        img = await ImageCacheService.shared.downloadAndCache(for: desc)
                    }
                } else if let diskImg = await ImageCacheService.shared.getImage(for: urlStr) {
                    img = diskImg
                } else {
                    img = await ImageCacheService.shared.downloadAndCache(from: urlStr)
                }
                guard let self,
                      !Task.isCancelled,
                      self.playbackGeneration == generation,
                      self.currentCoverUrl == urlStr,
                      let img else { return }
                self.cachedArtwork = Self.makeArtwork(from: img)
                self.updateNowPlayingInfo(bookName: self.currentBookName, chapterName: self.currentChapterName)
            }
            return nil
        }
        let artwork = Self.makeArtwork(from: image)
        cachedArtwork = artwork
        return artwork
    }

    nonisolated private static func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    // MARK: - Playback Control

    /// 播放音频 URL，支持附带自定义请求头
    func play(url: URL, headers: [String: String] = [:]) {
        playTask?.cancel()
        resumeTask?.cancel()
        resumeTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        cleanupPlayer()
        playbackGeneration &+= 1
        let generation = playbackGeneration
        isLoading = true
        isPlaying = true
        isPaused = false
        currentTime = 0
        duration = 0
        bufferedTime = 0

        // 听书时长追踪
        if let book = currentBook {
            ListeningDurationTracker.shared.startSession(
                bookFingerprint: book.contentFingerprint,
                bookName: book.bookname
            )
        }

        playTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let lease = try await audioCoordinator.acquire(
                    client: .audioBook(audioClientID),
                    onPreempt: { [weak self] in self?.stop() },
                    onInterruption: { [weak self] interruption in
                        self?.handleAudioInterruption(interruption)
                    },
                    remoteCommands: remoteCommands()
                )
                guard playbackGeneration == generation, !Task.isCancelled else {
                    audioCoordinator.release(lease)
                    return
                }
                audioLease = lease
                preparePlayer(url: url, headers: headers, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                guard playbackGeneration == generation else { return }
                onError?(error.localizedDescription)
                stop()
            }
        }
    }

    private func preparePlayer(url: URL, headers: [String: String], generation: Int) {
        let item: AVPlayerItem
        if url.isFileURL || headers.isEmpty {
            item = AVPlayerItem(url: url)
        } else {
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
            Logger.debug("[听书] 使用自定义请求头播放: \(headers.keys.sorted().joined(separator: ", "))")
        }
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        self.player = avPlayer

        // 监听播放状态
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                switch item.status {
                case .readyToPlay:
                    self.isLoading = false
                    let dur = item.duration
                    if dur.isValid && !dur.isIndefinite {
                        self.duration = CMTimeGetSeconds(dur)
                    }
                    if !self.isPaused {
                        avPlayer.rate = self.playbackSpeed
                    }
                    self.updateNowPlayingInfo(
                        bookName: self.currentBookName,
                        chapterName: self.currentChapterName
                    )
                    Logger.debug("[听书] 音频就绪，时长: \(String(format: "%.1f", self.duration))s")
                case .failed:
                    self.isLoading = false
                    self.isPlaying = false
                    let errMsg = item.error?.localizedDescription ?? "未知错误"
                    let errorCode = (item.error as? NSError)?.code ?? -1
                    let errorDomain = (item.error as? NSError)?.domain ?? "unknown"
                    let underlyingStr = (item.error as? NSError)?.userInfo[NSUnderlyingErrorKey].map { String(describing: $0) } ?? "无"
                    Logger.debug("[听书] 播放失败: \(errMsg) | domain=\(errorDomain) code=\(errorCode) | underlying=\(underlyingStr)")
                    Logger.debug("[听书] 失败URL: \(item.asset)")
                    self.onError?(errMsg)
                    self.stop()
                default:
                    break
                }
            }
        }

        // 监听时长变化（某些流媒体时长会延迟获取）
        durationObserver = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                let dur = item.duration
                if dur.isValid && !dur.isIndefinite {
                    self.duration = CMTimeGetSeconds(dur)
                }
            }
        }

        // 定期更新进度
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                self.currentTime = CMTimeGetSeconds(time)

                // 更新缓冲进度
                if let timeRange = avPlayer.currentItem?.loadedTimeRanges.first?.timeRangeValue {
                    self.bufferedTime = CMTimeGetSeconds(timeRange.start) + CMTimeGetSeconds(timeRange.duration)
                }

                self.updateNowPlayingTime()
            }
        }

        // 播放完成通知
        didPlayToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                Logger.debug("[听书] 当前章节播放完成")
                self.isPlaying = false
                self.isPaused = false

                // 睡眠定时：本章结束模式
                if case .endOfChapter = self.sleepTimerMode {
                    self.sleepTimerMode = .off
                    self.clearNowPlayingInfo()
                    return
                }

                self.onTrackFinished?()
            }
        }

        Logger.debug("[听书] 开始播放: \(url.absoluteString.prefix(200)), isFile=\(url.isFileURL), headers=\(headers.count)")
    }

    func pause() {
        resumeTask?.cancel()
        resumeTask = nil
        guard isPlaying, !isPaused else { return }
        player?.pause()
        isPaused = true
        updateNowPlayingPlaybackState()
        ListeningDurationTracker.shared.pauseSession()
        if let audioLease { audioCoordinator.suspend(audioLease) }
    }

    func resume() {
        guard isPaused, let audioLease else { return }
        resumeTask?.cancel()
        let generation = playbackGeneration
        resumeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await audioCoordinator.resume(audioLease)
                guard !Task.isCancelled,
                      self.playbackGeneration == generation,
                      self.isPaused,
                      self.audioLease == audioLease else { return }
                isPaused = false
                player?.rate = playbackSpeed
                updateNowPlayingPlaybackState()
                ListeningDurationTracker.shared.resumeSession()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.playbackGeneration == generation else { return }
                onError?(error.localizedDescription)
            }
        }
    }

    func togglePlayPause() {
        if isPaused {
            resume()
        } else {
            pause()
        }
    }

    func stop() {
        playbackGeneration &+= 1
        playTask?.cancel()
        playTask = nil
        resumeTask?.cancel()
        resumeTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        let lease = audioLease
        audioLease = nil
        ListeningDurationTracker.shared.endSession()
        cleanupPlayer()
        isPlaying = false
        isPaused = false
        currentTime = 0
        duration = 0
        bufferedTime = 0
        isLoading = false
        currentBook = nil
        cancelSleepTimer()
        if let lease { audioCoordinator.release(lease) }
    }

    func seek(to time: TimeInterval) {
        let clampedTime = max(0, min(time, duration))
        let generation = playbackGeneration
        let cmTime = CMTime(seconds: clampedTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                self.currentTime = clampedTime
                self.updateNowPlayingTime()
            }
        }
    }

    /// 播放进度比例 0.0 ~ 1.0
    var progressRatio: Double {
        guard duration > 0 else { return 0 }
        return currentTime / duration
    }

    // MARK: - Sleep Timer

    private func configureSleepTimer() {
        cancelSleepTimer()

        switch sleepTimerMode {
        case .off:
            sleepTimerRemaining = 0
        case .minutes(let mins):
            sleepTimerRemaining = TimeInterval(mins * 60)
            sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.sleepTimerRemaining -= 1
                    if self.sleepTimerRemaining <= 0 {
                        self.pause()
                        self.sleepTimerMode = .off
                    }
                }
            }
        case .endOfChapter:
            sleepTimerRemaining = 0  // 由播放完成回调处理
        }
    }

    private func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
    }

    // MARK: - Cleanup

    private func cleanupPlayer() {
        if let observer = timeObserver, let player = player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        durationObserver?.invalidate()
        durationObserver = nil
        if let observer = didPlayToEndObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        didPlayToEndObserver = nil

        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
