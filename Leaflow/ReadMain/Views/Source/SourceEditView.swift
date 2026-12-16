import SwiftUI
import UIKit

// MARK: - 编辑模式
enum SourceEditMode {
    case create
    case edit(BookSource)
}

struct EditableSourceView: View {
    let source: BookSource
    let dismissOnSave: Bool
    var onSaved: (() -> Void)?

    init(source: BookSource, dismissOnSave: Bool = true, onSaved: (() -> Void)? = nil) {
        self.source = source
        self.dismissOnSave = dismissOnSave
        self.onSaved = onSaved
    }

    var body: some View {
        SourceEditView(mode: .edit(source), dismissOnSave: dismissOnSave, onSaved: onSaved)
    }
}

// MARK: - 配置编辑视图
struct SourceEditView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sourceService: SourceService
    @EnvironmentObject private var presenter: AppErrorPresenter
    
    let mode: SourceEditMode
    let dismissOnSave: Bool
    var onSaved: (() -> Void)?
    private let originalSource: BookSource?
    
    @State private var source: BookSource
    @State private var originalUrl: String = ""
    @State private var sourceVariable: String = ""
    @State private var showingLogin = false
    @State private var showingDebug = false
    @State private var showDiscardAlert = false
    
    // Section 折叠状态
    @State private var expandedSections: Set<EditSection> = [.basic]
    
    init(mode: SourceEditMode, dismissOnSave: Bool = true, onSaved: (() -> Void)? = nil) {
        self.mode = mode
        self.dismissOnSave = dismissOnSave
        self.onSaved = onSaved
        switch mode {
        case .create:
            self.originalSource = nil
            var newSource = BookSource()
            newSource.enabled = true
            _source = State(initialValue: newSource)
        case .edit(let existing):
            self.originalSource = existing
            _source = State(initialValue: existing)
            _originalUrl = State(initialValue: existing.bookSourceUrl)
            _sourceVariable = State(initialValue: BookSource.sourceVariable(forUrl: existing.bookSourceUrl) ?? "")
            // 自动展开有数据的 Section
            var sections: Set<EditSection> = [.basic]
            if existing.loginUrl != nil { sections.insert(.login) }
            if existing.ruleSearch != nil || existing.searchUrl != nil { sections.insert(.search) }
            if existing.ruleExplore != nil || existing.exploreUrl != nil { sections.insert(.explore) }
            if existing.ruleBookInfo != nil { sections.insert(.bookInfo) }
            if existing.ruleToc != nil { sections.insert(.toc) }
            if existing.ruleContent != nil { sections.insert(.content) }
            if existing.ruleReview != nil { sections.insert(.review) }
            _expandedSections = State(initialValue: sections)
        }
    }
    
    private var isCreate: Bool {
        if case .create = mode { return true }
        return false
    }
    
    private var canSave: Bool {
        !source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !source.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    
    /// 检测是否有未保存的修改
    private var hasChanges: Bool {
        if isCreate {
            return !source.bookSourceUrl.isEmpty || !source.bookSourceName.isEmpty
        }
        guard let original = originalSource else { return true }
        guard let origData = try? JSONEncoder().encode(original),
              let curData = try? JSONEncoder().encode(source) else { return true }
        return origData != curData
    }
    
    /// 计算各 Section 已填写字段数
    private func filledCount(for section: EditSection) -> Int {
        switch section {
        case .basic:
            return 0 // 基本信息始终展开
        case .login:
            return [source.loginUrl, source.loginUi, source.loginCheckJs]
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .variable:
            return sourceVariable.isEmpty ? 0 : 1
        case .search:
            let r = source.ruleSearch
            return ([source.searchUrl, r?.bookList, r?.name, r?.author, r?.bookUrl, r?.coverUrl,
                     r?.intro, r?.kind, r?.lastChapter, r?.wordCount, r?.updateTime] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .explore:
            let r = source.ruleExplore
            return ([source.exploreUrl, r?.bookList, r?.name, r?.author, r?.bookUrl, r?.coverUrl,
                     r?.intro, r?.kind, r?.lastChapter, r?.wordCount] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .bookInfo:
            let r = source.ruleBookInfo
            return ([r?.`init`, r?.name, r?.author, r?.coverUrl, r?.intro, r?.kind,
                     r?.lastChapter, r?.tocUrl, r?.wordCount, r?.updateTime, r?.canReName, r?.downloadUrls] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .toc:
            let r = source.ruleToc
            return ([r?.preUpdateJs, r?.chapterList, r?.chapterName, r?.chapterUrl, r?.formatJs,
                     r?.isVolume, r?.isVip, r?.isPay, r?.updateTime, r?.nextTocUrl] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .content:
            let r = source.ruleContent
            return ([r?.content, r?.title, r?.subContent, r?.nextContentUrl, r?.replaceRegex, r?.webJs,
                     r?.sourceRegex, r?.imageStyle, r?.imageDecode, r?.payAction, r?.callBackJs] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .review:
            let r = source.ruleReview
            return ([r?.reviewUrl, r?.avatarRule, r?.contentRule, r?.postTimeRule,
                     r?.reviewQuoteUrl, r?.voteUpUrl, r?.voteDownUrl, r?.postReviewUrl, r?.postQuoteUrl, r?.deleteUrl] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        }
    }
    
    var body: some View {
        LFNavigationStack {
            Form {
                basicSection
                loginSection
                sourceVariableSection
                searchRuleSection
                exploreRuleSection
                bookInfoRuleSection
                tocRuleSection
                contentRuleSection
                reviewRuleSection
            }
            .animation(nil, value: source.bookSourceUrl)
            .glassSettingsListStyle()
            .navigationTitle(isCreate ? "新建配置" : "编辑配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasChanges {
                            showDiscardAlert = true
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !isCreate {
                        Menu {
                            Button {
                                showingDebug = true
                            } label: {
                                Label("调试配置", systemImage: "testtube.2")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }

                    Button("保存") { saveSource() }
                        .disabled(!canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .alert("放弃修改？", isPresented: $showDiscardAlert) {
                Button("继续编辑", role: .cancel) { }
                Button("放弃", role: .destructive) { dismiss() }
            } message: {
                Text("当前修改尚未保存，确定要放弃吗？")
            }
            .sheet(isPresented: $showingLogin) {
                if !source.bookSourceUrl.isEmpty {
                    SourceLoginView(source: source)
                }
            }
            .sheet(isPresented: $showingDebug) {
                SourceDebugView(source: source)
            }
        }
    }
    
    // MARK: - 保存
    private func saveSource() {
        source.bookSourceUrl = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        source.bookSourceName = source.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        source.lastUpdateTime = String(Int64(Date().timeIntervalSince1970 * 1000))
        
        // 清理空规则对象（所有字段为 nil 时设为 nil）
        source.ruleSearch = cleanRule(source.ruleSearch)
        source.ruleBookInfo = cleanRule(source.ruleBookInfo)
        source.ruleToc = cleanRule(source.ruleToc)
        source.ruleContent = cleanRule(source.ruleContent)
        source.ruleExplore = cleanRule(source.ruleExplore)
        source.ruleReview = cleanRule(source.ruleReview)
        
        // 保存源变量（新建与编辑均落盘至 LegadoStateStore）
        if !isCreate && source.bookSourceUrl != originalUrl {
            BookSource.setSourceVariable(nil, forUrl: originalUrl)
        }
        if !source.bookSourceUrl.isEmpty {
            BookSource.setSourceVariable(sourceVariable, forUrl: source.bookSourceUrl)
        }
        
        if isCreate {
            if sourceService.addSource(source) {
                presenter.success("配置创建成功")
                onSaved?()
                dismiss()
            } else {
                presenter.error(sourceService.errorMessage ?? "创建失败：配置文件 URL 已存在")
            }
        } else {
            if sourceService.updateSource(oldUrl: originalUrl, source: source) {
                presenter.success("配置已保存")
                onSaved?()
                if dismissOnSave { dismiss() }
            } else {
                presenter.error(sourceService.errorMessage ?? "保存失败：未找到对应配置")
            }
        }
    }
    
    // MARK: - 基本信息
    private var basicSection: some View {
        SectionToggle(title: "基本信息", section: .basic, filledCount: 0, expandedSections: $expandedSections) {
            Group {
                RuleTextField("配置文件 URL", key: "bookSourceUrl", text: $source.bookSourceUrl, hint: "http://example.com")
                    .keyboardType(.URL)
                RuleTextField("配置名称", key: "bookSourceName", text: $source.bookSourceName, hint: "我的配置")
                RuleTextField("配置分组", key: "bookSourceGroup", text: optionalBinding(\BookSource.bookSourceGroup), hint: "分组名称")
                RuleTextField("配置注释", key: "bookSourceComment", text: optionalBinding(\BookSource.bookSourceComment), hint: "配置说明")
                
                Toggle("启用配置", isOn: boolBinding(\BookSource.enabled))

                Picker("配置类型", selection: Binding(
                    get: { source.bookSourceType ?? 0 },
                    set: { source.bookSourceType = $0 }
                )) {
                    Text("文字").tag(0)
                    Text("音频").tag(1)
                    Text("漫画").tag(2)
                }

                Toggle("启用发现", isOn: boolBinding(\BookSource.enabledExplore))
                Toggle("启用Cookie", isOn: boolBinding(\BookSource.enabledCookieJar))
                Toggle("事件监听", isOn: boolBinding(\BookSource.eventListener))
                Toggle("自定义按钮", isOn: boolBinding(\BookSource.customButton))
                
                RuleTextField("请求头", key: "header", text: optionalBinding(\BookSource.header), hint: "JSON格式的自定义请求头")
                RuleTextField("书籍URL正则", key: "bookUrlPattern", text: optionalBinding(\BookSource.bookUrlPattern), hint: "匹配详情页URL的正则")
                RuleTextField("并发率", key: "concurrentRate", text: optionalBinding(\BookSource.concurrentRate), hint: "如 1/1000")
                RuleTextField("变量说明", key: "variableComment", text: optionalBinding(\BookSource.variableComment), hint: "自定义变量说明")
                CodeTextField("封面解码JS", key: "coverDecodeJs", text: optionalBinding(\BookSource.coverDecodeJs))
                CodeTextField("JS库", key: "jsLib", text: optionalBinding(\BookSource.jsLib))
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 登录配置
    private var loginSection: some View {
        SectionToggle(title: "登录配置", section: .login, filledCount: filledCount(for: .login), expandedSections: $expandedSections) {
            Group {
                RuleTextField("登录URL", key: "loginUrl", text: optionalBinding(\BookSource.loginUrl), hint: "登录页面URL")
                CodeTextField("登录界面", key: "loginUi", text: optionalBinding(\BookSource.loginUi))
                CodeTextField("登录检测JS", key: "loginCheckJs", text: optionalBinding(\BookSource.loginCheckJs))
                
                if !isCreate, let loginUrl = source.loginUrl, !loginUrl.isEmpty {
                    Button {
                        showingLogin = true
                    } label: {
                        Label("测试登录", systemImage: "person.badge.key")
                    }
                }
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 源变量
    private var sourceVariableSection: some View {
        SectionToggle(title: "源变量", section: .variable, filledCount: filledCount(for: .variable), expandedSections: $expandedSections) {
            Group {
                if let comment = source.variableComment, !comment.isEmpty {
                    Text(comment)
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("源变量 (sourceVariable)")
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                    LFTextField("源变量可在JS中通过source.getVariable()获取", text: $sourceVariable, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(3)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                }
                
                if !isCreate {
                    Button(role: .destructive) {
                        sourceVariable = ""
                    } label: {
                        Label("清除源变量", systemImage: "trash")
                    }
                    .disabled(sourceVariable.isEmpty)
                }
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 搜索规则
    private var searchRuleSection: some View {
        SectionToggle(title: "搜索规则", section: .search, filledCount: filledCount(for: .search), expandedSections: $expandedSections) {
            Group {
                RuleTextField("搜索URL", key: "searchUrl", text: optionalBinding(\BookSource.searchUrl), hint: "搜索接口URL")
                RuleTextField("检验关键词", key: "checkKeyWord", text: optionalBinding(\BookSource.checkKeyWord), hint: "用于测试搜索的关键词")
                
                let sr = searchRuleProxy
                RuleTextField("书籍列表", key: "bookList", text: sr.bookList, hint: "书籍列表规则")
                RuleTextField("书名", key: "name", text: sr.name, hint: "书名提取规则")
                RuleTextField("作者", key: "author", text: sr.author, hint: "作者提取规则")
                RuleTextField("书籍URL", key: "bookUrl", text: sr.bookUrl, hint: "详情页URL规则")
                RuleTextField("封面URL", key: "coverUrl", text: sr.coverUrl, hint: "封面URL规则")
                RuleTextField("简介", key: "intro", text: sr.intro, hint: "简介提取规则")
                RuleTextField("分类", key: "kind", text: sr.kind, hint: "分类提取规则")
                RuleTextField("最新章节", key: "lastChapter", text: sr.lastChapter, hint: "最新章节规则")
                RuleTextField("字数", key: "wordCount", text: sr.wordCount, hint: "字数提取规则")
                RuleTextField("更新时间", key: "updateTime", text: sr.updateTime, hint: "更新时间规则")
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 发现规则
    private var exploreRuleSection: some View {
        SectionToggle(title: "发现规则", section: .explore, filledCount: filledCount(for: .explore), expandedSections: $expandedSections) {
            Group {
                CodeTextField("发现URL", key: "exploreUrl", text: optionalBinding(\BookSource.exploreUrl))
                RuleTextField("发现筛选", key: "exploreScreen", text: optionalBinding(\BookSource.exploreScreen), hint: "筛选规则")
                
                let er = exploreRuleProxy
                RuleTextField("书籍列表", key: "bookList", text: er.bookList, hint: "书籍列表规则")
                RuleTextField("书名", key: "name", text: er.name, hint: "书名提取规则")
                RuleTextField("作者", key: "author", text: er.author, hint: "作者提取规则")
                RuleTextField("书籍URL", key: "bookUrl", text: er.bookUrl, hint: "详情页URL规则")
                RuleTextField("封面URL", key: "coverUrl", text: er.coverUrl, hint: "封面URL规则")
                RuleTextField("简介", key: "intro", text: er.intro, hint: "简介提取规则")
                RuleTextField("分类", key: "kind", text: er.kind, hint: "分类提取规则")
                RuleTextField("最新章节", key: "lastChapter", text: er.lastChapter, hint: "最新章节规则")
                RuleTextField("字数", key: "wordCount", text: er.wordCount, hint: "字数提取规则")
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 详情规则
    private var bookInfoRuleSection: some View {
        SectionToggle(title: "详情规则", section: .bookInfo, filledCount: filledCount(for: .bookInfo), expandedSections: $expandedSections) {
            Group {
                let bi = bookInfoRuleProxy
                RuleTextField("预处理", key: "init", text: bi.initRule, hint: "初始化规则")
                RuleTextField("书名", key: "name", text: bi.name, hint: "书名提取规则")
                RuleTextField("作者", key: "author", text: bi.author, hint: "作者提取规则")
                RuleTextField("封面URL", key: "coverUrl", text: bi.coverUrl, hint: "封面URL规则")
                RuleTextField("简介", key: "intro", text: bi.intro, hint: "简介提取规则")
                RuleTextField("分类", key: "kind", text: bi.kind, hint: "分类提取规则")
                RuleTextField("最新章节", key: "lastChapter", text: bi.lastChapter, hint: "最新章节规则")
                RuleTextField("目录URL", key: "tocUrl", text: bi.tocUrl, hint: "目录页面URL规则")
                RuleTextField("字数", key: "wordCount", text: bi.wordCount, hint: "字数提取规则")
                RuleTextField("更新时间", key: "updateTime", text: bi.updateTime, hint: "更新时间规则")
                RuleTextField("允许重命名", key: "canReName", text: bi.canReName, hint: "是否允许重命名")
                RuleTextField("下载URL", key: "downloadUrls", text: bi.downloadUrls, hint: "文件下载链接")
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 目录规则
    private var tocRuleSection: some View {
        SectionToggle(title: "目录规则", section: .toc, filledCount: filledCount(for: .toc), expandedSections: $expandedSections) {
            Group {
                let tr = tocRuleProxy
                CodeTextField("预处理JS", key: "preUpdateJs", text: tr.preUpdateJs)
                RuleTextField("章节列表", key: "chapterList", text: tr.chapterList, hint: "章节列表规则")
                RuleTextField("章节名称", key: "chapterName", text: tr.chapterName, hint: "章节名称规则")
                RuleTextField("章节URL", key: "chapterUrl", text: tr.chapterUrl, hint: "章节URL规则")
                CodeTextField("格式化JS", key: "formatJs", text: tr.formatJs)
                RuleTextField("是否卷标题", key: "isVolume", text: tr.isVolume, hint: "卷标题判断规则")
                RuleTextField("VIP标记", key: "isVip", text: tr.isVip, hint: "VIP判断规则")
                RuleTextField("付费标记", key: "isPay", text: tr.isPay, hint: "付费判断规则")
                RuleTextField("更新时间", key: "updateTime", text: tr.updateTime, hint: "更新时间规则")
                RuleTextField("下一页URL", key: "nextTocUrl", text: tr.nextTocUrl, hint: "翻页URL规则")
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 正文规则
    private var contentRuleSection: some View {
        SectionToggle(title: "正文规则", section: .content, filledCount: filledCount(for: .content), expandedSections: $expandedSections) {
            Group {
                let cr = contentRuleProxy
                RuleTextField("正文内容", key: "content", text: cr.content, hint: "正文提取规则")
                RuleTextField("章节标题", key: "title", text: cr.title, hint: "从正文提取标题")
                RuleTextField("副文规则", key: "subContent", text: cr.subContent, hint: "拼接在正文后或获取歌词")
                RuleTextField("下一页URL", key: "nextContentUrl", text: cr.nextContentUrl, hint: "翻页URL规则")
                CodeTextField("替换正则", key: "replaceRegex", text: cr.replaceRegex)
                CodeTextField("WebJS", key: "webJs", text: cr.webJs)
                RuleTextField("源正则", key: "sourceRegex", text: cr.sourceRegex, hint: "源URL正则")
                RuleTextField("图片样式", key: "imageStyle", text: cr.imageStyle, hint: "DEFAULT / FULL")
                CodeTextField("图片解码JS", key: "imageDecode", text: cr.imageDecode)
                CodeTextField("付费操作", key: "payAction", text: cr.payAction)
                CodeTextField("回调JS", key: "callBackJs", text: cr.callBackJs)
            }
        }
        .glassListMultiRowSection()
    }
    
    // MARK: - 书评规则
    private var reviewRuleSection: some View {
        SectionToggle(title: "书评规则", section: .review, filledCount: filledCount(for: .review), expandedSections: $expandedSections) {
            Group {
                let rr = reviewRuleProxy
                RuleTextField("书评URL", key: "reviewUrl", text: rr.reviewUrl, hint: "书评列表URL")
                RuleTextField("头像", key: "avatarRule", text: rr.avatarRule, hint: "头像提取规则")
                RuleTextField("内容", key: "contentRule", text: rr.contentRule, hint: "评论内容规则")
                RuleTextField("发布时间", key: "postTimeRule", text: rr.postTimeRule, hint: "发布时间规则")
                RuleTextField("引用URL", key: "reviewQuoteUrl", text: rr.reviewQuoteUrl, hint: "引用评论URL")
                RuleTextField("点赞URL", key: "voteUpUrl", text: rr.voteUpUrl, hint: "点赞URL")
                RuleTextField("点踩URL", key: "voteDownUrl", text: rr.voteDownUrl, hint: "点踩URL")
                RuleTextField("发评论URL", key: "postReviewUrl", text: rr.postReviewUrl, hint: "发布评论URL")
                RuleTextField("引用评论URL", key: "postQuoteUrl", text: rr.postQuoteUrl, hint: "发布引用评论URL")
                RuleTextField("删除URL", key: "deleteUrl", text: rr.deleteUrl, hint: "删除评论URL")
            }
        }
        .glassListMultiRowSection()
    }
}

// MARK: - Section 枚举
enum EditSection: Hashable {
    case basic, login, variable, search, explore, bookInfo, toc, content, review
}

// MARK: - 可折叠 Section 组件
struct SectionToggle<SectionType: Hashable, Content: View>: View {
    let title: String
    let section: SectionType
    let filledCount: Int
    @Binding var expandedSections: Set<SectionType>
    @ViewBuilder let content: () -> Content
    
    var body: some View {
        SwiftUI.Section {
            if expandedSections.contains(section) {
                content()
            }
        } header: {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expandedSections.contains(section) {
                        expandedSections.remove(section)
                    } else {
                        expandedSections.insert(section)
                    }
                }
            } label: {
                HStack {
                    Text(title)
                    if filledCount > 0 && !expandedSections.contains(section) {
                        Text("\(filledCount)")
                            .font(.themed(.caption2))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    Spacer()
                    Image(systemName: expandedSections.contains(section) ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 规则文本字段（带参数名 + 展开编辑）
struct RuleTextField: View {
    let label: String
    let key: String
    @Binding var text: String
    let hint: String
    @State private var showExpanded = false
    
    init(_ label: String, key: String, text: Binding<String>, hint: String = "") {
        self.label = label
        self.key = key
        self._text = text
        self.hint = hint
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                Text(key)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(Color(.tertiaryLabel))
                Spacer()
                Button {
                    showExpanded = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2)
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
            }
            Text(text.isEmpty ? AttributedString(hint) : RuleSyntaxHighlighter.highlightedPreview(text))
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(text.isEmpty ? Color(.placeholderText) : .primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { showExpanded = true }
        }
        .fullScreenCover(isPresented: $showExpanded) {
            ExpandedCodeEditorView(title: label, key: key, text: $text)
        }
    }
}

enum CodeEditorHelpDestination: Identifiable {
    case source(SourceHelpDocument)
    case ttsGuide

    var id: String {
        switch self {
        case .source(let document):
            return "source-\(document.id)"
        case .ttsGuide:
            return "tts-guide"
        }
    }
}

// MARK: - 代码文本字段（多行，带参数名 + 高亮预览 + 全屏展开）
struct CodeTextField: View {
    let label: String
    let key: String
    let helpDestination: CodeEditorHelpDestination?
    @Binding var text: String
    @State private var showExpanded = false
    
    init(_ label: String, key: String, text: Binding<String>, helpDestination: CodeEditorHelpDestination? = .source(.ruleHelp)) {
        self.label = label
        self.key = key
        self.helpDestination = helpDestination
        self._text = text
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                Text(key)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(Color(.tertiaryLabel))
                Spacer()
                Button {
                    showExpanded = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
            }
            Text(text.isEmpty ? AttributedString(label) : RuleSyntaxHighlighter.highlightedPreview(text))
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(text.isEmpty ? Color(.placeholderText) : .primary)
                .lineLimit(5)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { showExpanded = true }
        }
        .fullScreenCover(isPresented: $showExpanded) {
            ExpandedCodeEditorView(title: label, key: key, text: $text)
        }
    }
}

// MARK: - 语法高亮引擎

enum RuleSyntaxHighlighter {
    
    struct Theme {
        let keyword: UIColor      // JS 关键字
        let string: UIColor       // 字符串
        let number: UIColor       // 数字
        let comment: UIColor      // 注释
        let rulePrefix: UIColor   // @css: @json: @xpath: @js:
        let separator: UIColor    // ## && ||
        let builtinObj: UIColor   // java. book. source. cookie. cache.
        let builtinFunc: UIColor  // .ajax() .get() .put() JSON.parse() 等
        let variable: UIColor     // {{key}} {{page}} 变量模板
        let attribute: UIColor    // @text @href @src @html @content
        let tagBlock: UIColor     // <js></js> 标签
        let url: UIColor          // http:// https://
        let cssSelector: UIColor  // .class #id tag[attr]
        let plain: UIColor
        
        static var current: Theme {
            UITraitCollection.current.userInterfaceStyle == .dark ? .dark : .light
        }
        
        static let light = Theme(
            keyword:      UIColor(red: 0.67, green: 0.05, blue: 0.57, alpha: 1),  // 紫红
            string:       UIColor(red: 0.77, green: 0.10, blue: 0.09, alpha: 1),  // 红
            number:       UIColor(red: 0.11, green: 0.43, blue: 0.69, alpha: 1),  // 蓝
            comment:      UIColor(red: 0.42, green: 0.47, blue: 0.51, alpha: 1),  // 灰
            rulePrefix:   UIColor(red: 0.15, green: 0.55, blue: 0.22, alpha: 1),  // 深绿
            separator:    UIColor(red: 0.82, green: 0.52, blue: 0.10, alpha: 1),  // 橙
            builtinObj:   UIColor(red: 0.20, green: 0.40, blue: 0.65, alpha: 1),  // 钢蓝
            builtinFunc:  UIColor(red: 0.16, green: 0.50, blue: 0.73, alpha: 1),  // 亮蓝
            variable:     UIColor(red: 0.72, green: 0.38, blue: 0.08, alpha: 1),  // 棕橙
            attribute:    UIColor(red: 0.55, green: 0.27, blue: 0.68, alpha: 1),  // 紫
            tagBlock:     UIColor(red: 0.42, green: 0.47, blue: 0.51, alpha: 1),  // 灰
            url:          UIColor(red: 0.10, green: 0.47, blue: 0.82, alpha: 1),  // 链接蓝
            cssSelector:  UIColor(red: 0.61, green: 0.35, blue: 0.02, alpha: 1),  // 深棕
            plain: .label
        )
        
        static let dark = Theme(
            keyword:      UIColor(red: 0.83, green: 0.44, blue: 0.78, alpha: 1),  // 粉紫
            string:       UIColor(red: 0.92, green: 0.33, blue: 0.33, alpha: 1),  // 亮红
            number:       UIColor(red: 0.82, green: 0.76, blue: 0.50, alpha: 1),  // 金黄
            comment:      UIColor(red: 0.45, green: 0.54, blue: 0.40, alpha: 1),  // 墨绿
            rulePrefix:   UIColor(red: 0.35, green: 0.78, blue: 0.49, alpha: 1),  // 翠绿
            separator:    UIColor(red: 0.86, green: 0.58, blue: 0.26, alpha: 1),  // 橙
            builtinObj:   UIColor(red: 0.40, green: 0.72, blue: 0.88, alpha: 1),  // 天蓝
            builtinFunc:  UIColor(red: 0.56, green: 0.78, blue: 0.94, alpha: 1),  // 浅蓝
            variable:     UIColor(red: 0.95, green: 0.68, blue: 0.35, alpha: 1),  // 亮橙
            attribute:    UIColor(red: 0.78, green: 0.58, blue: 0.92, alpha: 1),  // 淡紫
            tagBlock:     UIColor(red: 0.55, green: 0.63, blue: 0.55, alpha: 1),  // 灰绿
            url:          UIColor(red: 0.45, green: 0.68, blue: 0.95, alpha: 1),  // 亮蓝
            cssSelector:  UIColor(red: 0.90, green: 0.72, blue: 0.42, alpha: 1),  // 暖棕
            plain: .label
        )
    }
    
    // MARK: - 编译规则（按优先级排列，先匹配的不会被后续规则覆盖）
    
    private static let compiledRules: [(regex: NSRegularExpression, colorKey: KeyPath<Theme, UIColor>)] = {
        let defs: [(String, NSRegularExpression.Options, KeyPath<Theme, UIColor>)] = [
            // 1. 多行注释 /* ... */
            ("/\\*[\\s\\S]*?\\*/", [], \Theme.comment),
            // 2. 单行注释 //
            ("//[^\n]*", [], \Theme.comment),
            // 3. JS 标签块 <js>...</js>
            ("</?js>", [.caseInsensitive], \Theme.tagBlock),
            // 4. 规则前缀 @css: @json: @xpath: @js: @http: @regex: @get: @put:
            ("@(css|json|xpath|js|http|regex|get|put):", [.caseInsensitive], \Theme.rulePrefix),
            // 5. 变量模板 {{key}} {{page}} {{page-1}} {{$1}} {{$.jsonpath}}
            ("\\{\\{[^}]+\\}\\}", [], \Theme.variable),
            // 6. URL（http/https 开头的完整链接）
            ("https?://[^\\s,\"'\\}\\]]+", [], \Theme.url),
            // 7. 规则分隔符 ## && ||
            ("##|&&|\\|\\|", [], \Theme.separator),
            // 8. 双引号字符串
            ("\"(?:[^\"\\\\]|\\\\.)*\"", [], \Theme.string),
            // 9. 单引号字符串
            ("'(?:[^'\\\\]|\\\\.)*'", [], \Theme.string),
            // 10. 模板字符串
            ("`(?:[^`\\\\]|\\\\.)*`", [], \Theme.string),
            // 11. 内置对象 java. book. source. cookie. cache. result baseUrl key page
            ("\\b(java|book|source|cookie|cache|org\\.jsoup\\.Jsoup)\\.", [], \Theme.builtinObj),
            ("\\b(result|baseUrl|key|page|searchKey|searchPage)\\b", [], \Theme.builtinObj),
            // 12. 内置方法 .ajax() .get() .put() .getString() JSON.parse() 等
            ("\\.(ajax|post|get|put|getString|putVariable|getVariable|setVariable|getLoginInfoMap|putLoginInfo|base64Encode|base64Decode|base64DecodeToByteArray|hexDecodeToString|hexDecodeToByteArray|md5Encode|md5Encode16|digestBase64Str|createSymmetricCrypto|decryptStr|encryptStr|AES|DES|timeFormat|androidId|toast|log|longToast|cacheFile|getTxtInUrl|startBrowser|parse|select|first|text|attr|html|remove|replace|split|trim|join|match|test|indexOf|substring|slice|push|pop|forEach|map|filter|find|reduce|sort|keys|values|entries|assign|stringify|encode|decode|encodeURI|decodeURI|encodeURIComponent|decodeURIComponent|createElement|getElementById|querySelector|querySelectorAll|getAttribute|setAttribute|appendChild|removeChild|innerHTML|outerHTML|textContent)\\s*\\(", [], \Theme.builtinFunc),
            ("\\b(JSON|Math|String|Number|Array|Object|RegExp|Date|parseInt|parseFloat|eval|console|document|window|this)\\b", [], \Theme.builtinFunc),
            // 13. @属性提取 @text @href @src @html @content @img @attr @textNodes
            ("@(text|href|src|html|content|img|attr|textNodes|tag|class|id|children|child|all)\\b", [], \Theme.attribute),
            // 14. CSS 选择器模式: .className #idName tag[attr=val] :nth-child
            ("[.#][a-zA-Z_][a-zA-Z0-9_-]*", [], \Theme.cssSelector),
            ("\\[[a-zA-Z_][a-zA-Z0-9_-]*([$^*~|]?=[^\\]]*)?\\]", [], \Theme.cssSelector),
            // 15. 数字
            ("\\b\\d+(\\.\\d+)?\\b", [], \Theme.number),
            // 16. JS 关键字
            ("\\b(var|let|const|function|return|if|else|for|while|do|switch|case|break|continue|try|catch|finally|throw|new|typeof|instanceof|in|of|this|null|undefined|true|false|class|import|export|default|async|await|yield|delete|void|with|debugger)\\b", [], \Theme.keyword),
        ]
        return defs.compactMap { def in
            guard let regex = try? NSRegularExpression(pattern: def.0, options: def.1) else { return nil }
            return (regex, def.2)
        }
    }()
    
    static func highlight(_ text: String, font: UIFont, theme: Theme? = nil) -> NSAttributedString {
        let theme = theme ?? .current
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .foregroundColor: theme.plain,
            .font: font,
        ])
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        var colored = IndexSet()
        
        for rule in compiledRules {
            for match in rule.regex.matches(in: text, range: fullRange) {
                let r = match.range
                if colored.contains(integersIn: r.location..<(r.location + r.length)) { continue }
                attributed.addAttribute(.foregroundColor, value: theme[keyPath: rule.colorKey], range: r)
                colored.insert(integersIn: r.location..<(r.location + r.length))
            }
        }
        return attributed
    }
    
    static func highlightedPreview(_ text: String) -> AttributedString {
        let font = UIFont.monospacedSystemFont(ofSize: UIFont.systemFontSize, weight: .regular)
        return AttributedString(highlight(text, font: font))
    }
}

// MARK: - UIKit 高亮 TextView

struct HighlightedTextEditor: UIViewRepresentable {
    @Binding var text: String
    let font: UIFont
    var searchText: String = ""
    var currentMatchIndex: Int = 0
    @Binding var matchCount: Int
    var onReplace: ((String) -> Void)?
    
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    
    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = font
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartInsertDeleteType = .no
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.isScrollEnabled = true
        tv.alwaysBounceVertical = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        tv.keyboardDismissMode = .interactive
        tv.attributedText = RuleSyntaxHighlighter.highlight(text, font: font)
        context.coordinator.lastSyncedText = text
        context.coordinator.attach(to: tv)
        return tv
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.removeLifecycleObservers()
        uiView.delegate = nil
    }
    
    func updateUIView(_ tv: UITextView, context: Context) {
        let coord = context.coordinator
        coord.attach(to: tv)
        let searchChanged = coord.lastSearchText != searchText || coord.lastMatchIndex != currentMatchIndex
        // 判断是否为外部程序化修改（格式化/替换）：text 与 coordinator 上次同步的不同
        // 用户输入走 textViewDidChange → lastSyncedText == text，不会触发这里
        // 格式化/替换走 SwiftUI @State → lastSyncedText != text，强制更新 UITextView
        let externalChange = text != coord.lastSyncedText
        
        if externalChange {
            coord.lastSyncedText = text
            let sel = tv.selectedRange
            let offset = tv.contentOffset
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tv.attributedText = Self.applySearchHighlight(
                base: RuleSyntaxHighlighter.highlight(text, font: font),
                search: searchText, currentIndex: currentMatchIndex, matchCount: &coord.cachedMatchCount
            )
            let maxLoc = (tv.text as NSString).length
            tv.selectedRange = NSRange(location: min(sel.location, maxLoc), length: 0)
            // 恢复滚动位置，防止外部文本变更导致跳动
            tv.layoutIfNeeded()
            let maxOffsetY = max(tv.contentSize.height - tv.bounds.height, 0)
            tv.setContentOffset(CGPoint(x: 0, y: min(offset.y, maxOffsetY)), animated: false)
            CATransaction.commit()
            DispatchQueue.main.async { self.matchCount = coord.cachedMatchCount }
        } else if searchChanged {
            // 文本未变，仅搜索状态改变：使用 textStorage 原地更新属性，避免滚动跳动
            Coordinator.reHighlight(tv, font: font, searchText: searchText, currentIndex: currentMatchIndex, matchCount: &coord.cachedMatchCount)
            DispatchQueue.main.async { self.matchCount = coord.cachedMatchCount }
        }
        
        coord.lastSearchText = searchText
        coord.lastMatchIndex = currentMatchIndex
        coord.restoreViewportIfNeeded(on: tv)
        
        // 滚动到当前匹配位置
        if searchChanged, !searchText.isEmpty, coord.cachedMatchCount > 0 {
            let ranges = Self.findRanges(in: tv.text ?? "", search: searchText)
            let idx = min(currentMatchIndex, ranges.count - 1)
            if idx >= 0, idx < ranges.count {
                let nsRange = ranges[idx]
                // 滚动到匹配位置
                DispatchQueue.main.async {
                    if let start = tv.position(from: tv.beginningOfDocument, offset: nsRange.location),
                       let end = tv.position(from: start, offset: nsRange.length),
                       let textRange = tv.textRange(from: start, to: end) {
                        let rect = tv.firstRect(for: textRange)
                        let visible = rect.insetBy(dx: 0, dy: -60)
                        tv.scrollRectToVisible(visible, animated: true)
                    }
                }
            }
        }
    }
    
    // MARK: - 搜索高亮
    
    static func findRanges(in text: String, search: String) -> [NSRange] {
        guard !search.isEmpty else { return [] }
        let nsText = text as NSString
        var ranges: [NSRange] = []
        var searchRange = NSRange(location: 0, length: nsText.length)
        while searchRange.location < nsText.length {
            let found = nsText.range(of: search, options: .caseInsensitive, range: searchRange)
            guard found.location != NSNotFound else { break }
            ranges.append(found)
            searchRange.location = found.location + found.length
            searchRange.length = nsText.length - searchRange.location
        }
        return ranges
    }
    
    static func applySearchHighlight(base: NSAttributedString, search: String, currentIndex: Int, matchCount: inout Int) -> NSAttributedString {
        let ranges = findRanges(in: base.string, search: search)
        matchCount = ranges.count
        guard !ranges.isEmpty else { return base }
        
        let result = NSMutableAttributedString(attributedString: base)
        let highlightColor = UIColor.systemYellow.withAlphaComponent(0.35)
        let currentColor = UIColor.systemOrange.withAlphaComponent(0.6)
        
        for (i, range) in ranges.enumerated() {
            let color = (i == currentIndex) ? currentColor : highlightColor
            result.addAttribute(.backgroundColor, value: color, range: range)
        }
        return result
    }
    
    class Coordinator: NSObject, UITextViewDelegate {
        let parent: HighlightedTextEditor
        var isEditing = false
        /// 记录 coordinator 最后同步到 parent.text 的文本，
        /// 用于区分"用户输入触发的同步"和"外部程序化修改（格式化/替换）"
        var lastSyncedText: String = ""
        var lastSearchText = ""
        var lastMatchIndex = 0
        var cachedMatchCount = 0
        private var debounce: DispatchWorkItem?
        private weak var textView: UITextView?
        private var lifecycleObservers: [NSObjectProtocol] = []
        private var cachedSelectedRange = NSRange(location: 0, length: 0)
        private var cachedContentOffset = CGPoint.zero
        private var hasCapturedViewport = false
        private var shouldRestoreViewport = false
        private var isRestoringViewport = false
        
        init(_ parent: HighlightedTextEditor) { self.parent = parent }

        func attach(to textView: UITextView) {
            if self.textView !== textView {
                self.textView = textView
                if !hasCapturedViewport {
                    storeViewport(from: textView)
                }
            }
            guard lifecycleObservers.isEmpty else { return }

            let center = NotificationCenter.default
            lifecycleObservers = [
                center.addObserver(
                    forName: UIApplication.willResignActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.storeViewport()
                    }
                },
                center.addObserver(
                    forName: UIApplication.didEnterBackgroundNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.storeViewport()
                    }
                },
                center.addObserver(
                    forName: UIApplication.willEnterForegroundNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.markViewportForRestore()
                        self?.restoreViewportIfNeeded()
                    }
                },
                center.addObserver(
                    forName: UIApplication.didBecomeActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.markViewportForRestore()
                        self?.restoreViewportIfNeeded()
                    }
                },
            ]
        }

        fileprivate func removeLifecycleObservers() {
            let center = NotificationCenter.default
            for observer in lifecycleObservers {
                center.removeObserver(observer)
            }
            lifecycleObservers.removeAll()
        }

        private func storeViewport(from textView: UITextView? = nil) {
            guard let textView = textView ?? self.textView else { return }
            cachedSelectedRange = textView.selectedRange
            cachedContentOffset = textView.contentOffset
            hasCapturedViewport = true
        }

        private func markViewportForRestore() {
            guard hasCapturedViewport else { return }
            shouldRestoreViewport = true
        }

        private func applyViewport(to textView: UITextView) {
            textView.layoutIfNeeded()

            let maxLoc = (textView.text as NSString?)?.length ?? 0
            let clampedLocation = min(cachedSelectedRange.location, maxLoc)
            let clampedLength = min(cachedSelectedRange.length, max(0, maxLoc - clampedLocation))
            let targetRange = NSRange(location: clampedLocation, length: clampedLength)
            if textView.selectedRange != targetRange {
                textView.selectedRange = targetRange
            }

            let maxOffsetY = max(textView.contentSize.height - textView.bounds.height, 0)
            let clampedOffsetY = min(max(cachedContentOffset.y, 0), maxOffsetY)
            if abs(textView.contentOffset.y - clampedOffsetY) > 0.5 {
                textView.setContentOffset(CGPoint(x: 0, y: clampedOffsetY), animated: false)
            }
        }

        func restoreViewportIfNeeded(on textView: UITextView? = nil) {
            guard shouldRestoreViewport, !isRestoringViewport else { return }
            guard hasCapturedViewport, let textView = textView ?? self.textView else { return }

            isRestoringViewport = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyViewport(to: textView)
            CATransaction.commit()

            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.applyViewport(to: textView)
                CATransaction.commit()
                self.shouldRestoreViewport = false
                self.isRestoringViewport = false
            }
        }
        
        /// 使用 textStorage 原地更新语法高亮和搜索高亮，不替换 attributedText，
        /// 从而避免 UITextView 重置滚动位置导致的视觉跳动
        static func reHighlight(_ tv: UITextView, font: UIFont, searchText: String, currentIndex: Int, matchCount: inout Int) {
            // 用户正在拖拽滚动时不做任何高亮更新，避免干扰
            guard !tv.isTracking && !tv.isDragging else { return }
            let text = tv.text ?? ""
            let highlighted = HighlightedTextEditor.applySearchHighlight(
                base: RuleSyntaxHighlighter.highlight(text, font: font),
                search: searchText, currentIndex: currentIndex, matchCount: &matchCount
            )
            let storageLen = tv.textStorage.length
            guard storageLen == highlighted.length else {
                // 安全回退：文本长度不匹配时用 attributedText，保存/恢复滚动位置
                let offset = tv.contentOffset
                let sel = tv.selectedRange
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                tv.attributedText = highlighted
                let maxLoc = (tv.text as NSString).length
                tv.selectedRange = NSRange(location: min(sel.location, maxLoc), length: 0)
                tv.layoutIfNeeded()
                let maxOffsetY = max(tv.contentSize.height - tv.bounds.height, 0)
                tv.setContentOffset(CGPoint(x: 0, y: min(offset.y, maxOffsetY)), animated: false)
                CATransaction.commit()
                return
            }
            let offset = tv.contentOffset
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let fullRange = NSRange(location: 0, length: storageLen)
            tv.textStorage.beginEditing()
            highlighted.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
                tv.textStorage.setAttributes(attrs, range: range)
            }
            tv.textStorage.endEditing()
            // endEditing 触发 layout pass 后可能微调 contentOffset，强制恢复
            if tv.contentOffset != offset {
                tv.setContentOffset(offset, animated: false)
            }
            CATransaction.commit()
        }
        
        func textViewDidBeginEditing(_ textView: UITextView) { isEditing = true }
        
        func textViewDidEndEditing(_ textView: UITextView) {
            isEditing = false
            lastSyncedText = textView.text
            parent.text = textView.text
            var mc = cachedMatchCount
            // 使用 textStorage 原地更新，避免滚动跳动
            Coordinator.reHighlight(textView, font: parent.font, searchText: parent.searchText, currentIndex: parent.currentMatchIndex, matchCount: &mc)
            cachedMatchCount = mc
            storeViewport(from: textView)
            DispatchQueue.main.async { self.parent.matchCount = mc }
        }
        
        func textViewDidChange(_ textView: UITextView) {
            lastSyncedText = textView.text
            parent.text = textView.text
            debounce?.cancel()
            let task = DispatchWorkItem { [weak self, weak textView] in
                guard let self, let textView, textView.text != nil else { return }
                // 中文等输入法组合期间不刷新高亮，避免打断输入
                guard textView.markedTextRange == nil else { return }
                var mc = self.cachedMatchCount
                // 使用 textStorage 原地更新属性，避免滚动跳动
                Coordinator.reHighlight(textView, font: self.parent.font, searchText: self.parent.searchText, currentIndex: self.parent.currentMatchIndex, matchCount: &mc)
                self.cachedMatchCount = mc
                DispatchQueue.main.async { self.parent.matchCount = mc }
            }
            debounce = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isRestoringViewport else { return }
            storeViewport(from: textView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isRestoringViewport, let textView = scrollView as? UITextView else { return }
            storeViewport(from: textView)
        }
    }
}

// MARK: - 全屏代码编辑器

struct ExpandedCodeEditorView: View {
    let title: String
    let key: String
    let helpDestination: CodeEditorHelpDestination?
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss
    @State private var editingText = ""
    @State private var hasLoadedInitialText = false
    @State private var showFormatMenu = false

    init(title: String, key: String, text: Binding<String>, helpDestination: CodeEditorHelpDestination? = .source(.ruleHelp)) {
        self.title = title
        self.key = key
        self._text = text
        self.helpDestination = helpDestination
    }
    
    // 搜索状态
    @State private var showSearch = false
    @State private var showReplace = false
    @State private var searchText = ""
    @State private var replaceText = ""
    @State private var currentMatchIndex = 0
    @State private var matchCount = 0
    
    private let codeFont = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text(key)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.accentColor)
                    Spacer()
                    Text("\(editingText.count) 字符")
                        .font(.themed(.caption2))
                        .appThemeText(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.systemGroupedBackground))
                
                if showSearch {
                    SearchReplaceBar(
                        searchText: $searchText,
                        replaceText: $replaceText,
                        showReplace: $showReplace,
                        currentMatchIndex: $currentMatchIndex,
                        matchCount: matchCount,
                        onDismiss: { withAnimation(.easeInOut(duration: 0.2)) { showSearch = false; showReplace = false } },
                        onReplaceCurrent: replaceCurrent,
                        onReplaceAll: replaceAll
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                
                HighlightedTextEditor(
                    text: $editingText,
                    font: codeFont,
                    searchText: searchText,
                    currentMatchIndex: currentMatchIndex,
                    matchCount: $matchCount
                )
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showSearch.toggle() }
                        if !showSearch { showReplace = false }
                    } label: {
                        Image(systemName: showSearch ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    }
                    
                    Menu {
                        Button {
                            editingText = CodeFormatter.formatJS(editingText)
                        } label: {
                            Label("格式化 JS", systemImage: "curlybraces")
                        }
                        Button {
                            editingText = CodeFormatter.formatJSON(editingText)
                        } label: {
                            Label("格式化 JSON", systemImage: "doc.text")
                        }
                        Button {
                            editingText = CodeFormatter.compressCode(editingText)
                        } label: {
                            Label("压缩代码", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                        Divider()
                        Button {
                            editingText = CodeFormatter.unescapeUnicode(editingText)
                        } label: {
                            Label("Unicode 解码", systemImage: "textformat")
                        }
                        Button {
                            editingText = CodeFormatter.unescapeURL(editingText)
                        } label: {
                            Label("URL 解码", systemImage: "link")
                        }
                    } label: {
                        Image(systemName: "text.alignleft")
                    }
                    
                    Button("保存") {
                        // 先收起键盘，确保 textViewDidEndEditing 同步最新内容到 editingText
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        text = editingText
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(["{}", "()", "[]", "\"\"", "##", "&&", "@css:", "@json:", "@xpath:", "@js:"], id: \.self) { s in
                                Button(s) { editingText += s }
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color(.tertiarySystemFill))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    Spacer()
                    Button("收起") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
        }
        .onAppear {
            guard !hasLoadedInitialText else { return }
            editingText = text
            hasLoadedInitialText = true
        }
        .lfOnChange(of: searchText) { currentMatchIndex = 0 }
    }
    
    // MARK: - 替换
    
    private func replaceCurrent() {
        guard matchCount > 0, !searchText.isEmpty else { return }
        let ranges = HighlightedTextEditor.findRanges(in: editingText, search: searchText)
        let idx = min(currentMatchIndex, ranges.count - 1)
        guard idx >= 0, idx < ranges.count,
              let swiftRange = Range(ranges[idx], in: editingText) else { return }
        editingText.replaceSubrange(swiftRange, with: replaceText)
        // 调整索引
        let newCount = HighlightedTextEditor.findRanges(in: editingText, search: searchText).count
        if newCount == 0 {
            currentMatchIndex = 0
        } else if currentMatchIndex >= newCount {
            currentMatchIndex = 0
        }
    }
    
    private func replaceAll() {
        guard matchCount > 0, !searchText.isEmpty else { return }
        // 从后往前替换避免索引偏移
        let ranges = HighlightedTextEditor.findRanges(in: editingText, search: searchText)
        var result = editingText
        for range in ranges.reversed() {
            if let swiftRange = Range(range, in: result) {
                result.replaceSubrange(swiftRange, with: replaceText)
            }
        }
        editingText = result
        currentMatchIndex = 0
    }
}

// MARK: - 搜索替换栏

struct SearchReplaceBar: View {
    @Binding var searchText: String
    @Binding var replaceText: String
    @Binding var showReplace: Bool
    @Binding var currentMatchIndex: Int
    let matchCount: Int
    let onDismiss: () -> Void
    let onReplaceCurrent: () -> Void
    let onReplaceAll: () -> Void
    @FocusState private var searchFocused: Bool
    
    var body: some View {
        VStack(spacing: 6) {
            // 搜索行
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showReplace.toggle() }
                } label: {
                    Image(systemName: showReplace ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .appThemeText(.secondary)
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .appThemeText(.secondary)
                    TextField("搜索", text: $searchText)
                        .font(.system(.callout, design: .monospaced))
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.never)
                        .focused($searchFocused)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .appThemeText(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                
                if !searchText.isEmpty {
                    Text(matchCount > 0 ? "\(currentMatchIndex + 1)/\(matchCount)" : "0")
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
                
                // 上/下导航
                Button { navigatePrev() } label: {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.medium))
                }
                .disabled(matchCount == 0)
                .buttonStyle(.plain)
                
                Button { navigateNext() } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.medium))
                }
                .disabled(matchCount == 0)
                .buttonStyle(.plain)
                
                Button { onDismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.medium))
                        .appThemeText(.secondary)
                }
                .buttonStyle(.plain)
            }
            
            // 替换行
            if showReplace {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 20) // 对齐占位
                    
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.caption)
                            .appThemeText(.secondary)
                        TextField("替换", text: $replaceText)
                            .font(.system(.callout, design: .monospaced))
                            .disableAutocorrection(true)
                            .textInputAutocapitalization(.never)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    
                    Button { onReplaceCurrent() } label: {
                        Image(systemName: "arrow.turn.down.left")
                            .font(.caption.weight(.medium))
                    }
                    .disabled(matchCount == 0)
                    .buttonStyle(.plain)
                    
                    Button { onReplaceAll() } label: {
                        Image(systemName: "arrow.turn.down.left")
                            .font(.caption.weight(.medium))
                            .overlay(alignment: .topTrailing) {
                                Text("全")
                                    .font(.themed(size: 7, weight: .bold))
                                    .offset(x: 4, y: -4)
                            }
                    }
                    .disabled(matchCount == 0)
                    .buttonStyle(.plain)
                    
                    Color.clear.frame(width: 20) // 对齐xmark的占位
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
        .onAppear { searchFocused = true }
    }
    
    private func navigateNext() {
        guard matchCount > 0 else { return }
        currentMatchIndex = (currentMatchIndex + 1) % matchCount
    }
    
    private func navigatePrev() {
        guard matchCount > 0 else { return }
        currentMatchIndex = (currentMatchIndex - 1 + matchCount) % matchCount
    }
}

// MARK: - 代码格式化工具

enum CodeFormatter {
    
    /// 格式化 JavaScript 代码
    static func formatJS(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return code }
        
        // 先尝试 JSON 解析（有些字段本身就是 JSON）
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let result = String(data: pretty, encoding: .utf8) {
            return result
        }
        
        var result = ""
        var indent = 0
        var inString: Character? = nil
        var escaped = false
        var i = trimmed.startIndex
        
        func addNewline() {
            result += "\n"
            result += String(repeating: "    ", count: max(indent, 0))
        }
        
        while i < trimmed.endIndex {
            let ch = trimmed[i]
            
            // 处理转义
            if escaped {
                result.append(ch)
                escaped = false
                i = trimmed.index(after: i)
                continue
            }
            if ch == "\\" && inString != nil {
                result.append(ch)
                escaped = true
                i = trimmed.index(after: i)
                continue
            }
            
            // 字符串内部
            if let quote = inString {
                result.append(ch)
                if ch == quote { inString = nil }
                i = trimmed.index(after: i)
                continue
            }
            
            // 字符串开始
            if ch == "\"" || ch == "'" || ch == "`" {
                inString = ch
                result.append(ch)
                i = trimmed.index(after: i)
                continue
            }
            
            // 单行注释
            let nextIdx = trimmed.index(after: i)
            if ch == "/" && nextIdx < trimmed.endIndex && trimmed[nextIdx] == "/" {
                // 保留到行尾
                var j = nextIdx
                result.append(ch)
                while j < trimmed.endIndex && trimmed[j] != "\n" {
                    result.append(trimmed[j])
                    j = trimmed.index(after: j)
                }
                i = j
                continue
            }
            
            // 多行注释
            if ch == "/" && nextIdx < trimmed.endIndex && trimmed[nextIdx] == "*" {
                result.append(ch)
                var j = nextIdx
                while j < trimmed.endIndex {
                    result.append(trimmed[j])
                    let k = trimmed.index(after: j)
                    if trimmed[j] == "*" && k < trimmed.endIndex && trimmed[k] == "/" {
                        result.append(trimmed[k])
                        j = trimmed.index(after: k)
                        break
                    }
                    j = trimmed.index(after: j)
                }
                i = j
                continue
            }
            
            switch ch {
            case "{", "[":
                result.append(ch)
                indent += 1
                addNewline()
            case "}", "]":
                indent -= 1
                addNewline()
                result.append(ch)
            case ";":
                result.append(ch)
                addNewline()
            case ",":
                result.append(ch)
                // 在对象/数组层级 > 0 时换行
                if indent > 0 {
                    addNewline()
                } else {
                    result.append(" ")
                }
            case "\n", "\r":
                // 已有换行，跳过（我们自己控制换行）
                break
            case " ", "\t":
                // 压缩连续空白为一个空格
                if !result.isEmpty && result.last != " " && result.last != "\n" {
                    result.append(" ")
                }
            default:
                result.append(ch)
            }
            
            i = trimmed.index(after: i)
        }
        
        return result
    }
    
    /// 格式化 JSON
    static func formatJSON(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let result = String(data: pretty, encoding: .utf8) else {
            return formatJS(code)  // JSON 失败则退回 JS 格式化
        }
        return result
    }
    
    /// 压缩代码（移除多余空白和换行）
    static func compressCode(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return code }
        
        var result = ""
        var inString: Character? = nil
        var escaped = false
        var lastWasSpace = false
        
        for ch in trimmed {
            if escaped {
                result.append(ch)
                escaped = false
                lastWasSpace = false
                continue
            }
            if ch == "\\" && inString != nil {
                result.append(ch)
                escaped = true
                lastWasSpace = false
                continue
            }
            if let quote = inString {
                result.append(ch)
                if ch == quote { inString = nil }
                lastWasSpace = false
                continue
            }
            if ch == "\"" || ch == "'" || ch == "`" {
                inString = ch
                result.append(ch)
                lastWasSpace = false
                continue
            }
            if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" {
                if !lastWasSpace && !result.isEmpty {
                    result.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            result.append(ch)
            lastWasSpace = false
        }
        return result
    }
    
    /// Unicode 解码（\uXXXX → 实际字符）
    static func unescapeUnicode(_ code: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\\\\u([0-9a-fA-F]{4})") else { return code }
        let nsString = code as NSString
        let matches = regex.matches(in: code, range: NSRange(location: 0, length: nsString.length))
        
        guard !matches.isEmpty else { return code }
        
        var result = code
        // 从后往前替换避免索引偏移
        for match in matches.reversed() {
            let hexRange = match.range(at: 1)
            let hex = nsString.substring(with: hexRange)
            if let codePoint = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(codePoint) {
                let fullRange = Range(match.range, in: result)!
                result.replaceSubrange(fullRange, with: String(scalar))
            }
        }
        return result
    }
    
    /// URL 解码（%XX → 实际字符）
    static func unescapeURL(_ code: String) -> String {
        code.removingPercentEncoding ?? code
    }
}

// MARK: - Binding 辅助

extension SourceEditView {
    /// String? -> String 双向绑定
    private func optionalBinding(_ keyPath: WritableKeyPath<BookSource, String?>) -> Binding<String> {
        Binding(
            get: { source[keyPath: keyPath] ?? "" },
            set: { source[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }
    
    /// Bool? -> Bool 双向绑定（nil 视为 false）
    private func boolBinding(_ keyPath: WritableKeyPath<BookSource, Bool?>) -> Binding<Bool> {
        Binding(
            get: { source[keyPath: keyPath] ?? false },
            set: { source[keyPath: keyPath] = $0 }
        )
    }
    
    /// 清理空规则：Encodable 对象编码后若只有 null 值则返回 nil
    private func cleanRule<T: Codable>(_ rule: T?) -> T? {
        guard let rule else { return nil }
        guard let data = try? JSONEncoder().encode(rule),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let hasValue = dict.values.contains { !($0 is NSNull) }
        return hasValue ? rule : nil
    }
}

// MARK: - SearchRule Binding Proxy

struct SearchRuleBindings {
    var bookList: Binding<String>
    var name: Binding<String>
    var author: Binding<String>
    var bookUrl: Binding<String>
    var coverUrl: Binding<String>
    var intro: Binding<String>
    var kind: Binding<String>
    var lastChapter: Binding<String>
    var wordCount: Binding<String>
    var updateTime: Binding<String>
}

extension SourceEditView {
    var searchRuleProxy: SearchRuleBindings {
        SearchRuleBindings(
            bookList: ruleBinding(\BookSource.ruleSearch, \.bookList),
            name: ruleBinding(\BookSource.ruleSearch, \.name),
            author: ruleBinding(\BookSource.ruleSearch, \.author),
            bookUrl: ruleBinding(\BookSource.ruleSearch, \.bookUrl),
            coverUrl: ruleBinding(\BookSource.ruleSearch, \.coverUrl),
            intro: ruleBinding(\BookSource.ruleSearch, \.intro),
            kind: ruleBinding(\BookSource.ruleSearch, \.kind),
            lastChapter: ruleBinding(\BookSource.ruleSearch, \.lastChapter),
            wordCount: ruleBinding(\BookSource.ruleSearch, \.wordCount),
            updateTime: ruleBinding(\BookSource.ruleSearch, \.updateTime)
        )
    }
}

// MARK: - ExploreRule Binding Proxy

struct ExploreRuleBindings {
    var bookList: Binding<String>
    var name: Binding<String>
    var author: Binding<String>
    var bookUrl: Binding<String>
    var coverUrl: Binding<String>
    var intro: Binding<String>
    var kind: Binding<String>
    var lastChapter: Binding<String>
    var wordCount: Binding<String>
}

extension SourceEditView {
    var exploreRuleProxy: ExploreRuleBindings {
        ExploreRuleBindings(
            bookList: ruleBinding(\BookSource.ruleExplore, \.bookList),
            name: ruleBinding(\BookSource.ruleExplore, \.name),
            author: ruleBinding(\BookSource.ruleExplore, \.author),
            bookUrl: ruleBinding(\BookSource.ruleExplore, \.bookUrl),
            coverUrl: ruleBinding(\BookSource.ruleExplore, \.coverUrl),
            intro: ruleBinding(\BookSource.ruleExplore, \.intro),
            kind: ruleBinding(\BookSource.ruleExplore, \.kind),
            lastChapter: ruleBinding(\BookSource.ruleExplore, \.lastChapter),
            wordCount: ruleBinding(\BookSource.ruleExplore, \.wordCount)
        )
    }
}

// MARK: - BookInfoRule Binding Proxy

struct BookInfoRuleBindings {
    var initRule: Binding<String>
    var name: Binding<String>
    var author: Binding<String>
    var coverUrl: Binding<String>
    var intro: Binding<String>
    var kind: Binding<String>
    var lastChapter: Binding<String>
    var tocUrl: Binding<String>
    var wordCount: Binding<String>
    var updateTime: Binding<String>
    var canReName: Binding<String>
    var downloadUrls: Binding<String>
}

extension SourceEditView {
    var bookInfoRuleProxy: BookInfoRuleBindings {
        BookInfoRuleBindings(
            initRule: ruleBinding(\BookSource.ruleBookInfo, \.`init`),
            name: ruleBinding(\BookSource.ruleBookInfo, \.name),
            author: ruleBinding(\BookSource.ruleBookInfo, \.author),
            coverUrl: ruleBinding(\BookSource.ruleBookInfo, \.coverUrl),
            intro: ruleBinding(\BookSource.ruleBookInfo, \.intro),
            kind: ruleBinding(\BookSource.ruleBookInfo, \.kind),
            lastChapter: ruleBinding(\BookSource.ruleBookInfo, \.lastChapter),
            tocUrl: ruleBinding(\BookSource.ruleBookInfo, \.tocUrl),
            wordCount: ruleBinding(\BookSource.ruleBookInfo, \.wordCount),
            updateTime: ruleBinding(\BookSource.ruleBookInfo, \.updateTime),
            canReName: ruleBinding(\BookSource.ruleBookInfo, \.canReName),
            downloadUrls: ruleBinding(\BookSource.ruleBookInfo, \.downloadUrls)
        )
    }
}

// MARK: - TocRule Binding Proxy

struct TocRuleBindings {
    var preUpdateJs: Binding<String>
    var chapterList: Binding<String>
    var chapterName: Binding<String>
    var chapterUrl: Binding<String>
    var formatJs: Binding<String>
    var isVolume: Binding<String>
    var isVip: Binding<String>
    var isPay: Binding<String>
    var updateTime: Binding<String>
    var nextTocUrl: Binding<String>
}

extension SourceEditView {
    var tocRuleProxy: TocRuleBindings {
        TocRuleBindings(
            preUpdateJs: ruleBinding(\BookSource.ruleToc, \.preUpdateJs),
            chapterList: ruleBinding(\BookSource.ruleToc, \.chapterList),
            chapterName: ruleBinding(\BookSource.ruleToc, \.chapterName),
            chapterUrl: ruleBinding(\BookSource.ruleToc, \.chapterUrl),
            formatJs: ruleBinding(\BookSource.ruleToc, \.formatJs),
            isVolume: ruleBinding(\BookSource.ruleToc, \.isVolume),
            isVip: ruleBinding(\BookSource.ruleToc, \.isVip),
            isPay: ruleBinding(\BookSource.ruleToc, \.isPay),
            updateTime: ruleBinding(\BookSource.ruleToc, \.updateTime),
            nextTocUrl: ruleBinding(\BookSource.ruleToc, \.nextTocUrl)
        )
    }
}

// MARK: - ContentRule Binding Proxy

struct ContentRuleBindings {
    var content: Binding<String>
    var title: Binding<String>
    var subContent: Binding<String>
    var nextContentUrl: Binding<String>
    var replaceRegex: Binding<String>
    var webJs: Binding<String>
    var sourceRegex: Binding<String>
    var imageStyle: Binding<String>
    var imageDecode: Binding<String>
    var payAction: Binding<String>
    var callBackJs: Binding<String>
}

extension SourceEditView {
    var contentRuleProxy: ContentRuleBindings {
        ContentRuleBindings(
            content: ruleBinding(\BookSource.ruleContent, \.content),
            title: ruleBinding(\BookSource.ruleContent, \.title),
            subContent: ruleBinding(\BookSource.ruleContent, \.subContent),
            nextContentUrl: ruleBinding(\BookSource.ruleContent, \.nextContentUrl),
            replaceRegex: ruleBinding(\BookSource.ruleContent, \.replaceRegex),
            webJs: ruleBinding(\BookSource.ruleContent, \.webJs),
            sourceRegex: ruleBinding(\BookSource.ruleContent, \.sourceRegex),
            imageStyle: ruleBinding(\BookSource.ruleContent, \.imageStyle),
            imageDecode: ruleBinding(\BookSource.ruleContent, \.imageDecode),
            payAction: ruleBinding(\BookSource.ruleContent, \.payAction),
            callBackJs: ruleBinding(\BookSource.ruleContent, \.callBackJs)
        )
    }
}

// MARK: - ReviewRule Binding Proxy

struct ReviewRuleBindings {
    var reviewUrl: Binding<String>
    var avatarRule: Binding<String>
    var contentRule: Binding<String>
    var postTimeRule: Binding<String>
    var reviewQuoteUrl: Binding<String>
    var voteUpUrl: Binding<String>
    var voteDownUrl: Binding<String>
    var postReviewUrl: Binding<String>
    var postQuoteUrl: Binding<String>
    var deleteUrl: Binding<String>
}

extension SourceEditView {
    var reviewRuleProxy: ReviewRuleBindings {
        ReviewRuleBindings(
            reviewUrl: ruleBinding(\BookSource.ruleReview, \.reviewUrl),
            avatarRule: ruleBinding(\BookSource.ruleReview, \.avatarRule),
            contentRule: ruleBinding(\BookSource.ruleReview, \.contentRule),
            postTimeRule: ruleBinding(\BookSource.ruleReview, \.postTimeRule),
            reviewQuoteUrl: ruleBinding(\BookSource.ruleReview, \.reviewQuoteUrl),
            voteUpUrl: ruleBinding(\BookSource.ruleReview, \.voteUpUrl),
            voteDownUrl: ruleBinding(\BookSource.ruleReview, \.voteDownUrl),
            postReviewUrl: ruleBinding(\BookSource.ruleReview, \.postReviewUrl),
            postQuoteUrl: ruleBinding(\BookSource.ruleReview, \.postQuoteUrl),
            deleteUrl: ruleBinding(\BookSource.ruleReview, \.deleteUrl)
        )
    }
}

// MARK: - 通用嵌套规则绑定工厂

extension SourceEditView {
    /// 将 BookSource 上 Optional 嵌套规则对象的 Optional<String> 字段映射为 Binding<String>
    /// 读取时 nil → ""，写入时 "" → nil，且自动创建缺失的规则对象
    func ruleBinding<Rule>(
        _ rulePath: WritableKeyPath<BookSource, Rule?>,
        _ fieldPath: WritableKeyPath<Rule, String?>
    ) -> Binding<String> where Rule: Codable {
        Binding(
            get: {
                source[keyPath: rulePath]?[keyPath: fieldPath] ?? ""
            },
            set: { newValue in
                if source[keyPath: rulePath] == nil {
                    if let empty = try? JSONDecoder().decode(Rule.self, from: "{}".data(using: .utf8)!) {
                        source[keyPath: rulePath] = empty
                    }
                }
                source[keyPath: rulePath]?[keyPath: fieldPath] = newValue.isEmpty ? nil : newValue
            }
        )
    }

    /// 将 BookSource 上 Optional 规则对象里的 Optional 子规则对象字段映射为 Binding<String>
    func nestedRuleBinding<Rule, NestedRule>(
        _ rulePath: WritableKeyPath<BookSource, Rule?>,
        _ nestedRulePath: WritableKeyPath<Rule, NestedRule?>,
        _ fieldPath: WritableKeyPath<NestedRule, String?>
    ) -> Binding<String> where Rule: Codable, NestedRule: Codable {
        Binding(
            get: {
                source[keyPath: rulePath]?[keyPath: nestedRulePath]?[keyPath: fieldPath] ?? ""
            },
            set: { newValue in
                if source[keyPath: rulePath] == nil,
                   let emptyRule = try? JSONDecoder().decode(Rule.self, from: "{}".data(using: .utf8)!) {
                    source[keyPath: rulePath] = emptyRule
                }
                if source[keyPath: rulePath]?[keyPath: nestedRulePath] == nil,
                   let emptyNestedRule = try? JSONDecoder().decode(NestedRule.self, from: "{}".data(using: .utf8)!) {
                    source[keyPath: rulePath]?[keyPath: nestedRulePath] = emptyNestedRule
                }
                source[keyPath: rulePath]?[keyPath: nestedRulePath]?[keyPath: fieldPath] = newValue.isEmpty ? nil : newValue
            }
        )
    }
}
