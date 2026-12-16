import SwiftUI
import UIKit

func readerPageContentStyleSignature(
    for settings: ReadingSettings
) -> Int {
    var hasher = Hasher()
    let font = settings.uiFont
    hasher.combine(settings.textAlignment.rawValue)
    hasher.combine(font.fontName)
    hasher.combine(font.pointSize)
    hasher.combine(settings.lineSpacing)
    hasher.combine(settings.paragraphSpacing)
    hasher.combine(settings.textIndent)
    hasher.combine(settings.letterSpacing)
    hasher.combine(settings.leftPageMargin)
    hasher.combine(settings.rightPageMargin)
    hasher.combine(settings.topInsetExtra)
    hasher.combine(settings.bottomInsetExtra)
    hasher.combine(settings.textStrokeWidth)
    hasher.combine(settings.paragraphSeparatorLines)
    hasher.combine(settings.textUnderlineEnabled)
    hasher.combine(settings.textUnderlineThicknessPt)
    hasher.combine(settings.textUnderlineOffsetPt)
    hasher.combine(settings.textUnderlinePattern.rawValue)
    hasher.combine(settings.textUnderlineMode.rawValue)
    hasher.combine(settings.textUnderlineColorHex ?? "__underline_follows_text__")
    hasher.combine(settings.isSimplifiedChinese)
    hasher.combine(settings.contentCustomizationVersion)
    hasher.combine(settings.activeChapterTitleConfig.renderHash(fontFamily: settings.fontFamily))
    return hasher.finalize()
}

func shouldApplyReaderPageLayoutUpdate(
    storedContentStyleSignature: Int,
    currentContentStyleSignature: Int
) -> Bool {
    storedContentStyleSignature == 0 || storedContentStyleSignature == currentContentStyleSignature
}

// MARK: - UIPageViewController 子类：延迟底部系统手势

class ReaderPageViewController: UIPageViewController {
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }
}

// MARK: - UIPageViewController 包装器

struct PageViewController: UIViewControllerRepresentable {
    let pages: [PageData]
    let currentPageIndex: Int
    @ObservedObject var settings: ReadingSettings
    let bookName: String
    let totalChapters: Int  // 总章节数（用于显示进度）
    let onTap: () -> Void
    let onSwipeUp: (() -> Void)?  // 上滑退出
    let onSwipeUpDown: (() -> Void)?  // 上滑再下滑打开目录
    let onSwipeUpProgress: ((ReaderGestureDismissState) -> Void)?  // 上滑退出交互状态
    let onSwipeUpCancel: (() -> Void)?  // 取消上滑退出
    let speechHighlight: ReaderSpeechHighlight
    let onPageCommitted: ((ReaderPageCommit) -> Void)?
    let onCommentTap: ((ParagraphComment, Int) -> Void)?
    let pageMode: ReadingSettings.PageMode
    let isDoublePageActive: Bool
    let menuVisible: Bool  // 菜单是否可见（可见时屏蔽翻页手势，仅保留中间区域切换菜单）
    let pageTurnCommand: ReaderPageTurnCommand?
    let openingPage: WebPageCurlViewController.OpeningPage?

    // 颜色版本号，用于触发 SwiftUI 更新
    let colorVersion: Int
    let isRebuildPending: Bool
    let contentStyleVersion: Int
    // Capture value inputs so widget edits update the representable without a reflow/version bump.
    let widgetConfiguration: ReaderWidgetConfiguration

    // 颜色参数用于触发 SwiftUI 更新
    let textColorHex: String
    let webSpeechHighlightColor: String

    init(
        pages: [PageData],
        currentPageIndex: Int,
        settings: ReadingSettings,
        bookName: String,
        totalChapters: Int = 0,
        speechHighlight: ReaderSpeechHighlight = .none,
        colorVersion: Int = 0,
        isRebuildPending: Bool = false,
        isDoublePageActive: Bool = false,
        menuVisible: Bool = false,
        pageTurnCommand: ReaderPageTurnCommand? = nil,
        openingPage: WebPageCurlViewController.OpeningPage? = nil,
        onTap: @escaping () -> Void,
        onSwipeUp: (() -> Void)? = nil,
        onSwipeUpDown: (() -> Void)? = nil,
        onSwipeUpProgress: ((ReaderGestureDismissState) -> Void)? = nil,
        onSwipeUpCancel: (() -> Void)? = nil,
        onPageCommitted: ((ReaderPageCommit) -> Void)? = nil,
        onCommentTap: ((ParagraphComment, Int) -> Void)? = nil
    ) {
        self.pages = pages
        self.currentPageIndex = currentPageIndex
        self.settings = settings
        self.bookName = bookName
        self.totalChapters = totalChapters
        self.speechHighlight = speechHighlight
        self.colorVersion = colorVersion
        self.isRebuildPending = isRebuildPending
        self.contentStyleVersion = settings.cachedContentStyleSignature(readerPageContentStyleSignature(for:))
        self.widgetConfiguration = ReaderWidgetConfiguration(settings: settings)
        self.pageMode = settings.pageMode
        self.isDoublePageActive = isDoublePageActive
        self.menuVisible = menuVisible
        self.pageTurnCommand = pageTurnCommand
        self.openingPage = openingPage
        self.onTap = onTap
        self.onSwipeUp = onSwipeUp
        self.onSwipeUpDown = onSwipeUpDown
        self.onSwipeUpProgress = onSwipeUpProgress
        self.onSwipeUpCancel = onSwipeUpCancel
        self.onPageCommitted = onPageCommitted
        self.onCommentTap = onCommentTap
        // 提取颜色值使 SwiftUI 能检测变化
        self.textColorHex = settings.cachedTextColorHex
        self.webSpeechHighlightColor = speechHighlight.pageIndex != nil
            ? "#" + Color(settings.ttsHighlightUIColor).toHex()
            : ""
    }

    func makeUIViewController(context: Context) -> WebPageCurlViewController {
        let controller = WebPageCurlViewController(mode: pageMode, previousCommandID: pageTurnCommand?.id ?? 0, openingPage: openingPage)
        controller.update(self)
        applyReaderUserInterfaceStyle(to: controller)
        return controller
    }

    func updateUIViewController(_ controller: WebPageCurlViewController, context: Context) {
        applyReaderUserInterfaceStyle(to: controller)
        controller.updatePageMode(pageMode)
        controller.update(self)
    }

    static func dismantleUIViewController(_ controller: WebPageCurlViewController, coordinator: Void) {
        controller.stop()
    }

    private func applyReaderUserInterfaceStyle(to controller: WebPageCurlViewController) {
        let style: UIUserInterfaceStyle = settings.isDarkMode ? .dark : .light
        if controller.overrideUserInterfaceStyle != style {
            controller.overrideUserInterfaceStyle = style
        }
        if controller.isViewLoaded, controller.view.overrideUserInterfaceStyle != style {
            controller.view.overrideUserInterfaceStyle = style
        }
    }
}
