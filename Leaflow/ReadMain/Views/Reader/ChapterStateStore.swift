import SwiftUI
import Combine

struct ReaderChapterPageRange: Sendable, Equatable {
    var start: Int
    var end: Int
    var count: Int

    init(start: Int, end: Int, count: Int) {
        self.start = start
        self.end = end
        self.count = count
    }

    init(_ tuple: (start: Int, end: Int, count: Int)) {
        self.init(start: tuple.start, end: tuple.end, count: tuple.count)
    }

    var tuple: (start: Int, end: Int, count: Int) {
        (start: start, end: end, count: count)
    }
}

struct ReaderRenderSnapshot: Sendable {
    var pages: [PageData]
    var currentPageIndex: Int
    private var chapterPageRanges: [Int: ReaderChapterPageRange]
    var currentChapterIndex: Int
    var revision: UInt64

    var chapterPageMeta: [Int: (start: Int, end: Int, count: Int)] {
        get {
            chapterPageRanges.mapValues { $0.tuple }
        }
        set {
            chapterPageRanges = Self.makeRanges(from: newValue)
        }
    }

    init(
        pages: [PageData] = [],
        currentPageIndex: Int = 0,
        chapterPageMeta: [Int: (start: Int, end: Int, count: Int)] = [:],
        currentChapterIndex: Int = 0,
        revision: UInt64 = 0
    ) {
        self.pages = pages
        self.currentPageIndex = currentPageIndex
        self.chapterPageRanges = Self.makeRanges(from: chapterPageMeta)
        self.currentChapterIndex = currentChapterIndex
        self.revision = revision
    }

    private init(
        pages: [PageData],
        currentPageIndex: Int,
        chapterPageRanges: [Int: ReaderChapterPageRange],
        currentChapterIndex: Int,
        revision: UInt64
    ) {
        self.pages = pages
        self.currentPageIndex = currentPageIndex
        self.chapterPageRanges = chapterPageRanges
        self.currentChapterIndex = currentChapterIndex
        self.revision = revision
    }

    private static func makeRanges(
        from meta: [Int: (start: Int, end: Int, count: Int)]
    ) -> [Int: ReaderChapterPageRange] {
        meta.mapValues(ReaderChapterPageRange.init)
    }

    func replacing(
        pages: [PageData]? = nil,
        currentPageIndex: Int? = nil,
        chapterPageMeta: [Int: (start: Int, end: Int, count: Int)]? = nil,
        currentChapterIndex: Int? = nil
    ) -> ReaderRenderSnapshot {
        ReaderRenderSnapshot(
            pages: pages ?? self.pages,
            currentPageIndex: currentPageIndex ?? self.currentPageIndex,
            chapterPageRanges: chapterPageMeta.map(Self.makeRanges(from:)) ?? chapterPageRanges,
            currentChapterIndex: currentChapterIndex ?? self.currentChapterIndex,
            revision: revision &+ 1
        )
    }
}

// MARK: - ChapterStateStore
//
// 阅读器「章节/页面状态」的唯一所有者。
//
// 设计目标
// --------
// 过去 pages / currentPageIndex / chapterPageMeta / chapterContents / chapterPages /
// loadedChapterIndices / failedChapterIndices 七个字段散落在 ReaderViewModel 上，
// 由 refresh / preload / boundary load / rebuild 各路 Task 自由读写，
// 极易产生：
//   - 状态漂移（.loaded 但 loadedChapterIndices 没同步；.failed 但错误占位页没生成）
//   - 瞬时空洞（先清空再写入的中间态被其他任务的 await 捕获）
//   - "一直加载中"（load 链路早退时章节留在 .loading 状态，没有兜底）
//
// Store 将这些写入收拢到一组**带不变式保证**的 API：
//   - `markLoading(...)` / `markLoaded(...)` / `markFailed(...)` / `markLoadingPlaceholder(...)`
//     同步维护 `chapterContents`、`chapterPages`（占位页）、`loaded/failed` 索引集合；
//   - `setChapterPages(...)` / `removeChapterPages(...)`
//     只修改分页结果，不触碰加载状态；
//   - `commitPages(...)` 是 `pages` / `currentPageIndex` / `chapterPageMeta` 的唯一写入口，
//     内建"挤出当前章节"防御。
//
// Store 通过 ObservableObject 发布状态变化。ReaderViewModel 转发此 store 的通知，
// 因而现有 View 可继续通过 ReaderViewModel 的代理属性读取章节和页面状态。
@MainActor
final class ChapterStateStore: ObservableObject {

