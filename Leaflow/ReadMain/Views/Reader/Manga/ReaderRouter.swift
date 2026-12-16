import SwiftUI

/// 阅读器路由：根据配置类型自动选择文字阅读器、漫画阅读器或听书播放器
struct ReaderRouter: View {
    let book: Book
    var preparedTextReader: ReaderViewModel? = nil

    @EnvironmentObject private var bookService: BookService

    /// 从书架获取最新书籍数据（bookType 可能在详情页被修改）
    private var latestBook: Book {
        Self.latestBook(for: book, bookService: bookService)
    }

    static func latestBook(for book: Book, bookService: BookService) -> Book {
        bookService.bookshelf.first(where: { $0.matchesBookshelfIdentity(as: book) })
            ?? bookService.bookshelf.first(where: { $0.isSameContent(as: book) && $0.matchesSourceScope(as: book) })
            ?? book
    }

    var body: some View {
        switch latestBook.resolvedMediaKind {
        case .audio: AudioPlayerView(book: latestBook)
        case .manga: MangaReaderView(book: latestBook)
        case .novel: ReaderView(book: latestBook, preparedViewModel: preparedTextReader)
        }
    }

    static func isTextBook(_ book: Book) -> Bool {
        book.resolvedMediaKind == .novel
    }
}
