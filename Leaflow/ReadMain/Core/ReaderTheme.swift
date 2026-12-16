import Combine
import SwiftUI
import Foundation
import UIKit

// MARK: - 阅读主题模型

struct ReaderTheme: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var textColorHex: String
    var backgroundColorHex: String
    var backgroundImageName: String?  // nil = 纯色背景
    var isDark: Bool  // 标记是否为深色主题
    var isBuiltIn: Bool  // 内置主题不可删除
    
    // MARK: - 界面设置（自定义主题保存全部，内置主题为 nil 不覆盖）
    var fontSize: CGFloat?
    var fontFamily: String?
    var isBold: Bool?
    var fontWeightRaw: CGFloat?
    var lineSpacing: CGFloat?
    var paragraphSpacing: CGFloat?
    var leftPageMargin: CGFloat?
    var rightPageMargin: CGFloat?
    var textIndent: Int?
    var letterSpacing: CGFloat?
    var textAlignmentRaw: String?       // TextAlignmentMode rawValue
    var paragraphSeparatorLines: Int?
    var textUnderlineEnabled: Bool?
    var textUnderlineThicknessPt: CGFloat?
    var textUnderlineOffsetPt: CGFloat?
    var textUnderlineWeightRaw: String?
    var textUnderlinePatternRaw: String?
    var textUnderlineModeRaw: String?
    var textUnderlineUsesTextColor: Bool?
    var textUnderlineColorHex: String?
    var topInsetExtra: CGFloat?
    var bottomInsetExtra: CGFloat?
    var pageModeRaw: String?            // PageMode rawValue
    var pageCurlSingleSided: Bool?
    var pageCurlBackTextEnabled: Bool?
    var pageCurlBackSamplingRaw: Double?
    var chapterTitleConfigData: Data?
    var chapterTitleConfigDarkData: Data?
    var layoutWidgetsData: Data?
    var widgetUseCustomFont: Bool?
    var layoutTemplateRaw: String?      // ReaderLayoutTemplate rawValue

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case textColorHex
        case backgroundColorHex
        case backgroundImageName
        case isDark
        case isBuiltIn
        case fontSize
        case fontFamily
        case isBold
        case fontWeightRaw
        case lineSpacing
        case paragraphSpacing
        case leftPageMargin
        case rightPageMargin
        case textIndent
        case letterSpacing
        case textAlignmentRaw
        case paragraphSeparatorLines
        case textUnderlineEnabled
        case textUnderlineThicknessPt
        case textUnderlineOffsetPt
        case textUnderlineWeightRaw
        case textUnderlinePatternRaw
        case textUnderlineModeRaw
        case textUnderlineUsesTextColor
        case textUnderlineColorHex
        case topInsetExtra
        case bottomInsetExtra
        case pageModeRaw
        case pageCurlSingleSided
        case pageCurlBackTextEnabled
        case pageCurlBackSamplingRaw
        case chapterTitleConfigData
        case chapterTitleConfigDarkData
        case layoutWidgetsData
        case widgetUseCustomFont
        case layoutTemplateRaw
        case legacyPageMargin = "pageMargin"
    }

    init(
        id: String,
        name: String,
        textColorHex: String,
        backgroundColorHex: String,
        backgroundImageName: String? = nil,
        isDark: Bool,
        isBuiltIn: Bool
    ) {
        self.id = id
        self.name = name
        self.textColorHex = textColorHex
        self.backgroundColorHex = backgroundColorHex
        self.backgroundImageName = backgroundImageName
        self.isDark = isDark
        self.isBuiltIn = isBuiltIn
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        textColorHex = try container.decode(String.self, forKey: .textColorHex)
        backgroundColorHex = try container.decode(String.self, forKey: .backgroundColorHex)
        backgroundImageName = try container.decodeIfPresent(String.self, forKey: .backgroundImageName)
        isDark = try container.decode(Bool.self, forKey: .isDark)
        isBuiltIn = try container.decode(Bool.self, forKey: .isBuiltIn)
        fontSize = try container.decodeIfPresent(CGFloat.self, forKey: .fontSize)
        fontFamily = try container.decodeIfPresent(String.self, forKey: .fontFamily)
        isBold = try container.decodeIfPresent(Bool.self, forKey: .isBold)
        fontWeightRaw = try container.decodeIfPresent(CGFloat.self, forKey: .fontWeightRaw)
        lineSpacing = try container.decodeIfPresent(CGFloat.self, forKey: .lineSpacing)
        paragraphSpacing = try container.decodeIfPresent(CGFloat.self, forKey: .paragraphSpacing)
        let legacyPageMargin = try container.decodeIfPresent(CGFloat.self, forKey: .legacyPageMargin)
        leftPageMargin = try container.decodeIfPresent(CGFloat.self, forKey: .leftPageMargin) ?? legacyPageMargin
        rightPageMargin = try container.decodeIfPresent(CGFloat.self, forKey: .rightPageMargin) ?? legacyPageMargin
        textIndent = try container.decodeIfPresent(Int.self, forKey: .textIndent)
        letterSpacing = try container.decodeIfPresent(CGFloat.self, forKey: .letterSpacing)
        textAlignmentRaw = try container.decodeIfPresent(String.self, forKey: .textAlignmentRaw)
        paragraphSeparatorLines = try container.decodeIfPresent(Int.self, forKey: .paragraphSeparatorLines)
        textUnderlineEnabled = try container.decodeIfPresent(Bool.self, forKey: .textUnderlineEnabled)
        textUnderlineThicknessPt = try container.decodeIfPresent(CGFloat.self, forKey: .textUnderlineThicknessPt)
        textUnderlineOffsetPt = try container.decodeIfPresent(CGFloat.self, forKey: .textUnderlineOffsetPt)
        textUnderlineWeightRaw = try container.decodeIfPresent(String.self, forKey: .textUnderlineWeightRaw)
        textUnderlinePatternRaw = try container.decodeIfPresent(String.self, forKey: .textUnderlinePatternRaw)
        textUnderlineModeRaw = try container.decodeIfPresent(String.self, forKey: .textUnderlineModeRaw)
        textUnderlineUsesTextColor = try container.decodeIfPresent(Bool.self, forKey: .textUnderlineUsesTextColor)
        textUnderlineColorHex = try container.decodeIfPresent(String.self, forKey: .textUnderlineColorHex)
        topInsetExtra = try container.decodeIfPresent(CGFloat.self, forKey: .topInsetExtra)
        bottomInsetExtra = try container.decodeIfPresent(CGFloat.self, forKey: .bottomInsetExtra)
        pageModeRaw = try container.decodeIfPresent(String.self, forKey: .pageModeRaw)
        pageCurlSingleSided = try container.decodeIfPresent(Bool.self, forKey: .pageCurlSingleSided)
        pageCurlBackTextEnabled = try container.decodeIfPresent(Bool.self, forKey: .pageCurlBackTextEnabled)
        pageCurlBackSamplingRaw = try container.decodeIfPresent(Double.self, forKey: .pageCurlBackSamplingRaw)
        chapterTitleConfigData = try container.decodeIfPresent(Data.self, forKey: .chapterTitleConfigData)
        chapterTitleConfigDarkData = try container.decodeIfPresent(Data.self, forKey: .chapterTitleConfigDarkData)
        layoutWidgetsData = try container.decodeIfPresent(Data.self, forKey: .layoutWidgetsData)
        widgetUseCustomFont = try container.decodeIfPresent(Bool.self, forKey: .widgetUseCustomFont)
        layoutTemplateRaw = try container.decodeIfPresent(String.self, forKey: .layoutTemplateRaw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(textColorHex, forKey: .textColorHex)
        try container.encode(backgroundColorHex, forKey: .backgroundColorHex)
        try container.encodeIfPresent(backgroundImageName, forKey: .backgroundImageName)
        try container.encode(isDark, forKey: .isDark)
        try container.encode(isBuiltIn, forKey: .isBuiltIn)
        try container.encodeIfPresent(fontSize, forKey: .fontSize)
        try container.encodeIfPresent(fontFamily, forKey: .fontFamily)
        try container.encodeIfPresent(isBold, forKey: .isBold)
        try container.encodeIfPresent(fontWeightRaw, forKey: .fontWeightRaw)
        try container.encodeIfPresent(lineSpacing, forKey: .lineSpacing)
        try container.encodeIfPresent(paragraphSpacing, forKey: .paragraphSpacing)
        try container.encodeIfPresent(leftPageMargin, forKey: .leftPageMargin)
        try container.encodeIfPresent(rightPageMargin, forKey: .rightPageMargin)
        try container.encodeIfPresent(textIndent, forKey: .textIndent)
        try container.encodeIfPresent(letterSpacing, forKey: .letterSpacing)
        try container.encodeIfPresent(textAlignmentRaw, forKey: .textAlignmentRaw)
        try container.encodeIfPresent(paragraphSeparatorLines, forKey: .paragraphSeparatorLines)
        try container.encodeIfPresent(textUnderlineEnabled, forKey: .textUnderlineEnabled)
        try container.encodeIfPresent(textUnderlineThicknessPt, forKey: .textUnderlineThicknessPt)
        try container.encodeIfPresent(textUnderlineOffsetPt, forKey: .textUnderlineOffsetPt)
        try container.encodeIfPresent(textUnderlineWeightRaw, forKey: .textUnderlineWeightRaw)
        try container.encodeIfPresent(textUnderlinePatternRaw, forKey: .textUnderlinePatternRaw)
        try container.encodeIfPresent(textUnderlineModeRaw, forKey: .textUnderlineModeRaw)
        try container.encodeIfPresent(textUnderlineUsesTextColor, forKey: .textUnderlineUsesTextColor)
        try container.encodeIfPresent(textUnderlineColorHex, forKey: .textUnderlineColorHex)
        try container.encodeIfPresent(topInsetExtra, forKey: .topInsetExtra)
        try container.encodeIfPresent(bottomInsetExtra, forKey: .bottomInsetExtra)
        try container.encodeIfPresent(pageModeRaw, forKey: .pageModeRaw)
        try container.encodeIfPresent(pageCurlSingleSided, forKey: .pageCurlSingleSided)
        try container.encodeIfPresent(pageCurlBackTextEnabled, forKey: .pageCurlBackTextEnabled)
        try container.encodeIfPresent(pageCurlBackSamplingRaw, forKey: .pageCurlBackSamplingRaw)
        try container.encodeIfPresent(chapterTitleConfigData, forKey: .chapterTitleConfigData)
        try container.encodeIfPresent(chapterTitleConfigDarkData, forKey: .chapterTitleConfigDarkData)
        try container.encodeIfPresent(layoutWidgetsData, forKey: .layoutWidgetsData)
        try container.encodeIfPresent(widgetUseCustomFont, forKey: .widgetUseCustomFont)
        try container.encodeIfPresent(layoutTemplateRaw, forKey: .layoutTemplateRaw)
    }

    static func == (lhs: ReaderTheme, rhs: ReaderTheme) -> Bool {
        guard lhs.id == rhs.id else { return false }
        guard lhs.name == rhs.name else { return false }
        guard lhs.textColorHex == rhs.textColorHex else { return false }
        guard lhs.backgroundColorHex == rhs.backgroundColorHex else { return false }
        guard lhs.backgroundImageName == rhs.backgroundImageName else { return false }
        guard lhs.isDark == rhs.isDark else { return false }
        guard lhs.isBuiltIn == rhs.isBuiltIn else { return false }
        guard lhs.fontSize == rhs.fontSize else { return false }
        guard lhs.fontFamily == rhs.fontFamily else { return false }
        guard lhs.isBold == rhs.isBold else { return false }
        guard lhs.fontWeightRaw == rhs.fontWeightRaw else { return false }
        guard lhs.lineSpacing == rhs.lineSpacing else { return false }
        guard lhs.paragraphSpacing == rhs.paragraphSpacing else { return false }
        guard lhs.leftPageMargin == rhs.leftPageMargin else { return false }
        guard lhs.rightPageMargin == rhs.rightPageMargin else { return false }
        guard lhs.textIndent == rhs.textIndent else { return false }
        guard lhs.letterSpacing == rhs.letterSpacing else { return false }
        guard lhs.textAlignmentRaw == rhs.textAlignmentRaw else { return false }
        guard lhs.paragraphSeparatorLines == rhs.paragraphSeparatorLines else { return false }
        guard lhs.textUnderlineEnabled == rhs.textUnderlineEnabled else { return false }
        guard lhs.textUnderlineThicknessPt == rhs.textUnderlineThicknessPt else { return false }
        guard lhs.textUnderlineOffsetPt == rhs.textUnderlineOffsetPt else { return false }
        guard lhs.textUnderlineWeightRaw == rhs.textUnderlineWeightRaw else { return false }
        guard lhs.textUnderlinePatternRaw == rhs.textUnderlinePatternRaw else { return false }
        guard lhs.textUnderlineModeRaw == rhs.textUnderlineModeRaw else { return false }
        guard lhs.textUnderlineUsesTextColor == rhs.textUnderlineUsesTextColor else { return false }
        guard lhs.textUnderlineColorHex == rhs.textUnderlineColorHex else { return false }
        guard lhs.topInsetExtra == rhs.topInsetExtra else { return false }
        guard lhs.bottomInsetExtra == rhs.bottomInsetExtra else { return false }
        guard lhs.pageModeRaw == rhs.pageModeRaw else { return false }
        guard lhs.pageCurlSingleSided == rhs.pageCurlSingleSided else { return false }
        guard lhs.pageCurlBackTextEnabled == rhs.pageCurlBackTextEnabled else { return false }
        guard lhs.pageCurlBackSamplingRaw == rhs.pageCurlBackSamplingRaw else { return false }
        guard lhs.chapterTitleConfigData == rhs.chapterTitleConfigData else { return false }
        guard lhs.chapterTitleConfigDarkData == rhs.chapterTitleConfigDarkData else { return false }
        guard lhs.layoutWidgetsData == rhs.layoutWidgetsData else { return false }
        guard lhs.widgetUseCustomFont == rhs.widgetUseCustomFont else { return false }
        guard lhs.layoutTemplateRaw == rhs.layoutTemplateRaw else { return false }
        return true
    }
    
    var textColor: Color { Color(hex: textColorHex) }
    var backgroundColor: Color { Color(hex: backgroundColorHex) }
    
    /// 用默认界面设置填充内置主题
    static func builtIn(id: String, name: String, textColorHex: String, backgroundColorHex: String, isDark: Bool) -> ReaderTheme {
        var theme = ReaderTheme(id: id, name: name, textColorHex: textColorHex, backgroundColorHex: backgroundColorHex, isDark: isDark, isBuiltIn: true)
        theme.fontSize = 18
        theme.fontFamily = "System"
        theme.isBold = false
        theme.fontWeightRaw = 0.0
        theme.lineSpacing = 8
        theme.paragraphSpacing = 8
        theme.leftPageMargin = 16
        theme.rightPageMargin = 16
        theme.textIndent = 2
        theme.letterSpacing = 0
        theme.textAlignmentRaw = "两端对齐"
        theme.paragraphSeparatorLines = 0
        theme.textUnderlineEnabled = false
        theme.textUnderlineThicknessPt = ReadingSettings.defaultTextUnderlineThicknessPt(for: .thin)
        theme.textUnderlineOffsetPt = 0
        theme.textUnderlinePatternRaw = ReadingSettings.TextUnderlinePattern.solid.rawValue
        theme.textUnderlineModeRaw = ReadingSettings.TextUnderlineMode.fullLine.rawValue
        theme.textUnderlineUsesTextColor = true
        theme.textUnderlineColorHex = nil
        theme.topInsetExtra = 0
        theme.bottomInsetExtra = 0
        theme.pageModeRaw = "仿真"
        theme.pageCurlSingleSided = false
        theme.pageCurlBackTextEnabled = true
        theme.pageCurlBackSamplingRaw = ReadingSettings.PageCurlBackSampling.standard.rawValue
        theme.widgetUseCustomFont = false
        theme.layoutTemplateRaw = "经典"
        return theme
    }
    
    /// 内置浅色主题
    static let builtInLight: [ReaderTheme] = [
        builtIn(id: "default", name: "默认", textColorHex: "000000", backgroundColorHex: "FFFFFF", isDark: false),
        builtIn(id: "eyecare", name: "护眼", textColorHex: "333333", backgroundColorHex: "C7EDCC", isDark: false),
        builtIn(id: "parchment", name: "羊皮纸", textColorHex: "5C4B3A", backgroundColorHex: "F5E6C8", isDark: false),
        builtIn(id: "warm", name: "暖白", textColorHex: "4A4036", backgroundColorHex: "FAF3E8", isDark: false),
    ]
    
    /// 内置深色主题
    static let builtInDark: [ReaderTheme] = [
        builtIn(id: "dark_default", name: "夜间", textColorHex: "C8C8C8", backgroundColorHex: "1C1C1E", isDark: true),
        builtIn(id: "dark_blue", name: "深蓝", textColorHex: "B0C4DE", backgroundColorHex: "1A1A2E", isDark: true),
        builtIn(id: "dark_green", name: "墨绿", textColorHex: "A8C5A0", backgroundColorHex: "1A2A1A", isDark: true),
    ]
    
    /// 所有内置主题
    static var allBuiltIn: [ReaderTheme] { builtInLight + builtInDark }
}

