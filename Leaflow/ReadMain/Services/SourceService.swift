import Foundation
import Combine
import UIKit

extension Notification.Name {
    static let sourcesDidChange = Notification.Name("sourcesDidChange")
}

/// 书源管理与 SQLite 持久化服务（解析 100% 委托给 JVM `LegadoWebBookClient`）
@MainActor
class SourceService: ObservableObject {

    static let shared = SourceService()

    let database: AppDatabase

    /// 内存有序书源列表；每次变更同步重建 `sourceIndex`，保证 `getSource(byUrl:)` 真 O(1) 强一致。
    @Published var bookSources: [BookSource] = [] {
        didSet {
            guard !(oldValue.isEmpty && bookSources.isEmpty) else { return }
            rebuildIndexSynchronously()
            LegadoHostEntityStore.updateSources(bookSources)
            NotificationCenter.default.post(name: .sourcesDidChange, object: nil)
        }
    }

    @Published private var sourceIndex: [String: BookSource] = [:]

    @Published var isLoading = false
    @Published var errorMessage: String?

    @discardableResult
    func reportError(_ appError: AppError) -> AppError {
        errorMessage = appError.errorDescription
        return appError
    }

    @discardableResult
    func reportError(_ error: Error, context: String? = nil) -> AppError {
        let appError = classifyNetworkError(error)
        errorMessage = appError.errorDescription
        if let context {
            Logger.error("[SourceService] \(context): \(error)", module: .sourceParser)
        }
        return appError
    }

    @Published var hasLoadedOnce = false
    var isLoadingSources = false

    @Published private var threadCountObserver: NSObjectProtocol?
    @Published private var lastObservedThreadCount: Int = 0

