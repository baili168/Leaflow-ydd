import SwiftUI
import UIKit

// MARK: - 编辑模式
enum TtsEditMode {
    case create
    case edit(HttpTts)
}

// MARK: - 可折叠 Section 枚举
private enum TtsEditSection: Hashable {
    case basic, request, script, loginConfig
}

// MARK: - 在线 TTS 源编辑视图
struct TtsEditView: View {
    @Environment(\.dismiss) private var dismiss
    
    let mode: TtsEditMode
    var onSaved: (() -> Void)?
    
    @State private var source: HttpTts
    @State private var showDiscardAlert = false
    @State private var saveResult: String?
    @State private var showLoginHeaderAlert = false
    @State private var loginHeaderText: String = ""
    @State private var showDeleteLoginHeaderAlert = false
    @State private var showHelpSheet = false
    
    // Section 折叠状态
    @State private var expandedSections: Set<TtsEditSection> = [.basic]
    
    init(mode: TtsEditMode, onSaved: (() -> Void)? = nil) {
        self.mode = mode
        self.onSaved = onSaved
        switch mode {
        case .create:
            var newSource = HttpTts(name: "", url: "")
            newSource.enabled = true
            _source = State(initialValue: newSource)
        case .edit(let existing):
            _source = State(initialValue: existing)
            // 自动展开有数据的 Section
            var sections: Set<TtsEditSection> = [.basic]
            if existing.header != nil || existing.enabledCookieJar == true {
                sections.insert(.request)
            }
            if existing.jsLib != nil || existing.loginCheckJs != nil {
                sections.insert(.script)
            }
            if existing.loginUrl != nil || existing.loginUi != nil {
                sections.insert(.loginConfig)
            }
            _expandedSections = State(initialValue: sections)
        }
    }
    
    private var isCreate: Bool {
        if case .create = mode { return true }
        return false
    }
    
