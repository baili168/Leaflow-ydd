import SwiftUI

// MARK: - 本地全文搜索

struct LocalFullTextSearchView: View {
    @Environment(\.dismiss) private var dismiss
    
    let chapters: [LocalChapter]
    let loadedChapterIndices: [Int]
    let chapterContentProvider: (Int) -> String?
    @ObservedObject var localBookService: LocalBookService
    let book: LocalBook
    let onSelect: (Int) -> Void
    
    @State private var searchText = ""
    @State private var searchResults: [LocalSearchResult] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var allContents: [Int: String] = [:]
    @State private var isLoadingAll = false
    @State private var loadedCount = 0
    @State private var hasLoadedAllContents = false
    
    struct LocalSearchResult: Identifiable {
        let id = UUID()
        let chapterIndex: Int
        let chapterName: String
        let matchText: String
    }
    
    var body: some View {
        LFNavigationStack {
            VStack(spacing: 0) {
                if isLoadingAll {
                    VStack(spacing: 12) {
                        Spacer()
                        ProgressView(value: Double(loadedCount), total: Double(chapters.count))
                            .padding(.horizontal, 40)
                        Text("正在加载全部章节 (\(loadedCount)/\(chapters.count))...")
                            .font(.readerUI(.subheadline))
                            .appThemeText(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if allContents.isEmpty {
                    LFContentUnavailableView(
                        "暂无内容",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("无法加载章节内容")
                    )
                } else if searchText.isEmpty {
                    LFContentUnavailableView(
                        "全本搜索",
                        systemImage: "magnifyingglass",
                        description: Text("已加载全部 \(allContents.count) 个章节，输入关键词搜索")
                    )
                } else if isSearching {
                    ProgressView("搜索中...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searchResults.isEmpty {
                    LFContentUnavailableView.search(text: searchText)
                } else {
                    List(searchResults) { result in
                        Button(action: {
                            onSelect(result.chapterIndex)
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
                    Button("完成") { dismiss() }
                }
            }
        }
        .task {
            // 先用已缓存的章节快速填充
            if allContents.isEmpty {
                var initialContents: [Int: String] = [:]
                for index in loadedChapterIndices {
                    if let content = chapterContentProvider(index) {
                        initialContents[index] = content
                    }
                }
                allContents = initialContents
                loadedCount = initialContents.count
                hasLoadedAllContents = initialContents.count >= chapters.count
            }
            // 自动加载全部章节（全本搜索）
            await loadAllChapterContentsIfNeeded()
        }
    }
    
    @State private var loadAllContentsTask: Task<Void, Never>?

    private func loadAllChapterContentsIfNeeded() async {
        if hasLoadedAllContents {
            return
        }
        if let existingTask = loadAllContentsTask {
            await existingTask.value
            return
        }

        let missingIndices = chapters.map(\.id).filter { allContents[$0] == nil }
        guard !missingIndices.isEmpty else {
            loadedCount = chapters.count
            hasLoadedAllContents = true
            return
        }

        let task = Task { @MainActor in
            isLoadingAll = true
            defer {
                isLoadingAll = false
                loadAllContentsTask = nil
            }
            var loadedMap: [Int: String] = [:]
            let batchSize = 50
            for batchStart in stride(from: 0, to: missingIndices.count, by: batchSize) {
                if Task.isCancelled { return }
                let batchEnd = min(batchStart + batchSize, missingIndices.count)
                for i in batchStart..<batchEnd {
                    if Task.isCancelled { return }
                    let index = missingIndices[i]
                    if let content = await localBookService.getChapterContentAsync(book: book, chapterIndex: index) {
                        loadedMap[index] = content
                    }
                }
                for (index, content) in loadedMap where allContents[index] == nil {
                    allContents[index] = content
                }
                loadedCount = allContents.count
                if batchEnd < missingIndices.count {
                    await Task.yield()
                }
            }

            loadedCount = allContents.count
            hasLoadedAllContents = allContents.count >= chapters.count
        }
        loadAllContentsTask = task
        await task.value
    }
    
    private func performSearch(keyword: String) {
        guard !keyword.isEmpty, keyword.count >= 2 else {
            searchTask?.cancel()
            searchTask = nil
            isSearching = false
            searchResults = []
            return
        }

        searchTask?.cancel()
        searchTask = Task {
            isSearching = true
            await loadAllChapterContentsIfNeeded()
            guard !Task.isCancelled else { return }

            let contentsSnapshot = allContents
            let chaptersSnapshot = chapters

            let finalResults = await Self.searchLocalChaptersConcurrent(
                keyword: keyword,
                contentsSnapshot: contentsSnapshot,
                chaptersSnapshot: chaptersSnapshot
            )

            guard !Task.isCancelled else { return }
            searchResults = finalResults
            isSearching = false
        }
    }

    @concurrent
    private nonisolated static func searchLocalChaptersConcurrent(
        keyword: String,
        contentsSnapshot: [Int: String],
        chaptersSnapshot: [LocalChapter]
    ) async -> [LocalSearchResult] {
        var localResults: [LocalSearchResult] = []
        let lowercasedKeyword = keyword.lowercased()

        for (chapterIndex, content) in contentsSnapshot.sorted(by: { $0.key < $1.key }) {
            if Task.isCancelled { return localResults }
            let lowercasedContent = content.lowercased()
            var searchRange = lowercasedContent.startIndex..<lowercasedContent.endIndex
            var chapterResultCount = 0

            while let range = lowercasedContent.range(of: lowercasedKeyword, range: searchRange) {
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

                let chapterName: String
                if let ch = chaptersSnapshot.first(where: { $0.id == chapterIndex }) {
                    chapterName = ch.title
                } else {
                    chapterName = "第\(chapterIndex + 1)章"
                }

                localResults.append(LocalSearchResult(
                    chapterIndex: chapterIndex,
                    chapterName: chapterName,
                    matchText: matchText
                ))

                chapterResultCount += 1
                searchRange = range.upperBound..<lowercasedContent.endIndex

                if chapterResultCount >= 5 { break }
            }
        }

        return localResults
    }
}
