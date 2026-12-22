import SwiftUI
import UIKit

enum LFGlassShape {
    case capsule
    case circle
    case rect(cornerRadius: CGFloat)
}

extension View {
    /// Keep reader controls visible and interactive before Liquid Glass is available.
    @ViewBuilder
    func lfGlassEffect(interactive: Bool = true, clear: Bool = false, tint: Color? = nil, in shape: LFGlassShape = .capsule) -> some View {
        if #available(iOS 26.0, *) {
            switch shape {
            case .capsule:
                if clear {
                    self.glassEffect(.clear.tint(tint).interactive(interactive), in: .capsule)
                } else {
                    self.glassEffect(.regular.tint(tint).interactive(interactive), in: .capsule)
                }
            case .circle:
                if clear {
                    self.glassEffect(.clear.tint(tint).interactive(interactive), in: .circle)
                } else {
                    self.glassEffect(.regular.tint(tint).interactive(interactive), in: .circle)
                }
            case .rect(let cornerRadius):
                if clear {
                    self.glassEffect(.clear.tint(tint).interactive(interactive), in: .rect(cornerRadius: cornerRadius))
                } else {
                    self.glassEffect(.regular.tint(tint).interactive(interactive), in: .rect(cornerRadius: cornerRadius))
                }
            }
        } else {
            switch shape {
            case .capsule:
                self.background(.ultraThinMaterial, in: Capsule())
                    .background((tint ?? .clear).opacity(0.2), in: Capsule())
            case .circle:
                self.background(.ultraThinMaterial, in: Circle())
                    .background((tint ?? .clear).opacity(0.2), in: Circle())
            case .rect(let cornerRadius):
                self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                    .background((tint ?? .clear).opacity(0.2), in: RoundedRectangle(cornerRadius: cornerRadius))
            }
        }
    }
}

// MARK: - iOS 26 Glass 辅助

@MainActor
enum AppThemeSurface {
    static func fill(opacity: Double = 0.68, followsAppearance: Bool = true) -> Color {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            return Color(.systemBackground).opacity(AppThemeManager.shared.transparentModeOpacity)
        }
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.systemBackground.withAlphaComponent(opacity)
                : UIColor.white.withAlphaComponent(opacity)
        })
    }

    static func subtleFill(opacity: Double = 0.54, followsAppearance: Bool = true) -> Color {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            return Color(.systemBackground).opacity(AppThemeManager.shared.transparentModeOpacity)
        }
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.secondarySystemBackground.withAlphaComponent(opacity)
                : UIColor.white.withAlphaComponent(opacity)
        })
    }
}

/// 玻璃圆角卡片修饰器（用于顶部/底部工具栏）
struct GlassCardModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    var cornerRadius: CGFloat = 22
    enum Level { case regular, clear }
    var level: Level = .regular
    var followsAppearance: Bool = true

    func body(content: Content) -> some View {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius).fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
        } else if followsAppearance, AppThemeManager.shared.enableFrostedGlass {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            switch level {
            case .regular:
                content.lfGlassEffect(in: .rect(cornerRadius: cornerRadius))
            case .clear:
                content.lfGlassEffect(clear: true, in: .rect(cornerRadius: cornerRadius))
            }
        }
    }
}

/// 阅读界面工具栏卡片：默认不跟随外观主题的透明模式/毛玻璃。
struct ReaderToolbarCardModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    var cornerRadius: CGFloat = 22
    var level: GlassCardModifier.Level = .regular

    func body(content: Content) -> some View {
        content.modifier(
            GlassCardModifier(
                cornerRadius: cornerRadius,
                level: level,
                followsAppearance: AppThemeManager.shared.readerToolbarCardsFollowAppearance
            )
        )
    }
}

struct AppThemeCardBackgroundImageView: UIViewRepresentable {
    let image: UIImage
    let layout: HighlightBackgroundImageLayout
    let imageMode: AppThemeCardBackgroundImageMode
    let cacheIdentifier: String?

    func makeUIView(context: Context) -> RenderView {
        RenderView(frame: .zero)
    }

    func updateUIView(_ uiView: RenderView, context: Context) {
        uiView.configure(
            sourceImage: image,
            layout: layout,
            imageMode: imageMode,
            cacheIdentifier: cacheIdentifier
        )
    }

    final class RenderView: UIImageView {
        private var sourceImage: UIImage?
        private var imageLayout: HighlightBackgroundImageLayout = .default
        private var imageMode: AppThemeCardBackgroundImageMode = .nineSlice
        private var sourceCacheIdentifier: String?
        private var renderedSize: CGSize = .zero
        private var renderedScale: CGFloat = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            contentMode = .scaleToFill
            isOpaque = false
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func configure(
            sourceImage: UIImage,
            layout: HighlightBackgroundImageLayout,
            imageMode: AppThemeCardBackgroundImageMode,
            cacheIdentifier: String?
        ) {
            let sourceChanged = self.sourceImage !== sourceImage
            let layoutChanged = imageLayout != layout
            let modeChanged = self.imageMode != imageMode

            self.sourceImage = sourceImage
            imageLayout = layout
            self.imageMode = imageMode
            sourceCacheIdentifier = cacheIdentifier

            guard sourceChanged || layoutChanged || modeChanged else { return }
            renderedSize = .zero
            renderedScale = 0
            updateSnapshotIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateSnapshotIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateSnapshotIfNeeded()
        }

        private func updateSnapshotIfNeeded() {
            guard let sourceImage, bounds.width > 0, bounds.height > 0 else { return }
            let displayScale = max(traitCollection.displayScale, 1)
            let size = bounds.size
            guard renderedSize != size || renderedScale != displayScale || image == nil else { return }

            image = AppThemeCardBackgroundSnapshotCache.shared.snapshot(
                sourceImage: sourceImage,
                layout: imageLayout,
                imageMode: imageMode,
                cacheIdentifier: sourceCacheIdentifier,
                size: size,
                displayScale: displayScale
            )
            renderedSize = size
            renderedScale = displayScale
        }
    }
}

enum AppThemeContentCardFallbackStyle {
    case list
    case book
    case stats
}

struct AppThemeContentCardStyleModifier: ViewModifier {
    let defaultCornerRadius: CGFloat
    let fallbackStyle: AppThemeContentCardFallbackStyle
    /// 指定圆角时覆盖主题里的卡片圆角（设置页等需要更圆的行卡片时用）
    var cornerRadiusOverride: CGFloat? = nil

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeManager = AppThemeManager.shared

    /// 卡片圆角：显式覆盖 > 主题设置 > 传入默认值
    private var resolvedCornerRadius: CGFloat {
        if let cornerRadiusOverride { return cornerRadiusOverride }
        return themeManager.contentCardCornerRadius(default: defaultCornerRadius)
    }

    func body(content: Content) -> some View {
        let effectiveScheme = themeManager.effectiveColorScheme(for: colorScheme)
        let _ = themeManager.themeVersion
        if let background = themeManager.cardBackground(for: effectiveScheme) {
            themedCard(content: content, background: background)
        } else {
            fallbackCard(content: content)
        }
    }

    @ViewBuilder
    private func themedCard(content: Content, background: AppThemeResolvedCardBackground) -> some View {
        let cornerRadius = resolvedCornerRadius
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(background.color.opacity(background.opacity))
                    if let image = background.image {
                        AppThemeCardBackgroundImageView(
                            image: image,
                            layout: background.layout,
                            imageMode: background.imageMode,
                            cacheIdentifier: background.cacheIdentifier
                        )
                        .clipShape(shape)
                    }
                    if background.borderWidth > 0 {
                        shape.strokeBorder(
                            background.borderColor.opacity(background.borderOpacity),
                            lineWidth: background.borderWidth
                        )
                    }
                }
            }
            .clipShape(shape)
    }

    @ViewBuilder
    private func fallbackCard(content: Content) -> some View {
        switch fallbackStyle {
        case .list:
            listFallback(content: content)
        case .book:
            bookFallback(content: content)
        case .stats:
            statsFallback(content: content)
        }
    }

    @ViewBuilder
    private func listFallback(content: Content) -> some View {
        let cornerRadius = resolvedCornerRadius
        if themeManager.disableGlassEffect {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius).fill(Color(.systemBackground)).opacity(themeManager.transparentModeOpacity))
        } else if themeManager.enableFrostedGlass {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius).fill(.ultraThinMaterial).opacity(themeManager.frostedGlassOpacity))
        } else {
            content.lfGlassEffect(in: .rect(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder
    private func bookFallback(content: Content) -> some View {
        let cornerRadius = resolvedCornerRadius
        if themeManager.disableGlassEffect {
            content
        } else if themeManager.enableFrostedGlass {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.ultraThinMaterial).opacity(themeManager.frostedGlassOpacity))
        } else {
            content.lfGlassEffect(in: .rect(cornerRadius: cornerRadius))
        }
    }

    @ViewBuilder
    private func statsFallback(content: Content) -> some View {
        let cornerRadius = resolvedCornerRadius
        if themeManager.disableGlassEffect {
            content
        } else if themeManager.enableFrostedGlass {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.thinMaterial).opacity(themeManager.frostedGlassOpacity))
        } else {
            content.lfGlassEffect(interactive: false, in: .rect(cornerRadius: cornerRadius))
        }
    }
}

