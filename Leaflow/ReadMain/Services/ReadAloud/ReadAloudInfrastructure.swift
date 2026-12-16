@preconcurrency import AVFoundation
import UIKit

nonisolated protocol ReadAloudAudioSessionBackend: Sendable {
    func activate(mixWithOthers: Bool) async throws
    func deactivate() async
}

actor AVReadAloudAudioSessionBackend: ReadAloudAudioSessionBackend {
    func activate(mixWithOthers: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = []
        if mixWithOthers { options.insert(.mixWithOthers) }
        try session.setCategory(.playback, mode: .default, options: options)
        try session.setActive(true)
    }

    func deactivate() {
        do {
            try AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        } catch {
            Logger.warning("释放朗读音频会话失败: \(error.localizedDescription)", module: .reader)
        }
    }
}

@MainActor
final class ReadAloudAudioSessionController: ReadAloudAudioSessionControlling {
    static let shared = ReadAloudAudioSessionController()

    var onInterruption: ((ReadAloudAudioInterruption) -> Void)?

    private let backend: ReadAloudAudioSessionBackend
    private let mixWithOthers: @MainActor () -> Bool
    private let transitionQueue = AsyncSerialQueue()
    private var activeLease: ReadAloudAudioSessionLease?
    private let interruptionObserver = UncheckedLockedState<(any NSObjectProtocol)?>(nil)

    init(
        backend: ReadAloudAudioSessionBackend = AVReadAloudAudioSessionBackend(),
        mixWithOthers: @escaping @MainActor () -> Bool = {
            UserDefaults.standard.bool(forKey: "ttsMixWithOthers")
        }
    ) {
        self.backend = backend
        self.mixWithOthers = mixWithOthers
        interruptionObserver.value = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                self?.handleInterruption(type: rawType, options: rawOptions)
            }
        }
    }

    deinit {
        if let token = interruptionObserver.value {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func activate(for lease: ReadAloudAudioSessionLease) async throws {
        activeLease = lease
        let shouldMix = mixWithOthers()
        let errorBox = UncheckedLockedState<Error?>(nil)
        let task = transitionQueue.enqueueMainActor { [weak self] in
            guard let self, self.activeLease == lease else { return }
            do {
                try await self.backend.activate(mixWithOthers: shouldMix)
            } catch {
                if self.activeLease == lease {
                    self.activeLease = nil
                }
                errorBox.value = error
            }
        }
        await task.value
        if let error = errorBox.value {
            throw error
        }
    }

    func deactivate(for lease: ReadAloudAudioSessionLease) async {
        guard activeLease == lease else { return }
        activeLease = nil
        let task = transitionQueue.enqueueMainActor { [weak self] in
            guard let self, self.activeLease == nil else { return }
            await self.backend.deactivate()
        }
        await task.value
    }

    private func handleInterruption(type rawType: UInt?, options rawOptions: UInt) {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            onInterruption?(.began)
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            onInterruption?(.ended(shouldResume: options.contains(.shouldResume)))
        @unknown default:
            break
        }
    }
}

@MainActor
final class DefaultReadAloudActivityTracker: ReadAloudActivityTracking {
    func start(metadata: ReadAloudMetadata) {
        ReadingDurationTracker.shared.pauseSession()
        ListeningDurationTracker.shared.startSession(
            bookFingerprint: metadata.bookFingerprint,
            bookName: metadata.bookName
        )
    }

    func pause() {
        ListeningDurationTracker.shared.pauseSession()
        if UIApplication.shared.applicationState == .active {
            ReadingDurationTracker.shared.resumeSession()
        }
    }

    func resume() {
        ReadingDurationTracker.shared.pauseSession()
        ListeningDurationTracker.shared.resumeSession()
    }

    func end() {
        ListeningDurationTracker.shared.endSession()
        if UIApplication.shared.applicationState == .active {
            ReadingDurationTracker.shared.resumeSession()
        }
    }
}

@MainActor
final class DefaultReadAloudErrorPresenter: ReadAloudErrorPresenting {
    private let postToast: @MainActor (String, Bool) -> Void

    init(
        postToast: @escaping @MainActor (String, Bool) -> Void = { message, isLong in
            JSToastBridge.post(message, isLong: isLong)
        }
    ) {
        self.postToast = postToast
    }

    func show(message: String) {
        postToast(message, true)
    }
}
