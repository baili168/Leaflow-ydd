import SwiftUI
import UniformTypeIdentifiers

/// 高亮相关页面的卡片内边距：与设置主页的行一致
enum HighlightRowMetrics {
    static let padding = EdgeInsets(
        top: SettingsCardMetrics.cardVerticalPadding,
        leading: SettingsCardMetrics.cardHorizontalPadding,
        bottom: SettingsCardMetrics.cardVerticalPadding,
        trailing: SettingsCardMetrics.cardHorizontalPadding
    )
    /// 二级列表（样式 / 规则）的单行卡片
    static let listPadding = EdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)
}

// MARK: - 一级页：只提供入口

struct HighlightStudioView: View {
    private enum Route: Hashable, Identifiable {
        case styles, rules, body
        var id: Self { self }
    }

    @StateObject private var settings = ReadingSettings.shared
    @State private var route: Route?
    @State private var previewErrors: [ReaderContentPreviewError] = []
    @State private var showingImporter = false
    @State private var pendingScriptImport: URL?
    @State private var confirmReset = false
    @State private var fileError: String?

    private var library: HighlightLibrary { settings.highlightLibrary }

    var body: some View {
        HighlightEditorScaffold(
            previewText: HighlightBuiltins.previewText,
            previewLibrary: library,
            previewMaxHeight: 200,
            errors: $previewErrors
        ) {
            settingsCardRow(topGap: 12, padding: HighlightRowMetrics.padding) {
                Toggle("启用高亮", isOn: Binding(
                    get: { settings.highlightLibrary.enabled },
                    set: { settings.highlightLibrary.enabled = $0 }
                ))
            }

            entryRow("样式", systemImage: "paintbrush.pointed", detail: "\(library.styles.count) 个", topGap: SettingsCardMetrics.groupTopGap) {
                route = .styles
            }
            entryRow("规则", systemImage: "text.magnifyingglass", detail: "\(library.rules.count) 条") {
                route = .rules
            }
            entryRow("正文", systemImage: "text.alignleft", detail: "\(library.snippets.filter(\.isEffective).count) 个启用") {
                route = .body
            }
        }
        .navigationTitle("高亮样式")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("导入", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        HighlightFileActions.export(library, name: "高亮样式") { fileError = $0 }
                    } label: {
                        Label("导出全部", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        confirmReset = true
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .lfNavigationDestination(item: $route) { route in
            switch route {
            case .styles: HighlightStyleListView()
            case .rules: HighlightRuleListView()
            case .body: HighlightSnippetListView()
            }
        }
        .copiedFileImporter(isPresented: $showingImporter, allowedContentTypes: [.qihighlight], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                if try HighlightRuleFileService.containsScripts(at: url) {
                    pendingScriptImport = url
                } else {
                    importFile(url)
                }
            } catch {
                fileError = error.localizedDescription
            }
        }
        .confirmationDialog("恢复默认样式与规则？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                settings.highlightLibrary = .builtin
            }
        } message: {
            Text("自定义的样式、规则和正文片段都会被清除。")
        }
        .alert("包含脚本", isPresented: Binding(get: { pendingScriptImport != nil }, set: { if !$0 { pendingScriptImport = nil } })) {
            Button("导入", role: .destructive) {
                if let url = pendingScriptImport { importFile(url) }
                pendingScriptImport = nil
            }
            Button("取消", role: .cancel) { pendingScriptImport = nil }
        } message: {
            Text("文件里的 JS 会在正文页面中运行，能读取和改变正文的显示。只导入你信任的文件。")
        }
        .alert("操作失败", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(fileError ?? "")
        }
    }

    private func entryRow(
        _ title: String,
        systemImage: String,
        detail: String,
        topGap: CGFloat = SettingsCardMetrics.rowGap / 2,
        action: @escaping () -> Void
    ) -> some View {
        settingsCardRow(topGap: topGap, action: action, padding: HighlightRowMetrics.padding) {
            HStack(spacing: 12) {
                AppThemeSettingsLabel(title, systemImage: systemImage)
                Spacer(minLength: 8)
                Text(detail)
                    .appThemeText(.secondary)
                HighlightChevron()
            }
        }
    }

    private func importFile(_ url: URL) {
        do {
            let summary = try HighlightRuleFileService.importFile(from: url, settings: settings)
            AppErrorPresenter.shared.success(HighlightRuleFileService.importMessage(summary))
        } catch {
            fileError = error.localizedDescription
        }
    }
}

// MARK: - 二级页：样式列表

struct HighlightStyleListView: View {
    @StateObject private var settings = ReadingSettings.shared
    @State private var editing: EditorTarget?
    @State private var fileError: String?

    private var library: HighlightLibrary { settings.highlightLibrary }

