import SwiftUI

// MARK: - 替换规则编辑视图

struct ReplaceRuleEditView: View {
    enum Mode: Identifiable {
        case add
        case edit(ReplaceRule)
        
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let r): return String(r.id)
            }
        }
    }
    
    let mode: Mode
    
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var replaceService = ReplaceRuleService.shared
    
    // 表单字段
    @State private var name: String = ""
    @State private var pattern: String = ""
    @State private var replacement: String = ""
    @State private var isRegex: Bool = true
    @State private var scope: String = ""
    @State private var group: String = ""
    @State private var isCustomGroup: Bool = false
    @State private var enabled: Bool = true
    
    /// 已有的分组列表
    private var existingGroups: [String] { replaceService.allGroups }
    
    // 测试功能
    @State private var testInput: String = ""
    @State private var testOutput: String = ""
    
    // 校验
    @State private var validationError: String? = nil
    
    var body: some View {
        LFNavigationStack {
            List {
                // MARK: - 基本信息
                Section {
                    TextField("规则名称", text: $name)
                    
                    Toggle("启用", isOn: $enabled)
                } header: {
                    Text("基本信息")
                }
                
                // MARK: - 匹配规则
                Section {
                    Toggle("正则表达式", isOn: $isRegex)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("匹配内容")
                            .font(.caption)
                            .appThemeText(.secondary)
                        LFTextField(isRegex ? "输入正则表达式..." : "输入要匹配的文本...", text: $pattern, axis: .vertical)
                            .font(.system(.body, design: .monospaced))
                            .lfLineLimit(1...6)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                    }
                    .padding(.vertical, 4)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("替换为")
                            .font(.caption)
                            .appThemeText(.secondary)
                        LFTextField("留空表示删除匹配内容", text: $replacement, axis: .vertical)
                            .font(.system(.body, design: .monospaced))
                            .lfLineLimit(1...4)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("替换规则")
                } footer: {
                    if isRegex {
                        Text("正则替换支持捕获组引用，如 $1、$2 等。")
                    } else {
                        Text("纯文本精确匹配模式。")
                    }
                }
                
                // MARK: - 作用域
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("适用书名")
                            .font(.caption)
                            .appThemeText(.secondary)
                        LFTextField("留空表示全局生效", text: $scope, axis: .vertical)
                            .font(.system(.body, design: .monospaced))
                            .lfLineLimit(1...3)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                    }
                    .padding(.vertical, 4)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("规则分组")
                            .font(.caption)
                            .appThemeText(.secondary)
                        
                        if existingGroups.isEmpty || isCustomGroup {
                            // 无已有分组或自定义模式：显示输入框
                            HStack {
                                TextField("如：广告净化、格式修复", text: $group)
                                if !existingGroups.isEmpty {
                                    Button {
                                        isCustomGroup = false
                                    } label: {
                                        Image(systemName: "list.bullet")
                                            .appThemeAccent()
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else {
                            // 有已有分组：显示选择器
                            HStack {
                                Picker("", selection: $group) {
                                    Text("未分组").tag("")
                                    ForEach(existingGroups, id: \.self) { g in
                                        Text(g).tag(g)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                
                                Button {
                                    isCustomGroup = true
                                    group = ""
                                } label: {
                                    Image(systemName: "pencil.line")
                                        .appThemeAccent()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("作用域")
                } footer: {
                    Text("多个书名用英文分号(;)分隔。分组用于分类管理，可选择已有分组或自定义。")
                }
                
                // MARK: - 校验错误
                if let error = validationError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundColor(.red)
                    }
                }
                
                // MARK: - 测试区域
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("输入测试文本")
                            .font(.caption)
                            .appThemeText(.secondary)
                        TextEditor(text: $testInput)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 60)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color(.separator), lineWidth: 0.5)
                            )
                    }
                    .padding(.vertical, 4)
                    
                    Button {
                        runTest()
                    } label: {
                        Label("测试替换", systemImage: "play.fill")
                    }
                    .disabled(pattern.trimmingCharacters(in: .whitespaces).isEmpty || testInput.isEmpty)
                    
                    if !testOutput.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("替换结果")
                                .font(.caption)
                                .appThemeText(.secondary)
                            Text(testOutput)
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.green)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color(.systemGray6))
                                .cornerRadius(6)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("测试")
                } footer: {
                    Text("输入示例文本，点击测试查看替换效果。")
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
                    replacement = rule.replacement
                    isRegex = rule.isRegex ?? false
                    scope = rule.scope ?? ""
                    group = rule.group ?? ""
                    // 如果规则有自定义分组且不在已有分组列表中，进入自定义模式
                    isCustomGroup = !group.isEmpty && !existingGroups.contains(group)
                    enabled = rule.enabled ?? true
                }
            }
        }
    }
    
    // MARK: - Helpers
    
    private var isAdding: Bool {
        if case .add = mode { return true }
        return false
    }
    
    private func runTest() {
        validationError = nil
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentInput = testInput
        let checkRegex = isRegex
        let tempRule = ReplaceRule(
            name: name,
            pattern: trimmedPattern,
            replacement: replacement,
            isRegex: checkRegex,
            enabled: true
        )

        Task {
            if checkRegex, let regexErr = await replaceService.validateJavaRegexAsync(trimmedPattern) {
                validationError = "正则语法错误: \(regexErr)"
                testOutput = ""
                return
            }
            testOutput = await replaceService.testRuleAsync(tempRule, on: currentInput)
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        let checkRegex = isRegex
        let currentReplacement = replacement
        let currentEnabled = enabled
        let currentScope = scope
        let currentGroup = group
        let currentMode = mode

        Task {
            // 100% JVM java.util.regex.Pattern validation matching ReplaceRuleEngine (off MainThread)
            if checkRegex, let regexErr = await replaceService.validateJavaRegexAsync(trimmedPattern) {
                validationError = "正则语法错误: \(regexErr)"
                return
            }

            validationError = nil

            switch currentMode {
            case .add:
                let rule = ReplaceRule(
                    name: trimmedName,
                    pattern: trimmedPattern,
                    replacement: currentReplacement,
                    isRegex: checkRegex,
                    enabled: currentEnabled,
                    scope: currentScope.isEmpty ? nil : currentScope,
                    group: currentGroup.isEmpty ? nil : currentGroup
                )
                _ = replaceService.addRule(rule)

            case .edit(let original):
                var updated = original
                updated.name = trimmedName
                updated.pattern = trimmedPattern
                updated.replacement = currentReplacement
                updated.isRegex = checkRegex
                updated.enabled = currentEnabled
                updated.scope = currentScope.isEmpty ? nil : currentScope
                updated.group = currentGroup.isEmpty ? nil : currentGroup
                _ = replaceService.updateRule(updated)
            }

            dismiss()
        }
    }
}
