import SwiftUI
import CryptoKit
import ImageIO
import WebKit

nonisolated struct ImageRequestDescriptor: Sendable, Hashable {
    let urlString: String
    let sourceUrl: String?
    let baseUrl: String?
    let isCover: Bool
    let book: Book?
    let chapter: Chapter?

    nonisolated static func == (lhs: ImageRequestDescriptor, rhs: ImageRequestDescriptor) -> Bool {
        lhs.urlString == rhs.urlString
            && lhs.sourceUrl == rhs.sourceUrl
            && lhs.baseUrl == rhs.baseUrl
            && lhs.isCover == rhs.isCover
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(urlString)
        hasher.combine(sourceUrl)
        hasher.combine(baseUrl)
        hasher.combine(isCover)
    }

    nonisolated init?(urlString: String?, book: Book? = nil) {
        self.init(
            urlString: urlString,
            sourceUrl: book?.bookSourceUrl,
            baseUrl: book?.bookUrl,
            isCover: true,
            book: book,
            chapter: nil
        )
    }

    nonisolated init?(urlString: String?, sourceUrl: String?, baseUrl: String? = nil, isCover: Bool = true, book: Book? = nil, chapter: Chapter? = nil) {
        guard let trimmedUrl = urlString?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedUrl.isEmpty else {
            return nil
        }
        let trimmedSourceUrl = sourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseUrl = baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.urlString = trimmedUrl
        self.sourceUrl = (trimmedSourceUrl?.isEmpty == false) ? trimmedSourceUrl : nil
        self.baseUrl = (trimmedBaseUrl?.isEmpty == false) ? trimmedBaseUrl : nil
        self.isCover = isCover
        self.book = book
        self.chapter = chapter
    }

    nonisolated var cacheKeySeed: String {
        var components: [String] = []
        if let sourceUrl {
            components.append(sourceUrl)
        }
        if Self.needsBaseUrlResolution(urlString), let baseUrl {
            components.append("base=\(baseUrl)")
        }
        components.append(urlString)
        return components.joined(separator: "|")
    }

    nonisolated private static func needsBaseUrlResolution(_ urlString: String) -> Bool {
        let lower = urlString.prefix(8).lowercased()
        return !(lower.hasPrefix("http://")
            || lower.hasPrefix("https://")
            || lower.hasPrefix("data:")
            || lower.hasPrefix("file://")
            || lower.hasPrefix("//"))
    }
}

private struct CachedImageDecodeResult: @unchecked Sendable {
    let image: UIImage
    let thumbnailDataToPersist: Data?
}

private struct CachedImageDiskWrite: @unchecked Sendable {
    let image: UIImage
    let path: URL
}

