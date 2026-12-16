import SwiftUI

// MARK: - 设置页：目录规则管理

/// 全局目录规则管理视图（从 SettingsView 进入）
/// 展示内置预设规则 + 用户自定义规则，支持增删改自定义规则
struct ChapterRuleSettingsView: View {
    @StateObject private var ruleManager = ChapterRuleManager.shared
    @State private var showAddSheet = false
    @State private var editingRule: ChapterRule? = nil

    private var mergedRules: [ChapterRule] {
        ruleManager.allRules
    }

    private func isPresetRule(_ rule: ChapterRule) -> Bool {
        ChapterRuleManager.presetRules.contains(where: { $0.pattern == rule.pattern })
    }
    
    var body: some View {
        List {
            Group {
            // 合并规则列表（内置 + 自定义）
            Section {
                ForEach(mergedRules) { rule in
                    let isPreset = isPresetRule(rule)
                    Group {
                        if isPreset {
                            ruleCell(rule: rule, isPreset: true)
                        } else {
                            Button {
                                editingRule = rule
                            } label: {
                                ruleCell(rule: rule, isPreset: false)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if !isPreset {
                            Button(role: .destructive) {
                                ruleManager.deleteRule(rule)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }

                Button {
                    showAddSheet = true
                } label: {
                    Label("添加自定义规则", systemImage: "plus.circle")
                }
            } header: {
                Text("规则列表")
            } footer: {
                Text("内置与自定义规则已合并展示。内置规则不可编辑或删除；自定义规则可点击编辑并左滑删除。")
            }
            }
            .glassListMultiRowSection()
        }
        .glassSettingsListStyle()
        .navigationTitle("目录规则")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddSheet) {
            ChapterRuleEditView(mode: .add)
                .appAppearanceColorScheme()
        }
        .sheet(item: $editingRule) { rule in
            ChapterRuleEditView(mode: .edit(rule))
                .appAppearanceColorScheme()
        }
        .appAppearanceColorScheme()
    }

    @ViewBuilder
    private func ruleCell(rule: ChapterRule, isPreset: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(rule.name)
                    .font(.body)
                    .appThemeText(.primary)

                Text(isPreset ? "内置" : "自定义")
                    .font(.caption2)
                    .foregroundColor(isPreset ? .secondary : .accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((isPreset ? Color.secondary.opacity(0.14) : Color.accentColor.opacity(0.14)))
                    .cornerRadius(4)
            }

            Text(rule.pattern)
                .font(.caption)
                .appThemeText(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 规则编辑视图

struct ChapterRuleEditView: View {
    enum Mode: Identifiable {
        case add
        case edit(ChapterRule)
        
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let r): return r.id.uuidString
            }
        }
    }
    
    let mode: Mode
    
    @StateObject private var ruleManager = ChapterRuleManager.shared
    @Environment(\.dismiss) private var dismiss
    
    @State private var name: String = ""
    @State private var pattern: String = ""
    @State private var validationError: String? = nil
    
    var body: some View {
        LFNavigationStack {
            List {
                Section {
                    TextField("规则名称", text: $name)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("正则表达式")
                            .font(.caption)
                            .appThemeText(.secondary)
                        TextEditor(text: $pattern)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 44, maxHeight: 120)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("规则信息")
                } footer: {
                    Text("正则按行匹配（多行模式）。多条模式可用 | 分隔。")
                }
                
                if let error = validationError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle(isAdding ? "添加规则" : "编辑规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") { save() }
                        .font(.body.weight(.bold))
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty ||
                                  pattern.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if case .edit(let rule) = mode {
                    name = rule.name
                    pattern = rule.pattern
                }
            }
        }
    }
    
    private var isAdding: Bool {
        if case .add = mode { return true }
        return false
    }
    
    private func save() {
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        
        do {
            _ = try NSRegularExpression(pattern: trimmedPattern, options: [.anchorsMatchLines])
        } catch {
            validationError = "正则语法错误: \(error.localizedDescription)"
            return
        }
        
        switch mode {
        case .add:
            ruleManager.addRule(ChapterRule(name: trimmedName, pattern: trimmedPattern))
        case .edit(let original):
            var updated = original
            updated.name = trimmedName
            updated.pattern = trimmedPattern
            ruleManager.updateRule(updated)
        }
        dismiss()
    }
}

// MARK: - 阅读器：目录规则选择器（简洁版）

/// 阅读器内的规则选择器，只选择应用，不编辑
struct ChapterRulePickerView: View {
    @Binding var book: LocalBook
    let onReParsed: (LocalBook) -> Void
    
    @StateObject private var ruleManager = ChapterRuleManager.shared
    @ObservedObject private var localBookService = LocalBookService.shared
    
    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false

    var body: some View {
        LFNavigationStack {
            List {
                // 无规则
                ruleRow(name: "按固定长度分章", pattern: nil)
                
                // 所有规则（内置 + 自定义）
                ForEach(ruleManager.allRules) { rule in
                    ruleRow(name: rule.name, pattern: rule.pattern)
                }
            }
            .navigationTitle("目录规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .overlay {
                if isApplying {
                    Color.black.opacity(0.15).ignoresSafeArea()
                    ProgressView("正在解析...")
                        .padding(20)
                        .background(AppThemeSurface.fill(), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .allowsHitTesting(!isApplying)
        }
        .lfPresentationDetents([.medium, .large])
        .lfPresentationDragIndicator(.visible)
        .task {
            if let latest = localBookService.localBooks.first(where: { $0.id == book.id }) {
                book = latest
            }
        }
    }
    
    private func ruleRow(name: String, pattern: String?) -> some View {
        let isSelected = book.chapterPattern == pattern
        return Button {
            Task { await applyRule(pattern: pattern) }
        } label: {
            HStack {
                Text(name)
                    .appThemeText(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundColor(.accentColor)
                        .font(.body.weight(.semibold))
                }
            }
        }
        .disabled(isSelected)
    }

    private func applyRule(pattern: String?) async {
        guard pattern != book.chapterPattern else { return }
        
        isApplying = true
        
        book.chapterPattern = pattern
        localBookService.updateChapterPattern(book: book, pattern: pattern)
        
        let updated = await localBookService.reparseChapters(book)
        book = updated
        
        isApplying = false
        
        onReParsed(updated)
        dismiss()
    }
}
