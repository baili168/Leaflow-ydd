import SwiftUI

/// 独立换封面视图：1:1 复用上游 `ChangeCoverViewModel` `Flow.mapParallelSafe` 流式搜索可用封面
struct ChangeCoverView: View {
    let book: Book
    let onCoverSelected: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var isSearching = false
    @State private var coverResults: [CoverOption] = []
    @State private var searchedCount = 0
    @State private var totalCount = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var activeRunID = UUID()
    @State private var seenCoverUrls: Set<String> = []

    @ObservedObject private var sourceService = SourceService.shared
    @ObservedObject private var settings = ReadingSettings.shared

    struct CoverOption: Identifiable, Equatable {
        let id: String
        let coverUrl: String
        let sourceName: String
        let bookSourceUrl: String?
        let matchedBook: Book?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id
        }
    }

    var body: some View {
        LFNavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if isSearching || !coverResults.isEmpty {
                        progressHeader
                    }

                    if coverResults.isEmpty && !isSearching {
                        LFContentUnavailableView(
                            "暂无封面",
                            systemImage: "photo",
                            description: Text("未找到可用封面，可点击刷新重试")
                        )
                        .padding(.top, 60)
                    } else {
                        coverGrid
                    }
                }
                .padding(16)
            }
            .navigationTitle("换封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        seenCoverUrls.removeAll()
                        coverResults.removeAll()
                        searchedCount = 0
                        totalCount = 0
                        stopCurrentSearch()
                        Task { await searchCovers() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isSearching ? .tertiary : .secondary)
                    }
                    .disabled(isSearching)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isSearching {
                        Button {
                            stopCurrentSearch()
                        } label: {
                            Image(systemName: "stop.circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.red)
                        }
                    } else {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .appThemeText(.secondary)
                        }
                    }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
        .lfPresentationDragIndicator(.visible)
        .modifier(GlobalJSToastModifier())
        .task {
            await searchCovers()
        }
        .onDisappear {
            stopCurrentSearch()
            coverResults.removeAll()
            seenCoverUrls.removeAll()
            Task(priority: .utility) {
                await BlockingIOExecutor.run {
                    PlatformHTTP.clearSearchCaches()
                }
            }
        }
    }

    // MARK: - 进度头

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isSearching {
                    ProgressView()
                        .scaleEffect(0.65)
                        .frame(width: 14, height: 14)
                }
                Text(isSearching
                     ? "已找到 \(coverResults.count) 个封面，搜索中…"
                     : "共 \(coverResults.count) 个封面")
                    .font(.themed(.footnote))
                    .appThemeText(.secondary)
                Spacer()
                if totalCount > 0 {
                    Text("\(searchedCount)/\(totalCount)")
                        .font(.themed(.caption2))
                        .appThemeText(.tertiary)
                        .monospacedDigit()
                }
            }
            if isSearching {
                ProgressView(value: Double(searchedCount), total: Double(max(totalCount, 1)))
                    .progressViewStyle(.linear)
            }
        }
    }

    // MARK: - 封面网格

    private var coverGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]

        return LazyVGrid(columns: columns, spacing: 16) {
            if let currentCover = book.effectiveCoverUrl, !currentCover.isEmpty {
                coverCell(
                    coverUrl: currentCover,
                    coverBook: book,
                    sourceName: "当前封面",
                    isCurrent: true
                )
            }

            ForEach(coverResults) { option in
                coverCell(
                    coverUrl: option.coverUrl,
                    coverBook: option.matchedBook,
                    sourceName: option.sourceName,
                    isCurrent: false
                )
                .onTapGesture {
                    stopCurrentSearch()
                    onCoverSelected(option.coverUrl)
                    dismiss()
                }
            }
        }
    }

    private func coverCell(coverUrl: String, coverBook: Book?, sourceName: String, isCurrent: Bool) -> some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Rectangle()
                    .fill(Color(.systemGray6))
                    .aspectRatio(3/4, contentMode: .fit)
                    .overlay {
                        CachedAsyncImage(url: coverUrl, book: coverBook)
                            .scaledToFill()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 1)

                if isCurrent {
                    Text("当前")
                        .font(.themed(.caption2))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(4)
                        .padding(4)
                }
            }

            Text(sourceName)
                .font(.themed(.caption2))
                .appThemeText(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - 上游 JVM Flow.mapParallelSafe 流式换封面

    private func stopCurrentSearch() {
        activeRunID = UUID()
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    private func searchCovers() async {
        if sourceService.bookSources.isEmpty {
            await sourceService.fetchBookSources()
        }
        let sources = sourceService.bookSources
            .filter(SearchViewModel.isSearchableSource)
            .sorted { ($0.customOrder ?? 0) < ($1.customOrder ?? 0) }

        let runID = UUID()
        activeRunID = runID
        searchedCount = 0
        totalCount = sources.count
        isSearching = !sources.isEmpty
        guard !sources.isEmpty else { return }

        let sourceLookup = Dictionary(
            sources.map { ($0.bookSourceUrl, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let targetName = book.bookname
        let targetAuthor = book.author
        let currentCoverUrl = book.effectiveCoverUrl
        let threadCount = min(max(settings.threadCount, 1), 16)
        let timeout = settings.parsingTimeout

        struct CoalescedCoverEntry: Sendable {
            let book: Book
            let originName: String
        }
        struct CoalescedCoverFrame: Sendable {
            let searchedCount: Int
            let totalCount: Int
            let isFinal: Bool
            var entries: [CoalescedCoverEntry]
        }

        let coalescer = MainActorCoalescer<CoalescedCoverFrame>(
            minInterval: .milliseconds(120),
            merge: { prev, next in
                CoalescedCoverFrame(
                    searchedCount: max(prev.searchedCount, next.searchedCount),
                    totalCount: max(prev.totalCount, next.totalCount),
                    isFinal: prev.isFinal || next.isFinal,
                    entries: prev.entries + next.entries
                )
            },
            apply: { frame in
                guard activeRunID == runID else { return }
                searchedCount = frame.searchedCount
                totalCount = max(totalCount, frame.totalCount)
                for entry in frame.entries {
                    let matchedBook = entry.book
                    guard let cover = matchedBook.coverUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !cover.isEmpty,
                          cover != currentCoverUrl,
                          seenCoverUrls.insert(cover).inserted else { continue }
                    let sourceName = matchedBook.bookSourceUrl.flatMap { sourceLookup[$0]?.bookSourceName }
                        ?? (entry.originName.isEmpty ? nil : entry.originName)
                        ?? "未知配置"
                    coverResults.append(CoverOption(
                        id: cover,
                        coverUrl: cover,
                        sourceName: sourceName,
                        bookSourceUrl: matchedBook.bookSourceUrl,
                        matchedBook: matchedBook
                    ))
                }
            }
        )

        let onEvent: @Sendable (LegadoChangeCoverEvent) -> Void = { event in
            let entries = event.books.map { wire in
                CoalescedCoverEntry(book: wire.toBook(sourceLookup: sourceLookup), originName: wire.originName)
            }
            coalescer.submit(
                CoalescedCoverFrame(
                    searchedCount: event.searchedCount,
                    totalCount: event.totalCount,
                    isFinal: event.isFinal,
                    entries: entries
                ),
                immediate: event.isFinal
            )
        }

        let task = Task(priority: .userInitiated) {
            defer {
                Task { @MainActor in
                    coalescer.flushNowOnMainActor()
                    coalescer.reset()
                    if activeRunID == runID {
                        isSearching = false
                        searchTask = nil
                    }
                }
            }
            _ = try? await LegadoIO.runBatch(lane: .search, timeout: nil) {
                try LegadoWebBookClient.searchChangeCovers(
                    name: targetName,
                    author: targetAuthor,
                    sources: sources,
                    threadCount: threadCount,
                    timeout: timeout,
                    onEvent: onEvent
                )
            }
        }
        searchTask = task
        await task.value
    }
}