    // MARK: - Render-layer state (驱动 SwiftUI 渲染)

    private var pendingLogicalPageRebase: (oldIndex: Int, newIndex: Int, layoutId: String)?

    /// 渲染层的单一快照。`pages/currentPageIndex/chapterPageMeta/currentChapterIndex`
    /// 对外仍保持旧访问点，但提交时应尽量一次替换整个快照，避免 SwiftUI 看到半更新组合。
    private var storedRenderSnapshot = ReaderRenderSnapshot()
    @Published private(set) var renderSnapshotRevision: UInt64 = 0

    var renderSnapshot: ReaderRenderSnapshot {
        get {
            _ = renderSnapshotRevision
            return storedRenderSnapshot
        }
        set {
            storedRenderSnapshot = newValue
            renderSnapshotRevision = newValue.revision
        }
    }

    /// 当前合并后的全部页面
    var pages: [PageData] {
        get { renderSnapshot.pages }
        set { renderSnapshot = renderSnapshot.replacing(pages: newValue) }
    }
    /// 当前页在 `pages` 中的绝对索引
    var currentPageIndex: Int {
        get { renderSnapshot.currentPageIndex }
        set {
            let oldValue = renderSnapshot.currentPageIndex
            renderSnapshot = renderSnapshot.replacing(currentPageIndex: newValue)
            logPageIndexChange(oldValue: oldValue, newValue: newValue)
        }
    }
    /// 每个章节在 pages 中的页面范围与总页数
    var chapterPageMeta: [Int: (start: Int, end: Int, count: Int)] {
        get { renderSnapshot.chapterPageMeta }
        set { renderSnapshot = renderSnapshot.replacing(chapterPageMeta: newValue) }
    }
    /// 用户当前"所在"的章节索引。通常由 commitPages 从 pages[currentPageIndex] 自动同步。
    var currentChapterIndex: Int {
        get { renderSnapshot.currentChapterIndex }
        set { renderSnapshot = renderSnapshot.replacing(currentChapterIndex: newValue) }
    }

    private func logPageIndexChange(oldValue: Int, newValue: Int) {
            #if DEBUG
            guard newValue != oldValue else { return }
            let pageInfo = renderSnapshot.pages[safe: newValue]
            let oldInfo = renderSnapshot.pages[safe: oldValue]
            Logger.debug(
                "pageIndex \(oldValue) → \(newValue) (pages=\(renderSnapshot.pages.count)) " +
                "old=ch\(oldInfo?.chapterIndex ?? -1)p\(oldInfo?.pageIndex ?? -1) " +
                "new=ch\(pageInfo?.chapterIndex ?? -1)p\(pageInfo?.pageIndex ?? -1)",
                module: .reader
            )
            #endif
    }

    func consumePendingLogicalPageRebase(oldIndex: Int, newIndex: Int) -> Bool {
        guard let pending = pendingLogicalPageRebase,
              pending.oldIndex == oldIndex,
              pending.newIndex == newIndex else {
            return false
        }
        pendingLogicalPageRebase = nil
        #if DEBUG
        Logger.debug(
            "[ReaderBlankTrace] event=chapterStore.logicalRebase.consumed old=\(oldIndex) new=\(newIndex) layout=\(pending.layoutId)",
            module: .reader
        )
        #endif
        return true
    }

