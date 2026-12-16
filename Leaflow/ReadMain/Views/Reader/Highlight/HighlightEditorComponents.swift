import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 代码编辑器

/// 让外部（如「插入片段」菜单）在光标处插入文本。
@MainActor
final class CodeEditorProxy {
    fileprivate weak var textView: UITextView?
    fileprivate var onChange: ((String) -> Void)?

    func insert(_ snippet: String) {
        guard let textView else { return }
        let range = textView.selectedRange
        let current = textView.text as NSString? ?? ""
        let prefix = range.location > 0 && !current.substring(to: range.location).hasSuffix("\n") ? "\n" : ""
        let inserted = prefix + snippet
        textView.textStorage.replaceCharacters(in: range, with: inserted)
        textView.selectedRange = NSRange(location: range.location + (inserted as NSString).length, length: 0)
        onChange?(textView.text)
    }
}

/// 写代码用的文本框：等宽、关闭智能引号/破折号/自动纠错（否则 CSS 与 JS 里的引号会被替换成中文弯引号）。
struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var minHeight: CGFloat = 120
    var singleLine = false
    var proxy: CodeEditorProxy?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        if #available(iOS 17.0, *) {
            view.inlinePredictionType = .no
        }
        if #available(iOS 16.0, *) {
            view.isScrollEnabled = false
        } else {
            // Legacy UIViewRepresentable cannot use the proposed-size callback.
            view.isScrollEnabled = true
        }
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        if view.text != text { view.text = text }
        view.returnKeyType = singleLine ? .done : .default
        context.coordinator.singleLine = singleLine
        if let proxy {
            proxy.textView = view
            proxy.onChange = { context.coordinator.text.wrappedValue = $0 }
        }
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(fitting.height, singleLine ? fitting.height : minHeight))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var singleLine = false

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            textView.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard singleLine, replacement.contains("\n") else { return true }
            textView.resignFirstResponder()
            return false
        }
    }
}

/// 带占位文字的代码卡片内容
struct CodeEditorField: View {
    @Binding var text: String
    let placeholder: String
    var minHeight: CGFloat = 120
    var singleLine = false
    var proxy: CodeEditorProxy?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 13, design: .monospaced))
                    .appThemeText(.tertiary)
                    .allowsHitTesting(false)
            }
            if #available(iOS 16.0, *) {
                CodeEditor(text: $text, placeholder: placeholder, minHeight: minHeight, singleLine: singleLine, proxy: proxy)
            } else {
                CodeEditor(text: $text, placeholder: placeholder, minHeight: minHeight, singleLine: singleLine, proxy: proxy)
                    .frame(height: singleLine ? 24 : minHeight)
            }
        }
    }
}

// MARK: - 顶部预览

/// 编辑页顶部固定的大预览：用阅读页同一套渲染，背景与字体跟随当前阅读设置。
struct HighlightPreviewHeader: View {
    let text: String
    let library: HighlightLibrary
    var onResult: (([String: Int]) -> Void)?
    var onErrors: (([ReaderContentPreviewError]) -> Void)?
    var maxHeight: CGFloat = 220

