import SwiftUI
import Combine
import UIKit

private func isSameAudioBookSession(_ lhs: Book, _ rhs: Book) -> Bool {
    lhs.matchesBookshelfIdentity(as: rhs)
        || (lhs.isSameContent(as: rhs) && lhs.matchesSourceScope(as: rhs))
}

@MainActor
final class AudioPlayerSessionStore: ObservableObject {
    static let shared = AudioPlayerSessionStore()

    @Published private(set) var currentViewModel: AudioPlayerViewModel?

    private init() {}

    func viewModel(for book: Book) -> AudioPlayerViewModel {
        if let currentViewModel, isSameAudioBookSession(currentViewModel.book, book) {
            currentViewModel.book = book
            return currentViewModel
        }

        let viewModel = AudioPlayerViewModel(book: book)
        currentViewModel = viewModel
        return viewModel
    }

    func retain(_ viewModel: AudioPlayerViewModel) {
        currentViewModel = viewModel
    }

    func releaseIfInactive(_ viewModel: AudioPlayerViewModel) {
        guard currentViewModel === viewModel else { return }
        guard let currentBook = AudioBookService.shared.currentBook,
              isSameAudioBookSession(currentBook, viewModel.book) else {
            currentViewModel = nil
            return
        }
    }
}

struct AudioPlaybackRequest: Sendable {
    let url: URL
    let headers: [String: String]
    let rawRuleUrl: String
    let method: String

    init(url: URL, headers: [String: String], rawRuleUrl: String, method: String = "GET") {
        self.url = url
        self.headers = headers
        self.rawRuleUrl = rawRuleUrl
        self.method = method
    }
}

/// 听书播放器 ViewModel
///
/// 职责：加载章节列表 → 获取音频 URL → 调用 AudioBookService 播放 → 管理进度保存
/// 复用 BookService / SourceService / ChapterCacheService，不涉及文字分页或 TTS。
@MainActor
class AudioPlayerViewModel: ObservableObject {
    private var childObservations: Set<AnyCancellable> = []


    // MARK: - Services

    let bookService: BookService
    let sourceService: SourceService
    let chapterCache: ChapterCacheService
    let audioService: AudioBookService
    let audioCache: AudioCacheService

    // MARK: - Book & Chapter

    @Published var book: Book
    @Published var chapters: [Chapter] = []
    @Published var currentChapterIndex: Int = 0

    // MARK: - Loading State

    @Published var loadingMessage: String? = "正在加载…"
    @Published var loadError: String?
    @Published var isBookInBookshelf = false
    @Published var changeSourceCache = ChangeSourceCache()

    /// 章节进度恢复（seek 轮询）任务
    private var playTask: Task<Void, Never>?
    /// 当前章节解析与加载任务（用于快速切章时取消旧任务）
    private var loadChapterTask: Task<Void, Never>?
    private var chapterLoadGeneration: UInt64 = 0
    /// 预取下一章任务
    private var prefetchTask: Task<Void, Never>?
    /// 音频请求内存缓存（key: chapterIndex, value: 已解析的音频请求）
    @Published private var audioRequestCache: [Int: AudioPlaybackRequest] = [:]
    /// 标记当前播放是否来自磁盘缓存（用于缓存失败时自动回退网络）
    private var playingFromDiskCache = false

    // MARK: - Computed

    var currentChapter: Chapter? {
        chapters[safe: currentChapterIndex]
    }

    /// 已缓存音频的章节索引集合（供目录高亮，含磁盘缓存）
    var cachedChapterIndices: Set<Int> {
        Set(audioRequestCache.keys)
    }

    /// 磁盘已缓存的章节索引（异步获取，用于完整的缓存状态展示）
    func diskCachedChapterIndices() async -> Set<Int> {
        await audioCache.cachedChapterIndices(bookUrl: audioCacheKey)
    }

    var currentBookSource: BookSource? {
        guard let sourceUrl = book.bookSourceUrl else { return nil }
        return sourceService.getSource(byUrl: sourceUrl)
    }

    var chapterTitle: String {
        currentChapter?.name ?? "未知章节"
    }

    private var audioCacheKey: String {
        book.chapterCacheKey
    }