    // MARK: - Chapter-layer state (分章节的加载/分页)

    /// 每个章节的加载状态
    @Published var chapterContents: [Int: ChapterLoadState] = [:]
    /// 每个章节的分页结果（占位页在这里也会占一页）
    @Published var chapterPages: [Int: [PageData]] = [:]
    /// 已有可用内容（磁盘/内存）的章节索引集合；用于目录云下载图标、搜索等 UI 判断
    @Published var loadedChapterIndices: Set<Int> = []
    /// 当前处于失败态的章节索引集合；用于跳过重试、目录标记等
    var failedChapterIndices: Set<Int> = []

    isolated deinit {
        // Release render state safely on MainActor during teardown.
        storedRenderSnapshot = ReaderRenderSnapshot()
    }

    // MARK: - Chapter state transitions (原子 API)

    /// 将章节置为 .loading，可选地写入加载占位页
    func markLoading(chapterIndex: Int, title: String, installPlaceholderPage: Bool) {
        chapterContents[chapterIndex] = .loading(title: title)
        failedChapterIndices.remove(chapterIndex)
        if installPlaceholderPage {
            installLoadingPlaceholder(chapterIndex: chapterIndex, title: title)
        }
        Logger.debug(
            "[ChapterStore] markLoading ch\(chapterIndex) placeholder=\(installPlaceholderPage ? 1 : 0) title=\(String(title.prefix(20)))",
            module: .reader
        )
        assertInvariants()
    }

    func installLoadingPlaceholder(chapterIndex: Int, title: String) {
        chapterPages[chapterIndex] = [
            PageData(
                chapterIndex: chapterIndex,
                pageIndex: 0,
                content: "",
                chapterTitle: title,
                isFirstPageOfChapter: true,
                chapterTotalPages: 1,
                isLoadingPlaceholder: true
            )
        ]
    }

    /// 将章节置为 .loaded，清除旧的分页结果（强制重分页）并更新索引集合
    func markLoaded(chapterIndex: Int, text: String, comments: [ParagraphComment]?) {
        chapterContents[chapterIndex] = .loaded(text: text, comments: comments)
        chapterPages.removeValue(forKey: chapterIndex)
        loadedChapterIndices.insert(chapterIndex)
        failedChapterIndices.remove(chapterIndex)
        Logger.debug(
            "[ChapterStore] markLoaded ch\(chapterIndex) text=\(text.count) comments=\(comments?.count ?? 0)",
            module: .reader
        )
        assertInvariants()
    }

    /// 将章节置为 .failed，并写入错误占位页
    func markFailed(chapterIndex: Int, errorText: String, chapterTitle: String) {
        chapterContents[chapterIndex] = .failed(displayText: errorText)
        failedChapterIndices.insert(chapterIndex)
        loadedChapterIndices.remove(chapterIndex)
        chapterPages[chapterIndex] = [
            PageData(
                chapterIndex: chapterIndex,
                pageIndex: 0,
                content: errorText,
                chapterTitle: chapterTitle,
                isFirstPageOfChapter: true,
                chapterTotalPages: 1,
                isErrorPlaceholder: true
            )
        ]
        Logger.warning(
            "[ChapterStore] markFailed ch\(chapterIndex) title=\(String(chapterTitle.prefix(20))) error=\(String(errorText.prefix(60)))",
            module: .reader
        )
        assertInvariants()
    }

    /// 直接设置分页结果（来自 paginator）
    func setChapterPages(_ chapterIndex: Int, pages: [PageData]) {
        chapterPages[chapterIndex] = pages
        Logger.debug(
            "[ChapterStore] setChapterPages ch\(chapterIndex) count=\(pages.count) first=\(pageSummary(pages.first)) last=\(pageSummary(pages.last))",
            module: .reader
        )
        ReaderPageDebug.logPageSet(
            event: "chapterStore.setChapterPages",
            pages: pages,
            targetIndex: pages.indices.first,
            extra: "chapter=\(chapterIndex)"
        )
    }

