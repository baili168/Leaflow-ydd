import SwiftUI

private struct AppThemeColorSchemeOverrideKey: EnvironmentKey {
    static let defaultValue: ColorScheme? = nil
}

extension EnvironmentValues {
    var appThemeColorSchemeOverride: ColorScheme? {
        get { self[AppThemeColorSchemeOverrideKey.self] }
        set { self[AppThemeColorSchemeOverrideKey.self] = newValue }
    }
}

private struct AppThemeTextStyleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    let level: AppThemeTextLevel
    let opacity: Double

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(
            themeManager.textColor(level, for: themeColorScheme)
                .opacity(opacity)
        )
    }
}

private struct AppThemeTextOrWhiteModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    let level: AppThemeTextLevel
    let inverted: Bool
    let opacity: Double
    let whiteOpacity: Double

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    func body(content: Content) -> some View {
        if inverted {
            content.foregroundStyle(Color.white.opacity(whiteOpacity))
        } else {
            content.foregroundStyle(
                themeManager.textColor(level, for: themeColorScheme)
                    .opacity(opacity)
            )
        }
    }
}

private struct AppThemeTintModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    let level: AppThemeTextLevel
    let opacity: Double

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    func body(content: Content) -> some View {
        content.tint(
            themeManager.textColor(level, for: themeColorScheme)
                .opacity(opacity)
        )
    }
}

private struct AppThemeAccentModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    let opacity: Double

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    func body(content: Content) -> some View {
        content.foregroundStyle(
            themeManager.accentColor(for: themeColorScheme)
                .opacity(opacity)
        )
    }
}

private struct AppAppearanceColorSchemeModifier: ViewModifier {
    @ObservedObject private var themeManager = AppThemeManager.shared

    private var colorScheme: ColorScheme {
        themeManager.appAppearanceColorScheme
    }

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, colorScheme)
            .appThemeColorScheme(colorScheme)
            .preferredColorScheme(colorScheme)
            .lfToolbarColorScheme(colorScheme, for: .navigationBar)
            .tint(themeManager.accentColor(for: colorScheme))
    }
}

struct AppThemeSettingsLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared

    let title: String
    let systemImage: String
    let titleLevel: AppThemeTextLevel

    init(_ title: String, systemImage: String, titleLevel: AppThemeTextLevel = .primary) {
        self.title = title
        self.systemImage = systemImage
        self.titleLevel = titleLevel
    }

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }

    var body: some View {
        Label {
            Text(title)
                .foregroundStyle(themeManager.textColor(titleLevel, for: themeColorScheme))
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(themeManager.accentColor(for: themeColorScheme))
        }
    }
}

extension View {
    func appThemeColorScheme(_ colorScheme: ColorScheme?) -> some View {
        environment(\.appThemeColorSchemeOverride, colorScheme)
    }

    func appThemeText(_ level: AppThemeTextLevel, opacity: Double = 1) -> some View {
        modifier(AppThemeTextStyleModifier(level: level, opacity: opacity))
    }

    func appThemeTextOrWhite(
        _ level: AppThemeTextLevel,
        inverted: Bool,
        opacity: Double = 1,
        whiteOpacity: Double = 1
    ) -> some View {
        modifier(
            AppThemeTextOrWhiteModifier(
                level: level,
                inverted: inverted,
                opacity: opacity,
                whiteOpacity: whiteOpacity
            )
        )
    }

    func appThemeTint(_ level: AppThemeTextLevel, opacity: Double = 1) -> some View {
        modifier(AppThemeTintModifier(level: level, opacity: opacity))
    }

    func appThemeAccent(opacity: Double = 1) -> some View {
        modifier(AppThemeAccentModifier(opacity: opacity))
    }

    func appAppearanceColorScheme() -> some View {
        modifier(AppAppearanceColorSchemeModifier())
    }
}
