import Foundation
import Combine

@MainActor
final class ReadAloudCoordinator: ObservableObject {
    // Keep ObservableObject observation independent of the reflection-based
    // default publisher on older Swift runtimes (notably iOS 15.2).
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    private var childObservations: Set<AnyCancellable> = []

    static let shared = ReadAloudCoordinator(
        preferences: .shared,
        driverFactory: DefaultReadAloudDriverFactory(),
        audioPlayback: AppAudioPlaybackCoordinator.shared,
        activityTracker: DefaultReadAloudActivityTracker(),
        errorPresenter: DefaultReadAloudErrorPresenter()
    )

    private let preferences: ReadAloudPreferences
    private let driverFactory: any ReadAloudDriverFactory
    private let audioPlayback: any AppAudioPlaybackCoordinating
    private let activityTracker: any ReadAloudActivityTracking
    private let errorPresenter: any ReadAloudErrorPresenting
    private let buildQueue: @Sendable ([PageData]) async -> [ReadAloudSegment]

    private weak var owner: (any ReadAloudSessionOwner)?
    private var driver: (any ReadAloudDriver)?
    private var driverHasStarted = false
    private var transitionTask: Task<Void, Never>?
    private var generation = 0
    private var lastVisibleLocation: ReadAloudLocation?
    private var shouldResumeAfterInterruption = false
    private var audioLease: AppAudioPlaybackLease?
    private var chapterQueue: ReadAloudQueueSnapshot?
    private var rawDriverAnchor: ReadAloudAnchor?
    private var paginationRefreshRevision = 0
    #if DEBUG
    private var anchorEventSequence = 0
    #endif

