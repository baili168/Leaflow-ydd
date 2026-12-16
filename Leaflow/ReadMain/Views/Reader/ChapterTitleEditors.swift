import SwiftUI
import WebKit

// MARK: - 章节标题预览

/// 在设置页内联预览 CSS 章节标题效果，使用 ChapterTitleSnapshotService 离屏渲染截图。
struct ChapterTitlePreviewView: View {
    let titleConfig: ChapterTitleConfig
    let fontFamily: String
    @State private var snapshotImage: UIImage?
    @State private var previewWidth: CGFloat = 0
    // 用 UUID 标记当前请求，防止旧结果覆盖新结果
    @State private var requestID = UUID()

    var body: some View {
        Group {
            if let img = snapshotImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear.frame(height: 120)
            }
        }
        .lfOnGeometryChange(for: CGFloat.self) { $0.size.width } action: { previewWidth = $0 }
        .onAppear { requestSnapshot() }
        .lfOnChange(of: previewWidth) { requestSnapshot() }
        .lfOnChange(of: titleConfig.htmlTemplate) { requestSnapshot() }
        .lfOnChange(of: titleConfig.chapterNumberRegex) { requestSnapshot() }
        .lfOnChange(of: titleConfig.useCustomFont) { requestSnapshot() }
        .lfOnChange(of: titleConfig.showChapterName) { requestSnapshot() }
        .lfOnChange(of: titleConfig.chapterNumberFont) { requestSnapshot() }
        .lfOnChange(of: titleConfig.chapterNameFont) { requestSnapshot() }
        .lfOnChange(of: fontFamily) { requestSnapshot() }
    }

    private func requestSnapshot() {
        guard previewWidth > 0 else { return }
        let id = UUID()
        requestID = id
        ChapterTitleSnapshotService.shared.renderSnapshot(
            template: titleConfig.htmlTemplate,
            title: "第一章 初入江湖",
            chapterIndex: 1,
            width: previewWidth, height: 0,
            chapterNumberRegex: titleConfig.chapterNumberRegex,
            fontFamily: fontFamily,
            useCustomFont: titleConfig.useCustomFont,
            showChapterName: titleConfig.showChapterName,
            bgColor: .clear,
            chapterNumberFont: titleConfig.chapterNumberFont,
            chapterNameFont: titleConfig.chapterNameFont,
            priority: true
        ) { img in
            guard requestID == id else { return }
            snapshotImage = img
        }
    }
}

// MARK: - 章节数正则编辑器

struct ChapterNumberRegexEditorView: View {
    @Binding var regex: String
    @State private var draft: String = ""
    @State private var sampleTitle: String = "第一章 江湖夜雨"