    private var ownsCurrentAudioSession: Bool {
        guard let currentBook = audioService.currentBook else { return false }
        return isSameAudioBookSession(currentBook, book)
    }

    /// 播放/暂停切换（比直接调 audioService.togglePlayPause 更安全）
    /// 处理播放器空闲/失败状态下的重试逻辑
    func togglePlayPause() {
        // 正在播放或已暂停 → 正常切换
        if audioService.isPlaying || audioService.isPaused {
            audioService.togglePlayPause()
            return
        }
        // 播放器空闲（未开始或已失败）→ 重新加载当前章节
        loadError = nil
        Task { await loadAndPlayChapter(currentChapterIndex) }
    }

    // MARK: - Init

    init(
        book: Book,
        bookService: BookService = .shared,
        sourceService: SourceService = .shared,
        chapterCache: ChapterCacheService = .shared,
        audioService: AudioBookService = .shared,
        audioCache: AudioCacheService = .shared
    ) {
        self.book = book
        self.bookService = bookService
        self.sourceService = sourceService
        self.chapterCache = chapterCache
        self.audioService = audioService
        self.audioCache = audioCache

        childObservations = forwardObservableChanges(
            from: [bookService.objectWillChange, sourceService.objectWillChange, chapterCache.objectWillChange, audioService.objectWillChange, changeSourceCache.objectWillChange],
            to: objectWillChange
        )
    }

    // MARK: - Lifecycle

    func onAppear() {
        AudioPlayerSessionStore.shared.retain(self)
        isBookInBookshelf = bookService.bookshelf.contains {
            $0.matchesBookshelfIdentity(as: book)
        }

        audioService.onTrackFinished = { [weak self] in
            guard let self = self else { return }
            Task { await self.nextChapter() }
        }
        audioService.onNextChapter = { [weak self] in
            guard let self = self else { return }
            Task { await self.nextChapter() }
        }
        audioService.onPreviousChapter = { [weak self] in
            guard let self = self else { return }
            Task { await self.previousChapter() }
        }
        audioService.onError = { [weak self] errMsg in
            guard let self = self else { return }
            Task { @MainActor in
                // 磁盘缓存文件播放失败 → 删除无效缓存，自动从网络重试
                if self.playingFromDiskCache {
                    self.playingFromDiskCache = false
                    let idx = self.currentChapterIndex
                    Logger.debug("[听书] 缓存文件播放失败，删除缓存从网络重试: 章节\(idx)")
                    await self.audioCache.removeCachedFile(bookUrl: self.audioCacheKey, chapterIndex: idx)
                    self.audioRequestCache.removeValue(forKey: idx)
                    await self.loadAndPlayChapter(idx)
                    return
                }
                self.loadError = "播放失败: \(errMsg)"
                self.loadingMessage = nil
            }
        }
    }

    func onDisappear() {
        saveProgress()
        guard !ownsCurrentAudioSession else { return }
        loadChapterTask?.cancel()
        loadChapterTask = nil
        playTask?.cancel()
        playTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        AudioPlayerSessionStore.shared.releaseIfInactive(self)
    }

    func initialLoad() async {
        if let latestBook = bookService.bookshelf.first(where: { $0.matchesBookshelfIdentity(as: book) })
            ?? bookService.bookshelf.first(where: { $0.isSameContent(as: book) && $0.matchesSourceScope(as: book) }) {
            book = latestBook
        }
        await loadBook()
    }

    // MARK: - 加载书籍

