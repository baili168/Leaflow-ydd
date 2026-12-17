import Foundation

// MARK: - 智能导入服务

/// JSON 数据类型识别结果
nonisolated enum ImportDataType: String, Sendable {
    case bookSource = "配置文件"
    case httpTts = "朗读源"
    case replaceRule = "替换规则"
}

/// 智能导入结果
nonisolated struct SmartImportResult: Sendable {
    let type: ImportDataType
    let count: Int
    let message: String
    var isSuccess: Bool { count > 0 }
}

/// 智能识别 JSON 类型并导入到对应位置（全部解析与分类脱离 `@MainActor` 执行，单次解码零重编码）。
nonisolated enum SmartImportService {
    typealias URLDataLoader = @Sendable (String) async throws -> Data

    // A concrete holder deliberately avoids reifying the async @Sendable closure
    // as a generic argument. The Swift 6 compiler's extended function metadata
    // accessor is weak-linked and unavailable in the iOS 15 runtime.
    private nonisolated final class URLLoaderStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var loader: URLDataLoader = { rawURL in
            try await SmartImportService.loadImportData(from: rawURL)
        }

        var value: URLDataLoader {
            get {
                lock.lock()
                defer { lock.unlock() }
                return loader
            }
            set {
                lock.lock()
                loader = newValue
                lock.unlock()
            }
        }
    }

    private static let urlDataLoaderStorage = URLLoaderStorage()

    static var urlDataLoader: URLDataLoader {
        get { urlDataLoaderStorage.value }
        set { urlDataLoaderStorage.value = newValue }
    }

    /// 检测 JSON 字符串的数据类型（不执行导入）
    static func detectType(from jsonString: String) -> ImportDataType? {
        guard let data = jsonString.data(using: .utf8) else { return nil }
        return detectType(from: data)
    }
    
    /// 检测 Data 的数据类型（不执行导入）
    static func detectType(from data: Data) -> ImportDataType? {
        if sourceProjectURLs(from: data) != nil {
            return .bookSource
        }
        return classifyImportData(from: data)
    }

    private enum ParsedImportPayload: Sendable {
        case bookSources([BookSource])
        case httpTts
        case replaceRule
    }

    @concurrent
    private static func parseImportPayloadConcurrent(from data: Data) async throws -> ParsedImportPayload? {
        if let projectSources = try await resolveBookSourceProject(from: data) {
            return .bookSources(projectSources)
        }
        guard let type = classifyImportData(from: data) else {
            return nil
        }
        switch type {
        case .bookSource:
            guard let sources = decodeBookSourcesAssumingBookSource(from: data) else {
                return nil
            }
            return .bookSources(sources)
        case .httpTts:
            return .httpTts
        case .replaceRule:
            return .replaceRule
        }
    }
    
    /// 智能识别并导入 JSON 字符串，返回导入结果（解析全部在 `@concurrent` 后台完成，仅结果写回在 `@MainActor`）。
    @MainActor
    static func smartImport(from jsonString: String) async -> SmartImportResult? {
        guard let data = jsonString.data(using: .utf8) else {
            return nil
        }

        let payload: ParsedImportPayload?
        do {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SmartImport parse-start bytes=%ld", data.count)
            }
            payload = try await parseImportPayloadConcurrent(from: data)
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SmartImport parse-finished has-payload=%d", payload == nil ? 0 : 1)
            }
        } catch let error as SourceProjectImportError {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SmartImport parse-project-error")
            }
            return SmartImportResult(type: .bookSource, count: 0, message: error.localizedDescription)
        } catch {
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SmartImport parse-error type=%@", String(describing: type(of: error)))
            }
            return SmartImportResult(type: .bookSource, count: 0, message: "网络请求失败: \(error.localizedDescription)")
        }

        guard let payload else {
            return nil
        }

        switch payload {
        case .bookSources(let sources):
            if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                NSLog("LeaflowUIFlow SmartImport import-sources count=%ld", sources.count)
            }
            return await importBookSources(sources)

        case .httpTts:
            let count = HttpTtsSourceRepository.shared.importSources(from: jsonString)
            return SmartImportResult(
                type: .httpTts,
                count: count,
                message: count > 0 ? "成功导入 \(count) 个朗读源" : "朗读源导入失败"
            )

        case .replaceRule:
            let count = ReplaceRuleService.shared.importRules(from: jsonString)
            return SmartImportResult(
                type: .replaceRule,
                count: count,
                message: count > 0 ? "成功导入 \(count) 条替换规则" : "替换规则导入失败或无有效规则"
            )
        }
    }

    @concurrent
    static func resolveBookSourceProject(from data: Data) async throws -> [BookSource]? {
        guard let sourceURLs = sourceProjectURLs(from: data) else {
            return nil
        }

        var visitedURLs = Set<String>()
        return try await collectBookSources(from: sourceURLs, visitedURLs: &visitedURLs)
    }
    
    private static func stripUTF8BOM(from data: Data) -> Data {
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            return data.dropFirst(3)
        }
        return data
    }

    private static func parseLenientJSONObject(from data: Data) -> Any? {
        let cleaned = stripUTF8BOM(from: data)
        if let obj = try? JSONSerialization.jsonObject(with: cleaned, options: [.fragmentsAllowed]) {
            return obj
        }
        if #available(iOS 15.0, *) {
            if let obj = try? JSONSerialization.jsonObject(with: cleaned, options: [.json5Allowed, .fragmentsAllowed]) {
                return obj
            }
        }
        return nil
    }

    private static func classifyImportData(from data: Data) -> ImportDataType? {
        guard let jsonObject = parseLenientJSONObject(from: data) else {
            return nil
        }

        if let dictionary = jsonObject as? [String: Any] {
            return classifyObject(dictionary)
        }

        guard let array = jsonObject as? [Any], !array.isEmpty else {
            return nil
        }

        let objects = array.compactMap { $0 as? [String: Any] }
        guard !objects.isEmpty else {
            return nil
        }

        // 容错识别：数组中只要存在合法条目（而非 allSatisfy），避免 500 条里坏 1 条就整包拒收
        let bookSourceHits = objects.filter(isBookSourceObject).count
        let httpTtsHits = objects.filter(isHttpTtsObject).count
        let replaceRuleHits = objects.filter(isReplaceRuleObject).count
        if bookSourceHits > 0 && bookSourceHits >= httpTtsHits && bookSourceHits >= replaceRuleHits {
            return .bookSource
        }
        if httpTtsHits > 0 && httpTtsHits >= replaceRuleHits {
            return .httpTts
        }
        if replaceRuleHits > 0 {
            return .replaceRule
        }

        return nil
    }

    private static func classifyObject(_ dictionary: [String: Any]) -> ImportDataType? {
        if isBookSourceObject(dictionary) {
            return .bookSource
        }
        if isHttpTtsObject(dictionary) {
            return .httpTts
        }
        if isReplaceRuleObject(dictionary) {
            return .replaceRule
        }
        return nil
    }

    private static func isBookSourceObject(_ dictionary: [String: Any]) -> Bool {
        hasNonEmptyString("bookSourceUrl", in: dictionary) && hasNonEmptyString("bookSourceName", in: dictionary)
    }

    private static func isHttpTtsObject(_ dictionary: [String: Any]) -> Bool {
        hasNonEmptyString("name", in: dictionary) && hasNonEmptyString("url", in: dictionary)
    }

    private static func isReplaceRuleObject(_ dictionary: [String: Any]) -> Bool {
        hasNonEmptyString("pattern", in: dictionary)
    }

    private static func hasNonEmptyString(_ key: String, in dictionary: [String: Any]) -> Bool {
        guard let value = dictionary[key] as? String else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func sourceProjectURLs(from data: Data) -> [String]? {
        guard let jsonObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawURLs = jsonObject["sourceUrls"] as? [String] else {
            return nil
        }

        let trimmedURLs = rawURLs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return trimmedURLs.isEmpty ? nil : trimmedURLs
    }

    private static func decodeBookSourcesAssumingBookSource(from rawData: Data) -> [BookSource]? {
        let data = stripUTF8BOM(from: rawData)
        let decoder = JSONDecoder()
        if let sources = try? decoder.decode([BookSource].self, from: data) {
            return sources
        }
        let robustSources = SourceService.decodeSourcesRobustStatic(from: data)
        if !robustSources.isEmpty {
            return robustSources
        }
        if let source = try? decoder.decode(BookSource.self, from: data) {
            return [source]
        }
        return nil
    }

    private static func decodedBookSources(from data: Data) -> [BookSource]? {
        guard classifyImportData(from: data) == .bookSource else {
            return nil
        }
        return decodeBookSourcesAssumingBookSource(from: data)
    }

    private static func collectBookSources(from sourceURLs: [String], visitedURLs: inout Set<String>) async throws -> [BookSource] {
        var collectedSources: [BookSource] = []

        for rawURL in sourceURLs {
            guard visitedURLs.insert(rawURL).inserted else {
                continue
            }

            let payload = try await urlDataLoader(rawURL)
            if let nestedSources = try await resolveBookSourceProject(from: payload) {
                collectedSources.append(contentsOf: nestedSources)
                continue
            }

            guard let decoded = decodedBookSources(from: payload) else {
                throw SourceProjectImportError.unsupportedPayload(rawURL)
            }
            collectedSources.append(contentsOf: decoded)
        }

        return collectedSources
    }

    @MainActor
    private static func importBookSources(_ sources: [BookSource]) async -> SmartImportResult {
        let count = await SourceService.shared.importParsedSources(sources)
        return SmartImportResult(
            type: .bookSource,
            count: max(count, 0),
            message: count > 0 ? "成功导入 \(count) 个配置文件" : "配置文件导入失败或无新配置文件"
        )
    }

    private static func loadImportData(from rawURL: String) async throws -> Data {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let disableUserAgentSuffix = "#requestWithoutUA"
        let needsEmptyUserAgent = trimmed.hasSuffix(disableUserAgentSuffix)
        let normalizedURLString = needsEmptyUserAgent
            ? String(trimmed.dropLast(disableUserAgentSuffix.count))
            : trimmed

        guard let url = URL(string: normalizedURLString) else {
            throw URLError(.badURL)
        }

        if needsEmptyUserAgent {
            var request = URLRequest(url: url)
            request.setValue("", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await PlatformHTTP.sharedSession.data(for: request)
            return data
        }

        let (data, _) = try await PlatformHTTP.sharedSession.data(from: url)
        return data
    }

    private enum SourceProjectImportError: LocalizedError {
        case unsupportedPayload(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedPayload(let sourceURL):
                return "配置文件项目包含无法识别的内容: \(sourceURL)"
            }
        }
    }
    
    /// 从网络 URL 下载 JSON 并智能导入
    @MainActor
    static func smartImportFromURL(_ url: URL) async -> SmartImportResult? {
        do {
            let data = try await fetchImportData(from: url)
            guard let jsonString = String(data: data, encoding: .utf8) else {
                return SmartImportResult(type: .bookSource, count: 0, message: "数据编码不支持")
            }
            return await smartImport(from: jsonString)
        } catch {
            return SmartImportResult(type: .bookSource, count: 0, message: "网络请求失败: \(error.localizedDescription)")
        }
    }

    static func fetchImportData(from url: URL) async throws -> Data {
        try await urlDataLoader(url.absoluteString)
    }
}
