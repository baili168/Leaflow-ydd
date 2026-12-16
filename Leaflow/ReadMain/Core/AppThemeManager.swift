import Combine
import SwiftUI
import UIKit

enum AppThemeReaderBindingSlot {
    case light
    case dark
}

struct AppThemeReaderBinding: Codable, Equatable {
    var isEnabled: Bool
    var lightThemeId: String?
    var darkThemeId: String?
}

struct AppThemeResolvedCardBackground {
    let image: UIImage?
    let layout: HighlightBackgroundImageLayout
    let imageMode: AppThemeCardBackgroundImageMode
    let cacheIdentifier: String?
    let color: Color
    let opacity: Double
    let borderColor: Color
    let borderOpacity: Double
    let borderWidth: CGFloat
}

struct AppThemeUpdateImpact: Equatable {
    let hasChanges: Bool
    let requiresUIKitAppearanceRefresh: Bool

    init(previous: AppTheme, updated: AppTheme) {
        hasChanges = previous != updated
        requiresUIKitAppearanceRefresh = previous.fontFamily != updated.fontFamily
            || previous.accentColorHex != updated.accentColorHex
            || previous.darkAccentColorHex != updated.darkAccentColorHex
            || previous.primaryTextColorHex != updated.primaryTextColorHex
            || previous.darkPrimaryTextColorHex != updated.darkPrimaryTextColorHex
            || previous.hideTabText != updated.hideTabText
    }
}

// MARK: - App 主题管理器

@MainActor
class AppThemeManager: ObservableObject {
    static let shared = AppThemeManager()
    nonisolated static let readerThemeBindingsStorageKey = "appTheme_readerBindings_v1"
    nonisolated static let legacyBookshelfGridColumnsKey = "BookshelfGridColumns"
    nonisolated static let bookshelfSettingsMigrationKey = "appTheme_bookshelfSettings_v1_migrated"

    /// 主题系统是否启用
    @Published var isEnabled: Bool = true {
        didSet { 
            guard !isRestoringThemeSelection else { return }
            persistThemeSelection()
            applyUIKitAppearance()
        }
    }
    
    /// 当前生效主题的内容版本，只用于让依赖主题内容的视图刷新，不能作为容器视图身份。
    @Published var themeVersion: Int = 0
    
    /// 所有主题（内置 + 自定义）
    @Published var themes: [AppTheme] = []

    /// 外观主题 -> 阅读主题绑定关系。作为选择设置单独持久化。
    @Published var readerThemeBindings: [String: AppThemeReaderBinding] = [:]
    
    /// 当前主题 ID（亮色模式 / 未开启单独深色时使用）
    @Published var currentThemeId: String = AppTheme.builtInThemes[0].id {
        didSet {
            guard !isRestoringThemeSelection else { return }
            persistThemeSelection()
            save()
        }
    }
    
    /// 是否为深色模式单独设置主题
    @Published var separateDarkTheme: Bool = false {
        didSet {
            guard !isRestoringThemeSelection else { return }
            guard oldValue != separateDarkTheme else { return }
            if separateDarkTheme {
                // 首次开启时，将当前主题也设为深色主题
                if darkThemeId == nil {
                    darkThemeId = currentThemeId
                }
                checkAndSwitchAppearance()
            } else {
                manualThemeIsDark = false
            }
            persistThemeSelection()
            refreshThemeAppearance()
            applyBoundReaderThemeIfNeeded()
        }
    }

    /// 是否随系统明暗模式自动切换亮色/深色主题
    @Published var followSystemTheme: Bool = true {
        didSet {
            guard !isRestoringThemeSelection else { return }
            guard oldValue != followSystemTheme else { return }
            persistThemeSelection()
            refreshThemeAppearance()
            applyBoundReaderThemeIfNeeded()
        }
    }
    
    /// 深色模式使用的主题 ID（nil 时跟随 currentThemeId）
    @Published var darkThemeId: String? {
        didSet {
            guard !isRestoringThemeSelection else { return }
            guard oldValue != darkThemeId else { return }
            persistThemeSelection()
            if activeThemeModeIsDark {
                invalidateImageCache()
                applyUIKitAppearance()
            }
        }
    }

    /// 关闭跟随系统后，当前手动使用哪一组主题。
    @Published private var manualThemeIsDark: Bool = false {
        didSet {
            guard !isRestoringThemeSelection else { return }
            guard oldValue != manualThemeIsDark else { return }
            persistThemeSelection()
            if separateDarkTheme && !followSystemTheme {
                refreshThemeAppearance()
            }
        }
    }
    
    /// 当前系统是否为深色模式（运行时跟踪）
    @Published private(set) var isSystemDarkMode: Bool = false
    
    /// 当前生效的主题（根据深色模式设置自动切换）
    var currentTheme: AppTheme {
        let effectiveId: String
        if activeThemeModeIsDark, let darkId = validThemeId(darkThemeId) {
            effectiveId = darkId
        } else {
            effectiveId = currentThemeId
        }
        return themes.first(where: { $0.id == effectiveId }) ?? AppTheme.builtInThemes[0]
    }

    /// 当前系统明暗状态（优先读取窗口场景，避免启动恢复时状态滞后）
    var systemThemeIsDark: Bool {
        effectiveSystemDarkMode
    }

    /// 当前实际使用的主题槽位：false = 亮色主题，true = 深色主题
    var activeThemeModeIsDark: Bool {
        separateDarkTheme && (followSystemTheme ? effectiveSystemDarkMode : manualThemeIsDark)
    }

    /// 手动选择亮色/深色槽位时，强制 SwiftUI 环境跟随当前槽位。
    var preferredColorSchemeOverride: ColorScheme? {
        guard separateDarkTheme, !followSystemTheme else { return nil }
        return manualThemeIsDark ? .dark : .light
    }

    func effectiveColorScheme(for colorScheme: ColorScheme) -> ColorScheme {
        preferredColorSchemeOverride ?? colorScheme
    }

    /// App 外观主题当前使用的颜色槽位。阅读器可能会单独覆盖 SwiftUI colorScheme，
    /// 设置页等 App UI 仍应使用这个外观槽位取色。
    var appAppearanceColorScheme: ColorScheme {
        preferredColorSchemeOverride ?? (effectiveSystemDarkMode ? .dark : .light)
    }
    
    // MARK: - 便捷访问
    
    /// 根据 colorScheme 返回当前强调色
    func accentColor(for colorScheme: ColorScheme) -> Color {
        guard isEnabled else { return Color.accentColor }
        return colorScheme == .dark ? currentTheme.darkAccentColor : currentTheme.accentColor
    }

    /// 根据 colorScheme 返回当前主题的语义文字色
    func textColor(_ level: AppThemeTextLevel, for colorScheme: ColorScheme) -> Color {
        guard isEnabled else {
            switch level {
            case .primary:
                return .primary
            case .secondary:
                return .secondary
            case .tertiary:
                return .secondary.opacity(0.7)
            }
        }
        return currentTheme.textColor(level, colorScheme: colorScheme)
    }

    func primaryTextColor(for colorScheme: ColorScheme) -> Color {
        textColor(.primary, for: colorScheme)
    }

    func secondaryTextColor(for colorScheme: ColorScheme) -> Color {
        textColor(.secondary, for: colorScheme)
    }

    func tertiaryTextColor(for colorScheme: ColorScheme) -> Color {
        textColor(.tertiary, for: colorScheme)
    }
    
    /// 获取指定 Tab 的图标（未选中状态）
    func tabIcon(for tab: TabPage, colorScheme: ColorScheme = .light) -> TabIcon {
        guard isEnabled else { return TabIconSet.default[tab] }
        if colorScheme == .dark, let darkIcon = currentTheme.darkTabIcons?[tab] {
            return darkIcon
        }
        return currentTheme.tabIcons[tab]
    }
    
