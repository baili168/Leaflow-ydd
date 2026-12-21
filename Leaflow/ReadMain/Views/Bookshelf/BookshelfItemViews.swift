import SwiftUI

struct BookshelfListCardLayout {
    let cardHeight: CGFloat

    init(cardHeight: CGFloat) {
        self.cardHeight = BookshelfListCardSizing.clampedHeight(cardHeight)
    }

    var coverHeight: CGFloat { cardHeight - 20 }
    var coverWidth: CGFloat { coverHeight * 95 / 126 }

    var hidesTags: Bool { cardHeight < 118 }
    var usesCompactChapterDetails: Bool { cardHeight >= 118 && cardHeight < 140 }

    var titleLineLimit: Int {
        cardHeight < 140 ? 1 : 2
    }

    var progressBottomSpacing: CGFloat {
        let range = BookshelfListCardSizing.heightRange
        let progress = (cardHeight - range.lowerBound) / (range.upperBound - range.lowerBound)
        return 2 + progress * 6
    }
}

// MARK: - 标签徽章

struct BookTagBadge: View {
    let text: String

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeManager = AppThemeManager.shared

    var body: some View {
        Text(text)
            .font(.themed(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .glassChipStyle(isSelected: false, textColor: resolvedTextColor)
    }

    private var resolvedTextColor: Color {
        let effectiveScheme = themeManager.effectiveColorScheme(for: colorScheme)
        switch themeManager.currentTheme.bookshelfTagTextColorMode {
        case .colorful:
            return Self.colorfulTextColor(for: text, colorScheme: effectiveScheme)
        case .text:
            return themeManager.textColor(.primary, for: effectiveScheme)
        case .custom:
            return Color(hex: themeManager.currentTheme.bookshelfTagCustomTextColorHex)
        }
    }

    private static func colorfulTextColor(for text: String, colorScheme: ColorScheme) -> Color {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }

        // Finalize the stable hash before mapping it into the continuous color space.
        hash ^= hash >> 30
        hash &*= 0xBF58_476D_1CE4_E5B9
        hash ^= hash >> 27
        hash &*= 0x94D0_49BB_1331_11EB
        hash ^= hash >> 31

        let hue = Double(hash) / Double(UInt64.max)
        let saturationSeed = Double((hash >> 32) & 0xFFFF) / Double(UInt16.max)
        let saturation = 0.62 + saturationSeed * 0.22
        let brightness = colorScheme == .dark ? 0.96 : 0.62
        return Color(hue: hue, saturation: saturation, brightness: brightness)
    }
}

/// 书架卡片使用的完整标签列表。
struct BookMetadataTagRow: View {
    var metadata = BookTagMetadata(kind: nil, wordCount: nil)
    let categoryTag: String
    var showsPinned = false
    var groupName: String? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassBatchContainer(spacing: 5) {
                LazyHStack(spacing: 5) {
                    BookTagBadge(text: categoryTag)

                    if showsPinned {
                        BookTagBadge(text: "置顶")
                    }

                    if let groupName, !groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        BookTagBadge(text: groupName)
                    }

                    ForEach(metadata.tags.indices, id: \.self) { index in
                        BookTagBadge(text: metadata.tags[index])
                    }
                }
            }
        }
    }
}

/// 详情页使用的多行标签布局，不创建嵌套横向滚动手势。
struct BookMetadataTagWrap: View {
    let metadata: BookTagMetadata

    var body: some View {
        GlassBatchContainer(spacing: 5) {
            if #available(iOS 16.0, *) {
                BookTagFlowLayout(horizontalSpacing: 5, verticalSpacing: 6) {
                    ForEach(metadata.tags.indices, id: \.self) { index in
                        BookTagBadge(text: metadata.tags[index]).lineLimit(1)
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(metadata.tags.indices, id: \.self) { index in
                        BookTagBadge(text: metadata.tags[index]).lineLimit(1)
                    }
                }
            }
        }
    }
}

