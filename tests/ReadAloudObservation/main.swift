import AVFoundation
import Combine
import Darwin
import Foundation

nonisolated enum ReadAloudEngineSelection: Equatable, Sendable {
    case system(voiceIdentifier: String)
    case http(sourceID: Int64)
}

nonisolated struct HttpTts: Sendable {
    let name: String
    let numericId: Int64
}

private struct PreferencesSnapshot: Equatable, CustomStringConvertible {
    let selectedHTTPSourceID: Int64?
    let systemVoiceIdentifier: String
    let systemRate: Float
    let systemPitch: Float
    let systemQueueAhead: Int
    let httpRate: Float
    let httpDownloadAhead: Int
    let httpTailTrimMilliseconds: Int

    var description: String {
        [
            "source=\(selectedHTTPSourceID.map { String($0) } ?? "nil")",
            "voice=\(systemVoiceIdentifier)",
            "systemRate=\(systemRate)",
            "systemPitch=\(systemPitch)",
            "systemQueueAhead=\(systemQueueAhead)",
            "httpRate=\(httpRate)",
            "httpDownloadAhead=\(httpDownloadAhead)",
            "httpTailTrimMilliseconds=\(httpTailTrimMilliseconds)"
        ].joined(separator: ", ")
    }

    func withSource(_ value: Int64?) -> Self {
        Self(
            selectedHTTPSourceID: value,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: systemRate,
            systemPitch: systemPitch,
            systemQueueAhead: systemQueueAhead,
            httpRate: httpRate,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withSystemVoice(_ value: String) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: value,
            systemRate: systemRate,
            systemPitch: systemPitch,
            systemQueueAhead: systemQueueAhead,
            httpRate: httpRate,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withSystemRate(_ value: Float) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: value,
            systemPitch: systemPitch,
            systemQueueAhead: systemQueueAhead,
            httpRate: httpRate,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withSystemPitch(_ value: Float) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: systemRate,
            systemPitch: value,
            systemQueueAhead: systemQueueAhead,
            httpRate: httpRate,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withSystemQueueAhead(_ value: Int) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: systemRate,
            systemPitch: systemPitch,
            systemQueueAhead: value,
            httpRate: httpRate,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withHTTPRate(_ value: Float) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: systemRate,
            systemPitch: systemPitch,
            systemQueueAhead: systemQueueAhead,
            httpRate: value,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withHTTPDownloadAhead(_ value: Int) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: systemRate,
            systemPitch: systemPitch,
            systemQueueAhead: systemQueueAhead,
            httpRate: httpRate,
            httpDownloadAhead: value,
            httpTailTrimMilliseconds: httpTailTrimMilliseconds
        )
    }

    func withHTTPTailTrim(_ value: Int) -> Self {
        Self(
            selectedHTTPSourceID: selectedHTTPSourceID,
            systemVoiceIdentifier: systemVoiceIdentifier,
            systemRate: systemRate,
            systemPitch: systemPitch,
            systemQueueAhead: systemQueueAhead,
            httpRate: httpRate,
            httpDownloadAhead: httpDownloadAhead,
            httpTailTrimMilliseconds: value
        )
    }
}

@MainActor
private final class ObservationHarness {
    let preferences: ReadAloudPreferences
    private(set) var objectSnapshots: [PreferencesSnapshot] = []
    private(set) var selectedIDValues: [Int64?] = []

    private var objectSubscription: AnyCancellable?
    private var projectionSubscription: AnyCancellable?

    init(defaults: UserDefaults) {
        let preferences = ReadAloudPreferences(defaults: defaults)
        self.preferences = preferences

        objectSubscription = preferences.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.objectSnapshots.append(self.snapshot())
            }
        }

        projectionSubscription = preferences.$selectedHTTPSourceID.sink { [weak self] value in
            MainActor.assumeIsolated {
                self?.selectedIDValues.append(value)
            }
        }
    }

    func snapshot() -> PreferencesSnapshot {
        PreferencesSnapshot(
            selectedHTTPSourceID: preferences.selectedHTTPSourceID,
            systemVoiceIdentifier: preferences.systemVoiceIdentifier,
            systemRate: preferences.systemRate,
            systemPitch: preferences.systemPitch,
            systemQueueAhead: preferences.systemQueueAhead,
            httpRate: preferences.httpRate,
            httpDownloadAhead: preferences.httpDownloadAhead,
            httpTailTrimMilliseconds: preferences.httpTailTrimMilliseconds
        )
    }

    func clearObjectSnapshots() {
        objectSnapshots.removeAll()
    }
}

private struct ObservationFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else {
        throw ObservationFailure(description: message)
    }
}

@MainActor
private func requireChanges(
    _ name: String,
    harness: ObservationHarness,
    expectedBefore: [PreferencesSnapshot],
    expectedAfter: PreferencesSnapshot,
    mutate: @MainActor () -> Void
) throws {
    harness.clearObjectSnapshots()
    mutate()

    try require(
        harness.objectSnapshots == expectedBefore,
        "\(name): objectWillChange snapshots were \(harness.objectSnapshots), expected \(expectedBefore)"
    )
    let actualAfter = harness.snapshot()
    try require(
        actualAfter == expectedAfter,
        "\(name): final state was \(actualAfter), expected \(expectedAfter)"
    )
}

