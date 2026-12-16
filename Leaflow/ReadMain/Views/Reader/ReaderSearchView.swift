import SwiftUI

// MARK: - 全文搜索视图（网络书）

struct FullTextSearchView: View {
    @Environment(\.dismiss) private var dismiss
    
    let chapters: [Chapter]
    let loadedChapterIndices: [Int]
    let chapterContentProvider: (Int) -> String?
    let onSelect: (Int, Int) -> Void
    
    @State private var searchText = ""
    @State private var searchResults: [SearchResult] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    
    struct SearchResult: Identifiable {
        let id = UUID()
        let chapterIndex: Int
        let chapterName: String
        let matchText: String
        let position: Int
    }
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                if loadedChapterIndices.isEmpty {
                    LFContentUnavailableView(
                        "暂无缓存内容",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("请先阅读更多章节以加载内容")
                    )
                } else if searchText.isEmpty {
                    LFContentUnavailableView(
                        "全文搜索",
                        systemImage: "magnifyingglass",
                        description: Text("在已加载的 \(loadedChapterIndices.count) 个章节中搜索")
                    )
                } else if isSearching {
                    ProgressView("搜索中...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searchResults.isEmpty {
                    LFContentUnavailableView.search(text: searchText)
                } else {
                    List(searchResults) { result in
                        Button(action: {
                            onSelect(result.chapterIndex, result.position)
                            dismiss()
                        }) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(result.chapterName)
                                    .font(.readerUI(.subheadline))
                                    .fontWeight(.medium)
                                    .appThemeText(.primary)
                                
                                Text(result.matchText)
                                    .font(.readerUI(.caption))
                                    .appThemeText(.secondary)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("全文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索内容...")
            .lfOnChange(of: searchText) { _, newValue in
                performSearch(keyword: newValue)
            }
            .onDisappear {
                searchTask?.cancel()
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
    
    private func performSearch(keyword: String) {
        guard !keyword.isEmpty, keyword.count >= 2 else {
            searchTask?.cancel()
            searchTask = nil
            isSearching = false
            searchResults = []
            return
        }

        guard !loadedChapterIndices.isEmpty else {
            searchTask?.cancel()
            searchTask = nil
            isSearching = false
            searchResults = []
            return
        }
        
        isSearching = true

        let contentsSnapshot: [(index: Int, content: String)] = loadedChapterIndices
            .sorted()
            .compactMap { index in
                guard let content = chapterContentProvider(index) else { return nil }
                return (index: index, content: content)
            }
        let chaptersSnapshot = chapters
        
        // 取消上一次搜索
        searchTask?.cancel()
        
        // 在后台并发执行全文检索（原生 Swift 6.3 `@concurrent`，完整继承结构化取消）
        searchTask = Task(priority: .userInitiated) {
            let finalResults = await Self.searchChaptersConcurrent(
                keyword: keyword,
                contentsSnapshot: contentsSnapshot,
                chaptersSnapshot: chaptersSnapshot
            )
            guard !Task.isCancelled, searchText == keyword else { return }
            searchResults = finalResults
            isSearching = false
        }
    }

    @concurrent
    private nonisolated static func searchChaptersConcurrent(
        keyword: String,
        contentsSnapshot: [(index: Int, content: String)],
        chaptersSnapshot: [Chapter]
    ) async -> [SearchResult] {
        var localResults: [SearchResult] = []
        let lowercasedKeyword = keyword.lowercased()

        for item in contentsSnapshot {
            guard !Task.isCancelled else { return localResults }
            let chapterIndex = item.index
            let content = item.content
            let lowercasedContent = content.lowercased()
            var searchRange = lowercasedContent.startIndex..<lowercasedContent.endIndex
            var chapterResultCount = 0

            while let range = lowercasedContent.range(of: lowercasedKeyword, range: searchRange) {
                let position = lowercasedContent.distance(from: lowercasedContent.startIndex, to: range.lowerBound)

                let contextStart = content.index(range.lowerBound, offsetBy: -30, limitedBy: content.startIndex) ?? content.startIndex
                let contextEnd = content.index(range.upperBound, offsetBy: 30, limitedBy: content.endIndex) ?? content.endIndex
                var matchText = String(content[contextStart..<contextEnd])

                matchText = matchText.replacingOccurrences(of: "\n", with: " ")
                if contextStart != content.startIndex {
                    matchText = "..." + matchText
                }
                if contextEnd != content.endIndex {
                    matchText = matchText + "..."
                }

                let chapterName = chapterIndex < chaptersSnapshot.count ? chaptersSnapshot[chapterIndex].name : "第\(chapterIndex + 1)章"

                localResults.append(SearchResult(
                    chapterIndex: chapterIndex,
                    chapterName: chapterName,
                    matchText: matchText,
                    position: position
                ))

                chapterResultCount += 1
                searchRange = range.upperBound..<lowercasedContent.endIndex

                if chapterResultCount >= 5 {
                    break
                }
            }
        }
        return localResults
    }
}
