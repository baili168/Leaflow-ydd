import os
import SwiftUI
import UIKit
import WebKit

final class WebPageCurlViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    final class OpeningPage {
        fileprivate let bounds: CGRect
        fileprivate let mode: ReadingSettings.PageMode
        fileprivate let settings: WebViewVerticalScrollSettingsPayload
        fileprivate var faces: [OpeningFace]

        fileprivate init(bounds: CGRect, mode: ReadingSettings.PageMode, settings: WebViewVerticalScrollSettingsPayload, faces: [OpeningFace]) {
            self.bounds = bounds
            self.mode = mode
            self.settings = settings
            self.faces = faces
        }
    }

    fileprivate struct OpeningFace {
        let document: WebPageCurlDocument
        let pageIndex: Int
        let body: WebPageCurlWebView
        let glassSlots: [WebPageCurlGlassSlot]
    }

    private nonisolated struct SpokenHighlight: Equatable, Sendable {
        let range: NSRange?
        let title: Bool
        let color: String
    }

    private nonisolated struct Face: Equatable, Sendable {
        let page: PageData
        let document: WebPageCurlDocument
        let frame: CGRect
        let highlight: SpokenHighlight?

        @MainActor var presentation: WebPageCurlWebView.PagePresentation {
            WebPageCurlWebView.PagePresentation(
                index: page.pageIndex, highlight: highlight?.range,
                highlightColor: highlight?.color ?? "", highlightsTitle: highlight?.title == true
            )
        }

        func hasSameBody(as other: Self) -> Bool {
            document == other.document && frame == other.frame && page.pageIndex == other.page.pageIndex
        }
    }

    private struct BackStyle: Equatable, Sendable {
        let isSingleSided: Bool
        let showsText: Bool
        let samplingScale: CGFloat

        @MainActor
        init(settings: ReadingSettings) {
            isSingleSided = settings.pageCurlSingleSided
            showsText = !settings.pageCurlSingleSided && settings.pageCurlBackTextEnabled
            samplingScale = settings.pageCurlBackSampling.targetScale
        }
    }

    private struct Appearance: Equatable, Sendable {
        private let identity = UUID()
        let webSettings: WebViewVerticalScrollSettingsPayload
        let paperColor: UIColor
        let paperImage: UIImage?
        let backStyle: BackStyle
        let textColor: UIColor
        let textColorHex: String
        let readingFont: UIFont
        let isDarkMode: Bool

        @MainActor
        init(settings: ReadingSettings) {
            webSettings = WebViewVerticalScrollPayloadFactory.settingsPayload(
                from: settings,
                allowsNativeGlassCards: true
            )
            paperColor = settings.bgUIColor
            paperImage = settings.backgroundUIImage
            backStyle = BackStyle(settings: settings)
            textColor = settings.textUIColor
            textColorHex = settings.textColor.toHex()
            readingFont = settings.uiFont
            isDarkMode = settings.isDarkMode
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            if lhs.identity == rhs.identity { return true }
            return lhs.webSettings == rhs.webSettings
                && lhs.paperColor == rhs.paperColor
                && lhs.paperImage === rhs.paperImage
                && lhs.backStyle == rhs.backStyle
                && lhs.textColorHex == rhs.textColorHex
                && lhs.isDarkMode == rhs.isDarkMode
                && lhs.readingFont == rhs.readingFont
        }

        @MainActor
        func applyPaper(to surface: UIView) -> UIImageView? {
            surface.backgroundColor = paperColor
            guard let paperImage else { return nil }
            let background = UIImageView(image: paperImage)
            background.contentMode = .scaleAspectFill
            background.clipsToBounds = true
            background.frame = surface.bounds
            background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            surface.addSubview(background)
            return background
        }
    }

    private nonisolated struct BackSnapshotFace: @unchecked Sendable {
        let frame: CGRect
        let image: UIImage
    }

    /// 后台线程背面合成器：将透明页面截图与主题纸底/背景图一次压平为单层不透明 CGImage（opaque = true）。
    /// 对带自定义背景图的主题缓存按目标尺寸预缩放后的底图 CGImage，避免每页重复缩放整张高清大图。
    private enum BackPageCompositor {
        private nonisolated final class CachedPaperRaster: @unchecked Sendable {
            let size: CGSize
            let scale: CGFloat
            /// Retains the source `UIImage` reference so pointer addresses cannot be recycled (eliminating ObjectIdentifier ABA cache hits).
            let paperImage: UIImage
            let paperColor: UIColor
            let cgImage: CGImage

            nonisolated init(size: CGSize, scale: CGFloat, paperImage: UIImage, paperColor: UIColor, cgImage: CGImage) {
                self.size = size
                self.scale = scale
                self.paperImage = paperImage
                self.paperColor = paperColor
                self.cgImage = cgImage
            }
        }

        private nonisolated static let paperRasterCache = LockedState<CachedPaperRaster?>(nil)

        nonisolated private static func preScaledPaperRaster(
            size: CGSize,
            scale: CGFloat,
            paperColor: UIColor,
            paperImage: UIImage
        ) -> CGImage? {
            if let cached = paperRasterCache.withValue({ $0 }),
               cached.size == size,
               cached.scale == scale,
               cached.paperImage === paperImage,
               cached.paperColor == paperColor {
                return cached.cgImage
            }
            let imageSize = paperImage.size
            guard imageSize.width > 0, imageSize.height > 0 else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            format.preferredRange = .standard
            let raster = UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.setFillColor(paperColor.cgColor)
                context.cgContext.fill(CGRect(origin: .zero, size: size))
                let fillScale = max(size.width / imageSize.width, size.height / imageSize.height)
                let drawSize = CGSize(width: imageSize.width * fillScale, height: imageSize.height * fillScale)
                let drawRect = CGRect(
                    x: (size.width - drawSize.width) * 0.5,
                    y: (size.height - drawSize.height) * 0.5,
                    width: drawSize.width,
                    height: drawSize.height
                )
                paperImage.draw(in: drawRect)
            }
            guard let cgImage = raster.cgImage else { return nil }
            paperRasterCache.withValue {
                $0 = CachedPaperRaster(
                    size: size,
                    scale: scale,
                    paperImage: paperImage,
                    paperColor: paperColor,
                    cgImage: cgImage
                )
            }
            return cgImage
        }

        nonisolated static func compose(
            bounds: CGRect,
            paperColor: UIColor,
            paperImage: UIImage?,
            faces: [BackSnapshotFace],
            scale: CGFloat
        ) -> UIImage? {
            guard bounds.width >= 1, bounds.height >= 1 else { return nil }
            let paperRaster = paperImage.flatMap {
                preScaledPaperRaster(size: bounds.size, scale: scale, paperColor: paperColor, paperImage: $0)
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            format.preferredRange = .standard
            let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
            return renderer.image { rendererContext in
                let cgContext = rendererContext.cgContext
                let fullRect = CGRect(origin: .zero, size: bounds.size)
                if let paperRaster {
                    // CGContext.draw 默认按左下角原点绘制 CGImage，不过背景铺满对称且与原图方向一致：翻转一次保持正向
                    cgContext.saveGState()
                    cgContext.translateBy(x: 0, y: bounds.height)
                    cgContext.scaleBy(x: 1, y: -1)
                    cgContext.draw(paperRaster, in: fullRect)
                    cgContext.restoreGState()
                } else {
                    cgContext.setFillColor(paperColor.cgColor)
                    cgContext.fill(fullRect)
                }

                for face in faces {
                    guard face.frame.width >= 1, face.frame.height >= 1 else { continue }
                    face.image.draw(in: face.frame)
                }
            }
        }
    }

    private struct Spread: Equatable, Sendable {
        let key: PageCurlPageKey
        var faces: [Face]
        let appearance: Appearance

        func hasSameBody(as other: Self) -> Bool {
            key == other.key && appearance == other.appearance && faces.count == other.faces.count
                && zip(faces, other.faces).allSatisfy { $0.hasSameBody(as: $1) }
        }
    }

    /// 单层不透明背面视图：零子 VC、零子视图、零 Alpha 混合，直接把压平后的 1.0× 不透明位图挂到 layer.contents。
    private final class Back: UIViewController {
        weak var front: Front?
        private weak var paperFallback: UIImageView?

        init(front: Front, bounds: CGRect, image: UIImage?) {
            self.front = front
            super.init(nibName: nil, bundle: nil)
            view.frame = bounds
            view.isOpaque = true
            view.isUserInteractionEnabled = false
            view.backgroundColor = front.spread.appearance.paperColor
            if let image {
                applyImage(image)
            } else {
                paperFallback = front.spread.appearance.applyPaper(to: view)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func setImage(_ image: UIImage) {
            applyImage(image)
        }

        private func applyImage(_ image: UIImage) {
            paperFallback?.removeFromSuperview()
            paperFallback = nil
            view.layer.contents = image.cgImage
            view.layer.contentsScale = image.scale
            view.layer.contentsGravity = .resize
        }
    }

    private final class Front: UIViewController {
        var spread: Spread
        let bodies: [WebPageCurlWebView]
        var faceGlassSlots: [[WebPageCurlGlassSlot]]
        let commentGlassOverlay = WebPageCurlCommentGlassOverlay()
        let widgets = WebPageCurlWidgetOverlay()
        private weak var paperBackground: UIView?
        var dirtyFaces = Set<Int>()
        private var backStorage: Back?
        private var backImage: UIImage?
        private var backCapturedSpread: Spread?
        private var backCompositeTask: Task<Void, Never>?
        private var backComposingSpread: Spread?
        private var backCompositeGeneration: UInt64 = 0

        init(
            spread: Spread,
            bodies: [WebPageCurlWebView],
            faceGlassSlots: [[WebPageCurlGlassSlot]],
            bounds: CGRect,
            input: PageViewController
        ) {
            self.spread = spread
            self.bodies = bodies
            self.faceGlassSlots = faceGlassSlots
            super.init(nibName: nil, bundle: nil)
            view.frame = bounds
            paperBackground = spread.appearance.applyPaper(to: view)
            for (face, body) in zip(spread.faces, bodies) {
                body.view.frame = face.frame
                view.addSubview(body.view)
            }
            commentGlassOverlay.attach(to: self)
            widgets.attach(to: self)
            widgets.show(page: spread.faces[0].page, input: input)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func syncCommentGlassOverlay(onSelect: @escaping (Int, Int) -> Void) {
            guard spread.appearance.webSettings.nativeGlassCommentCards else {
                commentGlassOverlay.update(
                    placements: [],
                    readingFont: spread.appearance.readingFont,
                    textColor: spread.appearance.textColor,
                    textColorHex: spread.appearance.textColorHex,
                    isDarkMode: spread.appearance.isDarkMode,
                    onSelect: onSelect
                )
                return
            }
            var placements: [WebPageCurlCommentGlassOverlay.Placement] = []
            for (faceIndex, face) in spread.faces.enumerated() {
                guard let slots = faceGlassSlots[safe: faceIndex], !slots.isEmpty else { continue }
                for slot in slots {
                    guard let payloadComment = face.document.payload.comments[safe: slot.commentIndex],
                          let presentation = payloadComment.presentation else {
                        continue
                    }
                    let frameInFront = slot.rect.offsetBy(dx: face.frame.minX, dy: face.frame.minY)
                    placements.append(.init(
                        faceIndex: faceIndex,
                        commentIndex: slot.commentIndex,
                        frame: frameInFront,
                        presentation: presentation,
                        hasAction: payloadComment.clickActionScript?.isEmpty == false
                    ))
                }
            }
            commentGlassOverlay.update(
                placements: placements,
                readingFont: spread.appearance.readingFont,
                textColor: spread.appearance.textColor,
                textColorHex: spread.appearance.textColorHex,
                isDarkMode: spread.appearance.isDarkMode,
                onSelect: onSelect
            )
        }

        var needsBackImage: Bool { backImage == nil || backCapturedSpread != spread }
        var isComposingBack: Bool { backCompositeTask != nil && backComposingSpread == spread }

        func beginBackComposite(for targetSpread: Spread, makeTask: (UInt64) -> Task<Void, Never>) {
            backCompositeTask?.cancel()
            backCompositeGeneration &+= 1
            let generation = backCompositeGeneration
            backComposingSpread = targetSpread
            backCompositeTask = makeTask(generation)
        }

        func finishBackComposite(_ image: UIImage?, for capturedSpread: Spread, generation: UInt64) {
            if backCompositeGeneration == generation {
                backCompositeTask = nil
                backComposingSpread = nil
            }
            if let image {
                setBackImage(image, for: capturedSpread)
            }
        }

        func setBackImage(_ image: UIImage, for capturedSpread: Spread) {
            guard spread == capturedSpread else { return }
            backImage = image
            backCapturedSpread = capturedSpread
            if let backStorage {
                backStorage.setImage(image)
            } else {
                backStorage = Back(front: self, bounds: view.bounds, image: image)
            }
        }

        func clearBackResources() {
            backCompositeTask?.cancel()
            backCompositeTask = nil
            backComposingSpread = nil
            backCompositeGeneration &+= 1
            backStorage = nil
            backImage = nil
            backCapturedSpread = nil
        }

        func back() -> Back {
            if let backStorage { return backStorage }
            let back = Back(front: self, bounds: view.bounds, image: backImage)
            backStorage = back
            return back
        }

        /// 重新挂回被临时搬去 staging 的 WebView：放在纸底图之上即可（各页互不重叠）。
        func attachBody(at index: Int) {
            let body = bodies[index].view
            if let paperBackground, paperBackground.superview === view {
                view.insertSubview(body, aboveSubview: paperBackground)
            } else {
                view.insertSubview(body, at: 0)
            }
        }
    }

    private final class FlatPager: UIViewController {
        let renderer: ReaderTwoPageRenderer

        init(style: PageTransitionStyle, settlementAnimator: any ReaderPageSettlementAnimating) {
            renderer = ReaderTwoPageRenderer(transitionStyle: style, settlementAnimator: settlementAnimator)
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidLoad() {
            super.viewDidLoad()
            renderer.install(in: self)
        }
    }

    private struct Preparation: Equatable {
        let current: PageCurlPageKey
        let spreads: [Spread]
    }

    private struct PageTurnRequest {
        enum Input {
            case tap
            case swipe(velocity: CGFloat)
        }

        var direction: ReaderPageTurnDirection
        let input: Input
        /// 合并后的步数：仿真卷页下连点只排一次转场，一次卷到第 N 页
        var steps = 1
    }

    /// 其余动画模式：点按翻页的结算动画上限
    private static let tapSettleDuration: TimeInterval = 0.1

    private var mode: ReadingSettings.PageMode
    private let pager: ReaderPageViewController?
    private let flatPager: FlatPager?
    private var openingPage: OpeningPage?
    private var slideGesture = SlidePageTurnGestureDriver()
    private var immediateGesture = ImmediatePageTurnGestureDriver()
    private var isDraggingPage = false
    private var pendingTurns: [PageTurnRequest] = []
    private var isConsumingPageTurn = false
    /// 连点节奏 → 卷页速度（连点越快卷页越快，见 PageCurlBurstPacer）
    private var turnPacer = PageCurlBurstPacer()
    /// 正在卷的那一次所在的图层和它自带的倍速，用于中途提速与settle后还原时钟
    private var timedCurl: (layer: CALayer, builtInSpeed: Float)?
    /// 翻页动画期间占着一条高刷请求，短冷却后释放，避免快翻反复掉档（见 ReaderPageTurnFrameRate）
    let turnFrameRate = ReaderPageTurnFrameRate(cooldown: .milliseconds(250))
    /// 仿真快翻后且前方已有充足就绪页时，等短静止间隙再补齐尾部窗口，避免 takeSnapshot 撞上下一卷
    private static let postTurnPreparationDelay: RuntimeDuration = .milliseconds(160)
    private var settlingPageKey: PageCurlPageKey?
    private var turnPreparation: (target: PageCurlPageKey, direction: ReaderPageTurnDirection)?
    private var canPrepareDuringTurn: Bool {
        (turnStart == nil || settlingPageKey != nil) && !isTrackingNativePagePan
    }
    private weak var horizontalPan: UIPanGestureRecognizer?
    private let staging = UIView()
    private var idleBodies: [WebPageCurlWebView] = []
    private var lastPreparation: Preparation?
    private var lastBounds = CGRect.zero
    private let activity = UIActivityIndicatorView(style: .medium)
    private let retry = UIButton(type: .system)
    private var parentInput: PageViewController?
    private var appearance: Appearance?
    private var resolver = PageCurlPageResolver(pages: [], isSpreadMode: false)
    private var front: Front?
    private var prepared: [PageCurlPageKey: Front] = [:]
    private var statusDocuments: [String: (PageData, WebPageCurlDocument)] = [:]
    private var worker: Task<Void, Never>?
    private var deferredPreparationTask: Task<Void, Never>?
    private var frontBackSnapshotTask: Task<Void, Never>?
    private var frontBackSnapshotToken = UUID()
    private var refreshingKey: PageCurlPageKey?
    private var needsPreparation = false
    private var needsWebContentRecovery = false
    private var turnStart: PageCurlPageKey?
    private var turnResolver: PageCurlPageResolver?
    private var nativeCurlPages = Set<PageCurlPageKey>()
    private var unacknowledgedCommits: [PageCurlPageKey] = []
    private var selections = Set<Int>()
    private var commandBuffer: ReaderPageTurnCommandBuffer
    private weak var verticalPan: UIPanGestureRecognizer?
    private var verticalSwipeDidReachUp = false

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }

    /// 平铺模式（滑动/上下滑/横滑）有自己的转场渲染器；立即翻页和仿真卷页不走它。
    private var animatesFlatTurns: Bool { mode != .none }
    /// 上下滑动：翻页手势走纵轴，上滑关闭阅读页的手势让给翻页
    private var turnsVertically: Bool { mode == .verticalSlide }

    init(
        mode: ReadingSettings.PageMode = .pageCurl,
        previousCommandID: Int = 0,
        openingPage: OpeningPage? = nil,
        curlPager: ReaderPageViewController? = nil,
        settlementAnimator: any ReaderPageSettlementAnimating = UIKitReaderPageSettlementAnimator()
    ) {
        self.mode = mode
        self.openingPage = openingPage
        // Commands stored by SwiftUI predate this presentation and may already have completed.
        commandBuffer = ReaderPageTurnCommandBuffer(lastConsumedCommandID: previousCommandID)
        switch mode {
        case .pageCurl:
            pager = curlPager ?? ReaderPageViewController(
                transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue]
            )
            flatPager = nil
        case .slide, .verticalSlide, .horizontalScroll, .none:
            pager = nil
            flatPager = FlatPager(style: mode.flatTransitionStyle ?? .none, settlementAnimator: settlementAnimator)
        case .verticalScroll:
            preconditionFailure("Vertical scrolling uses WebViewVerticalScrollViewController")
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.clipsToBounds = true
        view.backgroundColor = appearance?.paperColor
        staging.frame = view.bounds
        staging.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        staging.isUserInteractionEnabled = false
        staging.accessibilityElementsHidden = true
        view.addSubview(staging)
        if let pager {
            attachPager(pager)
            pager.view.backgroundColor = appearance?.paperColor
            pager.delegate = self
            pager.dataSource = self
            pager.isDoubleSided = !(appearance?.backStyle.isSingleSided ?? false)
            for tap in pager.gestureRecognizers.compactMap({ $0 as? UITapGestureRecognizer }) {
                tap.isEnabled = false
            }
            for pan in nativePagePans {
                pan.addTarget(self, action: #selector(nativePagePanChanged(_:)))
            }
        } else if let flatPager {
            attachPager(flatPager)
            flatPager.view.backgroundColor = appearance?.paperColor
            let pagePan = UIPanGestureRecognizer(target: self, action: #selector(pannedHorizontally(_:)))
            horizontalPan = pagePan
            pagePan.delegate = self
            view.addGestureRecognizer(pagePan)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pannedVertically(_:)))
        verticalPan = pan
        pan.delegate = self
        view.addGestureRecognizer(pan)

        activity.translatesAutoresizingMaskIntoConstraints = false
        retry.translatesAutoresizingMaskIntoConstraints = false
        retry.titleLabel?.numberOfLines = 0
        retry.titleLabel?.textAlignment = .center
        retry.addTarget(self, action: #selector(retryPreparation), for: .touchUpInside)
        retry.isHidden = true
        view.addSubview(activity)
        view.addSubview(retry)
        NSLayoutConstraint.activate([
            activity.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activity.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            retry.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retry.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            retry.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32)
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil
        )
        updateGestureAvailability()
    }

    private func attachPager(_ controller: UIViewController) {
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard lastBounds != view.bounds else { return }
        lastBounds = view.bounds
        parentInput?.settings.updateWidgetLayoutMetrics(from: view)
        schedulePreparation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        parentInput?.settings.updateWidgetLayoutMetrics(from: view)
        if front == nil { schedulePreparation() }
        else if needsWebContentRecovery { startPreparationIfNeeded() }
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard needsWebContentRecovery, let scene = notification.object as? UIWindowScene,
              scene === viewIfLoaded?.window?.windowScene else { return }
        startPreparationIfNeeded()
    }

    private func contentProcessDidTerminate(for candidate: Front) {
        guard parentInput != nil, front === candidate || prepared[candidate.spread.key] === candidate else { return }
        Logger.warning("[WebPageCurl] WebKit content process terminated", module: .reader)
        if front === candidate {
            selections.removeAll()
        }
        lastPreparation = nil
        needsWebContentRecovery = true
        updateGestureAvailability()
        schedulePreparation()
    }

    func updatePageMode(_ mode: ReadingSettings.PageMode) {
        guard mode != self.mode, mode.pagedSurfaceIdentity == self.mode.pagedSurfaceIdentity,
              let style = mode.flatTransitionStyle, let flatPager else { return }

        self.mode = mode
        flatPager.renderer.updateTransitionStyle(style)
        slideGesture = SlidePageTurnGestureDriver()
        pendingTurns.removeAll()
        if turnStart != nil {
            endTurn(displayed: nil)
        }
    }

    func update(_ input: PageViewController) {
        let old = parentInput
        let previousRequestedPage = old.flatMap { resolver.key(at: $0.currentPageIndex) }
        let pagesChanged = !readerPagesShareStorage(resolver.pages, input.pages)
            || resolver.isSpreadMode != input.isDoublePageActive
        if pagesChanged {
            resolver = PageCurlPageResolver(pages: input.pages, isSpreadMode: input.isDoublePageActive)
        }
        parentInput = input
        let requestedPage = resolver.key(at: input.currentPageIndex)
        let isAcknowledgedCommit: Bool
        if let requestedPage, requestedPage == unacknowledgedCommits.last {
            unacknowledgedCommits.removeAll()
            isAcknowledgedCommit = true
        } else if requestedPage != previousRequestedPage {
            if let requestedPage, let index = unacknowledgedCommits.firstIndex(of: requestedPage) {
                unacknowledgedCommits.removeSubrange(...index)
                isAcknowledgedCommit = true
            } else {
                unacknowledgedCommits.removeAll()
                pendingTurns.removeAll()
                turnPreparation = nil
                isAcknowledgedCommit = false
            }
        } else {
            isAcknowledgedCommit = false
        }
        commandBuffer.submit(input.pageTurnCommand)
        let styleVersionChanged = old?.colorVersion != input.colorVersion
            || old?.contentStyleVersion != input.contentStyleVersion
        let previousAppearance = appearance
        if styleVersionChanged { appearance = Appearance(settings: input.settings) }
        let appearanceChanged = previousAppearance != appearance
        if appearanceChanged {
            cancelFrontBackSnapshot()
            viewIfLoaded?.backgroundColor = appearance?.paperColor
            pager?.viewIfLoaded?.backgroundColor = appearance?.paperColor
            flatPager?.viewIfLoaded?.backgroundColor = appearance?.paperColor
            if turnStart == nil, let pager, let backStyle = appearance?.backStyle {
                pager.isDoubleSided = !backStyle.isSingleSided
            }
        }
        let placeholderLayoutChanged = old?.contentStyleVersion != input.contentStyleVersion && !statusDocuments.isEmpty
        if appearanceChanged || placeholderLayoutChanged { statusDocuments.removeAll() }
        if old?.widgetConfiguration != input.widgetConfiguration || old?.textColorHex != input.textColorHex
            || old?.bookName != input.bookName || old?.totalChapters != input.totalChapters {
            for page in prepared.values {
                page.widgets.show(page: page.spread.faces[0].page, input: input)
            }
        }
        let needsImmediatePreparation = appearanceChanged
            || placeholderLayoutChanged
            || old?.isRebuildPending != input.isRebuildPending
            || old?.speechHighlight != input.speechHighlight
            || old?.webSpeechHighlightColor != input.webSpeechHighlightColor
            || pagesChanged
            || (old?.currentPageIndex != input.currentPageIndex
                && !(isAcknowledgedCommit && (deferredPreparationTask != nil || !pendingTurns.isEmpty)))
        if needsImmediatePreparation {
            schedulePreparation()
        }
        updateGestureAvailability()
        consumePageTurn()
    }

    func stop() {
        worker?.cancel()
        cancelDeferredPreparation()
        cancelFrontBackSnapshot()
        openingPage = nil
        front?.widgets.stopDynamicRefreshTimer()
        front?.clearBackResources()
        for page in prepared.values {
            page.clearBackResources()
        }
        parentInput = nil
        pendingTurns.removeAll()
        unacknowledgedCommits.removeAll()
        nativeCurlPages.removeAll()
        settlingPageKey = nil
        turnPreparation = nil
        endTimedCurl()
        turnFrameRate.reset()
        flatPager?.renderer.clear()
    }

    @objc private func retryPreparation() {
        retry.isHidden = true
        schedulePreparation()
    }

    private func cancelDeferredPreparation() {
        deferredPreparationTask?.cancel()
        deferredPreparationTask = nil
    }

    private func scheduleDeferredPreparation() {
        needsPreparation = true
        deferredPreparationTask?.cancel()
        deferredPreparationTask = Task { @MainActor [weak self] in
            try? await RuntimeSleep.sleep(for: Self.postTurnPreparationDelay)
            guard !Task.isCancelled, let self else { return }
            self.deferredPreparationTask = nil
            self.startPreparationIfNeeded()
        }
    }

    private func hasReadyTurnBuffer(from key: PageCurlPageKey, direction: ReaderPageTurnDirection) -> Bool {
        let required = resolver.isSpreadMode ? 2 : 3
        var cursor = key
        for _ in 0..<required {
            guard let next = resolver.adjacentKey(from: cursor, direction: direction) else { return true }
            guard let page = prepared[next],
                  refreshingKey != next,
                  page.dirtyFaces.isEmpty,
                  page.bodies.allSatisfy(\.hasInstalledDocument) else { return false }
            cursor = next
        }
        return true
    }

    private func resolvedTurnDirection(from start: PageCurlPageKey, to displayed: PageCurlPageKey) -> ReaderPageTurnDirection? {
        if turnPreparation?.target == displayed {
            return turnPreparation?.direction
        }
        guard let startIndex = resolver.index(for: start),
              let displayedIndex = resolver.index(for: displayed),
              displayedIndex != startIndex else { return nil }
        return displayedIndex > startIndex ? .next : .previous
    }

    private func schedulePreparation() {
        cancelDeferredPreparation()
        needsPreparation = true
        startPreparationIfNeeded()
    }

    private func startPreparationIfNeeded(allowPendingTurns: Bool = false) {
        guard isViewLoaded, view.window != nil, !view.bounds.isEmpty,
              canPrepareDuringTurn, pendingTurns.isEmpty || allowPendingTurns,
              retry.isHidden, let input = parentInput,
              !input.isRebuildPending, needsPreparation, worker == nil,
              canPrepareWebContent else { return }
        cancelDeferredPreparation()
        installOpeningPage(input: input)
        worker = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.worker = nil
                self.activity.stopAnimating()
                self.updateGestureAvailability()
                self.consumePageTurn()
            }
            while self.canPrepareDuringTurn && self.needsPreparation
                    && self.canPrepareWebContent && !Task.isCancelled {
                let wasRecovering = self.needsWebContentRecovery
                self.needsPreparation = false
                self.needsWebContentRecovery = false
                do {
                    try await self.prepare()
                } catch is CancellationError {
                    break
                } catch let error as WKError where error.code == .webContentProcessTerminated && !wasRecovering {
                    self.needsWebContentRecovery = true
                    self.needsPreparation = true
                } catch {
                    self.showPreparationError(error)
                    break
                }
            }
        }
        updateGestureAvailability()
    }

    static func prepareOpeningPage(
        pages: [PageData], index: Int, settings: ReadingSettings, in window: UIWindow
    ) async -> OpeningPage? {
        let mode = settings.pageMode
        let bounds = CGRect(origin: .zero, size: window.bounds.size)
        let isSpreadMode = ReaderDoublePagePolicy.isEffective(settings: settings, containerSize: bounds.size)
        let resolver = PageCurlPageResolver(pages: pages, isSpreadMode: isSpreadMode)
        guard mode != .verticalScroll, let key = resolver.key(at: index), let entries = resolver.pages(for: key),
              window.isKeyWindow, !bounds.isEmpty else { return nil }
        let documents = entries.compactMap { $0.element.webDocument }
        guard documents.count == entries.count else { return nil }

        let webSettings = WebViewVerticalScrollPayloadFactory.settingsPayload(
            from: settings,
            allowsNativeGlassCards: true
        )
        let staging = UIView(frame: bounds)
        staging.isUserInteractionEnabled = false
        staging.accessibilityElementsHidden = true
        staging.overrideUserInterfaceStyle = settings.isDarkMode ? .dark : .light
        window.insertSubview(staging, at: 0)
        defer { staging.removeFromSuperview() }

        do {
            var faces: [OpeningFace] = []
            for (entry, document) in zip(entries, documents) {
                let body = WebPageCurlWebView(interactive: true)
                body.view.frame = document.frame
                staging.addSubview(body.view)
                let page = entry.element.pageIndex
                let presentation = WebPageCurlWebView.PagePresentation(
                    index: page, highlight: nil, highlightColor: "", highlightsTitle: false
                )
                let slots = try await body.preparePage(presentation, in: document, settings: webSettings)
                try Task.checkCancellation()
                body.view.removeFromSuperview()
                faces.append(OpeningFace(document: document, pageIndex: page, body: body, glassSlots: slots))
            }
            return OpeningPage(bounds: bounds, mode: mode, settings: webSettings, faces: faces)
        } catch is CancellationError {
            return nil
        } catch {
            Logger.warning("[WebPageCurl] Opening page preparation failed: \(error.localizedDescription)", module: .reader)
            return nil
        }
    }

    private func installOpeningPage(input: PageViewController) {
        guard front == nil, let openingPage else { return }
        self.openingPage = nil
        let faces = openingPage.faces
        openingPage.faces.removeAll()
        guard view.bounds == openingPage.bounds, mode.pagedSurfaceIdentity == openingPage.mode.pagedSurfaceIdentity,
              let appearance, appearance.webSettings == openingPage.settings, let key = requestedPageKey,
              let spread = try? spread(for: key, input: input, resolver: resolver, appearance: appearance),
              spread.faces.count == faces.count,
              zip(spread.faces, faces).allSatisfy({ face, cached in
                  face.document == cached.document && face.page.pageIndex == cached.pageIndex && face.highlight == nil
                      && cached.body.hasInstalled(face.document, settings: openingPage.settings)
              }) else { return }

        let candidate = makeFront(
            spread,
            bodies: faces.map(\.body),
            faceGlassSlots: faces.map(\.glassSlots),
            input: input
        )
        prepared[key] = candidate
        display(candidate)
    }

    // MARK: - Page Curl Back Snapshot (User-Configured, Single-Layer Opaque)

    private func cancelFrontBackSnapshot() {
        frontBackSnapshotTask?.cancel()
        frontBackSnapshotTask = nil
    }

    private func resolvedBackCompositeScale(for samplingScale: CGFloat) -> CGFloat {
        if samplingScale > 0 { return samplingScale }
        return max(1, viewIfLoaded?.window?.screen.scale ?? traitCollection.displayScale)
    }

    private func captureFrontBackIfNeeded() {
        guard pager != nil, isViewLoaded, view.window != nil,
              turnStart == nil, !isTrackingNativePagePan,
              frontBackSnapshotTask == nil,
              let target = front,
              target.spread.appearance.backStyle.showsText,
              target.needsBackImage,
              !target.isComposingBack,
              target.dirtyFaces.isEmpty,
              refreshingKey != target.spread.key,
              target.bodies.allSatisfy({ $0.hasInstalledDocument && $0.view.window != nil }) else { return }

        let spread = target.spread
        let bounds = view.bounds
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        let samplingScale = spread.appearance.backStyle.samplingScale
        let compositeScale = resolvedBackCompositeScale(for: samplingScale)

        let snapshotToken = UUID()
        frontBackSnapshotToken = snapshotToken
        frontBackSnapshotTask = Task(priority: .userInitiated) { @MainActor [weak self, weak target] in
            guard let self, let target else { return }
            defer {
                if self.frontBackSnapshotToken == snapshotToken {
                    self.frontBackSnapshotTask = nil
                }
            }
            var rawFaces: [BackSnapshotFace] = []
            rawFaces.reserveCapacity(spread.faces.count)
            for (face, body) in zip(spread.faces, target.bodies) {
                guard !Task.isCancelled, self.front === target,
                      target.spread == spread, body.view.window != nil else { return }
                guard let raw = try? await body.snapshot(targetScale: samplingScale) else { return }
                rawFaces.append(BackSnapshotFace(frame: face.frame, image: raw))
            }
            if let glassSnapshot = target.commentGlassOverlay.snapshotImage(scale: compositeScale) {
                rawFaces.append(BackSnapshotFace(frame: bounds, image: glassSnapshot))
            }
            let paperColor = spread.appearance.paperColor
            let paperImage = spread.appearance.paperImage
            let facesSnapshot = rawFaces
            let composited = await BlockingIOExecutor.run {
                BackPageCompositor.compose(
                    bounds: bounds,
                    paperColor: paperColor,
                    paperImage: paperImage,
                    faces: facesSnapshot,
                    scale: compositeScale
                )
            }
            guard let composited,
                  target.spread == spread,
                  self.front === target || self.prepared[spread.key] === target else { return }
            target.setBackImage(composited, for: spread)
        }
    }

    private func showPreparationError(_ error: any Error) {
        Logger.warning("[WebPageCurl] \(error)", module: .reader)
        retry.setTitle("\(error.localizedDescription)\n点按重试", for: .normal)
        retry.isHidden = false
    }

    private var canPrepareWebContent: Bool {
        !needsWebContentRecovery || view.window?.windowScene?.activationState == .foregroundActive
    }

    private func spread(
        for key: PageCurlPageKey, input: PageViewController, resolver: PageCurlPageResolver, appearance: Appearance
    ) throws -> Spread? {
        guard let pages = resolver.pages(for: key) else { return nil }
        let logicalBounds = input.isDoublePageActive
            ? ReaderDoublePagePolicy.logicalPageBounds(for: view.bounds, settings: input.settings)
            : view.bounds
        var faces: [Face] = []
        faces.reserveCapacity(pages.count)
        for (side, entry) in pages.enumerated() {
            let page = entry.element
            let document: WebPageCurlDocument
            if let value = page.webDocument {
                document = value
            } else if page.isLoadingPlaceholder || page.isErrorPlaceholder {
                let frame = try input.settings.getLayout(isFirstPage: false, screenBounds: logicalBounds).contentFrame
                if let existing = statusDocuments[page.id], existing.0 == page, existing.1.frame == frame {
                    document = existing.1
                } else {
                    let state: ChapterLoadState = page.isLoadingPlaceholder ? .loading(title: page.chapterTitle) : .failed(displayText: page.content)
                    let payload = WebViewVerticalScrollPayloadFactory.chapterPayload(
                        chapterIndex: page.chapterIndex, title: page.chapterTitle,
                        state: state, settings: input.settings
                    )
                    document = WebPageCurlDocument(payload: payload, frame: frame)
                    statusDocuments[page.id] = (page, document)
                }
            } else {
                throw WebPageCurlError.invalidLayout
            }
            let focus = input.speechHighlight
            let range = focus.webParagraphRange(in: page)
            let highlightsTitle = focus.highlightsChapterTitle && focus.applies(to: entry.offset)
            let highlight = range != nil || highlightsTitle
                ? SpokenHighlight(range: range, title: highlightsTitle, color: input.webSpeechHighlightColor)
                : nil
            let offset = side == 0 ? 0 : view.bounds.width - logicalBounds.width
            faces.append(Face(
                page: page, document: document, frame: document.frame.offsetBy(dx: offset, dy: 0),
                highlight: highlight
            ))
        }
        return Spread(key: key, faces: faces, appearance: appearance)
    }

    private func prepare() async throws {
        guard let input = parentInput, let appearance, canPrepareDuringTurn,
              !input.isRebuildPending else { return }
        let resolver = self.resolver
        guard let current = preparationPageKey else { return }
        let keys = preparationKeys(around: current, resolver: resolver)
        // Resolve the spreads against one page sequence before WebKit can suspend this task.
        let spreads = try keys.compactMap { try spread(for: $0, input: input, resolver: resolver, appearance: appearance) }
        let preparation = Preparation(current: current, spreads: spreads)
        guard preparation != lastPreparation else { return }
        lastPreparation = nil
        let requested = Set(keys)
        for key in Array(prepared.keys) where !requested.contains(key) {
            guard let cached = prepared[key], cached !== front, !nativeCurlPages.contains(key) else { continue }
            prepared[key] = nil
            recycle(cached)
        }

        if let spread = spreads.first, spread.key == current,
           let candidate = try await preparePage(spread), turnStart == nil, requestedPageKey == current {
            if isTrackingNativePagePan {
                needsPreparation = true
                return
            }
            if front !== candidate {
                let oldFront = front
                display(candidate)
                if let oldFront {
                    let oldKey = oldFront.spread.key
                    if !requested.contains(oldKey) {
                        prepared[oldKey] = nil
                        recycle(oldFront)
                    } else if prepared[oldKey] !== oldFront {
                        recycle(oldFront)
                    }
                }
            }
            consumePageTurn()
        }

        var unprepared: [Spread] = []
        var alreadyPrepared: [Spread] = []
        for spread in spreads where spread.key != current {
            if prepared[spread.key]?.spread.hasSameBody(as: spread) != true {
                unprepared.append(spread)
            } else {
                alreadyPrepared.append(spread)
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, spread) in unprepared.enumerated() {
                // 卷页动画或拖拽开始后不再往主线程派发新的冷 WebView 创建任务，等翻完再继续补齐
                if !canPrepareDuringTurn {
                    needsPreparation = true
                    break
                }
                if index >= (resolver.isSpreadMode ? 2 : 3) { _ = try await group.next() }
                group.addTask { [self, spread] in
                    _ = try await self.preparePage(spread)
                    await self.consumePageTurn()
                }
            }
            for spread in alreadyPrepared {
                if !canPrepareDuringTurn {
                    needsPreparation = true
                    break
                }
                _ = try await preparePage(spread)
                consumePageTurn()
            }
            try await group.waitForAll()
        }

        statusDocuments = statusDocuments.filter { id, _ in
            spreads.contains { $0.faces.contains { $0.page.id == id } }
        }
        if turnStart == nil, !needsPreparation, !needsWebContentRecovery, spreads.allSatisfy({ spread in
            guard let page = prepared[spread.key] else { return false }
            return page.spread == spread && page.dirtyFaces.isEmpty && page.bodies.allSatisfy(\.hasInstalledDocument)
        }) {
            lastPreparation = preparation
        }
    }

    private func preparePage(_ spread: Spread) async throws -> Front? {
        let key = spread.key
        guard try isCurrent(spread) else { return nil }
        // An active renderer still owns these pages, even if their content has been invalidated.
        if nativeCurlPages.contains(key) { return nil }
        if turnStart != nil, key == turnStart || key == settlingPageKey || prepared[key]?.parent != nil { return nil }
        if let cached = prepared[key], cached.spread.hasSameBody(as: spread) {
            if turnStart != nil, cached.spread != spread || !cached.dirtyFaces.isEmpty
                || cached.bodies.contains(where: { !$0.hasInstalledDocument }) {
                return nil
            }
            return try await refresh(cached, for: spread) ? cached : nil
        }
        if front == nil { activity.startAnimating() }
        if let cached = prepared[key], cached !== front {
            prepared[key] = nil
            recycle(cached)
        }
        guard let ready = try await makeFront(spread) else { return nil }
        prepared[key] = ready
        return ready
    }

    private var requestedPageKey: PageCurlPageKey? {
        unacknowledgedCommits.last ?? parentInput.flatMap { resolver.key(at: $0.currentPageIndex) }
    }

    private var preparationPageKey: PageCurlPageKey? { settlingPageKey ?? requestedPageKey }

    private func preparationKeys(around current: PageCurlPageKey, resolver: PageCurlPageResolver) -> [PageCurlPageKey] {
        var keys = [current]
        var next = current
        var previous = current
        let lookahead = resolver.isSpreadMode ? 3 : 6
        let retained = resolver.isSpreadMode ? 1 : 2
        let direction = turnPreparation?.target == current ? turnPreparation?.direction : nil
        let nextCount = direction == .previous ? retained : lookahead
        let previousCount = direction == .previous ? lookahead : retained
        // Release pages left behind by the active turn so its preparation can reuse their WebViews.
        for offset in 0..<lookahead {
            if offset < nextCount, let key = resolver.adjacentKey(from: next, direction: .next) {
                keys.append(key)
                next = key
            }
            if offset < previousCount, let key = resolver.adjacentKey(from: previous, direction: .previous) {
                keys.append(key)
                previous = key
            }
        }
        return keys
    }

    private func isKeyInPreparationWindow(
        _ target: PageCurlPageKey,
        around current: PageCurlPageKey,
        resolver: PageCurlPageResolver
    ) -> Bool {
        if target == current { return true }
        let lookahead = resolver.isSpreadMode ? 3 : 6
        let retained = resolver.isSpreadMode ? 1 : 2
        let direction = turnPreparation?.target == current ? turnPreparation?.direction : nil
        let nextCount = direction == .previous ? retained : lookahead
        let previousCount = direction == .previous ? lookahead : retained
        var cursor = current
        for _ in 0..<nextCount {
            guard let key = resolver.adjacentKey(from: cursor, direction: .next) else { break }
            if key == target { return true }
            cursor = key
        }
        cursor = current
        for _ in 0..<previousCount {
            guard let key = resolver.adjacentKey(from: cursor, direction: .previous) else { break }
            if key == target { return true }
            cursor = key
        }
        return false
    }

    private func refresh(_ front: Front, for spread: Spread) async throws -> Bool {
        guard front.spread != spread || !front.dirtyFaces.isEmpty
                || front.bodies.contains(where: { !$0.hasInstalledDocument }) else { return true }
        refreshingKey = spread.key
        defer { refreshingKey = nil }
        for (index, face) in spread.faces.enumerated() {
            let body = front.bodies[index]
            let needsInstall = !body.hasInstalledDocument
            let highlightChanged = front.spread.faces[index].highlight != face.highlight || front.dirtyFaces.contains(index)
            guard needsInstall || highlightChanged else { continue }
            let needsStaging = body.view.window == nil
            if needsStaging { staging.addSubview(body.view) }
            defer {
                if needsStaging { front.attachBody(at: index) }
            }
            front.dirtyFaces.insert(index)
            let slots: [WebPageCurlGlassSlot]
            if needsInstall {
                slots = try await body.preparePage(face.presentation, in: face.document, settings: spread.appearance.webSettings)
            } else {
                slots = try await body.show(face.presentation)
            }
            try Task.checkCancellation()
            guard try isCurrent(spread) else { return false }
            if index < front.faceGlassSlots.count {
                front.faceGlassSlots[index] = slots
            }
            front.dirtyFaces.remove(index)
        }
        front.spread = spread
        front.syncCommentGlassOverlay { [weak self, weak front] faceIndex, commentIndex in
            guard let self, let front else { return }
            self.handleGlassCommentTap(front: front, faceIndex: faceIndex, commentIndex: commentIndex)
        }
        if let input = parentInput {
            let page = spread.faces[0].page
            front.widgets.show(page: page, input: input)
        }
        captureFrontBackIfNeeded()
        return true
    }

    private func makeFront(_ spread: Spread) async throws -> Front? {
        let settings = spread.appearance.webSettings
        let matchingBodies = spread.faces.map { face -> WebPageCurlWebView? in
            guard let index = idleBodies.lastIndex(where: { $0.hasInstalled(face.document, settings: settings) }) else { return nil }
            return idleBodies.remove(at: index)
        }
        let bodies = matchingBodies.map { $0 ?? idleBodies.popLast() ?? WebPageCurlWebView(interactive: true) }
        // Only WebKit views enter the staging hierarchy. UIKit attaches the page controller's root.
        for (face, body) in zip(spread.faces, bodies) {
            body.view.frame = face.frame
            staging.addSubview(body.view)
        }
        defer {
            for body in bodies where body.view.superview === staging {
                recycle(body)
            }
        }
        let capturesBack = pager != nil
            && spread.appearance.backStyle.showsText
            && spread.key != preparationPageKey
        let samplingScale = spread.appearance.backStyle.samplingScale
        var rawFaces: [BackSnapshotFace] = []
        var faceGlassSlots: [[WebPageCurlGlassSlot]] = []
        faceGlassSlots.reserveCapacity(spread.faces.count)
        if capturesBack { rawFaces.reserveCapacity(spread.faces.count) }
        for (face, body) in zip(spread.faces, bodies) {
            let slots = try await body.preparePage(face.presentation, in: face.document, settings: settings)
            try Task.checkCancellation()
            guard try isCurrent(spread) else { return nil }
            faceGlassSlots.append(slots)
            if capturesBack, canPrepareDuringTurn, pendingTurns.isEmpty,
               let raw = try? await body.snapshot(targetScale: samplingScale) {
                try Task.checkCancellation()
                guard try isCurrent(spread) else { return nil }
                rawFaces.append(BackSnapshotFace(frame: face.frame, image: raw))
            }
        }
        guard let input = parentInput else { return nil }
        let candidate = makeFront(spread, bodies: bodies, faceGlassSlots: faceGlassSlots, input: input)
        // 如果当前预渲染页有原生玻璃卡片，待显示后在窗口内补充完整背面快照，避免缺卡片。
        if capturesBack, rawFaces.count == spread.faces.count, !candidate.commentGlassOverlay.hasVisibleCards {
            let bounds = view.bounds
            let paperColor = spread.appearance.paperColor
            let paperImage = spread.appearance.paperImage
            let compositeScale = resolvedBackCompositeScale(for: samplingScale)
            let faces = rawFaces
            // 正面直接入表可翻，背面合成在后台线程完成后回填（不搬运 staging，零闪白风险）
            candidate.beginBackComposite(for: spread) { generation in
                Task(priority: .utility) { @MainActor [weak self, weak candidate] in
                    let composited = await BlockingIOExecutor.run {
                        BackPageCompositor.compose(
                            bounds: bounds,
                            paperColor: paperColor,
                            paperImage: paperImage,
                            faces: faces,
                            scale: compositeScale
                        )
                    }
                    guard let self, let candidate else { return }
                    guard !Task.isCancelled,
                          candidate.spread == spread,
                          self.front === candidate || self.prepared[spread.key] === candidate else {
                        candidate.finishBackComposite(nil, for: spread, generation: generation)
                        return
                    }
                    candidate.finishBackComposite(composited, for: spread, generation: generation)
                }
            }
        }
        return candidate
    }

    private func makeFront(
        _ spread: Spread,
        bodies: [WebPageCurlWebView],
        faceGlassSlots: [[WebPageCurlGlassSlot]],
        input: PageViewController
    ) -> Front {
        let candidate = Front(
            spread: spread,
            bodies: bodies,
            faceGlassSlots: faceGlassSlots,
            bounds: view.bounds,
            input: input
        )
        candidate.syncCommentGlassOverlay { [weak self, weak candidate] faceIndex, commentIndex in
            guard let self, let candidate else { return }
            self.handleGlassCommentTap(front: candidate, faceIndex: faceIndex, commentIndex: commentIndex)
        }
        for body in bodies {
            body.onContentProcessTerminated = { [weak self, weak candidate] in
                guard let candidate else { return }
                self?.contentProcessDidTerminate(for: candidate)
            }
        }
        return candidate
    }

    private func handleGlassCommentTap(front: Front, faceIndex: Int, commentIndex: Int) {
        guard self.front === front,
              turnStart == nil,
              let face = front.spread.faces[safe: faceIndex],
              let comment = face.document.comments[safe: commentIndex] else {
            return
        }
        if parentInput?.settings.commentHapticEnabled == true {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        parentInput?.onCommentTap?(comment, face.page.chapterIndex)
    }

    private func display(_ candidate: Front) {
        front = candidate
        if let pager {
            pager.isDoubleSided = !candidate.spread.appearance.backStyle.isSingleSided
            pager.setViewControllers([candidate], direction: .forward, animated: false)
        } else {
            flatPager?.renderer.setCurrentViewController(candidate)
        }
        show(candidate)
        captureFrontBackIfNeeded()
    }

    private func recycle(_ candidate: Front) {
        candidate.clearBackResources()
        // UIKit may still hold a retired front while its web views get reused elsewhere.
        for body in candidate.bodies where body.view.superview === candidate.view {
            recycle(body)
        }
    }

    private func recycle(_ body: WebPageCurlWebView) {
        body.onMessage = nil
        body.onContentProcessTerminated = nil
        body.view.removeFromSuperview()
        if idleBodies.count < (parentInput?.isDoublePageActive == true ? 6 : 5) {
            idleBodies.append(body)
        }
    }

    private func show(_ candidate: Front) {
        selections.removeAll()
        for (index, body) in candidate.bodies.enumerated() {
            body.onMessage = { [weak self, weak candidate] message in
                guard let self, let candidate, self.front === candidate,
                      self.turnStart == nil || message["type"] as? String == "tap" else { return }
                let face = candidate.spread.faces[index]
                guard message["page"] as? Int == face.page.pageIndex else { return }
                self.handleWebMessage(message, face: face, index: index)
            }
        }
        activity.stopAnimating()
    }

    private func isCurrent(_ spread: Spread) throws -> Bool {
        guard let input = parentInput, let appearance, !input.isRebuildPending else { return false }
        guard let current = preparationPageKey,
              isKeyInPreparationWindow(spread.key, around: current, resolver: resolver) else { return false }
        return try self.spread(for: spread.key, input: input, resolver: resolver, appearance: appearance) == spread
    }

    private func readyNeighbor(from key: PageCurlPageKey, direction: ReaderPageTurnDirection) -> Front? {
        let resolver = turnResolver ?? resolver
        guard let adjacent = resolver.adjacentKey(from: key, direction: direction) else { return nil }
        return turnStart == nil ? readyPage(adjacent) : prepared[adjacent]
    }

    private func readyPage(_ key: PageCurlPageKey) -> Front? {
        guard let target = prepared[key], refreshingKey != key,
              target.dirtyFaces.isEmpty, target.bodies.allSatisfy(\.hasInstalledDocument) else { return nil }
        do {
            return try isCurrent(target.spread) ? target : nil
        } catch {
            showPreparationError(error)
            return nil
        }
    }

    private func frontForBack(_ back: Back) -> Front? {
        guard let source = back.front,
              front === source || prepared[source.spread.key] === source else { return nil }
        return source
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore controller: UIViewController) -> UIViewController? {
        guard canTurn else { return nil }
        if !pageViewController.isDoubleSided {
            guard let source = controller as? Front else { return nil }
            return readyNeighbor(from: source.spread.key, direction: .previous)
        }
        if let back = controller as? Back { return frontForBack(back) }
        guard let source = controller as? Front,
              let target = readyNeighbor(from: source.spread.key, direction: .previous) else { return nil }
        return target.back()
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter controller: UIViewController) -> UIViewController? {
        guard canTurn else { return nil }
        if !pageViewController.isDoubleSided {
            guard let source = controller as? Front else { return nil }
            return readyNeighbor(from: source.spread.key, direction: .next)
        }
        if let back = controller as? Back, let source = frontForBack(back) {
            return readyNeighbor(from: source.spread.key, direction: .next)
        }
        guard let source = controller as? Front,
              readyNeighbor(from: source.spread.key, direction: .next) != nil else { return nil }
        return source.back()
    }

    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        beginTurn()
        for controller in pendingViewControllers {
            let candidate = (controller as? Front) ?? (controller as? Back).flatMap(frontForBack)
            if let candidate { nativeCurlPages.insert(candidate.spread.key) }
        }
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController], transitionCompleted completed: Bool
    ) {
        if !isTrackingNativePagePan { nativeCurlPages.removeAll() }
        let displayed = completed ? pageViewController.viewControllers?.compactMap { $0 as? Front }.first : nil
        endTurn(displayed: displayed)
        consumePageTurn()
    }

    @objc func nativePagePanChanged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            cancelDeferredPreparation()
            cancelFrontBackSnapshot()
        case .ended, .cancelled, .failed:
            // Let UIKit process the same gesture event before committing another page.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.turnStart == nil, !self.isTrackingNativePagePan else { return }
                self.nativeCurlPages.removeAll()
                if self.deferredPreparationTask == nil {
                    self.startPreparationIfNeeded()
                }
                self.captureFrontBackIfNeeded()
                self.updateGestureAvailability()
                self.consumePageTurn()
            }
        default:
            break
        }
    }

    private var canAcceptPageGesture: Bool {
        allowsPageInput && retry.isHidden && front != nil && !needsWebContentRecovery
    }

    private var allowsPageInput: Bool {
        guard let input = parentInput else { return false }
        return !input.menuVisible && !input.isRebuildPending && selections.isEmpty
    }

    private var canTurn: Bool {
        turnStart != nil || canStartPageTurn
    }

    private var canStartPageTurn: Bool {
        guard canAcceptPageGesture, let front else { return false }
        return requestedPageKey == front.spread.key && refreshingKey != front.spread.key
    }

    private var nativePagePans: [UIPanGestureRecognizer] {
        pager?.gestureRecognizers.compactMap { $0 as? UIPanGestureRecognizer } ?? []
    }

    private var isTrackingNativePagePan: Bool {
        nativePagePans.contains { $0.state == .began || $0.state == .changed }
    }

    private var isTrackingPagePan: Bool {
        horizontalPan?.state == .began || horizontalPan?.state == .changed || isTrackingNativePagePan
    }

    private func updateGestureAvailability() {
        guard isViewLoaded else { return }
        let acceptsGesture = canAcceptPageGesture
        if !allowsPageInput {
            pendingTurns.removeAll()
        }
        guard pager != nil else {
            horizontalPan?.isEnabled = acceptsGesture
            return
        }
        guard turnStart == nil, !isTrackingNativePagePan else { return }
        for pan in nativePagePans {
            pan.isEnabled = canStartPageTurn && pendingTurns.isEmpty
        }
    }

    private func beginTurn() {
        guard turnStart == nil, let front, parentInput != nil else { return }
        cancelDeferredPreparation()
        cancelFrontBackSnapshot()
        turnStart = front.spread.key
        turnResolver = resolver
        turnFrameRate.begin()
    }

    private func endTurn(displayed: Front?) {
        guard let start = turnStart else { return }
        isDraggingPage = false
        settlingPageKey = nil
        turnStart = nil
        turnResolver = nil
        turnFrameRate.end()
        if let displayed, displayed.spread.key != start {
            front = displayed
            show(displayed)
            let direction = resolvedTurnDirection(from: start, to: displayed.spread.key)
            if let direction {
                turnPreparation = (displayed.spread.key, direction)
            }
            let shouldDefer = pager != nil
                && pendingTurns.isEmpty
                && hasReadyTurnBuffer(from: displayed.spread.key, direction: direction ?? .next)
            if shouldDefer {
                scheduleDeferredPreparation()
            }
            if requestedPageKey == start, let input = parentInput,
               let index = resolver.index(for: displayed.spread.key) {
                unacknowledgedCommits.append(displayed.spread.key)
                input.onPageCommitted?(ReaderPageCommit(index: index, pages: input.pages, isDoublePage: input.isDoublePageActive))
            }
            if !shouldDefer {
                if pendingTurns.isEmpty {
                    schedulePreparation()
                } else {
                    needsPreparation = true
                }
            }
        } else if pendingTurns.isEmpty {
            schedulePreparation()
        } else {
            needsPreparation = true
        }
        if pendingTurns.isEmpty {
            captureFrontBackIfNeeded()
        }
        updateGestureAvailability()
    }

    private func consumePageTurn() {
        guard !isConsumingPageTurn else { return }
        isConsumingPageTurn = true
        defer { isConsumingPageTurn = false }

        while !pendingTurns.isEmpty, !isTrackingPagePan {
            if let renderer = flatPager?.renderer, !isDraggingPage, renderer.incomingViewController != nil {
                finishHorizontalSettlement(renderer)
            }
            guard turnStart == nil, canStartPageTurn, let front, let request = pendingTurns.first else { break }
            // 合并后的请求可能跨好几页：走到最远的已就绪页，剩下没预读到的步数留到下一次。
            var stepKey = front.spread.key
            var walked = 0
            var resolved = 0
            var target: Front?
            for _ in 0..<request.steps {
                guard let next = resolver.adjacentKey(from: stepKey, direction: request.direction) else { break }
                stepKey = next
                walked += 1
                guard let ready = readyPage(stepKey) else { break }
                target = ready
                resolved = walked
            }
            guard let target else {
                if walked == 0 {
                    // 到头了，这次请求没有落点
                    pendingTurns.removeFirst()
                    continue
                }
                updateGestureAvailability()
                startPreparationIfNeeded(allowPendingTurns: true)
                return
            }
            pendingTurns.removeFirst()
            // 合并后没准备到的步数留在队里，但它不算“更新的输入”
            let hasNewerInput = !pendingTurns.isEmpty
            if resolved < request.steps {
                var remainder = request
                remainder.steps = request.steps - resolved
                pendingTurns.insert(remainder, at: 0)
            }
            if let renderer = flatPager?.renderer, hasNewerInput {
                // Newer input already arrived while this page was being prepared.
                displayFlatTurn(target, direction: request.direction, renderer: renderer)
                continue
            }
            switch request.input {
            case .tap:
                turn(to: target, direction: request.direction, tap: true)
            case let .swipe(velocity):
                turn(to: target, direction: request.direction, velocity: velocity)
            }
        }

        guard turnStart == nil, canStartPageTurn, let front, !isTrackingPagePan else { return }
        captureFrontBackIfNeeded()
        updateGestureAvailability()
        guard worker == nil, let command = commandBuffer.consumeIfReady(true),
              let target = readyNeighbor(from: front.spread.key, direction: command.direction) else { return }
        turn(to: target, direction: command.direction)
    }

    private func displayFlatTurn(_ target: Front, direction: ReaderPageTurnDirection, renderer: ReaderTwoPageRenderer) {
        beginTurn()
        turnPreparation = (target.spread.key, direction)
        renderer.setCurrentViewController(target)
        endTurn(displayed: target)
    }

    /// 排队一次翻页。
    ///
    /// 分页模式下同一串点按只保留一个待翻目标，后续点按把步数累加到它上面：手停下时最多
    /// 再翻一次（直接翻到累计的那一页），而不是按点了几下就再翻几下。滑动请求各自排队，
    /// 因为它们带着各自的甩动速度。
    private func enqueuePageTurn(_ request: PageTurnRequest) {
        guard case .tap = request.input, var last = pendingTurns.last, case .tap = last.input else {
            pendingTurns.append(request)
            return
        }
        let merged = last.steps * (last.direction == .next ? 1 : -1)
            + request.steps * (request.direction == .next ? 1 : -1)
        last.steps = abs(merged)
        last.direction = merged >= 0 ? .next : .previous
        if last.steps == 0 {
            pendingTurns.removeLast()
        } else {
            pendingTurns[pendingTurns.count - 1] = last
        }
    }

    /// 记录一次点按的节奏，并让正在卷的那一次立刻提速：连点不必等慢吞吞的上一卷跑完。
    private func registerTapSpeed() {
        speedUpCurlInFlight(to: turnPacer.registerTap(at: CACurrentMediaTime()))
    }

    /// 把这次卷页放到可调速的图层时钟上：卷得越快，连点就越早轮到下一页。
    private func beginTimedCurl(on layer: CALayer) {
        endTimedCurl()
        timedCurl = (layer, 1)
        let speed = turnPacer.speed
        guard speed > 1 else { return }
        PageCurlLayerClock.setSpeed(speed, on: layer)
    }

    /// 只快不慢：已经在卷的那一次按提速后的速度跑完，手速慢下来也不会再降速。
    private func speedUpCurlInFlight(to speed: Float) {
        guard let turn = timedCurl else { return }
        let clockSpeed = speed / turn.builtInSpeed
        guard clockSpeed > turn.layer.speed else { return }
        PageCurlLayerClock.setSpeed(clockSpeed, on: turn.layer)
    }

    /// 卷完还原时钟，别让倍速漏到后面的滑动和单击上。
    private func endTimedCurl() {
        guard let turn = timedCurl else { return }
        PageCurlLayerClock.reset(turn.layer)
        timedCurl = nil
    }

    private func turn(to target: Front, direction: ReaderPageTurnDirection, velocity: CGFloat = 0, tap: Bool = false) {
        guard turnStart == nil, canStartPageTurn, let front else { return }
        if let pager {
            let backwards = direction == .previous
            let navigationDirection: UIPageViewController.NavigationDirection = backwards ? .reverse : .forward
            let controllers: [UIViewController] = pager.isDoubleSided
                ? [target, (backwards ? target : front).back()]
                : [target]
            beginTurn()
            // 点按与滑动使用同一套原生仿真卷页转场：卷页结束（completion）才提交页码，
            // 动画进行中到达的点按排进 pendingTurns，等这一次卷完再消费。
            if tap {
                turnPreparation = (target.spread.key, direction)
                beginTimedCurl(on: pager.view.layer)
            }
            pager.setViewControllers(controllers, direction: navigationDirection, animated: true) { [weak self, weak pager] finished in
                let displayed = finished ? pager?.viewControllers?.compactMap { $0 as? Front }.first : nil
                if tap { self?.endTimedCurl() }
                self?.endTurn(displayed: displayed)
                self?.consumePageTurn()
            }
            return
        }
        guard let renderer = flatPager?.renderer else { return }
        if mode == .none {
            displayFlatTurn(target, direction: direction, renderer: renderer)
        } else {
            prepareHorizontalTurn(renderer, target: target, direction: direction)
            settleHorizontalTurn(completing: direction, velocity: velocity, maximumDuration: tap ? Self.tapSettleDuration : nil)
        }
    }

    private func prepareHorizontalTurn(_ renderer: ReaderTwoPageRenderer, target: Front, direction: ReaderPageTurnDirection) {
        beginTurn()
        renderer.prepare(direction: direction, incomingViewController: target)
    }

    private func settleHorizontalTurn(completing direction: ReaderPageTurnDirection?, velocity: CGFloat, maximumDuration: TimeInterval? = nil) {
        guard let renderer = flatPager?.renderer,
              let incoming = renderer.incomingViewController as? Front else { return }
        isDraggingPage = false
        if let direction {
            settlingPageKey = incoming.spread.key
            turnPreparation = (incoming.spread.key, direction)
            schedulePreparation()
        }
        let committed = direction != nil
        renderer.animateSettlement(completes: committed, velocity: velocity, maximumDuration: maximumDuration) { [weak self, weak renderer] in
            guard let self, let renderer else { return }
            self.finishHorizontalSettlement(renderer)
            self.consumePageTurn()
        }
    }

    private func finishHorizontalSettlement(_ renderer: ReaderTwoPageRenderer) {
        let incoming = renderer.incomingViewController as? Front
        let promoted = renderer.finishSettlement(committed: settlingPageKey != nil)
        endTurn(displayed: promoted ? incoming : nil)
    }

    private func handleWebMessage(_ message: [String: Any], face: Face, index: Int) {
        switch message["type"] as? String {
        case "selection":
            if message["active"] as? Bool == true { selections.insert(index) }
            else { selections.remove(index) }
            updateGestureAvailability()
        case "comment":
            if let i = message["index"] as? Int,
               let comment = face.document.comments[safe: i] {
                if parentInput?.settings.commentHapticEnabled == true {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                parentInput?.onCommentTap?(comment, face.page.chapterIndex)
            }
        case "tap":
            if let x = message["x"] as? Double {
                handleTap(at: face.frame.minX + x)
            }
        case "extError":
            Logger.warning("[ReaderExt] \(message["kind"] ?? "")/\(message["id"] ?? ""): \(message["message"] ?? "")", module: .reader)
        default:
            break
        }
    }

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
        handleTap(at: gesture.location(in: view).x)
    }

    private func handleTap(at x: CGFloat) {
        guard let input = parentInput, !input.menuVisible, selections.isEmpty, view.bounds.width > 0 else { return }
        let fraction = x / view.bounds.width
        if fraction > 0.3 && fraction < 0.7 {
            if turnStart == nil { input.onTap() }
        } else if canAcceptPageGesture {
            let direction: ReaderPageTurnDirection = fraction <= 0.3 && !input.settings.fullScreenTap ? .previous : .next
            registerTapSpeed()
            enqueuePageTurn(PageTurnRequest(direction: direction, input: .tap))
            consumePageTurn()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UITapGestureRecognizer else { return true }
        return front?.bodies.contains { body in touch.view?.isDescendant(of: body.view) == true } != true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if let pan = horizontalPan, gestureRecognizer === pan {
            guard canAcceptPageGesture else { return false }
            let velocity = pan.velocity(in: view)
            let along = turnsVertically ? velocity.y : velocity.x
            let across = turnsVertically ? velocity.x : velocity.y
            return abs(along) > abs(across) * 1.5
        }
        guard gestureRecognizer === verticalPan, let pan = verticalPan else { return true }
        guard !turnsVertically, let input = parentInput, input.settings.swipeUpToDismissEnabled,
              !input.menuVisible, turnStart == nil, selections.isEmpty else { return false }
        let velocity = pan.velocity(in: view)
        return velocity.y < 0 && abs(velocity.y) > abs(velocity.x) * ReaderGestureDismissMetrics.directionalLockRatio
            && pan.location(in: view).y >= view.bounds.height * ReaderGestureDismissMetrics.triggerZoneTopRatio
    }

    @objc func pannedHorizontally(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: view)
        let panVelocity = pan.velocity(in: view)
        // 上下滑动复用同一套手势驱动：上滑（负 y）等价于左滑（负 x），即下一页
        let distance = Double(turnsVertically ? translation.y : translation.x)
        let velocity = turnsVertically ? panVelocity.y : panVelocity.x
        let width = Double(turnsVertically ? view.bounds.height : view.bounds.width)
        if let renderer = flatPager?.renderer, animatesFlatTurns {
            switch pan.state {
            case .began:
                _ = slideGesture.begin()
                if !isDraggingPage, renderer.incomingViewController != nil {
                    finishHorizontalSettlement(renderer)
                }
            case .changed:
                switch slideGesture.update(translation: distance, width: width) {
                case let .began(direction, progress), let .changed(direction, progress):
                    if !isDraggingPage {
                        guard pendingTurns.isEmpty, turnStart == nil, canStartPageTurn, let front,
                              let target = readyNeighbor(from: front.spread.key, direction: direction) else { return }
                        prepareHorizontalTurn(renderer, target: target, direction: direction)
                        isDraggingPage = true
                    }
                    renderer.render(progress: progress)
                case .none:
                    break
                }
            case .ended:
                if isDraggingPage, case let .changed(_, progress) = slideGesture.update(translation: distance, width: width) {
                    renderer.render(progress: progress)
                }
                switch slideGesture.end(translation: distance, velocity: Double(velocity), width: width) {
                case let .complete(direction):
                    if isDraggingPage {
                        settleHorizontalTurn(completing: direction, velocity: velocity)
                    } else {
                        pendingTurns.append(PageTurnRequest(direction: direction, input: .swipe(velocity: velocity)))
                    }
                case .cancel:
                    if isDraggingPage { settleHorizontalTurn(completing: nil, velocity: velocity) }
                case .none:
                    break
                }
                consumePageTurn()
            case .cancelled, .failed:
                _ = slideGesture.cancel()
                if isDraggingPage { settleHorizontalTurn(completing: nil, velocity: 0) }
                consumePageTurn()
            default:
                break
            }
            return
        }

        switch pan.state {
        case .began:
            _ = immediateGesture.begin()
        case .ended:
            if let direction = immediateGesture.end(translation: distance, velocity: Double(velocity), width: width) {
                pendingTurns.append(PageTurnRequest(direction: direction, input: .swipe(velocity: velocity)))
            }
            consumePageTurn()
        case .cancelled, .failed:
            immediateGesture.cancel()
            consumePageTurn()
        default:
            break
        }
    }

    @objc private func pannedVertically(_ pan: UIPanGestureRecognizer) {
        guard let input = parentInput else { return }
        let translation = pan.translation(in: view)
        switch pan.state {
        case .began:
            verticalSwipeDidReachUp = false
            input.onSwipeUpProgress?(.zero)
        case .changed:
            if translation.y < -ReaderGestureDismissMetrics.triggerDistance { verticalSwipeDidReachUp = true }
            let location = pan.location(in: view)
            input.onSwipeUpProgress?(ReaderGestureDismissState(
                translation: translation, initialTouchLocation: CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            ))
        case .ended:
            let velocity = pan.velocity(in: view).y
            if verticalSwipeDidReachUp && translation.y > 0 {
                input.onSwipeUpCancel?()
                input.onSwipeUpDown?()
            } else if translation.y < -ReaderGestureDismissMetrics.triggerDistance
                        || (velocity < ReaderGestureDismissMetrics.flingVelocityThreshold
                            && translation.y < -ReaderGestureDismissMetrics.flingDistance) {
                input.onSwipeUp?()
            } else {
                input.onSwipeUpCancel?()
            }
        case .cancelled:
            input.onSwipeUpCancel?()
        default:
            break
        }
    }
}