struct AppThemeContentCardHitShapeModifier: ViewModifier {
    let defaultCornerRadius: CGFloat
    @ObservedObject private var themeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        let _ = themeManager.themeVersion
        let cornerRadius = themeManager.contentCardCornerRadius(default: defaultCornerRadius)
        content.contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    func readerToolbarCard(cornerRadius: CGFloat = 22, level: GlassCardModifier.Level = .regular) -> some View {
        modifier(ReaderToolbarCardModifier(cornerRadius: cornerRadius, level: level))
    }

    func readerToolbarCircleBackground(interactive: Bool = false) -> some View {
        glassEffectCircleBackground(
            followsAppearance: AppThemeManager.shared.readerToolbarCardsFollowAppearance,
            interactive: interactive
        )
    }

    func readerToolbarCapsuleBackground() -> some View {
        glassEffectCapsuleBackground(followsAppearance: AppThemeManager.shared.readerToolbarCardsFollowAppearance)
    }

    func readerToolbarRoundedBackground(cornerRadius: CGFloat = 14) -> some View {
        glassEffectRoundedBackground(
            cornerRadius: cornerRadius,
            followsAppearance: AppThemeManager.shared.readerToolbarCardsFollowAppearance
        )
    }
}

/// 单个玻璃胶囊按钮
@ViewBuilder
func glassButton(icon: String, action: @escaping () -> Void) -> some View {
    if AppThemeManager.shared.disableGlassEffect {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .frame(width: 44, height: 36)
                .background(Capsule().fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
        }
    } else if AppThemeManager.shared.enableFrostedGlass {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .frame(width: 44, height: 36)
                .background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        }
    } else {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .frame(width: 44, height: 36)
        }
        .lfGlassEffect(in: .capsule)
    }
}

/// 玻璃胶囊按钮组（内含多个按钮 + Divider）
@ViewBuilder
func glassButtonGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    if AppThemeManager.shared.disableGlassEffect {
        HStack(spacing: 0) { content() }
            .background(Capsule().fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
    } else if AppThemeManager.shared.enableFrostedGlass {
        HStack(spacing: 0) { content() }
            .background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
    } else {
        HStack(spacing: 0) { content() }
            .lfGlassEffect(in: .capsule)
    }
}

// MARK: - 设置页面液态玻璃

extension View {
    /// Capsule 形状的液态玻璃背景（跟随外观主题设置）
    @ViewBuilder
    func glassEffectCapsuleBackground(followsAppearance: Bool = true) -> some View {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            self.background(Capsule().fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
        } else if followsAppearance, AppThemeManager.shared.enableFrostedGlass {
            self.background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.background(
                Capsule()
                    .fill(Color.white.opacity(0.001))
                    .lfGlassEffect(interactive: false, clear: true, in: .capsule)
            )
        }
    }

    /// Circle 形状的液态玻璃背景（跟随外观主题设置）
    @ViewBuilder
    func glassEffectCircleBackground(followsAppearance: Bool = true, interactive: Bool = false) -> some View {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            self
                .background(Circle().fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
                .clipShape(Circle())
                .contentShape(Circle())
        } else if followsAppearance, AppThemeManager.shared.enableFrostedGlass {
            self
                .background(Circle().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
                .clipShape(Circle())
                .contentShape(Circle())
        } else {
            self
                .lfGlassEffect(interactive: interactive, in: .circle)
                .clipShape(Circle())
                .contentShape(Circle())
        }
    }
    
    /// 圆角矩形液态玻璃背景（跟随外观主题设置）
    @ViewBuilder
    func glassEffectRoundedBackground(cornerRadius: CGFloat = 14, followsAppearance: Bool = true) -> some View {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            if cornerRadius > 0 {
                self.background(RoundedRectangle(cornerRadius: cornerRadius).fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
            } else {
                self.background(Rectangle().fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
            }
        } else if followsAppearance, AppThemeManager.shared.enableFrostedGlass {
            if cornerRadius > 0 {
                self.background(RoundedRectangle(cornerRadius: cornerRadius).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
            } else {
                self.background(Rectangle().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
            }
        } else {
            self.background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.white.opacity(0.001))
                    .lfGlassEffect(interactive: false, clear: true, in: .rect(cornerRadius: cornerRadius))
            )
        }
    }
    
    /// 书架网格卡片玻璃背景（直接应用 glassEffect 获得交互效果）
    @ViewBuilder
    func glassGridCardStyle() -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            self
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.systemBackground)).opacity(AppThemeManager.shared.transparentModeOpacity))
        } else if AppThemeManager.shared.enableFrostedGlass {
            self
                .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            self.lfGlassEffect(in: .rect(cornerRadius: 12))
        }
    }
    
    /// 书架列表卡片玻璃背景（直接应用 glassEffect 获得交互效果）
    @ViewBuilder
    func glassListCardStyle() -> some View {
        modifier(AppThemeContentCardStyleModifier(defaultCornerRadius: AppThemeCardBackground.defaultCornerRadius, fallbackStyle: .list))
    }

    /// 同 `glassListCardStyle()`，但用指定圆角覆盖主题里的卡片圆角
    @ViewBuilder
    func glassListCardStyle(cornerRadius: CGFloat) -> some View {
        modifier(
            AppThemeContentCardStyleModifier(
                defaultCornerRadius: AppThemeCardBackground.defaultCornerRadius,
                fallbackStyle: .list,
                cornerRadiusOverride: cornerRadius
            )
        )
    }

    func appThemeContentCardHitShape(defaultCornerRadius: CGFloat = AppThemeCardBackground.defaultCornerRadius) -> some View {
        modifier(AppThemeContentCardHitShapeModifier(defaultCornerRadius: defaultCornerRadius))
    }
    
    /// 设置页「自绘行」：整行一张卡片，与设置主页完全同一套写法。
    ///
    /// 卡片画在行内容上（`glassListCardStyle`），List 只负责外边距，
    /// 所以它和 `listRowBackground` 那套不通用——用它的列表必须配 `settingsCardListStyle()`。
    /// - Parameters:
    ///   - topGap: 与上一行之间的间距；每组第一行传 `SettingsCardMetrics.groupTopGap` 拉开分组
    ///   - action: 非空时整张卡片可点
    @ViewBuilder
    func settingsCardRow<Label: View>(
        topGap: CGFloat = SettingsCardMetrics.rowGap / 2,
        action: (() -> Void)? = nil,
        padding: EdgeInsets = EdgeInsets(
            top: SettingsCardMetrics.cardVerticalPadding,
            leading: SettingsCardMetrics.cardHorizontalPadding,
            bottom: SettingsCardMetrics.cardVerticalPadding,
            trailing: SettingsCardMetrics.cardHorizontalPadding
        ),
        cornerRadius: CGFloat = SettingsCardMetrics.cardCornerRadius,
        @ViewBuilder label: () -> Label
    ) -> some View {
        SettingsCardRowBody(
            action: action,
            padding: padding,
            cornerRadius: cornerRadius,
            label: label()
        )
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(
            EdgeInsets(
                top: topGap,
                leading: SettingsCardMetrics.cardSideMargin,
                bottom: SettingsCardMetrics.rowGap / 2,
                trailing: SettingsCardMetrics.cardSideMargin
            )
        )
    }

    /// 设置页分组标题行（自绘）。
    ///
    /// `.plain` 列表的系统 Section header 是粘性全宽灰条，跟自绘卡片不搭，
    /// 所以分组标题也用普通行来画：左对齐小字 + 上方留出组间距。
    @ViewBuilder
    func settingsGroupHeader(_ title: String) -> some View {
        Text(title)
            .font(.themed(.footnote).weight(.medium))
            .appThemeText(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsCardMetrics.cardSideMargin)
            .padding(.top, SettingsCardMetrics.sectionGap)
            .padding(.bottom, 4)
            .environment(\.defaultMinListRowHeight, 0)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
    }

    /// 自绘行版设置页列表样式（`.plain` + 同款背景 / 文字 / 顶部渐进模糊）
    @ViewBuilder
    func settingsCardListStyle() -> some View {
        self
            .listStyle(.plain)
            .lfScrollContentBackground(.hidden)
            .background { ColorMixedBackground().ignoresSafeArea() }
            .appThemeText(.primary)
    }

    /// 设置页面 List 背景
    @ViewBuilder
    func glassSettingsListStyle() -> some View {
        self
            .lfScrollContentBackground(.hidden)
            .background { ColorMixedBackground().ignoresSafeArea() }
            .appThemeText(.primary)
            .lfListRowSpacing(SettingsListMetrics.rowSpacing)
            .lfListSectionSpacing(SettingsListMetrics.sectionSpacing)
    }

    /// Section 液态玻璃行背景（跟随外观主题设置）
    @ViewBuilder
    func glassListSection(followsAppearance: Bool = true) -> some View {
        settingsGlassRowBackground(followsAppearance: followsAppearance)
            .lfListSectionSpacing(SettingsListMetrics.sectionSpacing)
    }

    /// 多行 Section 液态玻璃行背景（每行独立圆角卡片 + 行间距，隐藏分隔线）
    ///
    /// 以前这里用方形 `Rectangle()`，相邻行的玻璃边缘贴在一起会露出一条白线；
    /// 现在每行独立成卡片，由 `listRowSpacing` 拉开间距。
    @ViewBuilder
    func glassListMultiRowSection(followsAppearance: Bool = true) -> some View {
        settingsGlassRowBackground(followsAppearance: followsAppearance)
            .lfListRowSpacing(SettingsListMetrics.rowSpacing)
            .lfListSectionSpacing(SettingsListMetrics.sectionSpacing)
            .listRowSeparator(.hidden)
    }

    /// 单行 / 多行 Section 共用的行背景：每行一张独立圆角玻璃卡片
    @ViewBuilder
    func settingsGlassRowBackground(followsAppearance: Bool = true) -> some View {
        if followsAppearance, AppThemeManager.shared.disableGlassEffect {
            self.listRowBackground(
                SettingsListMetrics.cardShape
                    .fill(Color(.systemBackground))
                    .opacity(AppThemeManager.shared.transparentModeOpacity)
            )
        } else if followsAppearance, AppThemeManager.shared.enableFrostedGlass {
            self.listRowBackground(
                SettingsListMetrics.cardShape
                    .fill(.ultraThinMaterial)
                    .opacity(AppThemeManager.shared.frostedGlassOpacity)
            )
        } else {
            self.listRowBackground(
                Color.white.opacity(0.001)
                    .lfGlassEffect(
                        in: .rect(cornerRadius: SettingsListMetrics.cardCornerRadius)
                    )
            )
        }
    }

    func readerSettingsListMultiRowSection() -> some View {
        glassListMultiRowSection(followsAppearance: AppThemeManager.shared.readerToolbarCardsFollowAppearance)
    }
}

