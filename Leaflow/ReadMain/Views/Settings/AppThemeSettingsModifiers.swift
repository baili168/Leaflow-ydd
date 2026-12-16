import SwiftUI

private struct AppThemeSettingsLifecycleModifier: ViewModifier {
    @ObservedObject var themeManager: AppThemeManager
    let editingDarkMode: Bool
    let syncEditingModeWithActiveTheme: () -> Void
    let syncEditingTheme: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                syncEditingModeWithActiveTheme()
                syncEditingTheme()
            }
            .lfOnChange(of: themeManager.currentThemeId) {
                if !editingDarkMode { syncEditingTheme() }
            }
            .lfOnChange(of: themeManager.darkThemeId) {
                if editingDarkMode { syncEditingTheme() }
            }
            .lfOnChange(of: editingDarkMode) {
                syncEditingTheme()
            }
            .lfOnChange(of: themeManager.activeThemeModeIsDark) {
                if themeManager.followSystemTheme {
                    syncEditingModeWithActiveTheme()
                    syncEditingTheme()
                }
            }
    }
}

private struct AppThemeSettingsPresentationsModifier: ViewModifier {
    @Binding var showingSaveDialog: Bool
    @Binding var newThemeName: String
    @Binding var showingDeleteConfirm: Bool
    @Binding var themeToDelete: AppTheme?
    @Binding var showingRenameDialog: Bool
    @Binding var themeToRename: AppTheme?
    @Binding var renameText: String
    @Binding var importErrorMessage: String?
    @Binding var showingImportError: Bool
    let saveNewTheme: () -> Void
    let confirmDeleteTheme: () -> Void
    let renameTheme: () -> Void

    func body(content: Content) -> some View {
        content
            .settingsTextInputAlert(
                "保存主题", isPresented: $showingSaveDialog,
                text: $newThemeName, placeholder: "主题名称",
                confirmTitle: "保存", onConfirm: saveNewTheme
            )
            .alert("删除主题", isPresented: $showingDeleteConfirm) {
                Button("删除", role: .destructive, action: confirmDeleteTheme)
                Button("取消", role: .cancel) { themeToDelete = nil }
            } message: {
                Text("确定要删除「\(themeToDelete?.name ?? "")」吗？")
            }
            .settingsTextInputAlert(
                "重命名主题", isPresented: $showingRenameDialog,
                text: $renameText, placeholder: "新名称", confirmTitle: "确定",
                onConfirm: renameTheme, onCancel: { themeToRename = nil }
            )
            .alert("操作失败", isPresented: $showingImportError) {
                Button("确定", role: .cancel) { }
            } message: {
                Text(importErrorMessage ?? "未知错误")
            }
    }
}

extension View {
    func appThemeSettingsLifecycle(
        themeManager: AppThemeManager,
        editingDarkMode: Bool,
        syncEditingModeWithActiveTheme: @escaping () -> Void,
        syncEditingTheme: @escaping () -> Void
    ) -> some View {
        modifier(AppThemeSettingsLifecycleModifier(
            themeManager: themeManager,
            editingDarkMode: editingDarkMode,
            syncEditingModeWithActiveTheme: syncEditingModeWithActiveTheme,
            syncEditingTheme: syncEditingTheme
        ))
    }

    func appThemeSettingsPresentations(
        showingSaveDialog: Binding<Bool>,
        newThemeName: Binding<String>,
        showingDeleteConfirm: Binding<Bool>,
        themeToDelete: Binding<AppTheme?>,
        showingRenameDialog: Binding<Bool>,
        themeToRename: Binding<AppTheme?>,
        renameText: Binding<String>,
        importErrorMessage: Binding<String?>,
        showingImportError: Binding<Bool>,
        saveNewTheme: @escaping () -> Void,
        confirmDeleteTheme: @escaping () -> Void,
        renameTheme: @escaping () -> Void
    ) -> some View {
        modifier(AppThemeSettingsPresentationsModifier(
            showingSaveDialog: showingSaveDialog,
            newThemeName: newThemeName,
            showingDeleteConfirm: showingDeleteConfirm,
            themeToDelete: themeToDelete,
            showingRenameDialog: showingRenameDialog,
            themeToRename: themeToRename,
            renameText: renameText,
            importErrorMessage: importErrorMessage,
            showingImportError: showingImportError,
            saveNewTheme: saveNewTheme,
            confirmDeleteTheme: confirmDeleteTheme,
            renameTheme: renameTheme
        ))
    }
}
