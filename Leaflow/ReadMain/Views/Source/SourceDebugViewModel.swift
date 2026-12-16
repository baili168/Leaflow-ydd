import Foundation
import Combine

enum DebugStageSource: Int, CaseIterable, Identifiable, Sendable {
    case list = 10
    case info = 20
    case toc = 30
    case content = 40

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .list: return "列表源码"
        case .info: return "详情源码"
        case .toc: return "目录源码"
        case .content: return "正文源码"
        }
    }
}

struct DebugLogEntry: Identifiable, Sendable {
    let id: Int
    let state: Int
    let elapsedMs: Int64
    let showTime: Bool
    let msg: String

    var formattedTime: String {
        let totalCs = max(0, elapsedMs) / 10
        let cs = totalCs % 100
        let totalSec = totalCs / 100
        let sec = totalSec % 60
        let min = totalSec / 60
        return String(format: "[%02d:%02d.%02d]", min, sec, cs)
    }

    var displayLine: String {
        guard showTime else { return msg }
        return "\(formattedTime) \(msg)"
    }
}

@MainActor
final class SourceDebugViewModel: ObservableObject {
    let source: BookSource

    @Published var inputKey: String
    @Published var isRunning = false
    @Published var lastRunSucceeded: Bool?
    @Published var totalElapsedMs: Int64 = 0
    @Published var logs: [DebugLogEntry] = []
    @Published var stageSources: [DebugStageSource: String] = [:]

    @Published var exploreKinds: [LegadoExploreKindDTO] = []
    @Published var isLoadingExploreKinds = false
    @Published var exploreKindsError: String?

    @Published private var debugTask: Task<Void, Never>?
    @Published private var exploreKindsTask: Task<Void, Never>?
    @Published private var activeRunId: UUID?
    @Published private var nextLogId = 0

    init(source: BookSource) {
        self.source = source
        self.inputKey = Self.defaultKeyword(for: source)
    }

    static func defaultKeyword(for source: BookSource) -> String {
        if let kw = source.ruleSearch?.checkKeyWord?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            return kw
        }
        if let kw = source.checkKeyWord?.trimmingCharacters(in: .whitespacesAndNewlines), !kw.isEmpty {
            return kw
        }
        return "我的"
    }

    var hasExploreUrl: Bool {
        !(source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var hasLoginConfig: Bool {
        let hasUrl = !(source.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasUi = !(source.loginUi?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasUrl || hasUi
    }

    func startDebug(key overrideKey: String? = nil) {
        let trimmed = (overrideKey ?? inputKey).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = trimmed.isEmpty ? Self.defaultKeyword(for: source) : trimmed
        inputKey = effectiveKey

        cancelDebug()
        logs.removeAll(keepingCapacity: true)
        stageSources.removeAll(keepingCapacity: true)
        lastRunSucceeded = nil
        totalElapsedMs = 0
        nextLogId = 0
        isRunning = true

        let runId = UUID()
        activeRunId = runId
        let capturedSource = source
        let onEvent: @Sendable (LegadoSourceDebugEvent) -> Void = { [weak self] event in
            Task { @MainActor in
                self?.handleEvent(event, runId: runId)
            }
        }

        debugTask = Task { [weak self] in
            do {
                let summary = try await LegadoIO.run {
                    try LegadoWebBookClient.debugSource(source: capturedSource, key: effectiveKey, onEvent: onEvent)
                }
                guard let self, self.activeRunId == runId else { return }
                self.totalElapsedMs = summary.elapsedMs
                if self.lastRunSucceeded == nil {
                    self.lastRunSucceeded = summary.ok
                }
                self.isRunning = false
                self.debugTask = nil
            } catch is CancellationError {
                guard let self, self.activeRunId == runId else { return }
                self.appendLocalMessage("已取消调试", state: -1)
                self.isRunning = false
                self.debugTask = nil
            } catch {
                guard let self, self.activeRunId == runId else { return }
                self.appendLocalMessage(error.localizedDescription, state: -1)
                self.lastRunSucceeded = false
                self.isRunning = false
                self.debugTask = nil
            }
        }
    }

    func cancelDebug() {
        debugTask?.cancel()
        debugTask = nil
        exploreKindsTask?.cancel()
        exploreKindsTask = nil
        isLoadingExploreKinds = false
        activeRunId = nil
        isRunning = false
    }

    func clearLogs() {
        guard !isRunning else { return }
        logs.removeAll()
        stageSources.removeAll()
        lastRunSucceeded = nil
        totalElapsedMs = 0
    }

    func applyPrefix(_ prefix: String) {
        var current = inputKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.hasPrefix("++") || current.hasPrefix("--") {
            current = String(current.dropFirst(2))
        }
        inputKey = prefix + current
    }

    func loadExploreKindsIfNeeded(force: Bool = false) {
        guard hasExploreUrl else { return }
        guard force || exploreKinds.isEmpty, !isLoadingExploreKinds else { return }
        guard let exploreUrl = source.exploreUrl else { return }

        exploreKindsTask?.cancel()
        isLoadingExploreKinds = true
        exploreKindsError = nil
        let capturedSource = source

        exploreKindsTask = Task { [weak self] in
            let outcome = try? await LegadoIO.run {
                LegadoWebBookClient.evalExploreKindsOutcome(
                    source: capturedSource,
                    exploreUrl: exploreUrl,
                    forceRefresh: force
                )
            }
            guard let self, !Task.isCancelled else { return }
            self.exploreKinds = (outcome?.kinds ?? []).filter { kind in
                let url = kind.url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return !url.isEmpty
            }
            self.exploreKindsError = outcome?.exception
            self.isLoadingExploreKinds = false
            self.exploreKindsTask = nil
        }
    }

    func formattedLogsForCopy() -> String {
        logs.map(\.displayLine).joined(separator: "\n")
    }

    private func handleEvent(_ event: LegadoSourceDebugEvent, runId: UUID) {
        guard activeRunId == runId else { return }
        totalElapsedMs = max(totalElapsedMs, event.elapsedMs)
        if let stage = DebugStageSource(rawValue: event.state) {
            stageSources[stage] = event.msg
            return
        }
        nextLogId += 1
        logs.append(DebugLogEntry(
            id: nextLogId,
            state: event.state,
            elapsedMs: event.elapsedMs,
            showTime: event.showTime,
            msg: event.msg
        ))
        if event.state == 1000 {
            lastRunSucceeded = true
        } else if event.state == -1 {
            lastRunSucceeded = false
        }
    }

    private func appendLocalMessage(_ msg: String, state: Int) {
        nextLogId += 1
        logs.append(DebugLogEntry(
            id: nextLogId,
            state: state,
            elapsedMs: totalElapsedMs,
            showTime: true,
            msg: msg
        ))
    }
}