// MARK: - 设置页列表卡片间距

/// 设置页列表的卡片与间距参数（改这里，全站设置页一起生效）
enum SettingsListMetrics {
    /// 同一组内相邻行的间距（每行独立成卡片，避免玻璃边缘贴一起出现白线）
    static let rowSpacing: CGFloat = 6
    /// 不同组之间的间距（明显大于行间距）
    static let sectionSpacing: CGFloat = 22
    /// 卡片圆角
    static let cardCornerRadius: CGFloat = 16

    /// 卡片形状（连续圆角，单行与多行 Section 共用）
    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }
}

/// 自绘行版设置页的几何参数（与设置主页 `settingsCardRow` 用的数字一致）
///
/// 老的那套 `SettingsListMetrics` 还在给「行背景画卡片」的页面用，
/// 等所有设置页都换成自绘行了再合并成一个。
enum SettingsCardMetrics {
    /// 卡片距屏幕左右边距
    static let cardSideMargin: CGFloat = 16
    /// 卡片内边距（上下）—— 设置页卡片高度由它控制
    static let cardVerticalPadding: CGFloat = 18
    /// 卡片内边距（左右）
    static let cardHorizontalPadding: CGFloat = 16
    /// 同一组内相邻卡片的间距
    static let rowGap: CGFloat = 4
    /// 不同组之间的间距
    static let sectionGap: CGFloat = 22
    /// 卡片圆角
    static let cardCornerRadius: CGFloat = 29

    /// 每组第一行的 topGap：上一行底部留 `rowGap / 2`，合计正好 `sectionGap`
    static var groupTopGap: CGFloat {
        max(0, sectionGap - rowGap / 2)
    }
}

/// 将 `settingsCardRow` 的按钮分支与玻璃卡片封装在独立 View 边界内，避免调用方 `body` 的泛型值类型膨胀。
private struct SettingsCardRowBody<Label: View>: View {
    let action: (() -> Void)?
    let padding: EdgeInsets
    let cornerRadius: CGFloat
    let label: Label

    var body: some View {
        let card = label
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassListCardStyle(cornerRadius: cornerRadius)
            .contentShape(Rectangle())

        if let action {
            Button(action: action) {
                card
            }
            .buttonStyle(.plain)
        } else {
            card
        }
    }
}

/// 半屏操作面板玻璃背景（iOS 26 使用系统默认液态玻璃，避免手动设置 presentationBackground 导致闪烁）
struct ActionSheetGlassBackground: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        if AppThemeManager.shared.disableGlassEffect {
            content
        } else if AppThemeManager.shared.enableFrostedGlass {
            content
                .lfPresentationBackground(.ultraThinMaterial)
        } else {
            // iOS 26 sheet 默认自带液态玻璃背景，无需手动设置
            content
        }
    }
}

enum ReaderGestureDismissMetrics {
    static let triggerDistance: CGFloat = 120
    static let flingVelocityThreshold: CGFloat = -800
    static let flingDistance: CGFloat = 50
    static let directionalLockRatio: CGFloat = 0.9
    static let completionDuration: Double = 0.32
    static let resetDuration: Double = 0.32
    static let resetDampingRatio: CGFloat = 0.9
    /// 手势只能从屏幕底部这个比例范围内触发（0.75 = 下方 25%）
    static let triggerZoneTopRatio: CGFloat = 0.75
}

struct ReaderGestureDismissState {
    let translation: CGPoint
    let initialTouchLocation: CGPoint

    static let zero = ReaderGestureDismissState(translation: .zero, initialTouchLocation: .zero)

    var upwardDistance: CGFloat {
        max(0, -translation.y)
    }
}

private struct ReaderGestureDismissModifier: ViewModifier {
    let controller: ReaderPresentationDismissController

    func body(content: Content) -> some View {
        content
            .background(
                ReaderPresentationDismissDriver(controller: controller)
                .allowsHitTesting(false)
            )
    }
}

private struct ReaderPresentationDismissDriver: UIViewRepresentable {
    let controller: ReaderPresentationDismissController

    func makeUIView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onResolveHostView = { hostView in
            controller.bind(hostView: hostView)
        }
        return view
    }

    func updateUIView(_ uiView: TrackingView, context: Context) {
        uiView.onResolveHostView = { hostView in
            controller.bind(hostView: hostView)
        }
        if controller.hostView == nil {
            controller.bind(hostView: uiView.findOwningViewController()?.view)
        }
    }

    final class TrackingView: UIView {
        var onResolveHostView: ((UIView?) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isHidden = true
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            isHidden = true
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveHostView()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            resolveHostView()
        }

        private func resolveHostView() {
            DispatchQueue.main.async { [weak self] in
                self?.onResolveHostView?(self?.findOwningViewController()?.view)
            }
        }
    }
}

@MainActor
final class ReaderPresentationDismissController {
    weak var hostView: UIView?
    weak var backdropContainerView: UIView?
    weak var backgroundContentView: UIView?

    private var currentAnimator: UIViewPropertyAnimator?
    private var lastGestureState = ReaderGestureDismissState.zero
    private var lastOffset: CGFloat = 0
    private var isCompleting = false
    private var cachedScreenCornerRadius: CGFloat = 0
    private var backdropView: UIView?
    private var dimView: UIView?

    private struct ReaderGesturePresentationValues {
        let progress: CGFloat
        let scale: CGFloat
        let xOffset: CGFloat
        let yOffset: CGFloat
    }

    func bind(hostView: UIView?) {
        if self.hostView !== hostView {
            self.hostView?.isUserInteractionEnabled = true
        }
        guard self.hostView !== hostView else { return }
        self.hostView = hostView
        guard let hostView else { return }
        hostView.isUserInteractionEnabled = !isCompleting
        cachedScreenCornerRadius = estimatedScreenCornerRadius(for: hostView)
        hostView.layer.cornerCurve = .continuous
        ensureBackdrop(below: hostView)

        if isCompleting || lastOffset > 0 {
            applyPresentationState(to: hostView, state: lastGestureState, isCompleting: isCompleting)
        } else {
            resetPresentationState(for: hostView)
        }
    }