    private static let presets: [(label: String, pattern: String)] = [
        ("默认（第X章/节/回/卷…）", ChapterTitleConfig.defaultChapterNumberRegex),
        ("Chapter N", #"(?i)chapter\s*\d+"#),
        ("纯数字开头", #"^\d+"#),
        ("【第X章】", #"【[^】]*】"#),
    ]

    private var matchResult: (number: String, name: String)? {
        guard !draft.isEmpty,
              let re = try? NSRegularExpression(pattern: draft),
              let m = re.firstMatch(in: sampleTitle, range: NSRange(sampleTitle.startIndex..., in: sampleTitle)),
              let r = Range(m.range, in: sampleTitle) else {
            return nil
        }
        let num = String(sampleTitle[r])
        var rest = sampleTitle
        rest.removeSubrange(r)
        return (num, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var isValidRegex: Bool {
        guard !draft.isEmpty else { return true }
        return (try? NSRegularExpression(pattern: draft)) != nil
    }

    var body: some View {
        Form {
            Section {
                TextField("正则表达式", text: $draft)
                    .font(.system(.body, design: .monospaced))
                    .disableAutocorrection(true)
                    .textInputAutocapitalization(.never)
                    .lfOnChange(of: draft) {
                        regex = draft
                    }

                if !isValidRegex {
                    Text("正则语法错误")
                        .font(.readerUI(.caption))
                        .foregroundColor(.red)
                }
            } header: {
                Text("正则表达式")
            } footer: {
                Text("从章节标题中匹配出「章节数」部分，剩余部分作为「章节名」。未匹配时章节数自动生成。")
            }

            Section {
                ForEach(Self.presets, id: \.pattern) { preset in
                    Button {
                        draft = preset.pattern
                        regex = preset.pattern
                    } label: {
                        HStack {
                            Text(preset.label)
                                .appThemeText(.primary)
                            Spacer()
                            if draft == preset.pattern {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            } header: {
                Text("常用预设")
            }

            Section {
                TextField("输入测试标题", text: $sampleTitle)
                    .disableAutocorrection(true)

                if let result = matchResult {
                    HStack {
                        Text("章节数:")
                            .appThemeText(.secondary)
                        Text(result.number)
                            .fontWeight(.medium)
                    }
                    HStack {
                        Text("章节名:")
                            .appThemeText(.secondary)
                        Text(result.name.isEmpty ? "(空)" : result.name)
                            .fontWeight(.medium)
                    }
                } else {
                    Text("未匹配 — 将使用自动生成的章节数")
                        .appThemeText(.secondary)
                }
            } header: {
                Text("实时测试")
            }
        }
        .navigationTitle("章节数提取正则")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draft = regex }
    }
}

// MARK: - HTML 模板代码编辑器

struct ChapterTitleHTMLEditorView: View {
    @Binding var config: ChapterTitleConfig
    let onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    
    @State private var draft: String = ""
    
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("支持完整 HTML/CSS，占位符可直接插入：")
                    .font(.readerUI(.caption2))
                    .appThemeText(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        tokenButton(title: "插入 章节名", token: "章节名")
                        tokenButton(title: "插入 章节数", token: "章节数")
                        tokenButton(title: "插入 原始标题", token: "原始标题")
                        tokenButton(title: "插入 章节名字体", token: "章节名字体")
                        tokenButton(title: "插入 章节数字体", token: "章节数字体")
                        Button {
                            draft = ChapterTitleConfig.defaultHTMLTemplate
                        } label: {
                            Text("恢复默认")
                                .font(.readerUI(.caption2).weight(.medium))
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.05))
            
            Divider()
            
            // 编辑区
            TextEditor(text: $draft)
                .font(.system(.caption, design: .monospaced))
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .padding(8)
        }
        .navigationTitle("编辑模板")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") {
                    let parsed = ChapterTitleHTMLRenderer.parseTemplate(from: draft).trimmingCharacters(in: .whitespacesAndNewlines)
                    config.htmlTemplate = parsed.isEmpty ? ChapterTitleConfig.defaultHTMLTemplate : parsed
                    // ★ 关键：外部改了模板，必须清掉旧的设计器 JSON，
                    //   否则下次打开设计器会优先用 designerProjectJSON 解出旧设计、覆盖刚改的模板。
                    config.designerProjectJSON = ""
                    onApply()
                    dismiss()
                }
                .font(.readerUI(.subheadline).weight(.semibold))
            }
        }
        .onAppear {
            draft = config.htmlTemplate
        }
    }

    private func tokenButton(title: String, token: String) -> some View {
        Button {
            if !draft.isEmpty, !draft.hasSuffix("\n") {
                draft.append("\n")
            }
            draft.append(token)
        } label: {
            Text(title)
                .font(.readerUI(.caption2).weight(.medium))
        }
        .buttonStyle(.bordered)
    }
}

// MARK: - 章节标题字体选择器（支持"跟随阅读字体"选项）

struct ChapterTitleFontPickerView: View {
    @Binding var selectedFont: String
    let readingFont: String
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var fontService = CustomFontService.shared

    var body: some View {
        List {
            Section("默认") {
                fontRow(name: "", displayName: "跟随阅读字体", previewFont: previewFont(for: readingFont))
            }

            Section("内置字体") {
                fontRow(name: "System", displayName: "系统默认", previewFont: .body)
            }

            if !fontService.importedFonts.isEmpty {
                Section("自定义字体") {
                    ForEach(fontService.importedFonts) { font in
                        fontRow(
                            name: font.postScriptName,
                            displayName: font.managementDisplayName,
                            previewFont: .custom(font.postScriptName, size: 17)
                        )
                    }
                }
            }
        }
        .navigationTitle("选择字体")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fontRow(name: String, displayName: String, previewFont: Font) -> some View {
        Button {
            selectedFont = name
            dismiss()
        } label: {
            HStack {
                Text("预览文字").font(previewFont)
                Spacer()
                Text(displayName).appThemeText(.secondary)
                if selectedFont == name {
                    Image(systemName: "checkmark").foregroundColor(.accentColor)
                }
            }
        }
        .appThemeText(.primary)
    }

    private func previewFont(for fontFamily: String) -> Font {
        if fontFamily == "System" { return .body }
        return .custom(fontFamily, size: 17)
    }
}
