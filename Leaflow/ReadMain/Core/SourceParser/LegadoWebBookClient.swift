import Foundation
import LegadoCoreEngine

/// 书源解析错误类型
nonisolated enum SourceParserError: Error, LocalizedError {
    case sourceNotFound
    case invalidUrl
    case networkError(Error)
    case parsingFailed(String)
    case decodingFailed
    case noSearchRule
    case noBookInfoRule
    case noTocRule
    case noContentRule
    case jsExecutionFailed(String)

    var errorDescription: String? {
        switch self {
        case .sourceNotFound: return "配置不存在"
        case .invalidUrl: return "无效的URL"
        case .networkError(let error): return "网络错误: \(error.localizedDescription)"
        case .parsingFailed(let message): return "解析失败: \(message)"
        case .decodingFailed: return "解码失败"
        case .noSearchRule: return "缺少搜索规则"
        case .noBookInfoRule: return "缺少书籍信息规则"
        case .noTocRule: return "缺少目录规则"
        case .noContentRule: return "缺少正文规则"
        case .jsExecutionFailed(let message): return "JS执行失败: \(message)"
        }
    }
}

// MARK: - Typed Wire DTOs

nonisolated struct LegadoResolvedRequest: Decodable, Sendable {
    let ruleUrl: String?
    let url: String?
    let fullUrl: String?
    let method: String?
    let headers: [String: String]?
    let body: String?
    let encodedForm: String?
}

nonisolated struct LegadoExecutedUrlResponse: Decodable, Sendable {
    let url: String?
    let body: String?
    let dataBase64: String?
    let statusCode: Int?
    let headers: [String: String]?
    let redirect: Bool?
    let request: LegadoResolvedRequest?

    var rawBodyData: Data? {
        if let b64 = dataBase64, !b64.isEmpty, let decoded = Data(base64Encoded: b64) {
            return decoded
        }
        return body?.data(using: .utf8)
    }
}

nonisolated struct LegadoReviewDTO: Decodable, Sendable {
    let avatar: String?
    let content: String?
    let postTime: String?
}

nonisolated struct LegadoExploreKindStyleDTO: Codable, Hashable, Sendable {
    let layoutFlexGrow: Double?
    let layoutFlexShrink: Double?
    let layoutAlignSelf: String?
    let layoutFlexBasisPercent: Double?
    let layoutWrapBefore: Bool?

    enum CodingKeys: String, CodingKey {
        case layoutFlexGrow = "layout_flexGrow"
        case layoutFlexShrink = "layout_flexShrink"
        case layoutAlignSelf = "layout_alignSelf"
        case layoutFlexBasisPercent = "layout_flexBasisPercent"
        case layoutWrapBefore = "layout_wrapBefore"
    }
}

nonisolated struct LegadoExploreKindDTO: Decodable, Sendable {
    let title: String?
    let url: String?
    let viewName: String?
    let isActionUrl: Bool?
    let style: LegadoExploreKindStyleDTO?
    let type: String?
    let chars: [String]?
    let defaultValue: String?
    let action: String?

    enum CodingKeys: String, CodingKey {
        case title, url, viewName, isActionUrl, style, type, chars, action
        case defaultValue = "default"
    }
}

nonisolated struct LegadoExploreKindsOutcomeDTO: Decodable, Sendable {
    let kinds: [LegadoExploreKindDTO]?
    let infoMap: [String: String]?
    let shouldSave: Bool?
    let exception: String?
}

nonisolated struct LegadoSourceDebugEvent: Decodable, Sendable {
    let state: Int
    let elapsedMs: Int64
    let showTime: Bool
    let msg: String
}

nonisolated struct LegadoSourceDebugSummary: Decodable, Sendable {
    let ok: Bool
    let elapsedMs: Int64
}

nonisolated struct LegadoSourceCheckConfig: Codable, Equatable, Sendable {
    var keyword: String = "我的"
    var timeoutSeconds: Int = 180
    var wSourceComment: Bool = true
    var checkDomain: Bool = false
    var checkSearch: Bool = true
    var checkDiscovery: Bool = true
    var checkInfo: Bool = true
    var checkCategory: Bool = true
    var checkContent: Bool = true
    var concurrentCount: Int = 8
    var autoDisableInvalid: Bool = false
}

nonisolated struct LegadoSourceCheckProgress: Decodable, Sendable {
    let sourceUrl: String
    let elapsedMs: Int64
    let message: String
}

nonisolated struct LegadoSourceCheckResult: Decodable, Sendable {
    let valid: Bool
    let respondTime: Int64
    let bookSourceGroup: String?
    let bookSourceComment: String?
    let invalidGroups: [String]
    let finalMessage: String
}

nonisolated struct LegadoSourceCheckBatchResultItem: Decodable, Sendable {
    let sourceUrl: String
    let valid: Bool
    let respondTime: Int64
    let bookSourceGroup: String?
    let bookSourceComment: String?
    let invalidGroups: [String]?
    let finalMessage: String

    var asCheckResult: LegadoSourceCheckResult {
        LegadoSourceCheckResult(
            valid: valid,
            respondTime: respondTime,
            bookSourceGroup: bookSourceGroup,
            bookSourceComment: bookSourceComment,
            invalidGroups: invalidGroups ?? [],
            finalMessage: finalMessage
        )
    }
}

nonisolated struct LegadoSourceCheckBatchEvent: Decodable, Sendable {
    let kind: String?
    let sessionId: String?
    let sourceUrl: String?
    let elapsedMs: Int64?
    let message: String?
    let completedCount: Int?
    let totalCount: Int?
    let isFinal: Bool?
    let progress: [String: String]?
    let results: [LegadoSourceCheckBatchResultItem]?
    let valid: Bool?
    let respondTime: Int64?
    let bookSourceGroup: String?
    let bookSourceComment: String?
    let invalidGroups: [String]?
    let finalMessage: String?

    var allResults: [(sourceUrl: String, result: LegadoSourceCheckResult)] {
        if let results, !results.isEmpty {
            return results.map { ($0.sourceUrl, $0.asCheckResult) }
        }
        if let sourceUrl, let single = asCheckResult {
            return [(sourceUrl, single)]
        }
        return []
    }

    var asCheckResult: LegadoSourceCheckResult? {
        guard kind == "result", let valid, let respondTime, let finalMessage else { return nil }
        return LegadoSourceCheckResult(
            valid: valid,
            respondTime: respondTime,
            bookSourceGroup: bookSourceGroup,
            bookSourceComment: bookSourceComment,
            invalidGroups: invalidGroups ?? [],
            finalMessage: finalMessage
        )
    }
}

nonisolated struct LegadoSourceCheckBatchSummary: Decodable, Sendable {
    let sessionId: String
    let totalCount: Int
    let completedCount: Int
}