    func update(state: ReaderGestureDismissState) {
        guard !isCompleting else { return }
        lastGestureState = state
        lastOffset = state.upwardDistance
        stopAnimator()
        guard let hostView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyPresentationState(to: hostView, state: state, isCompleting: false)
        CATransaction.commit()
    }

    func reset(animated: Bool = true) {
        lastGestureState = .zero
        lastOffset = 0
        isCompleting = false
        guard let hostView else { return }
        hostView.isUserInteractionEnabled = true

        stopAnimator()
        if animated {
            let animator = UIViewPropertyAnimator(
                duration: ReaderGestureDismissMetrics.resetDuration,
                dampingRatio: ReaderGestureDismissMetrics.resetDampingRatio
            ) {
                self.resetPresentationState(for: hostView)
            }
            currentAnimator = animator
            animator.startAnimation()
        } else {
            resetPresentationState(for: hostView)
        }
    }

    func complete(onFinished: @escaping () -> Void) {
        guard !isCompleting else { return }
        isCompleting = true
        guard let hostView else {
            onFinished()
            return
        }
        // Avoid mutating the SwiftUI gesture tree mid-phase; block input at the UIKit host instead.
        hostView.isUserInteractionEnabled = false

        stopAnimator()
        let animator = UIViewPropertyAnimator(duration: ReaderGestureDismissMetrics.completionDuration, curve: .easeOut) {
            self.applyPresentationState(to: hostView, state: self.lastGestureState, isCompleting: true)
        }
        animator.addCompletion { _ in
            hostView.isUserInteractionEnabled = true
            onFinished()
        }
        currentAnimator = animator
        animator.startAnimation()
    }

    private func stopAnimator() {
        currentAnimator?.stopAnimation(true)
        currentAnimator = nil
    }

    private func ensureBackdrop(below hostView: UIView) {
        guard let container = hostView.superview else { return }

        if backdropContainerView !== container {
            backdropView?.removeFromSuperview()
            dimView?.removeFromSuperview()
            backdropContainerView = container
            backgroundContentView = resolveBackgroundContentView(in: container, excluding: hostView)

            let backdropView = UIView(frame: container.bounds)
            backdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backdropView.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.black.withAlphaComponent(0.46)
                    : UIColor.white.withAlphaComponent(0.58)
            }
            backdropView.alpha = 0
            backdropView.isUserInteractionEnabled = false

            let dimView = UIView(frame: container.bounds)
            dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            dimView.backgroundColor = UIColor.black
            dimView.alpha = 0
            dimView.isUserInteractionEnabled = false

            container.insertSubview(backdropView, belowSubview: hostView)
            container.insertSubview(dimView, belowSubview: hostView)
            container.insertSubview(backdropView, belowSubview: dimView)

            self.backdropView = backdropView
            self.dimView = dimView
        } else {
            backgroundContentView = resolveBackgroundContentView(in: container, excluding: hostView)
            if let dimView {
                container.insertSubview(dimView, belowSubview: hostView)
            }
            if let backdropView, let dimView {
                container.insertSubview(backdropView, belowSubview: dimView)
            }
        }
    }

    private func resolveBackgroundContentView(in container: UIView, excluding hostView: UIView) -> UIView? {
        container.subviews.last { candidate in
            candidate !== hostView && candidate !== backdropView && candidate !== dimView
        }
    }

    private func updateBackdrop(progress: CGFloat, isCompleting: Bool) {
        guard let backdropView, let dimView else { return }
        let clamped = min(max(progress, 0), 1)
        let backdropAlpha = isCompleting ? 0 : min(clamped * 1.15, 0.92)
        let dimAlpha = isCompleting ? 0 : clamped * 0.04
        backdropView.alpha = backdropAlpha
        dimView.alpha = dimAlpha

        if let backgroundContentView {
            let scale = isCompleting ? 1 : 0.98 + clamped * 0.02
            let translateY = isCompleting ? 0 : (1 - clamped) * 10
            backgroundContentView.transform = CGAffineTransform(scaleX: scale, y: scale)
                .translatedBy(x: 0, y: translateY)
        }
    }

    private func presentationValues(
        for state: ReaderGestureDismissState,
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        isCompleting: Bool
    ) -> ReaderGesturePresentationValues {
        let referenceDistance = max(containerHeight * 0.85, 1)
        let rawProgress = min(max(state.upwardDistance / referenceDistance, 0), 1)

        // 线性缩放：1.0 → 0.35，只有拉满才到最小
        let minimumInteractiveScale: CGFloat = 0.35
        let interactiveScale = 1.0 - rawProgress * (1.0 - minimumInteractiveScale)

        // 手指锚点补偿：确保手指按下的位置在缩放过程中始终紧跟手指
        let center = CGPoint(x: containerWidth * 0.5, y: containerHeight * 0.5)
        let anchor = CGPoint(
            x: state.initialTouchLocation.x - center.x,
            y: state.initialTouchLocation.y - center.y
        )
        let xOffset = state.translation.x + anchor.x * (1 - interactiveScale)
        let yOffset = state.translation.y + anchor.y * (1 - interactiveScale)

        if isCompleting {
            return ReaderGesturePresentationValues(
                progress: 1,
                scale: 0.15,
                xOffset: xOffset,
                yOffset: yOffset - containerHeight * 0.04
            )
        }

        return ReaderGesturePresentationValues(
            progress: rawProgress,
            scale: interactiveScale,
            xOffset: xOffset,
            yOffset: yOffset
        )
    }

    private func applyPresentationState(to view: UIView, state: ReaderGestureDismissState, isCompleting: Bool) {
        let containerHeight = max(view.bounds.height, 1)
        let containerWidth = max(view.bounds.width, 1)
        let screenCornerRadius = cachedScreenCornerRadius > 0 ? cachedScreenCornerRadius : estimatedScreenCornerRadius(for: view)

        let values = presentationValues(
            for: state,
            containerWidth: containerWidth,
            containerHeight: containerHeight,
            isCompleting: isCompleting
        )

        let s = max(values.scale, 0.01)
        view.transform = CGAffineTransform(scaleX: s, y: s)
            .translatedBy(x: values.xOffset, y: values.yOffset)

        view.alpha = isCompleting ? 0 : 1

        if state.upwardDistance > 0 || isCompleting {
            view.layer.cornerRadius = screenCornerRadius
            view.clipsToBounds = true
        }
        updateBackdrop(progress: values.progress, isCompleting: isCompleting)
    }

    private func resetPresentationState(for view: UIView) {
        view.transform = .identity
        view.alpha = 1
        view.layer.cornerRadius = 0
        view.clipsToBounds = false
        updateBackdrop(progress: 0, isCompleting: false)
        backgroundContentView?.transform = .identity
    }

    private func estimatedScreenCornerRadius(for view: UIView) -> CGFloat {
        if let windowRadius = view.window?.layer.cornerRadius, windowRadius > 0 {
            return windowRadius
        }

        let topInset = max(view.window?.safeAreaInsets.top ?? 0, view.safeAreaInsets.top)
        guard topInset > 20 else { return 0 }

        if view.traitCollection.userInterfaceIdiom == .pad {
            return min(max(topInset - 3, 18), 28)
        }

        return min(max(topInset - 3, 38), 56)
    }
}

private extension UIView {
    func findOwningViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController {
                return controller
            }
            responder = current.next
        }
        return nil
    }
}

extension View {
    func readerGestureDismissEffect(controller: ReaderPresentationDismissController) -> some View {
        modifier(ReaderGestureDismissModifier(controller: controller))
    }
}

// MARK: - 阅读器共享视图组件
// 提取 ReaderView 和 LocalReaderView 之间重复的 UI 组件，
// 确保样式一致且修改只需一处。

/// 阅读器加载页面（全屏居中 spinner + 消息）
struct ReaderLoadingPageView: View {
    let textColor: Color
    let message: String
    
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
                .scaleEffect(1.1)
                .tint(textColor)
            Text(message)
                .font(.subheadline)
                .foregroundColor(textColor.opacity(0.8))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 阅读器空内容页面
struct ReaderEmptyView: View {
    let textColor: Color
    var onDismiss: (() -> Void)? = nil
    
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 48))
                .foregroundColor(textColor.opacity(0.3))
            Text("暂无内容")
                .font(.headline)
                .foregroundColor(textColor.opacity(0.6))
            if let onDismiss {
                Button("返回") { onDismiss() }
            }
        }
    }
}

/// 阅读器错误页面（支持自定义操作按钮区域）
struct ReaderErrorView<Actions: View>: View {
    let textColor: Color
    let message: String
    let actions: Actions
    var onDismiss: (() -> Void)? = nil
    