@available(iOS 16.0, *)
private struct BookTagFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let result = layout(subviews: subviews, maxWidth: proposal.width)
        return CGSize(width: proposal.width ?? result.width, height: result.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = layout(subviews: subviews, maxWidth: bounds.width)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func layout(subviews: Subviews, maxWidth proposedWidth: CGFloat?) -> LayoutResult {
        guard !subviews.isEmpty else { return LayoutResult(frames: [], width: 0, height: 0) }

        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let unconstrainedWidth = idealSizes.reduce(CGFloat.zero) { $0 + $1.width }
            + horizontalSpacing * CGFloat(max(0, subviews.count - 1))
        let maxWidth = max(0, proposedWidth ?? unconstrainedWidth)

        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let itemWidth = min(idealSizes[index].width, maxWidth)
            let itemSize = subview.sizeThatFits(
                ProposedViewSize(width: itemWidth, height: idealSizes[index].height)
            )

            if x > 0, x + itemSize.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }

            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: itemSize))
            x += itemSize.width + horizontalSpacing
            rowHeight = max(rowHeight, itemSize.height)
            usedWidth = max(usedWidth, x - horizontalSpacing)
        }

        return LayoutResult(frames: frames, width: usedWidth, height: y + rowHeight)
    }

    private struct LayoutResult {
        let frames: [CGRect]
        let width: CGFloat
        let height: CGFloat
    }
}

// MARK: - 阅读进度条

struct BookProgressBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.systemGray5).opacity(0.6))

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.7)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(geo.size.width * progress, progress > 0 ? 6 : 0))
            }
        }
        .frame(height: 8)
        .modifier(ProgressBarGlassModifier())
    }
}

private struct BookshelfProgressBadgeBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var themeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        let effectiveScheme = themeManager.effectiveColorScheme(for: colorScheme)
        let _ = themeManager.themeVersion
        if themeManager.cardBackground(for: effectiveScheme) != nil {
            content
        } else {
            content.glassEffectCapsuleBackground()
        }
    }
}

private struct BookshelfListCoverCornerModifier: ViewModifier {
    @ObservedObject private var themeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        let _ = themeManager.themeVersion
        let cornerRadius = themeManager.coverCornerRadius()
        content.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// 进度条玻璃效果修饰器
private struct ProgressBarGlassModifier: ViewModifier {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    func body(content: Content) -> some View {
        if AppThemeManager.shared.progressBarsFollowAppearance,
           AppThemeManager.shared.disableGlassEffect {
            content
        } else if AppThemeManager.shared.progressBarsFollowAppearance,
                  AppThemeManager.shared.enableFrostedGlass {
            content
                .background(Capsule().fill(.ultraThinMaterial).opacity(AppThemeManager.shared.frostedGlassOpacity))
        } else {
            content
                .lfGlassEffect(interactive: false, in: .capsule)
        }
    }
}

extension View {
    func bookshelfProgressBadgeBackground() -> some View {
        modifier(BookshelfProgressBadgeBackgroundModifier())
    }

    func bookshelfCoverCornerClip() -> some View {
        modifier(BookshelfListCoverCornerModifier())
    }

    func bookshelfListCoverCornerClip() -> some View {
        bookshelfCoverCornerClip()
    }

    func bookshelfListProgressOverlay(progress: Double, leadingInset: CGFloat) -> some View {
        overlay {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        Spacer()
                            .frame(width: leadingInset)
                        BookProgressBar(progress: progress)
                            .frame(width: max(0, proxy.size.width - leadingInset - 10), height: 8)
                        Spacer()
                            .frame(width: 10)
                    }
                    .padding(.bottom, 10)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 分组按钮

struct GroupButton: View {
    let name: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(name)
                .font(.themed(.subheadline))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(isSelected ? Color.accentColor : Color(.systemGray5))
                .foregroundColor(isSelected ? .white : .primary)
                .cornerRadius(16)
        }
    }
}

// MARK: - 网络书籍操作修饰器（长按弹出半屏操作面板）

/// 提取网络书籍共享的长按操作逻辑，消除 BookGridItem / BookCardItem 间的重复代码
private struct NetworkBookActionsModifier: ViewModifier {
    let book: Book
    let onDelete: () -> Void
    let onOpenReader: (Book) -> Void

    @State private var showActionSheet = false
    @State private var pendingReaderBook: Book?