@MainActor
private func runObservationTest(expectMissingNotification: Bool) throws {
    let suiteName = "ReadAloudObservation.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        throw ObservationFailure(description: "could not create isolated UserDefaults suite")
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(41, forKey: "ReadAloudSelectedHttpSourceID")
    defaults.set("voice.initial", forKey: "SpeechVoiceIdentifier")
    defaults.set(Float(0.4), forKey: "SpeechRate")
    defaults.set(Float(1.1), forKey: "SpeechPitch")
    defaults.set(3, forKey: "SpeechQueueAhead")
    defaults.set(Float(1.2), forKey: "HttpTtsSpeechRate")
    defaults.set(5, forKey: "HttpTtsDownloadAheadCount")
    defaults.set(0, forKey: "HttpTtsTailTrimMs")

    let harness = ObservationHarness(defaults: defaults)
    let preferences = harness.preferences
    let initial = PreferencesSnapshot(
        selectedHTTPSourceID: 41,
        systemVoiceIdentifier: "voice.initial",
        systemRate: 0.4,
        systemPitch: 1.1,
        systemQueueAhead: 3,
        httpRate: 1.2,
        httpDownloadAhead: 5,
        httpTailTrimMilliseconds: 0
    )
    try require(harness.snapshot() == initial, "initial preferences did not load from the isolated suite")
    try require(harness.selectedIDValues == [41], "$selectedHTTPSourceID did not publish its initial value")

    if expectMissingNotification {
        harness.clearObjectSnapshots()
        preferences.selectHTTPSource(72)
        try require(
            harness.objectSnapshots.isEmpty,
            "expected the baseline objectWillChange publisher to emit nothing, got \(harness.objectSnapshots)"
        )
        try require(
            harness.selectedIDValues == [41, 72],
            "baseline lost the $selectedHTTPSourceID projection: \(harness.selectedIDValues)"
        )
        try require(preferences.selectedHTTPSourceID == 72, "baseline source selection did not mutate storage")
        print("PASS expected baseline: objectWillChange had no event; $selectedHTTPSourceID emitted [41, 72].")
        return
    }

    let httpSelected = initial.withSource(72)
    try requireChanges(
        "selectHTTPSource",
        harness: harness,
        expectedBefore: [initial],
        expectedAfter: httpSelected
    ) {
        preferences.selectHTTPSource(72)
    }
    try require(preferences.selectedEngine == .http(sourceID: 72), "HTTP selection did not select the HTTP engine")

    let systemSelected = httpSelected.withSource(nil).withSystemVoice("voice.next")
    try requireChanges(
        "selectSystemVoice",
        harness: harness,
        expectedBefore: [httpSelected, httpSelected.withSource(nil)],
        expectedAfter: systemSelected
    ) {
        preferences.selectSystemVoice("voice.next")
    }
    try require(
        preferences.selectedEngine == .system(voiceIdentifier: "voice.next"),
        "system selection did not select the system engine"
    )

    let systemRate = systemSelected.withSystemRate(0.65)
    try requireChanges(
        "setSystemRate",
        harness: harness,
        expectedBefore: [systemSelected],
        expectedAfter: systemRate
    ) {
        preferences.setSystemRate(0.65)
    }

    let systemPitch = systemRate.withSystemPitch(1.4)
    try requireChanges(
        "setSystemPitch",
        harness: harness,
        expectedBefore: [systemRate],
        expectedAfter: systemPitch
    ) {
        preferences.setSystemPitch(1.4)
    }

    let systemQueueAhead = systemPitch.withSystemQueueAhead(7)
    try requireChanges(
        "setSystemQueueAhead",
        harness: harness,
        expectedBefore: [systemPitch],
        expectedAfter: systemQueueAhead
    ) {
        preferences.setSystemQueueAhead(7)
    }

    let httpRate = systemQueueAhead.withHTTPRate(2.3)
    try requireChanges(
        "setHTTPRate",
        harness: harness,
        expectedBefore: [systemQueueAhead],
        expectedAfter: httpRate
    ) {
        preferences.setHTTPRate(2.3)
    }

    let httpDownloadAhead = httpRate.withHTTPDownloadAhead(9)
    try requireChanges(
        "setHTTPDownloadAhead",
        harness: harness,
        expectedBefore: [httpRate],
        expectedAfter: httpDownloadAhead
    ) {
        preferences.setHTTPDownloadAhead(9)
    }

    let httpTailTrim = httpDownloadAhead.withHTTPTailTrim(220)
    try requireChanges(
        "setHTTPTailTrim",
        harness: harness,
        expectedBefore: [httpDownloadAhead],
        expectedAfter: httpTailTrim
    ) {
        preferences.setHTTPTailTrim(milliseconds: 220)
    }

    let secondHTTPSelection = httpTailTrim.withSource(84)
    try requireChanges(
        "selectHTTPSource after settings updates",
        harness: harness,
        expectedBefore: [httpTailTrim],
        expectedAfter: secondHTTPSelection
    ) {
        preferences.selectHTTPSource(84)
    }

    let removedHTTPSelection = secondHTTPSelection.withSource(nil)
    try requireChanges(
        "removeHTTPSelection",
        harness: harness,
        expectedBefore: [secondHTTPSelection],
        expectedAfter: removedHTTPSelection
    ) {
        preferences.removeHTTPSelection()
    }

    try require(
        harness.selectedIDValues == [41, 72, nil, 84, nil],
        "$selectedHTTPSourceID projection changed: \(harness.selectedIDValues)"
    )
    try require(
        preferences.selectedEngine == .system(voiceIdentifier: "voice.next"),
        "removing HTTP selection did not restore the selected system engine"
    )

    print("PASS objectWillChange emitted before-mutation notifications for all tested assignments.")
    print("PASS $selectedHTTPSourceID projection: [41, 72, nil, 84, nil].")
}

@main
private struct ReadAloudObservationTest {
    @MainActor
    static func main() {
        let expectMissingNotification = CommandLine.arguments.contains("--expect-missing-notification")
        do {
            try runObservationTest(expectMissingNotification: expectMissingNotification)
        } catch {
            print("FAIL \(error)")
            Darwin.exit(EXIT_FAILURE)
        }
    }
}