    /// 初始化（带自定义操作按钮）
    init(
        textColor: Color,
        message: String,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.textColor = textColor
        self.message = message
        self.onDismiss = onDismiss
        self.actions = actions()
    }
    
    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 56))
                .foregroundStyle(LinearGradient(colors: [.orange.opacity(0.7), .orange], startPoint: .top, endPoint: .bottom))
            
            VStack(spacing: 8) {
                Text("加载失败")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .foregroundColor(textColor)
                
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(textColor.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            
            actions
                .padding(.horizontal, 48)
            
            Spacer()
            
            if let onDismiss {
                Button {
                    onDismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text("返回书架")
                    }
                    .font(.subheadline)
                    .foregroundColor(textColor.opacity(0.5))
                }
                .padding(.bottom, 32)
            }
        }
    }
}

/// 统一的重试按钮样式
struct ReaderRetryButton: View {
    let action: () -> Void
    
    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise")
                Text("重试")
            }
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.blue)
            .foregroundColor(.white)
            .cornerRadius(12)
        }
    }
}

/// 阅读器底部工具栏（章节进度滑块 + 功能按钮）
struct ReaderBottomToolbar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ScaledMetric(relativeTo: .caption2) private var toolbarActionLabelHeight: CGFloat = 16
    @ObservedObject private var themeManager = AppThemeManager.shared
    @ObservedObject private var settings = ReadingSettings.shared

    private let toolbarActionLabelSpacing: CGFloat = 3

    let chapterTitle: String
    let displayedPageInChapter: Int
    let chapterPageCount: Int
    let safeAreaBottom: CGFloat
    let isSpeaking: Bool
    let isPreparing: Bool
    let isPaused: Bool
    let isSettingsActive: Bool

    @Binding var sliderValue: Double
    @Binding var sliderDraftValue: Double?
    @Binding var isSliderChanging: Bool

    let onSliderCommit: (Int) -> Void
    let onSliderDragging: ((Int) -> Void)?
    let onPrevChapter: () -> Void
    let onNextChapter: () -> Void
    let onChapterList: () -> Void
    let onToggleSpeech: () -> Void
    let onStopSpeech: () -> Void
    let onSearch: () -> Void
    let onSettings: () -> Void

    @ViewBuilder
    var body: some View {
        switch settings.readerBottomToolbarStyle {
        case .classic2:
            classic2Toolbar
        case .classic:
            classicToolbar
        case .chatInput:
            chatInputToolbar
        }
    }

    private var classicToolbar: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                HStack {
                    Text(chapterTitle)
                        .font(.readerUI(.footnote).weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(toolbarTintColor)
                    Spacer()
                    if chapterPageCount > 0 {
                        Text("\(displayedPageInChapter + 1) / \(chapterPageCount)")
                            .font(.readerUI(.footnote))
                            .foregroundStyle(toolbarSecondaryTintColor)
                    }
                }

                if chapterPageCount > 1 {
                    chapterProgressControls(usesGlassButtons: false)
                }
            }

            toolbarActionsRow
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .readerToolbarCard()
        .frame(maxWidth: 500)
        .padding(.horizontal, 12)
        .padding(.bottom, safeAreaBottom > 0 ? safeAreaBottom - 4 : 8)
    }

    private var classic2Toolbar: some View {
        let actionsContentHeight = toolbarActionIconHeight + toolbarActionLabelSpacing + toolbarActionLabelHeight
        let actionsRowHeight = max(64, actionsContentHeight + 16)

        return VStack(spacing: 8) {
            if chapterPageCount > 1 {
                classicToolbarRow(chapterProgressRow, height: 48)
            }
            classicToolbarRow(toolbarActionsRow, height: actionsRowHeight)
        }
        .frame(maxWidth: 500)
        .padding(.horizontal, 12)
        .padding(.bottom, safeAreaBottom + 8)
    }

    private func classicToolbarRow<Content: View>(_ content: Content, height: CGFloat) -> some View {
        content
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .readerToolbarCard(cornerRadius: height / 2)
    }

    private var chapterProgressRow: some View {
        GlassBatchContainer(spacing: 0) {
            chapterProgressControls(usesGlassButtons: true)
        }
    }

    private func chapterProgressControls(usesGlassButtons: Bool) -> some View {
        HStack(spacing: 8) {
            chapterNavigationButton(
                icon: "chevron.left",
                label: "上一章",
                usesGlass: usesGlassButtons,
                action: onPrevChapter
            )

            ReaderToolbarProgressSlider(
                value: Binding(
                    get: { sliderDraftValue ?? sliderValue },
                    set: { newValue in
                        let oldPage = Int(sliderDraftValue ?? sliderValue)
                        sliderDraftValue = newValue
                        let newPage = Int(newValue)
                        if isSliderChanging && newPage != oldPage {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onSliderDragging?(newPage)
                        }
                    }
                ),
                in: 0...Double(chapterPageCount - 1),
                tintColor: toolbarTintColor,
                onEditingChanged: { editing in
                    isSliderChanging = editing
                    if editing {
                        sliderDraftValue = sliderValue
                        return
                    }
                    let committedValue = sliderDraftValue ?? sliderValue
                    sliderDraftValue = nil
                    if !editing {
                        onSliderCommit(Int(committedValue))
                    }
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 28)

            chapterNavigationButton(
                icon: "chevron.right",
                label: "下一章",
                usesGlass: usesGlassButtons,
                action: onNextChapter
            )
        }
    }

    private func chapterNavigationButton(
        icon: String,
        label: LocalizedStringKey,
        usesGlass: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            let chevron = Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(toolbarSecondaryTintColor)
                .frame(width: 28, height: 28)
            Group {
                if usesGlass {
                    chevron.readerToolbarCircleBackground(interactive: true)
                } else {
                    chevron
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var toolbarActionsRow: some View {
        HStack(spacing: 0) {
            toolbarButton(button: .chapterList, isActive: false, action: onChapterList)
            toolbarButton(
                button: .speech,
                isActive: isSpeaking,
                activeSFSymbol: isSpeaking ? (isPaused ? "pause.fill" : "waveform") : nil,
                showsProgress: isPreparing,
                action: onToggleSpeech,
                longPressAction: isSpeaking ? onStopSpeech : nil
            )
            toolbarButton(button: .search, isActive: false, action: onSearch)
            toolbarButton(button: .settings, isActive: isSettingsActive, action: onSettings)
        }
    }

    private var chatInputToolbar: some View {
        let barHeight: CGFloat = 52
        let primaryButtonSize: CGFloat = 50
        let accessoryWidth: CGFloat = 112

        return HStack(spacing: 0) {
            chatToolbarIconButton(
                button: .speech,
                fallbackSFSymbol: "speaker.wave.2.circle",
                activeSFSymbol: isSpeaking ? (isPaused ? "pause.fill" : "waveform") : nil,
                showsProgress: isPreparing,
                action: onToggleSpeech,
                longPressAction: isSpeaking ? onStopSpeech : nil,
                controlSize: primaryButtonSize,
                iconSize: 27,
                includeBackground: true
            )

            chatInfoSpacer

            HStack(spacing: 8) {
                chatToolbarIconButton(
                    button: .chapterList,
                    fallbackSFSymbol: "face.smiling",
                    action: onChapterList,
                    controlSize: 40,
                    iconSize: 28,
                    includeBackground: false
                )
                chatToolbarIconButton(
                    button: .settings,
                    fallbackSFSymbol: "plus.circle",
                    action: onSettings,
                    controlSize: 40,
                    iconSize: 28,
                    includeBackground: false
                )
            }
            .padding(.horizontal, 8)
            .frame(width: accessoryWidth, height: 44)
        }
        .padding(.leading, 2)
        .padding(.trailing, 6)
        .frame(height: barHeight)
        .frame(maxWidth: 380)
        .readerToolbarCard(cornerRadius: barHeight / 2)
        .padding(.horizontal, 16)
        .padding(.vertical, 3)
        .padding(.bottom, safeAreaBottom > 0 ? safeAreaBottom - 4 : 8)
    }

    private var chatInfoSpacer: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .accessibilityHidden(true)
    }

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    private var toolbarTintColor: Color {
        themeManager.primaryTextColor(for: themeColorScheme)
    }

    private var toolbarSecondaryTintColor: Color {
        themeManager.secondaryTextColor(for: themeColorScheme)
    }

    private var readerTextColor: Color {
        settings.textColor
    }

    @ViewBuilder
    private func chatToolbarIconButton(
        button: ReaderToolbarButton,
        fallbackSFSymbol: String,
        activeSFSymbol: String? = nil,
        showsProgress: Bool = false,
        action: @escaping () -> Void,
        longPressAction: (() -> Void)? = nil,
        controlSize: CGFloat,
        iconSize: CGFloat,
        includeBackground: Bool = true
    ) -> some View {
        if includeBackground {
            chatToolbarIconButtonContent(
                button: button,
                fallbackSFSymbol: fallbackSFSymbol,
                activeSFSymbol: activeSFSymbol,
                showsProgress: showsProgress,
                action: action,
                longPressAction: longPressAction,
                iconSize: iconSize
            )
            .frame(width: controlSize, height: controlSize)
            .contentShape(Circle())
            .allowsHitTesting(!showsProgress)
            .accessibilityIdentifier("reader.toolbar.\(button.rawValue)")
        } else {
            chatToolbarIconButtonContent(
                button: button,
                fallbackSFSymbol: fallbackSFSymbol,
                activeSFSymbol: activeSFSymbol,
                showsProgress: showsProgress,
                action: action,
                longPressAction: longPressAction,
                iconSize: iconSize
            )
            .frame(width: controlSize, height: controlSize)
            .allowsHitTesting(!showsProgress)
            .accessibilityIdentifier("reader.toolbar.\(button.rawValue)")
        }
    }

    @ViewBuilder
    private func chatToolbarIconButtonContent(
        button: ReaderToolbarButton,
        fallbackSFSymbol: String,
        activeSFSymbol: String?,
        showsProgress: Bool,
        action: @escaping () -> Void,
        longPressAction: (() -> Void)?,
        iconSize: CGFloat
    ) -> some View {
        if let longPressAction {
            chatToolbarButtonLabel(
                button: button,
                fallbackSFSymbol: fallbackSFSymbol,
                activeSFSymbol: activeSFSymbol,
                showsProgress: showsProgress,
                iconSize: iconSize
            )
            .onTapGesture { action() }
            .onLongPressGesture {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                longPressAction()
            }
        } else {
            Button(action: action) {
                chatToolbarButtonLabel(
                    button: button,
                    fallbackSFSymbol: fallbackSFSymbol,
                    activeSFSymbol: activeSFSymbol,
                    showsProgress: showsProgress,
                    iconSize: iconSize
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func chatToolbarButtonLabel(
        button: ReaderToolbarButton,
        fallbackSFSymbol: String,
        activeSFSymbol: String?,
        showsProgress: Bool,
        iconSize: CGFloat
    ) -> some View {
        Group {
            if showsProgress {
                ProgressView()
                    .controlSize(.regular)
                    .tint(readerTextColor)
            } else {
                chatToolbarIcon(
                    button: button,
                    fallbackSFSymbol: fallbackSFSymbol,
                    activeSFSymbol: activeSFSymbol,
                    iconSize: iconSize
                )
            }
        }
        .frame(width: iconSize + 12, height: iconSize + 12)
        .contentShape(Circle())
        .accessibilityLabel(showsProgress ? "朗读启动中" : button.displayName)
    }

    @ViewBuilder
    private func chatToolbarIcon(
        button: ReaderToolbarButton,
        fallbackSFSymbol: String,
        activeSFSymbol: String?,
        iconSize: CGFloat
    ) -> some View {
        let icon = themeManager.readerToolbarIcon(for: button, colorScheme: themeColorScheme)
        if let activeSFSymbol {
            Image(systemName: activeSFSymbol)
                .font(.system(size: iconSize, weight: .regular))
                .foregroundColor(readerTextColor)
        } else if icon.type == .custom, let data = icon.imageData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize + 4, height: iconSize + 4)
                .clipShape(Circle())
        } else {
            Image(systemName: fallbackSFSymbol)
                .font(.system(size: iconSize, weight: .regular))
                .foregroundColor(readerTextColor)
        }
    }

    private var toolbarActionIconHeight: CGFloat {
        max(22, themeManager.readerToolbarIconSize + 3)
    }

    private func toolbarButton(button: ReaderToolbarButton, isActive: Bool, activeSFSymbol: String? = nil, showsProgress: Bool = false, action: @escaping () -> Void, longPressAction: (() -> Void)? = nil) -> some View {
        let icon = themeManager.readerToolbarIcon(for: button, colorScheme: themeColorScheme)
        let iconSize = themeManager.readerToolbarIconSize
        let iconView = Group {
            if showsProgress {
                ProgressView()
                    .controlSize(.regular)
                    .tint(toolbarTintColor)
            } else if icon.type == .custom, let data = icon.imageData, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize + 3, height: iconSize + 3)
            } else if isActive, let activeSF = activeSFSymbol {
                Image(systemName: activeSF)
                    .font(.system(size: iconSize, weight: .regular))
                    .foregroundColor(toolbarTintColor)
            } else {
                Image(systemName: icon.sfSymbolName ?? button.defaultSFSymbol)
                    .font(.system(size: iconSize, weight: .regular))
                    .foregroundColor(toolbarTintColor)
            }
        }

        let content = Group {
            if settings.readerBottomToolbarStyle == .classic2 {
                VStack(spacing: toolbarActionLabelSpacing) {
                    iconView
                        .frame(height: toolbarActionIconHeight)

                    Text(button.displayName)
                        .font(.readerUI(.caption2))
                        .foregroundStyle(toolbarTintColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } else {
                iconView.frame(height: max(44, iconSize + 10))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsProgress ? "朗读启动中" : button.displayName)

        return Group {
            if let longPressAction {
                content
                    .onTapGesture { action() }
                    .onLongPressGesture {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        longPressAction()
                    }
            } else {
                Button(action: action) { content }
                    .buttonStyle(.plain)
            }
        }
        .allowsHitTesting(!showsProgress)
        .accessibilityIdentifier("reader.toolbar.\(button.rawValue)")
    }
}

private struct ReaderToolbarProgressSlider: UIViewRepresentable {
    @Binding var value: Double
    let inRange: ClosedRange<Double>
    let tintColor: Color
    let onEditingChanged: (Bool) -> Void

    init(
        value: Binding<Double>,
        in inRange: ClosedRange<Double>,
        tintColor: Color,
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        _value = value
        self.inRange = inRange
        self.tintColor = tintColor
        self.onEditingChanged = onEditingChanged
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider(frame: .zero)
        slider.isContinuous = true
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.beginEditing(_:)), for: .touchDown)
        slider.addTarget(
            context.coordinator,
            action: #selector(Coordinator.endEditing(_:)),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = Float(inRange.lowerBound)
        slider.maximumValue = Float(inRange.upperBound)

        let clampedValue = min(max(value, inRange.lowerBound), inRange.upperBound)
        if !context.coordinator.isEditing || abs(Double(slider.value) - clampedValue) > 0.001 {
            slider.value = Float(clampedValue)
        }

        let resolvedTint = UIColor(tintColor)
        slider.minimumTrackTintColor = resolvedTint
        slider.thumbTintColor = nil
        slider.maximumTrackTintColor = resolvedTint.withAlphaComponent(0.18)
    }

    final class Coordinator: NSObject {
        var parent: ReaderToolbarProgressSlider
        var isEditing = false

        init(_ parent: ReaderToolbarProgressSlider) {
            self.parent = parent
        }

        @objc func valueChanged(_ slider: UISlider) {
            parent.value = Double(slider.value)
        }

        @objc func beginEditing(_ slider: UISlider) {
            isEditing = true
            parent.onEditingChanged(true)
        }

        @objc func endEditing(_ slider: UISlider) {
            parent.value = Double(slider.value)
            isEditing = false
            parent.onEditingChanged(false)
        }
    }
}

enum ReaderQuickSettingsPanelKind {
    case quick
    case spacing
    case tts
}

struct ReaderMoreActionItem: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    var isEnabled: Bool = true
    var isSelected: Bool = false
    let action: () -> Void
}

struct ReaderMoreInfoItem: Identifiable {
    let id: String
    let title: String
    let value: String
    let systemImage: String
}

extension Animation {
    static var readerTopMorePanel: Animation {
        .spring(response: 0.32, dampingFraction: 0.88, blendDuration: 0.08)
    }

    static var readerTopMoreActionDismiss: Animation {
        .easeOut(duration: 0.16)
    }

    static var readerQuickSettingsActionDismiss: Animation {
        .easeOut(duration: 0.16)
    }
}

extension AnyTransition {
    static var readerTopMorePanel: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.96, anchor: .topTrailing))
                .combined(with: .offset(x: 0, y: -8)),
            removal: .opacity
                .combined(with: .scale(scale: 0.98, anchor: .topTrailing))
                .combined(with: .offset(x: 0, y: -5))
        )
    }
}