    func body(content: Content) -> some View {
        content
            .onLongPressGesture(minimumDuration: 0.5) {
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.impactOccurred()
                showActionSheet = true
            }
            .sheet(isPresented: $showActionSheet) {
                BookActionSheetView(
                    book: book,
                    onDelete: onDelete,
                    onOpenReader: { selectedBook in
                        pendingReaderBook = selectedBook
                        schedulePendingReaderOpenIfPossible()
                    }
                )
                .lfPresentationDetents([.medium, .large])
                .lfPresentationDragIndicator(.hidden)
            }
            .lfOnChange(of: showActionSheet) { _, _ in
                schedulePendingReaderOpenIfPossible()
            }
            .lfOnChange(of: pendingReaderBook?.id) { _, _ in
                schedulePendingReaderOpenIfPossible()
            }
    }

    private func schedulePendingReaderOpenIfPossible() {
        guard !showActionSheet, let pendingBook = pendingReaderBook else { return }
        pendingReaderBook = nil
        Task { @MainActor in
            try? await RuntimeSleep.sleep(for: .milliseconds(80))
            onOpenReader(pendingBook)
        }
    }
}

extension View {
    func networkBookActions(book: Book, onDelete: @escaping () -> Void, onOpenReader: @escaping (Book) -> Void) -> some View {
        modifier(NetworkBookActionsModifier(book: book, onDelete: onDelete, onOpenReader: onOpenReader))
    }
}

// MARK: - 网络书籍网格项

struct BookGridItem: View {
    let book: Book
    let defaultCoverVariant: Int?
    let isSelected: Bool
    let isEditing: Bool
    let onDelete: () -> Void
    let onOpenReader: (Book) -> Void
    let onTap: () -> Void

    /// 异步加载后的缓存（仅在预加载未命中时使用）
    @State private var asyncChapterCount: Int?
    @EnvironmentObject private var chapterCache: ChapterCacheService
    @EnvironmentObject private var bookService: BookService

    /// 优先同步缓存，回退到异步加载结果
    private var cachedChapterCount: Int {
        if let count = asyncChapterCount { return count }
        return chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey)?.count ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            // 封面
            ZStack(alignment: .topTrailing) {
                Rectangle()
                    .fill(Color.clear)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(3/4, contentMode: .fit)
                    .overlay {
                        CachedAsyncImage(url: book.effectiveCoverUrl, book: book, defaultCoverVariant: defaultCoverVariant)
                            .scaledToFill()
                    }
                    .bookshelfCoverCornerClip()

                VStack {
                    if isEditing {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundColor(isSelected ? .blue : .white)
                            .shadow(radius: 2)
                            .padding(5)
                    }
                    Spacer()
                    HStack {
                        if book.displayFormat == "AUDIO" {
                            Image(systemName: "headphones")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.purple.opacity(0.8), in: Circle())
                        }
                        Spacer()
                        if bookService.isPinned(book.id) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.orange.opacity(0.8), in: Circle())
                        }
                    }
                    .padding(5)
                }
            }

            // 信息区
            VStack(alignment: .leading, spacing: 4) {
                Text(book.bookname)
                    .font(.themed(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .appThemeText(.primary)

                Text(book.author.flatMap { $0.isEmpty ? nil : $0 } ?? "未知")
                    .font(.themed(size: 12))
                    .lineLimit(1)
                    .appThemeText(.secondary)

                BookProgressBar(progress: gridProgress)
                    .frame(height: 5)
            }
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isEditing { onTap() } else { onOpenReader(book) }
        }
        .networkBookActions(book: book, onDelete: onDelete, onOpenReader: onOpenReader)
        .task {
            // 预加载已命中则跳过异步读取
            guard chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey) == nil else { return }
            if let summary = await chapterCache.getChapterSummary(bookUrl: book.chapterCacheKey) {
                asyncChapterCount = summary.count
            }
        }
    }

    private var gridProgress: Double {
        guard let idx = book.durChapterIndex, idx >= 0, cachedChapterCount > 0 else { return 0 }
        return min(Double(idx + 1) / Double(cachedChapterCount), 1.0)
    }
}

// MARK: - 网络书籍卡片项（列表模式）

struct BookCardItem: View {
    let book: Book
    let defaultCoverVariant: Int?
    let isSelected: Bool
    let isEditing: Bool
    var reservesDetailRowSpace: Bool = false
    var listCardHeight: CGFloat = BookshelfListCardSizing.defaultHeight
    var showsTags: Bool = true
    let onDelete: () -> Void
    let onOpenReader: (Book) -> Void
    let onTap: () -> Void

