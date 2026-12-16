import Foundation
import Combine

// MARK: - 阅读统计服务

/// 持久化阅读统计数据（基于 `AppDatabase.reading_records` 原子增量 upsert，零全文件覆盖竞态）
@MainActor
class ReadingStatisticsService: ObservableObject {
    static let shared = ReadingStatisticsService()

    private let database: AppDatabase

    /// 所有阅读记录（按 bookFingerprint + date 唯一）
    @Published var records: [ReadingRecord] = []

    private let readySignal = AsyncReadySignal()
    @Published private(set) var isReady = false

    func waitUntilReady() async {
        if isReady { return }
        await readySignal.wait()
    }

    // MARK: - 初始化

    init(database: AppDatabase = .shared) {
        self.database = database
        Task {
            await loadRecords()
            isReady = true
            await readySignal.signal()
        }
    }

    private func loadRecords(replaceMemory: Bool = false) async {
        let db = database
        await db.flushPendingWrites()
        let loaded: [ReadingRecord] = await BlockingIOExecutor.run {
            db.fetchAllReadingRecords()
        }
        if replaceMemory || records.isEmpty {
            records = loaded
        } else {
            // Merge startup snapshot without clobbering records recorded while initial load was in flight.
            var byKey: [String: ReadingRecord] = [:]
            for r in loaded {
                byKey["\(r.bookFingerprint)|\(r.date)"] = r
            }
            for live in records {
                let k = "\(live.bookFingerprint)|\(live.date)"
                if let prev = byKey[k] {
                    byKey[k] = live.modifiedAt >= prev.modifiedAt ? live : prev
                } else {
                    byKey[k] = live
                }
            }
            records = Array(byKey.values)
        }
        Logger.info("[ReadingStats] 加载 \(records.count) 条阅读记录", module: .general)
    }

    /// 备份恢复写入 SQLite 后热重载内存记录。
    func reloadFromDisk() async {
        await loadRecords(replaceMemory: true)
    }

    // MARK: - 记录会话

    /// 每日目标（分钟），0 表示未设定
    var dailyGoalMinutes: Int {
        get { UserDefaults.standard.integer(forKey: "dailyGoalMinutes") }
        set { UserDefaults.standard.set(newValue, forKey: "dailyGoalMinutes") }
    }

    /// 记录一次阅读会话结束时的数据（单条 SQL 原子增量更新）
    func recordSession(
        bookFingerprint: String,
        bookName: String,
        durationSeconds: Int,
        pageCount: Int,
        chapterCount: Int,
        estimatedCharCount: Int
    ) {
        guard durationSeconds > 0 else { return }

        let dateKey = Self.todayKey()
        let now = Date()
        database.enqueueWrite { db in
            do {
                try db.incrementReadingSession(
                    bookFingerprint: bookFingerprint,
                    bookName: bookName,
                    date: dateKey,
                    durationSeconds: durationSeconds,
                    pageCount: pageCount,
                    chapterCount: chapterCount,
                    estimatedCharCount: estimatedCharCount,
                    modifiedAt: now
                )
            } catch {
                Logger.error(error, context: "写入阅读统计", module: .general)
            }
        }

        if let index = records.firstIndex(where: { $0.bookFingerprint == bookFingerprint && $0.date == dateKey }) {
            records[index].durationSeconds += durationSeconds
            records[index].pageCount += pageCount
            records[index].chapterCount += chapterCount
            records[index].estimatedCharCount += estimatedCharCount
            records[index].modifiedAt = now
        } else {
            records.append(ReadingRecord(
                bookFingerprint: bookFingerprint,
                bookName: bookName,
                date: dateKey,
                durationSeconds: durationSeconds,
                pageCount: pageCount,
                chapterCount: chapterCount,
                estimatedCharCount: estimatedCharCount,
                modifiedAt: now
            ))
        }

        Logger.info("[ReadingStats] 记录会话: \(bookName), \(durationSeconds)s, \(pageCount)页", module: .general)
    }

    /// 记录一次听书会话（单条 SQL 原子增量更新）
    func recordListeningSession(
        bookFingerprint: String,
        bookName: String,
        listeningSeconds: Int
    ) {
        guard listeningSeconds > 0 else { return }

        let dateKey = Self.todayKey()
        let now = Date()
        database.enqueueWrite { db in
            do {
                try db.incrementListeningSession(
                    bookFingerprint: bookFingerprint,
                    bookName: bookName,
                    date: dateKey,
                    listeningSeconds: listeningSeconds,
                    modifiedAt: now
                )
            } catch {
                Logger.error(error, context: "写入听书统计", module: .general)
            }
        }

        if let index = records.firstIndex(where: { $0.bookFingerprint == bookFingerprint && $0.date == dateKey }) {
            records[index].listeningSeconds += listeningSeconds
            records[index].modifiedAt = now
        } else {
            records.append(ReadingRecord(
                bookFingerprint: bookFingerprint,
                bookName: bookName,
                date: dateKey,
                listeningSeconds: listeningSeconds,
                modifiedAt: now
            ))
        }

        Logger.info("[ReadingStats] 记录听书: \(bookName), \(listeningSeconds)s", module: .general)
    }