struct ReaderTopMoreActionsPanel<Cover: View>: View {
    let title: String
    let subtitle: String?
    var details: [ReaderMoreInfoItem] = []
    let actions: [ReaderMoreActionItem]
    var onHeaderTap: (() -> Void)? = nil
    let onDismiss: () -> Void
    let cover: () -> Cover

    @Environment(\.colorScheme) private var colorScheme

    private let actionDismissDelay: TimeInterval = 0.18

    var body: some View {
        VStack(spacing: 12) {
            header
            actionGrid
        }
        .padding(12)
        .readerToolbarCard(cornerRadius: 24)
        .frame(maxWidth: 410)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 20)
    }

    private var header: some View {
        Group {
            if let onHeaderTap {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    dismissThenPerform(onHeaderTap)
                } label: {
                    headerContent
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看详情")
            } else {
                headerContent
            }
        }
    }

    private var headerContent: some View {
        HStack(spacing: 12) {
            coverView

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.readerUI(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
                    .appThemeText(.primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.readerUI(.footnote))
                        .lineLimit(1)
                        .appThemeText(.secondary)
                }

                if !visibleDetails.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(visibleDetails.prefix(4)) { item in
                            detailRow(item)
                        }
                    }
                    .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .modifier(ReaderTopMoreInnerSurface(cornerRadius: 24))
    }

    private var visibleDetails: [ReaderMoreInfoItem] {
        details.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func detailRow(_ item: ReaderMoreInfoItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.systemImage)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 13)
                .appThemeAccent(opacity: colorScheme == .dark ? 0.72 : 0.62)

            Text(item.title)
                .font(.readerUI(size: 11, weight: .medium))
                .appThemeText(.secondary, opacity: colorScheme == .dark ? 0.72 : 0.68)

            Text(item.value)
                .font(.readerUI(size: 11, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .appThemeText(.primary, opacity: 0.86)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.055))
        )
    }

    private var coverView: some View {
        cover()
            .scaledToFill()
            .frame(width: 76, height: 102)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08), lineWidth: 0.7)
            )
    }

    @ViewBuilder
    private var actionGrid: some View {
        actionGridContent
    }

    private var actionGridContent: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4),
            spacing: 4
        ) {
            ForEach(actions) { item in
                actionButton(item)
            }
        }
    }

    private func actionButton(_ item: ReaderMoreActionItem) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            dismissThenPerform(item.action)
        } label: {
            VStack(spacing: 7) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .modifier(ReaderTopMoreActionIconForeground(isSelected: item.isSelected, opacity: item.isEnabled ? 1 : 0.36))
                    .frame(height: 24)

                Text(item.title)
                    .font(.readerUI(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .modifier(ReaderTopMoreActionTextForeground(isSelected: item.isSelected, opacity: item.isEnabled ? 0.92 : 0.36))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!item.isEnabled)
        .accessibilityIdentifier("reader.action.\(item.id)")
    }

    private func dismissThenPerform(_ action: @escaping () -> Void) {
        withAnimation(.readerTopMoreActionDismiss) {
            onDismiss()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + actionDismissDelay) {
            action()
        }
    }
}

