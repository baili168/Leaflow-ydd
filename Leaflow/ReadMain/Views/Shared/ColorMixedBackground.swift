import SwiftUI
import UIKit

// MARK: - 全局混色背景视图

struct ColorMixedBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    var tabPage: TabPage?
    
    @ObservedObject private var themeManager = AppThemeManager.shared
    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }
    
    private var bg: TabBackground {
        if let tab = tabPage {
            return themeManager.background(for: tab)
        }
        return themeManager.currentTheme.defaultBackground
    }
    
    var body: some View {
        if let bgImage = currentBackgroundImage {
            backgroundImageView(bgImage, opacity: currentBackgroundOpacity)
        } else {
            liquidGlassBackground
        }
    }
    
    /// 根据当前 colorScheme 选择背景图
    private var currentBackgroundImage: UIImage? {
        if let tab = tabPage {
            return themeManager.backgroundImage(for: tab, colorScheme: themeColorScheme)
        }
        // 无指定 tab 时，从 defaultBackground 解码
        if themeColorScheme == .dark, let dark = bg.decodedDarkBackgroundImage() {
            return dark
        }
        return bg.decodedBackgroundImage()
    }
    
    /// 根据当前 colorScheme 选择不透明度
    private var currentBackgroundOpacity: Double {
        if themeColorScheme == .dark, bg.hasDarkBackgroundImage {
            return bg.darkBackgroundImageOpacity
        }
        return bg.backgroundImageOpacity
    }
    
    // MARK: - 背景图模式
    
    private func backgroundImageView(_ image: UIImage, opacity: Double) -> some View {
        GeometryReader { geo in
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .opacity(opacity)
                
                if opacity < 1.0 {
                    Color(.systemBackground)
                        .opacity(themeColorScheme == .dark ? 0.6 * (1.0 - opacity) : 0.4 * (1.0 - opacity))
                }
            }
        }
        .ignoresSafeArea()
    }
    
    // MARK: - iOS 26 液体玻璃背景
    
    private var liquidGlassBackground: some View {
        LinearGradient(
            colors: gradientColors,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Circle()
                .fill(primaryColor.opacity(0.15 * intensity))
                .frame(width: 400, height: 400)
                .blur(radius: 80)
                .offset(x: -100, y: -200)
        }
        .overlay {
            Circle()
                .fill(secondaryColor.opacity(0.12 * intensity))
                .frame(width: 380, height: 380)
                .blur(radius: 80)
                .offset(x: 150, y: 100)
        }
        .ignoresSafeArea()
    }

    private var primaryColor: Color {
        themeColorScheme == .dark ? bg.darkPrimaryColor : bg.lightPrimaryColor
    }
    
    private var secondaryColor: Color {
        themeColorScheme == .dark ? bg.darkSecondaryColor : bg.lightSecondaryColor
    }
    
    private var gradientColors: [Color] {
        let base = themeColorScheme == .dark
            ? Color(red: 0.08, green: 0.08, blue: 0.08)
            : Color(red: 0.97, green: 0.97, blue: 0.97)
        return [base, primaryColor.opacity(0.5), secondaryColor.opacity(0.4)]
    }
    
    private var intensity: Double { themeManager.glowIntensity }
}

// MARK: - ViewModifier 便捷修饰器

struct ColorMixedBackgroundModifier: ViewModifier {
    var tabPage: TabPage?
    
    func body(content: Content) -> some View {
        content.background { ColorMixedBackground(tabPage: tabPage).ignoresSafeArea() }
    }
}

extension View {
    /// 添加全局混色背景
    func colorMixedBackground(tab: TabPage? = nil) -> some View {
        modifier(ColorMixedBackgroundModifier(tabPage: tab))
    }
}