/// 图片缓存管理器
actor ImageCacheService {
    static let shared = ImageCacheService()
    private static let svgTagRegex = try! NSRegularExpression(pattern: #"<svg\b[^>]*>"#, options: [.caseInsensitive])
    private static let svgRenderTasks = UncheckedLockedState<[String: Task<UIImage?, Never>]>([:])
    private static let svgRenderGate = AsyncPermitGate(maxConcurrent: 2)
    /// 内存缓存（NSCache 自身线程安全，可在 actor 外直接读取以避免串行等待）
    nonisolated private let memoryCache = UncheckedLockedState(NSCache<NSString, UIImage>())
    private var fileManager = FileManager.default
    private var cacheDirectory: URL?

    private struct InflightDownloadEntry {
        let id: UUID
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID>
    }

    /// 封面下载全局并发闸门：限制同时进行的网络下载 + 解码数量，避免滚动杂志发现页时
    /// 瞬间触发数十个封面下载导致 CPU/射频饱和发热。上限由用户设置 exploreCoverMaxConcurrent 控制。
    private let downloadGate = AsyncPermitGate(maxConcurrent: 6)
    /// 进行中的下载去重表：按完整 `rasterCacheKey`（含尺寸与 scale）复用同一个引用计数下载 Task，
    /// 单个调用方取消仅退出自身等待，绝不误杀同图其他等待者。
    private var inflightDownloads: [String: InflightDownloadEntry] = [:]
    private let diskQueue = AsyncSerialQueue()
    private var cacheEpoch: UInt64 = 0

    /// 负缓存：记录下载失败的 URL，避免重复请求（进程内有效）
    /// key = urlString，value = 失败时间
    private var failedUrls: [String: Date] = [:]
    /// 失败缓存过期时间（30 秒后允许重试，登录或刷新时主动清空）
    private static let failureCacheTTL: TimeInterval = 30

    func clearFailureCache() {
        failedUrls.removeAll()
    }
    
    private init() {
        memoryCache.withValue { cache in
            cache.countLimit = 300
            cache.totalCostLimit = 50 * 1024 * 1024  // 50MB
        }
        if let cacheDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            cacheDirectory = cacheDir.appendingPathComponent("BookCovers")
            try? fileManager.createDirectory(at: cacheDirectory!, withIntermediateDirectories: true)
        }
    }

    /// 检查 URL 是否在失败缓存中（未过期）
    private func isUrlFailed(_ urlString: String) -> Bool {
        guard let failedTime = failedUrls[urlString] else { return false }
        if Date().timeIntervalSince(failedTime) > Self.failureCacheTTL {
            failedUrls.removeValue(forKey: urlString)
            return false
        }
        return true
    }

    /// 标记 URL 下载失败
    private func markUrlFailed(_ urlString: String) {
        failedUrls[urlString] = Date()
        // 定期清理过期条目，防止内存膨胀
        if failedUrls.count > 500 {
            let now = Date()
            failedUrls = failedUrls.filter { now.timeIntervalSince($0.value) < Self.failureCacheTTL }
        }
    }

    /// 验证 URL 格式是否合法
    nonisolated private static func isValidImageUrl(_ urlString: String) -> Bool {
        guard !urlString.isEmpty else { return false }
        let lower = urlString.lowercased()
        // 必须以 http:// 或 https:// 开头
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        // 仅拦截无分隔符的畸形双 URL 拼接（如 https://a.comhttps://b.com），允许合法代理/CDN URL 参数（如 ?url=https://...）
        let afterScheme: String
        if lower.hasPrefix("https://") {
            afterScheme = String(urlString.dropFirst(8))
        } else {
            afterScheme = String(urlString.dropFirst(7))
        }
        let authorityPart = afterScheme.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? afterScheme
        let lowerAuthority = authorityPart.lowercased()
        if lowerAuthority.contains("http://") || lowerAuthority.contains("https://") {
            return false
        }
        // URL 必须能被 Foundation 解析
        guard URL(string: urlString) != nil else { return false }
        return true
    }

    nonisolated static func isSVGDataUrl(_ urlString: String) -> Bool {
        urlString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(18)
            .lowercased()
            .hasPrefix("data:image/svg+xml")
    }

    nonisolated static func decodedData(fromDataUrl urlString: String) -> Data? {
        guard urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("data:image/") else {
            return nil
        }
        return DataURLDecoder.decode(urlString)?.data
    }

    nonisolated static func svgString(fromDataUrl urlString: String) -> String? {
        guard isSVGDataUrl(urlString),
              let decodedData = decodedData(fromDataUrl: urlString) else {
            return nil
        }
        if let utf8 = String(data: decodedData, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: decodedData, encoding: .utf16) {
            return utf16
        }
        return nil
    }

    nonisolated static func svgIntrinsicSize(fromDataUrl urlString: String) -> CGSize? {
        guard let svgData = svgString(fromDataUrl: urlString),
              let rootTag = firstSVGRootTag(in: svgData) else {
            return nil
        }

        if let width = svgDimensionValue(from: extractAttribute("width", from: rootTag)),
           let height = svgDimensionValue(from: extractAttribute("height", from: rootTag)),
           width > 0,
           height > 0 {
            return CGSize(width: width, height: height)
        }

        guard let viewBox = extractAttribute("viewBox", from: rootTag) else { return nil }
        let components = viewBox
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { Double($0) }
        guard components.count >= 4 else { return nil }

        let width = CGFloat(components[2])
        let height = CGFloat(components[3])
        guard width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    nonisolated fileprivate static func image(fromDataUrl urlString: String) -> UIImage? {
        guard !isSVGDataUrl(urlString),
              let decodedData = decodedData(fromDataUrl: urlString) else {
            return nil
        }
        return UIImage(data: decodedData)
    }
    
    /// 获取缓存的图片（actor-isolated, 包含磁盘回退）
    func getImage(for urlString: String) -> UIImage? {
        guard let descriptor = ImageRequestDescriptor(urlString: urlString, sourceUrl: nil) else {
            return nil
        }
        return getImage(for: descriptor)
    }

    func getImage(for descriptor: ImageRequestDescriptor) -> UIImage? {
        getImage(for: descriptor, preferredSize: nil, scale: nil)
    }

    func getImage(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?, scale: CGFloat?) -> UIImage? {
        if Self.isSVGDataUrl(descriptor.urlString) {
            return cachedImageSync(for: descriptor, preferredSize: preferredSize)
        }
        let key = Self.rasterCacheKey(for: descriptor, preferredSize: preferredSize, scale: scale)
        if let image = memoryCache.withValue({ $0.object(forKey: key as NSString) }) { return image }
        guard let image = loadLocalOrDiskImage(
            for: descriptor, key: key, preferredSize: preferredSize, scale: scale, persistDownsampledThumbnail: true
        ) else { return nil }
        setMemoryImage(image, key: key)
        return image
    }

    // MARK: - 同步快速查找（无需 await，用于 View init 时避免首帧闪烁）

    /// 清空内存缓存（进入阅读等不需要封面图的场景时调用，释放内存）
    nonisolated func trimMemoryCache() {
        memoryCache.withValue { $0.removeAllObjects() }
    }

    /// 同步检查内存缓存（NSCache 线程安全，无需 actor 隔离）
    nonisolated func memoryCachedImage(for urlString: String) -> UIImage? {
        guard let descriptor = ImageRequestDescriptor(urlString: urlString, sourceUrl: nil) else {
            return nil
        }
        return memoryCachedImage(for: descriptor)
    }

    nonisolated func memoryCachedImage(for descriptor: ImageRequestDescriptor) -> UIImage? {
        memoryCachedImage(for: descriptor, preferredSize: nil, scale: nil)
    }

    nonisolated func memoryCachedImage(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?, scale: CGFloat?) -> UIImage? {
        if Self.isSVGDataUrl(descriptor.urlString) {
            guard let size = Self.resolvedSVGRenderSize(for: descriptor.urlString, preferredSize: preferredSize) else { return nil }
            let key = Self.svgRasterCacheKey(for: descriptor, size: size)
            return memoryCache.withValue { $0.object(forKey: key as NSString) }
        }
        let key = Self.rasterCacheKey(for: descriptor, preferredSize: preferredSize, scale: scale)
        return memoryCache.withValue { $0.object(forKey: key as NSString) }
    }

    nonisolated func svgAttachmentImage(
        _ image: UIImage,
        for descriptor: ImageRequestDescriptor,
        canvasSize: CGSize,
        drawRect: CGRect
    ) -> UIImage {
        // Inline images already have the right canvas. Keep the original bitmap across page turns.
        if drawRect == CGRect(origin: .zero, size: canvasSize) { return image }

        let key = Self.stableCacheKey(
            for: "\(descriptor.cacheKeySeed)|attachment=\(canvasSize.width),\(canvasSize.height)|rect=\(drawRect.origin.x),\(drawRect.origin.y),\(drawRect.width),\(drawRect.height)|scale=\(image.scale)"
        )
        if let cached = memoryCache.withValue({ $0.object(forKey: key as NSString) }) {
            ReaderPerformanceTrace.recordSVGCache(.canvasReuse)
            return cached
        }
        ReaderPerformanceTrace.recordSVGCache(.canvasBuild)

        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let prepared = UIGraphicsImageRenderer(size: canvasSize, format: format).image { _ in
            image.draw(in: drawRect)
        }
        // Padded/aligned block images share the existing memory budget and eviction policy.
        memoryCache.withValue { $0.setObject(prepared, forKey: key as NSString, cost: Self.memoryCost(for: prepared)) }
        return prepared
    }

    /// 同步检查内存 + 磁盘缓存（用于 View 初始化，避免异步加载导致闪烁）
    /// 磁盘读取成本低（JPEG 解码 ~1ms），换取首屏零闪烁
    nonisolated func cachedImageSync(for urlString: String) -> UIImage? {
        guard let descriptor = ImageRequestDescriptor(urlString: urlString, sourceUrl: nil) else {
            return nil
        }
        return cachedImageSync(for: descriptor)
    }

    nonisolated func cachedImageSync(for descriptor: ImageRequestDescriptor) -> UIImage? {
        cachedImageSync(for: descriptor, preferredSize: nil)
    }

    nonisolated func cachedImageSync(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?) -> UIImage? {
        cachedImageSync(for: descriptor, preferredSize: preferredSize, scale: nil)
    }

    /// 唯一本地/磁盘查找原语（合并原 getImage / cachedImageSync / cachedImageAsync 三份重复管线）
    nonisolated private func loadLocalOrDiskImage(
        for descriptor: ImageRequestDescriptor,
        key: String,
        preferredSize: CGSize?,
        scale: CGFloat?,
        persistDownsampledThumbnail: Bool
    ) -> UIImage? {
        if descriptor.urlString.hasPrefix("file://"),
           let fileUrl = URL(string: descriptor.urlString),
           let data = try? Data(contentsOf: fileUrl),
           let image = Self.decodedImage(from: data, preferredSize: preferredSize, scale: scale) {
            return image
        }
        if let data = Self.decodedData(fromDataUrl: descriptor.urlString),
           let image = Self.decodedImage(from: data, preferredSize: preferredSize, scale: scale) {
            return image
        }
        guard let coversDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BookCovers") else { return nil }
        let sizedPath = coversDir.appendingPathComponent(key)
        if let data = try? Data(contentsOf: sizedPath),
           let image = Self.decodedImage(from: data, preferredSize: nil, scale: nil) {
            return image
        }
        if Self.preferredRasterPixelSize(preferredSize, scale: scale) != nil {
            let originalPath = coversDir.appendingPathComponent(Self.stableCacheKey(for: descriptor.cacheKeySeed))
            if let data = try? Data(contentsOf: originalPath),
               let image = Self.decodedImage(from: data, preferredSize: preferredSize, scale: scale) {
                if persistDownsampledThumbnail, let encoded = Self.encodedCacheData(for: image) {
                    try? encoded.data.write(to: sizedPath, options: .atomic)
                }
                return image
            }
        }
        return nil
    }

    nonisolated func cachedImageSync(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?, scale: CGFloat?) -> UIImage? {
        if Self.isSVGDataUrl(descriptor.urlString) {
            guard let renderSize = Self.resolvedSVGRenderSize(for: descriptor.urlString, preferredSize: preferredSize) else {
                return nil
            }
            let key = Self.svgRasterCacheKey(for: descriptor, size: renderSize)
            if let image = memoryCache.withValue({ $0.object(forKey: key as NSString) }) {
                ReaderPerformanceTrace.recordSVGCache(.memory)
                return image
            }
            guard let path = Self.svgDiskCachePath(for: key),
                  let data = try? Data(contentsOf: path),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(
                    source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                  ) else {
                ReaderPerformanceTrace.recordSVGCache(.miss)
                return nil
            }
            let image = UIImage(cgImage: cgImage, scale: CGFloat(cgImage.width) / renderSize.width, orientation: .up)
            memoryCache.withValue { $0.setObject(image, forKey: key as NSString, cost: Self.memoryCost(for: image)) }
            ReaderPerformanceTrace.recordSVGCache(.disk)
            return image
        }

        let key = Self.rasterCacheKey(for: descriptor, preferredSize: preferredSize, scale: scale)
        if let image = memoryCache.withValue({ $0.object(forKey: key as NSString) }) { return image }
        guard let image = loadLocalOrDiskImage(
            for: descriptor, key: key, preferredSize: preferredSize, scale: scale, persistDownsampledThumbnail: false
        ) else { return nil }
        memoryCache.withValue { $0.setObject(image, forKey: key as NSString, cost: Self.memoryCost(for: image)) }
        return image
    }

    nonisolated func cachedImageAsync(
        for descriptor: ImageRequestDescriptor,
        preferredSize: CGSize?,
        scale: CGFloat?
    ) async -> UIImage? {
        if Self.isSVGDataUrl(descriptor.urlString) {
            if let cached = memoryCachedImage(for: descriptor, preferredSize: preferredSize, scale: scale) { return cached }
            return await BlockingIOExecutor.run {
                self.cachedImageSync(for: descriptor, preferredSize: preferredSize, scale: scale)
            }
        }
        let key = Self.rasterCacheKey(for: descriptor, preferredSize: preferredSize, scale: scale)
        if let image = memoryCache.withValue({ $0.object(forKey: key as NSString) }) { return image }
        let decoded: CachedImageDecodeResult? = await BlockingIOExecutor.run {
            guard let image = self.loadLocalOrDiskImage(
                for: descriptor, key: key, preferredSize: preferredSize, scale: scale, persistDownsampledThumbnail: true
            ) else { return nil }
            return CachedImageDecodeResult(image: image, thumbnailDataToPersist: nil)
        }
        guard let image = decoded?.image else { return nil }
        memoryCache.withValue { $0.setObject(image, forKey: key as NSString, cost: Self.memoryCost(for: image)) }
        return image
    }
    
    /// 缓存图片
    func cacheImage(_ image: UIImage, for urlString: String) {
        guard let descriptor = ImageRequestDescriptor(urlString: urlString, sourceUrl: nil) else {
            return
        }
        cacheImage(image, for: descriptor)
    }

    func cacheImage(_ image: UIImage, for descriptor: ImageRequestDescriptor) {
        cacheImage(image, for: descriptor, preferredSize: nil, scale: nil)
    }

    private func cacheImage(_ image: UIImage, for descriptor: ImageRequestDescriptor, preferredSize: CGSize?, scale: CGFloat?) {
        let key = Self.rasterCacheKey(for: descriptor, preferredSize: preferredSize, scale: scale)
        setMemoryImage(image, key: key)
        saveToDisk(image: image, key: key)
    }
    
    /// 从网络下载并缓存图片
    func downloadAndCache(from urlString: String) async -> UIImage? {
        guard let descriptor = ImageRequestDescriptor(urlString: urlString, sourceUrl: nil) else {
            return nil
        }
        return await downloadAndCache(for: descriptor)
    }

    func downloadAndCache(for descriptor: ImageRequestDescriptor) async -> UIImage? {
        await downloadAndCache(for: descriptor, preferredSize: nil)
    }

    func downloadAndCache(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?) async -> UIImage? {
        await downloadAndCache(for: descriptor, preferredSize: preferredSize, scale: nil)
    }

    func downloadAndCache(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?, scale: CGFloat?) async -> UIImage? {
        if Self.isSVGDataUrl(descriptor.urlString) {
            let image = await renderAndCacheSVG(for: descriptor, preferredSize: preferredSize)
            Logger.debug(
                "[ReaderInlineImage] svg-data-inline request=\(Self.logPreview(descriptor.urlString)) size=\(image.map(Self.imageSizeDebugString) ?? "-") base=\(Self.logPreview(descriptor.baseUrl))",
                module: .reader
            )
            return image
        }

        // 先检查缓存
        if let cached = getImage(for: descriptor, preferredSize: preferredSize, scale: scale) {
            Logger.debug(
                "[ReaderInlineImage] cache-hit request=\(Self.logPreview(descriptor.urlString)) base=\(Self.logPreview(descriptor.baseUrl)) size=\(Self.imageSizeDebugString(cached))",
                module: .reader
            )
            return cached
        }

        // 经 Java LegadoHttpExecutor 统一下载（书源图片）或普通 URLSession（非书源外部图片）
        let source = await resolveSource(for: descriptor)
        let hasDecodeScript: Bool = {
            guard let source else { return false }
            let script = descriptor.isCover
                ? source.coverDecodeJs
                : source.ruleContent?.imageDecode
            return script?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }()

        // data:image 内联图片（若书源定义了 imageDecode/coverDecodeJs，交由 JVM 解密）
        if !hasDecodeScript,
           let data = Self.decodedData(fromDataUrl: descriptor.urlString),
           let dataImage = Self.decodedImage(from: data, preferredSize: preferredSize, scale: scale) {
            cacheImage(dataImage, for: descriptor, preferredSize: preferredSize, scale: scale)
            Logger.debug(
                "[ReaderInlineImage] data-image request=\(Self.logPreview(descriptor.urlString)) size=\(Self.imageSizeDebugString(dataImage))",
                module: .reader
            )
            return dataImage
        }

        let previewURL: String
        let plainRequest: URLRequest?
        if source != nil {
            previewURL = descriptor.urlString
            plainRequest = nil
        } else {
            guard let built = buildPlainRequest(for: descriptor),
                  let absUrl = built.url?.absoluteString else {
                Logger.warning(
                    "[ReaderInlineImage] request-build-nil request=\(Self.logPreview(descriptor.urlString)) base=\(Self.logPreview(descriptor.baseUrl)) source=\(Self.logPreview(descriptor.sourceUrl))",
                    module: .reader
                )
                return nil
            }
            previewURL = absUrl
            plainRequest = built
        }

        if source == nil {
            guard Self.isValidImageUrl(previewURL) else {
                Logger.warning(
                    "[ReaderInlineImage] request-invalid-url resolved=\(Self.logPreview(previewURL)) raw=\(Self.logPreview(descriptor.urlString)) base=\(Self.logPreview(descriptor.baseUrl))",
                    module: .reader
                )
                return nil
            }
        }

        // 检查负缓存（避免反复请求已知失败的 URL）
        guard !isUrlFailed(descriptor.cacheKeySeed) else {
            Logger.debug(
                "[ReaderInlineImage] request-negative-cache request=\(Self.logPreview(descriptor.urlString)) resolved=\(Self.logPreview(previewURL))",
                module: .reader
            )
            return nil
        }

        // in-flight 去重：按完整 rasterCacheKey（含 preferredSize/scale）复用同一个引用计数下载 Task，
        // 避免缩略图与原图尺寸错配，且单个调用方取消绝不误杀同图其他等待者。
        let inflightKey = Self.rasterCacheKey(for: descriptor, preferredSize: preferredSize, scale: scale)
        let waiterId = UUID()
        let entryId: UUID
        let sharedTask: Task<UIImage?, Never>

        if var existing = inflightDownloads[inflightKey] {
            existing.waiters.insert(waiterId)
            inflightDownloads[inflightKey] = existing
            entryId = existing.id
            sharedTask = existing.task
            Logger.debug(
                "[ReaderInlineImage] request-inflight-dedup request=\(Self.logPreview(descriptor.urlString)) resolved=\(Self.logPreview(previewURL))",
                module: .reader
            )
        } else {
            let newId = UUID()
            let startEpoch = cacheEpoch
            let newTask = Task<UIImage?, Never> { [downloadGate] () -> UIImage? in
                defer {
                    Task { await Self.shared.finishInflightDownload(key: inflightKey, id: newId) }
                }
                do {
                    return try await downloadGate.withPermit {
                        await Self.performCoverDownload(
                            source: source,
                            plainRequest: plainRequest,
                            requestURL: previewURL,
                            descriptor: descriptor,
                            preferredSize: preferredSize,
                            scale: scale,
                            expectedEpoch: startEpoch
                        )
                    }
                } catch {
                    return nil
                }
            }
            inflightDownloads[inflightKey] = InflightDownloadEntry(id: newId, task: newTask, waiters: [waiterId])
            entryId = newId
            sharedTask = newTask
        }

        return await withTaskCancellationHandler {
            let image = await sharedTask.value
            detachInflightWaiter(key: inflightKey, id: entryId, waiterId: waiterId)
            return Task.isCancelled ? nil : image
        } onCancel: {
            Task {
                await Self.shared.detachInflightWaiter(key: inflightKey, id: entryId, waiterId: waiterId)
            }
        }
    }

    private func detachInflightWaiter(key: String, id: UUID, waiterId: UUID) {
        guard var entry = inflightDownloads[key], entry.id == id else { return }
        entry.waiters.remove(waiterId)
        if entry.waiters.isEmpty {
            inflightDownloads.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inflightDownloads[key] = entry
        }
    }

    private func finishInflightDownload(key: String, id: UUID) {
        if inflightDownloads[key]?.id == id {
            inflightDownloads.removeValue(forKey: key)
        }
    }

    /// 实际执行单次图片下载 + 解码 + 缓存（书源图片 100% 经 Java LegadoHttpExecutor 执行，零 Swift 兜底）
    private static func performCoverDownload(
        source: BookSource?,
        plainRequest: URLRequest?,
        requestURL: String,
        descriptor: ImageRequestDescriptor,
        preferredSize: CGSize?,
        scale: CGFloat?,
        expectedEpoch: UInt64
    ) async -> UIImage? {
        do {
            let decodedBytes: Data
            let effectiveURL: String
            var contentType = "-"

            if let source {
                // 单次二进制 RPC 经 JVM 完成 AnalyzeUrl（含 proxy / dnsIp / webView / Cookie / 限流）+ coverDecodeJs / imageDecode
                decodedBytes = try await LegadoIO.runMedia {
                    try LegadoWebBookClient.fetchDecodedImageBytes(
                        source: source,
                        book: descriptor.book,
                        chapter: descriptor.chapter,
                        ruleUrl: descriptor.urlString,
                        baseUrl: descriptor.baseUrl ?? source.bookSourceUrl,
                        isCover: descriptor.isCover
                    )
                }
                effectiveURL = requestURL
                guard !decodedBytes.isEmpty else {
                    Logger.warning(
                        "[ReaderInlineImage] java-http-empty request=\(Self.logPreview(descriptor.urlString))",
                        module: .reader
                    )
                    await shared.markUrlFailed(descriptor.cacheKeySeed)
                    return nil
                }
            } else if let plainRequest {
                let (rawData, response) = try await PlatformHTTP.sharedSession.data(for: plainRequest)
                if let httpResponse = response as? HTTPURLResponse,
                   !(200...299).contains(httpResponse.statusCode) {
                    Logger.warning(
                        "[ReaderInlineImage] request-http-fail status=\(httpResponse.statusCode) request=\(Self.logPreview(descriptor.urlString)) resolved=\(Self.logPreview(requestURL))",
                        module: .reader
                    )
                    await shared.markUrlFailed(descriptor.cacheKeySeed)
                    return nil
                }
                decodedBytes = rawData
                effectiveURL = response.url?.absoluteString ?? requestURL
                contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "-"
            } else {
                return nil
            }

            if let image = await Self.decodedImageAsync(from: decodedBytes, preferredSize: preferredSize, scale: scale) {
                await shared.cacheImageIfEpochMatches(image, for: descriptor, preferredSize: preferredSize, scale: scale, expectedEpoch: expectedEpoch)
                Logger.debug(
                    "[ReaderInlineImage] request-success bytes=\(decodedBytes.count) size=\(Self.imageSizeDebugString(image)) resolved=\(Self.logPreview(effectiveURL))",
                    module: .reader
                )
                return image
            }
            Logger.warning(
                "[ReaderInlineImage] request-decode-fail bytes=\(decodedBytes.count) contentType=\(contentType) resolved=\(Self.logPreview(effectiveURL))",
                module: .reader
            )
            await shared.markUrlFailed(descriptor.cacheKeySeed)
        } catch is CancellationError {
            // Do NOT negative-cache cancelled requests (e.g., fast scrolling / page switch).
            return nil
        } catch {
            if (error as? URLError)?.code == .cancelled {
                return nil
            }
            Logger.warning(
                "[ReaderInlineImage] request-error error=\(error) request=\(Self.logPreview(descriptor.urlString)) resolved=\(Self.logPreview(requestURL))",
                module: .reader
            )
            await shared.markUrlFailed(descriptor.cacheKeySeed)
        }

        return nil
    }

    private func cacheImageIfEpochMatches(
        _ image: UIImage,
        for descriptor: ImageRequestDescriptor,
        preferredSize: CGSize?,
        scale: CGFloat?,
        expectedEpoch: UInt64
    ) {
        guard cacheEpoch == expectedEpoch else { return }
        cacheImage(image, for: descriptor, preferredSize: preferredSize, scale: scale)
    }

    /// Downloads (or loads from cache) an image for `WKURLSchemeHandler` (`leaflow-img://`)
    /// and returns encoded bytes with matching MIME type, preserving PNG alpha channels.
    func downloadAndEncodeImageData(for descriptor: ImageRequestDescriptor) async -> (data: Data, mimeType: String)? {
        guard let image = await downloadAndCache(for: descriptor) else { return nil }
        return await BlockingIOExecutor.run {
            Self.encodedCacheData(for: image)
        }
    }

    nonisolated static func hasAlphaChannel(_ image: UIImage) -> Bool {
        guard let alpha = image.cgImage?.alphaInfo else { return false }
        switch alpha {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        default:
            return false
        }
    }

    nonisolated static func encodedCacheData(for image: UIImage) -> (data: Data, mimeType: String)? {
        if hasAlphaChannel(image), let png = image.pngData() {
            return (png, "image/png")
        }
        if let jpeg = image.jpegData(compressionQuality: 0.85) {
            return (jpeg, "image/jpeg")
        }
        if let png = image.pngData() {
            return (png, "image/png")
        }
        return nil
    }

    /// 更新封面下载全局并发上限（由用户设置 exploreCoverMaxConcurrent 驱动）
    func updateDownloadConcurrency(_ value: Int) async {
        await downloadGate.updateMaxConcurrent(max(1, value))
        Logger.debug("[ImageCacheService] download concurrency updated to \(max(1, value))", module: .reader)
    }
    
    /// 清除所有缓存
    func clearCache() {
        cacheEpoch &+= 1
        let pending = inflightDownloads
        inflightDownloads.removeAll()
        for (_, entry) in pending {
            entry.task.cancel()
        }
        memoryCache.withValue { $0.removeAllObjects() }
        failedUrls.removeAll()
        
        if let cacheDir = cacheDirectory {
            diskQueue.enqueue(priority: .utility) {
                await BlockingIOExecutor.run {
                    let fm = FileManager.default
                    try? fm.removeItem(at: cacheDir)
                    try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                }
            }
        }
    }

    /// 格式化磁盘缓存大小
    func formattedCacheSize() -> String {
        guard let cacheDir = cacheDirectory else { return "0 B" }
        return cacheDir.directorySizeBytes().formattedByteSize
    }

    // MARK: - 私有方法

    nonisolated static func stableCacheKey(for cacheKeySeed: String) -> String {
        cacheKeySeed.sha256Hex(prefixBytes: 16)
    }

    nonisolated private static func rasterCacheKey(
        for descriptor: ImageRequestDescriptor,
        preferredSize: CGSize?,
        scale: CGFloat?
    ) -> String {
        guard let pixelSize = preferredRasterPixelSize(preferredSize, scale: scale) else {
            return stableCacheKey(for: descriptor.cacheKeySeed)
        }
        return stableCacheKey(
            for: "\(descriptor.cacheKeySeed)|thumb=\(Int(pixelSize.width))x\(Int(pixelSize.height))"
        )
    }

    nonisolated private static func preferredRasterPixelSize(_ preferredSize: CGSize?, scale: CGFloat?) -> CGSize? {
        guard let preferredSize,
              preferredSize.width.isFinite,
              preferredSize.height.isFinite,
              preferredSize.width > 0,
              preferredSize.height > 0,
              let scale,
              scale.isFinite,
              scale > 0 else {
            return nil
        }
        let resolvedScale = max(1, scale)
        return CGSize(
            width: ceil(preferredSize.width * resolvedScale),
            height: ceil(preferredSize.height * resolvedScale)
        )
    }

    nonisolated private static func decodedImage(
        from data: Data,
        preferredSize: CGSize?,
        scale: CGFloat?
    ) -> UIImage? {
        guard let pixelSize = preferredRasterPixelSize(preferredSize, scale: scale) else {
            return UIImage(data: data)
        }
        let maxPixelDimension = max(pixelSize.width, pixelSize.height)
        return downsampledImage(from: data, maxPixelDimension: maxPixelDimension, scale: max(1, scale ?? 1))
            ?? UIImage(data: data)
    }

    nonisolated private static func decodedImageAsync(
        from data: Data,
        preferredSize: CGSize?,
        scale: CGFloat?
    ) async -> UIImage? {
        let result: CachedImageDecodeResult? = await BlockingIOExecutor.run {
            guard let image = decodedImage(from: data, preferredSize: preferredSize, scale: scale) else {
                return nil
            }
            return CachedImageDecodeResult(image: image, thumbnailDataToPersist: nil)
        }
        return result?.image
    }

    nonisolated private static func downsampledImage(
        from data: Data,
        maxPixelDimension: CGFloat,
        scale: CGFloat
    ) -> UIImage? {
        guard maxPixelDimension.isFinite, maxPixelDimension > 0 else { return nil }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixelDimension))
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }

    nonisolated private static func memoryCost(for image: UIImage) -> Int {
        let width = max(1, Int(ceil(image.size.width * image.scale)))
        let height = max(1, Int(ceil(image.size.height * image.scale)))
        return width * height * 4
    }

    private func setMemoryImage(_ image: UIImage, key: String) {
        memoryCache.withValue {
            $0.setObject(image, forKey: key as NSString, cost: Self.memoryCost(for: image))
        }
    }

    /// Plain URLRequest builder strictly for non-book-source images (no Legado source attached).
    private func buildPlainRequest(for descriptor: ImageRequestDescriptor) -> URLRequest? {
        guard let url = URL.smart(from: descriptor.urlString) else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: NetworkConstants.imageRequestTimeout)
        req.setValue(NetworkConstants.fullUserAgent, forHTTPHeaderField: "User-Agent")
        return req
    }

    private func resolveSource(for descriptor: ImageRequestDescriptor) async -> BookSource? {
        guard let sourceUrl = descriptor.sourceUrl else { return nil }
        return await SourceService.shared.getSource(byUrl: sourceUrl)
    }
    
    private func diskCachePath(for key: String) -> URL? {
        return cacheDirectory?.appendingPathComponent(key)
    }

    private func renderAndCacheSVG(for descriptor: ImageRequestDescriptor, preferredSize: CGSize?) async -> UIImage? {
        guard let renderSize = Self.resolvedSVGRenderSize(for: descriptor.urlString, preferredSize: preferredSize) else {
            return nil
        }

        let cacheKey = Self.svgRasterCacheKey(for: descriptor, size: renderSize)
        if let cached = await cachedImageAsync(for: descriptor, preferredSize: renderSize, scale: nil) {
            return cached
        }
        guard let svgData = Self.svgString(fromDataUrl: descriptor.urlString) else { return nil }

        let memoryCache = self.memoryCache
        let task = Self.svgRenderTasks.withValue { tasks -> Task<UIImage?, Never> in
            if let existing = tasks[cacheKey] {
                return existing
            }

            let newTask = Task<UIImage?, Never> {
                let perfStart = ReaderPerformanceTrace.now()
                var succeeded = false
                ReaderPerformanceTrace.log("event=svg.raster.begin key=\(cacheKey) size=\(Int(renderSize.width))x\(Int(renderSize.height))")
                defer {
                    _ = Self.svgRenderTasks.withValue { $0.removeValue(forKey: cacheKey) }
                    ReaderPerformanceTrace.log("event=svg.raster.end key=\(cacheKey) success=\(succeeded ? 1 : 0) totalMs=\(ReaderPerformanceTrace.ms(ReaderPerformanceTrace.now() - perfStart))")
                }

                let image: UIImage?
                do {
                    image = try await Self.svgRenderGate.withPermit {
                        await withCheckedContinuation { continuation in
                            Task { @MainActor in
                                InlineSVGImageRenderer.shared.renderAsync(svgData: svgData, size: renderSize) { image in
                                    continuation.resume(returning: image)
                                }
                            }
                        }
                    }
                } catch {
                    return nil
                }
                guard let image else { return nil }
                succeeded = true
                memoryCache.withValue {
                    $0.setObject(image, forKey: cacheKey as NSString, cost: Self.memoryCost(for: image))
                }
                // Persist before completing prefetch so memory eviction cannot lose the only copy.
                if let path = Self.svgDiskCachePath(for: cacheKey) {
                    let write = CachedImageDiskWrite(image: image, path: path)
                    await BlockingIOExecutor.run {
                        guard let data = write.image.pngData() else { return }
                        try? FileManager.default.createDirectory(at: write.path.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? data.write(to: write.path, options: .atomic)
                    }
                }
                return image
            }
            tasks[cacheKey] = newTask
            return newTask
        }

        return await task.value
    }

    nonisolated private static func svgDiskCachePath(for key: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BookCovers").appendingPathComponent(key)
    }

    nonisolated private static func resolvedSVGRenderSize(for urlString: String, preferredSize: CGSize?) -> CGSize? {
        if let preferredSize {
            let normalized = normalizedSVGRenderSize(preferredSize)
            if normalized.width > 0, normalized.height > 0 {
                return normalized
            }
        }

        guard let intrinsicSize = svgIntrinsicSize(fromDataUrl: urlString) else {
            return nil
        }
        let normalized = normalizedSVGRenderSize(intrinsicSize)
        guard normalized.width > 0, normalized.height > 0 else { return nil }
        return normalized
    }

    nonisolated private static func normalizedSVGRenderSize(_ size: CGSize) -> CGSize {
        CGSize(width: ceil(max(1, size.width)), height: ceil(max(1, size.height)))
    }

    nonisolated private static func svgRasterCacheKey(for descriptor: ImageRequestDescriptor, size: CGSize) -> String {
        let normalizedSize = normalizedSVGRenderSize(size)
        return stableCacheKey(for: "\(descriptor.cacheKeySeed)|svg=\(Int(normalizedSize.width))x\(Int(normalizedSize.height))")
    }

    nonisolated private static func firstSVGRootTag(in svgData: String) -> String? {
        let nsText = svgData as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard let match = svgTagRegex.firstMatch(in: svgData, range: fullRange) else {
            return nil
        }
        return nsText.substring(with: match.range)
    }

    nonisolated private static func extractAttribute(_ attribute: String, from tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: attribute)
        let patterns = [
            "\\b\(escaped)\\s*=\\s*\"([^\"]*)\"",
            "\\b\(escaped)\\s*=\\s*'([^']*)'"
        ]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let nsTag = tag as NSString
            let fullRange = NSRange(location: 0, length: nsTag.length)
            guard let match = regex.firstMatch(in: tag, range: fullRange), match.numberOfRanges >= 2 else { continue }
            return nsTag.substring(with: match.range(at: 1))
        }

        return nil
    }

    nonisolated private static func svgDimensionValue(from rawValue: String?) -> CGFloat? {
        guard let rawValue = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawValue.isEmpty,
              !rawValue.contains("%") else {
            return nil
        }
        guard let regex = try? NSRegularExpression(pattern: #"[-+]?\d*\.?\d+"#) else {
            return nil
        }
        let nsValue = rawValue as NSString
        let fullRange = NSRange(location: 0, length: nsValue.length)
        guard let match = regex.firstMatch(in: rawValue, range: fullRange) else {
            return nil
        }
        let value = nsValue.substring(with: match.range)
        guard let scalar = Double(value) else { return nil }
        return CGFloat(scalar)
    }

    nonisolated private static func logPreview(_ value: String?, maxLength: Int = 180) -> String {
        guard let value, !value.isEmpty else { return "-" }
        let singleLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if singleLine.count <= maxLength { return singleLine }
        return String(singleLine.prefix(maxLength)) + "..."
    }

    nonisolated private static func imageSizeDebugString(_ image: UIImage) -> String {
        "\(String(format: "%.1f", image.size.width))x\(String(format: "%.1f", image.size.height))"
    }
    
    private func loadFromDisk(key: String, preferredSize: CGSize?, scale: CGFloat?) -> UIImage? {
        guard let path = diskCachePath(for: key),
              let data = try? Data(contentsOf: path),
              let image = Self.decodedImage(from: data, preferredSize: preferredSize, scale: scale) else {
            return nil
        }
        return image
    }
    
    private func saveToDisk(image: UIImage, key: String) {
        guard let path = diskCachePath(for: key) else {
            return
        }
        let write = CachedImageDiskWrite(image: image, path: path)
        diskQueue.enqueue(priority: .utility) {
            await BlockingIOExecutor.run {
                guard let encoded = Self.encodedCacheData(for: write.image) else {
                    return
                }
                try? encoded.data.write(to: write.path, options: .atomic)
            }
        }
    }
}