    init(database: AppDatabase = .shared) {
        self.database = database
        lastObservedThreadCount = ReadingSettings.shared.threadCount
        LegadoIO.setThreadCount(lastObservedThreadCount)
        if database === AppDatabase.shared {
            Task { await loadLocalSources() }
            threadCountObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let newMax = ReadingSettings.shared.threadCount
                    guard newMax != self.lastObservedThreadCount else { return }
                    self.lastObservedThreadCount = newMax
                    LegadoIO.setThreadCount(newMax)
                }
            }
        }
    }

    private func rebuildIndexSynchronously() {
        var map: [String: BookSource] = [:]
        map.reserveCapacity(bookSources.count)
        for src in bookSources {
            if map[src.bookSourceUrl] == nil {
                map[src.bookSourceUrl] = src
            }
        }
        sourceIndex = map
    }

    // MARK: - 增删改查（精确 SQLite 单行 / 事务持久化，零全量 JSON 写放大）

    private func enqueueClearPersistentStates(for sourceKeys: [String]) {
        guard !sourceKeys.isEmpty else { return }
        database.enqueueWrite { _ in
            LegadoStateStore.shared.clearSourceStates(sourceKeys: sourceKeys)
        }
    }

    func deleteSource(_ source: BookSource) {
        let url = source.bookSourceUrl
        bookSources.removeAll { $0.id == source.id }
        enqueueClearPersistentStates(for: [url])
        database.enqueueWrite { db in
            do {
                try db.deleteBookSources(urls: [url])
            } catch {
                Logger.error(error, context: "删除书源", module: .sourceParser)
            }
        }
    }

    func deleteBookSource(url: String) async -> Bool {
        guard let source = sourceIndex[url] ?? bookSources.first(where: { $0.id == url || $0.bookSourceUrl == url }) else {
            return false
        }
        deleteSource(source)
        return true
    }

    func clearAllSources() {
        let allKeys = bookSources.map(\.bookSourceUrl)
        bookSources.removeAll()
        enqueueClearPersistentStates(for: allKeys)
        database.enqueueWrite { db in
            do {
                try db.deleteAllBookSources()
            } catch {
                Logger.error(error, context: "清空书源", module: .sourceParser)
            }
        }
    }

    func toggleBookSource(url: String, enable: Bool) -> Bool {
        guard let index = bookSources.firstIndex(where: { $0.id == url || $0.bookSourceUrl == url }) else {
            return false
        }
        bookSources[index].enabled = enable
        persistSingleSource(bookSources[index], sortIndex: index)
        return true
    }

    func batchToggleSources(urls: Set<String>, enable: Bool) -> Int {
        var changedSources: [BookSource] = []
        var updated = bookSources
        for i in updated.indices where urls.contains(updated[i].id) || urls.contains(updated[i].bookSourceUrl) {
            updated[i].enabled = enable
            changedSources.append(updated[i])
        }
        if !changedSources.isEmpty {
            bookSources = updated
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    func batchToggleAllSources(enable: Bool) -> Int {
        var updated = bookSources
        var changedSources: [BookSource] = []
        for i in updated.indices where updated[i].enabled != enable {
            updated[i].enabled = enable
            changedSources.append(updated[i])
        }
        if !changedSources.isEmpty {
            bookSources = updated
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    func batchDeleteSources(urls: Set<String>) async -> Int {
        let before = bookSources.count
        let matched = bookSources.filter { urls.contains($0.id) || urls.contains($0.bookSourceUrl) }
        let matchedUrls = matched.map(\.bookSourceUrl)
        let matchedSet = Set(matchedUrls)
        bookSources.removeAll { matchedSet.contains($0.bookSourceUrl) }
        let removed = before - bookSources.count
        if removed > 0 {
            do {
                try await database.performWriteAsync { db in
                    LegadoStateStore.shared.clearSourceStates(sourceKeys: matchedUrls)
                    try db.deleteBookSources(urls: matchedUrls)
                }
            } catch {
                errorMessage = "批量删除配置失败: \(error.localizedDescription)"
                Logger.error(error, context: "批量删除书源", module: .sourceParser)
            }
        }
        return removed
    }

    func deleteDisabledSources() async -> Int {
        let before = bookSources.count
        let disabled = bookSources.filter { $0.enabled != true }
        let disabledUrls = disabled.map(\.bookSourceUrl)
        bookSources.removeAll { $0.enabled != true }
        let removed = before - bookSources.count
        if removed > 0 {
            do {
                try await database.performWriteAsync { db in
                    LegadoStateStore.shared.clearSourceStates(sourceKeys: disabledUrls)
                    try db.deleteBookSources(urls: disabledUrls)
                }
            } catch {
                errorMessage = "删除禁用配置失败: \(error.localizedDescription)"
                Logger.error(error, context: "删除禁用书源", module: .sourceParser)
            }
        }
        return removed
    }

    private static let noNetworkMessages: Set<String> = [
        "无网络连接", "网络连接丢失", "无法连接服务器", "找不到主机", "网络不可用"
    ]

    var isLastErrorNoNetwork: Bool {
        guard let msg = errorMessage else { return false }
        return Self.noNetworkMessages.contains(msg)
    }

    /// 真 O(1) 同步索引查找。
    func getSource(byId id: String) -> BookSource? {
        sourceIndex[id]
    }

    /// 真 O(1) 同步索引查找。
    func getSource(byUrl url: String) -> BookSource? {
        sourceIndex[url]
    }

    func getEnabledSources() -> [BookSource] {
        bookSources.filter { $0.enabled == true }
    }

    func updateSource(oldUrl: String, source: BookSource) -> Bool {
        let oldUrlTrimmed = oldUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = bookSources.firstIndex(where: {
            $0.bookSourceUrl == oldUrl || $0.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines) == oldUrlTrimmed
        }) else { return false }

        if oldUrl != source.bookSourceUrl,
           sourceIndex[source.bookSourceUrl] != nil {
            return false
        }
        bookSources[index] = source
        database.enqueueWrite { db in
            do {
                try db.replaceBookSource(oldUrl: oldUrl, with: source)
            } catch {
                Logger.error(error, context: "更新书源", module: .sourceParser)
            }
        }
        return true
    }

    func updateSource(_ source: BookSource) -> Bool {
        updateSource(oldUrl: source.bookSourceUrl, source: source)
    }

    func addSource(_ source: BookSource) -> Bool {
        guard !source.bookSourceUrl.isEmpty, sourceIndex[source.bookSourceUrl] == nil else { return false }
        let idx = bookSources.count
        bookSources.append(source)
        persistSingleSource(source, sortIndex: idx)
        return true
    }

    /// 静默落盘校验结果到 SQLite，不修改内存 `bookSources` 也不广播 `.sourcesDidChange`，
    /// 避免批量校验期间触发全局 SwiftUI 重绘与搜索页分组重建风暴。
    @discardableResult
    func persistCheckResultsQuietly(_ results: [String: LegadoSourceCheckResult], disableInvalid: Bool) -> Int {
        guard !results.isEmpty else { return 0 }
        var changedSources: [BookSource] = []
        changedSources.reserveCapacity(results.count)
        for (url, result) in results {
            guard var source = sourceIndex[url] else { continue }
            source.bookSourceGroup = result.bookSourceGroup
            source.bookSourceComment = result.bookSourceComment
            source.respondTime = result.respondTime
            if disableInvalid && !result.valid {
                source.enabled = false
            }
            changedSources.append(source)
        }
        if !changedSources.isEmpty {
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    /// 批量写回 Legado 校验核心产出的分组、错误注释与响应耗时，单事务落盘。
    @discardableResult
    func applyCheckResults(_ results: [String: LegadoSourceCheckResult], disableInvalid: Bool) -> Int {
        guard !results.isEmpty else { return 0 }
        var updated = bookSources
        var changedSources: [BookSource] = []
        for i in updated.indices {
            guard let result = results[updated[i].bookSourceUrl] else { continue }
            updated[i].bookSourceGroup = result.bookSourceGroup
            updated[i].bookSourceComment = result.bookSourceComment
            updated[i].respondTime = result.respondTime
            if disableInvalid && !result.valid {
                updated[i].enabled = false
            }
            changedSources.append(updated[i])
        }
        if !changedSources.isEmpty {
            bookSources = updated
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    // MARK: - 分组管理

    func getAllGroupNames() -> [String] {
        Set(bookSources.compactMap(\.bookSourceGroup)).sorted()
    }

    func updateSourceGroup(url: String, group: String?) -> Bool {
        guard let index = bookSources.firstIndex(where: { $0.id == url || $0.bookSourceUrl == url }) else {
            return false
        }
        bookSources[index].bookSourceGroup = group
        persistSingleSource(bookSources[index], sortIndex: index)
        return true
    }

    func batchUpdateSourceGroup(urls: Set<String>, group: String?) -> Int {
        var changedSources: [BookSource] = []
        var updated = bookSources
        for i in updated.indices where urls.contains(updated[i].id) || urls.contains(updated[i].bookSourceUrl) {
            updated[i].bookSourceGroup = group
            changedSources.append(updated[i])
        }
        if !changedSources.isEmpty {
            bookSources = updated
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    func renameGroup(from oldName: String, to newName: String) -> Int {
        guard oldName != newName else { return 0 }
        var changedSources: [BookSource] = []
        var updated = bookSources
        for i in updated.indices where (updated[i].bookSourceGroup ?? "未分组") == oldName {
            updated[i].bookSourceGroup = (newName == "未分组") ? nil : newName
            changedSources.append(updated[i])
        }
        if !changedSources.isEmpty {
            bookSources = updated
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    func mergeGroups(sourceGroups: [String], into target: String) -> Int {
        let groupSet = Set(sourceGroups)
        var changedSources: [BookSource] = []
        var updated = bookSources
        for i in updated.indices {
            let sourceGroup = updated[i].bookSourceGroup ?? "未分组"
            if groupSet.contains(sourceGroup) && sourceGroup != target {
                updated[i].bookSourceGroup = (target == "未分组") ? nil : target
                changedSources.append(updated[i])
            }
        }
        if !changedSources.isEmpty {
            bookSources = updated
            persistBatchSources(changedSources)
        }
        return changedSources.count
    }

    // MARK: - Internal SQLite Persistence Helpers (Ordered Single Write Lane)

    func persistSingleSource(_ source: BookSource, sortIndex: Int? = nil) {
        database.enqueueWrite { db in
            do {
                try db.upsertBookSource(source, sortIndex: sortIndex)
            } catch {
                Logger.error(error, context: "保存书源", module: .sourceParser)
            }
        }
    }

    func persistBatchSources(_ sources: [BookSource], replaceAll: Bool = false) {
        database.enqueueWrite { db in
            do {
                try db.upsertBookSources(sources, replaceAll: replaceAll)
            } catch {
                Logger.error(error, context: "批量保存书源", module: .sourceParser)
            }
        }
    }
}
