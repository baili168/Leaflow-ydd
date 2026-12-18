import SwiftUI
import UniformTypeIdentifiers

private struct SourceManageSearchableChromeModifier<ToolbarItems: ToolbarContent, SelectionToolbar: View>: ViewModifier {
    @Binding var searchText: String
    let isSelecting: Bool
    let refresh: () -> Void
    @ToolbarContentBuilder let toolbarContent: () -> ToolbarItems
    @ViewBuilder let selectionToolbar: () -> SelectionToolbar

    func body(content: Content) -> some View {
        content
            .glassSettingsListStyle()
            .searchable(text: $searchText, prompt: "搜索配置名称或分组")
            .navigationTitle("配置管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                toolbarContent()
            }
            .refreshable {
                refresh()
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionToolbar()
                }
            }
    }
}

private struct SourceManagePresentationsModifier<SheetContent: View>: ViewModifier {
    @Binding var activeSheet: SourceManageSheet?
    @Binding var showFileImporter: Bool
    @Binding var showRenameAlert: Bool
    @Binding var renameGroupNewName: String
    let renameGroupOldName: String
    let handleFileImport: (Result<[URL], Error>) -> Void
    let confirmRenameGroup: () -> Void
    @ViewBuilder let sheetContent: (SourceManageSheet) -> SheetContent

    func body(content: Content) -> some View {
        content
            .sheet(item: $activeSheet) { sheet in
                sheetContent(sheet)
                    .onAppear {
                        if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                            NSLog("LeaflowUIFlow SourceManage sheet-visible id=%@", sheet.id)
                        }
                    }
            }
            .copiedFileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false,
                onCompletion: handleFileImport
            )
            .settingsTextInputAlert("重命名分组", isPresented: $showRenameAlert, text: $renameGroupNewName,
                                    placeholder: "新分组名", confirmTitle: "确定",
                                    message: "将「\(renameGroupOldName)」重命名为：", onConfirm: confirmRenameGroup)
    }
}

private struct SourceManageLifecycleModifier: ViewModifier {
    let searchText: String
    let filterOption: SourceFilterOption
    let sortOption: SourceSortOption
    let sortAscending: Bool
    @Binding var dataVersion: Int
    let scheduleRebuildCache: () -> Void

    func body(content: Content) -> some View {
        content
            .lfOnChange(of: searchText) { scheduleRebuildCache() }
            .lfOnChange(of: filterOption) { scheduleRebuildCache() }
            .lfOnChange(of: sortOption) { scheduleRebuildCache() }
            .lfOnChange(of: sortAscending) { scheduleRebuildCache() }
            .lfOnChange(of: dataVersion) { scheduleRebuildCache() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("sourcesDidChange"))) { _ in
                dataVersion += 1
            }
    }
}

extension View {
    func sourceManageChrome<ToolbarItems: ToolbarContent, SelectionToolbar: View>(
        searchText: Binding<String>,
        isSelecting: Bool,
        refresh: @escaping () -> Void,
        @ToolbarContentBuilder toolbarContent: @escaping () -> ToolbarItems,
        @ViewBuilder selectionToolbar: @escaping () -> SelectionToolbar
    ) -> some View {
        modifier(
            SourceManageSearchableChromeModifier(
                searchText: searchText,
                isSelecting: isSelecting,
                refresh: refresh,
                toolbarContent: toolbarContent,
                selectionToolbar: selectionToolbar
            )
        )
    }

    func sourceManagePresentations<SheetContent: View>(
        activeSheet: Binding<SourceManageSheet?>,
        showFileImporter: Binding<Bool>,
        showRenameAlert: Binding<Bool>,
        renameGroupNewName: Binding<String>,
        renameGroupOldName: String,
        handleFileImport: @escaping (Result<[URL], Error>) -> Void,
        confirmRenameGroup: @escaping () -> Void,
        @ViewBuilder sheetContent: @escaping (SourceManageSheet) -> SheetContent
    ) -> some View {
        modifier(
            SourceManagePresentationsModifier(
                activeSheet: activeSheet,
                showFileImporter: showFileImporter,
                showRenameAlert: showRenameAlert,
                renameGroupNewName: renameGroupNewName,
                renameGroupOldName: renameGroupOldName,
                handleFileImport: handleFileImport,
                confirmRenameGroup: confirmRenameGroup,
                sheetContent: sheetContent
            )
        )
    }

    func sourceManageLifecycle(
        searchText: String,
        filterOption: SourceFilterOption,
        sortOption: SourceSortOption,
        sortAscending: Bool,
        dataVersion: Binding<Int>,
        scheduleRebuildCache: @escaping () -> Void
    ) -> some View {
        modifier(
            SourceManageLifecycleModifier(
                searchText: searchText,
                filterOption: filterOption,
                sortOption: sortOption,
                sortAscending: sortAscending,
                dataVersion: dataVersion,
                scheduleRebuildCache: scheduleRebuildCache
            )
        )
    }
}
