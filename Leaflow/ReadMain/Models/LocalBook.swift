import Combine
import Foundation

// MARK: - 本地书籍模型
nonisolated struct LocalBook: Identifiable, Codable, Hashable, Sendable, ShelfBook {
    /// UUID 唯一标识（导入时生成，持久化存储）
    let id: String
    let fileName: String
    let fileType: LocalBookType
    var title: String
    var author: String?
    /// 章节总数（用于书架进度显示，章节详情存在 ChapterCacheDatabase 中）
    var chapterCount: Int?
    var lastReadChapter: Int?
    var lastReadPosition: Double?
    var addedDate: Date
    /// 最后阅读时间（用于与网络书籍混合排序）
    var lastReadTime: Date?
    /// 文件编码（缓存检测结果，避免每次重新检测）
    var detectedEncoding: String?
    /// 自定义目录正则匹配规则（仅对 TXT 生效，nil 表示使用默认规则）
    var chapterPattern: String?
    /// 最后阅读章节标题（书架列表显示用）
    var lastReadChapterTitle: String?
    /// 是否启用替换净化规则（0=关闭，1=启用）
    var useReplaceRule: Int?
    /// 所属分组名称（nil = 默认无分组）
    var group: String?
    /// 书架置顶状态（一等公民字段，存储于 `local_books.is_pinned`）
    var isPinned: Bool = false

    var displayTitle: String { title }
    var displayAuthor: String? { author }
    var isReplaceRuleEnabled: Bool { (useReplaceRule ?? 1) != 0 }

    enum CodingKeys: String, CodingKey {
        case id, fileName, fileType, title, author
        case chapterCount, lastReadChapter, lastReadPosition
        case addedDate, detectedEncoding, chapterPattern
        case lastReadTime, lastReadChapterTitle, useReplaceRule
        case group, isPinned
    }

    init(
        id: String,
        fileName: String,
        fileType: LocalBookType,
        title: String,
        author: String? = nil,
        chapterCount: Int? = nil,
        lastReadChapter: Int? = nil,
        lastReadPosition: Double? = nil,
        addedDate: Date,
        lastReadTime: Date? = nil,
        detectedEncoding: String? = nil,
        chapterPattern: String? = nil,
        lastReadChapterTitle: String? = nil,
        useReplaceRule: Int? = nil,
        group: String? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.fileType = fileType
        self.title = title
        self.author = author
        self.chapterCount = chapterCount
        self.lastReadChapter = lastReadChapter
        self.lastReadPosition = lastReadPosition
        self.addedDate = addedDate
        self.lastReadTime = lastReadTime
        self.detectedEncoding = detectedEncoding
        self.chapterPattern = chapterPattern
        self.lastReadChapterTitle = lastReadChapterTitle
        self.useReplaceRule = useReplaceRule
        self.group = group
        self.isPinned = isPinned
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        fileName = try c.decode(String.self, forKey: .fileName)
        fileType = try c.decode(LocalBookType.self, forKey: .fileType)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        chapterCount = try c.decodeIfPresent(Int.self, forKey: .chapterCount)
        lastReadChapter = try c.decodeIfPresent(Int.self, forKey: .lastReadChapter)
        lastReadPosition = try c.decodeIfPresent(Double.self, forKey: .lastReadPosition)
        addedDate = try c.decode(Date.self, forKey: .addedDate)
        lastReadTime = try c.decodeIfPresent(Date.self, forKey: .lastReadTime)
        detectedEncoding = try c.decodeIfPresent(String.self, forKey: .detectedEncoding)
        chapterPattern = try c.decodeIfPresent(String.self, forKey: .chapterPattern)
        lastReadChapterTitle = try c.decodeIfPresent(String.self, forKey: .lastReadChapterTitle)
        useReplaceRule = try c.decodeIfPresent(Int.self, forKey: .useReplaceRule)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        isPinned = (try? c.decodeIfPresent(Bool.self, forKey: .isPinned)) ?? false
    }

    /// 计算属性：根据 Documents/Books 目录推导文件路径
    var filePath: URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documentsPath.appendingPathComponent("Books").appendingPathComponent(fileName)
    }

    // MARK: - 书架卡片显示属性

    var displayLanguage: String { "ZH-HANS" }
    var displayFormat: String { fileType.rawValue.uppercased() }

    var displayStatus: String {
        guard let idx = lastReadChapter, idx >= 0 else { return "IDLE" }
        return "READING"
    }

    var readingProgressText: String {
        guard let idx = lastReadChapter, idx >= 0,
              let total = chapterCount, total > 0 else { return "0%" }
        let pct = Int(min(Double(idx + 1) / Double(total) * 100, 100))
        return "\(pct)%"
    }

    var readingProgress: Double {
        guard let idx = lastReadChapter, idx >= 0,
              let total = chapterCount, total > 0 else { return 0 }
        return min(Double(idx + 1) / Double(total), 1.0)
    }
}

nonisolated enum LocalBookType: String, Codable, Sendable {
    case txt
    case epub
    case pdf
}

