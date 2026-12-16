import SwiftUI

/// 样式编辑：外观（CSS / JS）+ 绑定哪些规则。
struct HighlightStyleEditorView: View {
    @StateObject private var settings = ReadingSettings.shared
    @State private var draft: HighlightStyle
    @State private var errors: [ReaderContentPreviewError] = []
    @State private var confirmDelete = false
    @State private var fileError: String?
    @Environment(\.dismiss) private var dismiss
    private let original: HighlightStyle?
    private let cssProxy = CodeEditorProxy()
    private let scriptProxy = CodeEditorProxy()

    init(styleID: String?) {
        let library = ReadingSettings.shared.highlightLibrary
        let existing = styleID.flatMap { id in library.styles.first { $0.id == id } }
        original = existing
        _draft = State(initialValue: existing ?? HighlightStyle(
            name: "新样式",
            css: "color: light-dark(#2F5D8A, #9DBFE0);"
        ))
    }

    private var library: HighlightLibrary { settings.highlightLibrary }
    private var isNew: Bool { original == nil }
    private var hasChanges: Bool { draft != original }
    private var scriptError: String? { HighlightRuleValidator.cachedScriptError(draft.script) }
    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scriptError == nil
    }

    private var boundRules: [HighlightRule] {
        draft.ruleIDs.compactMap { id in library.rules.first { $0.id == id } }
    }

    /// 预览：草稿样式写入当前库并强制启用，只渲染它绑定的规则的效果（其余样式照常）。
    private var previewLibrary: HighlightLibrary {
        var preview = library
        var style = draft
        style.enabled = true
        preview.enabled = true
        preview.upsert(style)
        return preview
    }

    private var previewText: String {
        let samples = boundRules.map(\.sample).filter { !$0.isEmpty }
        return samples.isEmpty ? HighlightBuiltins.previewText : samples.joined(separator: "\n")
    }

    var body: some View {
        HighlightEditorScaffold(previewText: previewText, previewLibrary: previewLibrary, errors: $errors) {
            settingsCardRow(topGap: 12, padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("样式名称", text: $draft.name)
                        .font(.body.weight(.medium))
                    Divider()
                    TextField("一句话描述视觉手法（可选）", text: $draft.summary)
                        .font(.footnote)
                }
            }

            settingsGroupHeader("绑定规则")
            ForEach(library.rules) { rule in
                bindingRow(rule)
            }

            settingsGroupHeader("CSS")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 12) {
                    CodeEditorField(text: $draft.css, placeholder: "color: light-dark(#B8372B, #E06A55);", minHeight: 140, proxy: cssProxy)
                    Divider()
                    HighlightCSSSnippetMenu(scope: .style(rules: boundRules), proxy: cssProxy)
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                HighlightReferenceCard(title: "CSS 参考", sections: HighlightReference.styleCSS)
            }

            settingsGroupHeader("JS（可选）")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 12) {
                    CodeEditorField(text: $draft.script, placeholder: "return { decorate(el, m, ctx) { } };", minHeight: 90, proxy: scriptProxy)
                    if let scriptError {
                        Label(scriptError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if draft.script.isEmpty {
                        Divider()
                        Button("插入示例") { draft.script = HighlightReference.styleScriptExample }
                            .font(.subheadline)
                    }
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                HighlightReferenceCard(title: "JS 参考", sections: HighlightReference.styleJS)
            }

            if !isNew {
                settingsGroupHeader("操作")
                settingsCardRow(action: export, padding: HighlightRowMetrics.padding) {
                    AppThemeSettingsLabel("导出样式（含绑定的规则）", systemImage: "square.and.arrow.up")
                }
                settingsCardRow(action: duplicate, padding: HighlightRowMetrics.padding) {
                    AppThemeSettingsLabel("复制为新样式", systemImage: "plus.square.on.square")
                }
                if let builtin = library.builtinStyle(id: draft.id), builtin != draft {
                    settingsCardRow(action: {
                        draft.css = builtin.css
                        draft.script = builtin.script
                        draft.name = builtin.name
                        draft.summary = builtin.summary
                    }, padding: HighlightRowMetrics.padding) {
                        AppThemeSettingsLabel("恢复内置写法", systemImage: "arrow.uturn.backward")
                    }
                }
                if !draft.isBuiltin {
                    settingsCardRow(action: { confirmDelete = true }, padding: HighlightRowMetrics.padding) {
                        Label("删除样式", systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle(isNew ? "新建样式" : draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .highlightEditorToolbar(hasChanges: hasChanges || isNew, canSave: canSave, onSave: save)
        .alert("导出失败", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(fileError ?? "")
        }
        .confirmationDialog("删除「\(draft.name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                settings.highlightLibrary.removeStyle(id: draft.id)
                dismiss()
            }
        } message: {
            Text("它绑定的规则会变为未绑定。")
        }
    }

    private func bindingRow(_ rule: HighlightRule) -> some View {
        let isBound = draft.ruleIDs.contains(rule.id)
        let owner = library.style(boundTo: rule.id).flatMap { $0.id == draft.id ? nil : $0 }
        return settingsCardRow(action: {
            if isBound {
                draft.ruleIDs.removeAll { $0 == rule.id }
            } else {
                draft.ruleIDs.append(rule.id)
            }
        }, padding: HighlightRowMetrics.padding) {
            HStack(spacing: 10) {
                Image(systemName: isBound ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isBound ? Color.accentColor : Color(uiColor: .tertiaryLabel))
                Text(rule.name)
                    .appThemeText(rule.enabled ? .primary : .secondary)
                Spacer(minLength: 8)
                if let owner {
                    Text(isBound ? "从「\(owner.name)」移入" : "属于「\(owner.name)」")
                        .font(.subheadline)
                        .appThemeText(.tertiary)
                        .lineLimit(1)
                } else if !rule.enabled {
                    Text("已停用")
                        .font(.subheadline)
                        .appThemeText(.tertiary)
                }
            }
        }
    }

    private func save() {
        var style = draft
        style.name = style.name.trimmingCharacters(in: .whitespacesAndNewlines)
        style.summary = style.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.highlightLibrary.upsert(style)
    }

    /// 导出当前编辑中的样式（含未保存的修改）及其绑定的规则
    private func export() {
        let library = HighlightLibrary(enabled: true, styles: [draft], rules: boundRules)
        HighlightFileActions.export(library, name: draft.name) { fileError = $0 }
    }

    private func duplicate() {
        var copy = draft
        copy.id = "style-" + UUID().uuidString.lowercased()
        copy.name = "\(draft.name) 副本"
        // 规则只能属于一个样式，副本不带绑定
        copy.ruleIDs = []
        settings.highlightLibrary.upsert(copy)
        dismiss()
    }
}
