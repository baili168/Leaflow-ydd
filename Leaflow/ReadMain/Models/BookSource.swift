import Foundation

nonisolated private enum RawJSONValue: Codable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case object([String: RawJSONValue])
    case array([RawJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode([String: RawJSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([RawJSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.typeMismatch(
                RawJSONValue.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unsupported JSON value")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case .string(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return String(value)
        case .double(let value):
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .object, .array:
            guard let data = try? JSONEncoder().encode(self) else { return nil }
            return String(data: data, encoding: .utf8)
        case .null:
            return nil
        }
    }
}

nonisolated private struct LenientJSONString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        value = try RawJSONValue(from: decoder).stringValue
    }
}

nonisolated private struct JSONStringBacked<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawString = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // 1:1 Legado BookSource.java:48 — blank string rule field (e.g. "ruleExplore": "") decodes as nil
        if rawString.isEmpty {
            value = nil
            return
        }
        guard let data = rawString.data(using: .utf8) else {
            value = nil
            return
        }
        if let decoded = try? JSONDecoder().decode(Value.self, from: data) {
            value = decoded
        } else if #available(iOS 15.0, *),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]),
                  let strictData = try? JSONSerialization.data(withJSONObject: obj),
                  let decoded = try? JSONDecoder().decode(Value.self, from: strictData) {
            value = decoded
        } else {
            value = nil
        }
    }
}

