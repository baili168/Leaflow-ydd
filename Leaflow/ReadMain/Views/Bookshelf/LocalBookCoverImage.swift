import SwiftUI

/// 本地书籍封面图组件（按需异步加载，无封面时显示默认封面）
struct LocalBookCoverImage: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    let bookId: String
    let title: String
    let author: String?
    let fileType: LocalBookType
    let defaultCoverVariant: Int?

    @State private var image: UIImage?
    @Environment(\.colorScheme) private var colorScheme

    init(
        bookId: String,
        title: String,
        author: String?,
        fileType: LocalBookType,
        defaultCoverVariant: Int? = nil
    ) {
        self.bookId = bookId
        self.title = title
        self.author = author
        self.fileType = fileType
        self.defaultCoverVariant = defaultCoverVariant
    }

    var body: some View {
        let resolvedDefaultCoverVariant = defaultCoverVariant
            ?? AppThemeManager.shared.stableDefaultCoverVariant(for: bookId, colorScheme: colorScheme)

        Group {
            if !AppThemeManager.shared.isForceDefaultCover, let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let coverImage = AppThemeManager.shared.defaultCoverImage(
                colorScheme: colorScheme,
                variantIndex: resolvedDefaultCoverVariant
            ) {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFill()
            } else {
                LocalBookDefaultCover(title: title, author: author, fileType: fileType)
            }
        }
        .task(id: bookId) {
            image = await LocalBookCoverCache.shared.loadCover(for: bookId)
        }
    }
}

/// 阅读器顶部菜单封面按钮（圆形，异步加载）
struct LocalBookCoverMenuLabel: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    let bookId: String

    @State private var image: UIImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let defaultCoverVariant = AppThemeManager.shared.stableDefaultCoverVariant(for: bookId, colorScheme: colorScheme)

        Group {
            if !AppThemeManager.shared.isForceDefaultCover, let image {
                coverMenuImage(image)
            } else if let coverImage = AppThemeManager.shared.defaultCoverImage(
                colorScheme: colorScheme,
                variantIndex: defaultCoverVariant
            ) {
                coverMenuImage(coverImage)
            } else {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17))
                    .symbolRenderingMode(.monochrome)
                    .frame(width: 44, height: 44)
                    .readerToolbarCircleBackground()
            }
        }
        .appThemeText(.primary)
        .task(id: bookId) {
            image = await LocalBookCoverCache.shared.loadCover(for: bookId)
        }
    }

    private func coverMenuImage(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 40, height: 40)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .stroke(.white.opacity(0.7), lineWidth: 0.5)
            )
            .padding(3)
            .readerToolbarCircleBackground()
    }
}
