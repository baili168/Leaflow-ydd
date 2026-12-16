import SwiftUI

/// 章节目录列表 — 网络书 / 本地书通用
struct ReaderChapterListView<C: ReadableChapter>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appThemeColorSchemeOverride) private var colorSchemeOverride
    @ObservedObject private var themeManager = AppThemeManager.shared
    
    let chapters: [C]
    let currentIndex: Int
    let loadedIndices: Set<Int>?
    let onSelect: (Int) -> Void
    let onRefresh: (() -> Void)?
    let bookName: String
    
    @State private var searchText = ""
    @State private var hasScrolled = false
    @State private var isScrolledToBottom = false
    
    init(
        chapters: [C],
        currentIndex: Int,
        loadedIndices: Set<Int>? = nil,
        bookName: String = "",
        onRefresh: (() -> Void)? = nil,
        onSelect: @escaping (Int) -> Void
    ) {
        self.chapters = chapters
        self.currentIndex = currentIndex
        self.loadedIndices = loadedIndices
        self.bookName = bookName
        self.onRefresh = onRefresh
        self.onSelect = onSelect
    }

    private var displayChapters: [C] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return chapters }
        return chapters.filter { $0.displayTitle.localizedCaseInsensitiveContains(keyword) }
    }

    private var themeColorScheme: ColorScheme {
        colorSchemeOverride ?? themeManager.effectiveColorScheme(for: colorScheme)
    }
    
    // MARK: - Body
    
    var body: some View {
        LFNavigationStack {
            ScrollViewReader { proxy in
                List {
                    chapterSection
                }
                .listStyle(.plain)
                .lfScrollContentBackground(.hidden)
                .lfScrollDismissesKeyboard(.interactively)
                .onAppear { scrollToCurrent(proxy) }
                .navigationTitle(bookName.isEmpty ? "目录" : bookName)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $searchText,
                    placement: .toolbar,
                    prompt: "搜索章节"
                )
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        leadingButtons(proxy: proxy)
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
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
        .lfPresentationContentInteraction(.scrolls)
    }
    
    // MARK: - 工具栏按钮组

    @ViewBuilder
    private func leadingButtons(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 0) {
            scrollToggleButton(proxy: proxy)
            if onRefresh != nil {
                Divider().frame(height: 16)
                refreshButton
            }
        }
        .lfGlassEffect(in: .capsule)
    }

    private func scrollToggleButton(proxy: ScrollViewProxy) -> some View {
        Button {
            if isScrolledToBottom {
                scrollToCurrent(proxy)
                isScrolledToBottom = false
            } else {
                scrollToBottom(proxy)
                isScrolledToBottom = true
            }
        } label: {
            Image(systemName: isScrolledToBottom ? "location" : "arrow.down.to.line")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isScrolledToBottom ? Color.accentColor : .secondary)
                .frame(width: 40, height: 32)
                .lfSymbolReplaceTransition()
        }
    }

    private var refreshButton: some View {
        Button {
            onRefresh?()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 15, weight: .medium))
                .appThemeText(.secondary)
                .frame(width: 40, height: 32)
        }
    }
    
    // MARK: - 章节 Section
    
    private var chapterSection: some View {
        Section {
            if displayChapters.isEmpty && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                LFContentUnavailableView.search(text: searchText)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(displayChapters) { chapter in
                    let isCurrent = chapter.id == currentIndex
                    let isLoaded = chapter.isVolume || (loadedIndices?.contains(chapter.id) ?? true)
                    let primaryTextColor = themeManager.primaryTextColor(for: themeColorScheme)
                    let secondaryTextColor = themeManager.secondaryTextColor(for: themeColorScheme)
                    
                    Button {
                        onSelect(chapter.id)
                        dismiss()
                    } label: {
                        HStack(alignment: .center, spacing: 10) {
                            if loadedIndices != nil && !isLoaded {
                                Image(systemName: "icloud.and.arrow.down")
                                    .font(.caption2)
                                    .appThemeText(.tertiary)
                            }

                            VStack(alignment: .leading, spacing: chapter.displaySubtitle == nil ? 0 : 4) {
                                HStack(spacing: 6) {
                                    if chapter.showsLockedIndicator {
                                        Image(systemName: "lock.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }

                                    Text(chapter.displayTitle)
                                        .font(isCurrent || chapter.isVolume ? .readerUI(.body).weight(.semibold) : .readerUI(.body))
                                        .foregroundStyle(isCurrent ? Color.accentColor : primaryTextColor)
                                        .lineLimit(1)
                                }

                                if let subtitle = chapter.displaySubtitle {
                                    Text(subtitle)
                                        .font(.readerUI(.caption))
                                        .foregroundStyle(isCurrent ? Color.accentColor.opacity(0.72) : secondaryTextColor)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .listRowBackground(
                        isCurrent
                            ? Color.accentColor.opacity(colorScheme == .dark ? 0.12 : 0.06)
                            : (chapter.isVolume ? primaryTextColor.opacity(0.05) : Color.clear)
                    )
                    .id(chapter.id)
                }
            }
        }
    }
    
    // MARK: - Helpers
    
    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(.easeOut(duration: 0.3)) {
                proxy.scrollTo(currentIndex, anchor: .center)
            }
            hasScrolled = true
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard let lastChapter = displayChapters.last else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.3)) {
                proxy.scrollTo(lastChapter.id, anchor: .bottom)
            }
        }
    }
}
