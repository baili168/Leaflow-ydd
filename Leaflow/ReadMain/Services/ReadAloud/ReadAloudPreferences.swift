import AVFoundation
import Foundation
import Combine

nonisolated struct ReadAloudVoice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let language: String

    init(voice: AVSpeechSynthesisVoice) {
        id = voice.identifier
        name = voice.name
        language = voice.language
    }
}

@MainActor
final class ReadAloudPreferences: ObservableObject {
    static let shared = ReadAloudPreferences()

    // The default Combine publisher reflects over @Published storage at first
    // access. Newer Swift reflection metadata can resolve to a weak symbol on
    // iOS 15; provide the publisher directly for this startup-critical singleton.
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()

    private enum Key {
        static let selectedSourceID = "ReadAloudSelectedHttpSourceID"
        static let legacySelectedSourceName = "CurrentHttpTts"
        static let systemVoice = "SpeechVoiceIdentifier"
        static let systemRate = "SpeechRate"
        static let systemPitch = "SpeechPitch"
        static let systemQueueAhead = "SpeechQueueAhead"
        static let httpRate = "HttpTtsSpeechRate"
        static let httpDownloadAhead = "HttpTtsDownloadAheadCount"
        static let httpTailTrim = "HttpTtsTailTrimMs"
    }

    private let defaults: UserDefaults

