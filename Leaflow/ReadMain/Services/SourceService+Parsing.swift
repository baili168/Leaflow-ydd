import Foundation

// MARK: - 搜索、章节解析与内容获取（直接委托 JVM `LegadoWebBookClient` + `LegadoIO` 限流）

extension SourceService {

    private func runTimed<T: Sendable>(
        context: String,
        operation: @escaping @Sendable () throws -> T
    ) async -> T? {
        do {
            let timeout = ReadingSettings.shared.parsingTimeout
            return try await LegadoIO.run(timeout: timeout, operation)
        } catch where isCancellationError(error) {
            return nil
        } catch {
            reportError(error, context: context)
            return nil
        }
    }

    // MARK: - 搜索

    func searchBook(sourceUrl: String, keyword: String, page: Int = 1) async -> [Book]? {
        guard let source = getSource(byUrl: sourceUrl) else {
            reportError(.sourceNotFound(url: sourceUrl))
            return nil
        }
        return await searchBook(source: source, keyword: keyword, page: page)
    }

    func searchBook(source: BookSource, keyword: String, page: Int = 1, maxResults: Int? = nil) async -> [Book]? {
        await runTimed(context: "搜索解析失败(\(source.bookSourceName))") {
            try LegadoWebBookClient.searchBook(source: source, keyword: keyword, page: page, maxResults: maxResults)
        }
    }

    // MARK: - 书籍详情 / 目录 / 正文

    func getBookInfo(source: BookSource, book: Book, canReName: Bool = true) async -> Book? {
        await runTimed(context: "详情解析失败(\(source.bookSourceName))") {
            try LegadoWebBookClient.getBookInfo(source: source, book: book, canReName: canReName)
        }
    }

    func getChapterListWithBook(
        source: BookSource,
        book: Book,
        needRefresh: Bool = false,
        isFromBookInfo: Bool = false
    ) async -> (chapters: [Chapter], updatedBook: Book)? {
        await runTimed(context: "getChapterList 解析失败(\(source.bookSourceName))") {
            try LegadoWebBookClient.getChapterListWithBook(
                source: source,
                book: book,
                needRefresh: needRefresh,
                isFromBookInfo: isFromBookInfo
            )
        }
    }

    func getChapterList(source: BookSource, book: Book, needRefresh: Bool = false) async -> [Chapter]? {
        await getChapterListWithBook(source: source, book: book, needRefresh: needRefresh)?.chapters
    }