    var body: some View {
        ReaderContentPreviewView(
            sampleText: text,
            contentOverride: ReaderContentOverride(library: library),
            maxHeight: maxHeight,
            minHeight: 160,
            onResult: onResult,
            onErrors: onErrors
        )
        .clipShape(RoundedRectangle(cornerRadius: SettingsCardMetrics.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SettingsCardMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
        }
        .padding(.horizontal, SettingsCardMetrics.cardSideMargin)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

/// 预览区 + 设置卡片列表的页面骨架
struct HighlightEditorScaffold<Content: View>: View {
    let previewText: String
    let previewLibrary: HighlightLibrary
    var previewMaxHeight: CGFloat = 220
    var onResult: (([String: Int]) -> Void)?
    @Binding var errors: [ReaderContentPreviewError]
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HighlightPreviewHeader(
                text: previewText,
                library: previewLibrary,
                onResult: onResult,
                onErrors: { errors = $0 },
                maxHeight: previewMaxHeight
            )
            List {
                if !errors.isEmpty {
                    settingsCardRow(topGap: 8, padding: HighlightRowMetrics.padding) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(errors) { error in
                                Label("\(error.title)：\(error.message)", systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                content()
                Color.clear
                    .frame(height: 24)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            // 与预览区共用同一张背景，避免两段背景拼接出接缝
            .listStyle(.plain)
            .lfScrollContentBackground(.hidden)
        }
        .background { ColorMixedBackground().ignoresSafeArea() }
        .appThemeText(.primary)
    }
}

// MARK: - 卡片内常用小件

/// 可折叠的语法参考
struct HighlightReferenceCard: View {
    let title: String
    let sections: [HighlightReferenceSection]
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.title)
                            .font(.footnote.weight(.semibold))
                            .appThemeText(.primary)
                        ForEach(Array(section.items.enumerated()), id: \.offset) { _, line in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.code)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                Text(line.note)
                                    .font(.caption)
                                    .appThemeText(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.top, 10)
        } label: {
            Label(title, systemImage: "book.closed")
                .font(.subheadline)
        }
    }
}

/// 编辑页在有未保存修改时的返回/保存工具栏
struct HighlightEditorToolbar: ViewModifier {
    let hasChanges: Bool
    let canSave: Bool
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDiscard = false

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(hasChanges)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if hasChanges {
                        Button("取消") { confirmDiscard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave()
                        dismiss()
                    }
                    .disabled(!hasChanges || !canSave)
                }
            }
            .confirmationDialog("放弃未保存的修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
    }
}

extension View {
    func highlightEditorToolbar(hasChanges: Bool, canSave: Bool, onSave: @escaping () -> Void) -> some View {
        modifier(HighlightEditorToolbar(hasChanges: hasChanges, canSave: canSave, onSave: onSave))
    }
}

// MARK: - 插入片段

/// 需要原生准备资源（字体、图片）的 CSS 片段，以及常用选择器。
struct HighlightCSSSnippetMenu: View {
    @ObservedObject private var observedCustomFontService = CustomFontService.shared

    enum Scope {
        case style(rules: [HighlightRule])
        case body
    }

    let scope: Scope
    let proxy: CodeEditorProxy
    @State private var showingPhotoPicker = false
    @State private var photoItem: LFPhotosPickerItem?
    @State private var showingFileImporter = false
    @State private var importError: String?