// MARK: - 主题管理器

@MainActor
class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    
    /// 所有可用主题（内置 + 自定义）
    @Published var themes: [ReaderTheme] = []
    
    /// 当前选中的主题 ID
    @Published var currentThemeId: String = "default"
    
    /// 深色模式自动切换配对：light theme id -> dark theme id
    @Published var darkModePairId: String? = nil
    
    /// 浅色模式主题 ID（用于自动切换时记住用户的浅色选择）
    @Published var lightModeThemeId: String = "default"
    
    /// 是否开启深色模式自动切换
    @Published var autoDarkMode: Bool = false

    /// 主题应用过程中，设置页的 onChange 不应把程序化同步误判为用户修改。
    @Published var isApplyingTheme: Bool = false

    private var themeApplyResetTask: Task<Void, Never>?
    
    private let defaults = UserDefaults.standard
    private let customThemesKey = "customReaderThemes"
    private let builtInOverridesKey = "builtInReaderThemeOverrides"
    private let currentThemeKey = "currentReaderThemeId"
    private let darkPairKey = "readerDarkModePairId"
    private let lightThemeKey = "readerLightModeThemeId"
    private let autoDarkModeKey = "readerAutoDarkMode"
    
    private init() {
        loadThemes()
    }

    /// 备份恢复写入 UserDefaults 后热重载阅读主题列表与配对状态。
    func reloadFromDefaults() {
        loadThemes()
    }
    
    // MARK: - 加载/保存
    
    private func loadThemes() {
        // 加载内置主题，合并已保存的覆盖设置
        var allThemes = ReaderTheme.allBuiltIn
        if let data = defaults.data(forKey: builtInOverridesKey),
           let overrides = try? JSONDecoder().decode([ReaderTheme].self, from: data) {
            for override in overrides {
                if let idx = allThemes.firstIndex(where: { $0.id == override.id }) {
                    allThemes[idx] = override
                }
            }
        }
        
        // 加载自定义主题
        if let data = defaults.data(forKey: customThemesKey),
           let custom = try? JSONDecoder().decode([ReaderTheme].self, from: data) {
            allThemes.append(contentsOf: custom)
        }
        themes = allThemes
        
        // 加载选中状态
        currentThemeId = defaults.string(forKey: currentThemeKey) ?? "default"
        darkModePairId = defaults.string(forKey: darkPairKey) ?? "dark_default"
        lightModeThemeId = defaults.string(forKey: lightThemeKey) ?? "default"
        if defaults.object(forKey: autoDarkModeKey) != nil {
            autoDarkMode = defaults.bool(forKey: autoDarkModeKey)
        } else {
            autoDarkMode = true // 首次使用默认开启
        }
    }
    
    private func saveCustomThemes() {
        let custom = themes.filter { !$0.isBuiltIn }
        if let data = try? JSONEncoder().encode(custom) {
            defaults.set(data, forKey: customThemesKey)
        }
    }
    
    private func saveBuiltInOverrides() {
        let overrides = themes.filter { $0.isBuiltIn }
        if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: builtInOverridesKey)
        }
    }
    
    private func saveState() {
        defaults.set(currentThemeId, forKey: currentThemeKey)
        defaults.set(darkModePairId, forKey: darkPairKey)
        defaults.set(lightModeThemeId, forKey: lightThemeKey)
        defaults.set(autoDarkMode, forKey: autoDarkModeKey)
    }
    
    // MARK: - 主题操作
    
    var currentTheme: ReaderTheme? {
        themes.first { $0.id == currentThemeId }
    }

    private func beginThemeApplication() {
        themeApplyResetTask?.cancel()
        isApplyingTheme = true
    }

    private func endThemeApplication() {
        themeApplyResetTask?.cancel()
        themeApplyResetTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            self?.isApplyingTheme = false
        }
    }

    private enum ReaderThemeApplicationSource: String {
        case manual
        case systemAppearance
        case appThemeBinding
        case appearanceAssignment
    }

    private func persistThemeSnapshot(for themeId: String, using settings: ReadingSettings) {
        guard let index = themes.firstIndex(where: { $0.id == themeId }) else { return }

        themes[index].textColorHex = settings.textColor.toHex()
        themes[index].backgroundColorHex = settings.backgroundColor.toHex()
        persistBackgroundImage(at: index, using: settings)
        themes[index].fontSize = settings.fontSize
        themes[index].fontFamily = settings.fontFamily
        themes[index].isBold = settings.isBold
        themes[index].fontWeightRaw = settings.fontWeight
        themes[index].lineSpacing = settings.lineSpacing
        themes[index].paragraphSpacing = settings.paragraphSpacing
        themes[index].leftPageMargin = settings.leftPageMargin
        themes[index].rightPageMargin = settings.rightPageMargin
        themes[index].textIndent = settings.textIndent
        themes[index].letterSpacing = settings.letterSpacing
        themes[index].textAlignmentRaw = settings.textAlignment.rawValue
        themes[index].paragraphSeparatorLines = settings.paragraphSeparatorLines
        themes[index].textUnderlineEnabled = settings.textUnderlineEnabled
        themes[index].textUnderlineThicknessPt = settings.textUnderlineThicknessPt
        themes[index].textUnderlineOffsetPt = settings.textUnderlineOffsetPt
        themes[index].textUnderlinePatternRaw = settings.textUnderlinePattern.rawValue
        themes[index].textUnderlineModeRaw = settings.textUnderlineMode.rawValue
        themes[index].textUnderlineUsesTextColor = settings.textUnderlineUsesTextColor
        themes[index].textUnderlineColorHex = settings.textUnderlineColorHex
        themes[index].topInsetExtra = settings.topInsetExtra
        themes[index].bottomInsetExtra = settings.bottomInsetExtra
        themes[index].pageModeRaw = settings.pageMode.rawValue
        themes[index].pageCurlSingleSided = settings.pageCurlSingleSided
        themes[index].pageCurlBackTextEnabled = settings.pageCurlBackTextEnabled
        themes[index].pageCurlBackSamplingRaw = settings.pageCurlBackSampling.rawValue
        persistChapterTitleConfigs(for: &themes[index], using: settings)
        themes[index].layoutWidgetsData = try? JSONEncoder().encode(settings.layoutWidgets)
        themes[index].widgetUseCustomFont = settings.widgetUseCustomFont
        themes[index].layoutTemplateRaw = settings.layoutTemplate.rawValue

        if themes[index].isBuiltIn {
            saveBuiltInOverrides()
        } else {
            saveCustomThemes()
        }
    }

    private func persistBackgroundImage(at index: Int, using settings: ReadingSettings) {

        themes[index].backgroundImageName = settings.readerBackgroundImageEnabled ? settings.backgroundImage : nil
    }

    private func persistChapterTitleConfigs(for theme: inout ReaderTheme, using settings: ReadingSettings) {
        theme.chapterTitleConfigData = try? JSONEncoder().encode(settings.chapterTitleConfig)
        theme.chapterTitleConfigDarkData = try? JSONEncoder().encode(
            normalizedDarkChapterTitleConfig(from: settings)
        )
    }

    private func normalizedDarkChapterTitleConfig(from settings: ReadingSettings) -> ChapterTitleConfig {
        var config = settings.darkChapterTitleConfig
        config.useHTMLMode = settings.chapterTitleConfig.useHTMLMode
        config.isEnabled = settings.chapterTitleConfig.isEnabled
        return config
    }

    private func applyBackgroundImage(from theme: ReaderTheme, to settings: ReadingSettings) {

        if let bgName = theme.backgroundImageName {
            settings.backgroundImage = bgName
            settings.readerBackgroundImageEnabled = true
        } else {
            settings.readerBackgroundImageEnabled = false
            settings.clearBackgroundImageReference()
        }
    }
    
    /// 应用主题到阅读设置
    func applyTheme(_ theme: ReaderTheme) {
        let applied = applyResolvedTheme(
            theme,
            source: .manual,
            rememberAppearanceSelection: true,
            forceRepagination: true
        )
        if !applied {
            saveState()
        }
    }

    private func rememberAppearanceThemeSelection(for theme: ReaderTheme) {
        if theme.isDark {
            darkModePairId = theme.id
        } else {
            lightModeThemeId = theme.id
        }
    }

    @discardableResult
    private func applyResolvedTheme(
        _ theme: ReaderTheme,
        source: ReaderThemeApplicationSource,
        rememberAppearanceSelection: Bool,
        forceRepagination: Bool
    ) -> Bool {
        let settings = ReadingSettings.shared
        let appliedTheme = themes.first(where: { $0.id == theme.id }) ?? theme

        guard currentThemeId != appliedTheme.id else {
            if rememberAppearanceSelection {
                rememberAppearanceThemeSelection(for: appliedTheme)
            }
            Logger.debug(
                "[ReaderTheme] apply skip source=\(source.rawValue) target=\(appliedTheme.id)",
                module: .reader
            )
            return false
        }

        persistThemeSnapshot(for: currentThemeId, using: settings)
        beginThemeApplication()
        defer { endThemeApplication() }

        currentThemeId = appliedTheme.id
        
        // 记住浅色/深色选择
        if rememberAppearanceSelection {
            rememberAppearanceThemeSelection(for: appliedTheme)
        }
        
        settings.performReaderThemeApplication(forceRepagination: forceRepagination) {
            settings.textColor = appliedTheme.textColor
            settings.backgroundColor = appliedTheme.backgroundColor

            applyBackgroundImage(from: appliedTheme, to: settings)

            // 应用界面设置（自定义主题包含完整界面配置）
            applyInterfaceSettings(from: appliedTheme, to: settings)
        }
        
        saveState()
        Logger.debug(
            "[ReaderTheme] applied source=\(source.rawValue) target=\(appliedTheme.id) needsReflow=\(forceRepagination ? 1 : 0)",
            module: .reader
        )
        return true
    }

    /// 用户手动选择相反系统外观的主题时，退出跟随系统；选择当前系统外观主题时只更新配对。
    func applyUserSelectedTheme(_ theme: ReaderTheme) {
        let updatedAppThemeBinding = AppThemeManager.shared.updateCurrentReaderThemeBindingFromManualSelection(theme)
        if updatedAppThemeBinding {
            autoDarkMode = true
        } else if autoDarkMode,
           let systemStyle = resolvedSystemUserInterfaceStyle,
           theme.isDark != (systemStyle == .dark) {
            autoDarkMode = false
        }
        applyTheme(theme)
    }

    enum AppearanceSelection {
        case light
        case dark
    }

    /// 为指定外观保存主题；若当前外观匹配，则立即应用到阅读器。
    func assignTheme(_ theme: ReaderTheme, for appearance: AppearanceSelection, currentColorScheme: ColorScheme) {
        switch appearance {
        case .light:
            lightModeThemeId = theme.id
        case .dark:
            darkModePairId = theme.id
        }

        let shouldApplyNow: Bool
        switch appearance {
        case .light:
            shouldApplyNow = currentColorScheme != .dark
        case .dark:
            shouldApplyNow = currentColorScheme == .dark
        }

        guard shouldApplyNow else {
            saveState()
            return
        }

        let appliedTheme = themes.first(where: { $0.id == theme.id }) ?? theme
        let applied = applyResolvedTheme(
            appliedTheme,
            source: .appearanceAssignment,
            rememberAppearanceSelection: false,
            forceRepagination: true
        )
        if !applied {
            saveState()
        }
    }

    /// 外观主题绑定专用入口：同步已选择的浅/深阅读主题配对，并按当前 App 外观立即应用对应主题。
    func applyBoundThemePair(lightId: String?, darkId: String?, activeColorScheme: ColorScheme) {
        let lightTheme = lightId.flatMap { id in themes.first { $0.id == id && !$0.isDark } }
        let darkTheme = darkId.flatMap { id in themes.first { $0.id == id && $0.isDark } }
        guard lightTheme != nil || darkTheme != nil else { return }

        beginThemeApplication()
        autoDarkMode = true
        if let lightTheme {
            lightModeThemeId = lightTheme.id
        }
        if let darkTheme {
            darkModePairId = darkTheme.id
        }
        endThemeApplication()

        let targetTheme = activeColorScheme == .dark
            ? darkTheme
            : lightTheme

        if let targetTheme {
            let applied = applyResolvedTheme(
                targetTheme,
                source: .appThemeBinding,
                rememberAppearanceSelection: false,
                forceRepagination: true
            )
            if !applied {
                saveState()
            }
        } else {
            saveState()
        }
    }
    
    /// 将主题中的界面设置应用到 ReadingSettings（每个字段仅在非 nil 时覆盖）
    private func applyInterfaceSettings(from theme: ReaderTheme, to settings: ReadingSettings) {
        
        if let v = theme.fontSize { settings.fontSize = v }
        if let v = theme.fontFamily { settings.fontFamily = v }
        if let v = theme.fontWeightRaw {
            settings.fontWeight = v
        } else if let v = theme.isBold {
            settings.isBold = v // 兼容旧主题
        }
        if let v = theme.lineSpacing { settings.lineSpacing = v }
        if let v = theme.paragraphSpacing { settings.paragraphSpacing = v }
        if let v = theme.leftPageMargin { settings.leftPageMargin = v }
        if let v = theme.rightPageMargin { settings.rightPageMargin = v }
        if let v = theme.textIndent { settings.textIndent = v }
        if let v = theme.letterSpacing { settings.letterSpacing = v }
        if let raw = theme.textAlignmentRaw,
           let v = ReadingSettings.TextAlignmentMode(rawValue: raw) {
            settings.textAlignment = v
        }
        if let v = theme.paragraphSeparatorLines { settings.paragraphSeparatorLines = v }
        if let v = theme.textUnderlineEnabled { settings.textUnderlineEnabled = v }
        if let v = theme.textUnderlineThicknessPt {
            settings.textUnderlineThicknessPt = v
        } else if let raw = theme.textUnderlineWeightRaw,
                  let v = ReadingSettings.TextUnderlineWeight(rawValue: raw) {
            settings.textUnderlineThicknessPt = ReadingSettings.defaultTextUnderlineThicknessPt(for: v)
        }
        if let v = theme.textUnderlineOffsetPt {
            settings.textUnderlineOffsetPt = v
        }
        if let raw = theme.textUnderlinePatternRaw,
           let v = ReadingSettings.TextUnderlinePattern(rawValue: raw) {
            settings.textUnderlinePattern = v
        }
        if let raw = theme.textUnderlineModeRaw,
           let v = ReadingSettings.TextUnderlineMode(rawValue: raw) {
            settings.textUnderlineMode = v
        }
        if let usesTextColor = theme.textUnderlineUsesTextColor {
            settings.textUnderlineColorHex = usesTextColor ? nil : (theme.textUnderlineColorHex ?? settings.textColor.toHex())
        } else if let colorHex = theme.textUnderlineColorHex {
            settings.textUnderlineColorHex = colorHex
        }
        if let v = theme.topInsetExtra { settings.topInsetExtra = v }
        if let v = theme.bottomInsetExtra { settings.bottomInsetExtra = v }
        if let raw = theme.pageModeRaw,
           let v = ReadingSettings.PageMode(rawValue: raw) {
            settings.pageMode = v
        }
        if let v = theme.pageCurlSingleSided { settings.pageCurlSingleSided = v }
        if let v = theme.pageCurlBackTextEnabled { settings.pageCurlBackTextEnabled = v }
        if let raw = theme.pageCurlBackSamplingRaw,
           let v = ReadingSettings.PageCurlBackSampling(rawValue: raw) {
            settings.pageCurlBackSampling = v
        }
        applyChapterTitleConfig(from: theme, to: settings)
        if let data = theme.layoutWidgetsData,
           let v = try? JSONDecoder().decode([LayoutWidget].self, from: data) {
            settings.layoutWidgets = v
        }
        if let v = theme.widgetUseCustomFont { settings.widgetUseCustomFont = v }
        if let raw = theme.layoutTemplateRaw,
           let v = ReaderLayoutTemplate(rawValue: raw) {
            settings.layoutTemplate = v
        }
    }

    private func applyChapterTitleConfig(from theme: ReaderTheme, to settings: ReadingSettings) {
        let light = theme.chapterTitleConfigData.flatMap {
            try? JSONDecoder().decode(ChapterTitleConfig.self, from: $0)
        }
        let dark = theme.chapterTitleConfigDarkData.flatMap {
            try? JSONDecoder().decode(ChapterTitleConfig.self, from: $0)
        }

        if let resolvedLight = light ?? dark {
            settings.chapterTitleConfig = resolvedLight
            var darkConfig = dark ?? resolvedLight
            darkConfig.useHTMLMode = resolvedLight.useHTMLMode
            darkConfig.isEnabled = resolvedLight.isEnabled
            settings.darkChapterTitleConfig = darkConfig
        } else {
            settings.chapterTitleConfig = .default
            settings.darkChapterTitleConfig = .default
        }
    }
    
    /// 保存当前配色+界面设置为自定义主题
    func saveCurrentAsTheme(name: String, isDark: Bool) {
        let settings = ReadingSettings.shared
        var theme = ReaderTheme(
            id: "custom_\(UUID().uuidString.prefix(8))",
            name: name,
            textColorHex: settings.textColor.toHex(),
            backgroundColorHex: settings.backgroundColor.toHex(),
            backgroundImageName: settings.readerBackgroundImageEnabled ? settings.backgroundImage : nil,
            isDark: isDark,
            isBuiltIn: false
        )
        // 保存所有界面设置
        theme.fontSize = settings.fontSize
        theme.fontFamily = settings.fontFamily
        theme.isBold = settings.isBold
        theme.fontWeightRaw = settings.fontWeight
        theme.lineSpacing = settings.lineSpacing
        theme.paragraphSpacing = settings.paragraphSpacing
        theme.leftPageMargin = settings.leftPageMargin
        theme.rightPageMargin = settings.rightPageMargin
        theme.textIndent = settings.textIndent
        theme.letterSpacing = settings.letterSpacing
        theme.textAlignmentRaw = settings.textAlignment.rawValue
        theme.paragraphSeparatorLines = settings.paragraphSeparatorLines
        theme.textUnderlineEnabled = settings.textUnderlineEnabled
        theme.textUnderlineThicknessPt = settings.textUnderlineThicknessPt
        theme.textUnderlineOffsetPt = settings.textUnderlineOffsetPt
        theme.textUnderlinePatternRaw = settings.textUnderlinePattern.rawValue
        theme.textUnderlineModeRaw = settings.textUnderlineMode.rawValue
        theme.textUnderlineUsesTextColor = settings.textUnderlineUsesTextColor
        theme.textUnderlineColorHex = settings.textUnderlineColorHex
        theme.topInsetExtra = settings.topInsetExtra
        theme.bottomInsetExtra = settings.bottomInsetExtra
        theme.pageModeRaw = settings.pageMode.rawValue
        theme.pageCurlSingleSided = settings.pageCurlSingleSided
        theme.pageCurlBackTextEnabled = settings.pageCurlBackTextEnabled
        theme.pageCurlBackSamplingRaw = settings.pageCurlBackSampling.rawValue
        // 章节标题配置同时承载普通样式与 CSS 样式；普通样式也必须随主题保存。
        persistChapterTitleConfigs(for: &theme, using: settings)
        theme.layoutWidgetsData = try? JSONEncoder().encode(settings.layoutWidgets)
        theme.widgetUseCustomFont = settings.widgetUseCustomFont
        theme.layoutTemplateRaw = settings.layoutTemplate.rawValue
        
        themes.append(theme)
        currentThemeId = theme.id
        if theme.isDark {
            darkModePairId = theme.id
        } else {
            lightModeThemeId = theme.id
        }
        saveCustomThemes()
        saveState()
    }
    
    /// 更新当前选中主题的设置（自动保存颜色和界面变更，内置和自定义主题均可）
    func updateCurrentThemeIfNeeded() {
        let settings = ReadingSettings.shared
        persistThemeSnapshot(for: currentThemeId, using: settings)
    }
    
    /// 删除自定义主题
    func deleteTheme(_ theme: ReaderTheme) {
        guard !theme.isBuiltIn else { return }
        AppThemeManager.shared.removeReaderThemeBindingReferences(to: theme.id)

        if lightModeThemeId == theme.id {
            lightModeThemeId = "default"
        }
        if darkModePairId == theme.id {
            darkModePairId = "dark_default"
        }

        themes.removeAll { $0.id == theme.id }
        if currentThemeId == theme.id {
            let fallbackId = theme.isDark ? "dark_default" : "default"
            guard let fallbackTheme = themes.first(where: { $0.id == fallbackId }) else {
                preconditionFailure("Missing built-in reader theme: \(fallbackId)")
            }
            applyTheme(fallbackTheme)
        }
        saveCustomThemes()
        saveState()
    }
    
    /// 获取浅色主题列表
    var lightThemes: [ReaderTheme] {
        themes.filter { !$0.isDark }
    }
    
    /// 获取深色主题列表
    var darkThemes: [ReaderTheme] {
        themes.filter { $0.isDark }
    }
    
    // MARK: - 深色模式自动切换

    private static func specifiedInterfaceStyle(_ style: UIUserInterfaceStyle) -> UIUserInterfaceStyle? {
        switch style {
        case .light, .dark:
            return style
        default:
            return nil
        }
    }

    /// 读取设备/模拟器当前系统外观。
    /// 不能使用 windowScene.traitCollection；它可能已经被 App 外观或阅读器 preferredColorScheme 覆盖。
    private var resolvedSystemUserInterfaceStyle: UIUserInterfaceStyle? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState != .unattached }

        let preferredStates: [UIScene.ActivationState] = [
            .foregroundActive,
            .foregroundInactive,
            .background
        ]

        for state in preferredStates {
            if let style = scenes
                .filter({ $0.activationState == state })
                .compactMap({ Self.specifiedInterfaceStyle($0.screen.traitCollection.userInterfaceStyle) })
                .first {
                return style
            }
        }

        return nil
    }
    
    func checkAndSwitchAppearance() {
        guard let systemStyle = resolvedSystemUserInterfaceStyle else {
            Logger.debug("[ReaderTheme] check appearance skipped no system style", module: .reader)
            return
        }
        applyObservedSystemAppearance(systemStyle, source: "readerTheme.check")
    }

    @discardableResult
    func applyObservedSystemAppearance(_ style: UIUserInterfaceStyle, source: String) -> Bool {
        guard autoDarkMode else {
            Logger.debug("[ReaderTheme] observed appearance skipped autoDark=0 source=\(source)", module: .reader)
            return false
        }

        guard let systemStyle = Self.specifiedInterfaceStyle(style) else {
            Logger.debug("[ReaderTheme] observed appearance skipped unspecified source=\(source)", module: .reader)
            return false
        }

        let isSystemDark = systemStyle == .dark
        
        let targetId = isSystemDark ? (darkModePairId ?? "dark_default") : lightModeThemeId

        Logger.debug(
            "[ReaderTheme] observed appearance systemDark=\(isSystemDark ? 1 : 0) current=\(currentThemeId) target=\(targetId) source=\(source)",
            module: .reader
        )
        
        if let theme = themes.first(where: { $0.id == targetId }),
           applyResolvedTheme(
                theme,
                source: .systemAppearance,
                rememberAppearanceSelection: false,
                forceRepagination: true
           ) {
            Logger.debug(
                "[ReaderTheme] switched theme target=\(targetId) needsReflow=1",
                module: .reader
            )
            return true
        } else {
            Logger.debug("[ReaderTheme] check appearance no-op target already active", module: .reader)
            return false
        }
    }

    func exportPreset(_ theme: ReaderTheme) -> URL? {
        try? ReaderPresetFileManager.shared.exportPresetAsZip(theme)
    }

    func importPreset(from url: URL) throws -> ReaderTheme {
        let theme = try ReaderPresetFileManager.shared.importPresetFromZip(url)
        return addCustomTheme(theme)
    }

    /// 注册一个已构建的 ReaderTheme（用于从 .red 等外部格式导入）
    @discardableResult
    func addCustomTheme(_ theme: ReaderTheme) -> ReaderTheme {
        var t = theme
        t.isBuiltIn = false
        if themes.contains(where: { $0.id == t.id }) {
            t.id = "custom_\(UUID().uuidString.prefix(8))"
        }
        themes.append(t)
        saveCustomThemes()
        saveState()
        return t
    }
}