    func loadBook() async {
        loadingMessage = "正在加载…"
        loadError = nil

        // 换源/重新加载时清除音频请求缓存（请求头由 Java WebBook.resolveAudioRequest 实时计算）
        audioRequestCache.removeAll()
        loadChapterTask?.cancel()
        loadChapterTask = nil
        prefetchTask?.cancel()

        chapterCache.updateBookMapping(bookUrl: book.chapterCacheKey)

        var chapterList: [Chapter]?

        if let sourceUrl = book.bookSourceUrl {
            if let source = sourceService.getSource(byUrl: sourceUrl),
               book.tocUrl?.isEmpty != false,
               !bookService.hasCompletedBookInfo(for: book) {
                if let updated = await sourceService.getBookInfo(source: source, book: book) {
                    book = updated
                    bookService.markBookInfoCompleted(for: updated)
                }
            }
            chapterList = await bookService.getChapterList(for: book)
        } else {
            chapterList = await chapterCache.getChapterList(bookUrl: book.chapterCacheKey)
        }

        guard !Task.isCancelled else { return }

        guard let chapterList, !chapterList.isEmpty else {
            loadError = "未能获取章节列表，此配置可能不可用"
            loadingMessage = nil
            return
        }

        chapters = chapterList

        // 恢复进度
        if let savedIndex = book.durChapterIndex {
            currentChapterIndex = min(savedIndex, chapterList.count - 1)
        }

        loadingMessage = nil

        // 如果 AudioBookService 已经在播放/暂停同一本书的同一章节，跳过重新加载
        let alreadyPlaying = (audioService.isPlaying || audioService.isPaused)
            && audioService.currentBook?.matchesBookshelfIdentity(as: book) == true
            && audioService.currentChapterName == chapters[safe: currentChapterIndex]?.name
        if !alreadyPlaying {
            await loadAndPlayChapter(currentChapterIndex)
        }
    }

    func refreshChapterList() async {
        guard loadingMessage == nil else { return }
        guard let sourceUrl = book.bookSourceUrl else { return }

        loadingMessage = "正在刷新目录…"
        loadError = nil

        _ = sourceUrl
        let chapterList = await bookService.getChapterList(for: book, needRefresh: true)

        guard !Task.isCancelled else { return }

        guard let chapterList, !chapterList.isEmpty else {
            loadingMessage = nil
            return
        }

        chapters = chapterList
        currentChapterIndex = min(currentChapterIndex, max(chapterList.count - 1, 0))
        loadingMessage = nil
    }

    // MARK: - 加载并播放章节（带重试）