    var body: some View {
        Menu {
            switch scope {
            case .style(let rules):
                Section("选择器") {
                    Button("引号 / 括号") {
                        proxy.insert("& > [data-g-name=\"open\"],\n& > [data-g-name=\"close\"] {\n  \n}")
                    }
                    Button("引号内的文字") {
                        proxy.insert("& > [data-g-name=\"text\"] {\n  \n}")
                    }
                    Button("被拆开时的开头") {
                        proxy.insert("&[data-hl-part=\"start\"]::before,\n&[data-hl-part=\"whole\"]::before {\n  content: \"\";\n}")
                    }
                    Button("深色模式") {
                        proxy.insert(":root[data-theme=dark] & {\n  \n}")
                    }
                    if !rules.isEmpty {
                        Menu("只作用于某条规则") {
                            ForEach(rules) { rule in
                                Button(rule.name) {
                                    proxy.insert("&[data-hl-rule=\"\(rule.id)\"] {\n  \n}")
                                }
                            }
                        }
                    }
                }
            case .body:
                Section("选择器") {
                    Button("段落") { proxy.insert(".para {\n  \n}") }
                    Button("章节首字下沉") {
                        proxy.insert(".chapter-body .para:first-child::first-letter {\n  float: left;\n  font-size: 2.6em;\n  line-height: 1;\n  margin: .08em .12em 0 0;\n}")
                    }
                    Button("所有高亮") { proxy.insert(".hl {\n  \n}") }
                    Button("深色模式") { proxy.insert(":root[data-theme=dark] .para {\n  \n}") }
                }
            }
            Section("资源") {
                Menu("字体") {
                    let fonts = CustomFontService.shared.importedFonts
                    if fonts.isEmpty {
                        Text("还没有导入字体")
                    }
                    ForEach(fonts) { font in
                        Button(font.displayName) {
                            proxy.insert("font-family: \"\(font.postScriptName)\";")
                        }
                    }
                }
                Button("相册图片") { showingPhotoPicker = true }
                Button("文件图片") { showingFileImporter = true }
            }
        } label: {
            Label("插入片段", systemImage: "plus.square.on.square")
                .font(.subheadline)
        }
        .lfPhotosPicker(isPresented: $showingPhotoPicker, selection: $photoItem, matching: .images)
        .lfOnChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    if let data = try await item.loadTransferable(type: Data.self) {
                        insertImage(try ChapterTitleAssetManager.shared.importImage(data: data))
                    }
                } catch {
                    importError = error.localizedDescription
                }
                photoItem = nil
            }
        }
        .copiedFileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                insertImage(try ChapterTitleAssetManager.shared.importImage(from: url))
            } catch {
                importError = error.localizedDescription
            }
        }
        .alert("导入失败", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private func insertImage(_ asset: ChapterTitleAsset) {
        let url = ChapterTitleAssetManager.assetURLString(for: asset.id)
        switch scope {
        case .style:
            // border-image 做九宫格：30 为切片边距（像素），按图片调整。
            proxy.insert("""
            border: .4em solid transparent;
            border-image: url("\(url)") 30 fill / .4em / 0 stretch;
            box-decoration-break: clone;
            -webkit-box-decoration-break: clone;
            """)
        case .body:
            proxy.insert(".chapter-body {\n  background: url(\"\(url)\") top center / 100% auto no-repeat;\n}")
        }
    }
}

// MARK: - 参考与示例

/// 参考卡片的一组条目
struct HighlightReferenceSection {
    let title: String
    let items: [(code: String, note: String)]

    init(_ title: String, _ items: [(code: String, note: String)]) {
        self.title = title
        self.items = items
    }
}

enum HighlightReference {
    typealias Section = HighlightReferenceSection

    // MARK: 样式 CSS

