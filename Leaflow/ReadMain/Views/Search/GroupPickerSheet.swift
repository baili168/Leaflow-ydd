import SwiftUI

// MARK: - 分组选择器
struct GroupPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let allGroups: [String]
    @Binding var selectedGroups: Set<String>

    var body: some View {
        LFNavigationStack {
            List {
                Section {
                    Button {
                        selectedGroups = Set(allGroups)
                    } label: {
                        HStack {
                            Text("全选")
                            Spacer()
                            if selectedGroups.count == allGroups.count {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                    }

                    Button {
                        selectedGroups.removeAll()
                    } label: {
                        Text("取消全选")
                    }
                }
                .glassListSection()

                Section("配置分组 (\(allGroups.count))") {
                    ForEach(allGroups, id: \.self) { group in
                        Button {
                            if selectedGroups.contains(group) {
                                selectedGroups.remove(group)
                            } else {
                                selectedGroups.insert(group)
                            }
                        } label: {
                            HStack {
                                Text(group)
                                    .appThemeText(.primary)
                                Spacer()
                                if selectedGroups.contains(group) {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }
                .glassListMultiRowSection()
            }
            .navigationTitle("选择分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .lfFontWeight(.medium)
                }
            }
            .glassSettingsListStyle()
        }
        .lfPresentationDetents([.medium, .large])
    }
}