    /// 使所有章节的分页结果失效（rebuild 场景，保留加载态和内容）
    func invalidateAllPages() {
        chapterPages.removeAll()
    }

    /// 完全移除一个章节的加载/分页记录（trim / refreshAfterPay 等场景）
    func forgetChapter(_ chapterIndex: Int) {
        chapterContents.removeValue(forKey: chapterIndex)
        chapterPages.removeValue(forKey: chapterIndex)
        failedChapterIndices.remove(chapterIndex)
        // ★ loadedChapterIndices 不在这里移除——磁盘缓存还在，保留让目录能跳过云图标
    }

    /// 清空所有章节状态（替换规则版本变更 / 换源 等场景）
    func clearAllChapters(keepLoadedIndices: Bool = false) {
        chapterContents.removeAll()
        chapterPages.removeAll()
        failedChapterIndices.removeAll()
        if !keepLoadedIndices {
            loadedChapterIndices.removeAll()
        }
    }

    /// 清空渲染层 pages 状态（不触碰 chapter 层）
    func resetRenderState() {
        pendingLogicalPageRebase = nil
        renderSnapshot = renderSnapshot.replacing(
            pages: [],
            currentPageIndex: 0,
            chapterPageMeta: [:]
        )
    }

    // MARK: - Page commit (pages / currentPageIndex / chapterPageMeta 的唯一写入)

    enum PageCommitReason {
        /// 正常重分页：要求新 pages 必须仍覆盖当前阅读章节
        case refresh
        /// 用户主动跳转：允许 pages 不再覆盖旧章节（跳章、pendingJump 消费等）
        case jump
    }

