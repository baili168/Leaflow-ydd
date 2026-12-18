import SwiftUI

/// 书签列表视图 — 展示当前书籍的所有书签，支持跳转和删除
struct BookmarkListView: View {
    @Environment(\.dismiss) private var dismiss

    let bookKey: String
    let chapters: [any ReadableChapter]
    let onSelect: (Int) -> Void

    @State private var bookmarks: [Bookmark] = []

    var body: some View {
        LFNavigationStack {
            Group {
                if bookmarks.isEmpty {
                    LFContentUnavailableView(
                        "暂无书签",
                        systemImage: "bookmark",
                        description: Text("在阅读时点击右上角菜单「添加书签」来收藏当前位置")
                    )
                } else {
                    List {
                        ForEach(bookmarks) { bookmark in
                            Button {
                                onSelect(bookmark.chapterIndex)
                            } label: {
                                bookmarkRow(bookmark)
                            }
                            .tint(.primary)
                        }
                        .onDelete(perform: deleteBookmarks)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .appThemeText(.secondary)
                    }
                    .accessibilityLabel("关闭书签")
                    .accessibilityIdentifier("reader.bookmarks.close")
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if !bookmarks.isEmpty {
                        EditButton()
                    }
                }
            }
        }
        .lfPresentationDetents([.medium, .large])
        .lfPresentationDragIndicator(.visible)
        .onAppear { loadBookmarks() }
    }

    // MARK: - Row

    private func bookmarkRow(_ bookmark: Bookmark) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(bookmark.name)
                .font(.readerUI(.body))
                .lineLimit(1)

            HStack(spacing: 8) {
                if let chapter = chapters[safe: bookmark.chapterIndex] {
                    Text(chapter.displayTitle)
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
                if let time = bookmark.createTime {
                    Text(time, style: .date)
                        .font(.readerUI(.caption2))
                        .appThemeText(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Actions

    private func loadBookmarks() {
        bookmarks = BookmarkService.shared.getBookmarks(bookKey: bookKey)
    }

    private func deleteBookmarks(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            let bookmark = bookmarks[index]
            BookmarkService.shared.deleteBookmark(bookKey: bookKey, id: bookmark.id)
        }
        bookmarks.remove(atOffsets: offsets)
    }
}
