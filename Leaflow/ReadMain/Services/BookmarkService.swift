import Foundation
import Combine

/// 书签管理服务（由 `AppDatabase.bookmarks` 提供原子 SQLite 事务存储，零并发覆盖风险）。
@MainActor
class BookmarkService: ObservableObject {
    static let shared = BookmarkService()

    private let database: AppDatabase
    private let readySignal = AsyncReadySignal()
    @Published private(set) var isReady = false
    /// 轻量按 `bookKey` 分组的内存缓存，增删即时同步。
    @Published private var cache: [String: [Bookmark]] = [:]

    func waitUntilReady() async {
        if isReady { return }
        await readySignal.wait()
    }

    init(database: AppDatabase = .shared) {
        self.database = database
        self.cache = database.fetchAllBookmarksGrouped()
        self.isReady = true
        Task { await readySignal.signal() }
    }

    func reloadFromDisk() {
        cache = database.fetchAllBookmarksGrouped()
    }

    // MARK: - Public API（单一清晰 `bookKey` 契约，删除死重载）

    /// 添加书签
    /// - Parameters:
    ///   - bookKey: 书签分组键（网络书使用 `contentFingerprint`，本地书使用 `localBook.id`）
    ///   - bookUrl: 书籍原始 URL
    @discardableResult
    func addBookmark(bookKey: String, bookUrl: String, name: String, chapterIndex: Int, position: Double) -> Bool {
        guard !bookKey.isEmpty else { return false }
        let bookmark = Bookmark(
            id: UUID().uuidString,
            bookUrl: bookUrl,
            name: name,
            chapterIndex: chapterIndex,
            chapterPos: position,
            createTime: Date()
        )
        do {
            try database.insertBookmark(bookmark, bookKey: bookKey)
            cache[bookKey, default: []].append(bookmark)
            return true
        } catch {
            Logger.error(error, context: "添加书签", module: .bookService)
            return false
        }
    }

    /// 获取某本书的所有书签
    func getBookmarks(bookKey: String) -> [Bookmark] {
        cache[bookKey] ?? []
    }

    /// 删除指定索引书签
    func deleteBookmark(bookKey: String, at index: Int) {
        guard var list = cache[bookKey], list.indices.contains(index) else { return }
        let target = list.remove(at: index)
        do {
            try database.deleteBookmark(id: target.id)
            cache[bookKey] = list.isEmpty ? nil : list
        } catch {
            Logger.error(error, context: "删除书签", module: .bookService)
        }
    }

    /// 按 ID 删除书签
    func deleteBookmark(bookKey: String, id: String) {
        do {
            try database.deleteBookmark(id: id)
            if var list = cache[bookKey] {
                list.removeAll { $0.id == id }
                cache[bookKey] = list.isEmpty ? nil : list
            }
        } catch {
            Logger.error(error, context: "删除书签", module: .bookService)
        }
    }

    /// 清理指定 `bookKey` 下的全部书签（删书联动调用）
    func purgeBookmarks(bookKey: String) {
        guard !bookKey.isEmpty else { return }
        cache.removeValue(forKey: bookKey)
    }
}
