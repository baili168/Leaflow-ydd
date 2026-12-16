import SwiftUI

// MARK: - 本地书籍网格项

struct LocalBookGridItem: View {
    let book: LocalBook
    let defaultCoverVariant: Int?
    var isSelected: Bool = false
    var isEditing: Bool = false
    var onTap: (() -> Void)? = nil
    var onOpenReader: (() -> Void)? = nil
    @EnvironmentObject private var localBookService: LocalBookService
    @EnvironmentObject private var bookService: BookService
    @State private var showActionSheet = false

    var body: some View {
        VStack(spacing: 0) {
            // 封面
            ZStack(alignment: .topTrailing) {
                Rectangle()
                    .fill(Color.clear)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(3/4, contentMode: .fit)
                    .overlay {
                        LocalBookCoverImage(
                            bookId: book.id,
                            title: book.title,
                            author: book.author,
                            fileType: book.fileType,
                            defaultCoverVariant: defaultCoverVariant
                        )
                    }
                    .bookshelfCoverCornerClip()

                if isEditing {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundColor(isSelected ? .blue : .white)
                        .shadow(radius: 2)
                        .padding(5)
                }
                if book.isPinned {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.orange.opacity(0.8), in: Circle())
                        }
                        .padding(5)
                    }
                }
            }

            // 信息区
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.themed(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .appThemeText(.primary)

                Text(book.author.flatMap { $0.isEmpty ? nil : $0 } ?? "未知")
                    .font(.themed(size: 12))
                    .lineLimit(1)
                    .appThemeText(.secondary)

                BookProgressBar(progress: book.readingProgress)
                    .frame(height: 5)
            }
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isEditing { onTap?() } else { onOpenReader?() }
        }
        .onLongPressGesture(minimumDuration: 0.5) {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            showActionSheet = true
        }
        .sheet(isPresented: $showActionSheet) {
            LocalBookActionSheetView(book: book) {
                onOpenReader?()
            }
            .lfPresentationDetents([.medium])
            .lfPresentationDragIndicator(.hidden)
        }
    }
}

// MARK: - 本地书籍卡片项（列表模式）

struct LocalBookCardItem: View {
    let book: LocalBook
    let defaultCoverVariant: Int?
    var isSelected: Bool = false
    var isEditing: Bool = false
    var reservesDetailRowSpace: Bool = false
    var listCardHeight: CGFloat = BookshelfListCardSizing.defaultHeight
    var showsTags: Bool = true
    var onTap: (() -> Void)? = nil
    var onOpenReader: (() -> Void)? = nil
    @EnvironmentObject private var localBookService: LocalBookService
    @EnvironmentObject private var bookService: BookService
    @State private var showActionSheet = false
    @State private var cachedLatestChapter: String?

    private var listCardLayout: BookshelfListCardLayout {
        BookshelfListCardLayout(cardHeight: listCardHeight)
    }

    private var displaysTags: Bool {
        showsTags && !listCardLayout.hidesTags
    }

    var body: some View {
        cardContent
            .contentShape(Rectangle())
            .onTapGesture {
                if isEditing { onTap?() } else { onOpenReader?() }
            }
            .onLongPressGesture(minimumDuration: 0.5) {
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.impactOccurred()
                showActionSheet = true
            }
            .sheet(isPresented: $showActionSheet) {
                LocalBookActionSheetView(book: book) {
                    onOpenReader?()
                }
                .lfPresentationDetents([.medium])
                .lfPresentationDragIndicator(.hidden)
            }
            .task(id: book.id) {
                cachedLatestChapter = await localBookService.loadChaptersAsync(for: book.id)?.last?.title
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
                    LocalBookCoverImage(
                        bookId: book.id,
                        title: book.title,
                        author: book.author,
                        fileType: book.fileType,
                        defaultCoverVariant: defaultCoverVariant
                    )
                }
                .bookshelfListCoverCornerClip()
                .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)

            // 信息区
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Text(book.title)
                        .font(.themed(size: 15, weight: .bold))
                        .lineLimit(reservesDetailRowSpace ? listCardLayout.titleLineLimit : 2)
                        .appThemeText(.primary)

                    Spacer(minLength: 4)

                    Text(book.readingProgressText)
                        .font(.themed(size: 11, weight: .bold, design: .rounded))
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
                    BookMetadataTagRow(
                        categoryTag: "本地",
                        showsPinned: book.isPinned,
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
        .bookshelfListProgressOverlay(progress: book.readingProgress, leadingInset: progressLeadingInset)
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
            if let chapterTitle = book.lastReadChapterTitle, !chapterTitle.isEmpty {
                chapterInfoRow(systemImage: "bookmark.fill", text: chapterTitle)
            } else if let latestChapter = cachedLatestChapter, !latestChapter.isEmpty {
                chapterInfoRow(systemImage: "arrow.up.circle.fill", text: latestChapter)
            } else {
                chapterInfoRow(systemImage: "bookmark.fill", text: "阅读章节")
                    .hidden()
            }
        } else {
            if let chapterTitle = book.lastReadChapterTitle, !chapterTitle.isEmpty {
                chapterInfoRow(systemImage: "bookmark.fill", text: chapterTitle)
            } else if reservesDetailRowSpace {
                chapterInfoRow(systemImage: "bookmark.fill", text: "阅读章节")
                    .hidden()
            }

            if let latestChapter = cachedLatestChapter, !latestChapter.isEmpty,
               latestChapter != book.lastReadChapterTitle {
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
}

// MARK: - 本地书籍默认封面

struct LocalBookDefaultCover: View {
    let title: String
    let author: String?
    let fileType: LocalBookType

    private var coverColor: Color {
        let colors: [Color] = [
            Color(red: 0.56, green: 0.37, blue: 0.28),
            Color(red: 0.27, green: 0.42, blue: 0.56),
            Color(red: 0.36, green: 0.54, blue: 0.36),
            Color(red: 0.55, green: 0.35, blue: 0.50),
            Color(red: 0.50, green: 0.44, blue: 0.33),
            Color(red: 0.35, green: 0.45, blue: 0.45),
            Color(red: 0.52, green: 0.32, blue: 0.32),
            Color(red: 0.38, green: 0.38, blue: 0.55),
        ]
        let stableHash = title.utf8.reduce(0) { ($0 &+ Int($1)) & 0x7FFFFFFF }
        return colors[stableHash % colors.count]
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                coverColor

                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1.5)
                        .padding(.horizontal, geo.size.width * 0.1)
                        .padding(.top, geo.size.height * 0.15)

                    Spacer()

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1.5)
                        .padding(.horizontal, geo.size.width * 0.1)
                        .padding(.bottom, geo.size.height * 0.15)
                }

                VStack(spacing: 6) {
                    Spacer()

                    Text(title)
                        .font(.themed(size: min(geo.size.width * 0.16, 18), weight: .bold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 8)

                    if let author = author, !author.isEmpty {
                        Text(author)
                            .font(.themed(size: min(geo.size.width * 0.1, 11)))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                    }

                    Spacer()

                    HStack {
                        Spacer()
                        Text(fileType.rawValue.uppercased())
                            .font(.themed(size: 8, weight: .semibold))
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.15))
                            .cornerRadius(3)
                            .padding(6)
                    }
                }
            }
        }
    }
}