@MainActor
private final class InlineSVGImageRenderer: NSObject {
    static let shared = InlineSVGImageRenderer()

    private var activeJobs: [UUID: (webView: WKWebView, delegate: InlineSVGNavigationDelegate, timeout: Task<Void, Never>, completion: (UIImage?) -> Void)] = [:]

    func renderAsync(svgData: String, size: CGSize, completion: @escaping (UIImage?) -> Void) {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear

        let jobID = UUID()
        let delegate = InlineSVGNavigationDelegate()
        delegate.onFinish = { [weak self, weak webView] in
            guard let self, let webView, self.activeJobs[jobID] != nil else { return }
            let snapshotConfig = WKSnapshotConfiguration()
            snapshotConfig.rect = CGRect(origin: .zero, size: size)
            snapshotConfig.afterScreenUpdates = true
            webView.takeSnapshot(with: snapshotConfig) { [weak self] image, _ in
                self?.finish(jobID, image: image)
            }
        }
        delegate.onFail = { [weak self] in
            self?.finish(jobID, image: nil)
        }

        let timeout = Task { [weak self] in
            do { try await RuntimeSleep.sleep(for: .seconds(10)) } catch { return }
            self?.finish(jobID, image: nil)
        }
        webView.navigationDelegate = delegate
        activeJobs[jobID] = (webView, delegate, timeout, completion)
        webView.loadHTMLString(makeHTML(svgData: svgData, size: size), baseURL: nil)
    }