    static let styleCSS: [Section] = [
        Section("基本写法", [
            ("color: red;", "直接写属性即可。整段 CSS 会被包进 .hls-样式id { … }，作用于这个样式绑定的所有规则的命中"),
            ("& > .hl-g { }", "& 代表命中元素本身，用 CSS 嵌套写子元素、伪类、伪元素"),
            ("&::before { content: \"「\"; }", "在命中前后加装饰；伪元素不在正文里，不影响阅读进度、朗读和复制"),
        ]),
        Section("命中的结构", [
            ("<span class=\"hl hls-样式id\" data-hl-rule data-hl-part>", "每次命中生成一个 span"),
            ("<span class=\"hl-g\" data-g=\"1\" data-g-name=\"text\">", "每个捕获组生成一个子 span：data-g 是组序号，命名组另有 data-g-name"),
            ("& > [data-g-name=\"open\"]", "内置规则的开引号；close 是闭引号，text 是引号内文字。用 > 只选本层，避免选中嵌套在里面的其他命中"),
            ("& > [data-g=\"1\"]", "未命名的捕获组按序号选"),
            ("&[data-hl-rule=\"规则 id\"]", "一个样式绑定多条规则时，只作用于其中一条"),
            ("嵌套关系", "范围大的命中在外层；范围完全相同时，样式列表里靠前的样式在外层"),
            ("&[data-hl-part=\"start\"]", "命中跨段落、或与其他命中交叉时会被拆成几段：start / middle / end；没拆开是 whole。边框、首尾装饰只想出现一次时用它区分"),
            ("box-decoration-break: clone;", "命中折行时，每一行都完整绘制背景、边框和圆角"),
        ]),
        Section("深浅色", [
            ("color: light-dark(浅, 深);", "按当前深浅色取值，任何颜色值都能用"),
            (":root[data-theme=dark] & { }", "深色模式下整组覆盖"),
            ("var(--reader-text-color)", "跟随阅读设置的正文颜色；另有 --reader-background-color、--reader-muted、--reader-faint"),
            ("color-mix(in srgb, currentColor 60%, transparent)", "在当前文字色基础上调淡"),
        ]),
        Section("字体与图片", [
            ("font-family: \"字体名\";", "可以用已导入的自定义字体，「插入片段 › 字体」里能直接选"),
            ("border-image / background: url(…)", "图片从「插入片段」里的相册或文件导入，会随样式一起导出和备份"),
            ("url(\"data:image/svg+xml,…\")", "也可以直接写 SVG 或其他 data URL；# 要写成 %23。网络图片离线时无法显示，也不会被导出"),
            ("mask: url(…) center / contain no-repeat;", "把图片当形状用，颜色由 background-color 决定，可以配合 light-dark() 随深浅色变化"),
        ]),
        Section("动画", [
            ("@keyframes 名称 { }", "写在样式的最外层（不要放进 & { } 里），会自动提升到全局；名称全局共用，注意不要和其他样式重名"),
            ("@media (prefers-reduced-motion: no-preference) { }", "把动画放在里面，系统开启「减弱动态效果」时就不播放"),
            ("翻页模式", "仿真、滑动等翻页模式在翻页时显示的是静态截图，动画会定格，翻完后跳到当前进度，看起来会闪一下；上下滚动模式不受影响"),
        ]),
        Section("排版与翻页", [
            ("按标准 CSS 显示", "翻页和上下滚动用同一套 CSS 和同一个排版引擎，阅读器不会改写你的样式"),
            ("font-size", "命中的行高继承段落，放大字号时行距基本不变，大字会压到上下行；因为按基线对齐，所在行也会略微变高"),
            ("line-height  padding-block  display: block", "会改变所在行或段落的高度，按 CSS 原样生效"),
            ("display: inline-block", "命中变成不可拆分的整体：不能折行，标点避头尾也会失效（引号可能出现在行首），只适合很短的文本"),
            ("display: none  opacity: 0", "隐藏标点等字符；文字仍在正文里，不影响阅读进度"),
            ("大范围的 text-shadow", "落在页面最后一行时，WebKit 可能把这一行挤到下一页"),
        ]),
    ]

    // MARK: 样式 JS

    static let styleJS: [Section] = [
        Section("写法", [
            ("return { decorate(el, m, ctx) { } };", "脚本是一个函数体，返回钩子对象。每个命中元素渲染完成后调用一次 decorate"),
            ("api.report(\"信息\")", "脚本里可以直接用 api；report 把信息显示在编辑页预览的错误列表里，便于调试"),
        ]),
        Section("el：命中元素", [
            ("el.classList.add(\"x\")  el.dataset.x = …", "加 class 或 data 属性，再用 CSS 选中：&.x、&[data-x]"),
            ("el.title = m.text", "设置提示文字"),
            ("el.prepend(node)  el.append(node)", "追加装饰元素，如图标、角标；装饰元素里的文字不计入正文，但会被一起复制"),
            ("把文字节点包进新元素", "可以，例如包进 <ruby> 再加 <rt> 注音；文字节点本身不能改"),
        ]),
        Section("m：命中信息", [
            ("m.text", "整次命中的文字；命中被拆开时，每一段拿到的都是完整文字"),
            ("m.groups  m.namedGroups", "捕获组数组（m.groups[0] 是第 1 组）与命名组对象，如 m.namedGroups.text"),
            ("m.part", "whole / start / middle / end；命中被拆开时每一段都会调用一次，可以只处理其中一段"),
            ("m.rule  m.style", "命中的规则 id 与当前样式 id"),
            ("m.paragraphIndex  m.paragraphText", "命中开头所在段落的序号与全文"),
        ]),
        Section("ctx：渲染环境", [
            ("ctx.isDark", "是否深色模式"),
            ("ctx.mode", "scroll（上下滚动）、paged（翻页）或 preview（编辑页预览）"),
            ("ctx.chapterIndex  ctx.paragraphIndex", "当前章节与段落序号"),
        ]),
        Section("限制", [
            ("不能改正文文字", "改动、拆分、删除文字节点或调换它们的顺序后，该段会回退为不带脚本的渲染"),
            ("必须同步且结果稳定", "翻页模式会先排版测量、再渲染显示，同一段要渲染出一样的结果。不要用随机数、当前时间、定时器；返回的 Promise 会被忽略"),
            ("不能联网", "fetch、XMLHttpRequest、WebSocket 会被拦截"),
            ("出错只影响自己", "钩子抛出的异常会被捕获，显示在编辑页预览下方，不会中断正文渲染"),
        ]),
    ]