// MARK: - 阅读预设 ZIP 文件管理

@MainActor
final class ReaderPresetFileManager {
    static let shared = ReaderPresetFileManager()

    private let fm = FileManager.default

    private init() {}

    private struct Manifest: Codable {
        var formatVersion: Int = 2
        var preset: ReaderTheme
        var backgroundAssetFileName: String?
        var chapterTitleStylePackage: ChapterTitleStylePackage?

        enum CodingKeys: String, CodingKey {
            case formatVersion
            case preset
            case backgroundAssetFileName
            case chapterTitleStylePackage
        }

        init(
            formatVersion: Int = 2,
            preset: ReaderTheme,
            backgroundAssetFileName: String? = nil,
            chapterTitleStylePackage: ChapterTitleStylePackage? = nil
        ) {
            self.formatVersion = formatVersion
            self.preset = preset
            self.backgroundAssetFileName = backgroundAssetFileName
            self.chapterTitleStylePackage = chapterTitleStylePackage
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            formatVersion = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 1
            preset = try container.decode(ReaderTheme.self, forKey: .preset)
            backgroundAssetFileName = try container.decodeIfPresent(String.self, forKey: .backgroundAssetFileName)
            chapterTitleStylePackage = try container.decodeIfPresent(ChapterTitleStylePackage.self, forKey: .chapterTitleStylePackage)
        }
    }