    /// 获取指定 Tab 的选中图标
    func selectedTabIcon(for tab: TabPage, colorScheme: ColorScheme = .light) -> TabIcon {
        guard isEnabled else { return TabIconSet.default[tab] }
        if colorScheme == .dark {
            if let darkSelected = currentTheme.darkSelectedTabIcons?[tab] {
                return darkSelected
            }
            if let darkIcon = currentTheme.darkTabIcons?[tab] {
                return darkIcon
            }
        }
        return currentTheme.selectedTabIcons?[tab] ?? currentTheme.tabIcons[tab]
    }
    
    /// 是否隐藏 Tab 文字
    var isTabTextHidden: Bool {
        guard isEnabled else { return false }
        return currentTheme.hideTabText ?? false
    }
    
    /// Tab 图标大小（pt）
    var tabIconSize: CGFloat {
        guard isEnabled else { return 28 }
        return currentTheme.tabIconSize ?? 28
    }
    
    /// 是否使用 iOS 26 原生经典底栏（不使用原生搜索 Tab）
    var useClassicTabBar: Bool {
        guard isEnabled else { return false }
        return currentTheme.useClassicTabBar
    }
    
    /// 获取阅读工具栏图标
    func readerToolbarIcon(for button: ReaderToolbarButton, colorScheme: ColorScheme = .light) -> TabIcon {
        guard isEnabled else { return ReaderToolbarIconSet.default[button] }
        if colorScheme == .dark, let darkIcon = currentTheme.darkReaderToolbarIcons?[button] {
            return darkIcon
        }
        return currentTheme.readerToolbarIcons?[button] ?? ReaderToolbarIconSet.default[button]
    }
    
    /// 阅读工具栏图标大小（pt）
    var readerToolbarIconSize: CGFloat {
        guard isEnabled else { return 17 }
        return currentTheme.readerToolbarIconSize ?? 17
    }
    
    /// 当前主题可用的默认封面数量（根据 colorScheme 选深色/亮色）
    func defaultCoverImageCount(colorScheme: ColorScheme = .light) -> Int {
        guard isEnabled else { return 0 }
        return defaultCoverImageDatas(colorScheme: colorScheme).count
    }

    /// 为指定书籍或资源生成稳定的默认封面编号。
    /// 若传入 avoiding，则在封面数量大于 1 且基础编号冲突时切换到稳定备选编号。
    func stableDefaultCoverVariant(
        for key: String,
        colorScheme: ColorScheme = .light,
        avoiding previousVariant: Int? = nil
    ) -> Int? {
        let coverCount = defaultCoverImageCount(colorScheme: colorScheme)
        guard coverCount > 0 else { return nil }

        let baseVariant = stableDefaultCoverHash(for: key) % coverCount
        guard coverCount > 1, previousVariant == baseVariant else {
            return baseVariant
        }

        let alternateOffset = (stableDefaultCoverHash(for: key, salt: "alt") % (coverCount - 1)) + 1
        return (baseVariant + alternateOffset) % coverCount
    }

    /// 自定义默认封面图。
    /// 未传入 variantIndex 时保持原有随机行为；传入后按固定编号返回对应封面。
    func defaultCoverImage(colorScheme: ColorScheme = .light, variantIndex: Int? = nil) -> UIImage? {
        guard isEnabled else { return nil }

        let images = defaultCoverImageDatas(colorScheme: colorScheme)
        guard !images.isEmpty else { return nil }

        if let variantIndex {
            let normalizedIndex = ((variantIndex % images.count) + images.count) % images.count
            return UIImage(data: images[normalizedIndex])
        }

        return currentTheme.randomDefaultCoverImage(colorScheme: colorScheme)
    }
    
    /// 是否强制使用默认封面（忽略书籍自带封面）
    var isForceDefaultCover: Bool {
        guard isEnabled else { return false }
        return currentTheme.forceDefaultCover && !currentTheme.coverImageDatas.isEmpty
    }

    private func defaultCoverImageDatas(colorScheme: ColorScheme) -> [Data] {
        if colorScheme == .dark, !currentTheme.darkCoverImageDatas.isEmpty {
            return currentTheme.darkCoverImageDatas
        }
        return currentTheme.coverImageDatas
    }

    private func stableDefaultCoverHash(for value: String, salt: String = "") -> Int {
        let seed = salt.isEmpty ? value : "\(value)#\(salt)"
        return seed.utf8.reduce(5381) { partial, byte in
            ((partial << 5) &+ partial &+ Int(byte)) & 0x7fffffff
        }
    }
    
    /// 获取指定 Tab 的背景配置
    func background(for tab: TabPage) -> TabBackground {
        guard isEnabled else { return AppTheme.builtInThemes[0].defaultBackground }
        return currentTheme.background(for: tab)
    }
    
    /// 液态玻璃是否禁用
    var disableGlassEffect: Bool {
        guard isEnabled else { return false }
        return currentTheme.disableGlassEffect
    }
    
    /// 透明模式下是否启用毛玻璃
    var enableFrostedGlass: Bool {
        guard isEnabled else { return false }
        return currentTheme.enableFrostedGlass
    }
    
    /// 毛玻璃不透明度
    var frostedGlassOpacity: Double {
        guard isEnabled else { return 0.6 }
        return currentTheme.frostedGlassOpacity
    }
    
    /// 透明模式不透明度
    var transparentModeOpacity: Double {
        guard isEnabled else { return 0 }
        return currentTheme.transparentModeOpacity
    }

    /// 阅读界面工具栏卡片是否跟随透明模式/毛玻璃
    var readerToolbarCardsFollowAppearance: Bool {
        guard isEnabled else { return false }
        return currentTheme.readerToolbarCardsFollowAppearance
    }

    /// 进度条是否跟随透明模式/毛玻璃
    var progressBarsFollowAppearance: Bool {
        guard isEnabled else { return false }
        return currentTheme.progressBarsFollowAppearance
    }

    func contentCardCornerRadius(default defaultValue: CGFloat = AppThemeCardBackground.defaultCornerRadius) -> CGFloat {
        guard isEnabled else { return defaultValue }
        return currentTheme.cardBackground.clampedCornerRadius
    }

    func coverCornerRadius(default defaultValue: CGFloat = AppTheme.defaultCoverCornerRadius) -> CGFloat {
        guard isEnabled else { return defaultValue }
        return currentTheme.clampedCoverCornerRadius
    }

    func cardBackground(for colorScheme: ColorScheme) -> AppThemeResolvedCardBackground? {
        guard isEnabled else { return nil }
        let cardBackground = currentTheme.cardBackground
        guard cardBackground.isEnabled else { return nil }

        let usesDarkImage = colorScheme == .dark && cardBackground.darkBackgroundImageData != nil
        let effectiveScheme: ColorScheme = usesDarkImage ? .dark : .light
        var image: UIImage?
        var cacheKey: String?

        if let data = cardBackground.imageData(for: effectiveScheme) {
            let imageSlot = usesDarkImage ? "dark" : "light"
            let resolvedCacheKey = "\(currentTheme.id)_card_\(imageSlot)_g\(imageCacheGeneration)"
            cacheKey = resolvedCacheKey

            if let cached = bgImageCache[resolvedCacheKey] {
                image = cached
            } else if let decoded = UIImage(data: data) {
                bgImageCache[resolvedCacheKey] = decoded
                image = decoded
            }
        }

        return AppThemeResolvedCardBackground(
            image: image,
            layout: cardBackground.layout(for: effectiveScheme),
            imageMode: cardBackground.imageMode(for: effectiveScheme),
            cacheIdentifier: cacheKey,
            color: cardBackground.backgroundColor(for: colorScheme),
            opacity: cardBackground.clampedBackgroundOpacity,
            borderColor: cardBackground.borderColor(for: colorScheme),
            borderOpacity: cardBackground.clampedBorderOpacity,
            borderWidth: cardBackground.clampedBorderWidth
        )
    }
    
