import SwiftUI

// MARK: - 详情视图
struct SourceDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let source: BookSource
    @State private var showingEdit = false
    var onSourceUpdated: (() -> Void)?
    
    var body: some View {
        LFNavigationStack {
            List {
                Section("基本信息") {
                    detailRow("名称", value: source.bookSourceName)
                    detailRow("网址", value: source.bookSourceUrl)
                    detailRow("分组", value: source.bookSourceGroup ?? "未分组")
                    detailRow("状态", value: source.enabled == true ? "已启用" : "已禁用")
                }
                
                if let comment = source.bookSourceComment, !comment.isEmpty {
                    Section("说明") {
                        Text(comment)
                    }
                }
                
                Section("功能支持") {
                    SourceFeatureRow(name: "搜索", supported: source.searchUrl != nil)
                    SourceFeatureRow(name: "发现", supported: source.exploreUrl != nil)
                    SourceFeatureRow(name: "发现筛选", supported: source.exploreScreen != nil && !(source.exploreScreen?.isEmpty ?? true))
                    SourceFeatureRow(name: "书籍详情", supported: source.ruleBookInfo != nil || source.ruleSearch != nil)
                    SourceFeatureRow(name: "章节目录", supported: source.ruleToc != nil)
                    SourceFeatureRow(name: "正文内容", supported: source.ruleContent != nil)
                    SourceFeatureRow(name: "登录", supported: source.loginUrl != nil && !(source.loginUrl?.isEmpty ?? true))
                    SourceFeatureRow(name: "Cookie管理", supported: source.enabledCookieJar == true)
                }
            }
            .navigationTitle("配置详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("编辑") { showingEdit = true }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showingEdit) {
                EditableSourceView(source: source, onSaved: {
                    onSourceUpdated?()
                    dismiss()
                })
            }
        }
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundColor(.secondary).multilineTextAlignment(.trailing) }
    }
}
