import SwiftUI

// MARK: - View + searchableIfReady

extension View {
    @ViewBuilder
    func searchableIfReady(_ ready: Bool, text: Binding<String>, prompt: String) -> some View {
        if ready {
            self.searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else {
            self
        }
    }
}

// MARK: - 搜索进度条
struct SearchProgressBar: View {
    let progress: Double
    let message: String
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(.accentColor)

            HStack {
                Text(message)
                    .font(.themed(.caption))
                    .appThemeText(.secondary)
                    .lineLimit(1)

                Spacer()

                Button(action: onStop) {
                    Text("停止")
                        .font(.themed(.caption).weight(.medium))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

// MARK: - 搜索历史标签流式布局
struct SearchHistoryFlowView: View {
    let keywords: [String]
    let onTap: (String) -> Void
    let onDelete: (String) -> Void
    let onClearAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("搜索历史", systemImage: "clock.arrow.circlepath")
                    .font(.themed(.subheadline).weight(.medium))
                    .appThemeText(.secondary)
                Spacer()
                Button(action: onClearAll) {
                    Text("清空")
                        .font(.themed(.subheadline))
                        .foregroundStyle(.blue)
                }
            }

            if #available(iOS 16.0, *) {
                FlowLayout(spacing: 8) { historyChips }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), alignment: .leading)], spacing: 8) { historyChips }
            }
        }
        .padding(16)
    }

    private var historyChips: some View {
        ForEach(keywords, id: \.self) { keyword in
            HistoryChip(keyword: keyword, onTap: { onTap(keyword) }, onDelete: { onDelete(keyword) })
        }
    }
}

// MARK: - 历史关键词胶囊
private struct HistoryChip: View {
    let keyword: String
    let onTap: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Text(keyword)
                    .font(.themed(.subheadline))
                    .appThemeText(.primary)
                    .lineLimit(1)

                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .appThemeText(.tertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassChipStyle(isSelected: false)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 搜索结果列表（Equatable 视图，进度更新时跳过列表 diff）
struct SearchResultListContent: View, Equatable {
    let displaySlice: [SearchResultBook]
    let isSearching: Bool
    let hasMoreLocal: Bool
    let hasMoreRemotePage: Bool
    let nextPageNumber: Int
    let totalFilteredCount: Int
    let onSelect: (SearchResultBook) -> Void
    let onExpandLocal: () -> Void
    let onScrollReachBottom: () -> Void
    let onTapLoadNextPage: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isSearching == rhs.isSearching &&
        lhs.hasMoreLocal == rhs.hasMoreLocal &&
        lhs.hasMoreRemotePage == rhs.hasMoreRemotePage &&
        lhs.nextPageNumber == rhs.nextPageNumber &&
        lhs.totalFilteredCount == rhs.totalFilteredCount &&
        lhs.displaySlice == rhs.displaySlice
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(displaySlice) { book in
                    SearchResultCard(book: book) { onSelect(book) }
                        .onAppear {
                            // 仅做本地内存切片展开，绝不从卡片 onAppear 触发远端翻页
                            if hasMoreLocal,
                               let idx = displaySlice.firstIndex(where: { $0.id == book.id }),
                               idx >= displaySlice.count - 3 {
                                onExpandLocal()
                            }
                        }
                }

                if hasMoreLocal {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .id("local-more-footer")
                        .onAppear { onExpandLocal() }
                } else if hasMoreRemotePage {
                    Button(action: onTapLoadNextPage) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 14, weight: .medium))
                            Text("加载第 \(nextPageNumber) 页")
                                .font(.themed(.subheadline).weight(.medium))
                        }
                        .foregroundStyle(.blue)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                    // 固定 id：避免 isSearching / count 变化时 SwiftUI 重建节点反复触发 onAppear 造成无限下一页
                    .id("remote-page-footer")
                    .onAppear { onScrollReachBottom() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

// MARK: - 搜索结果卡片（Equatable 跳过未变化卡片的 body 重算）
struct SearchResultCard: View, Equatable {
    @EnvironmentObject private var sourceService: SourceService

    let book: SearchResultBook
    let onTap: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.book == rhs.book
    }

    private var singleSourceName: String? {
        guard book.sourceCount == 1,
              let source = book.sources.first,
              let sourceUrl = source.bookSourceUrl else { return nil }

        return sourceService.getSource(byUrl: sourceUrl)?.bookSourceName
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                CachedAsyncImage(url: book.displayCoverUrl, book: book.displayCoverBook)
                    .aspectRatio(3/4, contentMode: .fill)
                    .frame(width: 65, height: 87)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text(book.bookname)
                        .font(.themed(.body).weight(.semibold))
                        .appThemeText(.primary)
                        .lineLimit(1)

                    if let author = book.displayAuthor, !author.isEmpty {
                        Label(author, systemImage: "person")
                            .font(.themed(.subheadline))
                            .appThemeText(.secondary)
                            .lineLimit(1)
                    }

                    if let lastChapter = book.displayLastChapter, !lastChapter.isEmpty {
                        Text(lastChapter)
                            .font(.themed(.caption))
                            .appThemeText(.tertiary)
                            .lineLimit(1)
                    }

                    let metadataTags = BookTagMetadata(kind: book.displayKind, wordCount: book.displayWordCount).tags
                    if !metadataTags.isEmpty {
                        Text(metadataTags.prefix(3).joined(separator: " · "))
                            .font(.themed(.caption2))
                            .appThemeText(.tertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    if let sourceName = singleSourceName, !sourceName.isEmpty {
                        Text(sourceName)
                            .font(.themed(size: 11, weight: .medium))
                            .appThemeText(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.secondary.opacity(0.12))
                            .clipShape(Capsule())
                            .lineLimit(1)
                    } else {
                        Text("\(book.sourceCount) 个配置")
                            .font(.themed(size: 11, weight: .medium))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.themed(.caption).weight(.semibold))
                    .appThemeText(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassListCardStyle()
            .appThemeContentCardHitShape()
        }
        .buttonStyle(.plain)
        // iOS 15 sometimes exposes the card's descendants but drops the
        // identifier attached to the Button itself. Collapse the content into
        // one accessible control so XCTest can invoke the real card action.
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("search.result." + book.bookname)
    }
}