    var body: some View {
        List {
            ForEach(library.styles) { style in
                row(style)
            }
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { editing = EditorTarget(id: nil) }, padding: HighlightRowMetrics.listPadding) {
                AppThemeSettingsLabel("新建样式", systemImage: "plus")
            }
        }
        .settingsCardListStyle()
        .navigationTitle("样式")
        .navigationBarTitleDisplayMode(.inline)
        .lfNavigationDestination(item: $editing) { target in
            HighlightStyleEditorView(styleID: target.id)
        }
        .alert("导出失败", isPresented: Binding(get: { fileError != nil }, set: { if !$0 { fileError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(fileError ?? "")
        }
    }

    private func row(_ style: HighlightStyle) -> some View {
        let ruleNames = style.ruleIDs.compactMap { id in library.rules.first { $0.id == id }?.name }
        return settingsCardRow(padding: HighlightRowMetrics.listPadding) {
            HStack(spacing: 10) {
                Button {
                    editing = EditorTarget(id: style.id)
                } label: {
                    HStack(spacing: 8) {
                        Text(style.name)
                            .appThemeText(.primary)
                        if style.hasScript { HighlightTag("JS") }
                        Spacer(minLength: 8)
                        Text(ruleNames.isEmpty ? "未绑定" : ruleNames.joined(separator: "、"))
                            .font(.subheadline)
                            .appThemeText(ruleNames.isEmpty ? .tertiary : .secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(
                    get: { library.styles.first { $0.id == style.id }?.enabled ?? false },
                    set: { value in
                        guard let index = settings.highlightLibrary.styles.firstIndex(where: { $0.id == style.id }) else { return }
                        settings.highlightLibrary.styles[index].enabled = value
                    }
                ))
                .labelsHidden()
            }
        }
        .contextMenu {
            Button {
                let single = HighlightLibrary(
                    enabled: true,
                    styles: [style],
                    rules: library.rules.filter { style.ruleIDs.contains($0.id) }
                )
                HighlightFileActions.export(single, name: style.name) { fileError = $0 }
            } label: {
                Label("导出样式", systemImage: "square.and.arrow.up")
            }
            if !style.isBuiltin {
                Button(role: .destructive) {
                    settings.highlightLibrary.removeStyle(id: style.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - 二级页：规则列表

struct HighlightRuleListView: View {
    @StateObject private var settings = ReadingSettings.shared
    @State private var editing: EditorTarget?

    private var library: HighlightLibrary { settings.highlightLibrary }

    var body: some View {
        List {
            ForEach(library.rules) { rule in
                row(rule)
            }
            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { editing = EditorTarget(id: nil) }, padding: HighlightRowMetrics.listPadding) {
                AppThemeSettingsLabel("新建规则", systemImage: "plus")
            }
        }
        .settingsCardListStyle()
        .navigationTitle("规则")
        .navigationBarTitleDisplayMode(.inline)
        .lfNavigationDestination(item: $editing) { target in
            HighlightRuleEditorView(ruleID: target.id)
        }
    }

    private func row(_ rule: HighlightRule) -> some View {
        let style = library.style(boundTo: rule.id)
        let invalid = HighlightRuleValidator.cachedRegexError(pattern: rule.pattern, flags: rule.flags) != nil
        return settingsCardRow(padding: HighlightRowMetrics.listPadding) {
            HStack(spacing: 10) {
                Button {
                    editing = EditorTarget(id: rule.id)
                } label: {
                    HStack(spacing: 8) {
                        Text(rule.name)
                            .appThemeText(.primary)
                        if rule.hasScript { HighlightTag("JS") }
                        if invalid {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 8)
                        Text(style?.name ?? "未绑定")
                            .font(.subheadline)
                            .appThemeText(style == nil ? .tertiary : .secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(
                    get: { library.rules.first { $0.id == rule.id }?.enabled ?? false },
                    set: { value in
                        guard let index = settings.highlightLibrary.rules.firstIndex(where: { $0.id == rule.id }) else { return }
                        settings.highlightLibrary.rules[index].enabled = value
                    }
                ))
                .labelsHidden()
            }
        }
        .contextMenu {
            if !rule.isBuiltin {
                Button(role: .destructive) {
                    settings.highlightLibrary.removeRule(id: rule.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - 共用

/// 列表跳转到编辑页的目标；id 为 nil 表示新建
struct EditorTarget: Hashable, Identifiable {
    let id: String?
    private let token: UUID

    init(id: String?) {
        self.id = id
        token = UUID()
    }
}

struct HighlightChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .appThemeText(.tertiary)
    }
}

struct HighlightTag: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            .appThemeText(.secondary)
    }
}

@MainActor
enum HighlightFileActions {
    static func export(_ library: HighlightLibrary, name: String, onError: (String) -> Void) {
        do {
            let url = try HighlightRuleFileService.exportFile(library: library, suggestedFileName: name)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  var top = scene.windows.first?.rootViewController else { return }
            while let presented = top.presentedViewController { top = presented }
            activity.popoverPresentationController?.sourceView = top.view
            top.present(activity, animated: true)
        } catch {
            onError(error.localizedDescription)
        }
    }
}
