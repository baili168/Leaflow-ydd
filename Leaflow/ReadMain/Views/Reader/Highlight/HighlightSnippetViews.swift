import SwiftUI

// MARK: - 正文片段列表（二级页）

/// 正文片段：不绑定规则、作用于整个正文的 CSS / JS 用例，如首字下沉。勾选即启用。
struct HighlightSnippetListView: View {
    @StateObject private var settings = ReadingSettings.shared
    @State private var editing: EditorTarget?

    private var library: HighlightLibrary { settings.highlightLibrary }

    var body: some View {
        List {
            ForEach(library.snippets) { snippet in
                row(snippet)
            }
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { editing = EditorTarget(id: nil) }, padding: HighlightRowMetrics.listPadding) {
                AppThemeSettingsLabel("新建片段", systemImage: "plus")
            }
        }
        .settingsCardListStyle()
        .navigationTitle("正文")
        .navigationBarTitleDisplayMode(.inline)
        .lfNavigationDestination(item: $editing) { target in
            HighlightSnippetEditorView(snippetID: target.id)
        }
    }

    private func row(_ snippet: ReaderBodySnippet) -> some View {
        settingsCardRow(padding: HighlightRowMetrics.listPadding) {
            HStack(spacing: 10) {
                Button {
                    editing = EditorTarget(id: snippet.id)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(snippet.name)
                                .appThemeText(.primary)
                            if snippet.hasScript { HighlightTag("JS") }
                        }
                        if !snippet.summary.isEmpty {
                            Text(snippet.summary)
                                .font(.footnote)
                                .appThemeText(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(
                    get: { library.snippets.first { $0.id == snippet.id }?.enabled ?? false },
                    set: { value in
                        guard let index = settings.highlightLibrary.snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
                        settings.highlightLibrary.snippets[index].enabled = value
                    }
                ))
                .labelsHidden()
            }
        }
        .contextMenu {
            if !snippet.isBuiltin {
                Button(role: .destructive) {
                    settings.highlightLibrary.removeSnippet(id: snippet.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - 正文片段编辑

struct HighlightSnippetEditorView: View {
    @StateObject private var settings = ReadingSettings.shared
    @State private var draft: ReaderBodySnippet
    @State private var errors: [ReaderContentPreviewError] = []
    @State private var confirmDelete = false
    @State private var fileError: String?
    @Environment(\.dismiss) private var dismiss
    private let original: ReaderBodySnippet?
    private let cssProxy = CodeEditorProxy()
    private let scriptProxy = CodeEditorProxy()

    init(snippetID: String?) {
        let existing = snippetID.flatMap { id in ReadingSettings.shared.highlightLibrary.snippets.first { $0.id == id } }
        original = existing
        _draft = State(initialValue: existing ?? ReaderBodySnippet(name: "新片段", css: ".para {\n  \n}"))
    }

    private var isNew: Bool { original == nil }
    private var hasChanges: Bool { draft != original }
    private var scriptError: String? { HighlightRuleValidator.cachedScriptError(draft.script) }
    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scriptError == nil
    }

    /// 预览：草稿强制启用
    private var previewLibrary: HighlightLibrary {
        var preview = settings.highlightLibrary
        var snippet = draft
        snippet.enabled = true
        preview.upsert(snippet)
        return preview
    }

    var body: some View {
        HighlightEditorScaffold(
            previewText: HighlightBuiltins.previewText,
            previewLibrary: previewLibrary,
            errors: $errors
        ) {
            settingsCardRow(topGap: 12, padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("片段名称", text: $draft.name)
                        .font(.body.weight(.medium))
                    Divider()
                    TextField("一句话说明效果（可选）", text: $draft.summary)
                        .font(.footnote)
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                Toggle("启用", isOn: $draft.enabled)
            }

            settingsGroupHeader("CSS")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 12) {
                    CodeEditorField(text: $draft.css, placeholder: ".para {\n  text-indent: 2em;\n}", minHeight: 140, proxy: cssProxy)
                    Divider()
                    HighlightCSSSnippetMenu(scope: .body, proxy: cssProxy)
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                HighlightReferenceCard(title: "CSS 参考", sections: HighlightReference.bodyCSS)
            }

            settingsGroupHeader("JS（可选）")
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                VStack(alignment: .leading, spacing: 12) {
                    CodeEditorField(text: $draft.script, placeholder: "return { paragraph(p, ctx) { } };", minHeight: 90, proxy: scriptProxy)
                    if let scriptError {
                        Label(scriptError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if draft.script.isEmpty {
                        Divider()
                        Button("插入示例") { draft.script = HighlightReference.bodyScriptExample }
                            .font(.subheadline)
                    }
                }
            }
            settingsCardRow(padding: HighlightRowMetrics.padding) {
                HighlightReferenceCard(title: "JS 参考", sections: HighlightReference.bodyJS)
            }

            if !isNew {
                settingsGroupHeader("操作")
                settingsCardRow(action: export, padding: HighlightRowMetrics.padding) {
                    AppThemeSettingsLabel("导出这个片段", systemImage: "square.and.arrow.up")
                }
                if let builtin = settings.highlightLibrary.builtinSnippet(id: draft.id), builtin != draft {
                    settingsCardRow(action: { draft = builtin }, padding: HighlightRowMetrics.padding) {
                        AppThemeSettingsLabel("恢复内置写法", systemImage: "arrow.uturn.backward")
                    }
                }
                if !draft.isBuiltin {
                    settingsCardRow(action: { confirmDelete = true }, padding: HighlightRowMetrics.padding) {
                        Label("删除片段", systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle(isNew ? "新建片段" : draft.name)
        .navigationBarTitleDisplayMode(.inline)
        .highlightEditorToolbar(hasChanges: hasChanges || isNew, canSave: canSave) {
            var snippet = draft
            snippet.name = snippet.name.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.highlightLibrary.upsert(snippet)
        }
        .confirmationDialog("删除「\(draft.name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                settings.highlightLibrary.removeSnippet(id: draft.id)
                dismiss()
            }
        }
        .alert("导出失败", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(fileError ?? "")
        }
    }

    /// 导出当前编辑中的内容（含未保存的修改）
    private func export() {
        let library = HighlightLibrary(enabled: true, styles: [], rules: [], snippets: [draft])
        HighlightFileActions.export(library, name: draft.name) { fileError = $0 }
    }
}
