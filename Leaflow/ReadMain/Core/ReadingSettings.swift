import SwiftUI
import Combine

/// 发现页榜单呈现样式判定模式（决定某个榜单用竖排序号还是横滑封面）
enum ExploreSectionRankingMode: String, CaseIterable, Sendable {
    case keyword = "keyword"      // 关键词：标题命中自定义关键词→竖排榜，否则横滑
    case random = "random"        // 随机：每个榜单随机竖排或横滑
    case alternate = "alternate"  // 循环：横竖交替（第1竖、第2横、第3竖…）

    var label: String {
        switch self {
        case .keyword: return "关键词排列"
        case .random: return "随机排列"
        case .alternate: return "循环顺序"
        }
    }

    var description: String {
        switch self {
        case .keyword: return "标题命中关键词的用竖排榜单，其余横滑"
        case .random: return "每个榜单随机选择竖排或横滑样式"
        case .alternate: return "竖排与横滑按设定的数量循环呈现"
        }
    }
}

/// 发现页缓存有效期选项
enum ExploreCacheTTLOption: String, CaseIterable, Sendable {
    case off = "off"          // 不缓存（每次重新加载）
    case oneHour = "1h"
    case sixHours = "6h"
    case twelveHours = "12h"
    case oneDay = "24h"
    case threeDays = "72h"
    case forever = "forever"  // 永久（仅下拉/刷新时更新）

    var label: String {
        switch self {
        case .off: return "不缓存"
        case .oneHour: return "1 小时"
        case .sixHours: return "6 小时"
        case .twelveHours: return "12 小时"
        case .oneDay: return "1 天"
        case .threeDays: return "3 天"
        case .forever: return "永久"
        }
    }

    /// 缓存有效秒数（off=0；forever=极大值）
    var seconds: TimeInterval {
        switch self {
        case .off: return 0
        case .oneHour: return 3600
        case .sixHours: return 6 * 3600
        case .twelveHours: return 12 * 3600
        case .oneDay: return 24 * 3600
        case .threeDays: return 72 * 3600
        case .forever: return .greatestFiniteMagnitude
        }
    }
}

enum ReaderBottomToolbarStyle: String, CaseIterable, Codable, Identifiable {
    case classic2
    case classic
    case chatInput

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic2: return "经典2.0"
        case .classic: return "经典"
        case .chatInput: return "聊天输入框"
        }
    }
}

@MainActor
class ReadingSettings: ObservableObject {
    static let shared = ReadingSettings()
    static let screenAwakeOptionStorageKey = "screenAwakeOption"
    // 经典 2.0 上线时重置旧版底栏选择。
    static let readerBottomToolbarStyleStorageKey = "readerBottomToolbarStyleV2"
    static let highlightLibraryStorageKey = "highlightLibrary"
    static let paragraphCommentBrowserPresentationStorageKey = "paragraphCommentBrowserDefaultPresentation"
    static let paragraphCommentBrowserEdgeSwipeStorageKey = "paragraphCommentBrowserEdgeSwipeDismissEnabled"
    static let replaceParagraphCommentBubbleStorageKey = "replaceParagraphCommentBubble"
    static let replaceHotReviewCardStorageKey = "replaceHotReviewCard"
    static let replaceChapterEndCardStorageKey = "replaceChapterEndCard"
    static let useLiquidGlassCommentCardsStorageKey = "useLiquidGlassCommentCards"
    static let commentBubbleStyleStorageKey = "commentBubbleStyleV2"
    static let customBubbleStylesStorageKey = "customBubbleStylesV2"
    static let commentReplacementExcludedSourcesStorageKey = "commentReplacementExcludedSources"
    /// 发现页关键词排列的默认关键词
    static let defaultExploreRankKeywords = ["榜", "排行", "热门", "推荐", "最热", "畅销"]
    static let readerBackgroundImageEnabledStorageKey = "readerBackgroundImageEnabled"
    static let volumeButtonPageTurnEnabledStorageKey = "volumeButtonPageTurnEnabled"
    static let doublePageModeStorageKey = "readerDoublePageMode"

