import SwiftUI

/// SwiftUI cached cover image view backed by `ImageCacheService`.
struct CachedAsyncImage: View {
    @ObservedObject private var observedAppThemeManager = AppThemeManager.shared

    let url: String?
    private let requestDescriptor: ImageRequestDescriptor?
    private let requestIdentity: String?
    private let defaultCoverKey: String?
    let placeholder: Image
    let defaultCoverVariant: Int?
    let targetSize: CGSize?

    @State private var loadedImage: (identity: String, image: UIImage)?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    init(
        url: String?,
        book: Book? = nil,
        placeholder: Image = Image(systemName: "book.closed"),
        defaultCoverVariant: Int? = nil,
        targetSize: CGSize? = nil
    ) {
        let descriptor = ImageRequestDescriptor(urlString: url, book: book)
        self.url = url
        self.requestDescriptor = descriptor
        self.requestIdentity = descriptor?.cacheKeySeed ?? url
        self.defaultCoverKey = book?.id ?? descriptor?.cacheKeySeed ?? url
        self.placeholder = placeholder
        self.defaultCoverVariant = defaultCoverVariant
        self.targetSize = targetSize
    }

    var body: some View {
        let resolvedDefaultCoverVariant = defaultCoverVariant
            ?? defaultCoverKey.flatMap {
                AppThemeManager.shared.stableDefaultCoverVariant(for: $0, colorScheme: colorScheme)
            }
        let loadIdentity = imageLoadIdentity(displayScale: displayScale)
        let image = (loadedImage?.identity == loadIdentity ? loadedImage?.image : nil) ?? requestDescriptor.flatMap {
            ImageCacheService.shared.memoryCachedImage(
                for: $0,
                preferredSize: targetSize,
                scale: displayScale
            )
        }

        Group {
            if !AppThemeManager.shared.isForceDefaultCover, let image {
                Image(uiImage: image)
                    .resizable()
            } else if let coverImage = AppThemeManager.shared.defaultCoverImage(
                colorScheme: colorScheme,
                variantIndex: resolvedDefaultCoverVariant
            ) {
                Image(uiImage: coverImage)
                    .resizable()
            } else {
                placeholder
                    .resizable()
                    .foregroundColor(.gray)
            }
        }
        .task(id: loadIdentity) {
            if loadedImage?.identity == loadIdentity { return }
            await loadImage(identity: loadIdentity, displayScale: displayScale)
        }
    }

    private func imageLoadIdentity(displayScale: CGFloat) -> String {
        var identity = requestIdentity ?? "nil"
        if let targetSize,
           targetSize.width.isFinite,
           targetSize.height.isFinite,
           targetSize.width > 0,
           targetSize.height > 0 {
            let width = Int(ceil(targetSize.width * max(1, displayScale)))
            let height = Int(ceil(targetSize.height * max(1, displayScale)))
            identity += "|thumb=\(width)x\(height)"
        }
        return identity
    }

    private func loadImage(identity: String, displayScale: CGFloat) async {
        guard let requestDescriptor else { return }
        if let cached = ImageCacheService.shared.memoryCachedImage(
            for: requestDescriptor,
            preferredSize: targetSize,
            scale: displayScale
        ) {
            guard !Task.isCancelled else { return }
            loadedImage = (identity, cached)
            return
        }
        if let cached = await ImageCacheService.shared.cachedImageAsync(
            for: requestDescriptor,
            preferredSize: targetSize,
            scale: displayScale
        ) {
            guard !Task.isCancelled else { return }
            loadedImage = (identity, cached)
            return
        }
        if let downloaded = await ImageCacheService.shared.downloadAndCache(
            for: requestDescriptor,
            preferredSize: targetSize,
            scale: displayScale
        ) {
            guard !Task.isCancelled else { return }
            loadedImage = (identity, downloaded)
        }
    }
}