    /// 原子提交页面状态
    ///
    /// - Returns: 提交是否落地。`false` 表示被"挤出当前章节"防御拦截，旧状态保留。
    @discardableResult
    func commitPages(
        newPages: [PageData],
        targetIndex: Int,
        newMeta: [Int: (start: Int, end: Int, count: Int)],
        oldChapterIndex: Int,
        reason: PageCommitReason
    ) -> Bool {
        pendingLogicalPageRebase = nil
        let requestedTargetIndex = max(0, min(targetIndex, max(0, newPages.count - 1)))
        Logger.debug(
            "[ChapterStore] commit request reason=\(commitReasonLabel(reason)) oldChapter=\(oldChapterIndex) target=\(targetIndex) newPages=\(newPages.count) targetPage=\(pageSummary(newPages[safe: requestedTargetIndex])) metaCount=\(newMeta.count)",
            module: .reader
        )
        ReaderPageDebug.logPageSet(
            event: "chapterStore.commit.request",
            pages: newPages,
            targetIndex: requestedTargetIndex,
            extra: "reason=\(commitReasonLabel(reason)) oldChapter=\(oldChapterIndex) oldVisible=\(ReaderPageDebug.pageSummary(pages[safe: currentPageIndex])) oldPages=\(pages.count)"
        )
        // 防御：refresh 场景下新 pages 必须仍覆盖当前阅读章节，否则保留旧 pages 避免闪白
        if case .refresh = reason, !pages.isEmpty, newMeta[oldChapterIndex] == nil {
            Logger.warning("commitPages: newPages 缺少当前章节 \(oldChapterIndex)，保留旧 pages 避免闪白 (newCount=\(newPages.count))", module: .reader)
            ReaderPageDebug.logDisplay(
                event: "chapterStore.commit.rejectedMissingOldChapter",
                index: currentPageIndex,
                pages: pages,
                extra: "oldChapter=\(oldChapterIndex) rejectedTarget=\(requestedTargetIndex) rejectedWindow=\(ReaderPageDebug.windowSummary(newPages, around: requestedTargetIndex))"
            )
            return false
        }

        let clampedIndex = requestedTargetIndex
        let oldPageIndex = renderSnapshot.currentPageIndex
        let oldSnapshot = renderSnapshot
        let resolvedChapterIndex = newPages[safe: clampedIndex]?.chapterIndex ?? oldSnapshot.currentChapterIndex
        let oldVisiblePage = oldSnapshot.pages[safe: oldPageIndex]
        let newVisiblePage = newPages[safe: clampedIndex]
        let isLogicalPageRebase = {
            guard case .refresh = reason,
                  oldPageIndex != clampedIndex,
                  let oldVisiblePage,
                  let newVisiblePage,
                  !oldVisiblePage.isLoadingPlaceholder,
                  !oldVisiblePage.isErrorPlaceholder,
                  !newVisiblePage.isLoadingPlaceholder,
                  !newVisiblePage.isErrorPlaceholder,
                  oldVisiblePage.hasSameRenderableState(as: newVisiblePage) else {
                return false
            }
            return true
        }()

        // 渲染快照一次替换，避免 SwiftUI 看到 pages/index/meta 的半更新组合。
        renderSnapshot = ReaderRenderSnapshot(
            pages: newPages,
            currentPageIndex: clampedIndex,
            chapterPageMeta: newMeta,
            currentChapterIndex: resolvedChapterIndex,
            revision: oldSnapshot.revision &+ 1
        )
        if isLogicalPageRebase, let newVisiblePage {
            pendingLogicalPageRebase = (
                oldIndex: oldPageIndex,
                newIndex: clampedIndex,
                layoutId: newVisiblePage.layoutId
            )
            #if DEBUG
            Logger.debug(
                "[ReaderBlankTrace] event=chapterStore.commit.logicalRebase oldIndex=\(oldPageIndex) newIndex=\(clampedIndex) page=\(ReaderPageDebug.pageSummary(newVisiblePage)) oldPages=\(oldSnapshot.pages.count) newPages=\(newPages.count)",
                module: .reader
            )
            #endif
        }
        logPageIndexChange(oldValue: oldPageIndex, newValue: clampedIndex)

        Logger.debug(
            "[ChapterStore] commit applied oldPageIndex=\(oldPageIndex) current=\(pageSummary(pages[safe: currentPageIndex])) currentChapter=\(currentChapterIndex)",
            module: .reader
        )
        ReaderPageDebug.logDisplay(
            event: "chapterStore.commit.applied",
            index: currentPageIndex,
            pages: pages,
            extra: "oldPageIndex=\(oldPageIndex) currentChapter=\(currentChapterIndex)"
        )
        return true
    }

    // MARK: - Invariants

    /// 调试构建下检查状态一致性，生产构建为空实现。
    @inline(__always)
    private func assertInvariants() {
        #if DEBUG
        for (idx, state) in chapterContents {
            switch state {
            case .loaded:
                assert(loadedChapterIndices.contains(idx), "chapter \(idx) .loaded 但不在 loadedChapterIndices")
                assert(!failedChapterIndices.contains(idx), "chapter \(idx) .loaded 但在 failedChapterIndices")
            case .failed:
                assert(failedChapterIndices.contains(idx), "chapter \(idx) .failed 但不在 failedChapterIndices")
            case .loading:
                // loading 不应在 failedIndices 中（否则无法触发重试）
                assert(!failedChapterIndices.contains(idx), "chapter \(idx) .loading 但在 failedChapterIndices")
            }
        }
        #endif
    }

    @inline(__always)
    private func pageSummary(_ page: PageData?) -> String {
        guard let page else { return "nil" }
        return "ch\(page.chapterIndex)p\(page.pageIndex)[L\(page.isLoadingPlaceholder ? 1 : 0) E\(page.isErrorPlaceholder ? 1 : 0)]"
    }

    @inline(__always)
    private func commitReasonLabel(_ reason: PageCommitReason) -> String {
        switch reason {
        case .refresh:
            return "refresh"
        case .jump:
            return "jump"
        }
    }
}
