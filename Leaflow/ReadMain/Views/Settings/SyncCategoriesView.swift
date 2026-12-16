import SwiftUI

/// 同步内容选择页面（二级页）
struct SyncCategoriesView: View {
    @StateObject private var prefs = BackupSyncPreferences.shared

    var body: some View {
        List {
            Section {
                ForEach(SyncCategory.allCases) { category in
                    Toggle(isOn: Binding(
                        get: { prefs.isEnabled(category) },
                        set: { prefs.setEnabled($0, for: category) }
                    )) {
                        AppThemeSettingsLabel(category.displayName, systemImage: category.systemImage)
                    }
                }
            } footer: {
                Text("勾选的项目会包含在备份/上传，恢复时也只还原勾选的项目。体积较大的「本地书籍」默认关闭。")
            }
            .glassListMultiRowSection()
        }
        .glassSettingsListStyle()
        .navigationTitle("同步内容")
        .navigationBarTitleDisplayMode(.inline)
    }
}
