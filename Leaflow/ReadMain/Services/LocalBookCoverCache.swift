import Combine
import Foundation
import UIKit

/// 本地书籍封面懒加载缓存
/// 使用 NSCache 自动响应系统内存压力进行淘汰；磁盘读写统一经由串行 `ioQueue` + `BlockingIOExecutor`，
/// 并以 per-bookId 单调版本号彻底消除 `loadCover` 与 `removeCover`/`saveCover` 的删除复活竞态。
@MainActor
class LocalBookCoverCache: ObservableObject {
    static let shared = LocalBookCoverCache()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let coverDirectory: URL
    private let ioQueue = AsyncSerialQueue()
    @Published private var mutationVersion: [String: UInt64] = [:]

    private init() {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        coverDirectory = documentsPath
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent("_covers", isDirectory: true)

        if !FileManager.default.fileExists(atPath: coverDirectory.path) {
            try? FileManager.default.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
        }

        memoryCache.countLimit = 50
        memoryCache.totalCostLimit = 30 * 1024 * 1024 // 30MB
    }

    private func coverFileURL(for bookId: String) -> URL {
        coverDirectory.appendingPathComponent("\(bookId).jpg")
    }

    /// 异步加载封面：内存缓存 → 排空待写队列后在 `BlockingIOExecutor` 读盘并解码 → 校验版本回填内存
    func loadCover(for bookId: String) async -> UIImage? {
        if let cached = memoryCache.object(forKey: bookId as NSString) {
            return cached
        }
        let versionBefore = mutationVersion[bookId] ?? 0
        await ioQueue.drain()
        guard !Task.isCancelled, (mutationVersion[bookId] ?? 0) == versionBefore else {
            return memoryCache.object(forKey: bookId as NSString)
        }
        let url = coverFileURL(for: bookId)
        let decoded: UIImage? = await BlockingIOExecutor.run {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }

        guard let decoded else { return nil }
        // 若读盘期间发生了 removeCover/saveCover，不回写旧封面，彻底杜绝删后复活。
        guard (mutationVersion[bookId] ?? 0) == versionBefore else {
            return memoryCache.object(forKey: bookId as NSString)
        }
        memoryCache.setObject(decoded, forKey: bookId as NSString)
        return decoded
    }

    /// 保存封面到磁盘并放入内存缓存（串行队列 + `BlockingIOExecutor` + atomic 写入）
    func saveCover(data: Data, for bookId: String) {
        mutationVersion[bookId, default: 0] &+= 1
        let url = coverFileURL(for: bookId)
        if let image = UIImage(data: data) {
            memoryCache.setObject(image, forKey: bookId as NSString)
        }
        ioQueue.enqueue(priority: .utility) {
            await BlockingIOExecutor.run {
                if let image = UIImage(data: data),
                   let jpegData = image.jpegData(compressionQuality: 0.8) {
                    try? jpegData.write(to: url, options: .atomic)
                } else {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }

    /// 删除封面（磁盘 + 内存，与保存操作在同一串行队列严格保序）
    func removeCover(for bookId: String) {
        mutationVersion[bookId, default: 0] &+= 1
        memoryCache.removeObject(forKey: bookId as NSString)
        let url = coverFileURL(for: bookId)
        ioQueue.enqueue(priority: .utility) {
            await BlockingIOExecutor.run {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// 封面文件是否存在（先查内存缓存，减少冷盘访问）
    func coverExists(for bookId: String) -> Bool {
        if memoryCache.object(forKey: bookId as NSString) != nil {
            return true
        }
        return FileManager.default.fileExists(atPath: coverFileURL(for: bookId).path)
    }
}
