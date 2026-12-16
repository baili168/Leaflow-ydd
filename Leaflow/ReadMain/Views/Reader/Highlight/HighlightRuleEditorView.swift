import SwiftUI

/// 规则编辑：只负责匹配；外观由绑定的样式决定。
struct HighlightRuleEditorView: View {
    @StateObject private var settings = ReadingSettings.shared
    @State private var draft: HighlightRule
    @State private var styleID: String?
    @State private var errors: [ReaderContentPreviewError] = []
    @State private var matchCount: Int?
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss
    private let original: HighlightRule?
    private let originalStyleID: String?
    private let scriptProxy = CodeEditorProxy()

    private static let flagTitles: [(flag: Character, title: String)] = [
        ("i", "忽略大小写"), ("m", "多行"), ("s", "点号含换行"), ("u", "Unicode"), ("v", "Unicode 集合"),
    ]

    init(ruleID: String?) {
        let library = ReadingSettings.shared.highlightLibrary
        let existing = ruleID.flatMap { id in library.rules.first { $0.id == id } }
        original = existing
        let style = existing.flatMap { library.style(boundTo: $0.id) }?.id
            // 新规则默认绑定第一个样式，立即可见
            ?? (existing == nil ? library.styles.first?.id : nil)
        originalStyleID = existing == nil ? nil : style
        _styleID = State(initialValue: style)
        _draft = State(initialValue: existing ?? HighlightRule(name: "新规则", pattern: "", sample: ""))
    }

    private var library: HighlightLibrary { settings.highlightLibrary }
    private var isNew: Bool { original == nil }
    private var hasChanges: Bool { draft != original || styleID != originalStyleID }
    private var regexError: String? {
        draft.pattern.isEmpty ? nil : HighlightRuleValidator.cachedRegexError(pattern: draft.pattern, flags: draft.flags)
    }
    private var scriptError: String? { HighlightRuleValidator.cachedScriptError(draft.script) }
    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.pattern.isEmpty && regexError == nil && scriptError == nil
    }

    private var previewLibrary: HighlightLibrary {
        var preview = library
        var rule = draft
        rule.enabled = true
        preview.enabled = true
        if regexError != nil { rule.pattern = "" }
        preview.upsert(rule, styleID: styleID)
        if let styleID, let index = preview.styles.firstIndex(where: { $0.id == styleID }) {
            preview.styles[index].enabled = true
        }
        return preview
    }

    private var previewText: String {
        draft.sample.isEmpty ? HighlightBuiltins.previewText : draft.sample
    }

    var body: some View {
        HighlightEditorScaffold(
            previewText: previewText,
            previewLibrary: previewLibrary,
            onResult: { matchCount = $0[draft.id] ?? 0 },
            errors: $errors
        ) {
            settingsCardRow(topGap: 12, padding: HighlightRowMetrics.padding) {
                TextField("规则名称", text: $draft.name)
                    .font(.body.weight(.medium))
            }

            settingsGroupHeader("正则")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 12) {
                    CodeEditorField(text: $draft.pattern, placeholder: "(?<open>“)(?<text>[^”]*)(?<close>”)", minHeight: 22, singleLine: true)
                    if let regexError {
                        Label(regexError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else if let matchCount, !draft.pattern.isEmpty {
                        Text(matchCount == 0 ? "示例文本中没有命中" : "示例文本中命中 \(matchCount) 处")
                            .font(.footnote)
                            .appThemeText(.secondary)
                    }
                    Divider()
                    flagChips
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                Toggle("不跨段", isOn: $draft.noCrossParagraph)
            }
            settingsGroupHeader("样式")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                Picker("绑定到", selection: $styleID) {
                    Text("不绑定").tag(String?.none)
                    ForEach(library.styles) { style in
                        Text(style.name).tag(Optional(style.id))
                    }
                }
            }

            settingsGroupHeader("示例文本")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("用于预览，留空时使用默认段落")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $draft.sample)
                        .frame(minHeight: 64, maxHeight: 150)
                }
            }

            settingsGroupHeader("JS（可选）")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 12) {
                    CodeEditorField(text: $draft.script, placeholder: "return { match(m, ctx) { } };", minHeight: 90, proxy: scriptProxy)
                    if let scriptError {
                        Label(scriptError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if draft.script.isEmpty {
                        Divider()
                        Button("插入示例") { draft.script = HighlightReference.ruleScriptExample }
                            .font(.subheadline)
                    }
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                HighlightReferenceCard(title: "JS 参考", sections: HighlightReference.ruleJS)
            }

            if !isNew {
                settingsGroupHeader("操作")
                settingsCardRow(action: duplicate, padding: HighlightRowMetrics.padding) {
                    AppThemeSettingsLabel("复制为新规则", systemImage: "plus.square.on.square")
                }
                if let builtin = library.builtinRule(id: draft.id), builtin != draft {
                    settingsCardRow(action: { draft = builtin }, padding: HighlightRowMetrics.padding) {
                        AppThemeSettingsLabel("恢复内置写法", systemImage: "arrow.uturn.backward")
                    }
                }
                if !draft.isBuiltin {
                    settingsCardRow(action: { confirmDelete = true }, padding: HighlightRowMetrics.padding) {
                        Label("删除规则", systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle(isNew ? "新建规则" : draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .highlightEditorToolbar(hasChanges: hasChanges || isNew, canSave: canSave, onSave: save)
        .confirmationDialog("删除「\(draft.name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                settings.highlightLibrary.removeRule(id: draft.id)
                dismiss()
            }
        }
    }

    private var flagChips: some View {
        HStack(spacing: 6) {
            ForEach(Self.flagTitles, id: \.flag) { item in
                let isOn = draft.flags.contains(item.flag)
                Button {
                    toggle(item.flag)
                } label: {
                    VStack(spacing: 1) {
                        Text(String(item.flag))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        Text(item.title)
                            .font(.system(size: 9))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isOn ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                    )
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toggle(_ flag: Character) {
        var flags = draft.flags.filter { $0 != flag }
        if !draft.flags.contains(flag) {
            flags.append(flag)
            if flag == "u" { flags.removeAll { $0 == "v" } }
            if flag == "v" { flags.removeAll { $0 == "u" } }
        }
        draft.flags = HighlightRule.normalizedFlags(flags)
    }

    private func save() {
        var rule = draft
        rule.name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.highlightLibrary.upsert(rule, styleID: styleID)
    }

    private func duplicate() {
        var copy = draft
        copy.id = "rule-" + UUID().uuidString.lowercased()
        copy.name = "\(draft.name) 副本"
        settings.highlightLibrary.upsert(copy, styleID: nil)
        dismiss()
    }
}
