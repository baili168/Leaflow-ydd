import SwiftUI

// MARK: - 替换净化管理主页面

struct ReplaceRuleView: View {
    @StateObject private var replaceService = ReplaceRuleService.shared
    
    @State private var showAddSheet = false
    @State private var editingRule: ReplaceRule? = nil
    @State private var showImportExport = false
    @State private var showClearAlert = false
    @State private var searchText = ""
    @State private var isEditMode = false
    @State private var selectedIDs: Set<Int64> = []
    @State private var collapsedGroups: Set<String> = []
    @State private var renameGroupName: String? = nil
    @State private var renameGroupNewName: String = ""
    @State private var deleteGroupName: String? = nil
    
    /// 按搜索词过滤后的规则列表
    private var filteredRules: [ReplaceRule] {
        if searchText.isEmpty {
            return replaceService.rules
        }
        let query = searchText.lowercased()
        return replaceService.rules.filter {
            $0.name.lowercased().contains(query)
            || $0.pattern.lowercased().contains(query)
            || ($0.group?.lowercased().contains(query) == true)
            || ($0.scope?.lowercased().contains(query) == true)
        }
    }
    
    /// 按分组聚合（nil 分组归入"未分组"）
    private var groupedRules: [ReplaceRuleGroup] {
        let dict = Dictionary(grouping: filteredRules) { $0.group ?? "" }
        return dict.sorted { a, b in
            if a.key.isEmpty { return false }
            if b.key.isEmpty { return true }
            return a.key < b.key
        }.map { ReplaceRuleGroup(group: $0.key.isEmpty ? "未分组" : $0.key, rules: $0.value) }
    }
    
    private var enabledCount: Int {
        replaceService.rules.filter { $0.enabled == true }.count
    }
    
    var body: some View {
        ReplaceRuleListContent(
            replaceService: replaceService,
            rules: replaceService.rules,
            groupedRules: groupedRules,
            enabledCount: enabledCount,
            collapsedGroups: $collapsedGroups,
            editingRule: $editingRule,
            renameGroupName: $renameGroupName,
            renameGroupNewName: $renameGroupNewName,
            deleteGroupName: $deleteGroupName
        )
        .searchable(text: $searchText, prompt: "搜索规则名称、匹配内容...")
        .glassSettingsListStyle()
        .navigationTitle("替换净化")
        .navigationBarTitleDisplayMode(.inline)
        .replaceRulePresentations(
            replaceService: replaceService,
            groupedRules: groupedRules,
            showAddSheet: $showAddSheet,
            editingRule: $editingRule,
            showImportExport: $showImportExport,
            showClearAlert: $showClearAlert,
            renameGroupName: $renameGroupName,
            renameGroupNewName: $renameGroupNewName,
            deleteGroupName: $deleteGroupName
        )
    }
}

struct ReplaceRuleGroup: Identifiable {
    let group: String
    let rules: [ReplaceRule]

    var id: String { group }
}