nonisolated struct LocalChapter: Identifiable, Codable, Sendable, ReadableChapter {
    let id: Int
    var displayTitle: String { title }
    let title: String
    /// 章节在全文中的起始字符偏移量（Swift Character 计数，用于临时浏览书/PDF 页码）
    let startPosition: Int
    /// 章节在全文中的结束字符偏移量（Swift Character 计数）
    let endPosition: Int
    /// 章节在全文中的起始 UTF-16 偏移量
    let startUTF16: Int?
    /// 章节在全文中的结束 UTF-16 偏移量
    let endUTF16: Int?
    /// 上游 Legado `BookChapter` 定位字段（TXT 字节起止、EPUB/MOBI/UMD 章节 URL 与片段锚点）
    let url: String?
    let byteStart: Int64?
    let byteEnd: Int64?
    let startFragmentId: String?
    let endFragmentId: String?

    nonisolated init(
        id: Int,
        title: String,
        startPosition: Int,
        endPosition: Int,
        startUTF16: Int? = nil,
        endUTF16: Int? = nil,
        url: String? = nil,
        byteStart: Int64? = nil,
        byteEnd: Int64? = nil,
        startFragmentId: String? = nil,
        endFragmentId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.startPosition = startPosition
        self.endPosition = endPosition
        self.startUTF16 = startUTF16
        self.endUTF16 = endUTF16
        self.url = url
        self.byteStart = byteStart
        self.byteEnd = byteEnd
        self.startFragmentId = startFragmentId
        self.endFragmentId = endFragmentId
    }
}

// MARK: - 目录匹配规则

/// 全局目录正则匹配规则（持久化于 AppDatabase.chapter_rules）
nonisolated struct ChapterRule: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var pattern: String

    init(id: UUID = UUID(), name: String, pattern: String) {
        self.id = id
        self.name = name
        self.pattern = pattern
    }
}

/// 全局目录规则管理器
@MainActor
class ChapterRuleManager: ObservableObject {
    static let shared = ChapterRuleManager()

    /// 预设规则（内置，不可删除）
    nonisolated static let presetRules: [ChapterRule] = [
        ChapterRule(name: "第X章/节/回", pattern: "^\\s*第[0-9一二三四五六七八九十百千万零〇]+[章节回集卷部篇]\\s*.{0,30}$"),
        ChapterRule(name: "第X话/幕", pattern: "^\\s*第[0-9一二三四五六七八九十百千万零〇]+[话幕]\\s*.{0,30}$"),
        ChapterRule(name: "卷+章组合", pattern: "^\\s*第[0-9一二三四五六七八九十百千万零〇]+卷\\s*第[0-9一二三四五六七八九十百千万零〇]+[章节回]\\s*.{0,30}$"),
        ChapterRule(name: "序章/楔子/尾声", pattern: "^\\s*(序章|楔子|引子|前言|后记|尾声|终章|番外)\\s*.{0,30}$"),
        ChapterRule(name: "Chapter N", pattern: "^\\s*Chapter\\s*\\d+.*$"),
        ChapterRule(name: "CHAPTER N", pattern: "^\\s*CHAPTER\\s*\\d+.*$"),
        ChapterRule(name: "罗马数字标题", pattern: "^\\s*(Chapter\\s*)?[IVXLCDM]{1,8}[.、．:]\\s*.+$"),
        ChapterRule(name: "数字.标题", pattern: "^\\s*\\d+[.、．]\\s*.+$"),
        ChapterRule(name: "中文数字.标题", pattern: "^\\s*[一二三四五六七八九十百千万零〇]{1,8}[.、．]\\s*.+$"),
        ChapterRule(name: "【第X章】", pattern: "^\\s*[\\[【(（]第[0-9一二三四五六七八九十百千万零〇]+[章节回集卷部篇][\\]】)）]\\s*.{0,30}$"),
        ChapterRule(name: "【标题】", pattern: "^\\s*【[^】]+】\\s*$"),
        ChapterRule(name: "第X卷", pattern: "^\\s*卷[0-9一二三四五六七八九十百千万]+.*$"),
        ChapterRule(name: "序号+空格+标题", pattern: "^\\s*\\d+\\s+\\S.{0,30}$"),
        ChapterRule(name: "===分隔符===", pattern: "^\\s*[=＝]{3,}.*$"),
        ChapterRule(name: "---分隔符---", pattern: "^\\s*[-－]{3,}.*$"),
    ]

    /// 用户自定义规则
    @Published var customRules: [ChapterRule] = []

    /// 所有规则（预设 + 自定义）
    var allRules: [ChapterRule] {
        Self.presetRules + customRules
    }

    private let database: AppDatabase

    init(database: AppDatabase = .shared) {
        self.database = database
        loadRules()
    }

    private func loadRules() {
        customRules = database.fetchAllChapterRules()
    }

    func reloadFromDisk() {
        loadRules()
    }

    private func saveRules() {
        do {
            try database.replaceAllChapterRules(customRules)
        } catch {
            Logger.error(error, context: "保存目录规则")
        }
    }

    func replaceRules(_ rules: [ChapterRule]) {
        customRules = rules
        saveRules()
    }

    func addRule(_ rule: ChapterRule) {
        customRules.append(rule)
        saveRules()
    }

    func updateRule(_ rule: ChapterRule) {
        guard let idx = customRules.firstIndex(where: { $0.id == rule.id }) else { return }
        customRules[idx] = rule
        saveRules()
    }

    func deleteRule(_ rule: ChapterRule) {
        customRules.removeAll { $0.id == rule.id }
        saveRules()
    }

    func ruleName(forPattern pattern: String?) -> String? {
        guard let p = pattern else { return nil }
        return allRules.first { $0.pattern == p }?.name
    }
}