private struct ReaderTopMoreInnerSurface: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .background {
                shape
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.045))
            }
            .overlay {
                shape
                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.08 : 0.28), lineWidth: 0.6)
            }
    }
}

/// Deterministic UI automation entry point for chrome that is normally
/// revealed by the reader's complex UIKit/WebKit tap recognizers. It exists
/// only in the simulator UI-test launch environment; the shipping UI is
/// unchanged, and the button drives the exact same menu state.
struct ReaderUITestMenuTrigger: View {
    @Binding var isPresented: Bool
    let identifier: String
    let actions: [ReaderUITestAction]

    init(isPresented: Binding<Bool>, identifier: String, actions: [ReaderUITestAction] = []) {
        _isPresented = isPresented
        self.identifier = identifier
        self.actions = actions
    }

    var body: some View {
        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
            VStack(alignment: .trailing, spacing: 6) {
                if isPresented {
                    ForEach(actions) { action in
                        Button(action: action.action) {
                            Text(action.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 36)
                                .background(Color.blue, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(action.id)
                    }
                } else if !isPresented {
                    Button {
                        // Defer until the triggering tap has fully left the responder
                        // chain. Otherwise the newly inserted transparent menu
                        // backdrop receives the same UITouch and immediately closes it.
                        NSLog("LeaflowUIFlow ReaderUITestMenuTrigger dispatched identifier=%@", identifier)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            withAnimation(.easeInOut(duration: 0.2)) { isPresented = true }
                        }
                    } label: {
                        Text("测试菜单")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .background(Color.blue, in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("显示阅读工具栏")
                    .accessibilityIdentifier(identifier)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

struct ReaderUITestAction: Identifiable {
    let id: String
    let title: String
    let action: () -> Void
}

private struct ReaderTopMoreActionIconForeground: ViewModifier {
    let isSelected: Bool
    let opacity: Double
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(
            themeManager
                .accentColor(for: themeColorScheme)
                .opacity(opacity * (isSelected ? 1 : 0.78))
        )
    }
}

private struct ReaderTopMoreActionTextForeground: ViewModifier {
    let isSelected: Bool
    let opacity: Double
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(
            themeManager
                .primaryTextColor(for: themeColorScheme)
                .opacity(opacity * (isSelected ? 1 : 0.84))
        )
    }
}

struct ReaderQuickSettingsPanel: View {
    @StateObject private var settings = ReadingSettings.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme

    @ObservedObject private var fontService = CustomFontService.shared

    let onDisplay: () -> Void
    let onSpacing: () -> Void
    let onSpeech: () -> Void
    let onHighlight: () -> Void
    let onBrowser: () -> Void
    let onChapterTitle: () -> Void
    let onMore: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    adjustmentButton(systemImage: "textformat.size.smaller") {
                        settings.fontSize = max(10, settings.fontSize - 1)
                    }

                    Slider(value: $settings.fontSize, in: 10...40, step: 1)
                        .tint(.accentColor)

                    adjustmentButton(systemImage: "textformat.size.larger") {
                        settings.fontSize = min(40, settings.fontSize + 1)
                    }

                    fontMenu
                }

                Divider()
                    .overlay(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.1))

                VStack(spacing: 8) {
                    themeStrip(themes: themeManager.lightThemes, selectedId: themeManager.lightModeThemeId, symbol: "sun.max")
                    themeStrip(themes: themeManager.darkThemes, selectedId: themeManager.darkModePairId ?? "dark_default", symbol: "moon")
                    autoDarkModeRow
                }

                Divider()
                    .overlay(Color.white.opacity(colorScheme == .dark ? 0.06 : 0.1))

                pageModeStrip
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
            )

            quickActionGrid
        }
        .padding(14)
        .readerToolbarCard(cornerRadius: 24)
        .frame(maxWidth: 500)
        .padding(.horizontal, 12)
    }