    enum PresetFileError: LocalizedError {
        case invalidArchive
        case missingBackgroundAsset(String)

        var errorDescription: String? {
            switch self {
            case .invalidArchive:
                return "无效的阅读预设包"
            case .missingBackgroundAsset(let name):
                return "缺少背景资源：\(name)"
            }
        }
    }

    func exportPresetAsZip(_ theme: ReaderTheme) throws -> URL {
        let workingDir = fm.temporaryDirectory.appendingPathComponent("reader_preset_export_\(UUID().uuidString)", isDirectory: true)
        let packageDir = workingDir.appendingPathComponent(theme.name.replacingOccurrences(of: "/", with: "_"), isDirectory: true)
        let zipURL = workingDir.appendingPathComponent("\(theme.name.replacingOccurrences(of: "/", with: "_")).qipreset")
        try? fm.removeItem(at: workingDir)
        try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)

        var exportTheme = theme
        exportTheme.backgroundImageName = nil
        let chapterTitleStylePackage = try makeChapterTitleStylePackage(for: theme)

        var backgroundAssetFileName: String?
        if let backgroundName = theme.backgroundImageName, !backgroundName.isEmpty {
            let sourceURL = ReadingSettings.backgroundImagesDirectory.appendingPathComponent(backgroundName)
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw PresetFileError.missingBackgroundAsset(backgroundName)
            }
            let assetsDir = packageDir.appendingPathComponent("assets", isDirectory: true)
            try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension
            let assetFile = "background.\(ext)"
            try fm.copyItem(at: sourceURL, to: assetsDir.appendingPathComponent(assetFile))
            backgroundAssetFileName = assetFile
        }

        let manifest = Manifest(
            preset: exportTheme,
            backgroundAssetFileName: backgroundAssetFileName,
            chapterTitleStylePackage: chapterTitleStylePackage
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: packageDir.appendingPathComponent("manifest.json"))

        try ZipUtility.createZip(from: packageDir, to: zipURL)
        return zipURL
    }

    func importPresetFromZip(_ zipURL: URL) throws -> ReaderTheme {
        let accessing = zipURL.startAccessingSecurityScopedResource()
        defer { if accessing { zipURL.stopAccessingSecurityScopedResource() } }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("reader_preset_import_\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: tempDir)
        defer { try? fm.removeItem(at: tempDir) }

        try ZipUtility.extractZip(from: zipURL, to: tempDir)
        let packageDir = try locatePackageDirectory(in: tempDir)
        let manifestData = try Data(contentsOf: packageDir.appendingPathComponent("manifest.json"))
        var manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)

        manifest.preset.isBuiltIn = false
        manifest.preset.backgroundImageName = try importBackgroundIfNeeded(from: packageDir, assetFileName: manifest.backgroundAssetFileName)
        if let chapterTitleStylePackage = manifest.chapterTitleStylePackage {
            let configs = try ChapterTitleStyleFileService.importPrimaryConfigs(from: chapterTitleStylePackage)
            manifest.preset.chapterTitleConfigData = try JSONEncoder().encode(configs.light)
            manifest.preset.chapterTitleConfigDarkData = try JSONEncoder().encode(configs.dark)
        } else if manifest.preset.chapterTitleConfigData != nil,
                  manifest.preset.chapterTitleConfigDarkData == nil {
            manifest.preset.chapterTitleConfigDarkData = manifest.preset.chapterTitleConfigData
        } else if manifest.preset.chapterTitleConfigData == nil,
                  manifest.preset.chapterTitleConfigDarkData != nil {
            manifest.preset.chapterTitleConfigData = manifest.preset.chapterTitleConfigDarkData
        }
        return manifest.preset
    }

    private func locatePackageDirectory(in tempDir: URL) throws -> URL {
        if fm.fileExists(atPath: tempDir.appendingPathComponent("manifest.json").path) {
            return tempDir
        }

        let contents = try fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: [.isDirectoryKey])
        if let subdir = contents.first(where: {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true &&
            fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path)
        }) {
            return subdir
        }

        throw PresetFileError.invalidArchive
    }

    private func importBackgroundIfNeeded(from packageDir: URL, assetFileName: String?) throws -> String? {
        guard let assetFileName, !assetFileName.isEmpty else { return nil }
        let sourceURL = packageDir.appendingPathComponent("assets").appendingPathComponent(assetFileName)
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw PresetFileError.missingBackgroundAsset(assetFileName)
        }

        let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension
        let targetName = "bg_\(UUID().uuidString.prefix(8)).\(ext)"
        let targetURL = ReadingSettings.backgroundImagesDirectory.appendingPathComponent(targetName)
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
        try fm.copyItem(at: sourceURL, to: targetURL)
        return targetName
    }

    private func makeChapterTitleStylePackage(for theme: ReaderTheme) throws -> ChapterTitleStylePackage? {
        let light = theme.chapterTitleConfigData
            .flatMap { try? JSONDecoder().decode(ChapterTitleConfig.self, from: $0) }
        let decodedDark = theme.chapterTitleConfigDarkData
            .flatMap { try? JSONDecoder().decode(ChapterTitleConfig.self, from: $0) }
        guard let resolvedLight = light ?? decodedDark else {
            return nil
        }
        let dark = decodedDark ?? resolvedLight

        return try ChapterTitleStyleFileService.makePackage(
            styleName: theme.name,
            light: resolvedLight,
            dark: dark
        )
    }
}