nonisolated private struct DynamicBookSourceKey: CodingKey {
    let stringValue: String
    let intValue: Int?
    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

nonisolated private extension KeyedDecodingContainer {
    func decodeLenientStringIfPresent(forKey key: Key) throws -> String? {
        guard contains(key) else { return nil }
        return try decodeIfPresent(LenientJSONString.self, forKey: key)?.value
    }

    func decodeLenientIntIfPresent(forKey key: Key) -> Int? {
        guard contains(key) else { return nil }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key), v.isFinite,
           let integer = Int(exactly: v.rounded(.towardZero)) {
            return integer
        }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func decodeLenientInt64IfPresent(forKey key: Key) -> Int64? {
        guard contains(key) else { return nil }
        if let v = try? decodeIfPresent(Int64.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key), v.isFinite,
           let integer = Int64(exactly: v.rounded(.towardZero)) {
            return integer
        }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func decodeLenientBoolIfPresent(forKey key: Key) -> Bool? {
        guard contains(key) else { return nil }
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    func decodeObjectOrJSONStringIfPresent<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> Value? {
        guard contains(key) else { return nil }
        if (try? decodeNil(forKey: key)) == true { return nil }
        do {
            return try decodeIfPresent(Value.self, forKey: key)
        } catch {
            if let arrayValue = try? decodeIfPresent([RawJSONValue].self, forKey: key),
               arrayValue.isEmpty {
                return nil
            }
            if let backed = try? decodeIfPresent(JSONStringBacked<Value>.self, forKey: key) {
                return backed.value
            }
            Logger.warning("[BookSource] 规则字段 '\(key.stringValue)' 解码失败: \(error.localizedDescription)", module: .sourceParser)
            return nil
        }
    }
}

// MARK: - 配置模型
nonisolated struct BookSource: Codable, Identifiable, Sendable {
    var id: String { bookSourceUrl }
    
    var bookSourceUrl: String
    var bookSourceName: String
    var bookSourceGroup: String?
    var bookSourceType: Int?
    var enabled: Bool?
    var enabledExplore: Bool?
    var enabledCookieJar: Bool?
    var loginUrl: String?
    var loginUi: String?
    var loginCheckJs: String?      // 登录检查 JS
    var checkKeyWord: String?
    var lastUpdateTime: String?    // 改为 String 以兼容不同格式
    var respondTime: Int64?
    var customOrder: Int?
    var weight: Int?
    var bookSourceComment: String?
    var variableComment: String?   // 变量说明
    var providerType: Int?         // 新增字段
    var customButton: Bool?        // 自定义按钮
    var eventListener: Bool?       // 事件监听
    
    // JS 库（共享 JavaScript 库，如 crypto-js）
    var jsLib: String?
    
    // 并发限制（如 "1/1000" 表示每 1000ms 最多 1 个请求）
    var concurrentRate: String?
    
    // 封面解码 JS
    var coverDecodeJs: String?
    
    // URL 规则
    var searchUrl: String?
    var exploreUrl: String?
    var bookUrlPattern: String?
    
    // 请求头
    var header: String?
    
    // 发现页筛选规则
    var exploreScreen: String?
    
    // 规则相关（完整版）
    var ruleSearch: SearchRule?
    var ruleBookInfo: BookInfoRule?
    var ruleToc: TocRule?
    var ruleContent: ContentRule?
    var ruleExplore: ExploreRule?
    var ruleReview: ReviewRule?

    /// 无损透传上游/第三方 Legado 扩展字段（导出与送入 JVM 时自动还原）
    var extraFieldsJson: String?

    private static let knownCodingKeyNames: Set<String> = [
        "bookSourceUrl", "bookSourceName", "bookSourceGroup", "bookSourceType",
        "enabled", "enabledExplore", "enabledCookieJar",
        "loginUrl", "loginUi", "loginCheckJs", "checkKeyWord",
        "lastUpdateTime", "respondTime", "customOrder", "weight", "bookSourceComment", "variableComment", "providerType",
        "customButton", "eventListener",
        "jsLib", "concurrentRate", "coverDecodeJs",
        "searchUrl", "exploreUrl", "bookUrlPattern", "header", "exploreScreen",
        "ruleSearch", "ruleBookInfo", "ruleToc", "ruleContent", "ruleExplore", "ruleReview",
        "extraFieldsJson"
    ]
    
    /// 创建空白配置（用于新建）
    nonisolated init(bookSourceUrl: String = "", bookSourceName: String = "") {
        self.bookSourceUrl = bookSourceUrl
        self.bookSourceName = bookSourceName
    }
    
    enum CodingKeys: String, CodingKey {
        case bookSourceUrl, bookSourceName, bookSourceGroup, bookSourceType
        case enabled, enabledExplore, enabledCookieJar
        case loginUrl, loginUi, loginCheckJs, checkKeyWord
        case lastUpdateTime, respondTime, customOrder, weight, bookSourceComment, variableComment, providerType
        case customButton, eventListener
        case jsLib, concurrentRate, coverDecodeJs
        case searchUrl, exploreUrl, bookUrlPattern, header, exploreScreen
        case ruleSearch, ruleBookInfo, ruleToc, ruleContent, ruleExplore, ruleReview
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        guard let urlStr = try container.decodeLenientStringIfPresent(forKey: .bookSourceUrl),
              !urlStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.keyNotFound(CodingKeys.bookSourceUrl, .init(codingPath: decoder.codingPath, debugDescription: "Missing bookSourceUrl"))
        }
        bookSourceUrl = urlStr
        bookSourceName = (try container.decodeLenientStringIfPresent(forKey: .bookSourceName)) ?? urlStr
        bookSourceGroup = try container.decodeLenientStringIfPresent(forKey: .bookSourceGroup)
        bookSourceType = container.decodeLenientIntIfPresent(forKey: .bookSourceType) ?? 0
        enabled = container.decodeLenientBoolIfPresent(forKey: .enabled) ?? true
        enabledExplore = container.decodeLenientBoolIfPresent(forKey: .enabledExplore) ?? true
        enabledCookieJar = container.decodeLenientBoolIfPresent(forKey: .enabledCookieJar) ?? true
        loginUrl = try container.decodeLenientStringIfPresent(forKey: .loginUrl)
        loginUi = try container.decodeLenientStringIfPresent(forKey: .loginUi)
        loginCheckJs = try container.decodeLenientStringIfPresent(forKey: .loginCheckJs)
        checkKeyWord = try container.decodeLenientStringIfPresent(forKey: .checkKeyWord)
        
        // lastUpdateTime 可能是 Int64 或 String
        if let intValue = try? container.decode(Int64.self, forKey: .lastUpdateTime) {
            lastUpdateTime = String(intValue)
        } else {
            lastUpdateTime = try container.decodeLenientStringIfPresent(forKey: .lastUpdateTime)
        }
        
        respondTime = container.decodeLenientInt64IfPresent(forKey: .respondTime)
        customOrder = container.decodeLenientIntIfPresent(forKey: .customOrder)
        weight = container.decodeLenientIntIfPresent(forKey: .weight)
        bookSourceComment = try container.decodeLenientStringIfPresent(forKey: .bookSourceComment)
        variableComment = try container.decodeLenientStringIfPresent(forKey: .variableComment)
        providerType = container.decodeLenientIntIfPresent(forKey: .providerType)
        customButton = container.decodeLenientBoolIfPresent(forKey: .customButton)
        eventListener = container.decodeLenientBoolIfPresent(forKey: .eventListener)
        
        // 新增字段
        jsLib = try container.decodeLenientStringIfPresent(forKey: .jsLib)
        concurrentRate = try container.decodeLenientStringIfPresent(forKey: .concurrentRate)
        coverDecodeJs = try container.decodeLenientStringIfPresent(forKey: .coverDecodeJs)
        
        searchUrl = try container.decodeLenientStringIfPresent(forKey: .searchUrl)
        exploreUrl = try container.decodeLenientStringIfPresent(forKey: .exploreUrl)
        bookUrlPattern = try container.decodeLenientStringIfPresent(forKey: .bookUrlPattern)
        header = try container.decodeLenientStringIfPresent(forKey: .header)
        
        exploreScreen = try container.decodeLenientStringIfPresent(forKey: .exploreScreen)
        
        ruleSearch = try container.decodeObjectOrJSONStringIfPresent(SearchRule.self, forKey: .ruleSearch)
        ruleBookInfo = try container.decodeObjectOrJSONStringIfPresent(BookInfoRule.self, forKey: .ruleBookInfo)
        ruleToc = try container.decodeObjectOrJSONStringIfPresent(TocRule.self, forKey: .ruleToc)
        ruleContent = try container.decodeObjectOrJSONStringIfPresent(ContentRule.self, forKey: .ruleContent)
        ruleExplore = try container.decodeObjectOrJSONStringIfPresent(ExploreRule.self, forKey: .ruleExplore)
        ruleReview = try container.decodeObjectOrJSONStringIfPresent(ReviewRule.self, forKey: .ruleReview)

        if let dynamic = try? decoder.container(keyedBy: DynamicBookSourceKey.self) {
            var extras: [String: RawJSONValue] = [:]
            for k in dynamic.allKeys where !Self.knownCodingKeyNames.contains(k.stringValue) {
                if let rawVal = try? dynamic.decode(RawJSONValue.self, forKey: k), case .null = rawVal {
                    continue
                } else if let rawVal = try? dynamic.decode(RawJSONValue.self, forKey: k) {
                    extras[k.stringValue] = rawVal
                }
            }
            if !extras.isEmpty,
               let data = try? JSONEncoder().encode(extras),
               let json = String(data: data, encoding: .utf8) {
                extraFieldsJson = json
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bookSourceUrl, forKey: .bookSourceUrl)
        try container.encode(bookSourceName, forKey: .bookSourceName)
        try container.encodeIfPresent(bookSourceGroup, forKey: .bookSourceGroup)
        try container.encodeIfPresent(bookSourceType, forKey: .bookSourceType)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try container.encodeIfPresent(enabledExplore, forKey: .enabledExplore)
        try container.encodeIfPresent(enabledCookieJar, forKey: .enabledCookieJar)
        try container.encodeIfPresent(loginUrl, forKey: .loginUrl)
        try container.encodeIfPresent(loginUi, forKey: .loginUi)
        try container.encodeIfPresent(loginCheckJs, forKey: .loginCheckJs)
        try container.encodeIfPresent(checkKeyWord, forKey: .checkKeyWord)
        if let lut = lastUpdateTime, let num = Int64(lut.trimmingCharacters(in: .whitespacesAndNewlines)) {
            try container.encode(num, forKey: .lastUpdateTime)
        } else {
            try container.encodeIfPresent(lastUpdateTime, forKey: .lastUpdateTime)
        }
        try container.encodeIfPresent(respondTime, forKey: .respondTime)
        try container.encodeIfPresent(customOrder, forKey: .customOrder)
        try container.encodeIfPresent(weight, forKey: .weight)
        try container.encodeIfPresent(bookSourceComment, forKey: .bookSourceComment)
        try container.encodeIfPresent(variableComment, forKey: .variableComment)
        try container.encodeIfPresent(providerType, forKey: .providerType)
        try container.encodeIfPresent(customButton, forKey: .customButton)
        try container.encodeIfPresent(eventListener, forKey: .eventListener)
        try container.encodeIfPresent(jsLib, forKey: .jsLib)
        try container.encodeIfPresent(concurrentRate, forKey: .concurrentRate)
        try container.encodeIfPresent(coverDecodeJs, forKey: .coverDecodeJs)
        try container.encodeIfPresent(searchUrl, forKey: .searchUrl)
        try container.encodeIfPresent(exploreUrl, forKey: .exploreUrl)
        try container.encodeIfPresent(bookUrlPattern, forKey: .bookUrlPattern)
        try container.encodeIfPresent(header, forKey: .header)
        try container.encodeIfPresent(exploreScreen, forKey: .exploreScreen)
        try container.encodeIfPresent(ruleSearch, forKey: .ruleSearch)
        try container.encodeIfPresent(ruleBookInfo, forKey: .ruleBookInfo)
        try container.encodeIfPresent(ruleToc, forKey: .ruleToc)
        try container.encodeIfPresent(ruleContent, forKey: .ruleContent)
        try container.encodeIfPresent(ruleExplore, forKey: .ruleExplore)
        try container.encodeIfPresent(ruleReview, forKey: .ruleReview)

        if let extraJson = extraFieldsJson,
           let data = extraJson.data(using: .utf8),
           let extras = try? JSONDecoder().decode([String: RawJSONValue].self, from: data) {
            var dynamic = encoder.container(keyedBy: DynamicBookSourceKey.self)
            for (k, v) in extras where !Self.knownCodingKeyNames.contains(k) {
                if let dk = DynamicBookSourceKey(stringValue: k) {
                    try dynamic.encode(v, forKey: dk)
                }
            }
        }
    }
}

// MARK: - 配置规则子模型

nonisolated struct SearchRule: Codable, Sendable {
    var bookList: String?
    var name: String?
    var author: String?
    var bookUrl: String?
    var coverUrl: String?
    var intro: String?
    var kind: String?
    var lastChapter: String?
    var wordCount: String?
    var checkKeyWord: String?
    var updateTime: String?       // 搜索结果更新时间
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookList = try c.decodeLenientStringIfPresent(forKey: .bookList)
        name = try c.decodeLenientStringIfPresent(forKey: .name)
        author = try c.decodeLenientStringIfPresent(forKey: .author)
        bookUrl = try c.decodeLenientStringIfPresent(forKey: .bookUrl)
        coverUrl = try c.decodeLenientStringIfPresent(forKey: .coverUrl)
        intro = try c.decodeLenientStringIfPresent(forKey: .intro)
        kind = try c.decodeLenientStringIfPresent(forKey: .kind)
        lastChapter = try c.decodeLenientStringIfPresent(forKey: .lastChapter)
        wordCount = try c.decodeLenientStringIfPresent(forKey: .wordCount)
        checkKeyWord = try c.decodeLenientStringIfPresent(forKey: .checkKeyWord)
        updateTime = try c.decodeLenientStringIfPresent(forKey: .updateTime)
    }
}

nonisolated struct BookInfoRule: Codable, Sendable {
    var `init`: String?           // 初始化规则（先定位到特定DOM区域再解析）
    var name: String?
    var author: String?
    var coverUrl: String?
    var intro: String?
    var kind: String?
    var lastChapter: String?
    var tocUrl: String?
    var wordCount: String?
    var canReName: String?        // 是否允许重命名
    var downloadUrls: String?     // 文件型配置下载链接
    var updateTime: String?       // 更新时间
    nonisolated init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        `init` = try c.decodeLenientStringIfPresent(forKey: .`init`)
        name = try c.decodeLenientStringIfPresent(forKey: .name)
        author = try c.decodeLenientStringIfPresent(forKey: .author)
        coverUrl = try c.decodeLenientStringIfPresent(forKey: .coverUrl)
        intro = try c.decodeLenientStringIfPresent(forKey: .intro)
        kind = try c.decodeLenientStringIfPresent(forKey: .kind)
        lastChapter = try c.decodeLenientStringIfPresent(forKey: .lastChapter)
        tocUrl = try c.decodeLenientStringIfPresent(forKey: .tocUrl)
        wordCount = try c.decodeLenientStringIfPresent(forKey: .wordCount)
        canReName = try c.decodeLenientStringIfPresent(forKey: .canReName)
        downloadUrls = try c.decodeLenientStringIfPresent(forKey: .downloadUrls)
        updateTime = try c.decodeLenientStringIfPresent(forKey: .updateTime)
    }
}

nonisolated struct TocRule: Codable, Sendable {
    var preUpdateJs: String?      // 目录解析前执行的 JS
    var chapterList: String?
    var chapterName: String?
    var chapterUrl: String?
    var formatJs: String?          // 章节标题格式化 JS
    var isVolume: String?          // 是否为卷标题
    var isVip: String?
    var isPay: String?             // 是否为付费章节
    var updateTime: String?
    var nextTocUrl: String?
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preUpdateJs = try c.decodeLenientStringIfPresent(forKey: .preUpdateJs)
        chapterList = try c.decodeLenientStringIfPresent(forKey: .chapterList)
        chapterName = try c.decodeLenientStringIfPresent(forKey: .chapterName)
        chapterUrl = try c.decodeLenientStringIfPresent(forKey: .chapterUrl)
        formatJs = try c.decodeLenientStringIfPresent(forKey: .formatJs)
        isVolume = try c.decodeLenientStringIfPresent(forKey: .isVolume)
        isVip = try c.decodeLenientStringIfPresent(forKey: .isVip)
        isPay = try c.decodeLenientStringIfPresent(forKey: .isPay)
        updateTime = try c.decodeLenientStringIfPresent(forKey: .updateTime)
        nextTocUrl = try c.decodeLenientStringIfPresent(forKey: .nextTocUrl)
    }
}