    func getChapterContent(
        source: BookSource,
        book: Book,
        chapter: Chapter,
        nextChapterUrl: String? = nil,
        type: Int = 0,
        needRefresh: Bool = false,
        rawImageMode: Bool = false
    ) async -> ChapterContent? {
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow SourceService content-enter volume=%d url=%@", chapter.isVolumeHeader ? 1 : 0,
                  chapter.url)
        }
        if chapter.isVolumeHeader {
            return ChapterContent(content: chapter.updateTime ?? "")
        }
        let content: ChapterContent? = await runTimed(context: "getChapterContent 失败: \(chapter.name)") {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SourceService legado-content-invoke url=%@", chapter.url)
            }
            return try LegadoWebBookClient.getChapterContent(
                source: source,
                book: book,
                chapter: chapter,
                nextChapterUrl: nextChapterUrl,
                rawImageMode: rawImageMode,
                needRefresh: needRefresh
            )
        }
        guard let content else {
            return nil
        }
        let trimmed = content.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard chapter.isVolume || !trimmed.isEmpty else {
            reportError(.invalidData(description: "章节内容为空"))
            return nil
        }
        return content
    }

    // MARK: - 发现 / 段评

    func exploreBook(
        source: BookSource,
        exploreUrl: String,
        page: Int = 1
    ) async -> [Book]? {
        await runTimed(context: "发现解析失败(\(source.bookSourceName))") {
            try LegadoWebBookClient.exploreBook(
                source: source,
                exploreUrl: exploreUrl,
                page: page
            )
        }
    }

    func getReviews(source: BookSource, book: Book, chapter: Chapter) async -> [BookReview] {
        let dtos = await runTimed(context: "段评获取失败") {
            try LegadoWebBookClient.getReviews(source: source, book: book, chapter: chapter)
        } ?? []
        return dtos.compactMap { dto in
            guard let text = dto.content, !text.isEmpty else { return nil }
            return BookReview(avatar: dto.avatar, content: text, postTime: dto.postTime, quote: nil)
        }
    }

    // MARK: - 超时与错误映射

    func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        priority: TaskPriority? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let race = TimeoutRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.setContinuation(continuation)
                let operationTask = Task.detached(priority: priority) {
                    do {
                        race.complete(.success(try await operation()))
                    } catch {
                        race.complete(.failure(error))
                    }
                }
                let timeoutTask = Task.detached {
                    do {
                        var remaining = max(seconds, 0)
                        let step: TimeInterval = 0.5
                        while remaining > 0 {
                            let chunk = min(step, remaining)
                            try await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
                            if !SourceVerificationCoordinator.shared.isInteractiveVerificationActive {
                                remaining -= chunk
                            }
                        }
                        race.complete(.failure(URLError(.timedOut)))
                    } catch {
                        race.complete(.failure(CancellationError()))
                    }
                }
                race.setTasks(operationTask: operationTask, timeoutTask: timeoutTask)
            }
        } onCancel: {
            race.cancel()
        }
    }

    private func unwrappedParserError(_ error: Error, depth: Int = 0) -> Error {
        guard depth < 6 else { return error }
        if case SourceParserError.networkError(let underlying) = error {
            return unwrappedParserError(underlying, depth: depth + 1)
        }
        if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? Error {
            return unwrappedParserError(underlying, depth: depth + 1)
        }
        return error
    }

    private func isCancellationError(_ error: Error) -> Bool {
        let root = unwrappedParserError(error)
        if root is CancellationError { return true }
        if let urlError = root as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    func classifyNetworkError(_ error: Error) -> AppError {
        let root = unwrappedParserError(error)
        if root is CancellationError { return .requestCancelled }
        if let urlError = root as? URLError {
            switch urlError.code {
            case .notConnectedToInternet: return .networkUnavailable
            case .timedOut: return .requestTimeout
            case .cancelled: return .requestCancelled
            case .secureConnectionFailed, .serverCertificateHasBadDate,
                 .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid:
                return .sslError(underlying: urlError)
            default: return .networkError(underlying: urlError)
            }
        }
        return .networkError(underlying: root)
    }

    func mapNetworkError(_ error: Error) -> String {
        classifyNetworkError(error).errorDescription ?? error.localizedDescription
    }
}

nonisolated private struct TimeoutRaceState<T: Sendable> {
    var isCompleted = false
    var continuation: CheckedContinuation<T, Error>?
    var operationTask: Task<Void, Never>?
    var timeoutTask: Task<Void, Never>?
}

nonisolated private final class TimeoutRace<T: Sendable>: @unchecked Sendable {
    private let state = UncheckedLockedState(TimeoutRaceState<T>())

    func setContinuation(_ continuation: CheckedContinuation<T, Error>) {
        var shouldResume = false
        state.withValue { state in
            if state.isCompleted { shouldResume = true } else { state.continuation = continuation }
        }
        if shouldResume { continuation.resume(throwing: CancellationError()) }
    }

    func setTasks(operationTask: Task<Void, Never>, timeoutTask: Task<Void, Never>) {
        var shouldCancel = false
        state.withValue { state in
            if state.isCompleted { shouldCancel = true }
            else {
                state.operationTask = operationTask
                state.timeoutTask = timeoutTask
            }
        }
        if shouldCancel {
            operationTask.cancel()
            timeoutTask.cancel()
        }
    }

    func complete(_ result: Result<T, Error>) {
        let (continuation, operationTask, timeoutTask): (CheckedContinuation<T, Error>?, Task<Void, Never>?, Task<Void, Never>?) = state.withValue { state in
            guard !state.isCompleted else { return (nil, nil, nil) }
            state.isCompleted = true
            let c = state.continuation; let o = state.operationTask; let t = state.timeoutTask
            state.continuation = nil; state.operationTask = nil; state.timeoutTask = nil
            return (c, o, t)
        }
        operationTask?.cancel()
        timeoutTask?.cancel()
        switch result {
        case .success(let value): continuation?.resume(returning: value)
        case .failure(let error): continuation?.resume(throwing: error)
        }
    }

    func cancel() { complete(.failure(CancellationError())) }
}