    /// 异步加载后的缓存（仅在预加载未命中时使用）
    @State private var asyncChapterCount: Int?
    @State private var asyncLatestChapter: String?
    @EnvironmentObject private var chapterCache: ChapterCacheService
    @EnvironmentObject private var bookService: BookService

    /// 优先同步缓存，回退到异步加载结果
    private var cachedChapterCount: Int {
        if let count = asyncChapterCount { return count }
        return chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey)?.count ?? 0
    }

    private var cachedLatestChapter: String? {
        if let chapter = asyncLatestChapter { return chapter }
        return chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey)?.lastChapterName
    }

    private var listCardLayout: BookshelfListCardLayout {
        BookshelfListCardLayout(cardHeight: listCardHeight)
    }

    private var displaysTags: Bool {
        showsTags && !listCardLayout.hidesTags
    }

    private var categoryTag: String {
        switch book.displayFormat {
        case "MANGA": "漫画"
        case "AUDIO": "听书"
        default: "在线"
        }
    }

    var body: some View {
        cardContent
            .contentShape(Rectangle())
            .onTapGesture {
                if isEditing { onTap() } else { onOpenReader(book) }
            }
            .networkBookActions(book: book, onDelete: onDelete, onOpenReader: onOpenReader)
        .task {
            // 预加载已命中则跳过异步读取
            guard chapterCache.getCachedSummary(bookUrl: book.chapterCacheKey) == nil else { return }
            if let summary = await chapterCache.getChapterSummary(bookUrl: book.chapterCacheKey) {
                asyncChapterCount = summary.count
                asyncLatestChapter = summary.lastChapterName
            }
        }
    }

    // MARK: - 卡片内容

    private var cardContent: some View {
        HStack(alignment: .top, spacing: 10) {
            if isEditing {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundColor(isSelected ? .accentColor : .gray)
            }

            // 封面
            Rectangle()
                .fill(Color.clear)
                .frame(width: coverWidth, height: coverHeight)
                .overlay {
                    CachedAsyncImage(url: book.effectiveCoverUrl, book: book, defaultCoverVariant: defaultCoverVariant)
                        .scaledToFill()
                }
                .bookshelfListCoverCornerClip()
                .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)

            // 信息区
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Text(book.bookname)
                        .font(.themed(size: 15, weight: .bold))
                        .lineLimit(reservesDetailRowSpace ? listCardLayout.titleLineLimit : 2)
                        .appThemeText(.primary)

                    Spacer(minLength: 4)

                    Text(accurateProgressText)
                        .font(.themed(size: 11, weight: .bold))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .bookshelfProgressBadgeBackground()
                }

                Text(book.author.flatMap { $0.isEmpty ? nil : $0 } ?? "未知")
                    .font(.themed(size: 12))
                    .appThemeText(.secondary)
                    .lineLimit(1)

                chapterDetails

                Spacer(minLength: 0)

                if displaysTags {
                    // 类型在最前，其余元数据沿用详情页的 Legado 标签顺序。
                    BookMetadataTagRow(
                        metadata: BookTagMetadata(book: book),
                        categoryTag: categoryTag,
                        showsPinned: bookService.isPinned(book.id),
                        groupName: book.group
                    )
                }

                Color.clear
                    .frame(height: reservesDetailRowSpace ? listCardLayout.progressBottomSpacing : 8)
                    .padding(.top, 2)
            }
            .frame(height: reservesDetailRowSpace ? listCardLayout.coverHeight : nil, alignment: .top)
        }
        .padding(10)
        .frame(height: reservesDetailRowSpace ? listCardLayout.cardHeight : nil, alignment: .top)
        .glassListCardStyle()
        .bookshelfListProgressOverlay(progress: accurateProgress, leadingInset: progressLeadingInset)
        .contentShape(Rectangle())
    }

    private func chapterInfoRow(systemImage: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 9))
            Text(text)
                .lineLimit(1)
        }
        .font(.themed(size: 11))
        .appThemeText(.secondary)
    }

    @ViewBuilder
    private var chapterDetails: some View {
        if reservesDetailRowSpace && listCardLayout.usesCompactChapterDetails {
            if let chapterTitle = book.durChapterTitle, !chapterTitle.isEmpty {
                chapterInfoRow(systemImage: "bookmark.fill", text: chapterTitle)
            } else if let latestChapter = cachedLatestChapter, !latestChapter.isEmpty {
                chapterInfoRow(systemImage: "arrow.up.circle.fill", text: latestChapter)
            } else {
                chapterInfoRow(systemImage: "bookmark.fill", text: "阅读章节")
                    .hidden()
            }
        } else {
            if let chapterTitle = book.durChapterTitle, !chapterTitle.isEmpty {
                chapterInfoRow(systemImage: "bookmark.fill", text: chapterTitle)
            } else if reservesDetailRowSpace {
                chapterInfoRow(systemImage: "bookmark.fill", text: "阅读章节")
                    .hidden()
            }

            if let latestChapter = cachedLatestChapter, !latestChapter.isEmpty,
               latestChapter != book.durChapterTitle {
                chapterInfoRow(systemImage: "arrow.up.circle.fill", text: latestChapter)
            } else if reservesDetailRowSpace {
                chapterInfoRow(systemImage: "arrow.up.circle.fill", text: "最新章节")
                    .hidden()
            }
        }
    }

    private var coverWidth: CGFloat {
        reservesDetailRowSpace ? listCardLayout.coverWidth : 80
    }

    private var coverHeight: CGFloat {
        reservesDetailRowSpace ? listCardLayout.coverHeight : 106
    }

    private var progressLeadingInset: CGFloat {
        10 + coverWidth + 10 + (isEditing ? 30 : 0)
    }

    private var accurateProgress: Double {
        guard let idx = book.durChapterIndex, idx >= 0, cachedChapterCount > 0 else { return 0 }
        return min(Double(idx + 1) / Double(cachedChapterCount), 1.0)
    }

    private var accurateProgressText: String {
        guard let idx = book.durChapterIndex, idx >= 0, cachedChapterCount > 0 else { return "0%" }
        let percent = Int(min(Double(idx + 1) / Double(cachedChapterCount) * 100, 100))
        return "\(percent)%"
    }

}