nonisolated struct ContentRule: Codable, Sendable {
    var content: String?
    var title: String?            // 从正文中提取章节标题
    var subContent: String?       // 副文规则（拼接在正文后或获取歌词）
    var nextContentUrl: String?
    var replaceRegex: String?
    var webJs: String?
    var sourceRegex: String?
    var imageStyle: String?       // 图片样式: DEFAULT / FULL
    var imageDecode: String?      // 图片二进制解密 JS
    var payAction: String?        // 付费内容购买操作
    var callBackJs: String?       // 事件监听回调 JS
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        content = try c.decodeLenientStringIfPresent(forKey: .content)
        title = try c.decodeLenientStringIfPresent(forKey: .title)
        subContent = try c.decodeLenientStringIfPresent(forKey: .subContent)
        nextContentUrl = try c.decodeLenientStringIfPresent(forKey: .nextContentUrl)
        replaceRegex = try c.decodeLenientStringIfPresent(forKey: .replaceRegex)
        webJs = try c.decodeLenientStringIfPresent(forKey: .webJs)
        sourceRegex = try c.decodeLenientStringIfPresent(forKey: .sourceRegex)
        imageStyle = try c.decodeLenientStringIfPresent(forKey: .imageStyle)
        imageDecode = try c.decodeLenientStringIfPresent(forKey: .imageDecode)
        payAction = try c.decodeLenientStringIfPresent(forKey: .payAction)
        callBackJs = try c.decodeLenientStringIfPresent(forKey: .callBackJs)
    }
}

