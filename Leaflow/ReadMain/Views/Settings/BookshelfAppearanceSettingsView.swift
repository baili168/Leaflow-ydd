import SwiftUI

struct BookshelfAppearanceSettingsView: View {
    @Binding var editingTheme: AppTheme?
    @ObservedObject private var themeManager = AppThemeManager.shared

    var body: some View {
        Group {
            settingsList
        }
        .navigationTitle("书架设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var settingsList: some View {
        List {
            headerSection
            gridSection
            listCardSection
            tagSection
        }
        .settingsCardListStyle()
    }

    @ViewBuilder
    private var headerSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Picker("顶部样式", selection: Binding(
                get: { editingTheme?.bookshelfHeaderStyle ?? .groupSearch },
                set: { newValue in
                    updateTheme { $0.bookshelfHeaderStyle = newValue }
                }
            )) {
                ForEach(BookshelfHeaderStyle.allCases, id: \.self) { style in
                    Text(style.displayName).tag(style)
                }
            }
        }

    }

    @ViewBuilder
    private var gridSection: some View {
        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Picker("网格列数", selection: Binding(
                get: {
                    BookshelfGridColumnSetting.sanitize(
                        editingTheme?.bookshelfGridColumnCount ?? BookshelfGridColumnSetting.defaultValue
                    )
                },
                set: { newValue in
                    updateTheme {
                        $0.bookshelfGridColumnCount = BookshelfGridColumnSetting.sanitize(newValue)
                    }
                }
            )) {
                ForEach(BookshelfGridColumnSetting.supportedRange, id: \.self) { count in
                    Text("\(count) 列").tag(count)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var listCardSection: some View {
        let cardHeight = BookshelfListCardSizing.clampedHeight(
            editingTheme?.bookshelfListCardHeight ?? BookshelfListCardSizing.defaultHeight
        )

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("卡片大小")
                    Spacer()
                    Text("\(Int(cardHeight.rounded())) pt")
                        .appThemeText(.secondary)
                        .monospacedDigit()
                }

                Slider(
                    value: Binding<Double>(
                        get: {
                            Double(BookshelfListCardSizing.clampedHeight(
                                editingTheme?.bookshelfListCardHeight ?? BookshelfListCardSizing.defaultHeight
                            ))
                        },
                        set: { setListCardHeight(CGFloat($0)) }
                    ),
                    in: Double(BookshelfListCardSizing.heightRange.lowerBound)...Double(BookshelfListCardSizing.heightRange.upperBound)
                ) { editing in
                    if !editing { applyEdit() }
                }
            }
        }

    }

    @ViewBuilder
    private var tagSection: some View {
        let showsTags = editingTheme?.bookshelfShowsTags ?? true
        let colorMode = editingTheme?.bookshelfTagTextColorMode ?? .colorful

        settingsCardRow(topGap: SettingsCardMetrics.groupTopGap) {
            Toggle("显示标签", isOn: Binding(
                get: { editingTheme?.bookshelfShowsTags ?? true },
                set: { newValue in
                    updateTheme { $0.bookshelfShowsTags = newValue }
                }
            ))
        }

        if showsTags {
            settingsCardRow {
                VStack(alignment: .leading, spacing: 8) {
                    Text("文字颜色")

                    Picker("文字颜色", selection: Binding(
                        get: { editingTheme?.bookshelfTagTextColorMode ?? .colorful },
                        set: { newValue in
                            updateTheme { $0.bookshelfTagTextColorMode = newValue }
                        }
                    )) {
                        ForEach(BookshelfTagTextColorMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            if colorMode == .custom {
                settingsCardRow {
                    ColorPicker(
                        "自定义文字颜色",
                        selection: Binding(
                            get: {
                                Color(
                                    hex: editingTheme?.bookshelfTagCustomTextColorHex
                                        ?? AppTheme.defaultBookshelfTagCustomTextColorHex
                                )
                            },
                            set: { color in
                                updateTheme { $0.bookshelfTagCustomTextColorHex = color.toHex() }
                            }
                        ),
                        supportsOpacity: false
                    )
                }
            }
        }

    }

    private func updateTheme(_ mutate: (inout AppTheme) -> Void) {
        guard var theme = editingTheme else { return }
        mutate(&theme)
        editingTheme = theme
        themeManager.updateTheme(theme)
    }

    private func setListCardHeight(_ height: CGFloat) {
        guard var theme = editingTheme else { return }
        theme.bookshelfListCardHeight = BookshelfListCardSizing.clampedHeight(height)
        editingTheme = theme
    }

    private func applyEdit() {
        guard let theme = editingTheme else { return }
        themeManager.updateTheme(theme)
    }

}
