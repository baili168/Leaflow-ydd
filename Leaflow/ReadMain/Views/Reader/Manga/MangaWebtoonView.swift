import SwiftUI

/// 条漫模式 SwiftUI 包装 — 跨章节无缝连续滚动
struct MangaWebtoonView: UIViewControllerRepresentable {
    @ObservedObject var vm: MangaReaderViewModel
    let onCenterTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(lastChapterIndex: vm.currentChapterIndex)
    }

    func makeUIViewController(context: Context) -> MangaWebtoonViewController {
        let vc = MangaWebtoonViewController()
        vc.pages = vm.webtoonPages
        vc.initialPageIndex = vm.webtoonIndexForCurrentPosition() ?? vm.currentPageIndex
        vc.onCenterTap = onCenterTap
        vc.onPageChange = { [weak vm] index in
            Task { @MainActor in
                vm?.saveWebtoonProgress(at: index)
            }
        }
        vc.onNearEnd = { [weak vm] in
            vm?.loadAndAppendNextForWebtoon()
        }
        vc.onReachEnd = { [weak vm] in
            vm?.loadAndAppendNextForWebtoon()
        }
        vc.onScrollEnd = { [weak vm] in
            vm?.saveProgress()
        }
        context.coordinator.lastChapterIndex = vm.currentChapterIndex
        return vc
    }

    func updateUIViewController(_ vc: MangaWebtoonViewController, context: Context) {
        let newPages = vm.webtoonPages
        let chapterChanged = vm.currentChapterIndex != context.coordinator.lastChapterIndex

        let currentIDs = vc.pages.map(\.id)
        let newIDs = newPages.map(\.id)
        if !currentIDs.isEmpty, newIDs.starts(with: currentIDs), newIDs.count > currentIDs.count {
            let appended = Array(newPages.suffix(from: vc.pages.count))
            Logger.warning("[webtoon] update APPEND +\(appended.count) cur=\(currentIDs.count) tot=\(newIDs.count)", module: .reader)
            vc.appendPages(appended)
        } else if currentIDs != newIDs {
            Logger.warning("[webtoon] update RELOAD old=\(currentIDs.count) new=\(newIDs.count) chChanged=\(chapterChanged)", module: .reader)
            vc.pages = newPages
            vc.reloadData(pages: newPages)
        }

        vc.onCenterTap = onCenterTap
        context.coordinator.lastChapterIndex = vm.currentChapterIndex

        let target = vm.webtoonIndexForCurrentPosition() ?? vm.currentPageIndex
        if target != context.coordinator.lastPageIndex || chapterChanged {
            Logger.warning("[webtoon] update scrollTo \(target) chChanged=\(chapterChanged) scroll=\(vc.isUserScrolling)", module: .reader)
            context.coordinator.lastPageIndex = target
            // 只在非滚动状态（外部导航）时强制滚页，自然滑动跨越章节不加干预
            if !vc.isUserScrolling {
                vc.scrollToPage(target, animated: false)
            }
        }
    }

    class Coordinator {
        var lastPageIndex: Int
        var lastChapterIndex: Int

        init(lastChapterIndex: Int) {
            self.lastPageIndex = 0
            self.lastChapterIndex = lastChapterIndex
        }
    }
}
