import Combine
import Foundation

/// 换源搜索缓存管理器
/// ★ 只缓存展示列表所需的最小数据，不缓存完整 Book 对象和搜索状态集合
@MainActor
final class ChangeSourceCache: ObservableObject {
    
    /// 最大缓存条目数（只缓存 1 本书的换源结果，切换书籍时自动淘汰）
    private let maxEntries = 1
    
    /// 轻量级搜索结果（保留展示字段和 Legado variable transport，不持有 intro 等大字段）
    struct SourceItem: Equatable {
        let bookUrl: String
        let bookname: String
        let author: String?
        let bookSourceUrl: String?
        let lastChapter: String?
        let coverUrl: String?
        let variable: String?
        
        /// 从 Book 提取最小字段（通过 String(...) 深拷贝，断开 NSString 桥接）
        init(from book: Book) {
            self.bookUrl = String(book.bookUrl)
            self.bookname = String(book.bookname)
            self.author = book.author.map { String($0) }
            self.bookSourceUrl = book.bookSourceUrl.map { String($0) }
            self.lastChapter = book.lastChapter.map { String($0) }
            self.coverUrl = book.coverUrl.map { String($0) }
            self.variable = book.variable.map { String($0) }
        }
        
        /// 还原为 Book（用于换源回调）
        func toBook() -> Book {
            Book(
                bookUrl: bookUrl,
                bookname: bookname,
                author: author,
                coverUrl: coverUrl,
                lastChapter: lastChapter,
                bookSourceUrl: bookSourceUrl,
                variable: variable
            )
        }
    }
    
    /// 缓存条目 — 只保存结果列表和完成状态，不保存 searchedSourceUrls 等大集合
    struct CacheEntry {
        /// 搜索结果（轻量级）
        var results: [SourceItem] = []
        /// 搜索是否完成
        var isCompleted: Bool = false
        /// 已搜索配置数
        var searchedCount: Int = 0
        /// 总配置数
        var totalCount: Int = 0
    }
    
    /// 按书籍ID缓存
    @Published private var cache: [String: CacheEntry] = [:]
    /// LRU 访问顺序
    @Published private var accessOrder: [String] = []
    
    /// 获取缓存
    func entry(for bookId: String) -> CacheEntry? {
        guard let entry = cache[bookId] else { return nil }
        accessOrder.removeAll { $0 == bookId }
        accessOrder.append(bookId)
        return entry
    }
    
    /// 更新缓存
    func updateEntry(for bookId: String, _ entry: CacheEntry) {
        cache[bookId] = entry
        accessOrder.removeAll { $0 == bookId }
        accessOrder.append(bookId)
        evictIfNeeded()
    }
    
    /// 清除指定书籍的缓存
    func clearEntry(for bookId: String) {
        cache.removeValue(forKey: bookId)
        accessOrder.removeAll { $0 == bookId }
    }
    
    /// 清除所有缓存
    func clearAll() {
        cache.removeAll()
        accessOrder.removeAll()
    }
    
    /// LRU 淘汰
    private func evictIfNeeded() {
        while cache.count > maxEntries, let oldest = accessOrder.first {
            cache.removeValue(forKey: oldest)
            accessOrder.removeFirst()
        }
    }
}