    private var quickActionGrid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
            spacing: 10
        ) {
            quickActionButton(title: "显示设置", systemImage: "textformat.size", action: onDisplay)
            quickActionButton(title: "间距设置", systemImage: "line.3.horizontal.decrease", action: onSpacing)
            quickActionButton(title: "朗读设置", systemImage: "speaker.wave.2", action: onSpeech)
            quickActionButton(title: "高亮设置", systemImage: "highlighter", action: onHighlight)
            quickActionButton(title: "段评设置", systemImage: "text.bubble", action: onBrowser)
            quickActionButton(title: "标题样式", systemImage: "textformat", action: onChapterTitle)
            quickActionButton(title: "页眉页脚", systemImage: "doc.text", action: {
                NotificationCenter.default.post(name: .readerEnterWidgetEditMode, object: nil)
            })
            quickActionButton(title: "更多设置", systemImage: "ellipsis.circle", action: onMore)
        }
    }

    private var fontMenu: some View {
        Menu {
            Button {
                settings.fontFamily = "System"
            } label: {
                fontMenuLabel(title: "系统字体", isSelected: settings.fontFamily == "System")
            }

            if !fontService.importedFonts.isEmpty {
                Divider()

                ForEach(fontService.importedFonts) { font in
                    Button {
                        settings.fontFamily = font.postScriptName
                    } label: {
                        fontMenuLabel(title: font.managementDisplayName, isSelected: settings.fontFamily == font.postScriptName)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(currentFontName)
                    .font(.readerUI(.subheadline).weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .appThemeText(.primary)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
            )
        }
        .buttonStyle(.plain)
        .frame(width: 112)
    }

    @ViewBuilder
    private func fontMenuLabel(title: String, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
            if isSelected {
                Image(systemName: "checkmark")
            }
        }
    }

    private var currentFontName: String {
        fontService.displayName(forFontFamily: settings.fontFamily)
    }

    private var autoDarkModeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 12, weight: .semibold))
                .appThemeText(.secondary)

            Text("跟随系统深浅色")
                .font(.readerUI(.subheadline).weight(.medium))
                .appThemeText(.primary)

            Spacer()

            Toggle("", isOn: autoDarkModeBinding)
                .labelsHidden()
                .tint(.accentColor)
                .scaleEffect(0.78)
        }
        .padding(.top, 2)
    }

    private var autoDarkModeBinding: Binding<Bool> {
        Binding(
            get: { themeManager.autoDarkMode },
            set: { newValue in
                themeManager.autoDarkMode = newValue
                if newValue {
                    themeManager.checkAndSwitchAppearance()
                }
                UserDefaults.standard.set(newValue, forKey: "readerAutoDarkMode")
            }
        )
    }

    private var pageModeStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "book.pages")
                .font(.system(size: 12, weight: .semibold))
                .appThemeText(.secondary)
                .frame(width: 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReadingSettings.PageMode.allCases, id: \.self) { mode in
                        Button {
                            settings.pageMode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.readerUI(size: 12, weight: .medium))
                                .appThemeTextOrWhite(.primary, inverted: settings.pageMode == mode)
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .background(
                                    Capsule()
                                        .fill(settings.pageMode == mode ? Color.accentColor : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func themeStrip(
        themes: [ReaderTheme],
        selectedId: String,
        symbol: String
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .appThemeText(.secondary)
                .frame(width: 18)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(themes) { theme in
                        let isSelected = selectedId == theme.id
                        Button {
                            themeManager.applyUserSelectedTheme(theme)
                        } label: {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.backgroundColor)
                                .frame(width: 34, height: 34)
                                .overlay {
                                    Text("文")
                                        .font(.readerUI(size: 12, weight: .medium))
                                        .foregroundStyle(theme.textColor)
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(isSelected ? Color.accentColor : Color.white.opacity(0.08), lineWidth: isSelected ? 2 : 0.6)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func adjustmentButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(
                    Circle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.08))
                )
        }
        .buttonStyle(.plain)
        .appThemeText(.primary)
    }

    private func quickActionButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(height: 18)

                Text(title)
                    .font(.readerUI(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .appThemeText(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08))
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct ReaderSpacingSettingsPanel: View {
    @StateObject private var settings = ReadingSettings.shared
    @ObservedObject private var appThemeManager = AppThemeManager.shared

    let onBack: () -> Void

    private var panelColorScheme: ColorScheme {
        appThemeManager.appAppearanceColorScheme
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(panelColorScheme == .dark ? 0.18 : 0.08))
                        )
                }
                .buttonStyle(.plain)
                .appThemeText(.primary)

                Spacer()

                Text("间距设置")
                    .font(.readerUI(.headline).weight(.semibold))
                    .appThemeText(.primary)

                Spacer()

                Color.clear
                    .frame(width: 32, height: 32)
            }

            spacingCard {
                adjustmentRow(title: "行间距", value: settings.lineSpacing, binding: adjustmentBinding(for: \.lineSpacing, range: 0...100, defaultValue: 8), range: 0...100, defaultValue: 8)
                adjustmentRow(title: "段间距", value: settings.paragraphSpacing, binding: adjustmentBinding(for: \.paragraphSpacing, range: 0...150, defaultValue: 8), range: 0...150, defaultValue: 8)
                adjustmentRow(title: "左边距", value: settings.leftPageMargin, binding: adjustmentBinding(for: \.leftPageMargin, range: 0...120, defaultValue: 16), range: 0...120, defaultValue: 16)
                adjustmentRow(title: "右边距", value: settings.rightPageMargin, binding: adjustmentBinding(for: \.rightPageMargin, range: 0...120, defaultValue: 16), range: 0...120, defaultValue: 16)
                adjustmentRow(title: "上边距", value: settings.topInsetExtra, binding: adjustmentBinding(for: \.topInsetExtra, range: -100...400, defaultValue: 0), range: -100...400, defaultValue: 0)
                adjustmentRow(title: "下边距", value: settings.bottomInsetExtra, binding: adjustmentBinding(for: \.bottomInsetExtra, range: -100...400, defaultValue: 0), range: -100...400, defaultValue: 0)
            }
        }
        .padding(14)
        .readerToolbarCard(cornerRadius: 24)
        .frame(maxWidth: 500)
        .padding(.horizontal, 12)
        .environment(\.colorScheme, panelColorScheme)
        .appThemeColorScheme(panelColorScheme)
        .tint(appThemeManager.accentColor(for: panelColorScheme))
    }

    private func spacingCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 14) {
            content()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.primary.opacity(panelColorScheme == .dark ? 0.12 : 0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(panelColorScheme == .dark ? 0.06 : 0.12), lineWidth: 0.8)
        )
    }

    private func adjustmentRow(
        title: String,
        value: CGFloat,
        binding: Binding<CGFloat>,
        range: ClosedRange<CGFloat>,
        defaultValue: CGFloat
    ) -> some View {
        ReaderDeferredAdjustmentSlider(
            title: title,
            adjustment: adjustmentPercent(value, range: range, defaultValue: defaultValue),
            style: .settingsRow,
            onCommit: { binding.wrappedValue = $0 }
        )
    }

    private func adjustmentBinding(
        for keyPath: ReferenceWritableKeyPath<ReadingSettings, CGFloat>,
        range: ClosedRange<CGFloat>,
        defaultValue: CGFloat
    ) -> Binding<CGFloat> {
        Binding(
            get: { adjustmentPercent(settings[keyPath: keyPath], range: range, defaultValue: defaultValue) },
            set: { settings[keyPath: keyPath] = valueFromAdjustment($0, range: range, defaultValue: defaultValue) }
        )
    }

    private func adjustmentPercent(_ value: CGFloat, range: ClosedRange<CGFloat>, defaultValue: CGFloat) -> CGFloat {
        let clampedValue = min(max(value, range.lowerBound), range.upperBound)
        if clampedValue >= defaultValue {
            let span = range.upperBound - defaultValue
            guard span > 0 else { return 0 }
            return (clampedValue - defaultValue) / span * 100
        }
        let span = defaultValue - range.lowerBound
        guard span > 0 else { return 0 }
        return (clampedValue - defaultValue) / span * 100
    }

    private func valueFromAdjustment(_ adjustment: CGFloat, range: ClosedRange<CGFloat>, defaultValue: CGFloat) -> CGFloat {
        let clampedAdjustment = min(max(adjustment, -100), 100)
        if clampedAdjustment >= 0 {
            return defaultValue + (clampedAdjustment / 100) * (range.upperBound - defaultValue)
        }
        return defaultValue + (clampedAdjustment / 100) * (defaultValue - range.lowerBound)
    }

}

// MARK: - 菜单覆盖层

/// 阅读器菜单覆盖层容器（统一的半透明背景 + 顶部/底部栏过渡动画）
struct ReaderMenuOverlay<TopBar: View, BottomBar: View>: View {
    @Binding var showMenu: Bool
    let onDismissRequest: (() -> Void)?
    let topBar: TopBar
    let bottomBar: BottomBar
    
    init(
        showMenu: Binding<Bool>,
        onDismissRequest: (() -> Void)? = nil,
        @ViewBuilder topBar: () -> TopBar,
        @ViewBuilder bottomBar: () -> BottomBar
    ) {
        self._showMenu = showMenu
        self.onDismissRequest = onDismissRequest
        self.topBar = topBar()
        self.bottomBar = bottomBar()
    }
    
    var body: some View {
        ZStack {
            // 透明背景层：点击空白区域关闭菜单
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .onTapGesture {
                    onDismissRequest?()
                    withAnimation(.lfSmooth(duration: 0.3)) {
                        showMenu = false
                    }
                }
            
            VStack {
                topBar
                    .transition(.move(edge: .top).combined(with: .opacity))

                Spacer()

                bottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea()
        .transition(.opacity)
    }
}

// MARK: - 液态玻璃批处理容器

/// 把同一区块内多个 `glassEffect` 卡片合并到一次渲染通道，显著降低 GPU 负载。
///
/// iOS 26 上每个独立 `glassEffect` 都要单独采样背景并做折射；杂志发现页一屏可能有
/// 几十上百张玻璃卡片，逐个渲染会让滚动时 GPU 持续高负载发热。用 `GlassEffectContainer`
/// 包裹后，容器内的玻璃元素由系统合并渲染，**观感完全不变**但开销大幅下降。
///
/// 仅在使用原生 `glassEffect` 时包容器；禁用玻璃或启用毛玻璃时使用普通背景，直接透传内容。
struct GlassBatchContainer<Content: View>: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    /// 容器内相邻玻璃元素的合并间距，应与区块内卡片实际间距一致，避免误合并。
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    private var usesNativeGlass: Bool {
        !AppThemeManager.shared.disableGlassEffect && !AppThemeManager.shared.enableFrostedGlass
    }

    var body: some View {
        if #available(iOS 26.0, *), usesNativeGlass {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}