    /// 光晕强度
    var glowIntensity: Double {
        guard isEnabled else { return 0.6 }
        return currentTheme.glowIntensity
    }
    
    /// 全局字体
    var fontFamily: String? {
        guard isEnabled else { return nil }
        return currentTheme.fontFamily
    }
    
    /// SwiftUI 默认字体（用于根视图 .font() 修饰符）
    var defaultFont: Font? {
        guard let family = fontFamily, family != "System" else { return nil }
        return .custom(family, size: 17)
    }
    
    /// 构建 App 字体
    func appFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let family = fontFamily, family != "System" {
            return Font.custom(family, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }
    
    // MARK: - 背景图缓存
    
    private var bgImageCache: [String: UIImage] = [:]
    private var imageCacheGeneration: UInt = 0
    
    func backgroundImage(for tab: TabPage, colorScheme: ColorScheme) -> UIImage? {
        let bg = background(for: tab)
        let themeId = currentTheme.id
        let cacheKey = "\(themeId)_\(tab.rawValue)_\(colorScheme == .dark ? "dark" : "light")"
        
        if let cached = bgImageCache[cacheKey] {
            return cached
        }
        
        let image: UIImage?
        if colorScheme == .dark {
            image = bg.decodedDarkBackgroundImage() ?? bg.decodedBackgroundImage()
        } else {
            image = bg.decodedBackgroundImage()
        }
        
        if let image {
            bgImageCache[cacheKey] = image
        }
        return image
    }
    
    func invalidateImageCache() {
        bgImageCache.removeAll()
        imageCacheGeneration &+= 1
    }

    private func refreshThemeAppearance(appIconName: String? = nil) {
        themeVersion += 1
        invalidateImageCache()
        syncReaderInterfaceSettingsFromCurrentTheme()
        applyUIKitAppearance()
        applyAppIcon(appIconName ?? currentTheme.appIconName)
    }

    private func syncReaderInterfaceSettingsFromCurrentTheme() {
        guard let readerBottomToolbarStyle = currentTheme.readerBottomToolbarStyle else { return }
        if ReadingSettings.shared.readerBottomToolbarStyle != readerBottomToolbarStyle {
            ReadingSettings.shared.readerBottomToolbarStyle = readerBottomToolbarStyle
        }
    }
    
    // MARK: - 主题操作

    /// 切换主题
    func applyTheme(_ theme: AppTheme) {
        currentThemeId = theme.id
        if separateDarkTheme {
            manualThemeIsDark = false
            if followSystemTheme && effectiveSystemDarkMode {
                followSystemTheme = false
            }
        }
        persistThemeSelection(synchronize: true)
        refreshThemeAppearance()
        applyBoundReaderThemeIfNeeded()
    }

    func setFollowSystemTheme(_ isOn: Bool) {
        if isOn {
            followSystemTheme = true
            Task { @MainActor in
                await Task.yield()
                checkAndSwitchAppearance()
            }
        } else if followSystemTheme {
            manualThemeIsDark = effectiveSystemDarkMode
            followSystemTheme = false
        } else {
            followSystemTheme = false
        }
        persistThemeSelection(synchronize: true)
    }

    func activateThemeMode(_ isDark: Bool) {
        guard separateDarkTheme else { return }
        manualThemeIsDark = isDark
        if followSystemTheme && isDark != effectiveSystemDarkMode {
            followSystemTheme = false
        }
        persistThemeSelection(synchronize: true)
        refreshThemeAppearance(appIconName: currentTheme.appIconName)
        applyBoundReaderThemeIfNeeded()
    }

    /// 从外观页选择亮色/深色槽位的主题。与当前系统模式相反时，会自动退出“跟随系统”。
    func selectTheme(_ theme: AppTheme, editingDarkMode: Bool) {
        guard separateDarkTheme else {
            applyTheme(theme)
            return
        }

        manualThemeIsDark = editingDarkMode
        if editingDarkMode {
            darkThemeId = theme.id
        } else {
            currentThemeId = theme.id
        }
        activateThemeMode(editingDarkMode)
    }

    func readerThemeBinding(for appThemeId: String) -> AppThemeReaderBinding? {
        readerThemeBindings[appThemeId]
    }

    func isReaderThemeBindingEnabled(for appThemeId: String) -> Bool {
        let binding = normalizedReaderThemeBinding(readerThemeBindings[appThemeId])
        return binding.isEnabled && bindingHasBoundReaderTheme(binding)
    }

    func boundReaderThemeId(for appThemeId: String, slot: AppThemeReaderBindingSlot) -> String? {
        let binding = normalizedReaderThemeBinding(readerThemeBindings[appThemeId])
        return readerThemeId(in: binding, for: slot)
    }

    func setReaderThemeBindingEnabled(for appThemeId: String, _ isEnabled: Bool) {
        var binding = normalizedReaderThemeBinding(readerThemeBindings[appThemeId])
        if isEnabled && !bindingHasBoundReaderTheme(binding) {
            binding.lightThemeId = fallbackReaderThemeId(for: .light)
            binding.darkThemeId = fallbackReaderThemeId(for: .dark)
        }
        binding.isEnabled = isEnabled
        readerThemeBindings[appThemeId] = binding
        persistReaderThemeBindings(synchronize: true)
        if isEnabled, isAppThemeCurrentlyActive(appThemeId) {
            applyBoundReaderThemeIfNeeded()
        }
    }

    func setBoundReaderTheme(_ readerThemeId: String?, for slot: AppThemeReaderBindingSlot, appThemeId: String) {
        var binding = normalizedReaderThemeBinding(readerThemeBindings[appThemeId])
        switch slot {
        case .light:
            binding.lightThemeId = validReaderThemeId(readerThemeId)
        case .dark:
            binding.darkThemeId = validReaderThemeId(readerThemeId)
        }
        binding.isEnabled = bindingHasBoundReaderTheme(binding)
        readerThemeBindings[appThemeId] = binding
        persistReaderThemeBindings(synchronize: true)
        if binding.isEnabled, isAppThemeCurrentlyActive(appThemeId) {
            applyBoundReaderThemeIfNeeded()
        }
    }

    func setReaderThemeBinding(
        for appThemeId: String,
        lightThemeId: String?,
        darkThemeId: String?,
        isEnabled: Bool,
        applyIfActive: Bool = true
    ) {
        var binding = AppThemeReaderBinding(
            isEnabled: isEnabled,
            lightThemeId: validReaderThemeId(lightThemeId),
            darkThemeId: validReaderThemeId(darkThemeId)
        )
        binding = normalizedReaderThemeBinding(binding)
        binding.isEnabled = isEnabled && bindingHasBoundReaderTheme(binding)
        readerThemeBindings[appThemeId] = binding
        persistReaderThemeBindings(synchronize: true)
        if applyIfActive, binding.isEnabled, isAppThemeCurrentlyActive(appThemeId) {
            applyBoundReaderThemeIfNeeded()
        }
    }

    @discardableResult
    func updateCurrentReaderThemeBindingFromManualSelection(_ readerTheme: ReaderTheme) -> Bool {
        let appThemeId = currentTheme.id
        guard isReaderThemeBindingEnabled(for: appThemeId) else { return false }
        var binding = normalizedReaderThemeBinding(readerThemeBindings[appThemeId])
        binding.isEnabled = true
        if readerTheme.isDark {
            guard binding.darkThemeId != nil else { return false }
            binding.darkThemeId = readerTheme.id
        } else {
            guard binding.lightThemeId != nil else { return false }
            binding.lightThemeId = readerTheme.id
        }
        readerThemeBindings[appThemeId] = binding
        persistReaderThemeBindings(synchronize: true)
        return true
    }

    func migrateReaderThemeBinding(from oldAppThemeId: String, to newAppThemeId: String) {
        guard oldAppThemeId != newAppThemeId,
              let binding = readerThemeBindings.removeValue(forKey: oldAppThemeId) else { return }
        readerThemeBindings[newAppThemeId] = binding
        persistReaderThemeBindings(synchronize: true)
    }

    func removeReaderThemeBinding(for appThemeId: String) {
        guard readerThemeBindings.removeValue(forKey: appThemeId) != nil else { return }
        persistReaderThemeBindings(synchronize: true)
    }

    func removeReaderThemeBindingReferences(to readerThemeId: String) {
        var changed = false
        for (appThemeId, var binding) in readerThemeBindings {
            if binding.lightThemeId == readerThemeId {
                binding.lightThemeId = nil
                changed = true
            }
            if binding.darkThemeId == readerThemeId {
                binding.darkThemeId = nil
                changed = true
            }
            if binding.lightThemeId == nil, binding.darkThemeId == nil {
                binding.isEnabled = false
            }
            readerThemeBindings[appThemeId] = binding
        }
        if changed {
            persistReaderThemeBindings(synchronize: true)
        }
    }

    private func applyBoundReaderThemeIfNeeded(activeColorScheme: ColorScheme? = nil) {
        let appThemeId = currentTheme.id
        guard let binding = readerThemeBindings[appThemeId], binding.isEnabled else { return }
        let normalized = normalizedReaderThemeBinding(binding)
        if normalized != binding {
            readerThemeBindings[appThemeId] = normalized
            persistReaderThemeBindings()
        }
        ThemeManager.shared.applyBoundThemePair(
            lightId: normalized.lightThemeId,
            darkId: normalized.darkThemeId,
            activeColorScheme: activeColorScheme ?? appAppearanceColorScheme
        )
    }

    private func normalizedReaderThemeBinding(_ binding: AppThemeReaderBinding?) -> AppThemeReaderBinding {
        var normalized = binding ?? AppThemeReaderBinding(isEnabled: false, lightThemeId: nil, darkThemeId: nil)
        normalized.lightThemeId = validReaderThemeId(normalized.lightThemeId)
        normalized.darkThemeId = validReaderThemeId(normalized.darkThemeId)
        if !bindingHasBoundReaderTheme(normalized) {
            normalized.isEnabled = false
        }
        return normalized
    }

    private func bindingHasBoundReaderTheme(_ binding: AppThemeReaderBinding) -> Bool {
        binding.lightThemeId != nil || binding.darkThemeId != nil
    }

    private func readerThemeId(in binding: AppThemeReaderBinding, for slot: AppThemeReaderBindingSlot) -> String? {
        switch slot {
        case .light:
            return validReaderThemeId(binding.lightThemeId)
        case .dark:
            return validReaderThemeId(binding.darkThemeId)
        }
    }

    private func fallbackReaderThemeId(for slot: AppThemeReaderBindingSlot) -> String {
        let manager = ThemeManager.shared
        switch slot {
        case .light:
            return validReaderThemeId(manager.lightModeThemeId) ?? "default"
        case .dark:
            return validReaderThemeId(manager.darkModePairId) ?? "dark_default"
        }
    }

    private func validReaderThemeId(_ id: String?) -> String? {
        guard let id, ThemeManager.shared.themes.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func isAppThemeCurrentlyActive(_ appThemeId: String) -> Bool {
        currentTheme.id == appThemeId
    }
    
    /// 保存修改后的主题（更新已有主题）
    func updateTheme(_ theme: AppTheme) {
        guard let index = themes.firstIndex(where: { $0.id == theme.id }) else { return }

        let previous = themes[index]
        let impact = AppThemeUpdateImpact(previous: previous, updated: theme)
        guard impact.hasChanges else { return }

        let updatesActiveTheme = isAppThemeCurrentlyActive(theme.id)
        themes[index] = theme

        if updatesActiveTheme {
            themeVersion += 1

            // 仅在背景图数据变化时清除图片缓存，避免普通滑块调整反复解码图片。
            if backgroundImageDataChanged(old: previous, new: theme) {
                invalidateImageCache()
            }
            if previous.appIconName != theme.appIconName {
                applyAppIcon(theme.appIconName)
            }
            syncReaderInterfaceSettingsFromCurrentTheme()
        }

        save()

        if updatesActiveTheme, impact.requiresUIKitAppearanceRefresh {
            applyUIKitAppearance()
        }
    }

    func resetBuiltInThemeToDefault(id: String) {
        guard let builtIn = AppTheme.builtInThemes.first(where: { $0.id == id }) else { return }
        ThemeFileManager.shared.deleteTheme(id: builtIn.id)
        if let index = themes.firstIndex(where: { $0.id == builtIn.id }) {
            themes[index] = builtIn
        } else {
            themes.append(builtIn)
        }
        sortThemes()
        refreshThemeAppearance(appIconName: currentTheme.appIconName)
        persistThemeSelection(synchronize: true)
    }
    
    /// 检查背景图数据是否有变化
    private func backgroundImageDataChanged(old: AppTheme, new: AppTheme) -> Bool {
        if old.cardBackground.backgroundImageFile != new.cardBackground.backgroundImageFile { return true }
        if old.cardBackground.darkBackgroundImageFile != new.cardBackground.darkBackgroundImageFile { return true }
        if old.cardBackground.backgroundImageData != new.cardBackground.backgroundImageData { return true }
        if old.cardBackground.darkBackgroundImageData != new.cardBackground.darkBackgroundImageData { return true }
        if old.defaultBackground.backgroundImageFile != new.defaultBackground.backgroundImageFile { return true }
        if old.defaultBackground.darkBackgroundImageFile != new.defaultBackground.darkBackgroundImageFile { return true }
        if old.defaultBackground.backgroundImageData != new.defaultBackground.backgroundImageData { return true }
        if old.defaultBackground.darkBackgroundImageData != new.defaultBackground.darkBackgroundImageData { return true }
        for tab in TabPage.allCases {
            let oldBg = old.tabBackgrounds[tab.rawValue]
            let newBg = new.tabBackgrounds[tab.rawValue]
            if oldBg?.backgroundImageFile != newBg?.backgroundImageFile { return true }
            if oldBg?.darkBackgroundImageFile != newBg?.darkBackgroundImageFile { return true }
            if oldBg?.backgroundImageData != newBg?.backgroundImageData { return true }
            if oldBg?.darkBackgroundImageData != newBg?.darkBackgroundImageData { return true }
        }
        return false
    }
    
    // MARK: - App 图标
    
    /// 可用的备选 App 图标列表（name: nil 表示主图标）
    struct AppIconItem: Identifiable {
        let id: String
        let name: String?       // setAlternateIconName 的参数，nil = 主图标
        let displayName: String
        
        var previewImage: UIImage? {
            // App Icon 无法用 UIImage(named:) 直接加载，需要从 Bundle 读取
            if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any] {
                if let name {
                    // 备选图标
                    if let alt = icons["CFBundleAlternateIcons"] as? [String: Any],
                       let entry = alt[name] as? [String: Any],
                       let files = entry["CFBundleIconFiles"] as? [String],
                       let fileName = files.first {
                        return UIImage(named: fileName)
                    }
                } else {
                    // 主图标
                    if let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                       let files = primary["CFBundleIconFiles"] as? [String],
                       let fileName = files.first {
                        return UIImage(named: fileName)
                    }
                }
            }
            // Fallback: 直接尝试用名称加载
            let iconName = name ?? "AppIcon"
            return UIImage(named: iconName) ?? UIImage(named: iconName + "60x60")
        }
    }
    
    /// 所有可用图标（主图标 + 备选图标）
    /// 添加新图标步骤：1. 在 Assets.xcassets 中新建 iOS App Icon 类型的图标集
    /// 2. 在下面的数组中添加对应条目（name 与图标集名称一致）
    static let availableAppIcons: [AppIconItem] = [
        AppIconItem(id: "default", name: nil, displayName: "默认")
        // 示例：AppIconItem(id: "dark", name: "AppIconDark", displayName: "深色"),
        // 示例：AppIconItem(id: "blue", name: "AppIconBlue", displayName: "蓝色"),
    ]
    
    /// 切换 App 图标
    func applyAppIcon(_ iconName: String?) {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let current = UIApplication.shared.alternateIconName
        guard current != iconName else { return }
        UIApplication.shared.setAlternateIconName(iconName) { error in
            if let error {
                print("[AppTheme] 切换图标失败: \(error.localizedDescription)")
            }
        }
    }
    
    /// 保存当前配置为新自定义主题
    func saveAsNewTheme(name: String, basedOn theme: AppTheme) -> AppTheme {
        let newTheme = saveCustomTheme(name: name, basedOn: theme)
        currentThemeId = newTheme.id
        if separateDarkTheme && !followSystemTheme {
            manualThemeIsDark = false
        }
        refreshThemeAppearance()
        performSave()
        return newTheme
    }

    func saveAsNewTheme(name: String, basedOn theme: AppTheme, editingDarkMode: Bool) -> AppTheme {
        let newTheme = saveCustomTheme(name: name, basedOn: theme)
        selectTheme(newTheme, editingDarkMode: editingDarkMode)
        performSave()
        return newTheme
    }

    private func saveCustomTheme(name: String, basedOn theme: AppTheme) -> AppTheme {
        var newTheme = theme
        newTheme.id = UUID().uuidString
        newTheme.name = name
        newTheme.isBuiltIn = false
        if newTheme.readerBottomToolbarStyle == nil {
            newTheme.readerBottomToolbarStyle = ReadingSettings.shared.readerBottomToolbarStyle
        }
        themes.append(newTheme)
        sortThemes()
        return newTheme
    }

    /// 删除自定义主题
    func deleteTheme(id: String) {
        guard let theme = themes.first(where: { $0.id == id }), !theme.isBuiltIn else { return }
        themes.removeAll(where: { $0.id == id })
        removeReaderThemeBinding(for: id)
        if currentThemeId == id {
            currentThemeId = AppTheme.builtInThemes[0].id
        }
        if darkThemeId == id {
            darkThemeId = currentThemeId
        }
        refreshThemeAppearance()
        performSave()
    }
    
    /// 导出主题为 .qitheme ZIP 文件，返回临时文件 URL
    func exportTheme(_ theme: AppTheme) throws -> URL {
        flushPendingSave()
        ThemeManager.shared.updateCurrentThemeIfNeeded()
        var latestTheme = themes.first(where: { $0.id == theme.id }) ?? theme
        if latestTheme.readerBottomToolbarStyle == nil {
            latestTheme.readerBottomToolbarStyle = ReadingSettings.shared.readerBottomToolbarStyle
        }
        return try ThemeFileManager.shared.exportThemeAsZip(latestTheme)
    }
    
    /// 从 .qitheme 或 .red（Red App）文件导入主题
    func importTheme(from url: URL) throws -> AppTheme {
        let readerThemeBindingsBeforeImport = readerThemeBindings
        var theme: AppTheme
        if ThemeFileManager.shared.isRedThemeFile(url) {
            theme = try ThemeFileManager.shared.importThemeFromRedArchive(url)
        } else {
            theme = try ThemeFileManager.shared.importThemeFromZip(url)
        }
        // 确保导入的主题不会与已有主题冲突
        theme.isBuiltIn = false
        if themes.contains(where: { $0.id == theme.id }) {
            let newId = UUID().uuidString
            let originalId = theme.id
            let importedBinding = readerThemeBindings[originalId]
            let previousBinding = readerThemeBindingsBeforeImport[originalId]
            // 需要迁移目录
            try? ThemeFileManager.shared.renameTheme(from: originalId, to: newId)
            if importedBinding != previousBinding {
                if let importedBinding {
                    readerThemeBindings[newId] = importedBinding
                }
                if let previousBinding {
                    readerThemeBindings[originalId] = previousBinding
                } else {
                    readerThemeBindings.removeValue(forKey: originalId)
                }
                persistReaderThemeBindings(synchronize: true)
            }
            theme.id = newId
        }
        themes.append(theme)
        sortThemes()
        performSave()
        return theme
    }
    
    // MARK: - UIKit Appearance
    
    func applyUIKitAppearance() {
        let navAppearance = configuredNavigationBarAppearance()
        guard let family = fontFamily, family != "System" else {
            UINavigationBar.appearance().standardAppearance = navAppearance
            UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
            applyGlobalTabBarAppearance()
            
            let barButtonAttrs: [NSAttributedString.Key: Any] = [.foregroundColor: uiPrimaryTextColor]
            UIBarButtonItem.appearance().setTitleTextAttributes(barButtonAttrs, for: .normal)
            UIBarButtonItem.appearance().setTitleTextAttributes(barButtonAttrs, for: .highlighted)
            
            let segAttrs: [NSAttributedString.Key: Any] = [.foregroundColor: uiPrimaryTextColor]
            UISegmentedControl.appearance().setTitleTextAttributes(segAttrs, for: .normal)
            UISegmentedControl.appearance().setTitleTextAttributes(segAttrs, for: .selected)
            
            refreshExistingWindows(navAppearance: navAppearance)
            return
        }
        
        // 导航栏标题按钮字体
        let buttonFont = UIFont(name: family, size: 17) ?? .systemFont(ofSize: 17)
        navAppearance.buttonAppearance.normal.titleTextAttributes[.font] = buttonFont
        if #available(iOS 26.0, *) {
            navAppearance.prominentButtonAppearance.normal.titleTextAttributes[.font] = buttonFont
        } else {
            navAppearance.doneButtonAppearance.normal.titleTextAttributes[.font] = buttonFont
        }
        
        if let font = UIFont(name: family, size: 17) {
            navAppearance.titleTextAttributes[.font] = font
        }
        if let largeFont = UIFont(name: family, size: 34) {
            navAppearance.largeTitleTextAttributes[.font] = largeFont
        }
        
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        applyGlobalTabBarAppearance()
        
        // BarButtonItem 字体（影响 toolbar 和 navigation bar 上的文字按钮）
        let barButtonAttrs: [NSAttributedString.Key: Any] = [
            .font: buttonFont,
            .foregroundColor: uiPrimaryTextColor
        ]
        UIBarButtonItem.appearance().setTitleTextAttributes(barButtonAttrs, for: .normal)
        UIBarButtonItem.appearance().setTitleTextAttributes(barButtonAttrs, for: .highlighted)
        
        // SegmentedControl 字体（影响 Picker(.segmented) 分段选择器）
        let segFont = UIFont(name: family, size: 13) ?? .systemFont(ofSize: 13)
        let segAttrs: [NSAttributedString.Key: Any] = [
            .font: segFont,
            .foregroundColor: uiPrimaryTextColor
        ]
        UISegmentedControl.appearance().setTitleTextAttributes(segAttrs, for: .normal)
        UISegmentedControl.appearance().setTitleTextAttributes(segAttrs, for: .selected)
        
        refreshExistingWindows(navAppearance: navAppearance)
    }

