import SwiftUI

/// 从阅读页长按选择后创建替换规则的 Sheet
struct ReplaceRuleCreationSheet: View {
    let sourceText: String
    let onSave: (String, String) -> Void
    
    @State private var pattern: String
    @State private var replacement: String = ""
    @Environment(\.dismiss) private var dismiss
    
    init(sourceText: String, onSave: @escaping (String, String) -> Void) {
        self.sourceText = sourceText
        self.onSave = onSave
        _pattern = State(initialValue: sourceText)
    }
    
    var body: some View {
        LFNavigationStack {
            Form {
                Section("原文") {
                    TextField("匹配文本", text: $pattern)
                }
                
                Section("替换为") {
                    TextField("替换文本（留空则删除）", text: $replacement)
                }
                
                Section {
                    Text("将把所有「\(pattern.prefix(30))」替换为「\(replacement.isEmpty ? "（删除）" : String(replacement.prefix(30)))」")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
            }
            .navigationTitle("创建替换规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(pattern, replacement)
                        dismiss()
                    }
                    .disabled(pattern.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
