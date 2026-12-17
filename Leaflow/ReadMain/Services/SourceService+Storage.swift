import Foundation

// MARK: - SQLite 持久化加载与导入导出

extension SourceService {

    /// 加载本地保存的配置（从 AppDatabase.book_sources）
    func loadLocalSources() async {
        await loadLocalSourcesImpl(forceRefresh: false)
    }

    private func loadLocalSourcesImpl(forceRefresh: Bool) async {
        guard forceRefresh || !hasLoadedOnce else { return }
        guard !isLoadingSources else { return }
        isLoadingSources = true
        hasLoadedOnce = true
        defer { isLoadingSources = false }

        isLoading = true
        defer { isLoading = false }

        let db = database
        await db.flushPendingWrites()
        let loaded: [BookSource] = await BlockingIOExecutor.run {
            db.fetchAllBookSources()
        }
        self.bookSources = loaded
    }

    /// 从任意外部文件加载配置（导入/测试用）
    func loadSourcesFromFile(url: URL) -> [BookSource]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else { return nil }
            if let sources = try? JSONDecoder().decode([BookSource].self, from: data) {
                return sources
            }
            let sources = decodeSourcesRobust(from: data)
            return sources.isEmpty ? nil : sources
        } catch {
            Logger.info("[配置] 读取文件失败 \(url.lastPathComponent): \(error)")
            return nil
        }
    }

    /// 容错解码：逐个配置解析，跳过无法解码的
    func decodeSourcesRobust(from data: Data) -> [BookSource] {
        Self.decodeSourcesRobustStatic(from: data)
    }

    /// 立即将内存列表原子同步到 SQLite
    func saveLocalSources() {
        persistBatchSources(bookSources, replaceAll: true)
    }

    /// 异步有序保存接口（脱离 `@MainActor` 执行 SQLite 事务）
    @discardableResult
    func saveLocalSourcesImmediately() async -> Bool {
        let snapshot = bookSources
        do {
            try await database.performWriteAsync { db in
                try db.upsertBookSources(snapshot, replaceAll: true)
            }
            return true
        } catch {
            errorMessage = "配置保存失败: \(error.localizedDescription)"
            return false
        }
    }

    /// 快速同步加载 SQLite 配置到内存（先刷空写队列保证 Read-After-Write 一致性）
    func quickLoadLocalSources() {
        database.flushPendingWritesSync()
        self.bookSources = database.fetchAllBookSources()
    }

    /// 刷新配置列表（从 SQLite 加载）
    func fetchBookSources(forceRefresh: Bool = false) async {
        await loadLocalSourcesImpl(forceRefresh: forceRefresh)
    }

    /// 备份覆盖前准备（刷空有序写队列并做后台 checkpoint）
    func prepareForDiskRestore() async {
        let db = database
        await db.flushPendingWrites()
        await BlockingIOExecutor.run {
            db.checkpoint(truncate: false)
        }
    }

    /// 备份恢复写入 SQLite 后热重载书源并同步 JVM 宿主实体快照
    func reloadFromDiskAfterRestore() async {
        await loadLocalSourcesImpl(forceRefresh: true)
    }

    /// 直接查询 SQLite 当前存储的全部配置
    func loadSourcesFromDisk() -> [BookSource] {
        database.flushPendingWritesSync()
        return database.fetchAllBookSources()
    }

    /// 导入配置（从 JSON 字符串）
    /// - Returns: 导入成功的数量，-1 表示解析失败
    func importSources(from jsonString: String) -> Int {
        guard let data = jsonString.data(using: .utf8) else {
            errorMessage = "无法将文本转换为数据"
            return -1
        }
        switch Self.parseImportedSources(from: data) {
        case .success(let sources):
            let (mergedSources, count) = mergeImportedSources(sources)
            do {
                try database.upsertBookSources(sources, replaceAll: false)
                bookSources = mergedSources
                errorMessage = nil
                return count
            } catch {
                errorMessage = "配置保存失败: \(error.localizedDescription)"
                return -1
            }
        case .failure(let message):
            errorMessage = message
            Logger.warning("[导入] 解析失败: \(message)")
            return -1
        }
    }

    /// 异步导入已解码好的书源（供 `SmartImportService` 单次解析直传，避免二次编解码）。
    func importParsedSources(_ sources: [BookSource]) async -> Int {
        guard !sources.isEmpty else { return 0 }
        do {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SourceService import-write-start count=%ld", sources.count)
            }
            try await database.performWriteAsync { db in
                try db.upsertBookSources(sources, replaceAll: false)
            }
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SourceService import-write-finished")
            }
        } catch {
            errorMessage = "配置保存失败: \(error.localizedDescription)"
            return -1
        }
        // Merge against LIVE `bookSources` after `await` so concurrent edits/deletes are never clobbered.
        let (mergedSources, count) = mergeImportedSources(sources)
        bookSources = mergedSources
        errorMessage = nil
        return count
    }

    /// 异步导入配置（后台解码，避免主线程卡顿）
    /// - Returns: 导入成功的数量，-1 表示解析失败
    func importSourcesAsync(from jsonString: String) async -> Int {
        Logger.info("[导入调试] importSourcesAsync 开始: jsonLength=\(jsonString.count)")
        guard let data = jsonString.data(using: .utf8) else {
            errorMessage = "无法将文本转换为数据"
            return -1
        }

        let parseResult = await Self.parseImportedSourcesConcurrent(from: data)

        switch parseResult {
        case .success(let sources):
            Logger.info("[导入调试] 解析成功: \(sources.count) 个配置")
            return await importParsedSources(sources)
        case .failure(let message):
            errorMessage = message
            Logger.warning("[导入] 解析失败: \(message)")
            return -1
        }
    }

    @concurrent
    private nonisolated static func parseImportedSourcesConcurrent(from rawData: Data) async -> ImportParseResult {
        parseImportedSources(from: rawData)
    }

    private enum ImportParseResult: Sendable {
        case success([BookSource])
        case failure(String)
    }

    private nonisolated static func normalizeImportJSONData(_ rawData: Data) -> Data {
        var data = rawData
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            data = data.dropFirst(3)
        }
        return data
    }

    private nonisolated static func parseImportedSources(from rawData: Data) -> ImportParseResult {
        let data = normalizeImportJSONData(rawData)
        let decoder = JSONDecoder()

        do {
            let sources = try decoder.decode([BookSource].self, from: data)
            return .success(sources)
        } catch {
            Logger.warning("[导入] 数组解析失败，尝试逐条容错解码: \(error)")
            let robustSources = decodeSourcesRobustStatic(from: data)
            if !robustSources.isEmpty {
                return .success(robustSources)
            }
        }

        do {
            let source = try decoder.decode(BookSource.self, from: data)
            return .success([source])
        } catch {
            if #available(iOS 15.0, *),
               let obj = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any],
               let strictData = try? JSONSerialization.data(withJSONObject: obj),
               let source = try? decoder.decode(BookSource.self, from: strictData) {
                return .success([source])
            }
            if let decErr = error as? DecodingError {
                return .failure(decodingErrorMessage(decErr))
            }
            return .failure("解析失败: \(error.localizedDescription)")
        }
    }

    nonisolated static func decodeSourcesRobustStatic(from rawData: Data) -> [BookSource] {
        let data = normalizeImportJSONData(rawData)
        var parsedArray: [[String: Any]]?
        if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            parsedArray = arr
        } else if let rawArr = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            parsedArray = rawArr.compactMap { $0 as? [String: Any] }
        } else if #available(iOS 15.0, *),
                  let rawArr = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [Any] {
            parsedArray = rawArr.compactMap { $0 as? [String: Any] }
        }
        guard let jsonArray = parsedArray else {
            return []
        }
        let decoder = JSONDecoder()
        var sources: [BookSource] = []
        var failCount = 0
        for (index, jsonObj) in jsonArray.enumerated() {
            do {
                let itemData = try JSONSerialization.data(withJSONObject: jsonObj)
                let source = try decoder.decode(BookSource.self, from: itemData)
                sources.append(source)
            } catch {
                failCount += 1
                let name = jsonObj["bookSourceName"] as? String ?? "unknown"
                Logger.warning("[配置] 第\(index)个配置解码失败(\(name)): \(error)")
            }
        }
        if failCount > 0 {
            Logger.info("[配置] 容错解码完成: 成功 \(sources.count) 个, 失败 \(failCount) 个")
        }
        return sources
    }

    private nonisolated static func decodingErrorMessage(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context):
            return "缺少必要字段: \(key.stringValue)\n路径: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))"
        case .typeMismatch(let type, let context):
            return "类型不匹配: 期望 \(type)\n路径: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))"
        case .valueNotFound(let type, let context):
            return "值为空: \(type)\n路径: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))"
        case .dataCorrupted(let context):
            return "数据损坏: \(context.debugDescription)"
        @unknown default:
            return "未知解码错误: \(error.localizedDescription)"
        }
    }

    private func mergeImportedSources(_ importedSources: [BookSource]) -> (merged: [BookSource], importedCount: Int) {
        var merged = bookSources
        var indexById: [String: Int] = [:]
        indexById.reserveCapacity(merged.count)
        for (index, source) in merged.enumerated() {
            indexById[source.id] = index
        }
        var count = 0
        for source in importedSources {
            if let index = indexById[source.id] {
                merged[index] = source
            } else {
                indexById[source.id] = merged.count
                merged.append(source)
            }
            count += 1
        }
        return (merged, count)
    }

    /// 导出配置为 JSON 字符串
    func exportSources() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(bookSources)
            return String(data: data, encoding: .utf8)
        } catch {
            Logger.error(error, context: "导出配置失败")
            return nil
        }
    }
}