    // MARK: - 查询 API
    
    /// 获取日期范围内的每日统计
    func dailyStats(lastDays: Int) -> [DailyStat] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -(lastDays - 1), to: Date())!
        let cutoffKey = Self.dateKey(for: cutoff)
        
        var allDates: [String] = []
        for i in 0..<lastDays {
            if let date = Calendar.current.date(byAdding: .day, value: -(lastDays - 1 - i), to: Date()) {
                allDates.append(Self.dateKey(for: date))
            }
        }
        
        let filtered = records.filter { $0.date >= cutoffKey }
        var grouped: [String: DailyStat] = [:]
        
        for record in filtered {
            if var stat = grouped[record.date] {
                stat.totalSeconds += record.durationSeconds
                stat.totalListeningSeconds += record.listeningSeconds
                stat.totalPages += record.pageCount
                stat.totalChars += record.estimatedCharCount
                stat.bookCount += 1
                grouped[record.date] = stat
            } else {
                grouped[record.date] = DailyStat(
                    date: record.date,
                    totalSeconds: record.durationSeconds,
                    totalListeningSeconds: record.listeningSeconds,
                    totalPages: record.pageCount,
                    totalChars: record.estimatedCharCount,
                    bookCount: 1
                )
            }
        }
        
        return allDates.map { dateKey in
            grouped[dateKey] ?? DailyStat(date: dateKey, totalSeconds: 0, totalListeningSeconds: 0, totalPages: 0, totalChars: 0, bookCount: 0)
        }
    }
    
    /// 按书籍汇总统计
    func bookStats() -> [BookStat] {
        var grouped: [String: BookStat] = [:]
        
        for record in records {
            if var stat = grouped[record.bookFingerprint] {
                stat.totalSeconds += record.durationSeconds
                stat.totalListeningSeconds += record.listeningSeconds
                stat.totalPages += record.pageCount
                stat.totalChars += record.estimatedCharCount
                stat.dayCount += 1
                grouped[record.bookFingerprint] = stat
            } else {
                grouped[record.bookFingerprint] = BookStat(
                    bookFingerprint: record.bookFingerprint,
                    bookName: record.bookName,
                    totalSeconds: record.durationSeconds,
                    totalListeningSeconds: record.listeningSeconds,
                    totalPages: record.pageCount,
                    totalChars: record.estimatedCharCount,
                    dayCount: 1
                )
            }
        }
        
        return grouped.values.sorted { ($0.totalSeconds + $0.totalListeningSeconds) > ($1.totalSeconds + $1.totalListeningSeconds) }
    }
    
    /// 指定年月的每日统计
    func dailyStats(year: Int, month: Int) -> [DailyStat] {
        let calendar = Calendar.current
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        guard let startDate = calendar.date(from: components),
              let range = calendar.range(of: .day, in: .month, for: startDate) else { return [] }
        
        var allDates: [String] = []
        for day in range {
            var dc = DateComponents()
            dc.year = year
            dc.month = month
            dc.day = day
            if let date = calendar.date(from: dc) {
                allDates.append(Self.dateKey(for: date))
            }
        }
        
        let monthRecords = records.filter { allDates.contains($0.date) }
        var grouped: [String: DailyStat] = [:]
        
        for record in monthRecords {
            if var stat = grouped[record.date] {
                stat.totalSeconds += record.durationSeconds
                stat.totalListeningSeconds += record.listeningSeconds
                stat.totalPages += record.pageCount
                stat.totalChars += record.estimatedCharCount
                stat.bookCount += 1
                grouped[record.date] = stat
            } else {
                grouped[record.date] = DailyStat(
                    date: record.date,
                    totalSeconds: record.durationSeconds,
                    totalListeningSeconds: record.listeningSeconds,
                    totalPages: record.pageCount,
                    totalChars: record.estimatedCharCount,
                    bookCount: 1
                )
            }
        }
        
        return allDates.map { dateKey in
            grouped[dateKey] ?? DailyStat(date: dateKey, totalSeconds: 0, totalListeningSeconds: 0, totalPages: 0, totalChars: 0, bookCount: 0)
        }
    }
    
    /// 今年阅读的书籍数
    func booksThisYear() -> Int {
        let yearPrefix = "\(Calendar.current.component(.year, from: Date()))-"
        return Set(records.filter { $0.date.hasPrefix(yearPrefix) }.map { $0.bookFingerprint }).count
    }
    
    /// 今年累计时长（秒）
    func totalSecondsThisYear() -> Int {
        let yearPrefix = "\(Calendar.current.component(.year, from: Date()))-"
        return records.filter { $0.date.hasPrefix(yearPrefix) }.reduce(0) { $0 + $1.durationSeconds + $1.listeningSeconds }
    }
    
    /// 历史最长连续天数
    func longestStreak() -> Int {
        let activeDates = Set(records.filter { ($0.durationSeconds + $0.listeningSeconds) >= 60 }.map { $0.date })
        guard !activeDates.isEmpty else { return 0 }
        let sorted = activeDates.sorted()
        var maxStreak = 1
        var current = 1
        for i in 1..<sorted.count {
            if let prev = Self.date(from: sorted[i - 1]),
               let cur = Self.date(from: sorted[i]),
               Calendar.current.dateComponents([.day], from: prev, to: cur).day == 1 {
                current += 1
                maxStreak = max(maxStreak, current)
            } else {
                current = 1
            }
        }
        return maxStreak
    }
    
    /// 年度每月汇总 (返回12个元素)
    func monthlyBreakdown(year: Int) -> [(month: Int, totalSeconds: Int, totalListeningSeconds: Int, books: Int)] {
        let yearPrefix = "\(year)-"
        let yearRecords = records.filter { $0.date.hasPrefix(yearPrefix) }
        
        return (1...12).map { month in
            let monthPrefix = String(format: "%04d-%02d-", year, month)
            let monthRecords = yearRecords.filter { $0.date.hasPrefix(monthPrefix) }
            let totalSec = monthRecords.reduce(0) { $0 + $1.durationSeconds }
            let totalListen = monthRecords.reduce(0) { $0 + $1.listeningSeconds }
            let books = Set(monthRecords.map { $0.bookFingerprint }).count
            return (month: month, totalSeconds: totalSec, totalListeningSeconds: totalListen, books: books)
        }
    }
    
    /// 年度阅读书目标
    var yearlyGoalBooks: Int {
        get { UserDefaults.standard.integer(forKey: "readingStats_yearlyGoalBooks") }
        set { UserDefaults.standard.set(newValue, forKey: "readingStats_yearlyGoalBooks") }
    }
    
    /// 计算连续阅读天数（从今天往回数，阅读或听书 ≥ 60 秒均算）
    func streakDays() -> Int {
        let allDates = Set(records.filter { ($0.durationSeconds + $0.listeningSeconds) >= 60 }.map { $0.date })
        guard !allDates.isEmpty else { return 0 }
        
        var streak = 0
        var checkDate = Date()
        
        for _ in 0..<365 {
            let key = Self.dateKey(for: checkDate)
            if allDates.contains(key) {
                streak += 1
            } else {
                break
            }
            checkDate = Calendar.current.date(byAdding: .day, value: -1, to: checkDate)!
        }
        
        return streak
    }
    
    /// 总览统计
    func totalStats() -> TotalStat {
        let totalSeconds = records.reduce(0) { $0 + $1.durationSeconds }
        let totalListeningSeconds = records.reduce(0) { $0 + $1.listeningSeconds }
        let totalPages = records.reduce(0) { $0 + $1.pageCount }
        let totalChars = records.reduce(0) { $0 + $1.estimatedCharCount }
        let totalBooks = Set(records.map { $0.bookFingerprint }).count
        let totalDays = Set(records.filter { ($0.durationSeconds + $0.listeningSeconds) >= 60 }.map { $0.date }).count
        let streak = streakDays()
        
        return TotalStat(
            totalSeconds: totalSeconds,
            totalListeningSeconds: totalListeningSeconds,
            totalPages: totalPages,
            totalChars: totalChars,
            totalBooks: totalBooks,
            totalDays: totalDays,
            streakDays: streak
        )
    }
    
    /// 今日已阅读秒数
    func todaySeconds() -> Int {
        let today = Self.todayKey()
        return records.filter { $0.date == today }.reduce(0) { $0 + $1.durationSeconds }
    }
    
    /// 今日已听书秒数
    func todayListeningSeconds() -> Int {
        let today = Self.todayKey()
        return records.filter { $0.date == today }.reduce(0) { $0 + $1.listeningSeconds }
    }
    
    /// 今日目标完成进度 (0.0 ~ 1.0+)
    func todayProgress() -> Double {
        guard dailyGoalMinutes > 0 else { return 0 }
        let todayTotal = todaySeconds() + todayListeningSeconds()
        return Double(todayTotal) / Double(dailyGoalMinutes * 60)
    }
    
    // MARK: - 数据管理

    /// 清空所有统计数据
    func clearAllRecords() {
        records.removeAll()
        database.enqueueWrite { db in
            do {
                try db.deleteAllReadingRecords()
                Logger.info("[ReadingStats] 已清空所有统计记录", module: .general)
            } catch {
                Logger.error(error, context: "清空阅读统计", module: .general)
            }
        }
    }

    // MARK: - 工具方法
    
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
    
    static func todayKey() -> String {
        dateFormatter.string(from: Date())
    }
    
    static func dateKey(for date: Date) -> String {
        dateFormatter.string(from: date)
    }
    
    /// 将日期键解析为 Date
    static func date(from key: String) -> Date? {
        dateFormatter.date(from: key)
    }
}