    func loadAndPlayChapter(_ index: Int) async {
        guard index >= 0, index < chapters.count else { return }

        // 取消之前的章节解析与进度恢复任务
        loadChapterTask?.cancel()
        playTask?.cancel()
        chapterLoadGeneration &+= 1
        let generation = chapterLoadGeneration
        currentChapterIndex = index

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoadAndPlayChapter(index, generation: generation)
        }
        loadChapterTask = task
        await task.value
    }

    private func performLoadAndPlayChapter(_ index: Int, generation: UInt64) async {
        guard index >= 0, index < chapters.count else { return }
        let chapter = chapters[index]

        Logger.debug("[听书] === loadAndPlayChapter(\(index)): \(chapter.name), url=\(chapter.url.prefix(200)) ===")

        // 重置缓存播放标记
        playingFromDiskCache = false

        // ★ 1. 优先检查磁盘缓存（无需网络，最快路径）
        if let localUrl = await audioCache.cachedFileUrl(bookUrl: audioCacheKey, chapterIndex: index) {
            guard !Task.isCancelled, chapterLoadGeneration == generation, currentChapterIndex == index else { return }
            Logger.debug("[听书] 磁盘缓存命中: 章节\(index), localUrl=\(localUrl.lastPathComponent)")
            loadingMessage = nil
            loadError = nil
            playingFromDiskCache = true
            startPlayback(url: localUrl, headers: [:], chapter: chapter, index: index)
            prefetchNextChapter(after: index)
            return
        }
        guard !Task.isCancelled, chapterLoadGeneration == generation, currentChapterIndex == index else { return }

        // ★ 2. 内存 URL 缓存命中 → 立即流式播放 + 后台缓存
        if let cachedRequest = audioRequestCache[index] {
            Logger.debug("[听书] 请求缓存命中，立即播放: \(cachedRequest.url.absoluteString.prefix(200))")
            Logger.debug("[听书] 请求头: \(cachedRequest.headers.keys.sorted().joined(separator: ", "))")
            loadingMessage = nil
            loadError = nil
            startPlayback(url: cachedRequest.url, headers: cachedRequest.headers, chapter: chapter, index: index)
            // 后台异步缓存到磁盘（不阻塞播放）
            backgroundCacheAudio(request: cachedRequest, chapterIndex: index)
            prefetchNextChapter(after: index)
            return
        }

        // ★ 3. 解析音频 URL → 立即流式播放 + 后台缓存
        loadingMessage = "正在加载音频…"
        loadError = nil

        guard let audioRequest = await resolveAudioRequest(for: index) else {
            guard !Task.isCancelled, chapterLoadGeneration == generation, currentChapterIndex == index else { return }
            Logger.debug("[听书] resolveAudioRequest 返回 nil, chapter.url=\(chapter.url.prefix(200))")
            loadError = "音频加载失败"
            loadingMessage = nil
            return
        }
        Logger.debug("[听书] 解析成功: \(audioRequest.url.absoluteString.prefix(200))")
        Logger.debug("[听书] 请求头: \(audioRequest.headers.keys.sorted().joined(separator: ", "))")

        guard !Task.isCancelled, chapterLoadGeneration == generation, currentChapterIndex == index else { return }

        // POST 音频无法直接交给 AVPlayer 流式播放，先通过二进制 OkHttp 落盘再播放本地文件
        if audioRequest.method.uppercased() != "GET" && audioRequest.method.uppercased() != "HEAD" {
            if let localUrl = await audioCache.getCachedAudioFile(
                remoteUrl: audioRequest.url,
                headers: audioRequest.headers,
                bookUrl: audioCacheKey,
                chapterIndex: index,
                source: currentBookSource,
                book: book,
                chapter: chapter,
                rawRuleUrl: audioRequest.rawRuleUrl
            ) {
                guard !Task.isCancelled, chapterLoadGeneration == generation, currentChapterIndex == index else { return }
                loadingMessage = nil
                playingFromDiskCache = true
                startPlayback(url: localUrl, headers: [:], chapter: chapter, index: index)
                prefetchNextChapter(after: index)
                return
            }
            guard !Task.isCancelled, chapterLoadGeneration == generation, currentChapterIndex == index else { return }
        }

        // 立即播放（流式），不等待下载完成
        loadingMessage = nil
        startPlayback(url: audioRequest.url, headers: audioRequest.headers, chapter: chapter, index: index)

        // 后台异步缓存到磁盘（下次播放可直接使用本地文件）
        backgroundCacheAudio(request: audioRequest, chapterIndex: index)

        // ★ 播放成功后，预取下一章音频 URL
        prefetchNextChapter(after: index)
    }

    /// 后台异步下载音频到磁盘缓存（不阻塞播放）
    private func backgroundCacheAudio(request: AudioPlaybackRequest, chapterIndex: Int) {
        let cacheKey = audioCacheKey
        let source = currentBookSource
        let bookSnapshot = book
        let chapterSnapshot = chapters[safe: chapterIndex]
        Task(priority: .utility) {
            await AudioCacheService.shared.predownload(
                remoteUrl: request.url,
                headers: request.headers,
                bookUrl: cacheKey,
                chapterIndex: chapterIndex,
                source: source,
                book: bookSnapshot,
                chapter: chapterSnapshot,
                rawRuleUrl: request.rawRuleUrl
            )
        }
    }

    /// 解析指定章节的音频请求（URL + headers），不改变 UI 状态
    private func resolveAudioRequest(for index: Int, allowChapterListRefresh: Bool = true) async -> AudioPlaybackRequest? {
        guard index >= 0, index < chapters.count else { return nil }

        // 缓存命中
        if let cached = audioRequestCache[index] {
            Logger.debug("[听书] resolveAudioRequest(\(index)): 内存缓存命中")
            return cached
        }

        let chapter = chapters[index]
        let audioSource = preferredAudioSource(for: chapter)
        Logger.debug("[听书] resolveAudioRequest(\(index)): chapter.url=\(chapter.url.prefix(200))")
        if let resourceUrl = chapter.resourceUrl,
           !resourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Logger.debug("[听书] resolveAudioRequest(\(index)): resourceUrl=\(resourceUrl.prefix(200))")
        }

        // ★ 优先尝试目录里的音频地址；若不是可播放直链，再回退到章节正文解析。
        // 远程模式下客户端常拿到摘要配置，不能仅凭本地 ruleContent 为空就判定无需正文解析。
        let contentRuleStr = currentBookSource?.ruleContent?.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let contentRuleEmpty = contentRuleStr.isEmpty
        let directRequest = await buildPlaybackRequest(from: audioSource, chapter: chapter)
        Logger.debug("[听书] resolveAudioRequest(\(index)): contentRuleEmpty=\(contentRuleEmpty)")
        if contentRuleEmpty {
            Logger.debug("[听书] 正文规则为空，使用音频地址候选: \(audioSource.prefix(200))")
            if let request = directRequest {
                audioRequestCache[index] = request
                return request
            } else {
                Logger.debug("[听书] buildPlaybackRequest 返回 nil, 原始 audioSource=\(audioSource)")
                Logger.debug("[听书] 目录音频地址不是可播放直链，继续尝试章节正文解析")
            }
        }

        // 正文规则非空时正常走正文解析；若直链不可播，也要尝试正文解析兜底。
        if !contentRuleEmpty || directRequest == nil {
            // 最多重试 3 次
            for attempt in 1...3 {
                guard !Task.isCancelled else { return nil }

                if attempt > 1 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 500_000_000)
                }

                guard let result = await bookService.getChapterContent(
                    for: book,
                    index: chapter.index,
                    useReplaceRule: false,
                    type: currentBookSource?.bookSourceType ?? 1,
                    knownChapters: chapters
                ) else {
                    continue
                }

                if let request = await buildPlaybackRequest(from: result.content, chapter: chapter) {
                    audioRequestCache[index] = request
                    return request
                } else {
                    Logger.debug("[听书] 无法解析音频请求，原始内容: \(result.content.prefix(200))")
                }
            }

            // 正文解析失败时，回退到目录里的音频地址（兜底）
            Logger.debug("[听书] 正文解析失败，回退使用音频地址候选: \(audioSource.prefix(200))")
            if let request = directRequest {
                audioRequestCache[index] = request
                return request
            }
        }

        return nil
    }

    private func preferredAudioSource(for chapter: Chapter) -> String {
        if let resourceUrl = chapter.resourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resourceUrl.isEmpty {
            return resourceUrl
        }
        return chapter.url
    }

    /// 启动播放 + 恢复进度（纯播放逻辑，不涉及 URL 解析）
    private func startPlayback(url: URL, headers: [String: String] = [:], chapter: Chapter, index: Int) {
        // 更新 Now Playing
        audioService.updateNowPlayingInfo(
            bookName: book.bookname,
            chapterName: chapter.name,
            coverUrl: book.effectiveCoverUrl
        )
        audioService.currentBook = book

        // 播放
        audioService.play(url: url, headers: headers)

        // 恢复上次进度（排除已播完的进度，防止 seek 到结尾触发连锁跳章）
        if index == (book.durChapterIndex ?? 0), let savedPos = book.durChapterPos, savedPos > 0.01, savedPos < 0.99 {
            playTask = Task {
                // 等待 duration 可用
                for _ in 0..<60 {
                    guard !Task.isCancelled else { return }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if audioService.duration > 0 { break }
                }
                if audioService.duration > 0, !Task.isCancelled {
                    audioService.seek(to: savedPos * audioService.duration)
                }
            }
        }

        saveProgress()
        Logger.debug("[听书] 播放章节[\(index)]: \(chapter.name)")
    }

    private func loadChapterWithBackgroundProtection(_ index: Int) async {
        let lease = BackgroundTaskLease.begin(name: "AudioBook-ChapterTransition")
        defer { lease.end() }

        await loadAndPlayChapter(index)
    }

    /// 预取下一章音频（解析 URL + 下载到磁盘，后台异步不阻塞播放）
    private func prefetchNextChapter(after index: Int) {
        prefetchTask?.cancel()
        let next = index + 1
        guard next < chapters.count else { return }

        // 如果磁盘已缓存，跳过预取
        let cacheKey = audioCacheKey
        prefetchTask = Task {
            let alreadyCached = await audioCache.isCached(bookUrl: cacheKey, chapterIndex: next)
            if alreadyCached { return }

            guard let request = await resolveAudioRequest(for: next), !Task.isCancelled else { return }
            Logger.debug("[听书] 预取章节[\(next)]音频请求成功: \(request.url.absoluteString.prefix(80))")

            // 预下载到磁盘（走 Java LegadoHttpExecutor）
            await audioCache.predownload(
                remoteUrl: request.url,
                headers: request.headers,
                bookUrl: cacheKey,
                chapterIndex: next,
                source: currentBookSource,
                book: book,
                chapter: chapters[safe: next],
                rawRuleUrl: request.rawRuleUrl
            )
            if !Task.isCancelled {
                Logger.debug("[听书] 预下载章节[\(next)]完成")
            }
        }
    }

    /// 100% 委托 Java `WebBook.resolveAudioRequest` 解析音频 URL、Header 与 Cookie（零 Swift 兜底）
    private func buildPlaybackRequest(from content: String, chapter targetChapter: Chapter? = nil) async -> AudioPlaybackRequest? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sourceSnapshot = currentBookSource
        let bookSnapshot = book
        let chapterSnapshot = targetChapter ?? currentChapter
        guard let resolved = try? await LegadoIO.run({
            try LegadoWebBookClient.resolveAudioRequest(
                source: sourceSnapshot,
                book: bookSnapshot,
                chapter: chapterSnapshot,
                rawContent: trimmed
            )
        }),
              let urlString = resolved.fullUrl ?? resolved.url,
              let url = URL.smart(from: urlString) else {
            return nil
        }
        return AudioPlaybackRequest(
            url: url,
            headers: resolved.headers ?? [:],
            rawRuleUrl: resolved.ruleUrl ?? urlString,
            method: (resolved.method ?? "GET").uppercased()
        )
    }

    // MARK: - 章节导航

    func nextChapter() async {
        let next = currentChapterIndex + 1
        guard next < chapters.count else {
            audioService.stop()
            return
        }
        saveProgress()
        book.durChapterPos = nil
        await loadChapterWithBackgroundProtection(next)
    }

    func previousChapter() async {
        if audioService.currentTime > 5 {
            audioService.seek(to: 0)
            return
        }
        let prev = currentChapterIndex - 1
        guard prev >= 0 else { return }
        saveProgress()
        book.durChapterPos = nil
        await loadChapterWithBackgroundProtection(prev)
    }

    func jumpToChapter(_ index: Int) async {
        guard index >= 0, index < chapters.count else { return }
        saveProgress()
        book.durChapterPos = nil
        await loadChapterWithBackgroundProtection(index)
    }

    // MARK: - 进度保存

    func saveProgress() {
        // 确保书在书架中（updateBook 只更新已有的书）
        if !isBookInBookshelf {
            if bookService.bookshelf.contains(where: { $0.matchesBookshelfIdentity(as: book) }) {
                isBookInBookshelf = true
            }
        }

        book.durChapterIndex = currentChapterIndex
        book.durChapterTitle = chapters[safe: currentChapterIndex]?.name
        if audioService.duration > 0 {
            book.durChapterPos = audioService.currentTime / audioService.duration
        }

        if isBookInBookshelf {
            bookService.saveReadProgress(
                book: book,
                chapterIndex: book.durChapterIndex ?? currentChapterIndex,
                chapterTitle: book.durChapterTitle ?? "",
                position: book.durChapterPos ?? 0,
                totalChapters: chapters.count
            )
        }

        ListeningDurationTracker.shared.saveIncremental()
    }

    // MARK: - 书架

    func shouldPromptAddToBookshelf() -> Bool {
        if loadError != nil { return false }
        return !bookService.bookshelf.contains { $0.matchesBookshelfIdentity(as: book) }
    }

    func addBookToBookshelf() {
        let added = bookService.addBook(book)
        if added {
            isBookInBookshelf = true
            Logger.debug("[听书] 已加入书架: \(book.bookname)")
        } else {
            // addBook 返回 false 可能是已存在（同名同作者自动换源），仍视为在书架中
            isBookInBookshelf = bookService.bookshelf.contains {
                $0.matchesBookshelfIdentity(as: book)
            }
        }
    }
}
