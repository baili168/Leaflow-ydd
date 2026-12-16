import Foundation
import Combine

enum ReaderSpeechSupport {
    static let verticalScrollUnsupportedMessage = "上下滚动模式暂时不支持朗读"

    @MainActor
    static func showVerticalScrollUnsupportedToast() {
        AppErrorPresenter.shared.warning(verticalScrollUnsupportedMessage)
    }
}

/// TTS 播放器视图所需的 ViewModel 抽象协议
/// 让 ReaderViewModel 和 LocalReaderViewModel 都能驱动 TtsPlayerView
@MainActor
protocol TtsPlayable: ReadAloudSessionOwner, ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    // MARK: - TTS 状态
    var isAnySpeaking: Bool { get }
    var isSpeechPreparing: Bool { get }
    var isAnyPaused: Bool { get }
    var readAloudCoordinator: ReadAloudCoordinator { get }
    var readAloudPreferences: ReadAloudPreferences { get }
    var httpTtsSources: [HttpTts] { get }

    // MARK: - 章节 & 分页
    var currentChapterIndex: Int { get }

    // MARK: - 显示信息
    var ttsCoverUrl: String? { get }
    var ttsCoverBook: Book? { get }
    var ttsBookAuthor: String? { get }
    var ttsBookFingerprint: String { get }
    var ttsChapterCount: Int { get }
    func ttsChapterName(at index: Int) -> String?

    // MARK: - 操作
    func toggleSpeech()
    func stopSpeech()
}

extension TtsPlayable {
    var readAloudPreferences: ReadAloudPreferences { .shared }
    var httpTtsSources: [HttpTts] { HttpTtsSourceRepository.shared.sources }
}

// MARK: - ReaderViewModel + TtsPlayable

extension ReaderViewModel: TtsPlayable {
    var ttsCoverUrl: String? { book.effectiveCoverUrl }
    var ttsCoverBook: Book? { book }
    var ttsBookAuthor: String? { book.author }
    var ttsBookFingerprint: String { book.contentFingerprint }
    var ttsChapterCount: Int { chapters.count }
    func ttsChapterName(at index: Int) -> String? { chapters[safe: index]?.name }
}

// MARK: - LocalReaderViewModel + TtsPlayable

extension LocalReaderViewModel: TtsPlayable {
    var ttsCoverUrl: String? { nil }
    var ttsCoverBook: Book? { nil }
    var ttsBookAuthor: String? { book.author }
    var ttsBookFingerprint: String { book.fileName }
    var ttsChapterCount: Int { chapters.count }
    func ttsChapterName(at index: Int) -> String? { chapters[safe: index]?.title }
}
