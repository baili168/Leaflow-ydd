import SwiftUI

// MARK: - 单源搜索配置选择器
struct SingleSourcePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let sources: [BookSource]
    let onSelect: (BookSource) -> Void

    @State private var searchText = ""

    private var filteredSources: [BookSource] {
        if searchText.isEmpty { return sources }
        let keyword = searchText.lowercased()
        return sources.filter {
            $0.bookSourceName.lowercased().contains(keyword)
            || $0.bookSourceUrl.lowercased().contains(keyword)
            || ($0.bookSourceGroup ?? "").lowercased().contains(keyword)
        }
    }

    /// 按分组聚合（保持组名排序稳定）
    private var groupedSources: [(group: String, sources: [BookSource])] {
        let dict = Dictionary(grouping: filteredSources) { $0.bookSourceGroup ?? "未分组" }
        return dict.sorted { $0.key < $1.key }.map { (group: $0.key, sources: $0.value) }
    }

    var body: some View {
        LFNavigationStack {
            List {
                ForEach(groupedSources, id: \.group) { group, items in
                    Section(group) {
                        ForEach(items) { source in
                            Button {
                                onSelect(source)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.bookSourceName)
                                        .appThemeText(.primary)
                                    Text(source.bookSourceUrl)
                                        .font(.caption)
                                        .appThemeText(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .glassListMultiRowSection()
                }
            }
            .searchable(text: $searchText, prompt: "搜索配置名称")
            .navigationTitle("选择配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
            .glassSettingsListStyle()
        }
        .lfPresentationDetents([.medium, .large])
    }
}