// MARK: - 分组选择器

struct GroupPickerView: View {
    let bookIds: [String]
    var localBookIds: [String] = []
    let onDone: () -> Void
    @EnvironmentObject private var bookService: BookService
    @EnvironmentObject private var localBookService: LocalBookService
    @State private var newGroupName = ""
    @State private var showNewGroup = false

    var body: some View {
        LFNavigationStack {
            List {
                if ProcessInfo.processInfo.environment["LEAFLOW_UI_DIAGNOSTICS"] == "1" {
                    HStack {
                        TextField("分组名称", text: $newGroupName)
                            .accessibilityIdentifier("bookshelf.groupPicker.testName")
                        Button("创建") {
                            createGroupFromVisibleControl()
                        }
                        .accessibilityIdentifier("bookshelf.groupPicker.testCreate")
                        .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                Button {
                    applyGroup(nil)
                } label: {
                    Label("默认（无分组）", systemImage: "tray")
                }

                ForEach(bookService.groups) { group in
                    Button {
                        applyGroup(group.name)
                    } label: {
                        Label(group.name, systemImage: "folder")
                    }
                    .accessibilityIdentifier("bookshelf.group.\(group.name)")
                }
            }
            .navigationTitle("移动到分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onDone() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showNewGroup = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityIdentifier("bookshelf.groupPicker.addGroup")
                }
            }
            .settingsTextInputAlert("新建分组", isPresented: $showNewGroup, text: $newGroupName,
                                    placeholder: "分组名称", confirmTitle: "创建", onConfirm: {
                    let name = newGroupName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    _ = bookService.addGroup(name: name)
                    applyGroup(name)
                    newGroupName = ""
                }, onCancel: { newGroupName = "" })
        }
        .lfPresentationDetents([.medium])
    }

    private func applyGroup(_ groupName: String?) {
        for id in bookIds {
            bookService.setBookGroup(bookId: id, groupName: groupName)
        }
        for id in localBookIds {
            localBookService.setBookGroup(bookId: id, groupName: groupName)
        }
        onDone()
    }

    private func createGroupFromVisibleControl() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        _ = bookService.addGroup(name: name)
        applyGroup(name)
        newGroupName = ""
    }
}