    enum ScreenAwakeOption: String, CaseIterable, Codable, Identifiable {
        case system = "system"
        case fiveMinutes = "5"
        case tenMinutes = "10"
        case thirtyMinutes = "30"
        case never = "never"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .system: return "跟随系统"
            case .fiveMinutes: return "5分钟"
            case .tenMinutes: return "10分钟"
            case .thirtyMinutes: return "30分钟"
            case .never: return "不熄屏"
            }
        }

        var duration: RuntimeDuration? {
            switch self {
            case .system: return .zero
            case .fiveMinutes: return .seconds(5 * 60)
            case .tenMinutes: return .seconds(10 * 60)
            case .thirtyMinutes: return .seconds(30 * 60)
            case .never: return nil
            }
        }
    }
    
    enum ParagraphCommentBrowserPresentation: String, CaseIterable, Codable, Identifiable {
        case halfScreen = "half"
        case fullScreen = "full"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .halfScreen: return "半屏"
            case .fullScreen: return "全屏"
            }
        }
    }

    // 标记是否需要重新分页（供外部检查）
    @Published var needsRepagination = false {
        didSet {
            if needsRepagination {
                paginationRevision &+= 1
                ReaderLayoutCalculator.invalidateLayoutCache()
            }
        }
    }
    @Published private(set) var paginationRevision: UInt64 = 0
    private var repaginationBatchDepth: Int = 0
    private var repaginationNeedsFlush = false
    
    // MARK: - 字体设置
    @Published var fontSize: CGFloat {
        didSet { save(); markNeedsRepagination(); _invalidateFontCaches() }
    }
    @Published var fontFamily: String {
        didSet {
            save(); markNeedsRepagination(); _invalidateFontCaches()
            // CSS 章节标题的缓存键已包含 fontFamily，但旧截图/高度缓存需清除以避免残留
            ChapterTitleSnapshotService.shared.clearCache()
            ChapterTitleHeightCache.shared.clear()
        }
    }
    @Published var fontWeight: CGFloat {
        didSet {
            let clamped = min(max(fontWeight, -0.8), 0.62)
            if fontWeight != clamped {
                fontWeight = clamped
                return
            }
            save(); markNeedsRepagination(); _invalidateFontCaches()
        }
    }
    
    /// 兼容旧版 isBold 属性
    var isBold: Bool {
        get { fontWeight >= UIFont.Weight.medium.rawValue }
        set { fontWeight = newValue ? UIFont.Weight.medium.rawValue : UIFont.Weight.regular.rawValue }
    }
    
    private func _invalidateFontCaches() {
        _cachedUIFont = nil
        _cachedWidgetFonts.removeAll()
    }
    
    // MARK: - 间距设置
    @Published var lineSpacing: CGFloat {
        didSet {
            let clamped = min(max(lineSpacing, 0), 100)
            if lineSpacing != clamped {
                lineSpacing = clamped
                return
            }
            save(); markNeedsRepagination()
        }
    }
    @Published var paragraphSpacing: CGFloat {
        didSet {
            let clamped = min(max(paragraphSpacing, 0), 150)
            if paragraphSpacing != clamped {
                paragraphSpacing = clamped
                return
            }
            save(); markNeedsRepagination()
        }
    }
    @Published var leftPageMargin: CGFloat {
        didSet {
            let clamped = min(max(leftPageMargin, 0), 120)
            if leftPageMargin != clamped {
                leftPageMargin = clamped
                return
            }
            save(); markNeedsRepagination()
        }
    }
    @Published var rightPageMargin: CGFloat {
        didSet {
            let clamped = min(max(rightPageMargin, 0), 120)
            if rightPageMargin != clamped {
                rightPageMargin = clamped
                return
            }
            save(); markNeedsRepagination()
        }
    }
    
    // MARK: - 排版设置
    /// 首行缩进字符数（0~4，全角空格）
    @Published var textIndent: Int {
        didSet { save(); markNeedsRepagination() }
    }
    /// 字间距（-5.0 ~ 30.0 pt）
    @Published var letterSpacing: CGFloat {
        didSet {
            let clamped = min(max(letterSpacing, -5), 30)
            if letterSpacing != clamped {
                letterSpacing = clamped
                return
            }
            save(); markNeedsRepagination()
        }
    }
    /// 文字对齐方式
    @Published var textAlignment: TextAlignmentMode {
        didSet { save(); markNeedsRepagination() }
    }
    /// 段落间空行数（0~3，额外添加的空行数量）
    @Published var paragraphSeparatorLines: Int {
        didSet { save(); markNeedsRepagination() }
    }
    /// 整行底线开关
    @Published var textUnderlineEnabled: Bool {
        didSet { save(); _invalidateContentStyleSignatureCache() }
    }
    /// 底线粗细（pt）
    @Published var textUnderlineThicknessPt: CGFloat {
        didSet {
            let clamped = Self.clampedTextUnderlineThicknessPt(textUnderlineThicknessPt)
            if textUnderlineThicknessPt != clamped {
                textUnderlineThicknessPt = clamped
                return
            }
            save(); _invalidateContentStyleSignatureCache()
        }
    }
    /// 底线与正文的距离（pt）
    @Published var textUnderlineOffsetPt: CGFloat {
        didSet {
            let clamped = Self.clampedTextUnderlineOffsetPt(textUnderlineOffsetPt)
            if textUnderlineOffsetPt != clamped {
                textUnderlineOffsetPt = clamped
                return
            }
            save(); _invalidateContentStyleSignatureCache()
        }
    }
    /// 底线样式
    @Published var textUnderlinePattern: TextUnderlinePattern {
        didSet { save(); _invalidateContentStyleSignatureCache() }
    }
    /// 底线绘制模式
    @Published var textUnderlineMode: TextUnderlineMode {
        didSet { save(); _invalidateContentStyleSignatureCache() }
    }
    /// nil = 跟随正文颜色；非 nil = 独立底线颜色
    @Published var textUnderlineColorHex: String? {
        didSet { save(); _invalidateContentStyleSignatureCache() }
    }
    
    enum TextAlignmentMode: String, CaseIterable, Codable {
        case left = "左对齐"
        case justified = "两端对齐"
        case center = "居中"
        
        var nsTextAlignment: NSTextAlignment {
            switch self {
            case .left: return .left
            case .justified: return .justified
            case .center: return .center
            }
        }
    }

    enum TextUnderlineWeight: String, CaseIterable, Codable {
        case thin = "细线"
        case thick = "粗线"
    }

    enum TextUnderlinePattern: String, CaseIterable, Codable {
        case solid = "实线"
        case dash = "虚线"
        case dot = "点线"
        case dashDot = "点划线"
    }

    enum TextUnderlineMode: String, CaseIterable, Codable {
        case fullLine = "整行"
        case textOnly = "按文字"
    }
    
    // MARK: - 颜色设置
    @Published var textColor: Color {
        didSet {
            save()
            _cachedTextUIColor = nil
            _cachedTextColorHex = nil
            markAppearanceChanged()
        }
    }
    @Published var backgroundColor: Color {
        didSet {
            save(); _cachedBgUIColor = nil
            _lastIsDark = isDarkMode
            lastCustomizationAppearanceIsDark = isDarkMode
            markAppearanceChanged()
        }
    }
    
    // MARK: - UIColor 缓存（避免 SwiftUI Color→UIColor 重复桥接）
    private var _cachedTextUIColor: UIColor?
    private var _cachedTextColorHex: String?
    private var _cachedBgUIColor: UIColor?
    private var _cachedContentStyleSignature: Int?
    private var _lastIsDark: Bool = false
    @Published var appearanceVersion: Int = 0
    private var appearanceBatchDepth: Int = 0
    private var appearanceVersionNeedsFlush = false
    
    // MARK: - TTS 高亮颜色（字体颜色）
    @Published var ttsHighlightColorLight: Color {
        didSet { save(); _cachedTtsHighlightLight = nil }
    }
    @Published var ttsHighlightColorDark: Color {
        didSet { save(); _cachedTtsHighlightDark = nil }
    }
    private var _cachedTtsHighlightLight: UIColor?
    private var _cachedTtsHighlightDark: UIColor?
    
    /// 根据当前深色/浅色模式返回 TTS 高亮 UIColor
    var ttsHighlightUIColor: UIColor {
        if isDarkMode {
            if let c = _cachedTtsHighlightDark { return c }
            let c = UIColor(ttsHighlightColorDark)
            _cachedTtsHighlightDark = c
            return c
        } else {
            if let c = _cachedTtsHighlightLight { return c }
            let c = UIColor(ttsHighlightColorLight)
            _cachedTtsHighlightLight = c
            return c
        }
    }
    
    var textUIColor: UIColor {
        if let c = _cachedTextUIColor { return c }
        let c = UIColor(textColor)
        _cachedTextUIColor = c
        return c
    }
    var cachedTextColorHex: String {
        if let hex = _cachedTextColorHex { return hex }
        let hex = textColor.toHex()
        _cachedTextColorHex = hex
        return hex
    }
    func cachedContentStyleSignature(_ compute: (ReadingSettings) -> Int) -> Int {
        if let cached = _cachedContentStyleSignature { return cached }
        let value = compute(self)
        _cachedContentStyleSignature = value
        return value
    }
    private func _invalidateContentStyleSignatureCache() {
        _cachedContentStyleSignature = nil
    }
    var bgUIColor: UIColor {
        if let c = _cachedBgUIColor { return c }
        let c = UIColor(backgroundColor)
        _cachedBgUIColor = c
        return c
    }
    @Published var backgroundImage: String? {
        didSet {
            save()
            markAppearanceChanged()
        }
    }
    @Published var readerBackgroundImageEnabled: Bool {
        didSet {
            save()
            markAppearanceChanged()
        }
    }

    var isReaderBackgroundImageEffectivelyEnabled: Bool {
        readerBackgroundImageEnabled && backgroundImage?.isEmpty == false
    }

    var isChapterTitleCSSEffectivelyEnabled: Bool {
        chapterTitleConfig.useHTMLMode
    }

    /// 背景图缓存（避免每次从磁盘读取）
    private var _cachedBgImage: UIImage?
    private var _cachedBgImageName: String?
    
    /// 获取背景图 UIImage（带内存缓存）
    var backgroundUIImage: UIImage? {
        guard isReaderBackgroundImageEffectivelyEnabled else { return nil }
        guard let name = backgroundImage, !name.isEmpty else { return nil }
        if _cachedBgImageName == name, let cached = _cachedBgImage { return cached }
        let url = Self.backgroundImagesDirectory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else { return nil }
        _cachedBgImage = image
        _cachedBgImageName = name
        return image
    }
    
    /// 仿真翻页纸张背面文字采样倍率
    enum PageCurlBackSampling: Double, CaseIterable, Codable, Equatable, Sendable {
        case low = 0.5
        case standard = 1.0
        case high = 2.0
        case native = 0.0

        var displayName: String {
            switch self {
            case .low: return "0.5×"
            case .standard: return "1.0×"
            case .high: return "2.0×"
            case .native: return "原画"
            }
        }

        /// 传给 WKWebView 截屏的目标倍率；0 表示使用屏幕原生倍率。
        var targetScale: CGFloat { CGFloat(rawValue) }
    }

    /// 仿真翻页单面模式：开启后使用系统原生单面卷页（零背面控制器）
    @Published var pageCurlSingleSided: Bool {
        didSet {
            save()
            markAppearanceChanged()
        }
    }
    /// 双面仿真翻页时是否绘制背面镜像文字（关闭后仅显示主题纸底，零截屏开销）
    @Published var pageCurlBackTextEnabled: Bool {
        didSet {
            save()
            markAppearanceChanged()
        }
    }
    /// 双面仿真翻页背面文字采样倍率
    @Published var pageCurlBackSampling: PageCurlBackSampling {
        didSet {
            save()
            markAppearanceChanged()
        }
    }

    /// 背景图存储目录
    static var backgroundImagesDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("ReaderBackgrounds", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
    
    /// 保存背景图（压缩到合理大小）
    func setBackgroundImage(_ image: UIImage?) {
        if let image = image {
            let maxDimension: CGFloat = 1200
            let scale = min(maxDimension / image.size.width, maxDimension / image.size.height, 1.0)
            let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: newSize)
            let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
            
            let name = "bg_\(UUID().uuidString.prefix(8)).jpg"
            let url = Self.backgroundImagesDirectory.appendingPathComponent(name)
            if let data = resized.jpegData(compressionQuality: 0.85) {
                try? data.write(to: url)
                _cachedBgImage = resized
                _cachedBgImageName = name
                backgroundImage = name
                readerBackgroundImageEnabled = true
            }
        } else {
            _cachedBgImage = nil
            _cachedBgImageName = nil
            backgroundImage = nil
        }
    }

    /// 仅清除当前背景图引用，不删除磁盘文件。
    func clearBackgroundImageReference() {
        _cachedBgImage = nil
        _cachedBgImageName = nil
        backgroundImage = nil
    }
    
    /// 获取所有已保存的背景图列表
    func savedBackgroundImages() -> [(name: String, image: UIImage)] {
        let dir = Self.backgroundImagesDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let image = UIImage(data: data) else { return nil }
            return (name: url.lastPathComponent, image: image)
        }
    }
    
    // MARK: - 翻页设置
    @Published var pageMode: PageMode {
        didSet { save() }
    }
    @Published var doublePageMode: DoublePageMode {
        didSet { save(); markNeedsRepagination() }
    }
    @Published var volumeButtonPageTurnEnabled: Bool {
        didSet { save() }
    }
    /// 全屏翻页：点击页面任意位置（中心菜单区域除外）均为下一页
    @Published var fullScreenTap: Bool {
        didSet { save() }
    }
    /// 上下滚动模式全屏显示：内容延伸至页眉页脚区域
    @Published var verticalScrollFullScreen: Bool {
        didSet { save() }
    }
    
    // MARK: - 其他设置
    @Published var isSimplifiedChinese: Bool {
        didSet {
            save()
            markNeedsRepagination()
            _invalidateFontCaches()
        }
    }
    @Published var brightness: Double {
        didSet {
            save()
            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                windowScene.screen.brightness = brightness
            }
        }
    }
    @Published var screenAwakeOption: ScreenAwakeOption {
        didSet {
            save()
            flushPendingSave()
            applyScreenAwakeSetting()
        }
    }
    /// 阅读时显示系统状态栏
    @Published var showStatusBar: Bool {
        didSet { save() }
    }
    /// 阅读底部工具栏呈现样式
    @Published var readerBottomToolbarStyle: ReaderBottomToolbarStyle {
        didSet { save() }
    }

    // MARK: - 高亮样式库与正文自定义
    /// 样式（外观）+ 规则（匹配）+ 正文 CSS/JS
    @Published var highlightLibrary: HighlightLibrary = .builtin {
        didSet {
            guard highlightLibrary != oldValue else { return }
            handleContentCustomizationChange()
        }
    }
    /// 高亮库任何变化时递增；任何变化都可能影响排版，翻页模式需重新分页。
    @Published var contentCustomizationVersion: Int = 0

    /// 实际下发到阅读页的样式与规则
    var activeHighlights: HighlightLibrary.Resolved {
        highlightLibrary.resolved()
    }

    /// 是否存在可能随深浅色改变排版的自定义（样式 CSS 可按主题写不同样式）
    var hasActiveContentCustomization: Bool {
        !activeHighlights.isEmpty
    }

    private func handleContentCustomizationChange() {
        save()
        _invalidateContentStyleSignatureCache()
        contentCustomizationVersion &+= 1
    }

    private var lastCustomizationAppearanceIsDark: Bool?

    /// 深浅色切换时，若存在正文自定义（CSS 可按主题改变字号等），翻页模式需重新分页。
    func consumeContentCustomizationAppearanceChangeIfNeeded() -> Bool {
        let isDark = isDarkMode
        defer { lastCustomizationAppearanceIsDark = isDark }
        guard hasActiveContentCustomization, let last = lastCustomizationAppearanceIsDark else { return false }
        return last != isDark
    }

    // MARK: - 搜索设置
    
    @Published var threadCount: Int {
        didSet { save() }
    }
    /// 解析超时（秒）—— 搜索、详情、目录、正文、发现等全部解析操作的超时时间
    @Published var parsingTimeout: Double {
        didSet { save() }
    }
    @Published var searchByGroup: Bool {
        didSet { save() }
    }
    @Published var exactSearch: Bool {
        didSet { save() }
    }
    /// 搜索自动翻页数（首页结果 >= 10 条时自动并行获取后续页，1 = 不自动翻页）
    @Published var searchMaxPages: Int {
        didSet { save() }
    }
    /// 自定义 User-Agent（空字符串表示使用默认值）
    @Published var customUserAgent: String {
        didSet { save() }
    }
    
    // MARK: - 阅读缓存设置
    @Published var chapterPreloadCount: Int {
        didSet { save() }
    }

    // MARK: - 功能开关
    @Published var showReviewButton: Bool {
        didSet { save() }
    }
    @Published var showStatisticsTab: Bool {
        didSet { save() }
    }
    /// 配置发现页使用杂志式聚合布局（榜单 feed），关闭则使用分类+书卡片列表
    @Published var exploreUsesFeedLayout: Bool {
        didSet { save() }
    }
    /// 书签一级页面使用网格布局（关闭则单列列表）
    @Published var exploreHomeUsesGrid: Bool {
        didSet { save() }
    }
    /// 书签一级页面网格列数（2...5，默认 3）
    @Published var exploreHomeGridColumns: Int {
        didSet {
            let clamped = min(max(exploreHomeGridColumns, 2), 5)
            if clamped != exploreHomeGridColumns { exploreHomeGridColumns = clamped; return }
            save()
        }
    }
    /// 书签一级页面的站点/配置卡片使用随机默认封面图（列表和网格均生效）
    @Published var exploreHomeUsesDefaultCover: Bool {
        didSet { save() }
    }
    /// 发现页杂志布局预加载榜单数（滚到某榜单时向后多加载几个，范围 2~10，默认 5）
    @Published var exploreFeedPrefetchCount: Int {
        didSet {
            let clamped = min(max(exploreFeedPrefetchCount, 2), 10)
            if clamped != exploreFeedPrefetchCount { exploreFeedPrefetchCount = clamped; return }
            save()
        }
    }
    /// 发现页竖排榜单展示的书籍数（范围 2~10，默认 4）
    @Published var exploreFeedRankCount: Int {
        didSet {
            let clamped = min(max(exploreFeedRankCount, 2), 10)
            if clamped != exploreFeedRankCount { exploreFeedRankCount = clamped; return }
            save()
        }
    }
    /// 发现页横滑榜单展示的书籍数（范围 4~20，默认 8）
    @Published var exploreFeedTrackCount: Int {
        didSet {
            let clamped = min(max(exploreFeedTrackCount, 4), 20)
            if clamped != exploreFeedTrackCount { exploreFeedTrackCount = clamped; return }
            save()
        }
    }
    /// 封面图片同时下载并发上限（范围 2~12，默认 6）。
    /// 滚动杂志发现页时压低该值可缓解发热，分类极多的源尤其建议调低。
    @Published var exploreCoverMaxConcurrent: Int {
        didSet {
            let clamped = min(max(exploreCoverMaxConcurrent, 2), 12)
            if clamped != exploreCoverMaxConcurrent { exploreCoverMaxConcurrent = clamped; return }
            save()
            Task(priority: .utility) {
                await ImageCacheService.shared.updateDownloadConcurrency(clamped)
            }
        }
    }
    /// 发现页榜单呈现样式判定模式（关键词/随机/循环）
    @Published var exploreSectionRankingMode: ExploreSectionRankingMode {
        didSet { save() }
    }
    /// 发现页关键词排列：命中这些关键词的榜单用竖排序号样式，其余用横滑封面
    @Published var exploreRankKeywords: [String] {
        didSet { save() }
    }
    /// 循环顺序：每个周期内竖排榜单的数量（1...10）
    @Published var exploreAlternateRankedCount: Int {
        didSet { save() }
    }
    /// 循环顺序：每个周期内横滑榜单的数量（1...10）
    @Published var exploreAlternateCoverCount: Int {
        didSet { save() }
    }
    /// 发现页缓存有效期
    @Published var exploreCacheTTLOption: ExploreCacheTTLOption {
        didSet { save() }
    }
    /// 发现页缓存有效秒数（供缓存层读取）
    var exploreCacheTTLSeconds: TimeInterval { exploreCacheTTLOption.seconds }
    /// 首屏配置：设置后打开书签页直接进入该配置发现页（存 bookSourceUrl，空=不启用）
    @Published var exploreLaunchSourceUrl: String {
        didSet { save() }
    }
    /// 漫画阅读模式（翻页/条漫）
    @Published var mangaReadingMode: MangaReadingMode {
        didSet { save() }
    }
    /// 打开段评浏览器时默认选中的展示高度；打开后仍可拖动切换
    @Published var paragraphCommentBrowserDefaultPresentation: ParagraphCommentBrowserPresentation {
        didSet { save() }
    }
    /// 是否允许从左右屏幕边缘滑动关闭 Browser
    @Published var paragraphCommentBrowserEdgeSwipeDismissEnabled: Bool {
        didSet { save() }
    }
    /// 段评点击/长按时是否触发触感反馈（默认开启）
    @Published var commentHapticEnabled: Bool {
        didSet { save() }
    }
    /// 是否将书源段评计数气泡替换为自定义气泡（SVG/图片）
    @Published var replaceParagraphCommentBubble: Bool {
        didSet {
            guard replaceParagraphCommentBubble != oldValue else { return }
            handleContentCustomizationChange()
        }
    }
    /// 是否将书源行内热评/神评卡片替换为原生样式
    @Published var replaceHotReviewCard: Bool {
        didSet {
            guard replaceHotReviewCard != oldValue else { return }
            handleContentCustomizationChange()
        }
    }
    /// 是否将书源章末本章说/讨论/作家说替换为原生样式
    @Published var replaceChapterEndCard: Bool {
        didSet {
            guard replaceChapterEndCard != oldValue else { return }
            handleContentCustomizationChange()
        }
    }
    /// 翻页模式下是否使用原生液态玻璃（UIGlassEffect）渲染热评与章末卡片；上下滚动模式不启用
    @Published var useLiquidGlassCommentCards: Bool {
        didSet {
            guard useLiquidGlassCommentCards != oldValue else { return }
            handleContentCustomizationChange()
        }
    }
    /// 当前选中的自定义段评气泡样式
    @Published var commentBubbleStyle: CommentBubbleStyle {
        didSet {
            guard commentBubbleStyle != oldValue else { return }
            handleContentCustomizationChange()
        }
    }
    /// 用户创建的自定义气泡列表（仅 SVG / 图片）
    @Published var customBubbleStyles: [CommentBubbleStyle] {
        didSet {
            guard customBubbleStyles != oldValue else { return }
            save()
        }
    }
    /// 跳过气泡/卡片替换的书源 URL 集合（对指定书源原样保留其 SVG）
    @Published var commentReplacementExcludedSourceUrls: Set<String> {
        didSet {
            guard commentReplacementExcludedSourceUrls != oldValue else { return }
            handleContentCustomizationChange()
        }
    }

    func commentReplacementOptions(forSourceUrl sourceUrl: String?) -> CommentPresentationClassifier.ReplacementOptions {
        if let sourceUrl, !sourceUrl.isEmpty, commentReplacementExcludedSourceUrls.contains(sourceUrl) {
            return .init(replaceInlineBubble: false, replaceHotReview: false, replaceChapterEnd: false)
        }
        return .init(
            replaceInlineBubble: replaceParagraphCommentBubble,
            replaceHotReview: replaceHotReviewCard,
            replaceChapterEnd: replaceChapterEndCard
        )
    }

    func setCommentReplacementExcluded(_ excluded: Bool, forSourceUrl sourceUrl: String) {
        guard !sourceUrl.isEmpty else { return }
        if excluded {
            commentReplacementExcludedSourceUrls.insert(sourceUrl)
        } else {
            commentReplacementExcludedSourceUrls.remove(sourceUrl)
        }
    }
    /// 是否启用上滑退出阅读手势（默认开启）
    @Published var swipeUpToDismissEnabled: Bool {
        didSet { save() }
    }

    struct ChapterTitlePreset: Codable, Identifiable, Equatable {
        var id: UUID = UUID()
        var name: String
        var template: String
        var darkTemplate: String?
        var height: CGFloat = 120  // 保留字段兼容旧数据，不再使用
        var useCustomFont: Bool = false
        var lightConfig: ChapterTitleConfig?
        var darkConfig: ChapterTitleConfig?

        init(
            id: UUID = UUID(),
            name: String,
            template: String,
            darkTemplate: String? = nil,
            height: CGFloat = 120,
            useCustomFont: Bool = false,
            lightConfig: ChapterTitleConfig? = nil,
            darkConfig: ChapterTitleConfig? = nil
        ) {
            self.id = id
            self.name = name
            self.template = template
            self.darkTemplate = darkTemplate
            self.height = height
            self.useCustomFont = useCustomFont
            self.lightConfig = lightConfig
            self.darkConfig = darkConfig
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case template
            case darkTemplate
            case height
            case useCustomFont
            case lightConfig
            case darkConfig
            case config
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            name = try container.decode(String.self, forKey: .name)
            template = try container.decode(String.self, forKey: .template)
            darkTemplate = try container.decodeIfPresent(String.self, forKey: .darkTemplate)
            height = try container.decodeIfPresent(CGFloat.self, forKey: .height) ?? 120
            useCustomFont = try container.decodeIfPresent(Bool.self, forKey: .useCustomFont) ?? false
            let singleConfig = try container.decodeIfPresent(ChapterTitleConfig.self, forKey: .config)
            lightConfig = try container.decodeIfPresent(ChapterTitleConfig.self, forKey: .lightConfig) ?? singleConfig
            darkConfig = try container.decodeIfPresent(ChapterTitleConfig.self, forKey: .darkConfig) ?? lightConfig
            if darkTemplate == nil {
                darkTemplate = darkConfig?.htmlTemplate ?? lightConfig?.htmlTemplate
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(template, forKey: .template)
            try container.encodeIfPresent(darkTemplate, forKey: .darkTemplate)
            try container.encode(height, forKey: .height)
            try container.encode(useCustomFont, forKey: .useCustomFont)
            try container.encodeIfPresent(lightConfig, forKey: .lightConfig)
            try container.encodeIfPresent(darkConfig, forKey: .darkConfig)
        }
    }
    
    // MARK: - 布局配置
    @Published var chapterTitleConfig: ChapterTitleConfig {
        didSet { save(); markNeedsRepagination() }
    }
    @Published var darkChapterTitleConfig: ChapterTitleConfig {
        didSet { save(); markNeedsRepagination() }
    }
    var activeChapterTitleConfig: ChapterTitleConfig {
        get {
            let config: ChapterTitleConfig
            if isDarkMode {
                config = Self.mergingDarkChapterTitleConfig(
                    light: chapterTitleConfig,
                    dark: darkChapterTitleConfig
                )
            } else {
                config = chapterTitleConfig
            }

            return config
        }
        set {
            if isDarkMode {
                darkChapterTitleConfig = newValue
            } else {
                chapterTitleConfig = newValue
            }
        }
    }

    static func mergingDarkChapterTitleConfig(light: ChapterTitleConfig, dark: ChapterTitleConfig) -> ChapterTitleConfig {
        var merged = light
        merged.topSpacing = dark.topSpacing
        merged.bottomSpacing = dark.bottomSpacing
        merged.htmlTemplate = dark.htmlTemplate
        merged.useCustomFont = dark.useCustomFont
        merged.htmlHeight = dark.htmlHeight
        merged.showChapterName = dark.showChapterName
        merged.chapterNumberRegex = dark.chapterNumberRegex
        merged.chapterNumberFont = dark.chapterNumberFont
        merged.chapterNameFont = dark.chapterNameFont
        merged.designerProjectJSON = dark.designerProjectJSON
        merged.assetIds = dark.assetIds
        return merged
    }

    static func loadStoredChapterTitleConfigs(from defaults: UserDefaults) -> (light: ChapterTitleConfig, dark: ChapterTitleConfig) {
        let light: ChapterTitleConfig
        if let titleData = defaults.data(forKey: "chapterTitleConfig"),
           let config = try? JSONDecoder().decode(ChapterTitleConfig.self, from: titleData) {
            light = config
        } else {
            light = ChapterTitleConfig.default
        }

        let dark: ChapterTitleConfig
        if let darkTitleData = defaults.data(forKey: "chapterTitleConfigDark"),
           let config = try? JSONDecoder().decode(ChapterTitleConfig.self, from: darkTitleData) {
            dark = config
        } else {
            dark = light
        }

        return (light, dark)
    }

    @Published var chapterTitleCustomPresets: [ChapterTitlePreset] {
        didSet { save() }
    }
    /// 自由定位的布局 widgets（替代页眉/页脚概念）
    @Published var layoutWidgets: [LayoutWidget] {
        didSet {
            pendingLayoutTemplate = nil
            save()
        }
    }
    private var widgetLayoutMetrics: ReaderWidgetLayoutMetrics?
    private var pendingLayoutTemplate: ReaderLayoutTemplate?
    /// 页面信息组件是否使用自定义字体（跟随正文字体）
    @Published var widgetUseCustomFont: Bool {
        didSet { save() }
    }
    /// 阅读界面 UI（目录、设置、搜索、菜单栏）跟随外观主题字体（true）还是阅读字体（false）
    @Published var readerUIFollowAppFont: Bool {
        didSet { save() }
    }
    @Published var layoutTemplate: ReaderLayoutTemplate {
        didSet {
            if oldValue != layoutTemplate && layoutTemplate != .custom {
                applyLayoutTemplate(layoutTemplate)
            }
            save()
        }
    }
    
    // MARK: - 顶部间距设置（适配不同设备）
    @Published var topInsetExtra: CGFloat {
        didSet { save(); markNeedsRepagination() }
    }
    @Published var bottomInsetExtra: CGFloat {
        didSet { save(); markNeedsRepagination() }
    }
    
    enum PageMode: String, CaseIterable, Codable {
        case pageCurl = "仿真"
        case slide = "滑动"
        case verticalSlide = "上下滑动"
        case horizontalScroll = "平移"
        case none = "无动画"
        case verticalScroll = "上下滚动"
    }

    enum DoublePageMode: String, CaseIterable, Codable {
        case automatic
        case off

        var title: String {
            switch self {
            case .automatic: return "自动"
            case .off: return "关闭"
            }
        }
    }

    // MARK: - 预设主题
    static let themes: [(name: String, text: Color, bg: Color)] = [
        ("默认", .black, .white),
        ("护眼", Color(hex: "333333"), Color(hex: "C7EDCC")),
        ("羊皮纸", Color(hex: "5C4B3A"), Color(hex: "F5E6C8"))
    ]

    private enum StorageKeys {
        static let layoutWidgets = "layoutWidgetsV2"
    }
    
    private let defaults = UserDefaults.standard
    private var screenAwakeExpirationTask: Task<Void, Never>?
    private var isReloading = false
    
    private convenience init() {
        self.init(applySideEffects: true)
    }

    private init(applySideEffects: Bool) {
        readerBackgroundImageEnabled = false

        defaults.register(defaults: [
            Self.paragraphCommentBrowserPresentationStorageKey: ParagraphCommentBrowserPresentation.halfScreen.rawValue,
            Self.paragraphCommentBrowserEdgeSwipeStorageKey: true,
            Self.replaceParagraphCommentBubbleStorageKey: true,
            Self.replaceHotReviewCardStorageKey: true,
            Self.replaceChapterEndCardStorageKey: true,
            Self.useLiquidGlassCommentCardsStorageKey: true,
        ])

        // 加载保存的设置
        fontSize = defaults.double(forKey: "fontSize") == 0 ? 18 : defaults.double(forKey: "fontSize")
        fontFamily = defaults.string(forKey: "fontFamily") ?? "System"
        // fontWeight: 优先读取新 key，回退兼容旧 isBold
        if defaults.object(forKey: "fontWeight") != nil {
            fontWeight = min(max(defaults.double(forKey: "fontWeight"), -0.8), 0.62)
        } else {
            fontWeight = defaults.bool(forKey: "isBold") ? UIFont.Weight.medium.rawValue : UIFont.Weight.regular.rawValue
        }
        lineSpacing = defaults.object(forKey: "lineSpacing") != nil ? min(max(defaults.double(forKey: "lineSpacing"), 0), 100) : 8
        paragraphSpacing = defaults.object(forKey: "paragraphSpacing") != nil ? min(max(defaults.double(forKey: "paragraphSpacing"), 0), 150) : 8
        let migratedPageMargin = defaults.object(forKey: "pageMargin") != nil ? min(max(defaults.double(forKey: "pageMargin"), 0), 120) : 16
        leftPageMargin = defaults.object(forKey: "leftPageMargin") != nil ? min(max(defaults.double(forKey: "leftPageMargin"), 0), 120) : migratedPageMargin
        rightPageMargin = defaults.object(forKey: "rightPageMargin") != nil ? min(max(defaults.double(forKey: "rightPageMargin"), 0), 120) : migratedPageMargin
        
        // 排版设置
        let storedIndent = defaults.integer(forKey: "textIndent")
        textIndent = defaults.object(forKey: "textIndent") != nil ? min(max(storedIndent, 0), 4) : 2
        letterSpacing = defaults.double(forKey: "letterSpacing")
        if let alignStr = defaults.string(forKey: "textAlignment"),
           let align = TextAlignmentMode(rawValue: alignStr) {
            textAlignment = align
        } else {
            textAlignment = .justified
        }
        paragraphSeparatorLines = min(max(defaults.integer(forKey: "paragraphSeparatorLines"), 0), 3)
        textUnderlineEnabled = defaults.object(forKey: "textUnderlineEnabled") as? Bool ?? false
        let storedUnderlineWeight: TextUnderlineWeight
        if let rawValue = defaults.string(forKey: "textUnderlineWeight"),
           let storedValue = TextUnderlineWeight(rawValue: rawValue) {
            storedUnderlineWeight = storedValue
        } else {
            storedUnderlineWeight = .thin
        }
        if defaults.object(forKey: "textUnderlineThicknessPt") != nil {
            textUnderlineThicknessPt = Self.clampedTextUnderlineThicknessPt(defaults.double(forKey: "textUnderlineThicknessPt"))
        } else {
            textUnderlineThicknessPt = Self.defaultTextUnderlineThicknessPt(for: storedUnderlineWeight)
        }
        if defaults.object(forKey: "textUnderlineOffsetPt") != nil {
            textUnderlineOffsetPt = Self.clampedTextUnderlineOffsetPt(defaults.double(forKey: "textUnderlineOffsetPt"))
        } else {
            textUnderlineOffsetPt = 0
        }
        if let rawValue = defaults.string(forKey: "textUnderlinePattern"),
           let storedValue = TextUnderlinePattern(rawValue: rawValue) {
            textUnderlinePattern = storedValue
        } else {
            textUnderlinePattern = .solid
        }
        if let rawValue = defaults.string(forKey: "textUnderlineMode"),
           let storedValue = TextUnderlineMode(rawValue: rawValue) {
            textUnderlineMode = storedValue
        } else {
            textUnderlineMode = .fullLine
        }

        if let textColorHex = defaults.string(forKey: "textColor") {
            textColor = Color(hex: textColorHex)
        } else {
            textColor = .black
        }
        
        if let bgColorHex = defaults.string(forKey: "backgroundColor") {
            backgroundColor = Color(hex: bgColorHex)
        } else {
            backgroundColor = .white
        }
        
        if let hex = defaults.string(forKey: "ttsHighlightColorLight") {
            ttsHighlightColorLight = Color(hex: hex)
        } else {
            ttsHighlightColorLight = Color(hex: "#FF6600")
        }
        if let hex = defaults.string(forKey: "ttsHighlightColorDark") {
            ttsHighlightColorDark = Color(hex: hex)
        } else {
            ttsHighlightColorDark = Color(hex: "#FF9933")
        }

        let underlineUsesTextColor = defaults.object(forKey: "textUnderlineUsesTextColor") as? Bool ?? true
        if underlineUsesTextColor {
            textUnderlineColorHex = nil
        } else {
            textUnderlineColorHex = defaults.string(forKey: "textUnderlineColorHex")
        }
        
        let loadedBackgroundImage = defaults.string(forKey: "backgroundImage")
        backgroundImage = loadedBackgroundImage
        if defaults.object(forKey: Self.readerBackgroundImageEnabledStorageKey) != nil {
            readerBackgroundImageEnabled = defaults.bool(forKey: Self.readerBackgroundImageEnabledStorageKey)
        } else {
            readerBackgroundImageEnabled = loadedBackgroundImage?.isEmpty == false
        }
        
        pageMode = Self.loadPageMode(from: defaults)
        doublePageMode = Self.loadDoublePageMode(from: defaults)
        pageCurlSingleSided = defaults.object(forKey: "pageCurlSingleSided") as? Bool ?? false
        pageCurlBackTextEnabled = defaults.object(forKey: "pageCurlBackTextEnabled") as? Bool ?? true
        if defaults.object(forKey: "pageCurlBackSampling") != nil,
           let sampling = PageCurlBackSampling(rawValue: defaults.double(forKey: "pageCurlBackSampling")) {
            pageCurlBackSampling = sampling
        } else {
            pageCurlBackSampling = .standard
        }

        volumeButtonPageTurnEnabled = Self.loadVolumeButtonPageTurnEnabled(from: defaults)
        fullScreenTap = defaults.bool(forKey: "fullScreenTap")
        verticalScrollFullScreen = defaults.object(forKey: "verticalScrollFullScreen") != nil ? defaults.bool(forKey: "verticalScrollFullScreen") : true
        
        isSimplifiedChinese = defaults.bool(forKey: "isSimplifiedChinese")
        brightness = defaults.double(forKey: "brightness") == 0 ? Double((UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.brightness ?? 0.5) : defaults.double(forKey: "brightness")
        screenAwakeOption = Self.loadScreenAwakeOption(from: defaults)
        showStatusBar = defaults.bool(forKey: "showStatusBar")
        readerBottomToolbarStyle = defaults.string(forKey: Self.readerBottomToolbarStyleStorageKey)
            .flatMap(ReaderBottomToolbarStyle.init(rawValue:)) ?? .classic2
        if let data = AppDatabase.shared.getBlob(key: AppDatabase.BlobKey.highlightLibrary),
           let library = try? JSONDecoder().decode(HighlightLibrary.self, from: data) {
            highlightLibrary = library.mergedWithBuiltins()
        } else {
            highlightLibrary = .builtin
        }

        // 并发线程数（全局：搜索 + 解析，最大32，默认16）
        let storedThreadCount = defaults.integer(forKey: "searchThreadCount")
        let rawThreadCount = storedThreadCount == 0 ? 16 : storedThreadCount
        threadCount = min(max(rawThreadCount, 1), 32)

        // 解析超时（默认 15 秒，范围 5–60）
        let storedTimeout = defaults.double(forKey: "parsingTimeout")
        parsingTimeout = storedTimeout > 0 ? min(max(storedTimeout, 5), 60) : 15.0
        searchByGroup = defaults.bool(forKey: "searchByGroup")
        exactSearch = defaults.bool(forKey: "exactSearch")
        let storedMaxPages = defaults.integer(forKey: "searchMaxPages")
        searchMaxPages = storedMaxPages == 0 ? 3 : min(max(storedMaxPages, 1), 10)
        customUserAgent = defaults.string(forKey: "customUserAgent") ?? ""
        
        // 阅读缓存设置
        if defaults.object(forKey: "chapterPreloadCount") != nil {
            chapterPreloadCount = max(0, defaults.integer(forKey: "chapterPreloadCount"))
        } else {
            chapterPreloadCount = 2
        }
        
        // 功能开关
        showReviewButton = defaults.object(forKey: "showReviewButton") as? Bool ?? true
        showStatisticsTab = defaults.object(forKey: "showStatisticsTab") as? Bool ?? true
        exploreUsesFeedLayout = defaults.object(forKey: "exploreUsesFeedLayout") as? Bool ?? true
        exploreHomeUsesGrid = defaults.object(forKey: "exploreHomeUsesGrid") as? Bool ?? false
        exploreHomeGridColumns = (defaults.object(forKey: "exploreHomeGridColumns") as? Int).map { min(max($0, 2), 5) } ?? 3
        exploreHomeUsesDefaultCover = defaults.object(forKey: "exploreHomeUsesDefaultCover") as? Bool ?? false
        exploreFeedPrefetchCount = (defaults.object(forKey: "exploreFeedPrefetchCount") as? Int).map { min(max($0, 2), 10) } ?? 5
        exploreFeedRankCount = (defaults.object(forKey: "exploreFeedRankCount") as? Int).map { min(max($0, 2), 10) } ?? 4
        exploreFeedTrackCount = (defaults.object(forKey: "exploreFeedTrackCount") as? Int).map { min(max($0, 4), 20) } ?? 8
        exploreCoverMaxConcurrent = (defaults.object(forKey: "exploreCoverMaxConcurrent") as? Int).map { min(max($0, 2), 12) } ?? 6
        exploreSectionRankingMode = (defaults.string(forKey: "exploreSectionRankingMode")).flatMap(ExploreSectionRankingMode.init(rawValue:)) ?? .keyword
        exploreRankKeywords = (defaults.array(forKey: "exploreRankKeywords") as? [String]) ?? ReadingSettings.defaultExploreRankKeywords
        exploreAlternateRankedCount = (defaults.object(forKey: "exploreAlternateRankedCount") as? Int).map { min(max($0, 1), 10) } ?? 1
        exploreAlternateCoverCount = (defaults.object(forKey: "exploreAlternateCoverCount") as? Int).map { min(max($0, 1), 10) } ?? 1
        exploreCacheTTLOption = (defaults.string(forKey: "exploreCacheTTLOption")).flatMap(ExploreCacheTTLOption.init(rawValue:)) ?? .threeDays
        exploreLaunchSourceUrl = defaults.string(forKey: "exploreLaunchSourceUrl") ?? ""
        paragraphCommentBrowserDefaultPresentation = defaults.string(forKey: Self.paragraphCommentBrowserPresentationStorageKey)
            .flatMap(ParagraphCommentBrowserPresentation.init(rawValue:)) ?? .halfScreen
        paragraphCommentBrowserEdgeSwipeDismissEnabled = defaults.bool(forKey: Self.paragraphCommentBrowserEdgeSwipeStorageKey)
        commentHapticEnabled = defaults.object(forKey: "commentHapticEnabled") as? Bool ?? true
        replaceParagraphCommentBubble = defaults.object(forKey: Self.replaceParagraphCommentBubbleStorageKey) as? Bool ?? true
        replaceHotReviewCard = defaults.object(forKey: Self.replaceHotReviewCardStorageKey) as? Bool ?? true
        replaceChapterEndCard = defaults.object(forKey: Self.replaceChapterEndCardStorageKey) as? Bool ?? true
        useLiquidGlassCommentCards = defaults.object(forKey: Self.useLiquidGlassCommentCardsStorageKey) as? Bool ?? true
        if let bubbleData = defaults.data(forKey: Self.commentBubbleStyleStorageKey),
           let decoded = try? JSONDecoder().decode(CommentBubbleStyle.self, from: bubbleData) {
            commentBubbleStyle = decoded
        } else {
            commentBubbleStyle = .default
        }
        if let customData = defaults.data(forKey: Self.customBubbleStylesStorageKey),
           let decoded = try? JSONDecoder().decode([CommentBubbleStyle].self, from: customData) {
            customBubbleStyles = decoded
        } else {
            customBubbleStyles = []
        }
        commentReplacementExcludedSourceUrls = Set(defaults.stringArray(forKey: Self.commentReplacementExcludedSourcesStorageKey) ?? [])
        swipeUpToDismissEnabled = defaults.object(forKey: "swipeUpToDismissEnabled") as? Bool ?? false

        // 漫画阅读模式
        if let modeStr = defaults.string(forKey: "mangaReadingMode"),
           let mode = MangaReadingMode(rawValue: modeStr) {
            mangaReadingMode = mode
        } else {
            mangaReadingMode = .paged
        }
        
        // 布局配置
        let loadedChapterTitleConfigs = Self.loadStoredChapterTitleConfigs(from: defaults)
        chapterTitleConfig = loadedChapterTitleConfigs.light
        darkChapterTitleConfig = loadedChapterTitleConfigs.dark

        if let titlePresetData = defaults.data(forKey: "chapterTitleCustomPresets"),
           let presets = try? JSONDecoder().decode([ChapterTitlePreset].self, from: titlePresetData) {
            chapterTitleCustomPresets = presets
        } else {
            chapterTitleCustomPresets = []
        }
        
        // 自由布局 widgets
        if let widgetsData = defaults.data(forKey: StorageKeys.layoutWidgets),
           let widgets = try? JSONDecoder().decode([LayoutWidget].self, from: widgetsData) {
            layoutWidgets = widgets
        } else {
            layoutWidgets = []
            pendingLayoutTemplate = .classic
        }
        
        widgetUseCustomFont = defaults.bool(forKey: "widgetUseCustomFont")
        readerUIFollowAppFont = defaults.object(forKey: "readerUIFollowAppFont") as? Bool ?? true
        
        if let templateStr = defaults.string(forKey: "layoutTemplate"),
           let template = ReaderLayoutTemplate(rawValue: templateStr) {
            layoutTemplate = template
        } else {
            layoutTemplate = .classic
        }
        
        // 默认上下边距 0%（0% = 安全区边缘）
        topInsetExtra = defaults.double(forKey: "topInsetExtra")
        bottomInsetExtra = defaults.double(forKey: "bottomInsetExtra")

        // 放弃旧页脚组件存档，后续仅使用新键。
        defaults.removeObject(forKey: "layoutWidgets")

        if pendingLayoutTemplate != nil {
            pendingLayoutTemplate = layoutTemplate
        }

        // 初始化赋值不会触发 didSet，这里补一次系统 idle timer 同步。
        if applySideEffects {
            applyScreenAwakeSetting()
        }

        // 初始化 isDarkMode 追踪（用于 backgroundColor.didSet 检测切换）
        _lastIsDark = isDarkMode
        lastCustomizationAppearanceIsDark = isDarkMode
    }

    /// 备份恢复写入 UserDefaults 后热重载全部阅读设置，不触发防抖回写。
    func reloadFromDefaults() {
        saveTask?.cancel()
        saveTask = nil
        let loaded = ReadingSettings(applySideEffects: false)

        isReloading = true
        beginAppearanceBatch()
        beginRepaginationBatch()
        defer {
            isReloading = false
            _invalidateFontCaches()
            ChapterTitleSnapshotService.shared.clearCache()
            ChapterTitleHeightCache.shared.clear()
            markNeedsRepagination()
            markAppearanceChanged()
            endRepaginationBatch()
            endAppearanceBatch()
            applyScreenAwakeSetting()
            LegadoIO.setThreadCount(threadCount)
            LegadoCoreEngineRuntime.pushRuntimeConfigIfBooted()
        }

        fontSize = loaded.fontSize
        fontFamily = loaded.fontFamily
        fontWeight = loaded.fontWeight
        lineSpacing = loaded.lineSpacing
        paragraphSpacing = loaded.paragraphSpacing
        leftPageMargin = loaded.leftPageMargin
        rightPageMargin = loaded.rightPageMargin
        textIndent = loaded.textIndent
        letterSpacing = loaded.letterSpacing
        textAlignment = loaded.textAlignment
        paragraphSeparatorLines = loaded.paragraphSeparatorLines
        textUnderlineEnabled = loaded.textUnderlineEnabled
        textUnderlineThicknessPt = loaded.textUnderlineThicknessPt
        textUnderlineOffsetPt = loaded.textUnderlineOffsetPt
        textUnderlinePattern = loaded.textUnderlinePattern
        textUnderlineMode = loaded.textUnderlineMode
        textColor = loaded.textColor
        backgroundColor = loaded.backgroundColor
        ttsHighlightColorLight = loaded.ttsHighlightColorLight
        ttsHighlightColorDark = loaded.ttsHighlightColorDark
        textUnderlineColorHex = loaded.textUnderlineColorHex
        backgroundImage = loaded.backgroundImage
        readerBackgroundImageEnabled = loaded.readerBackgroundImageEnabled
        pageMode = loaded.pageMode
        doublePageMode = loaded.doublePageMode
        pageCurlSingleSided = loaded.pageCurlSingleSided
        pageCurlBackTextEnabled = loaded.pageCurlBackTextEnabled
        pageCurlBackSampling = loaded.pageCurlBackSampling
        volumeButtonPageTurnEnabled = loaded.volumeButtonPageTurnEnabled
        fullScreenTap = loaded.fullScreenTap
        verticalScrollFullScreen = loaded.verticalScrollFullScreen
        isSimplifiedChinese = loaded.isSimplifiedChinese
        brightness = loaded.brightness
        screenAwakeOption = loaded.screenAwakeOption
        showStatusBar = loaded.showStatusBar
        readerBottomToolbarStyle = loaded.readerBottomToolbarStyle
        highlightLibrary = loaded.highlightLibrary
        threadCount = loaded.threadCount
        parsingTimeout = loaded.parsingTimeout
        searchByGroup = loaded.searchByGroup
        exactSearch = loaded.exactSearch
        searchMaxPages = loaded.searchMaxPages
        customUserAgent = loaded.customUserAgent
        chapterPreloadCount = loaded.chapterPreloadCount
        showReviewButton = loaded.showReviewButton
        showStatisticsTab = loaded.showStatisticsTab
        exploreUsesFeedLayout = loaded.exploreUsesFeedLayout
        exploreHomeUsesGrid = loaded.exploreHomeUsesGrid
        exploreHomeGridColumns = loaded.exploreHomeGridColumns
        exploreHomeUsesDefaultCover = loaded.exploreHomeUsesDefaultCover
        exploreFeedPrefetchCount = loaded.exploreFeedPrefetchCount
        exploreFeedRankCount = loaded.exploreFeedRankCount
        exploreFeedTrackCount = loaded.exploreFeedTrackCount
        exploreCoverMaxConcurrent = loaded.exploreCoverMaxConcurrent
        exploreSectionRankingMode = loaded.exploreSectionRankingMode
        exploreRankKeywords = loaded.exploreRankKeywords
        exploreAlternateRankedCount = loaded.exploreAlternateRankedCount
        exploreAlternateCoverCount = loaded.exploreAlternateCoverCount
        exploreCacheTTLOption = loaded.exploreCacheTTLOption
        exploreLaunchSourceUrl = loaded.exploreLaunchSourceUrl
        paragraphCommentBrowserDefaultPresentation = loaded.paragraphCommentBrowserDefaultPresentation
        paragraphCommentBrowserEdgeSwipeDismissEnabled = loaded.paragraphCommentBrowserEdgeSwipeDismissEnabled
        commentHapticEnabled = loaded.commentHapticEnabled
        replaceParagraphCommentBubble = loaded.replaceParagraphCommentBubble
        replaceHotReviewCard = loaded.replaceHotReviewCard
        replaceChapterEndCard = loaded.replaceChapterEndCard
        useLiquidGlassCommentCards = loaded.useLiquidGlassCommentCards
        commentBubbleStyle = loaded.commentBubbleStyle
        customBubbleStyles = loaded.customBubbleStyles
        commentReplacementExcludedSourceUrls = loaded.commentReplacementExcludedSourceUrls
        swipeUpToDismissEnabled = loaded.swipeUpToDismissEnabled
        mangaReadingMode = loaded.mangaReadingMode
        chapterTitleConfig = loaded.chapterTitleConfig
        darkChapterTitleConfig = loaded.darkChapterTitleConfig
        chapterTitleCustomPresets = loaded.chapterTitleCustomPresets
        layoutWidgets = loaded.layoutWidgets
        pendingLayoutTemplate = loaded.pendingLayoutTemplate
        widgetUseCustomFont = loaded.widgetUseCustomFont
        readerUIFollowAppFont = loaded.readerUIFollowAppFont
        layoutTemplate = loaded.layoutTemplate
        topInsetExtra = loaded.topInsetExtra
        bottomInsetExtra = loaded.bottomInsetExtra
        _lastIsDark = isDarkMode
        lastCustomizationAppearanceIsDark = isDarkMode
    }

    static func loadScreenAwakeOption(from defaults: UserDefaults) -> ScreenAwakeOption {
        if let rawValue = defaults.string(forKey: screenAwakeOptionStorageKey),
           let option = ScreenAwakeOption(rawValue: rawValue) {
            return option
        }

        return .system
    }

    static func loadVolumeButtonPageTurnEnabled(from defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: volumeButtonPageTurnEnabledStorageKey)
    }

    static func loadPageMode(from defaults: UserDefaults) -> PageMode {
        defaults.string(forKey: "pageMode").flatMap(PageMode.init(rawValue:)) ?? .pageCurl
    }

    static func loadDoublePageMode(from defaults: UserDefaults) -> DoublePageMode {
        if let rawValue = defaults.string(forKey: doublePageModeStorageKey),
           let mode = DoublePageMode(rawValue: rawValue) {
            return mode
        }

        return .automatic
    }

    func refreshScreenAwakeSettingForActiveApp() {
        applyScreenAwakeSetting()
    }

    func suspendScreenAwakeSettingForInactiveApp() {
        screenAwakeExpirationTask?.cancel()
        screenAwakeExpirationTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func applyScreenAwakeSetting() {
        screenAwakeExpirationTask?.cancel()
        screenAwakeExpirationTask = nil

        guard screenAwakeOption != .system else {
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }

        UIApplication.shared.isIdleTimerDisabled = true

        guard let duration = screenAwakeOption.duration else { return }
        screenAwakeExpirationTask = Task { @MainActor [weak self] in
            do {
                try await RuntimeSleep.sleep(for: duration)
            } catch {
                return
            }

            guard !Task.isCancelled else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            self?.screenAwakeExpirationTask = nil
        }
    }
    
    // MARK: - 防抖保存（避免拖动 Slider 等高频操作时每次都全量写入 UserDefaults）
    
    private var saveTask: Task<Void, Never>?
    
    private func save() {
        guard !isReloading else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await RuntimeSleep.sleep(for: .seconds(0.3))
            guard !Task.isCancelled, let self else { return }
            self.performSave()
        }
    }

    func flushPendingSave() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        performSave()
    }
    
    private func performSave() {
        guard Self.canWritePersistentDefaults else {
            Logger.warning("受保护数据不可用，跳过阅读设置保存，避免默认值覆盖已保存设置", module: .general)
            return
        }

        defaults.set(fontSize, forKey: "fontSize")
        defaults.set(fontFamily, forKey: "fontFamily")
        defaults.set(fontWeight, forKey: "fontWeight")
        defaults.set(isBold, forKey: "isBold") // 兼容旧版
        defaults.set(lineSpacing, forKey: "lineSpacing")
        defaults.set(paragraphSpacing, forKey: "paragraphSpacing")
        defaults.set(leftPageMargin, forKey: "leftPageMargin")
        defaults.set(rightPageMargin, forKey: "rightPageMargin")
        defaults.set(textIndent, forKey: "textIndent")
        defaults.set(letterSpacing, forKey: "letterSpacing")
        defaults.set(textAlignment.rawValue, forKey: "textAlignment")
        defaults.set(paragraphSeparatorLines, forKey: "paragraphSeparatorLines")
        defaults.set(textUnderlineEnabled, forKey: "textUnderlineEnabled")
        defaults.set(textUnderlineThicknessPt, forKey: "textUnderlineThicknessPt")
        defaults.set(textUnderlineOffsetPt, forKey: "textUnderlineOffsetPt")
        defaults.set(textUnderlinePattern.rawValue, forKey: "textUnderlinePattern")
        defaults.set(textUnderlineMode.rawValue, forKey: "textUnderlineMode")
        defaults.set(textUnderlineUsesTextColor, forKey: "textUnderlineUsesTextColor")
        defaults.set(textUnderlineColorHex, forKey: "textUnderlineColorHex")

        defaults.set(textColor.toHex(), forKey: "textColor")
        defaults.set(backgroundColor.toHex(), forKey: "backgroundColor")
        defaults.set(ttsHighlightColorLight.toHex(), forKey: "ttsHighlightColorLight")
        defaults.set(ttsHighlightColorDark.toHex(), forKey: "ttsHighlightColorDark")
        defaults.set(backgroundImage, forKey: "backgroundImage")
        defaults.set(readerBackgroundImageEnabled, forKey: Self.readerBackgroundImageEnabledStorageKey)
        defaults.set(pageMode.rawValue, forKey: "pageMode")
        defaults.set(doublePageMode.rawValue, forKey: Self.doublePageModeStorageKey)
        defaults.set(pageCurlSingleSided, forKey: "pageCurlSingleSided")
        defaults.set(pageCurlBackTextEnabled, forKey: "pageCurlBackTextEnabled")
        defaults.set(pageCurlBackSampling.rawValue, forKey: "pageCurlBackSampling")
        defaults.set(volumeButtonPageTurnEnabled, forKey: Self.volumeButtonPageTurnEnabledStorageKey)
        defaults.set(fullScreenTap, forKey: "fullScreenTap")
        defaults.set(verticalScrollFullScreen, forKey: "verticalScrollFullScreen")
        defaults.set(isSimplifiedChinese, forKey: "isSimplifiedChinese")
        defaults.set(brightness, forKey: "brightness")
        defaults.set(screenAwakeOption.rawValue, forKey: Self.screenAwakeOptionStorageKey)
        defaults.set(showStatusBar, forKey: "showStatusBar")
        defaults.set(readerBottomToolbarStyle.rawValue, forKey: Self.readerBottomToolbarStyleStorageKey)
        if let data = try? JSONEncoder().encode(highlightLibrary) {
            try? AppDatabase.shared.setBlob(key: AppDatabase.BlobKey.highlightLibrary, data: data)
        }
        defaults.set(min(max(threadCount, 1), 32), forKey: "searchThreadCount")
        defaults.set(min(max(parsingTimeout, 5), 60), forKey: "parsingTimeout")
        defaults.set(searchByGroup, forKey: "searchByGroup")
        defaults.set(exactSearch, forKey: "exactSearch")
        defaults.set(min(max(searchMaxPages, 1), 10), forKey: "searchMaxPages")
        defaults.set(customUserAgent, forKey: "customUserAgent")
        LegadoCoreEngineRuntime.pushRuntimeConfigIfBooted()
        defaults.set(chapterPreloadCount, forKey: "chapterPreloadCount")
        defaults.set(showReviewButton, forKey: "showReviewButton")
        defaults.set(showStatisticsTab, forKey: "showStatisticsTab")
        defaults.set(exploreUsesFeedLayout, forKey: "exploreUsesFeedLayout")
        defaults.set(exploreHomeUsesGrid, forKey: "exploreHomeUsesGrid")
        defaults.set(exploreHomeGridColumns, forKey: "exploreHomeGridColumns")
        defaults.set(exploreHomeUsesDefaultCover, forKey: "exploreHomeUsesDefaultCover")
        defaults.set(exploreFeedPrefetchCount, forKey: "exploreFeedPrefetchCount")
        defaults.set(exploreFeedRankCount, forKey: "exploreFeedRankCount")
        defaults.set(exploreFeedTrackCount, forKey: "exploreFeedTrackCount")
        defaults.set(exploreCoverMaxConcurrent, forKey: "exploreCoverMaxConcurrent")
        defaults.set(exploreSectionRankingMode.rawValue, forKey: "exploreSectionRankingMode")
        defaults.set(exploreRankKeywords, forKey: "exploreRankKeywords")
        defaults.set(exploreAlternateRankedCount, forKey: "exploreAlternateRankedCount")
        defaults.set(exploreAlternateCoverCount, forKey: "exploreAlternateCoverCount")
        defaults.set(exploreCacheTTLOption.rawValue, forKey: "exploreCacheTTLOption")
        defaults.set(exploreLaunchSourceUrl, forKey: "exploreLaunchSourceUrl")
        defaults.set(paragraphCommentBrowserDefaultPresentation.rawValue, forKey: Self.paragraphCommentBrowserPresentationStorageKey)
        defaults.set(paragraphCommentBrowserEdgeSwipeDismissEnabled, forKey: Self.paragraphCommentBrowserEdgeSwipeStorageKey)
        defaults.set(commentHapticEnabled, forKey: "commentHapticEnabled")
        defaults.set(replaceParagraphCommentBubble, forKey: Self.replaceParagraphCommentBubbleStorageKey)
        defaults.set(replaceHotReviewCard, forKey: Self.replaceHotReviewCardStorageKey)
        defaults.set(replaceChapterEndCard, forKey: Self.replaceChapterEndCardStorageKey)
        defaults.set(useLiquidGlassCommentCards, forKey: Self.useLiquidGlassCommentCardsStorageKey)
        if let bubbleData = try? JSONEncoder().encode(commentBubbleStyle) {
            defaults.set(bubbleData, forKey: Self.commentBubbleStyleStorageKey)
        }
        if let customData = try? JSONEncoder().encode(customBubbleStyles) {
            defaults.set(customData, forKey: Self.customBubbleStylesStorageKey)
        }
        defaults.set(Array(commentReplacementExcludedSourceUrls).sorted(), forKey: Self.commentReplacementExcludedSourcesStorageKey)
        defaults.set(swipeUpToDismissEnabled, forKey: "swipeUpToDismissEnabled")
        defaults.set(mangaReadingMode.rawValue, forKey: "mangaReadingMode")
        
        // 保存布局配置
        if let titleData = try? JSONEncoder().encode(chapterTitleConfig) {
            defaults.set(titleData, forKey: "chapterTitleConfig")
        }
        if let darkTitleData = try? JSONEncoder().encode(darkChapterTitleConfig) {
            defaults.set(darkTitleData, forKey: "chapterTitleConfigDark")
        }
        if let titlePresetData = try? JSONEncoder().encode(chapterTitleCustomPresets) {
            defaults.set(titlePresetData, forKey: "chapterTitleCustomPresets")
        }
        if pendingLayoutTemplate == nil, let widgetsData = try? JSONEncoder().encode(layoutWidgets) {
            defaults.set(widgetsData, forKey: StorageKeys.layoutWidgets)
        }
        defaults.set(widgetUseCustomFont, forKey: "widgetUseCustomFont")
        defaults.set(readerUIFollowAppFont, forKey: "readerUIFollowAppFont")
        defaults.set(layoutTemplate.rawValue, forKey: "layoutTemplate")
        defaults.set(topInsetExtra, forKey: "topInsetExtra")
        defaults.set(bottomInsetExtra, forKey: "bottomInsetExtra")
        defaults.set(true, forKey: "readingSettings_hasPersistedSnapshot")
    }

    private static var canWritePersistentDefaults: Bool {
        AppRuntime.isRunningUnitTests || UIApplication.shared.isProtectedDataAvailable
    }

    private func markNeedsRepagination() {
        _invalidateContentStyleSignatureCache()
        if repaginationBatchDepth > 0 {
            repaginationNeedsFlush = true
            ReaderLayoutCalculator.invalidateLayoutCache()
            return
        }
        needsRepagination = true
    }

    private func beginRepaginationBatch() {
        repaginationBatchDepth += 1
    }

    private func endRepaginationBatch() {
        guard repaginationBatchDepth > 0 else { return }
        repaginationBatchDepth -= 1
        guard repaginationBatchDepth == 0, repaginationNeedsFlush else { return }
        repaginationNeedsFlush = false
        needsRepagination = true
    }

    private func markAppearanceChanged() {
        _invalidateContentStyleSignatureCache()
        if appearanceBatchDepth > 0 {
            appearanceVersionNeedsFlush = true
            return
        }
        appearanceVersion &+= 1
    }

    private func beginAppearanceBatch() {
        appearanceBatchDepth += 1
    }

    private func endAppearanceBatch() {
        guard appearanceBatchDepth > 0 else { return }
        appearanceBatchDepth -= 1
        guard appearanceBatchDepth == 0, appearanceVersionNeedsFlush else { return }
        appearanceVersionNeedsFlush = false
        appearanceVersion &+= 1
    }

    func performReaderThemeApplication(forceRepagination: Bool, _ updates: () -> Void) {
        beginAppearanceBatch()
        beginRepaginationBatch()
        defer {
            if forceRepagination {
                ChapterTitleSnapshotService.shared.clearCache()
                markNeedsRepagination()
            }
            endRepaginationBatch()
            endAppearanceBatch()
        }
        updates()
    }
    
    func applyTheme(index: Int) {
        guard index < Self.themes.count else { return }
        let theme = Self.themes[index]
        beginAppearanceBatch()
        defer { endAppearanceBatch() }
        textColor = theme.text
        backgroundColor = theme.bg
    }
    
    /// 只从实际承载组件的页面读取尺寸；未接入窗口时继续等待，不保存临时布局。
    @discardableResult
    func updateWidgetLayoutMetrics(from view: UIView) -> Bool {
        guard let metrics = ReaderWidgetLayoutMetrics(view: view) else { return false }
        widgetLayoutMetrics = metrics
        guard let template = pendingLayoutTemplate else { return false }
        applyLayoutTemplate(template)
        return true
    }

    /// 应用布局模板
    func applyLayoutTemplate(_ template: ReaderLayoutTemplate) {
        if let metrics = widgetLayoutMetrics {
            layoutWidgets = template.presetWidgets(
                screenHeight: metrics.height,
                safeTop: metrics.safeTop,
                safeBottom: metrics.safeBottom
            )
        } else {
            pendingLayoutTemplate = template
        }
    }
    
    /// 获取当前布局
    func getLayout(isFirstPage: Bool, screenBounds: CGRect? = nil, chapterTitle: String = "") throws -> ReaderLayoutCalculator.LayoutResult {
        return try ReaderLayoutCalculator.calculateLayout(
            isFirstPage: isFirstPage,
            chapterTitleConfig: activeChapterTitleConfig,
            leftPageMargin: leftPageMargin,
            rightPageMargin: rightPageMargin,
            topInsetExtra: topInsetExtra,
            bottomInsetExtra: bottomInsetExtra,
            screenBounds: screenBounds,
            chapterTitle: chapterTitle,
            fontFamily: fontFamily
        )
    }
    
    /// 获取内容区域尺寸（用于分页）
    func getContentAreaSize(isFirstPage: Bool, chapterTitle: String = "") throws -> CGSize {
        return try ReaderLayoutCalculator.getContentAreaSize(
            isFirstPage: isFirstPage,
            chapterTitleConfig: activeChapterTitleConfig,
            leftPageMargin: leftPageMargin,
            rightPageMargin: rightPageMargin,
            topInsetExtra: topInsetExtra,
            bottomInsetExtra: bottomInsetExtra,
            chapterTitle: chapterTitle,
            fontFamily: fontFamily
        )
    }

    /// 获取内容区域尺寸（使用指定屏幕尺寸，用于分页与渲染统一）
    func getContentAreaSize(isFirstPage: Bool, screenBounds: CGRect?, chapterTitle: String = "") throws -> CGSize {
        return try ReaderLayoutCalculator.getContentAreaSize(
            isFirstPage: isFirstPage,
            chapterTitleConfig: activeChapterTitleConfig,
            leftPageMargin: leftPageMargin,
            rightPageMargin: rightPageMargin,
            topInsetExtra: topInsetExtra,
            bottomInsetExtra: bottomInsetExtra,
            screenBounds: screenBounds,
            chapterTitle: chapterTitle,
            fontFamily: fontFamily
        )
    }
    
    // 日夜模式切换
    var isDarkMode: Bool {
        // 判断背景色亮度
        let uiColor = UIColor(backgroundColor)
        var white: CGFloat = 0
        uiColor.getWhite(&white, alpha: nil)
        return white < 0.5
    }
    
    var textFont: Font {
        if fontFamily == "System" {
            let fontName = Self.preferredReaderSystemFontName(
                weight: fontWeightUIKit,
                prefersSimplifiedChinese: isSimplifiedChinese
            )
            if UIFont(name: fontName, size: fontSize) != nil {
                return .custom(fontName, size: fontSize)
            }
            return .system(size: fontSize, weight: fontWeightSwiftUI)
        } else {
            let baseFont = Font.custom(fontFamily, size: fontSize)
            if fontWeight >= UIFont.Weight.semibold.rawValue {
                return baseFont.bold()
            }
            return baseFont
        }
    }
    
    var fontWeightUIKit: UIFont.Weight {
        UIFont.Weight(rawValue: fontWeight)
    }
    
    /// 自定义字体的描边宽度补偿（负值=加粗，仅加粗方向有效，系统字体不需要）
    var textStrokeWidth: CGFloat {
        guard fontFamily != "System" else { return 0 }
        guard fontWeight > 0 else { return 0 }
        // 加粗方向：fontWeight 0→0.62 映射到 strokeWidth 0→-5
        return -(fontWeight / 0.62) * 5.0
    }

    var textUnderlineUsesTextColor: Bool {
        textUnderlineColorHex == nil
    }

    var textUnderlineUIColor: UIColor {
        if let textUnderlineColorHex {
            return UIColor(Color(hex: textUnderlineColorHex))
        }
        return textUIColor
    }

    var textUnderlineStrokeWidth: CGFloat {
        textUnderlineThicknessPt
    }

    var textUnderlineOffset: CGFloat {
        textUnderlineOffsetPt
    }

    var textUnderlineDashPattern: [NSNumber]? {
        let unit = textUnderlineStrokeWidth
        switch textUnderlinePattern {
        case .solid:
            return nil
        case .dash:
            return [NSNumber(value: Double(unit * 6)), NSNumber(value: Double(unit * 4))]
        case .dot:
            return [NSNumber(value: Double(unit)), NSNumber(value: Double(unit * 3))]
        case .dashDot:
            return [NSNumber(value: Double(unit * 6)), NSNumber(value: Double(unit * 3)), NSNumber(value: Double(unit)), NSNumber(value: Double(unit * 3))]
        }
    }

    var textUnderlineUsesRoundLineCap: Bool {
        textUnderlinePattern == .dot
    }

    private static func clampedTextUnderlineThicknessPt(_ value: CGFloat) -> CGFloat {
        min(max((value * 2).rounded() / 2, 0.5), 6)
    }

    private static func clampedTextUnderlineOffsetPt(_ value: CGFloat) -> CGFloat {
        min(max((value * 2).rounded() / 2, 0), 24)
    }

    static func defaultTextUnderlineThicknessPt(for weight: TextUnderlineWeight) -> CGFloat {
        switch weight {
        case .thin:
            return 1
        case .thick:
            return 2
        }
    }
    
    var fontWeightSwiftUI: Font.Weight {
        let w = fontWeight
        if w <= UIFont.Weight.ultraLight.rawValue { return .ultraLight }
        if w <= UIFont.Weight.thin.rawValue { return .thin }
        if w <= UIFont.Weight.light.rawValue { return .light }
        if w <= UIFont.Weight.regular.rawValue { return .regular }
        if w <= UIFont.Weight.medium.rawValue { return .medium }
        if w <= UIFont.Weight.semibold.rawValue { return .semibold }
        if w <= UIFont.Weight.bold.rawValue { return .bold }
        if w <= UIFont.Weight.heavy.rawValue { return .heavy }
        return .black
    }
    
    // MARK: - UIFont 缓存（避免重复 UIFont(name:size:) 字体注册表查询）
    private var _cachedUIFont: UIFont?
    private var _cachedWidgetFonts: [CGFloat: UIFont] = [:]
    
    var uiFont: UIFont {
        if let cached = _cachedUIFont { return cached }
        let font = _computeUIFont()
        _cachedUIFont = font
        return font
    }

    static func preferredReaderSystemFontName(
        weight: UIFont.Weight,
        prefersSimplifiedChinese: Bool
    ) -> String {
        let prefix = prefersSimplifiedChinese ? "PingFangSC" : "PingFangTC"
        let suffix: String

        switch weight.rawValue {
        case ...UIFont.Weight.ultraLight.rawValue:
            suffix = "Ultralight"
        case ...UIFont.Weight.thin.rawValue:
            suffix = "Thin"
        case ...UIFont.Weight.light.rawValue:
            suffix = "Light"
        case ...UIFont.Weight.regular.rawValue:
            suffix = "Regular"
        case ...UIFont.Weight.medium.rawValue:
            suffix = "Medium"
        default:
            suffix = "Semibold"
        }

        return "\(prefix)-\(suffix)"
    }

    static func preferredReaderSystemUIFont(
        ofSize size: CGFloat,
        weight: UIFont.Weight,
        prefersSimplifiedChinese: Bool
    ) -> UIFont {
        let fontName = preferredReaderSystemFontName(
            weight: weight,
            prefersSimplifiedChinese: prefersSimplifiedChinese
        )
        if let font = UIFont(name: fontName, size: size) {
            return font
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }
    
    private func _computeUIFont() -> UIFont {
        let weight = fontWeightUIKit
        if fontFamily == "System" {
            return Self.preferredReaderSystemUIFont(
                ofSize: fontSize,
                weight: weight,
                prefersSimplifiedChinese: isSimplifiedChinese
            )
        } else {
            // 自定义字体：通过 family + weight descriptor 查找最匹配的字重变体
            if let customFont = UIFont(name: fontFamily, size: fontSize) {
                let familyName = customFont.familyName
                let descriptor = UIFontDescriptor(fontAttributes: [
                    .family: familyName,
                    .traits: [UIFontDescriptor.TraitKey.weight: weight]
                ])
                return UIFont(descriptor: descriptor, size: fontSize)
            }
            // 字体不可用（可能已被删除），回退到系统字体
            Logger.warning("字体 '\(fontFamily)' 不可用，回退到系统字体", module: .general)
            fontFamily = "System"
            return Self.preferredReaderSystemUIFont(
                ofSize: fontSize,
                weight: weight,
                prefersSimplifiedChinese: isSimplifiedChinese
            )
        }
    }
    
    /// 获取页面信息组件的 UIFont（根据 widgetUseCustomFont 决定使用系统字体还是自定义字体）
    func widgetFont(size: CGFloat) -> UIFont {
        if let cached = _cachedWidgetFonts[size] { return cached }
        let font: UIFont
        if widgetUseCustomFont && fontFamily != "System" {
            font = UIFont(name: fontFamily, size: size) ?? UIFont.systemFont(ofSize: size)
        } else {
            font = UIFont.systemFont(ofSize: size)
        }
        _cachedWidgetFonts[size] = font
        return font
    }
}

// MARK: - Color扩展

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
    
    func toHex() -> String {
        let uiColor = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