nonisolated struct ExploreRule: Codable, Sendable {
    var bookList: String?
    var name: String?
    var author: String?
    var bookUrl: String?
    var coverUrl: String?
    var intro: String?
    var kind: String?
    var lastChapter: String?
    var wordCount: String?
    var updateTime: String?       // 更新时间
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookList = try c.decodeLenientStringIfPresent(forKey: .bookList)
        name = try c.decodeLenientStringIfPresent(forKey: .name)
        author = try c.decodeLenientStringIfPresent(forKey: .author)
        bookUrl = try c.decodeLenientStringIfPresent(forKey: .bookUrl)
        coverUrl = try c.decodeLenientStringIfPresent(forKey: .coverUrl)
        intro = try c.decodeLenientStringIfPresent(forKey: .intro)
        kind = try c.decodeLenientStringIfPresent(forKey: .kind)
        lastChapter = try c.decodeLenientStringIfPresent(forKey: .lastChapter)
        wordCount = try c.decodeLenientStringIfPresent(forKey: .wordCount)
        updateTime = try c.decodeLenientStringIfPresent(forKey: .updateTime)
    }
}

// MARK: - 段评规则
nonisolated struct ReviewRule: Codable, Sendable {
    var reviewUrl: String?        // 段评列表 URL
    var avatarRule: String?       // 头像规则
    var contentRule: String?      // 评论内容规则
    var postTimeRule: String?     // 发布时间规则
    var reviewQuoteUrl: String?   // 引用评论 URL
    var voteUpUrl: String?        // 点赞 URL
    var voteDownUrl: String?      // 点踩 URL
    var postReviewUrl: String?    // 发布评论 URL
    var postQuoteUrl: String?     // 发布引用评论 URL
    var deleteUrl: String?        // 删除评论 URL
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reviewUrl = try c.decodeLenientStringIfPresent(forKey: .reviewUrl)
        avatarRule = try c.decodeLenientStringIfPresent(forKey: .avatarRule)
        contentRule = try c.decodeLenientStringIfPresent(forKey: .contentRule)
        postTimeRule = try c.decodeLenientStringIfPresent(forKey: .postTimeRule)
        reviewQuoteUrl = try c.decodeLenientStringIfPresent(forKey: .reviewQuoteUrl)
        voteUpUrl = try c.decodeLenientStringIfPresent(forKey: .voteUpUrl)
        voteDownUrl = try c.decodeLenientStringIfPresent(forKey: .voteDownUrl)
        postReviewUrl = try c.decodeLenientStringIfPresent(forKey: .postReviewUrl)
        postQuoteUrl = try c.decodeLenientStringIfPresent(forKey: .postQuoteUrl)
        deleteUrl = try c.decodeLenientStringIfPresent(forKey: .deleteUrl)
    }
}

// MARK: - 源变量读写（单一权威存储：Swift LegadoStateStore.sqlite）
extension BookSource {
    nonisolated static func sourceVariable(forUrl url: String) -> String? {
        guard !url.isEmpty else { return nil }
        return LegadoStateStore.shared.getSourceVariable(sourceKey: url)
    }

    nonisolated static func setSourceVariable(_ value: String?, forUrl url: String) {
        guard !url.isEmpty else { return }
        let cleaned = (value?.isEmpty == false) ? value : nil
        LegadoStateStore.shared.putSourceVariable(sourceKey: url, value: cleaned)
    }
}