nonisolated struct LegadoBatchSearchItemDTO: Decodable, Sendable {
    let key: String?
    let primary: LegadoBookWire
    let sources: [LegadoBookWire]?
    let originCount: Int?

    var resolvedKey: String {
        if let key, !key.isEmpty { return key }
        let name = (primary.fields["name"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = (primary.fields["author"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(name)\u{1F}\(author)"
    }

    func toSearchResultBook(sourceLookup: [String: BookSource], insertionOrder: Int) -> SearchResultBook {
        let convertedSources = (sources ?? []).map { $0.toBook(sourceLookup: sourceLookup).searchMinimal() }
        let primaryBook = primary.toBook(sourceLookup: sourceLookup).searchMinimal()
        let finalSources = convertedSources.isEmpty ? [primaryBook] : convertedSources
        var result = SearchResultBook(
            bookname: primaryBook.bookname,
            author: primaryBook.author,
            booknameLower: primaryBook.bookname.lowercased(),
            authorLower: (primaryBook.author ?? "").lowercased(),
            coverUrl: primaryBook.coverUrl,
            lastChapter: primaryBook.lastChapter,
            kind: primaryBook.kind,
            wordCount: primaryBook.wordCount,
            intro: primaryBook.intro,
            sources: finalSources,
            insertionOrder: insertionOrder
        )
        result.refreshDisplayProperties()
        return result
    }
}

nonisolated extension LegadoBookWire {
    var originUrl: String { fields["origin"]?.stringValue ?? "" }
    var originName: String { fields["originName"]?.stringValue ?? "" }

    func toBook(sourceLookup: [String: BookSource]) -> Book {
        let src = sourceLookup[originUrl] ?? BookSource(bookSourceUrl: originUrl, bookSourceName: originName)
        return toBook(source: src)
    }
}

nonisolated struct LegadoBatchSearchEvent: Decodable, Sendable {
    let sessionId: String
    let page: Int
    let searchedCount: Int
    let totalCount: Int
    let failedCount: Int
    let hasMore: Bool
    let isFinal: Bool
    let isDelta: Bool?
    let rankedKeys: [String]?
    let upsertedItems: [LegadoBatchSearchItemDTO]?
    let items: [LegadoBatchSearchItemDTO]?

    var effectiveUpserts: [LegadoBatchSearchItemDTO] {
        upsertedItems ?? items ?? []
    }
}

nonisolated struct LegadoBatchSearchSummary: Decodable, Sendable {
    let sessionId: String
    let page: Int?
    let totalCount: Int?
    let searchedCount: Int?
    let failedCount: Int?
    let isEmpty: Bool
    let hasMore: Bool
    let expired: Bool?
    let error: String?
}

nonisolated struct LegadoChangeSourceEvent: Decodable, Sendable {
    let searchedCount: Int
    let totalCount: Int
    let isFinal: Bool
    let books: [LegadoBookWire]
}

nonisolated struct LegadoChangeSourceSummary: Decodable, Sendable {
    let totalCount: Int
    let searchedCount: Int
    let matchedCount: Int
}

nonisolated struct LegadoChangeCoverEvent: Decodable, Sendable {
    let searchedCount: Int
    let totalCount: Int
    let isFinal: Bool
    let books: [LegadoBookWire]
}

nonisolated struct LegadoChangeCoverSummary: Decodable, Sendable {
    let totalCount: Int
    let searchedCount: Int
    let coverCount: Int
}

// MARK: - LegadoWebBookClient (Thin Typed 13-Action Swift Client -> OpenJDK Mobile LegadoEngine)

nonisolated enum LegadoWebBookClient {

    // MARK: - Core JSON-RPC Primitives

    static func invoke(_ action: String, payload: [String: Any?], host: LegadoPlatformHost? = nil) throws -> String {
        LegadoCoreEngineRuntime.initialize()
        let clean = payload.compactMapValues { $0 }
        let payloadJson: String? = clean.isEmpty ? nil : try serializeDict(clean)
        return try LegadoEngine.invoke(
            action,
            payloadJson: payloadJson,
            host: host ?? LegadoPlatformIOHost(),
            taskId: LegadoIOCancellation.currentTaskId
        )
    }

    static func invokeBinary(
        _ action: String,
        payload: [String: Any?],
        inputData: Data? = nil,
        host: LegadoPlatformHost? = nil
    ) throws -> Data {
        LegadoCoreEngineRuntime.initialize()
        let clean = payload.compactMapValues { $0 }
        let payloadJson: String? = clean.isEmpty ? nil : try serializeDict(clean)
        return try LegadoEngine.invokeBinary(
            action,
            payloadJson: payloadJson,
            inputData: inputData,
            host: host ?? LegadoPlatformIOHost(),
            taskId: LegadoIOCancellation.currentTaskId
        )
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let str = String(data: data, encoding: .utf8) else { throw SourceParserError.decodingFailed }
        return str
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        guard let data = json.data(using: .utf8) else { throw SourceParserError.decodingFailed }
        return try JSONDecoder().decode(type, from: data)
    }

    private static func serializeDict(_ dict: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let str = String(data: data, encoding: .utf8) else { throw SourceParserError.decodingFailed }
        return str
    }

    static func encodeSourceJSON(_ s: BookSource) throws -> String { try encodeJSON(s) }

    private static func syncMutatedBookToBookshelf(_ updated: Book) {
        Task { @MainActor in
            guard let live = BookService.shared.bookshelf.first(where: { $0.matchesBookshelfIdentity(as: updated) }) else { return }
            var merged = live
            if !updated.bookUrl.isEmpty { merged.bookUrl = updated.bookUrl }
            if !updated.bookname.isEmpty { merged.bookname = updated.bookname }
            if let v = updated.author, !v.isEmpty { merged.author = v }
            if let v = updated.coverUrl, !v.isEmpty { merged.coverUrl = v }
            if let v = updated.intro, !v.isEmpty { merged.intro = v }
            if let v = updated.kind, !v.isEmpty { merged.kind = v }
            if let v = updated.wordCount, !v.isEmpty { merged.wordCount = v }
            if let v = updated.lastChapter, !v.isEmpty { merged.lastChapter = v }
            if let v = updated.tocUrl, !v.isEmpty { merged.tocUrl = v }
            if let v = updated.bookType, v > 0 { merged.bookType = v }
            merged.variable = updated.variable
            if let rev = updated.reverseToc { merged.reverseToc = rev }
            if let ur = updated.useReplaceRule { merged.useReplaceRule = ur }
            if let v = updated.infoHtml, !v.isEmpty { merged.infoHtml = v }
            if let v = updated.tocHtml, !v.isEmpty { merged.tocHtml = v }
            if let v = updated.downloadUrls, !v.isEmpty { merged.downloadUrls = v }
            if let v = updated.legadoOverlayJson { merged.legadoOverlayJson = v }
            BookService.shared.updateBook(merged)
        }
    }

    // MARK: - Private Typed Response Envelopes

    private struct BooksEnvelope: Decodable { let books: [LegadoBookWire]?; let lastRawResponse: String? }
    private struct BookEnvelope: Decodable { let book: LegadoBookWire?; let lastRawResponse: String? }
    private struct TocEnvelope: Decodable { let book: LegadoBookWire?; let chapters: [LegadoChapterWire]?; let lastRawResponse: String? }
    private struct ContentEnvelope: Decodable {
        let content: String?
        let book: LegadoBookWire?
        let chapter: LegadoChapterWire?
        let readerAccessUrl: String?
        let chapterTitle: String?
        let lastRawResponse: String?
    }
    private struct PayActionEnvelope: Decodable {
        let ok: Bool?
        let paid: Bool?
        let url: String?
        let result: String?
        let book: LegadoBookWire?
        let chapter: LegadoChapterWire?
    }
    private struct GenericScriptEnvelope: Decodable {
        let stringValue: String?
        let jsonString: String?
        let isBool: Bool?
        let boolValue: Bool?
        let isNullOrUndefined: Bool?
        let bookJson: String?
        let chapterJson: String?
        let javaVars: [String: String]?
    }
    private struct CloseSessionEnvelope: Decodable { let book: LegadoBookWire? }
    private struct TextEnvelope: Decodable { let text: String? }
    private struct ErrorEnvelope: Decodable { let error: String? }

    // MARK: - 1-6. Core Book Pipelines (`book.search`, `book.explore`, `book.info`, `book.toc`, `book.content`, `book.reviews`)

    static func searchBook(source: BookSource, keyword: String, page: Int = 1, maxResults: Int? = nil) throws -> [Book] {
        guard let searchUrl = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !searchUrl.isEmpty else {
            throw SourceParserError.noSearchRule
        }
        let host = LegadoPlatformIOHost(source: source, presentationContext: .automatic)
        let out = try invoke("book.search", payload: [
            "sourceJson": try encodeSourceJSON(source),
            "key": keyword, "page": page, "maxResults": maxResults ?? 0
        ], host: host)
        let env = try decodeJSON(BooksEnvelope.self, from: out)
        if let raw = env.lastRawResponse { DebugCapture.shared.storeResponse(raw) }
        return (env.books ?? []).map { $0.toBook(source: source) }
    }

    private static func isSearchableSource(_ source: BookSource) -> Bool {
        guard source.enabled != false else { return false }
        let trimmed = source.searchUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !trimmed.isEmpty && trimmed != "#"
    }

    private static func encodeSourceParts(_ sources: [BookSource]) -> [[String: Any]] {
        sources.enumerated().map { idx, src in
            var dict: [String: Any] = [
                "bookSourceUrl": src.bookSourceUrl,
                "bookSourceName": src.bookSourceName,
                "customOrder": src.customOrder ?? idx,
                "enabled": src.enabled ?? true
            ]
            if let group = src.bookSourceGroup, !group.isEmpty {
                dict["bookSourceGroup"] = group
            }
            return dict
        }
    }

    /// 1:1 upstream `SearchModel.kt` streaming multi-source search session with lazy per-source loading and delta frames.
    @discardableResult
    static func startSearchSession(
        sessionId: String,
        keyword: String,
        scope: String = "",
        sources: [BookSource]? = nil,
        threadCount: Int = 8,
        precision: Bool = false,
        onEvent: @escaping @Sendable (LegadoBatchSearchEvent) -> Void
    ) throws -> LegadoBatchSearchSummary {
        let host = LegadoPlatformIOHost(
            presentationContext: .automatic,
            executionPolicy: .batch,
            onEvent: { topic, payloadJson in
                guard topic == "bookSearch",
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let event = try? JSONDecoder().decode(LegadoBatchSearchEvent.self, from: data) else { return }
                onEvent(event)
            }
        )
        var payload: [String: Any?] = [
            "mode": "session.start",
            "sessionId": sessionId,
            "key": keyword,
            "scope": scope,
            "threadCount": max(1, min(16, threadCount)),
            "precision": precision
        ]
        if let sources {
            let searchable = sources.filter(isSearchableSource)
            if LegadoHostEntityStore.containsAllSources(searchable) {
                payload["sourceParts"] = encodeSourceParts(searchable)
            } else {
                payload["sourcesJson"] = try encodeJSON(searchable)
            }
        }
        let out = try invoke("book.search", payload: payload, host: host)
        return try decodeJSON(LegadoBatchSearchSummary.self, from: out)
    }

    @discardableResult
    static func nextSearchPage(
        sessionId: String,
        onEvent: @escaping @Sendable (LegadoBatchSearchEvent) -> Void
    ) throws -> LegadoBatchSearchSummary {
        let host = LegadoPlatformIOHost(
            presentationContext: .automatic,
            executionPolicy: .batch,
            onEvent: { topic, payloadJson in
                guard topic == "bookSearch",
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let event = try? JSONDecoder().decode(LegadoBatchSearchEvent.self, from: data) else { return }
                onEvent(event)
            }
        )
        let out = try invoke("book.search", payload: [
            "mode": "session.nextPage",
            "sessionId": sessionId
        ], host: host)
        return try decodeJSON(LegadoBatchSearchSummary.self, from: out)
    }

    static func controlSearchSession(sessionId: String, op: String) {
        LegadoCoreEngineRuntime.invokeControlActionIfBooted("book.search", payload: [
            "mode": "session.control",
            "sessionId": sessionId,
            "op": op
        ])
    }

    /// 1:1 upstream `ChangeBookSourceViewModel.kt` `Flow.mapParallel` streaming change-source search.
    @discardableResult
    static func searchChangeSources(
        name: String,
        author: String?,
        sources: [BookSource]? = nil,
        checkAuthor: Bool = true,
        loadInfo: Bool = false,
        loadToc: Bool = false,
        threadCount: Int = 8,
        timeout: TimeInterval = 20,
        onEvent: @escaping @Sendable (LegadoChangeSourceEvent) -> Void
    ) throws -> LegadoChangeSourceSummary {
        let host = LegadoPlatformIOHost(
            presentationContext: .automatic,
            executionPolicy: .batch,
            onEvent: { topic, payloadJson in
                guard topic == "changeSource",
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let event = try? JSONDecoder().decode(LegadoChangeSourceEvent.self, from: data) else { return }
                onEvent(event)
            }
        )
        var payload: [String: Any?] = [
            "mode": "changeSource",
            "name": name,
            "author": author ?? "",
            "checkAuthor": checkAuthor,
            "loadInfo": loadInfo,
            "loadToc": loadToc,
            "threadCount": max(1, min(16, threadCount)),
            "timeoutMs": Int64(max(3.0, timeout) * 1000)
        ]
        if let sources {
            let searchable = sources.filter(isSearchableSource)
            if LegadoHostEntityStore.containsAllSources(searchable) {
                payload["sourceUrls"] = searchable.map(\.bookSourceUrl)
            } else {
                payload["sourcesJson"] = try encodeJSON(searchable)
            }
        }
        let out = try invoke("book.search", payload: payload, host: host)
        return try decodeJSON(LegadoChangeSourceSummary.self, from: out)
    }

    /// 1:1 upstream `ChangeCoverViewModel.kt` `Flow.mapParallelSafe` streaming cover search.
    @discardableResult
    static func searchChangeCovers(
        name: String,
        author: String?,
        sources: [BookSource]? = nil,
        threadCount: Int = 8,
        timeout: TimeInterval = 20,
        onEvent: @escaping @Sendable (LegadoChangeCoverEvent) -> Void
    ) throws -> LegadoChangeCoverSummary {
        let host = LegadoPlatformIOHost(
            presentationContext: .automatic,
            executionPolicy: .batch,
            onEvent: { topic, payloadJson in
                guard topic == "changeCover",
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let event = try? JSONDecoder().decode(LegadoChangeCoverEvent.self, from: data) else { return }
                onEvent(event)
            }
        )
        var payload: [String: Any?] = [
            "mode": "changeCover",
            "name": name,
            "author": author ?? "",
            "threadCount": max(1, min(16, threadCount)),
            "timeoutMs": Int64(max(3.0, timeout) * 1000)
        ]
        if let sources {
            let searchable = sources.filter { src in
                isSearchableSource(src) && !(src.ruleSearch?.coverUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            }
            if LegadoHostEntityStore.containsAllSources(searchable) {
                payload["sourceUrls"] = searchable.map(\.bookSourceUrl)
            } else {
                payload["sourcesJson"] = try encodeJSON(searchable)
            }
        }
        let out = try invoke("book.search", payload: payload, host: host)
        return try decodeJSON(LegadoChangeCoverSummary.self, from: out)
    }

    static func exploreBook(
        source: BookSource,
        exploreUrl: String,
        page: Int = 1,
        maxResults: Int? = nil
    ) throws -> [Book] {
        let host = LegadoPlatformIOHost(source: source, presentationContext: .explore)
        let out = try invoke("book.explore", payload: [
            "mode": "books",
            "sourceJson": try encodeSourceJSON(source),
            "url": exploreUrl, "page": page, "maxResults": maxResults ?? 0
        ], host: host)
        let env = try decodeJSON(BooksEnvelope.self, from: out)
        if let raw = env.lastRawResponse { DebugCapture.shared.storeResponse(raw) }
        return (env.books ?? []).map { $0.toBook(source: source) }
    }

    static func evalExploreKindsOutcome(
        source: BookSource?,
        exploreUrl: String,
        forceRefresh: Bool = false
    ) -> LegadoExploreKindsOutcomeDTO {
        let eff = source ?? BookSource(bookSourceUrl: "", bookSourceName: "")
        let host = LegadoPlatformIOHost(source: eff, presentationContext: .explore)
        do {
            let out = try invoke("book.explore", payload: [
                "mode": "kinds",
                "sourceJson": source.flatMap { try? encodeSourceJSON($0) },
                "exploreUrl": exploreUrl,
                "forceRefresh": forceRefresh
            ], host: host)
            return try decodeJSON(LegadoExploreKindsOutcomeDTO.self, from: out)
        } catch {
            return LegadoExploreKindsOutcomeDTO(kinds: [], infoMap: nil, shouldSave: false, exception: error.localizedDescription)
        }
    }

    struct ExploreActionResult: Decodable, Sendable {
        let infoMap: [String: String]?
        let exception: String?
    }

    static func runExploreAction(
        source: BookSource?,
        title: String? = nil,
        value: String? = nil,
        script: String? = nil,
        url: String? = nil
    ) -> ExploreActionResult {
        let eff = source ?? BookSource(bookSourceUrl: "", bookSourceName: "")
        let host = LegadoPlatformIOHost(source: eff, presentationContext: .explore)
        do {
            let out = try invoke("book.explore", payload: [
                "mode": "action",
                "sourceJson": try? encodeSourceJSON(eff),
                "title": title,
                "value": value,
                "script": script,
                "url": url
            ], host: host)
            return try decodeJSON(ExploreActionResult.self, from: out)
        } catch {
            return ExploreActionResult(infoMap: nil, exception: error.localizedDescription)
        }
    }

    static func clearExploreKindsCache(sourceUrl: String? = nil, exploreUrl: String? = nil) {
        _ = try? invoke("book.explore", payload: [
            "mode": "clearKindsCache",
            "sourceUrl": sourceUrl,
            "exploreUrl": exploreUrl
        ])
    }

    static func getBookInfo(source: BookSource, book: Book, canReName: Bool = true) throws -> Book {
        let host = LegadoPlatformIOHost(source: source, book: book, baseUrl: book.bookUrl)
        let out = try invoke("book.info", payload: [
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.toLegadoWireJSON(source: source),
            "canReName": canReName
        ], host: host)
        let env = try decodeJSON(BookEnvelope.self, from: out)
        if let raw = env.lastRawResponse { DebugCapture.shared.storeResponse(raw) }
        let updated = env.book?.toBook(merging: book, source: source) ?? book
        syncMutatedBookToBookshelf(updated)
        return updated
    }

    static func getChapterListWithBook(
        source: BookSource,
        book: Book,
        tocUrl: String? = nil,
        runPreUpdateJs: Bool = true,
        needRefresh: Bool = false,
        isFromBookInfo: Bool = false
    ) throws -> (chapters: [Chapter], updatedBook: Book) {
        guard source.ruleToc != nil else { throw SourceParserError.noTocRule }
        var effectiveBook = book
        if needRefresh { effectiveBook.tocHtml = nil }
        let base = (tocUrl?.isEmpty == false ? tocUrl : nil)
            ?? (effectiveBook.tocUrl?.isEmpty == false ? effectiveBook.tocUrl : nil)
            ?? effectiveBook.bookUrl
        let host = LegadoPlatformIOHost(source: source, book: effectiveBook, baseUrl: base)
        let out = try invoke("book.toc", payload: [
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try effectiveBook.toLegadoWireJSON(source: source, overrideTocUrl: tocUrl),
            "runPreUpdateJs": runPreUpdateJs,
            "isFromBookInfo": isFromBookInfo
        ], host: host)
        let env = try decodeJSON(TocEnvelope.self, from: out)
        if let raw = env.lastRawResponse { DebugCapture.shared.storeResponse(raw) }
        let updatedBook = env.book?.toBook(merging: effectiveBook, source: source) ?? effectiveBook
        if env.book != nil { syncMutatedBookToBookshelf(updatedBook) }
        return ((env.chapters ?? []).map { $0.toChapter() }, updatedBook)
    }

    static func getChapterList(
        source: BookSource,
        book: Book,
        tocUrl: String? = nil,
        runPreUpdateJs: Bool = true,
        needRefresh: Bool = false
    ) throws -> [Chapter] {
        try getChapterListWithBook(source: source, book: book, tocUrl: tocUrl, runPreUpdateJs: runPreUpdateJs, needRefresh: needRefresh).chapters
    }

    /// Returns verbatim upstream chapter content (raw `<img>` tags, ZERO `\u200B` rewriting).
    static func getChapterContent(
        source: BookSource,
        book: Book,
        chapter: Chapter,
        nextChapterUrl: String? = nil,
        rawImageMode: Bool = false,
        needRefresh: Bool = false
    ) throws -> ChapterContent {
        if chapter.isVolumeHeader { return ChapterContent(content: chapter.updateTime ?? "") }
        guard source.ruleContent != nil else { throw SourceParserError.noContentRule }
        let host = LegadoPlatformIOHost(
            source: source,
            book: book,
            chapter: chapter,
            baseUrl: chapter.baseUrl ?? book.tocUrl ?? book.bookUrl,
            presentationContext: .reader,
            forceRefresh: needRefresh
        )
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            NSLog("LeaflowUIFlow LegadoWebBookClient content-invoke volume=%d url=%@ base=%@",
                  chapter.isVolumeHeader ? 1 : 0, chapter.url, chapter.baseUrl ?? book.tocUrl ?? book.bookUrl)
        }
        let out = try invoke("book.content", payload: [
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.toLegadoWireJSON(source: source),
            "chapterJson": try encodeJSON(chapter.toLegadoWire(book: book)),
            "nextChapterUrl": nextChapterUrl
        ], host: host)
        let env = try decodeJSON(ContentEnvelope.self, from: out)
        if let raw = env.lastRawResponse {
            DebugCapture.shared.storeResponse(raw)
            DebugCapture.shared.storeRawContent(raw)
        }
        let verbatimContent = env.content ?? ""
        let mutatedBook = env.book?.toBook(merging: book, source: source)
        if let mutatedBook { syncMutatedBookToBookshelf(mutatedBook) }
        let isMangaBook = (mutatedBook?.resolvedMediaKind(source: source) ?? book.resolvedMediaKind(source: source)) == .manga
        let mangaUrls = isMangaBook ? LegadoImgTagParser.extractMangaImageUrls(verbatimContent, allowBareUrlLines: true) : nil
        return ChapterContent(
            content: verbatimContent,
            nextUrl: nil,
            isPay: env.chapter?.isPay,
            comments: nil,
            readerAccessURL: env.readerAccessUrl,
            chapterTitle: env.chapterTitle,
            chapterVariable: env.chapter?.variable,
            resourceUrl: env.chapter?.resourceUrl,
            bookVariable: mutatedBook?.variable,
            imgUrl: env.chapter?.imgUrl,
            mangaUrls: mangaUrls
        )
    }

    static func getReviews(source: BookSource, book: Book?, chapter: Chapter? = nil, page: Int = 1) throws -> [LegadoReviewDTO] {
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, baseUrl: chapter?.baseUrl ?? book?.bookUrl)
        let out = try invoke("book.reviews", payload: [
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.map { try $0.toLegadoWireJSON(source: source) },
            "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
            "page": page
        ], host: host)
        return try decodeJSON([LegadoReviewDTO].self, from: out)
    }

    // MARK: - 7. Book Actions (`book.action`: payAction / callback / evalScript)

    struct PayActionOutcome: Sendable {
        let ok: Bool
        let paid: Bool
        let url: String?
        let result: String
        let updatedBook: Book?
        let updatedChapter: Chapter?
    }

    static func executePayAction(source: BookSource, book: Book, chapter: Chapter, payAction: String? = nil) throws -> PayActionOutcome {
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, baseUrl: chapter.baseUrl ?? book.tocUrl ?? book.bookUrl, presentationContext: .reader)
        let out = try invoke("book.action", payload: [
            "op": "payAction",
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.toLegadoWireJSON(source: source),
            "chapterJson": try encodeJSON(chapter.toLegadoWire(book: book)),
            "payAction": payAction
        ], host: host)
        let env = try decodeJSON(PayActionEnvelope.self, from: out)
        let updatedBook = env.book?.toBook(merging: book, source: source)
        if let updatedBook { syncMutatedBookToBookshelf(updatedBook) }
        return PayActionOutcome(
            ok: env.ok ?? false,
            paid: env.paid ?? false,
            url: env.url,
            result: env.result ?? "",
            updatedBook: updatedBook,
            updatedChapter: env.chapter?.toChapter(preservingIsRead: chapter.isRead)
        )
    }

    struct SourceCallbackOutcome: Decodable, Sendable {
        let intercepted: Bool
        let result: String?
    }

    static func executeSourceCallback(
        source: BookSource,
        event: String,
        book: Book? = nil,
        chapter: Chapter? = nil,
        result: String? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic
    ) -> SourceCallbackOutcome {
        guard source.eventListener == true, let js = source.ruleContent?.callBackJs, !js.isEmpty else {
            return SourceCallbackOutcome(intercepted: false, result: nil)
        }
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, presentationContext: presentationContext)
        do {
            let out = try invoke("book.action", payload: [
                "op": "callback",
                "sourceJson": try encodeSourceJSON(source),
                "event": event,
                "bookJson": try book.map { try $0.toLegadoWireJSON(source: source) },
                "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
                "result": result
            ], host: host)
            return try decodeJSON(SourceCallbackOutcome.self, from: out)
        } catch {
            return SourceCallbackOutcome(intercepted: false, result: nil)
        }
    }

    struct JavaScriptOutcome: @unchecked Sendable {
        let stringValue: String?
        let booleanValue: Bool?
        let isNullOrUndefined: Bool
        let exceptionMessage: String?
        let updatedBook: Book?
        let updatedChapter: Chapter?
        let updatedVariableMap: [String: String]
    }

    static func evalJavaScriptOutcome(
        _ script: String,
        source: BookSource? = nil,
        book: Book? = nil,
        chapter: Chapter? = nil,
        variableMap: [String: String] = [:],
        result: Any? = nil,
        baseUrl: String? = nil,
        redirectUrl: String? = nil,
        key: String? = nil,
        page: Int = -1,
        extraBindings: [String: Any]? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic,
        timeoutMs: Int64 = 15_000
    ) -> JavaScriptOutcome {
        let eff = source ?? BookSource(bookSourceUrl: baseUrl ?? "", bookSourceName: "")
        let host = LegadoPlatformIOHost(source: eff, book: book, chapter: chapter, baseUrl: baseUrl ?? eff.bookSourceUrl, redirectUrl: redirectUrl, presentationContext: presentationContext)
        do {
            let resultInput: String? = result.flatMap { r in
                if let s = r as? String { return s }
                if JSONSerialization.isValidJSONObject(r), let d = try? JSONSerialization.data(withJSONObject: r) {
                    return String(data: d, encoding: .utf8)
                }
                return String(describing: r)
            }
            var bindings = extraBindings ?? [:]
            for (k, v) in variableMap where bindings[k] == nil { bindings[k] = v }
            let extraJson: String? = (!bindings.isEmpty && JSONSerialization.isValidJSONObject(bindings))
                ? (try? JSONSerialization.data(withJSONObject: bindings)).flatMap { String(data: $0, encoding: .utf8) }
                : nil
            let outJson = try invoke("book.action", payload: [
                "op": "evalScript",
                "sourceJson": try encodeSourceJSON(eff),
                "bookJson": try book.map { try $0.toLegadoWireJSON(source: eff) },
                "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
                "script": script, "resultInput": resultInput, "baseUrl": baseUrl ?? eff.bookSourceUrl,
                "key": key, "page": page, "extraBindingsJson": extraJson, "timeoutMs": timeoutMs
            ], host: host)
            let dto = try decodeJSON(GenericScriptEnvelope.self, from: outJson)
            let updatedBook: Book? = book.map { b in
                guard let bj = dto.bookJson, let wire = try? decodeJSON(LegadoBookWire.self, from: bj) else { return b }
                return wire.toBook(merging: b, source: eff)
            }
            let updatedChapter: Chapter? = chapter.map { c in
                guard let cj = dto.chapterJson, let wire = try? decodeJSON(LegadoChapterWire.self, from: cj) else { return c }
                return wire.toChapter(preservingIsRead: c.isRead)
            }
            let isNull = dto.isNullOrUndefined ?? false
            let boolVal: Bool? = isNull ? nil : (dto.isBool == true ? dto.boolValue : (dto.stringValue?.lowercased() == "true" ? true : (dto.stringValue?.lowercased() == "false" ? false : nil)))
            return JavaScriptOutcome(
                stringValue: (dto.jsonString?.isEmpty == false) ? dto.jsonString : dto.stringValue,
                booleanValue: boolVal, isNullOrUndefined: isNull, exceptionMessage: nil,
                updatedBook: updatedBook, updatedChapter: updatedChapter,
                updatedVariableMap: dto.javaVars ?? variableMap
            )
        } catch {
            return JavaScriptOutcome(stringValue: nil, booleanValue: nil, isNullOrUndefined: true, exceptionMessage: error.localizedDescription, updatedBook: book, updatedChapter: chapter, updatedVariableMap: variableMap)
        }
    }

    // MARK: - 8. Unified Content Processing (`content.process`)

    static func processChapterContent(
        book: Book,
        chapter: Chapter?,
        rawContent: String,
        rulesJson: String,
        includeTitle: Bool = false,
        useReplace: Bool = true,
        reSegment: Bool = false,
        chineseConverterType: Int = 0,
        adaptSpecialStyle: Bool = false,
        removeSameTitle: Bool = false
    ) -> String {
        struct ProcessOut: Decodable { let content: String? }
        let dummySource = BookSource(bookSourceUrl: book.bookSourceUrl ?? "", bookSourceName: book.bookSourceUrl ?? "")
        let ch = chapter ?? Chapter(name: "", url: book.bookUrl, index: 0)
        guard let bookJson = try? book.toLegadoWireJSON(source: dummySource),
              let chapterJson = try? encodeJSON(ch.toLegadoWire(book: book)),
              let out = try? processChapterContent(
                bookJson: bookJson, chapterJson: chapterJson, rawContent: rawContent, rulesJson: rulesJson,
                includeTitle: includeTitle, useReplace: useReplace, reSegment: reSegment,
                chineseConverterType: chineseConverterType, adaptSpecialStyle: adaptSpecialStyle,
                removeSameTitle: removeSameTitle
              ),
              let parsed = try? decodeJSON(ProcessOut.self, from: out),
              let processed = parsed.content else { return rawContent }
        return processed
    }

    static func processChapterContent(
        bookJson: String,
        chapterJson: String,
        rawContent: String,
        rulesJson: String,
        includeTitle: Bool = true,
        useReplace: Bool = true,
        reSegment: Bool = false,
        chineseConverterType: Int = 0,
        adaptSpecialStyle: Bool = false,
        removeSameTitle: Bool = true
    ) throws -> String {
        try invoke("content.process", payload: [
            "op": "process",
            "bookJson": bookJson, "chapterJson": chapterJson, "rawContent": rawContent, "rulesJson": rulesJson,
            "includeTitle": includeTitle, "useReplace": useReplace, "reSegment": reSegment,
            "chineseConverterType": chineseConverterType, "adaptSpecialStyle": adaptSpecialStyle,
            "removeSameTitle": removeSameTitle
        ])
    }

    static func processDisplayTitle(title: String, bookName: String?, origin: String?, rulesJson: String) -> String {
        struct TitleOut: Decodable { let displayTitle: String? }
        let dummyBook = Book(bookUrl: origin ?? "", bookname: bookName ?? "", bookSourceUrl: origin)
        let dummySource = BookSource(bookSourceUrl: origin ?? "", bookSourceName: origin ?? "")
        let ch = Chapter(name: title, url: "", index: 0)
        guard let bookJson = try? dummyBook.toLegadoWireJSON(source: dummySource),
              let chapterJson = try? encodeJSON(ch.toLegadoWire(book: dummyBook)),
              let out = try? processChapterContent(
                bookJson: bookJson, chapterJson: chapterJson, rawContent: "", rulesJson: rulesJson,
                includeTitle: false, useReplace: true, removeSameTitle: false
              ),
              let parsed = try? decodeJSON(TitleOut.self, from: out),
              let dt = parsed.displayTitle, !dt.isEmpty else { return title }
        return dt
    }

    static func testReplaceRule(text: String, pattern: String, replacement: String, isRegex: Bool, timeoutMs: Int64) -> String {
        guard let out = try? invoke("content.process", payload: [
            "op": "testRule", "text": text, "pattern": pattern,
            "replacement": replacement, "isRegex": isRegex, "timeoutMs": timeoutMs
        ]),
              let parsed = try? decodeJSON(TextEnvelope.self, from: out) else { return text }
        return parsed.text ?? text
    }

    static func validateJavaRegex(_ pattern: String) -> String? {
        guard let out = try? invoke("content.process", payload: ["op": "validateRegex", "pattern": pattern]),
              let parsed = try? decodeJSON(ErrorEnvelope.self, from: out) else { return nil }
        return parsed.error
    }

    // MARK: - 9. Source Login (`source.login`)

    enum SourceLoginTarget: Sendable {
        case bookSource(BookSource, book: Book? = nil, chapter: Chapter? = nil)
        case httpTts(HttpTts)

        var sourceType: String {
            switch self {
            case .bookSource: return "bookSource"
            case .httpTts: return "httpTts"
            }
        }
        var displayName: String {
            switch self {
            case .bookSource(let s, _, _): return s.bookSourceName
            case .httpTts(let t): return t.name
            }
        }
        var sourceKey: String { bookSourceForPlatformHost.bookSourceUrl }
        var loginUrl: String? {
            switch self {
            case .bookSource(let s, _, _): return s.loginUrl
            case .httpTts(let t): return t.loginUrl
            }
        }
        var bookSourceForPlatformHost: BookSource {
            switch self {
            case .bookSource(let s, _, _): return s
            case .httpTts(let t): return LegadoWebBookClient.temporaryBookSource(for: t)
            }
        }
    }

    struct JvmLoginInitResult: Decodable, Sendable {
        let mode: String
        let rows: [LoginUiItem]
        let formValues: [String: String]?
        let webViewUrl: String?
        let webViewHeaders: [String: String]?
    }

    struct JvmLoginActionResult: Decodable, Sendable {
        let ok: Bool?
        let exception: String?
        let openExternalUrl: String?
        let rows: [LoginUiItem]?
        let formValues: [String: String]?
    }

    struct JvmLoginSubmitResult: Decodable, Sendable {
        let ok: Bool?
        let shouldDismiss: Bool?
        let exception: String?
    }

    struct JvmLoginAuthInfoResult: Decodable, Sendable {
        let rawLoginHeader: String?
        let headers: [String: String]?
    }

    private static func buildLoginBasePayload(for target: SourceLoginTarget) throws -> ([String: Any?], LegadoPlatformIOHost) {
        switch target {
        case .bookSource(let source, let book, let chapter):
            let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, presentationContext: .login)
            return ([
                "sourceType": "bookSource",
                "sourceJson": try encodeSourceJSON(source),
                "bookJson": book.flatMap { try? $0.toLegadoWireJSON(source: source) },
                "chapterJson": (book != nil && chapter != nil) ? (try? encodeJSON(chapter!.toLegadoWire(book: book!))) : nil
            ], host)
        case .httpTts(let tts):
            let host = LegadoPlatformIOHost(source: temporaryBookSource(for: tts), presentationContext: .login)
            host.httpTtsId = tts.numericId
            return (["sourceType": "httpTts", "sourceJson": try encodeJSON(tts)], host)
        }
    }

    static func loginInit(target: SourceLoginTarget) throws -> JvmLoginInitResult {
        var (payload, host) = try buildLoginBasePayload(for: target)
        payload["mode"] = "init"
        return try decodeJSON(JvmLoginInitResult.self, from: try invoke("source.login", payload: payload, host: host))
    }

    static func loginAction(
        target: SourceLoginTarget, rowName: String, action: String? = nil,
        isLongClick: Bool = false, formData: [String: String]
    ) throws -> JvmLoginActionResult {
        var (payload, host) = try buildLoginBasePayload(for: target)
        payload["mode"] = "action"; payload["rowName"] = rowName
        payload["action"] = action; payload["isLongClick"] = isLongClick
        payload["formDataJson"] = try encodeJSON(formData)
        return try decodeJSON(JvmLoginActionResult.self, from: try invoke("source.login", payload: payload, host: host))
    }

    static func loginSubmit(target: SourceLoginTarget, formData: [String: String]) throws -> JvmLoginSubmitResult {
        var (payload, host) = try buildLoginBasePayload(for: target)
        payload["mode"] = "submit"; payload["formDataJson"] = try encodeJSON(formData)
        return try decodeJSON(JvmLoginSubmitResult.self, from: try invoke("source.login", payload: payload, host: host))
    }

    static func loginDismiss(target: SourceLoginTarget, formData: [String: String], hasChange: Bool) {
        guard var (payload, host) = try? buildLoginBasePayload(for: target) else { return }
        payload["mode"] = "dismiss"; payload["hasChange"] = hasChange; payload["formDataJson"] = try? encodeJSON(formData)
        _ = try? invoke("source.login", payload: payload, host: host)
    }

    static func loginAuthInfo(
        target: SourceLoginTarget, extraHeaders: [String: String] = [:],
        extraHosts: [String] = [], observedCookie: String = ""
    ) -> JvmLoginAuthInfoResult? {
        guard var (payload, host) = try? buildLoginBasePayload(for: target) else { return nil }
        payload["mode"] = "authInfo"
        payload["extraHeadersJson"] = extraHeaders.isEmpty ? nil : (try? encodeJSON(extraHeaders))
        payload["extraHostsJson"] = extraHosts.isEmpty ? nil : (try? encodeJSON(extraHosts))
        payload["observedCookie"] = observedCookie
        guard let out = try? invoke("source.login", payload: payload, host: host) else { return nil }
        return try? decodeJSON(JvmLoginAuthInfoResult.self, from: out)
    }

    static func loginClearAuth(target: SourceLoginTarget, clearLoginInfo: Bool = false, extraHosts: [String] = []) {
        guard var (payload, host) = try? buildLoginBasePayload(for: target) else { return }
        payload["mode"] = "clearAuth"; payload["clearLoginInfo"] = clearLoginInfo
        payload["extraHostsJson"] = extraHosts.isEmpty ? nil : (try? encodeJSON(extraHosts))
        _ = try? invoke("source.login", payload: payload, host: host)
    }

    // MARK: - 10. Source Fetch & URL Resolution (`source.fetch`)

    static func resolveAudioRequest(source: BookSource?, book: Book? = nil, chapter: Chapter? = nil, rawContent: String) throws -> LegadoResolvedRequest? {
        let eff = source ?? BookSource(bookSourceUrl: "", bookSourceName: "")
        let host = LegadoPlatformIOHost(source: eff, book: book, chapter: chapter, baseUrl: chapter?.url ?? eff.bookSourceUrl)
        let out = try invoke("source.fetch", payload: [
            "op": "resolveUrl",
            "sourceJson": try encodeSourceJSON(eff),
            "bookJson": try book.map { try $0.toLegadoWireJSON(source: eff) },
            "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
            "isAudio": true, "rawContent": rawContent
        ], host: host)
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}" else { return nil }
        return try decodeJSON(LegadoResolvedRequest.self, from: trimmed)
    }

    static func resolveUrl(
        source: BookSource?, book: Book? = nil, chapter: Chapter? = nil,
        ruleUrl: String, baseUrl: String? = nil, key: String? = nil, page: Int? = nil,
        speakText: String? = nil, speakSpeed: Int? = nil, infoValues: [String: String]? = nil,
        presentationContext: JSBrowserPresentationContext = .automatic
    ) throws -> LegadoResolvedRequest {
        let eff = source ?? BookSource(bookSourceUrl: baseUrl ?? "", bookSourceName: "")
        let host = LegadoPlatformIOHost(source: eff, book: book, chapter: chapter, baseUrl: baseUrl ?? eff.bookSourceUrl, presentationContext: presentationContext)
        let out = try invoke("source.fetch", payload: [
            "op": "resolveUrl",
            "sourceJson": try encodeSourceJSON(eff),
            "bookJson": try book.map { try $0.toLegadoWireJSON(source: eff) },
            "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
            "ruleUrl": ruleUrl, "baseUrl": baseUrl ?? eff.bookSourceUrl,
            "key": key, "page": page ?? -1, "speakText": speakText, "speakSpeed": speakSpeed ?? -1,
            "infoMapJson": (infoValues?.isEmpty == false) ? try encodeJSON(infoValues!) : nil
        ], host: host)
        return try decodeJSON(LegadoResolvedRequest.self, from: out)
    }

    static func executeUrl(
        source: BookSource, book: Book? = nil, chapter: Chapter? = nil,
        ruleUrl: String, baseUrl: String? = nil, key: String? = nil, page: Int? = nil,
        infoValues: [String: String]? = nil, runLoginCheck: Bool = true,
        decodeImage: Bool = false, isCover: Bool = false,
        presentationContext: JSBrowserPresentationContext = .automatic
    ) throws -> LegadoExecutedUrlResponse {
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, baseUrl: baseUrl ?? source.bookSourceUrl, presentationContext: presentationContext)
        let out = try invoke("source.fetch", payload: [
            "op": "fetch",
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.map { try $0.toLegadoWireJSON(source: source) },
            "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
            "ruleUrl": ruleUrl, "baseUrl": baseUrl ?? source.bookSourceUrl,
            "key": key, "page": page ?? -1,
            "infoMapJson": (infoValues?.isEmpty == false) ? try encodeJSON(infoValues!) : nil,
            "runLoginCheck": runLoginCheck, "decodeImage": decodeImage, "isCover": isCover
        ], host: host)
        return try decodeJSON(LegadoExecutedUrlResponse.self, from: out)
    }

    static func fetchResourceBinary(
        source: BookSource, book: Book? = nil, chapter: Chapter? = nil,
        ruleUrl: String, baseUrl: String? = nil,
        decodeImage: Bool = false, isCover: Bool = false, rejectTextContentType: Bool = false
    ) throws -> Data {
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, baseUrl: baseUrl ?? source.bookSourceUrl)
        return try invokeBinary("source.fetch", payload: [
            "op": "fetch",
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.map { try $0.toLegadoWireJSON(source: source) },
            "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
            "ruleUrl": ruleUrl, "baseUrl": baseUrl ?? source.bookSourceUrl,
            "decodeImage": decodeImage, "isCover": isCover, "rejectTextContentType": rejectTextContentType
        ], inputData: nil, host: host)
    }

    static func fetchDecodedImageBytes(
        source: BookSource, book: Book? = nil, chapter: Chapter? = nil,
        ruleUrl: String, baseUrl: String? = nil, isCover: Bool = false
    ) throws -> Data {
        try fetchResourceBinary(source: source, book: book, chapter: chapter, ruleUrl: ruleUrl, baseUrl: baseUrl, decodeImage: true, isCover: isCover)
    }

    static func decodeImageBinary(
        source: BookSource, book: Book? = nil, chapter: Chapter? = nil,
        imageUrl: String, inputData: Data, isCover: Bool = false
    ) throws -> Data {
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, baseUrl: source.bookSourceUrl)
        return try invokeBinary("source.fetch", payload: [
            "op": "decodeImage",
            "sourceJson": try encodeSourceJSON(source),
            "bookJson": try book.map { try $0.toLegadoWireJSON(source: source) },
            "chapterJson": try (book != nil && chapter != nil) ? encodeJSON(chapter!.toLegadoWire(book: book!)) : nil,
            "imageUrl": imageUrl, "isCover": isCover
        ], inputData: inputData, host: host)
    }

    // MARK: - 11. Binary HttpTTS Synthesis (`tts.synthesize`)

    static func synthesizeTtsBinary(tts: HttpTts, speakText: String, speakSpeed: Int) throws -> Data {
        let host = LegadoPlatformIOHost(source: temporaryBookSource(for: tts))
        host.httpTtsId = tts.numericId
        return try invokeBinary("tts.synthesize", payload: [
            "httpTtsJson": try encodeJSON(tts),
            "speakText": speakText, "speakSpeed": speakSpeed
        ], host: host)
    }

    // MARK: - 12. WebJs Session (`webjs.session`)

    struct WebJsSessionInfo: Decodable, Sendable {
        let sessionId: String
        let jsInjection: String
        let nameJava: String
        let nameSource: String
        let nameCache: String
        let resultFn: String
    }

    static func openWebJsSession(
        source: BookSource, book: Book? = nil, chapter: Chapter? = nil,
        baseUrl: String? = nil, content: String? = nil
    ) -> WebJsSessionInfo? {
        guard let sourceJson = try? encodeSourceJSON(source),
              let out = try? invoke("webjs.session", payload: [
                "op": "open", "sourceType": "bookSource", "sourceJson": sourceJson,
                "bookJson": book.flatMap { try? $0.toLegadoWireJSON(source: source) },
                "chapterJson": (book != nil && chapter != nil) ? (try? encodeJSON(chapter!.toLegadoWire(book: book!))) : nil,
                "baseUrl": baseUrl ?? source.bookSourceUrl, "content": content
              ]) else { return nil }
        return try? decodeJSON(WebJsSessionInfo.self, from: out)
    }

    static func closeWebJsSession(sessionId: String, syncBook: Book?) {
        guard let out = try? invoke("webjs.session", payload: ["op": "close", "sessionId": sessionId]),
              let env = try? decodeJSON(CloseSessionEnvelope.self, from: out),
              let wire = env.book,
              let syncBook else { return }
        let dummySource = BookSource(bookSourceUrl: syncBook.bookSourceUrl ?? "", bookSourceName: "")
        syncMutatedBookToBookshelf(wire.toBook(merging: syncBook, source: dummySource))
    }

    static func invokeWebJsBridgePayload(
        rawPayload: String, sessionId: String?, content: String? = nil,
        source: BookSource, book: Book? = nil, chapter: Chapter? = nil, baseUrl: String? = nil
    ) -> String {
        if let data = rawPayload.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let funName = obj["funName"] as? String {
            return invokeWebJsBridgeJsonArgs(
                sessionId: sessionId, funName: funName, jsonArgs: (obj["args"] as? [Any]) ?? [],
                script: obj["script"] as? String, content: content,
                source: source, book: book, chapter: chapter, baseUrl: baseUrl
            )
        }
        return invokeWebJsBridgeJsonArgs(
            sessionId: sessionId, funName: "__eval", jsonArgs: [], script: rawPayload,
            content: content, source: source, book: book, chapter: chapter, baseUrl: baseUrl
        )
    }

    private static func invokeWebJsBridgeJsonArgs(
        sessionId: String?, funName: String, jsonArgs: [Any] = [], script: String? = nil,
        content: String? = nil, source: BookSource, book: Book? = nil, chapter: Chapter? = nil, baseUrl: String? = nil
    ) -> String {
        let host = LegadoPlatformIOHost(source: source, book: book, chapter: chapter, baseUrl: baseUrl ?? source.bookSourceUrl)
        var payload: [String: Any?] = ["op": "invoke", "sessionId": sessionId, "funName": funName, "script": script]
        if sessionId == nil {
            guard let sourceJson = try? encodeSourceJSON(source) else { return #"{"ok":false,"type":"string","value":""}"# }
            payload["sourceType"] = "bookSource"; payload["sourceJson"] = sourceJson
            payload["bookJson"] = book.flatMap { try? $0.toLegadoWireJSON(source: source) }
            payload["chapterJson"] = (book != nil && chapter != nil) ? (try? encodeJSON(chapter!.toLegadoWire(book: book!))) : nil
            payload["baseUrl"] = baseUrl ?? source.bookSourceUrl; payload["content"] = content
        }
        if !jsonArgs.isEmpty { payload["args"] = jsonArgs }
        return (try? invoke("webjs.session", payload: payload, host: host)) ?? #"{"ok":false,"type":"string","value":""}"#
    }

    // MARK: - 13. Source Debug & Verification (`source.debug`: mode = "debug" | "check")

    @discardableResult
    static func debugSource(
        source: BookSource,
        key: String,
        onEvent: @escaping @Sendable (LegadoSourceDebugEvent) -> Void
    ) throws -> LegadoSourceDebugSummary {
        let host = LegadoPlatformIOHost(
            source: source,
            presentationContext: .automatic,
            onEvent: { topic, payloadJson in
                guard topic == "sourceDebug",
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let event = try? JSONDecoder().decode(LegadoSourceDebugEvent.self, from: data) else { return }
                onEvent(event)
            }
        )
        let out = try invoke("source.debug", payload: [
            "mode": "debug",
            "sourceJson": try encodeSourceJSON(source),
            "key": key
        ], host: host)
        return try decodeJSON(LegadoSourceDebugSummary.self, from: out)
    }

    static func checkSource(
        source: BookSource,
        config: LegadoSourceCheckConfig,
        onProgress: (@Sendable (LegadoSourceCheckProgress) -> Void)? = nil
    ) throws -> LegadoSourceCheckResult {
        let host = LegadoPlatformIOHost(
            source: source,
            presentationContext: .automatic,
            onEvent: { topic, payloadJson in
                guard topic == "sourceCheck",
                      let onProgress,
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let progress = try? JSONDecoder().decode(LegadoSourceCheckProgress.self, from: data) else { return }
                onProgress(progress)
            }
        )
        let out = try invoke("source.debug", payload: [
            "mode": "check",
            "sourceJson": try encodeSourceJSON(source),
            "keyword": config.keyword,
            "timeoutMs": Int64(max(1, config.timeoutSeconds)) * 1000,
            "wSourceComment": config.wSourceComment,
            "checkDomain": config.checkDomain,
            "checkSearch": config.checkSearch,
            "checkDiscovery": config.checkDiscovery,
            "checkInfo": config.checkInfo,
            "checkCategory": config.checkCategory,
            "checkContent": config.checkContent
        ], host: host)
        return try decodeJSON(LegadoSourceCheckResult.self, from: out)
    }

    /// 1:1 upstream `CheckSourceService.kt` `Flow.onEachParallel` batch source verification.
    @discardableResult
    static func checkSourcesBatch(
        sessionId: String,
        sources: [BookSource],
        config: LegadoSourceCheckConfig,
        threadCount: Int,
        onEvent: @escaping @Sendable (LegadoSourceCheckBatchEvent) -> Void
    ) throws -> LegadoSourceCheckBatchSummary {
        let host = LegadoPlatformIOHost(
            presentationContext: .automatic,
            executionPolicy: .batch,
            onEvent: { topic, payloadJson in
                guard topic == "sourceCheck",
                      let payloadJson,
                      let data = payloadJson.data(using: .utf8),
                      let event = try? JSONDecoder().decode(LegadoSourceCheckBatchEvent.self, from: data) else { return }
                onEvent(event)
            }
        )
        var payload: [String: Any?] = [
            "mode": "checkBatch",
            "sessionId": sessionId,
            "threadCount": max(1, min(16, threadCount)),
            "keyword": config.keyword,
            "timeoutMs": Int64(max(1, config.timeoutSeconds)) * 1000,
            "wSourceComment": config.wSourceComment,
            "checkDomain": config.checkDomain,
            "checkSearch": config.checkSearch,
            "checkDiscovery": config.checkDiscovery,
            "checkInfo": config.checkInfo,
            "checkCategory": config.checkCategory,
            "checkContent": config.checkContent
        ]
        if LegadoHostEntityStore.containsAllSources(sources) {
            payload["sourceUrls"] = sources.map(\.bookSourceUrl)
        } else {
            payload["sourcesJson"] = try encodeJSON(sources)
        }
        let out = try invoke("source.debug", payload: payload, host: host)
        return try decodeJSON(LegadoSourceCheckBatchSummary.self, from: out)
    }

    static func controlCheckBatch(sessionId: String, op: String) {
        LegadoCoreEngineRuntime.invokeControlActionIfBooted("source.debug", payload: [
            "mode": "checkControl",
            "sessionId": sessionId,
            "op": op
        ])
    }

    // MARK: - Runtime Controls

    static func setDebugRecordingEnabled(_ enabled: Bool) {
        LegadoCoreEngineRuntime.pushControlIfBooted(["debugRecording": enabled])
    }

    static func resetNetworkProxy() {
        LegadoCoreEngineRuntime.pushControlIfBooted(["resetProxy": true])
    }

    static func temporaryBookSource(for tts: HttpTts) -> BookSource {
        var s = BookSource(bookSourceUrl: "httpTts:\(tts.numericId)", bookSourceName: tts.name)
        s.header = tts.header; s.loginUrl = tts.loginUrl; s.loginUi = tts.loginUi
        s.loginCheckJs = tts.loginCheckJs; s.jsLib = tts.jsLib
        s.concurrentRate = tts.concurrentRate; s.enabledCookieJar = tts.enabledCookieJar
        return s
    }
}