    private var canSave: Bool {
        !source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !source.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var originalSourceID: Int64? {
        guard case .edit(let existing) = mode else { return nil }
        return existing.numericId
    }
    
    /// 检测是否有未保存的修改
    private var hasChanges: Bool {
        if isCreate {
            return !source.name.isEmpty || !source.url.isEmpty
        }
        guard let originalSourceID,
              let origData = try? JSONEncoder().encode(HttpTtsSourceRepository.shared.source(id: originalSourceID)),
              let curData = try? JSONEncoder().encode(source) else { return true }
        return origData != curData
    }
    
    /// 计算各 Section 已填写字段数
    private func filledCount(for section: TtsEditSection) -> Int {
        switch section {
        case .basic:
            return 0
        case .request:
            var count = 0
            if let h = source.header, !h.isEmpty { count += 1 }
            if source.enabledCookieJar == true { count += 1 }
            return count
        case .script:
            return ([source.jsLib, source.loginCheckJs] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        case .loginConfig:
            return ([source.loginUrl, source.loginUi] as [String?])
                .compactMap { $0 }.filter { !$0.isEmpty }.count
        }
    }
    
    var body: some View {
        LFNavigationStack {
            Form {
                basicSection
                requestSection
                scriptSection
                loginConfigSection
            }
            .animation(nil, value: source.name)
            .navigationTitle(isCreate ? "新建朗读源" : "编辑朗读源")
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
                    // 更多操作菜单
                    Menu {
                        Button {
                            showHelpSheet = true
                        } label: {
                            Label("帮助", systemImage: "questionmark.circle")
                        }

                        Divider()

                        // 试听
                        Button {
                            testSource()
                        } label: {
                            Label("试听", systemImage: "play.circle")
                        }
                        .disabled(!canSave)
                        
                        Divider()
                        
                        Button {
                            showLoginHeader()
                        } label: {
                            Label("查看登录头", systemImage: "eye")
                        }
                        
                        Button(role: .destructive) {
                            showDeleteLoginHeaderAlert = true
                        } label: {
                            Label("清除登录头", systemImage: "trash")
                        }
                        
                        Divider()
                        
                        // 复制/粘贴源
                        Button {
                            copySourceJson()
                        } label: {
                            Label("复制源 JSON", systemImage: "doc.on.doc")
                        }
                        
                        Button {
                            pasteSourceJson()
                        } label: {
                            Label("粘贴源", systemImage: "doc.on.clipboard")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    
                    // 保存按钮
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
            .sheet(isPresented: $showHelpSheet) {
                TtsHelpSheet()
            }
            .alert("登录头信息", isPresented: $showLoginHeaderAlert) {
                Button("复制", role: .cancel) {
                    UIPasteboard.general.string = loginHeaderText
                    withAnimation { saveResult = "已复制到剪贴板" }
                }
                Button("关闭", role: .cancel) { }
            } message: {
                Text(loginHeaderText.isEmpty ? "暂无登录头信息" : loginHeaderText)
            }
            .alert("确认清除？", isPresented: $showDeleteLoginHeaderAlert) {
                Button("取消", role: .cancel) { }
                Button("清除", role: .destructive) {
                    deleteLoginHeader()
                }
            } message: {
                Text("将清除该朗读源的登录头信息及登录配置数据")
            }
            .overlay(alignment: .bottom) {
                if let result = saveResult {
                    Text(result)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(AppThemeSurface.fill(), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.bottom, 40)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                withAnimation { saveResult = nil }
                            }
                        }
                }
            }
        }
    }
    
    // MARK: - 保存
    private func saveSource() {
        source.name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
        source.url = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        source.lastUpdateTime = Date().timeIntervalSince1970 * 1000
        
        // 清理空字符串为 nil
        if source.contentType?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.contentType = nil }
        if source.concurrentRate?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.concurrentRate = nil }
        if source.header?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.header = nil }
        if source.jsLib?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.jsLib = nil }
        if source.loginCheckJs?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.loginCheckJs = nil }
        if source.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.loginUrl = nil }
        if source.loginUi?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { source.loginUi = nil }
        
        do {
            if let originalSourceID {
                source.numericId = originalSourceID
                try HttpTtsSourceRepository.shared.update(id: originalSourceID, with: source)
                if ReadAloudPreferences.shared.selectedHTTPSourceID == originalSourceID {
                    ReadAloudCoordinator.shared.settingsDidChange()
                }
            } else {
                try HttpTtsSourceRepository.shared.add(source)
            }
            withAnimation { saveResult = isCreate ? "创建成功" : "保存成功" }
            onSaved?()
            dismiss()
        } catch {
            withAnimation { saveResult = error.localizedDescription }
        }
    }
    
    // MARK: - 试听
    private func testSource() {
        // 先保存当前编辑中的源数据，再试听
        var testSource = source
        testSource.name = testSource.name.trimmingCharacters(in: .whitespacesAndNewlines)
        testSource.url = testSource.url.trimmingCharacters(in: .whitespacesAndNewlines)
        
        HttpTtsPreviewPlayer.shared.play(source: testSource)
        withAnimation { saveResult = "正在试听..." }
    }
    
    // MARK: - 复制源 JSON
    private func copySourceJson() {
        if let data = try? JSONEncoder().encode(source),
           let json = String(data: data, encoding: .utf8) {
            UIPasteboard.general.string = json
            withAnimation { saveResult = "已复制源 JSON 到剪贴板" }
        }
    }
    
    // MARK: - 粘贴源（从剪贴板导入覆盖当前编辑字段）
    private func pasteSourceJson() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            withAnimation { saveResult = "剪贴板为空" }
            return
        }
        guard let data = text.data(using: .utf8) else {
            withAnimation { saveResult = "剪贴板内容无法解析" }
            return
        }
        
        do {
            // 尝试解析为单个源
            var imported = try JSONDecoder().decode(HttpTts.self, from: data)
            // 编辑模式保留原始 ID
            if !isCreate {
                imported.numericId = source.numericId
            }
            source = imported
            withAnimation { saveResult = "已从剪贴板粘贴源" }
        } catch {
            // 尝试解析为数组，取第一个
            if let sources = try? JSONDecoder().decode([HttpTts].self, from: data),
               var first = sources.first {
                if !isCreate {
                    first.numericId = source.numericId
                }
                source = first
                withAnimation { saveResult = "已从剪贴板粘贴源" }
            } else {
                withAnimation { saveResult = "粘贴失败，请检查 JSON 格式" }
            }
        }
    }
    
    // MARK: - 查看登录头
    private func showLoginHeader() {
        var parts: [String] = []

        if let headerJson = HttpTtsRuntimeStore.shared.loginHeader(sourceID: source.numericId),
           !headerJson.isEmpty {
            parts.append("登录头:\n\(headerJson)")
        }
        if let loginInfo = HttpTtsRuntimeStore.shared.loginInfo(sourceID: source.numericId),
           !loginInfo.isEmpty {
            parts.append("登录信息:\n\(loginInfo)")
        }
        
        loginHeaderText = parts.isEmpty ? "" : parts.joined(separator: "\n\n")
        showLoginHeaderAlert = true
    }
    
    // MARK: - 清除登录头
    private func deleteLoginHeader() {
        HttpTtsRuntimeStore.shared.clearAuthentication(sourceID: source.numericId)
        HttpTtsAudioCache.shared.remove(sourceID: source.numericId)
        withAnimation { saveResult = "已清除登录头信息" }
    }
    
    // MARK: - 基本信息
    private var basicSection: some View {
        SectionToggle(title: "基本信息", section: TtsEditSection.basic, filledCount: 0, expandedSections: $expandedSections) {
            Group {
                RuleTextField("名称", key: "name", text: $source.name, hint: "朗读源名称")
                CodeTextField("URL", key: "url", text: $source.url, helpDestination: .ttsGuide)
                RuleTextField("Content-Type", key: "contentType", text: optionalBinding(\.contentType), hint: "响应类型校验正则，如 audio/mpeg")
                RuleTextField("并发率", key: "concurrentRate", text: optionalBinding(\.concurrentRate), hint: "如 1/1000")
                
                Toggle("启用", isOn: Binding(
                    get: { source.enabled ?? true },
                    set: { source.enabled = $0 }
                ))
            }
        }
    }
    
    // MARK: - 请求配置
    private var requestSection: some View {
        SectionToggle(title: "请求配置", section: TtsEditSection.request, filledCount: filledCount(for: .request), expandedSections: $expandedSections) {
            Group {
                CodeTextField("请求头", key: "header", text: optionalBinding(\.header), helpDestination: .ttsGuide)
                
                Toggle("启用Cookie", isOn: Binding(
                    get: { source.enabledCookieJar ?? false },
                    set: { source.enabledCookieJar = $0 }
                ))
            }
        }
    }
    
    // MARK: - 脚本
    private var scriptSection: some View {
        SectionToggle(title: "脚本", section: TtsEditSection.script, filledCount: filledCount(for: .script), expandedSections: $expandedSections) {
            Group {
                CodeTextField("JS库", key: "jsLib", text: optionalBinding(\.jsLib), helpDestination: .ttsGuide)
                CodeTextField("登录检查JS", key: "loginCheckJs", text: optionalBinding(\.loginCheckJs), helpDestination: .ttsGuide)
            }
        }
    }
    
    // MARK: - 登录/配置UI
    private var loginConfigSection: some View {
        SectionToggle(title: "登录/配置UI", section: TtsEditSection.loginConfig, filledCount: filledCount(for: .loginConfig), expandedSections: $expandedSections) {
            Group {
                CodeTextField("登录URL", key: "loginUrl", text: optionalBinding(\.loginUrl), helpDestination: .ttsGuide)
                CodeTextField("登录界面", key: "loginUi", text: optionalBinding(\.loginUi), helpDestination: .ttsGuide)
            }
        }
    }
    
    // MARK: - Binding Helpers
    
    /// String? -> String 双向绑定
    private func optionalBinding(_ keyPath: WritableKeyPath<HttpTts, String?>) -> Binding<String> {
        Binding(
            get: { source[keyPath: keyPath] ?? "" },
            set: { source[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }
}