    private var currentUIKitColorScheme: ColorScheme {
        appAppearanceColorScheme
    }

    private var uiPrimaryTextColor: UIColor {
        UIColor(primaryTextColor(for: currentUIKitColorScheme))
    }

    private var uiAccentColor: UIColor {
        UIColor(accentColor(for: currentUIKitColorScheme))
    }

    private func configuredNavigationBarAppearance() -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()

        let primaryColor = uiPrimaryTextColor
        appearance.titleTextAttributes[.foregroundColor] = primaryColor
        appearance.largeTitleTextAttributes[.foregroundColor] = primaryColor
        appearance.buttonAppearance.normal.titleTextAttributes[.foregroundColor] = primaryColor
        if #available(iOS 26.0, *) {
            appearance.prominentButtonAppearance.normal.titleTextAttributes[.foregroundColor] = primaryColor
        } else {
            appearance.doneButtonAppearance.normal.titleTextAttributes[.foregroundColor] = primaryColor
        }
        return appearance
    }

    private var tabBarTitleAttributes: [NSAttributedString.Key: Any] {
        guard !isTabTextHidden else {
            return [
                .foregroundColor: UIColor.clear,
                .font: UIFont.systemFont(ofSize: 1)
            ]
        }
        var attrs: [NSAttributedString.Key: Any] = [:]
        if let family = fontFamily, family != "System" {
            attrs[.font] = UIFont(name: family, size: 10) ?? .systemFont(ofSize: 10)
        }
        return attrs
    }

    private var selectedTabBarTitleAttributes: [NSAttributedString.Key: Any] {
        guard !isTabTextHidden else {
            return [
                .foregroundColor: UIColor.clear,
                .font: UIFont.systemFont(ofSize: 1)
            ]
        }
        var attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: uiAccentColor
        ]
        if let family = fontFamily, family != "System" {
            attrs[.font] = UIFont(name: family, size: 10) ?? .systemFont(ofSize: 10)
        }
        return attrs
    }

    private var tabBarTitlePositionAdjustment: UIOffset {
        isTabTextHidden ? UIOffset(horizontal: 0, vertical: 1000) : .zero
    }

    private func applyGlobalTabBarAppearance() {
        // 保留系统液态玻璃材质，只更新图标和文字外观。
        let itemAppearance = UITabBarItem.appearance()
        applyTabBarItemAppearance(to: itemAppearance)
        UITabBar.appearance().tintColor = uiAccentColor
        UITabBar.appearance().unselectedItemTintColor = nil
    }

    private func applyTabBarItemAppearance(to item: UITabBarItem) {
        let attrs = tabBarTitleAttributes
        let selectedAttrs = selectedTabBarTitleAttributes
        item.setTitleTextAttributes(attrs, for: .normal)
        item.setTitleTextAttributes(selectedAttrs, for: .selected)
        item.setTitleTextAttributes(attrs, for: .disabled)
        item.setTitleTextAttributes(selectedAttrs, for: .focused)
        item.titlePositionAdjustment = tabBarTitlePositionAdjustment
    }
    
    /// 将最新外观直接应用到已存在的 UIKit 栏，不改变 SwiftUI 根视图的挂载关系。
    private func refreshExistingWindows(navAppearance: UINavigationBarAppearance? = nil) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let navAppearance {
                    applyNavBarAppearance(in: window, appearance: navAppearance)
                }
                applyTabBarAppearance(in: window)
                window.setNeedsLayout()
                window.layoutIfNeeded()
            }
        }
    }
    
    private func applyNavBarAppearance(in view: UIView, appearance: UINavigationBarAppearance) {
        if let navBar = view as? UINavigationBar {
            navBar.standardAppearance = appearance
            navBar.scrollEdgeAppearance = appearance
            navBar.setNeedsLayout()
        }
        for subview in view.subviews {
            applyNavBarAppearance(in: subview, appearance: appearance)
        }
    }

    private func applyTabBarAppearance(in view: UIView) {
        if let tabBar = view as? UITabBar {
            tabBar.tintColor = uiAccentColor
            tabBar.unselectedItemTintColor = nil
            tabBar.items?.forEach { applyTabBarItemAppearance(to: $0) }
            tabBar.setNeedsLayout()
        }
        for subview in view.subviews {
            applyTabBarAppearance(in: subview)
        }
    }
    
    // MARK: - 图片处理
    
    /// 将任意图片裁剪为居中方形并缩放为 Tab 图标
    static func processTabIcon(_ image: UIImage) -> Data? {
        let size: CGFloat = 180  // 60pt @3x
        // cgImage.cropping 在像素坐标系下工作，须乘以 scale
        let scale = image.scale
        let minDim = min(image.size.width * scale, image.size.height * scale)
        let cropRect = CGRect(
            x: (image.size.width * scale - minDim) / 2,
            y: (image.size.height * scale - minDim) / 2,
            width: minDim, height: minDim
        )
        
        guard let cgImage = image.cgImage?.cropping(to: cropRect) else { return nil }
        
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        let resized = renderer.image { _ in
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: CGSize(width: size, height: size)))
        }
        return resized.pngData()
    }
    
    /// 处理背景图片（限制最大尺寸 + JPEG 压缩）→ 返回 JPEG Data
    static func processBackgroundImage(_ image: UIImage, maxSize: CGFloat = 800) -> Data? {
        let scale = min(1.0, maxSize / max(image.size.width, image.size.height))
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        
        let renderer = UIGraphicsImageRenderer(size: newSize)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        
        return resized.jpegData(compressionQuality: 0.7)
    }
    
    /// 处理默认封面图片（裁剪为 3:4 比例）→ 透明 PNG 保留透明度，不透明图用 JPEG 压缩
    static func processCoverImage(_ image: UIImage, maxHeight: CGFloat = 600) -> Data? {
        let targetRatio: CGFloat = 3.0 / 4.0
        // cgImage.cropping 在像素坐标系下工作，须乘以 scale
        let scale = image.scale
        let srcW = image.size.width * scale
        let srcH = image.size.height * scale
        let srcRatio = srcW / srcH
        
        let cropRect: CGRect
        if srcRatio > targetRatio {
            // 图片太宽，裁剪两侧
            let cropW = srcH * targetRatio
            cropRect = CGRect(x: (srcW - cropW) / 2, y: 0, width: cropW, height: srcH)
        } else {
            // 图片太高，裁剪上下
            let cropH = srcW / targetRatio
            cropRect = CGRect(x: 0, y: (srcH - cropH) / 2, width: srcW, height: cropH)
        }
        
        guard let cgImage = image.cgImage?.cropping(to: cropRect) else { return nil }
        
        let h = min(maxHeight, CGFloat(cgImage.height))
        let w = h * targetRatio
        let newSize = CGSize(width: w, height: h)
        
        // 检测图片是否包含 alpha 通道
        let hasAlpha: Bool = {
            let info = cgImage.alphaInfo
            return info == .first || info == .last
                || info == .premultipliedFirst || info == .premultipliedLast
        }()
        
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = !hasAlpha
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { ctx in
            if !hasAlpha {
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: newSize))
            }
            UIImage(cgImage: cgImage).draw(in: CGRect(origin: .zero, size: newSize))
        }
        
        if hasAlpha {
            return resized.pngData()
        } else {
            return resized.jpegData(compressionQuality: 0.8)
        }
    }
    
    // MARK: - 持久化
    
    private let defaults = UserDefaults.standard
    private let currentThemeKey = "appTheme_currentId"
    private let enabledKey = "appTheme_enabled"
    private let separateDarkThemeKey = "appTheme_separateDark"
    private let followSystemThemeKey = "appTheme_followSystem"
    private let darkThemeIdKey = "appTheme_darkThemeId"
    private let manualThemeIsDarkKey = "appTheme_manualThemeIsDark"
    
    private var saveTask: Task<Void, Never>?
    private var isRestoringThemeSelection = true
    
    private init() {
        themes = AppTheme.builtInThemes
        loadReaderThemeBindings()
        load()
        repairThemeSelectionAfterLoad()
        isRestoringThemeSelection = false
        persistThemeSelection()
        syncReaderInterfaceSettingsFromCurrentTheme()
    }

    /// 备份恢复写入主题目录和 UserDefaults 后热重载外观主题。
    func reloadFromDisk() {
        saveTask?.cancel()
        saveTask = nil
        isRestoringThemeSelection = true
        themes = AppTheme.builtInThemes
        loadReaderThemeBindings()
        load()
        repairThemeSelectionAfterLoad()
        isRestoringThemeSelection = false
        invalidateImageCache()
        persistThemeSelection()
        syncReaderInterfaceSettingsFromCurrentTheme()
        refreshThemeAppearance()
    }
    
    // MARK: - 深色模式外观跟踪
    
    private static func specifiedInterfaceStyle(_ style: UIUserInterfaceStyle) -> UIUserInterfaceStyle? {
        switch style {
        case .light, .dark:
            return style
        default:
            return nil
        }
    }

    /// 检查系统外观并切换主题
    func checkAndSwitchAppearance() {
        guard let style = resolvedSystemUserInterfaceStyle else { return }
        applyObservedSystemAppearance(style, source: "appTheme.check")
    }
    
    @discardableResult
    func applyObservedSystemAppearance(_ style: UIUserInterfaceStyle, source: String) -> Bool {
        guard let specifiedStyle = Self.specifiedInterfaceStyle(style) else { return false }
        guard preferredColorSchemeOverride == nil else {
            Logger.debug("[AppTheme] observed appearance skipped forced source=\(source)", module: .general)
            return false
        }

        let resolvedIsDark = specifiedStyle == .dark
        guard isSystemDarkMode != resolvedIsDark else {
            Logger.debug("[AppTheme] observed appearance no-op dark=\(resolvedIsDark ? 1 : 0) source=\(source)", module: .general)
            return false
        }

        isSystemDarkMode = resolvedIsDark
        if separateDarkTheme && followSystemTheme {
            refreshThemeAppearance()
        }
        applyBoundReaderThemeIfNeeded(activeColorScheme: resolvedIsDark ? .dark : .light)
        return true
    }

    /// 兼容旧调用：不再信任 SwiftUI colorScheme，只在取不到真实系统状态时使用入参。
    func updateSystemDarkMode(_ isDark: Bool) {
        let style = resolvedSystemUserInterfaceStyle ?? (isDark ? .dark : .light)
        applyObservedSystemAppearance(style, source: "appTheme.legacyUpdate")
    }
    
    /// 为深色模式设置主题（仅在 separateDarkTheme 开启时调用）
    func applyDarkTheme(_ theme: AppTheme) {
        darkThemeId = theme.id
        activateThemeMode(true)
    }

    private var effectiveSystemDarkMode: Bool {
        guard preferredColorSchemeOverride == nil else {
            return isSystemDarkMode
        }
        guard let style = resolvedSystemUserInterfaceStyle else {
            return isSystemDarkMode
        }
        return style == .dark
    }

    /// 读取设备/模拟器当前系统外观。
    /// 不使用 windowScene.traitCollection；它可能被阅读器 preferredColorScheme 覆盖。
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

    private func validThemeId(_ id: String?) -> String? {
        guard let id, themes.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private func repairThemeSelectionAfterLoad() {
        if !themes.contains(where: { $0.id == currentThemeId }) {
            currentThemeId = AppTheme.builtInThemes[0].id
        }
        if let darkThemeId, !themes.contains(where: { $0.id == darkThemeId }) {
            self.darkThemeId = currentThemeId
        }
        if separateDarkTheme, darkThemeId == nil {
            darkThemeId = currentThemeId
        }
        if !separateDarkTheme {
            manualThemeIsDark = false
        }
    }

    private func save() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await RuntimeSleep.sleep(for: .seconds(0.3))
            guard !Task.isCancelled, let self else { return }
            self.performSave()
        }
    }

    func flushPendingSave() {
        guard saveTask != nil else {
            persistThemeSelection(synchronize: true)
            return
        }
        saveTask?.cancel()
        saveTask = nil
        performSave()
    }
    
    private func performSave() {
        persistThemeSelection()

        guard AppRuntime.isRunningUnitTests || UIApplication.shared.isProtectedDataAvailable else {
            Logger.warning("受保护数据不可用，跳过 App 主题保存，避免默认值覆盖已保存主题", module: .general)
            return
        }

        let tfm = ThemeFileManager.shared
        
        // 保存自定义主题到文件系统
        let customThemes = themes.filter { !$0.isBuiltIn }
        for theme in customThemes {
            try? tfm.saveTheme(theme)
        }
        
        // 保存内置主题的覆盖数据到文件系统
        let builtInOverrides = themes.filter { $0.isBuiltIn && !AppTheme.builtInThemes.contains($0) }
        for override in builtInOverrides {
            try? tfm.saveTheme(override)
        }
        // 清理已删除的覆盖目录
        let activeIds = Set(customThemes.map(\.id)).union(builtInOverrides.map(\.id))
        tfm.cleanupOrphanedThemes(activeIds: activeIds)
    }

    /// 排序主题：内置主题保持定义顺序，自定义主题按名称字母排序
    private func sortThemes() {
        let builtInIds = Set(AppTheme.builtInThemes.map(\.id))
        let builtInOverrides = themes.filter { builtInIds.contains($0.id) }
        let customThemes = themes.filter { !builtInIds.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let orderedBuiltIns = AppTheme.builtInThemes.compactMap { builtIn in
            builtInOverrides.first(where: { $0.id == builtIn.id })
        }
        themes = orderedBuiltIns + customThemes
    }

    private func persistThemeSelection(synchronize: Bool = false) {
        defaults.set(isEnabled, forKey: enabledKey)
        defaults.set(currentThemeId, forKey: currentThemeKey)
        defaults.set(separateDarkTheme, forKey: separateDarkThemeKey)
        defaults.set(followSystemTheme, forKey: followSystemThemeKey)
        if let darkThemeId {
            defaults.set(darkThemeId, forKey: darkThemeIdKey)
        } else {
            defaults.removeObject(forKey: darkThemeIdKey)
        }
        defaults.set(manualThemeIsDark, forKey: manualThemeIsDarkKey)
        if synchronize {
            defaults.synchronize()
        }
    }

    private func loadReaderThemeBindings() {
        guard let data = defaults.data(forKey: Self.readerThemeBindingsStorageKey),
              let decoded = try? JSONDecoder().decode([String: AppThemeReaderBinding].self, from: data) else {
            readerThemeBindings = [:]
            return
        }
        readerThemeBindings = decoded
    }

    private func persistReaderThemeBindings(synchronize: Bool = false) {
        if readerThemeBindings.isEmpty {
            defaults.removeObject(forKey: Self.readerThemeBindingsStorageKey)
        } else if let data = try? JSONEncoder().encode(readerThemeBindings) {
            defaults.set(data, forKey: Self.readerThemeBindingsStorageKey)
        }
        if synchronize {
            defaults.synchronize()
        }
    }
    
    private func load() {
        loadThemeSelection()

        let tfm = ThemeFileManager.shared
        
        // 先检查是否需要从旧 UserDefaults 格式迁移
        migrateFromUserDefaultsIfNeeded()
        
        // 先从内置主题开始
        var loadedThemes = AppTheme.builtInThemes
        
        // 从文件系统加载内置主题覆盖
        for (idx, builtIn) in loadedThemes.enumerated() {
            if let override = try? tfm.loadTheme(id: builtIn.id) {
                loadedThemes[idx] = override
            }
        }
        
        // 从文件系统加载自定义主题
        let customThemes = tfm.loadAllCustomThemes(excludeIds: Set(loadedThemes.map(\.id)))
        loadedThemes.append(contentsOf: customThemes)
        
        themes = loadedThemes
        sortThemes()
        
        // 加载当前主题 ID
        if let savedId = defaults.string(forKey: currentThemeKey),
           themes.contains(where: { $0.id == savedId }) {
            currentThemeId = savedId
        }

        // 迁移旧 BackgroundColorMixer 数据
        migrateFromBackgroundColorMixer()

        migrateLegacyBookshelfGridColumnsIfNeeded()
        
        // 应用 UIKit 外观
        applyUIKitAppearance()
    }

    private func migrateLegacyBookshelfGridColumnsIfNeeded() {
        guard !defaults.bool(forKey: Self.bookshelfSettingsMigrationKey) else { return }
        guard let legacyValue = defaults.object(forKey: Self.legacyBookshelfGridColumnsKey) as? Int else {
            defaults.set(true, forKey: Self.bookshelfSettingsMigrationKey)
            return
        }

        let columnCount = BookshelfGridColumnSetting.sanitize(legacyValue)
        var themeIds = Set([currentThemeId])
        if separateDarkTheme, let darkThemeId {
            themeIds.insert(darkThemeId)
        }

        let changedThemes = themes.indices.compactMap { index -> AppTheme? in
            guard themeIds.contains(themes[index].id),
                  themes[index].bookshelfGridColumnCount != columnCount else { return nil }
            themes[index].bookshelfGridColumnCount = columnCount
            return themes[index]
        }

        do {
            for theme in changedThemes {
                try ThemeFileManager.shared.saveTheme(theme)
            }
            defaults.removeObject(forKey: Self.legacyBookshelfGridColumnsKey)
            defaults.set(true, forKey: Self.bookshelfSettingsMigrationKey)
        } catch {
            Logger.warning("迁移书架网格列数失败: \(error.localizedDescription)", module: .general)
        }
    }

    private func loadThemeSelection() {
        isEnabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        currentThemeId = AppTheme.builtInThemes[0].id
        if let savedId = defaults.string(forKey: currentThemeKey) {
            currentThemeId = savedId
        }
        darkThemeId = defaults.string(forKey: darkThemeIdKey)
        separateDarkTheme = defaults.bool(forKey: separateDarkThemeKey)
        followSystemTheme = defaults.object(forKey: followSystemThemeKey) as? Bool ?? true
        manualThemeIsDark = defaults.object(forKey: manualThemeIsDarkKey) as? Bool ?? false
    }
    
    /// 从旧版 UserDefaults JSON 格式迁移到文件系统
    private func migrateFromUserDefaultsIfNeeded() {
        let oldThemesKey = "appThemes_v1"
        guard !defaults.bool(forKey: "appTheme_v2_migrated") else { return }
        
        let tfm = ThemeFileManager.shared
        
        // 迁移自定义主题
        if let data = defaults.data(forKey: oldThemesKey),
           let oldCustom = try? JSONDecoder().decode([AppTheme].self, from: data) {
            for theme in oldCustom {
                try? tfm.saveTheme(theme)
            }
        }
        
        // 迁移内置主题覆盖
        if let data = defaults.data(forKey: "\(oldThemesKey)_builtInOverrides"),
           let overrides = try? JSONDecoder().decode([AppTheme].self, from: data) {
            for override in overrides {
                try? tfm.saveTheme(override)
            }
        }
        
        defaults.set(true, forKey: "appTheme_v2_migrated")
        // 不删除旧数据，留作回退
    }
    
    private func migrateFromBackgroundColorMixer() {
        // 如果已经有自定义主题或已经迁移过，跳过
        guard defaults.object(forKey: "bgMixer_enabled") != nil,
              !defaults.bool(forKey: "appTheme_migrated") else { return }
        
        let isEnabled = defaults.object(forKey: "bgMixer_enabled") as? Bool ?? true
        guard isEnabled else {
            defaults.set(true, forKey: "appTheme_migrated")
            return
        }
        
        // 读取旧数据
        let lightPrimary: Color
        let lightSecondary: Color
        let darkPrimary: Color
        let darkSecondary: Color
        
        if let hex = defaults.string(forKey: "bgMixer_lightPrimary") {
            lightPrimary = Color(hex: hex)
        } else {
            lightPrimary = AppTheme.builtInThemes[0].defaultBackground.lightPrimaryColor
        }
        if let hex = defaults.string(forKey: "bgMixer_lightSecondary") {
            lightSecondary = Color(hex: hex)
        } else {
            lightSecondary = AppTheme.builtInThemes[0].defaultBackground.lightSecondaryColor
        }
        if let hex = defaults.string(forKey: "bgMixer_darkPrimary") {
            darkPrimary = Color(hex: hex)
        } else {
            darkPrimary = AppTheme.builtInThemes[0].defaultBackground.darkPrimaryColor
        }
        if let hex = defaults.string(forKey: "bgMixer_darkSecondary") {
            darkSecondary = Color(hex: hex)
        } else {
            darkSecondary = AppTheme.builtInThemes[0].defaultBackground.darkSecondaryColor
        }
        
        let glowIntensity = defaults.object(forKey: "bgMixer_glowIntensity") as? Double ?? 0.6
        let disableGlass = defaults.bool(forKey: "bgMixer_disableGlassEffect")
        
        // 读取背景图
        var bgData: Data? = nil
        var darkBgData: Data? = nil
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        
        if defaults.bool(forKey: "bgMixer_useBackgroundImage") {
            let bgURL = docs.appendingPathComponent("bgMixer_background.jpg")
            if let image = UIImage(contentsOfFile: bgURL.path) {
                bgData = Self.processBackgroundImage(image)
            }
        }
        if defaults.bool(forKey: "bgMixer_useDarkBackgroundImage") {
            let darkBgURL = docs.appendingPathComponent("bgMixer_dark_background.jpg")
            if let image = UIImage(contentsOfFile: darkBgURL.path) {
                darkBgData = Self.processBackgroundImage(image)
            }
        }
        
        let bgOpacity = defaults.object(forKey: "bgMixer_bgImageOpacity") as? Double ?? 0.3
        let darkBgOpacity = defaults.object(forKey: "bgMixer_darkBgImageOpacity") as? Double ?? 0.3
        
        let migratedTheme = AppTheme(
            id: UUID().uuidString,
            name: "迁移主题",
            isBuiltIn: false,
            accentColorHex: "007AFF",
            darkAccentColorHex: nil,
            fontFamily: nil,
            tabIcons: .default,
            selectedTabIcons: nil,
            hideTabText: nil,
            disableGlassEffect: disableGlass,
            glowIntensity: glowIntensity,
            defaultBackground: TabBackground(
                lightPrimary: lightPrimary,
                lightSecondary: lightSecondary,
                darkPrimary: darkPrimary,
                darkSecondary: darkSecondary,
                backgroundImageData: bgData,
                backgroundImageOpacity: bgOpacity,
                darkBackgroundImageData: darkBgData,
                darkBackgroundImageOpacity: darkBgOpacity
            ),
            tabBackgrounds: [:]
        )
        
        themes.append(migratedTheme)
        currentThemeId = migratedTheme.id
        
        // 标记已迁移
        defaults.set(true, forKey: "appTheme_migrated")
        performSave()
        
        // 清理旧键
        let oldKeys = [
            "bgMixer_enabled", "bgMixer_glowIntensity", "bgMixer_disableGlassEffect",
            "bgMixer_useBackgroundImage", "bgMixer_bgImageOpacity",
            "bgMixer_useDarkBackgroundImage", "bgMixer_darkBgImageOpacity",
            "bgMixer_lightPrimary", "bgMixer_lightSecondary",
            "bgMixer_darkPrimary", "bgMixer_darkSecondary"
        ]
        for key in oldKeys {
            defaults.removeObject(forKey: key)
        }
    }
}
