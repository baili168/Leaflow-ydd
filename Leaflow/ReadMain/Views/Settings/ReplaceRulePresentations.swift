import SwiftUI

private struct ReplaceRulePresentationsModifier: ViewModifier {
    @ObservedObject var replaceService: ReplaceRuleService
    let groupedRules: [ReplaceRuleGroup]
    @Binding var showAddSheet: Bool
    @Binding var editingRule: ReplaceRule?
    @Binding var showImportExport: Bool
    @Binding var showClearAlert: Bool
    @Binding var renameGroupName: String?
    @Binding var renameGroupNewName: String
    @Binding var deleteGroupName: String?

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    toolbarMenu
                }
            }
            .sheet(isPresented: $showAddSheet) {
                ReplaceRuleEditView(mode: .add)
            }
            .sheet(item: $editingRule) { rule in
                ReplaceRuleEditView(mode: .edit(rule))
            }
            .sheet(isPresented: $showImportExport) {
                ReplaceRuleImportExportView()
            }
            .alert("确认清空", isPresented: $showClearAlert) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    replaceService.clearAllRules()
                }
            } message: {
                Text("将删除所有替换净化规则，此操作不可撤销。")
            }
            .settingsTextInputAlert("重命名分组", isPresented: Binding(
                get: { renameGroupName != nil },
                set: { if !$0 { renameGroupName = nil } }
            ), text: $renameGroupNewName, placeholder: "新分组名称",
                confirmTitle: "确定", message: renameGroupName.map { "将「\($0)」重命名为：" },
                onConfirm: { [oldName = renameGroupName] in
                    if let oldName {
                        replaceService.renameGroup(oldName, to: renameGroupNewName)
                    }
                    renameGroupName = nil
                }, onCancel: { renameGroupName = nil }
            )
            .alert("删除分组", isPresented: Binding(
                get: { deleteGroupName != nil },
                set: { if !$0 { deleteGroupName = nil } }
            )) {
                Button("取消", role: .cancel) { deleteGroupName = nil }
                Button("删除", role: .destructive) {
                    if let name = deleteGroupName {
                        replaceService.deleteGroup(name)
                    }
                    deleteGroupName = nil
                }
            } message: {
                if let name = deleteGroupName {
                    let count = groupedRules.first(where: { $0.group == name })?.rules.count ?? 0
                    Text("将删除「\(name)」分组下的 \(count) 条规则，此操作不可撤销。")
                }
            }
    }

    private var toolbarMenu: some View {
        Menu {
            Button {
                showAddSheet = true
            } label: {
                Label("添加规则", systemImage: "plus")
            }

            Button {
                showImportExport = true
            } label: {
                Label("导入/导出", systemImage: "square.and.arrow.up.on.square")
            }

            Divider()

            Button {
                replaceService.enableAll()
            } label: {
                Label("全部启用", systemImage: "checkmark.circle")
            }
            .disabled(replaceService.rules.isEmpty)

            Button {
                replaceService.disableAll()
            } label: {
                Label("全部禁用", systemImage: "xmark.circle")
            }
            .disabled(replaceService.rules.isEmpty)

            Divider()

            Button(role: .destructive) {
                showClearAlert = true
            } label: {
                Label("清空所有规则", systemImage: "trash")
            }
            .disabled(replaceService.rules.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }
}

extension View {
    func replaceRulePresentations(
        replaceService: ReplaceRuleService,
        groupedRules: [ReplaceRuleGroup],
        showAddSheet: Binding<Bool>,
        editingRule: Binding<ReplaceRule?>,
        showImportExport: Binding<Bool>,
        showClearAlert: Binding<Bool>,
        renameGroupName: Binding<String?>,
        renameGroupNewName: Binding<String>,
        deleteGroupName: Binding<String?>
    ) -> some View {
        modifier(ReplaceRulePresentationsModifier(
            replaceService: replaceService,
            groupedRules: groupedRules,
            showAddSheet: showAddSheet,
            editingRule: editingRule,
            showImportExport: showImportExport,
            showClearAlert: showClearAlert,
            renameGroupName: renameGroupName,
            renameGroupNewName: renameGroupNewName,
            deleteGroupName: deleteGroupName
        ))
    }
}