    // The stored publisher avoids the iOS 15 reflection path. Because that
    // bypasses ObservableObject's synthesized @Published wiring, explicitly
    // forward each mutation while retaining the projected $property streams.
    @Published private(set) var selectedHTTPSourceID: Int64? {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var systemVoiceIdentifier: String {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var systemRate: Float {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var systemPitch: Float {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var systemQueueAhead: Int {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var httpRate: Float {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var httpDownloadAhead: Int {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var httpTailTrimMilliseconds: Int {
        willSet { objectWillChange.send() }
    }

    let availableSystemVoices: [ReadAloudVoice]

    var selectedEngine: ReadAloudEngineSelection {
        if let selectedHTTPSourceID {
            return .http(sourceID: selectedHTTPSourceID)
        }
        return .system(voiceIdentifier: systemVoiceIdentifier)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow ReadAloudPreferences init")
        }
        availableSystemVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter {
                $0.language.hasPrefix("zh")
                    || $0.language.hasPrefix("cmn")
                    || $0.language.hasPrefix("yue")
            }
            .sorted {
                if $0.quality != $1.quality {
                    return $0.quality.rawValue > $1.quality.rawValue
                }
                return $0.name < $1.name
            }
            .map(ReadAloudVoice.init)

        selectedHTTPSourceID = (defaults.object(forKey: Key.selectedSourceID) as? NSNumber)?.int64Value
        systemVoiceIdentifier = defaults.string(forKey: Key.systemVoice)
            ?? availableSystemVoices.first?.id
            ?? ""
        systemRate = Self.normalizedSystemRate(
            (defaults.object(forKey: Key.systemRate) as? NSNumber)?.floatValue
                ?? AVSpeechUtteranceDefaultSpeechRate
        )
        systemPitch = Self.normalizedSystemPitch(
            (defaults.object(forKey: Key.systemPitch) as? NSNumber)?.floatValue ?? 1
        )
        systemQueueAhead = Self.normalizedSystemQueueAhead(
            (defaults.object(forKey: Key.systemQueueAhead) as? NSNumber)?.intValue ?? 3
        )
        httpRate = Self.normalizedHTTPRate(
            (defaults.object(forKey: Key.httpRate) as? NSNumber)?.floatValue ?? 1
        )
        httpDownloadAhead = Self.normalizedHTTPDownloadAhead(
            (defaults.object(forKey: Key.httpDownloadAhead) as? NSNumber)?.intValue ?? 5
        )
        httpTailTrimMilliseconds = Self.normalizedHTTPTailTrim(
            (defaults.object(forKey: Key.httpTailTrim) as? NSNumber)?.intValue ?? 0
        )
    }

    func migrateLegacySourceSelection(using sources: [HttpTts]) {
        guard selectedHTTPSourceID == nil,
              let legacyName = defaults.string(forKey: Key.legacySelectedSourceName),
              let source = sources.first(where: { $0.name == legacyName }) else { return }
        selectHTTPSource(source.numericId)
        defaults.removeObject(forKey: Key.legacySelectedSourceName)
    }

    func reload() {
        selectedHTTPSourceID = (defaults.object(forKey: Key.selectedSourceID) as? NSNumber)?.int64Value
        systemVoiceIdentifier = defaults.string(forKey: Key.systemVoice)
            ?? availableSystemVoices.first?.id
            ?? ""
        systemRate = Self.normalizedSystemRate(
            (defaults.object(forKey: Key.systemRate) as? NSNumber)?.floatValue
                ?? AVSpeechUtteranceDefaultSpeechRate
        )
        systemPitch = Self.normalizedSystemPitch(
            (defaults.object(forKey: Key.systemPitch) as? NSNumber)?.floatValue ?? 1
        )
        systemQueueAhead = Self.normalizedSystemQueueAhead(
            (defaults.object(forKey: Key.systemQueueAhead) as? NSNumber)?.intValue ?? 3
        )
        httpRate = Self.normalizedHTTPRate(
            (defaults.object(forKey: Key.httpRate) as? NSNumber)?.floatValue ?? 1
        )
        httpDownloadAhead = Self.normalizedHTTPDownloadAhead(
            (defaults.object(forKey: Key.httpDownloadAhead) as? NSNumber)?.intValue ?? 5
        )
        httpTailTrimMilliseconds = Self.normalizedHTTPTailTrim(
            (defaults.object(forKey: Key.httpTailTrim) as? NSNumber)?.intValue ?? 0
        )
    }

    func selectSystemVoice(_ identifier: String) {
        selectedHTTPSourceID = nil
        systemVoiceIdentifier = identifier
        defaults.removeObject(forKey: Key.selectedSourceID)
        defaults.removeObject(forKey: Key.legacySelectedSourceName)
        defaults.set(identifier, forKey: Key.systemVoice)
    }

    func selectHTTPSource(_ sourceID: Int64) {
        selectedHTTPSourceID = sourceID
        defaults.set(sourceID, forKey: Key.selectedSourceID)
        defaults.removeObject(forKey: Key.legacySelectedSourceName)
    }

    func removeHTTPSelection() {
        selectedHTTPSourceID = nil
        defaults.removeObject(forKey: Key.selectedSourceID)
        defaults.removeObject(forKey: Key.legacySelectedSourceName)
    }

    func setSystemRate(_ value: Float) {
        systemRate = Self.normalizedSystemRate(value)
        defaults.set(systemRate, forKey: Key.systemRate)
    }

    func setSystemPitch(_ value: Float) {
        systemPitch = Self.normalizedSystemPitch(value)
        defaults.set(systemPitch, forKey: Key.systemPitch)
    }

    func setSystemQueueAhead(_ value: Int) {
        systemQueueAhead = Self.normalizedSystemQueueAhead(value)
        defaults.set(systemQueueAhead, forKey: Key.systemQueueAhead)
    }

    func setHTTPRate(_ value: Float) {
        httpRate = Self.normalizedHTTPRate(value)
        defaults.set(httpRate, forKey: Key.httpRate)
    }

    func setHTTPDownloadAhead(_ value: Int) {
        httpDownloadAhead = Self.normalizedHTTPDownloadAhead(value)
        defaults.set(httpDownloadAhead, forKey: Key.httpDownloadAhead)
    }

    func setHTTPTailTrim(milliseconds: Int) {
        httpTailTrimMilliseconds = Self.normalizedHTTPTailTrim(milliseconds)
        defaults.set(httpTailTrimMilliseconds, forKey: Key.httpTailTrim)
    }

    func voiceDisplayName(_ voice: ReadAloudVoice) -> String {
        let languageNames = [
            "zh-CN": "普通话", "zh-TW": "台湾", "zh-HK": "粤语",
            "zh-Hans": "简体中文", "zh-Hant": "繁体中文",
            "cmn-CN": "普通话", "cmn-TW": "台湾", "yue-CN": "粤语", "yue-HK": "粤语"
        ]
        return "\(voice.name) (\(languageNames[voice.language] ?? voice.language))"
    }

    nonisolated static func systemRateToMultiplier(_ rate: Float) -> Float {
        if rate <= 0.5 {
            return 0.5 + (rate - 0.25) * 2
        }
        return 1 + (rate - 0.5) * 8
    }

    nonisolated static func systemMultiplierToRate(_ multiplier: Float) -> Float {
        if multiplier <= 1 {
            return 0.25 + (multiplier - 0.5) * 0.5
        }
        return 0.5 + (multiplier - 1) * 0.125
    }

    private static func normalizedSystemRate(_ value: Float) -> Float {
        guard value.isFinite else { return AVSpeechUtteranceDefaultSpeechRate }
        return max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, value))
    }

    private static func normalizedSystemPitch(_ value: Float) -> Float {
        guard value.isFinite else { return 1 }
        return max(0.5, min(2, value))
    }

    private static func normalizedSystemQueueAhead(_ value: Int) -> Int {
        max(1, min(10, value))
    }

    private static func normalizedHTTPRate(_ value: Float) -> Float {
        guard value.isFinite else { return 1 }
        return max(0.1, min(3, value))
    }

    private static func normalizedHTTPDownloadAhead(_ value: Int) -> Int {
        max(1, min(20, value))
    }

    private static func normalizedHTTPTailTrim(_ value: Int) -> Int {
        max(0, min(500, value))
    }
}
