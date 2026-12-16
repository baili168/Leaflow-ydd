import Foundation
import Combine

/// 自动备份频率
enum AutoBackupFrequency: String, CaseIterable, Identifiable, Sendable {
    case never   // 关闭
    case onExit  // 每次退出
    case daily   // 每天
    case weekly  // 每周

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .never: return "关闭"
        case .onExit: return "每次退出"
        case .daily: return "每天"
        case .weekly: return "每周"
        }
    }

    /// 根据上次备份时间判断是否到期
    func isDue(lastBackup: Date?) -> Bool {
        switch self {
        case .never: return false
        case .onExit: return true
        case .daily:
            guard let last = lastBackup else { return true }
            return Date().timeIntervalSince(last) >= 24 * 3600
        case .weekly:
            guard let last = lastBackup else { return true }
            return Date().timeIntervalSince(last) >= 7 * 24 * 3600
        }
    }
}

/// 可备份/同步的数据类别
enum SyncCategory: String, CaseIterable, Identifiable, Sendable {
    case bookshelf       // 书架与进度
    case bookmarks       // 书签
    case readingStats    // 阅读统计
    case config          // 配置（配置）
    case chapterRules    // 目录规则
    case replaceRules    // 替换规则
    case ttsSources      // 朗读源
    case readingSettings // 阅读设置
    case highlightRules  // 正则高亮
    case appearance      // 外观主题
    case localBooks      // 本地书籍

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bookshelf: return "书架与进度"
        case .bookmarks: return "书签"
        case .readingStats: return "阅读统计"
        case .config: return "配置"
        case .chapterRules: return "目录规则"
        case .replaceRules: return "替换规则"
        case .ttsSources: return "朗读源"
        case .readingSettings: return "阅读设置"
        case .highlightRules: return "高亮样式"
        case .appearance: return "外观主题"
        case .localBooks: return "本地书籍"
        }
    }

    var systemImage: String {
        switch self {
        case .bookshelf: return "books.vertical"
        case .bookmarks: return "bookmark.fill"
        case .readingStats: return "chart.bar"
        case .config: return "doc.text"
        case .chapterRules: return "list.number"
        case .replaceRules: return "text.badge.checkmark"
        case .ttsSources: return "speaker.wave.2"
        case .readingSettings: return "textformat.size"
        case .highlightRules: return "highlighter"
        case .appearance: return "paintpalette"
        case .localBooks: return "book.closed"
        }
    }

    /// 列表项底部补充说明
    var footnote: String? {
        switch self {
        case .bookshelf: return "书架、阅读进度、分组与置顶"
        case .config: return "书源配置、状态缓存与 Cookie 登录态"
        case .chapterRules: return "本地 TXT 目录识别规则"
        case .highlightRules: return "高亮样式、规则、正文 CSS / JS 与引用的图片"
        case .appearance: return "主题、书架外观、自定义字体、阅读背景、章节标题资源"
        case .localBooks: return "导入的本地书文件，体积较大"
        default: return nil
        }
    }

    /// 默认是否启用（本地书籍默认关闭，因体积较大）
    var defaultEnabled: Bool {
        self != .localBooks
    }
}

/// 备份与 iCloud 同步的勾选偏好（备份与恢复共用同一套开关）
@MainActor
final class BackupSyncPreferences: ObservableObject {
    static let shared = BackupSyncPreferences()

    private static let storageKey = "BackupSyncEnabledCategories"
    private static let knownCategoriesKey = "BackupSyncKnownCategories"
    private static let autoBackupFrequencyKey = "BackupAutoBackupFrequency"
    private static let lastAutoBackupDateKey = "BackupLastAutoBackupDate"

    @Published private(set) var enabled: Set<SyncCategory>
    @Published var autoBackupFrequency: AutoBackupFrequency {
        didSet { UserDefaults.standard.set(autoBackupFrequency.rawValue, forKey: Self.autoBackupFrequencyKey) }
    }
    @Published private(set) var lastAutoBackupDate: Date?

    private init() {
        let initialEnabled: Set<SyncCategory>
        if let raw = UserDefaults.standard.array(forKey: Self.storageKey) as? [String] {
            let storedRaw = Set(raw)
            let knownRaw = Set(
                UserDefaults.standard.array(forKey: Self.knownCategoriesKey) as? [String] ?? raw
            )
            var migratedEnabled = Set(raw.compactMap(SyncCategory.init(rawValue:)))
            let newDefaultCategories = SyncCategory.allCases.filter {
                $0.defaultEnabled && !knownRaw.contains($0.rawValue) && !storedRaw.contains($0.rawValue)
            }
            if !newDefaultCategories.isEmpty {
                migratedEnabled.formUnion(newDefaultCategories)
            }
            initialEnabled = migratedEnabled
        } else {
            initialEnabled = Set(SyncCategory.allCases.filter { $0.defaultEnabled })
        }
        enabled = initialEnabled
        autoBackupFrequency = UserDefaults.standard.string(forKey: Self.autoBackupFrequencyKey)
            .flatMap(AutoBackupFrequency.init(rawValue:)) ?? .never
        lastAutoBackupDate = UserDefaults.standard.object(forKey: Self.lastAutoBackupDateKey) as? Date
        persistKnownCategories()
        persist()
    }

    func recordAutoBackupCompleted() {
        lastAutoBackupDate = Date()
        UserDefaults.standard.set(lastAutoBackupDate, forKey: Self.lastAutoBackupDateKey)
    }

    func isEnabled(_ category: SyncCategory) -> Bool {
        enabled.contains(category)
    }

    func setEnabled(_ value: Bool, for category: SyncCategory) {
        if value {
            enabled.insert(category)
        } else {
            enabled.remove(category)
        }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(enabled.map(\.rawValue), forKey: Self.storageKey)
    }

    private func persistKnownCategories() {
        UserDefaults.standard.set(SyncCategory.allCases.map(\.rawValue), forKey: Self.knownCategoriesKey)
    }
}