    // MARK: 规则 JS

    static let ruleJS: [Section] = [
        Section("正则", [
            ("(?<open>“)(?<text>[^”]*)(?<close>”)", "使用 JavaScript 正则语法；命名捕获组会生成带 data-g-name 的元素，样式里按名字选中"),
            ("整章匹配", "一章的所有段落用换行连接后整体匹配；^ $ 要开启 m 标志才按段落首尾匹配"),
            ("不跨段", "开启后命中最多到所在段落末尾；关闭后可以匹配跨段落的内容，渲染时按段拆开"),
            ("i  m  s  u  v", "忽略大小写 / ^$ 按段落 / . 匹配换行 / Unicode（可用 \\p{Script=Han}）/ Unicode 集合（含 u 的功能）"),
            ("(?<=「)  (?<!x)", "支持前后断言；不支持 ICU 的占有量词 a++ 等写法"),
            ("空匹配", "长度为 0 的命中会被忽略"),
            ("单条规则超过 150 毫秒", "会被自动停用，直到下次修改高亮设置或重新打开阅读页"),
        ]),
        Section("match 钩子", [
            ("return { match(m, ctx) { } };", "每次命中在渲染前调用一次"),
            ("return false", "丢弃这次命中"),
            ("return { start: 1, end: 3 }", "收窄范围，数值是相对 m.text 开头的偏移；捕获组会随之裁剪"),
            ("return 其他值或不返回", "保留原命中"),
        ]),
        Section("m 与 ctx", [
            ("m.text  m.groups  m.namedGroups", "命中文字、捕获组数组（m.groups[0] 是第 1 组）、命名组对象"),
            ("m.paragraphIndex  m.paragraphText", "命中开头所在段落的序号与全文，可据此判断上下文"),
            ("m.rule  m.style", "本规则 id 与绑定的样式 id"),
            ("ctx.isDark  ctx.mode  ctx.chapterIndex", "深浅色、阅读模式、章节序号"),
            ("api.report(\"信息\")", "在编辑页预览里显示调试信息"),
        ]),
    ]

    // MARK: 正文 CSS

    static let bodyCSS: [Section] = [
        Section("页面结构", [
            (".chapter[data-chapter-index]", "一章的容器"),
            (".chapter-title", "纯文本章节标题"),
            (".chapter-title-html", "自定义 HTML 标题；内容在 Shadow DOM 里，外部 CSS 选不到里面的元素"),
            (".chapter-body", "正文容器，里面依次是各段落"),
            (".para[data-paragraph-index]", "一个段落；.chapter-body > .para:first-child 是每章第一段"),
            (".hl  .hls-样式id  .hl-g", "所有高亮 / 某个样式的高亮 / 捕获组"),
        ]),
        Section("写法", [
            ("直接写完整选择器", "正文 CSS 不会被包裹，作用于整个阅读页；多个片段按列表顺序叠加，后面的覆盖前面的"),
            (".para::first-letter  .para::first-line", "首字、首行"),
            (".para:nth-child(odd)", "按段落位置设置样式"),
            (".para.自定义class", "配合 JS 给段落加的 class 使用"),
            ("@keyframes  @font-face", "直接写即可；图片、字体、SVG 的用法和样式 CSS 相同"),
        ]),
        Section("阅读设置变量", [
            ("--reader-font-size  --reader-line-height", "字号、行高（带 px 单位，可直接用于 calc）"),
            ("--reader-text-indent  --reader-paragraph-spacing", "首行缩进、段间距"),
            ("--reader-text-color  --reader-background-color", "文字色、背景色"),
            ("--reader-muted  --reader-faint", "次要文字色、更淡的辅助色"),
            ("--reader-font-family  --reader-letter-spacing", "字体、字距"),
        ]),
        Section("深浅色", [
            ("light-dark(浅, 深)", "按深浅色取值"),
            (":root[data-theme=dark] .para { }", "深色模式下的整组样式"),
        ]),
        Section("排版与翻页", [
            ("按标准 CSS 显示", "翻页和上下滚动用同一套 CSS 和同一个排版引擎，阅读器不会改写你的样式"),
            ("改字号、行高、段距、缩进", "都可以，修改后会自动重新分页"),
            ("calc(var(--reader-line-height) * 2)", "按阅读设置的行高计算尺寸，例如让首字下沉正好占两行"),
            ("不要在章末追加独立成块的伪元素", "例如 .chapter-body::after { display: block }，翻页时可能产生没有正文的空页"),
            ("position: absolute", "不占位，不影响分页；需要给父元素设置 position: relative，并注意不要超出页面边距"),
            ("动画", "翻页模式翻页时显示静态截图，动画会定格；写法见样式 CSS 参考的「动画」"),
        ]),
    ]