    // objectWillChange is stored explicitly to avoid older-runtime reflection;
    // keep @Published changes visible to SwiftUI with an explicit pre-change send.
    @Published private(set) var state: ReadAloudPlaybackState = .idle {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var activeEngine: ReadAloudEngineSelection? {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var currentAnchor: ReadAloudAnchor? {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var currentSegmentIndex = 0 {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var totalSegmentCount = 0 {
        willSet { objectWillChange.send() }
    }

    var isSpeaking: Bool { state.isActive }
    var isPreparing: Bool { state == .preparing }
    var isPaused: Bool { state.isPaused }
    var progress: Double {
        guard totalSegmentCount > 0 else { return 0 }
        return min(1, max(0, Double(currentSegmentIndex) / Double(totalSegmentCount)))
    }

    init(
        preferences: ReadAloudPreferences,
        driverFactory: any ReadAloudDriverFactory,
        audioPlayback: any AppAudioPlaybackCoordinating,
        activityTracker: any ReadAloudActivityTracking,
        errorPresenter: any ReadAloudErrorPresenting,
        buildQueue: @escaping @Sendable ([PageData]) async -> [ReadAloudSegment] = ReadAloudQueueBuilder.buildOffMain
    ) {
        self.preferences = preferences
        self.driverFactory = driverFactory
        self.audioPlayback = audioPlayback
        self.activityTracker = activityTracker
        self.errorPresenter = errorPresenter
        self.buildQueue = buildQueue

        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReadAloudCoordinator init-start")
        }
        childObservations = forwardObservableChanges(
            from: [preferences.objectWillChange],
            to: objectWillChange
        )
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReadAloudCoordinator init-finished")
        }
    }

    func toggle(owner: any ReadAloudSessionOwner) {
        switch state {
        case .preparing:
            return
        case .playing:
            pause()
        case .paused:
            resume()
        case .idle, .failed:
            start(owner: owner)
        }
    }

    func start(owner: any ReadAloudSessionOwner) {
        guard !owns(owner) || !state.isActive else { return }
        let beginsSession = !owns(owner) || !state.isActive
        if let currentOwner = self.owner,
           ObjectIdentifier(currentOwner) != ObjectIdentifier(owner) {
            stop()
        }
        self.owner = owner
        if beginsSession {
            activityTracker.start(metadata: owner.readAloudMetadata)
        }
        startFromCurrentPage()
    }

    func pause() {
        guard state == .playing || state == .preparing else { return }
        if driverHasStarted {
            cancelTransition()
            driver?.pause()
        } else {
            discardDriver(keeping: .paused)
        }
        state = .paused
        updateNowPlaying(state: .paused)
        activityTracker.pause()
        if let audioLease { audioPlayback.suspend(audioLease) }
    }

    func resume() {
        guard state == .paused else { return }
        if driver == nil {
            activityTracker.resume()
            startFromCurrentPage()
            return
        }
        beginTransition(to: .preparing) { [weak self] transitionGeneration in
            guard let self else { return }
            do {
                guard let audioLease = self.audioLease,
                      let activeDriver = self.driver else { return }
                try await self.audioPlayback.resume(audioLease)
                guard self.isCurrentGeneration(transitionGeneration) else { return }
                let driverID = ObjectIdentifier(activeDriver)
                activeDriver.resume()
                guard self.isCurrentGeneration(transitionGeneration),
                      let currentDriver = self.driver,
                      ObjectIdentifier(currentDriver) == driverID else { return }
                self.state = .playing
                self.updateNowPlaying(state: .playing)
                self.activityTracker.resume()
            } catch {
                guard self.isCurrentGeneration(transitionGeneration) else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    func stop() {
        cancelTransition()
        driver?.onEvent = nil
        driver?.stop()
        driver = nil
        driverHasStarted = false
        owner = nil
        activeEngine = nil
        currentAnchor = nil
        rawDriverAnchor = nil
        lastVisibleLocation = nil
        currentSegmentIndex = 0
        totalSegmentCount = 0
        chapterQueue = nil
        state = .idle
        shouldResumeAfterInterruption = false
        activityTracker.end()
        releaseAudioPlayback()
    }

    func stop(owner candidate: any ReadAloudSessionOwner) {
        guard owns(candidate) else { return }
        stop()
    }

    func owns(_ candidate: any ReadAloudSessionOwner) -> Bool {
        guard let owner else { return false }
        return ObjectIdentifier(owner) == ObjectIdentifier(candidate)
    }

    func seekToCurrentPage(owner: any ReadAloudSessionOwner) {
        guard owns(owner), state.isActive else { return }
        self.owner = owner
        guard let page = owner.readAloudPages[safe: owner.readAloudCurrentPageIndex] else {
            fail("当前页面不可朗读")
            return
        }
        let location = ReadAloudLocation(chapterIndex: page.chapterIndex, pageIndex: page.pageIndex)
        let remainPaused = state == .paused

        if let driver,
           driverHasStarted,
           activeEngine == preferences.selectedEngine,
           let segments = chapterQueue?.segments(startingAt: location),
           !segments.isEmpty {
            cancelTransition()
            currentAnchor = nil
            rawDriverAnchor = nil
            lastVisibleLocation = nil
            currentSegmentIndex = 0
            totalSegmentCount = segments.count
            state = remainPaused ? .paused : .preparing
            updateNowPlaying(state: state)
            driver.seek(segments: segments, paused: remainPaused)
            return
        }

        if state == .paused {
            discardDriver(keeping: .paused)
            return
        }

        startFromCurrentPage()
    }

    func rebuildQueuePreservingLocation(owner: any ReadAloudSessionOwner) {
        guard owns(owner), state.isActive else { return }
        if let location = currentAnchor?.location {
            owner.readAloudShow(location: location)
        }
        chapterQueue = nil
        if state == .paused {
            discardDriver(keeping: .paused)
        } else {
            startFromCurrentPage()
        }
    }

    func paginationDidChange(owner candidate: any ReadAloudSessionOwner) async {
        guard owns(candidate), state.isActive else { return }
        paginationRefreshRevision &+= 1
        let refreshRevision = paginationRefreshRevision
        let refreshGeneration = generation
        let pages = candidate.readAloudPages
        let previousAnchor = currentAnchor

        if let rawDriverAnchor {
            let resolved = ReadAloudAnchorResolver.resolve(
                rawDriverAnchor,
                in: pages
            )
            currentAnchor = resolved
            if let resolved { publishVisibleLocation(resolved.location) }
        }

        #if DEBUG
        TTSHighlightDiagnostics.logPaginationRefresh(
            stage: "resolved",
            revision: refreshRevision,
            generation: refreshGeneration,
            currentPageIndex: candidate.readAloudCurrentPageIndex,
            raw: rawDriverAnchor,
            before: previousAnchor,
            after: currentAnchor,
            pages: pages
        )
        #endif

        let chapterIndex = rawDriverAnchor?.location.chapterIndex
            ?? chapterQueue?.chapterIndex
            ?? pages[safe: candidate.readAloudCurrentPageIndex]?.chapterIndex
        guard let chapterIndex else { return }
        let chapterPages = pages.filter { $0.chapterIndex == chapterIndex }
        guard !chapterPages.isEmpty else { return }

        let segments = await buildQueue(chapterPages)
        guard paginationRefreshRevision == refreshRevision,
              generation == refreshGeneration,
              owns(candidate),
              state.isActive else {
            #if DEBUG
            TTSHighlightDiagnostics.logPaginationRefresh(
                stage: "queueDiscarded",
                revision: refreshRevision,
                generation: refreshGeneration,
                currentPageIndex: candidate.readAloudCurrentPageIndex,
                raw: rawDriverAnchor,
                before: previousAnchor,
                after: currentAnchor,
                pages: candidate.readAloudPages,
                extra: "currentRevision=\(paginationRefreshRevision) currentGeneration=\(generation) active=\(state.isActive ? 1 : 0)"
            )
            #endif
            return
        }
        chapterQueue = ReadAloudQueueSnapshot(
            chapterIndex: chapterIndex,
            segments: segments
        )
        #if DEBUG
        TTSHighlightDiagnostics.logPaginationRefresh(
            stage: "queueApplied",
            revision: refreshRevision,
            generation: refreshGeneration,
            currentPageIndex: candidate.readAloudCurrentPageIndex,
            raw: rawDriverAnchor,
            before: previousAnchor,
            after: currentAnchor,
            pages: candidate.readAloudPages,
            extra: "chapter=\(chapterIndex) pages=\(chapterPages.count) segments=\(segments.count)"
        )
        #endif
    }

    func selectEngine(_ selection: ReadAloudEngineSelection) {
        switch selection {
        case .system(let voiceIdentifier):
            preferences.selectSystemVoice(voiceIdentifier)
        case .http(let sourceID):
            preferences.selectHTTPSource(sourceID)
        }
        guard state.isActive else { return }
        if state == .paused {
            discardDriver(keeping: .paused)
        } else {
            startFromCurrentPage()
        }
    }

    func settingsDidChange() {
        guard state.isActive else { return }
        if state == .paused {
            discardDriver(keeping: .paused)
        } else {
            startFromCurrentPage()
        }
    }

    func changeChapter(by offset: Int) {
        guard offset != 0, let currentOwner = owner, state.isActive else { return }
        let remainPaused = state == .paused
        let ownerID = ObjectIdentifier(currentOwner)
        driver?.onEvent = nil
        driver?.stop()
        driver = nil
        driverHasStarted = false
        activeEngine = nil
        currentAnchor = nil
        rawDriverAnchor = nil
        beginTransition(to: remainPaused ? .paused : .preparing) { [weak self] transitionGeneration in
            guard let self else { return }
            let result = await currentOwner.readAloudChangeChapter(by: offset)
            guard self.isCurrentGeneration(transitionGeneration),
                  let activeOwner = self.owner,
                  ObjectIdentifier(activeOwner) == ownerID else { return }
            switch result {
            case .changed:
                if remainPaused {
                    self.discardDriver(keeping: .paused)
                    self.startNowPlaying(metadata: activeOwner.readAloudMetadata)
                    self.updateNowPlaying(state: .paused)
                } else {
                    self.startFromCurrentPage()
                }
            case .outOfBounds:
                if remainPaused {
                    self.state = .paused
                    self.updateNowPlaying(state: .paused)
                } else {
                    self.startFromCurrentPage()
                }
            case .failed(let message):
                self.fail(message)
            }
        }
    }

    private func startFromCurrentPage() {
        driver?.onEvent = nil
        driver?.stop()
        driver = nil
        driverHasStarted = false
        activeEngine = nil
        currentAnchor = nil
        rawDriverAnchor = nil
        lastVisibleLocation = nil
        currentSegmentIndex = 0
        totalSegmentCount = 0

        beginTransition(to: .preparing) { [weak self] transitionGeneration in
            guard let self else { return }
            await Task.yield()
            guard self.isCurrentGeneration(transitionGeneration) else { return }
            await self.prepareCurrentPageAndStart(transitionGeneration: transitionGeneration)
        }
    }

    private func prepareCurrentPageAndStart(transitionGeneration: Int) async {
        guard let owner else {
            fail("朗读内容已不可用")
            return
        }
        guard let currentPage = owner.readAloudPages[safe: owner.readAloudCurrentPageIndex] else {
            fail("当前页面不可朗读")
            return
        }

        let location = ReadAloudLocation(
            chapterIndex: currentPage.chapterIndex,
            pageIndex: currentPage.pageIndex
        )
        let queue: ReadAloudQueueSnapshot
        if let chapterQueue, chapterQueue.chapterIndex == currentPage.chapterIndex {
            queue = chapterQueue
        } else {
            let pages = owner.readAloudPages.filter { $0.chapterIndex == currentPage.chapterIndex }
            let builtSegments = await buildQueue(pages)
            guard isCurrentGeneration(transitionGeneration) else { return }
            queue = ReadAloudQueueSnapshot(
                chapterIndex: currentPage.chapterIndex,
                segments: builtSegments
            )
            chapterQueue = queue
        }
        let segments = queue.segments(startingAt: location)
        guard !segments.isEmpty else {
            fail("当前章节没有可朗读内容")
            return
        }

        let selection = preferences.selectedEngine
        let newDriver: any ReadAloudDriver
        do {
            newDriver = try driverFactory.makeDriver(for: selection)
        } catch {
            fail(error.localizedDescription)
            return
        }

        driver = newDriver
        activeEngine = selection
        totalSegmentCount = segments.count
        let driverID = ObjectIdentifier(newDriver)
        newDriver.onEvent = { [weak self] event in
            guard let self,
                  let activeDriver = self.driver,
                  ObjectIdentifier(activeDriver) == driverID else { return }
            self.handle(event)
        }

        do {
            guard let lease = try await acquireAudioPlayback(for: transitionGeneration),
                  let activeDriver = driver,
                  ObjectIdentifier(activeDriver) == driverID else { return }
            audioPlayback.startNowPlaying(metadata: owner.readAloudMetadata, for: lease)
            driverHasStarted = true
            activeDriver.start(segments: segments)
        } catch {
            guard isCurrentGeneration(transitionGeneration) else { return }
            fail(error.localizedDescription)
        }
    }

    private func handle(_ event: ReadAloudDriverEvent) {
        switch event {
        case .started(let segmentIndex):
            currentSegmentIndex = segmentIndex
            state = .playing
            updateNowPlaying(state: .playing)
        case .anchorChanged(let segmentIndex, let anchor):
            currentSegmentIndex = segmentIndex
            rawDriverAnchor = anchor
            let pages = owner?.readAloudPages ?? []
            currentAnchor = ReadAloudAnchorResolver.resolve(anchor, in: pages)
            #if DEBUG
            anchorEventSequence &+= 1
            TTSHighlightDiagnostics.logDriverAnchor(
                event: anchorEventSequence,
                generation: generation,
                segmentIndex: segmentIndex,
                engine: activeEngine,
                raw: anchor,
                resolved: currentAnchor,
                pages: pages
            )
            #endif
            state = .playing
            updateNowPlaying(state: .playing)
            if let currentAnchor { publishVisibleLocation(currentAnchor.location) }
        case .segmentSkipped(let segmentIndex, let message):
            currentSegmentIndex = segmentIndex
            Logger.warning(
                "[HTTP TTS] 跳过段落 index=\(segmentIndex): \(message)",
                module: .reader
            )
            errorPresenter.show(message: "第 \(segmentIndex + 1) 段朗读失败，已跳过：\(message)")
        case .finished:
            continueWithNextChapterOrFinish()
        case .failed(let message):
            fail(message)
        }
    }

    private func continueWithNextChapterOrFinish() {
        guard owner != nil else {
            finish()
            return
        }
        beginTransition(to: .preparing) { [weak self] transitionGeneration in
            guard let self, let currentOwner = self.owner else { return }
            let ownerID = ObjectIdentifier(currentOwner)
            let result = await currentOwner.readAloudAdvanceChapter()
            guard self.isCurrentGeneration(transitionGeneration),
                  let activeOwner = self.owner,
                  ObjectIdentifier(activeOwner) == ownerID else { return }
            switch result {
            case .advanced:
                self.startFromCurrentPage()
            case .reachedEnd:
                self.finish()
            case .stopped:
                activeOwner.readAloudSaveProgress()
                self.stop()
            case .failed(let message):
                self.fail(message)
            }
        }
    }

    private func finish() {
        let finishedOwner = owner
        finishedOwner?.readAloudSaveProgress()
        stop()
        finishedOwner?.readAloudSessionDidFinish()
    }

    private func fail(_ message: String) {
        Logger.error("朗读启动或播放失败: \(message)", module: .reader)
        cancelTransition()
        driver?.onEvent = nil
        driver?.stop()
        driver = nil
        driverHasStarted = false
        activeEngine = nil
        currentAnchor = nil
        rawDriverAnchor = nil
        chapterQueue = nil
        state = .failed(message: message)
        shouldResumeAfterInterruption = false
        activityTracker.end()
        releaseAudioPlayback()
        errorPresenter.show(message: message)
    }

    private func discardDriver(keeping state: ReadAloudPlaybackState) {
        cancelTransition()
        driver?.onEvent = nil
        driver?.stop()
        driver = nil
        driverHasStarted = false
        activeEngine = nil
        currentAnchor = nil
        rawDriverAnchor = nil
        lastVisibleLocation = nil
        currentSegmentIndex = 0
        totalSegmentCount = 0
        self.state = state
        updateNowPlaying(state: state)
    }

    private func beginTransition(
        to newState: ReadAloudPlaybackState,
        delayNanoseconds: UInt64 = 0,
        operation: @escaping @MainActor (Int) async -> Void
    ) {
        cancelTransition()
        state = newState
        updateNowPlaying(state: newState)
        let transitionGeneration = generation
        transitionTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: delayNanoseconds)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, self?.isCurrentGeneration(transitionGeneration) == true else { return }
            await operation(transitionGeneration)
        }
    }

    private func cancelTransition() {
        generation &+= 1
        transitionTask?.cancel()
        transitionTask = nil
    }

    private func isCurrentGeneration(_ value: Int) -> Bool {
        generation == value && !Task.isCancelled
    }

    private func publishVisibleLocation(_ location: ReadAloudLocation) {
        guard lastVisibleLocation != location else { return }
        owner?.readAloudShow(location: location)
        owner?.readAloudSaveProgress()
        lastVisibleLocation = location
    }

    private func togglePlayback() {
        if state == .paused {
            resume()
        } else if state == .playing || state == .preparing {
            pause()
        }
    }

    private func handle(_ interruption: ReadAloudAudioInterruption) {
        switch interruption {
        case .began:
            shouldResumeAfterInterruption = state == .playing || state == .preparing
            if shouldResumeAfterInterruption { pause() }
        case .ended(let shouldResume):
            let resume = shouldResumeAfterInterruption && shouldResume
            shouldResumeAfterInterruption = false
            if resume { self.resume() }
        }
    }

    private func acquireAudioPlayback(for transitionGeneration: Int) async throws -> AppAudioPlaybackLease? {
        let lease = try await audioPlayback.acquire(
            client: .readAloud,
            onPreempt: { [weak self] in self?.stop() },
            onInterruption: { [weak self] interruption in self?.handle(interruption) },
            remoteCommands: remoteCommands()
        )
        guard isCurrentGeneration(transitionGeneration) else {
            audioPlayback.release(lease)
            return nil
        }
        audioLease = lease
        return lease
    }

    private func releaseAudioPlayback() {
        guard let lease = audioLease else { return }
        audioLease = nil
        audioPlayback.release(lease)
    }

    private func startNowPlaying(metadata: ReadAloudMetadata) {
        guard let audioLease else { return }
        audioPlayback.startNowPlaying(metadata: metadata, for: audioLease)
    }

    private func updateNowPlaying(state: ReadAloudPlaybackState) {
        guard let audioLease else { return }
        audioPlayback.updateNowPlaying(state: state, for: audioLease)
    }

    private func remoteCommands() -> AppAudioRemoteCommands {
        AppAudioRemoteCommands(
            onPlay: { [weak self] in self?.resume() },
            onPause: { [weak self] in self?.pause() },
            onToggle: { [weak self] in self?.togglePlayback() },
            onStop: { [weak self] in self?.stop() },
            onNext: { [weak self] in self?.changeChapter(by: 1) },
            onPrevious: { [weak self] in self?.changeChapter(by: -1) }
        )
    }

}
