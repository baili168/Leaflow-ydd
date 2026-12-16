import SwiftUI

// MARK: - 分组选择器 Sheet
/// 通用分组选择器，支持选择已有分组、创建新分组、移除分组
/// 复用于：批量分组、单个配置分组、分组合并
struct SourceGroupPickerSheet: View {
    /// 已有分组名列表
    let existingGroups: [String]
    /// 选择回调：传入 nil 表示移除分组（设为"未分组"）
    let onSelect: (String?) -> Void
    
    /// 当前配置所在分组（用于高亮显示），传入 nil 表示多选模式不高亮
    var currentGroup: String? = nil
    /// 标题
    var title: String = "移动到分组"
    
    @State private var newGroupName = ""
    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss
    
    private var filteredGroups: [String] {
        if searchText.isEmpty {
            return existingGroups
        }
        let keyword = searchText.lowercased()
        return existingGroups.filter { $0.lowercased().contains(keyword) }
    }
    
    var body: some View {
        LFNavigationStack {
            List {
                // 新建分组
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.circle.fill")
                            .foregroundColor(.accentColor)
                        
                        TextField("输入新分组名", text: $newGroupName)
                            .textFieldStyle(.plain)
                            .submitLabel(.done)
                            .onSubmit { createNewGroup() }
                        
                        if !newGroupName.isEmpty {
                            Button {
                                createNewGroup()
                            } label: {
                                Text("创建")
                                    .font(.themed(.subheadline).weight(.medium))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(Color.accentColor)
                                    .cornerRadius(6)
                            }
                        }
                    }
                } header: {
                    Text("新建分组")
                }
                
                // 已有分组列表
                Section {
                    ForEach(filteredGroups, id: \.self) { group in
                        Button {
                            onSelect(group)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill")
                                    .appThemeText(.secondary)
                                    .frame(width: 24)
                                
                                Text(group)
                                    .appThemeText(.primary)
                                
                                Spacer()
                                
                                if let current = currentGroup, current == group {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                        }
                    }
                    
                    if filteredGroups.isEmpty && !searchText.isEmpty {
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.title3)
                                    .appThemeText(.secondary)
                                Text("没有匹配的分组")
                                    .font(.themed(.subheadline))
                                    .appThemeText(.secondary)
                            }
                            .padding(.vertical, 12)
                            Spacer()
                        }
                    }
                } header: {
                    Text("已有分组（\(existingGroups.count)）")
                }
                
                // 移除分组
                Section {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "folder.badge.minus")
                                .foregroundColor(.orange)
                                .frame(width: 24)
                            
                            Text("移除分组（设为未分组）")
                                .foregroundColor(.orange)
                            
                            Spacer()
                            
                            if currentGroup == nil || currentGroup == "未分组" {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "搜索分组")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
    }
    
    private func createNewGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        onSelect(name)
        dismiss()
    }
}

// MARK: - 分组合并选择器
/// 用于选择合并目标分组
struct SourceGroupMergeSheet: View {
    let currentGroup: String
    let allGroups: [String]
    let onMerge: (String) -> Void
    
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    
    private var targetGroups: [String] {
        let groups = allGroups.filter { $0 != currentGroup }
        if searchText.isEmpty { return groups }
        let keyword = searchText.lowercased()
        return groups.filter { $0.lowercased().contains(keyword) }
    }
    
    var body: some View {
        LFNavigationStack {
            List {
                Section {
                    ForEach(targetGroups, id: \.self) { group in
                        Button {
                            onMerge(group)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill")
                                    .appThemeText(.secondary)
                                    .frame(width: 24)
                                
                                Text(group)
                                    .appThemeText(.primary)
                                
                                Spacer()
                                
                                Image(systemName: "arrow.right")
                                    .appThemeText(.secondary)
                                    .font(.caption)
                            }
                        }
                    }
                    
                    if targetGroups.isEmpty {
                        HStack {
                            Spacer()
                            Text("没有可合并的分组")
                                .font(.themed(.subheadline))
                                .appThemeText(.secondary)
                                .padding(.vertical, 12)
                            Spacer()
                        }
                    }
                } header: {
                    Text("将「\(currentGroup)」合并到")
                } footer: {
                    Text("合并后，「\(currentGroup)」中的全部配置将移动到目标分组")
                }
            }
            .searchable(text: $searchText, prompt: "搜索分组")
            .navigationTitle("合并分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
    }
}