    private func finish(_ jobID: UUID, image: UIImage?) {
        guard let job = activeJobs.removeValue(forKey: jobID) else { return }
        job.timeout.cancel()
        job.webView.navigationDelegate = nil
        job.webView.stopLoading()
        job.completion(image)
    }

    private nonisolated func makeHTML(svgData: String, size: CGSize) -> String {
        let width = Int(size.width)
        let height = Int(size.height)
        // A replaced image scales the SVG document, including SVGs without a viewBox.
        // Resizing an inline SVG viewport instead clips its original coordinates.
        let source = "data:image/svg+xml;base64," + Data(svgData.utf8).base64EncodedString()
        return """
<!DOCTYPE html><html><head>\
<meta name="viewport" content="width=\(width),initial-scale=1">\
<style>*{margin:0;padding:0}html,body{width:\(width)px;height:\(height)px;\
background:transparent;overflow:hidden}img{width:\(width)px;height:\(height)px;object-fit:contain;display:block}</style>\
</head><body><img src="\(source)"></body></html>
"""
    }
}

private final class InlineSVGNavigationDelegate: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    var onFail: (() -> Void)?

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let fail = onFail
        onFinish = nil
        onFail = nil
        fail?()
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handleTrustAllServerTrustChallenge(challenge)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let finish = onFinish
        onFinish = nil
        onFail = nil
        finish?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let fail = onFail
        onFinish = nil
        onFail = nil
        fail?()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let fail = onFail
        onFinish = nil
        onFail = nil
        fail?()
    }
}