    // MARK: 正文 JS

    static let bodyJS: [Section] = [
        Section("写法", [
            ("return { paragraph(p, ctx) { } };", "每段渲染完成后调用，p 是 .para 元素"),
            ("return { chapter(section, ctx) { } };", "整章渲染完成后调用，section 是 .chapter 元素"),
            ("多个片段", "按列表顺序依次执行，前一个片段加的 class 后一个能看到"),
            ("api.report(\"信息\")", "在编辑页预览里显示调试信息"),
        ]),
        Section("常用操作", [
            ("p.textContent", "段落文字；如果前面的钩子追加过装饰元素，也会包含其中的文字"),
            ("p.classList.add(\"x\")", "给段落加 class，再在 CSS 里用 .para.x 设置样式"),
            ("p.dataset.x = …", "加 data 属性，CSS 里用 .para[data-x] 选中"),
            ("p.querySelectorAll(\".hl\")", "找到段落里的高亮"),
            ("p.prepend(node)  p.append(node)", "追加装饰元素；装饰元素里的文字不计入正文，但会被一起复制"),
        ]),
        Section("ctx：渲染环境", [
            ("ctx.isDark", "是否深色模式"),
            ("ctx.mode", "scroll（上下滚动）、paged（翻页）或 preview（编辑页预览）"),
            ("ctx.chapterIndex  ctx.paragraphIndex", "章节序号、段落序号（chapter 钩子没有 paragraphIndex）"),
        ]),
        Section("限制", [
            ("paragraph 钩子不能改正文文字", "改动、拆分、删除文字节点或调换顺序后，该段会回退为不带脚本的渲染"),
            ("chapter 钩子更要小心", "这里改动正文文字不会自动回退，会直接导致分页、阅读进度和朗读位置出错；只用来加 class 或装饰"),
            ("必须同步且结果稳定", "翻页模式会先排版测量、再渲染显示，同一章要渲染出一样的结果。不要用随机数、当前时间、定时器"),
            ("不能联网", "fetch、XMLHttpRequest、WebSocket 会被拦截"),
        ]),
    ]

    static let styleScriptExample = """
    return {
      decorate(el, m) {
        // 鼠标悬停 / 长按时显示完整命中文本
        el.title = m.text;
      }
    };
    """

    static let ruleScriptExample = """
    return {
      match(m) {
        // 只保留超过 4 个字的对话
        return (m.namedGroups.text || m.text).length > 4;
      }
    };
    """

    static let bodyScriptExample = """
    return {
      paragraph(p) {
        // 整段都是对话时加 class，可在 CSS 中用 .para.dialogue 设置样式
        const text = p.textContent.trim();
        if (/^[“「『].*[”」』]$/.test(text)) p.classList.add("dialogue");
      }
    };
    """
}
