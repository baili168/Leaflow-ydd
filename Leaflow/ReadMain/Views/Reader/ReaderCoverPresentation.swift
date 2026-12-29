import SwiftUI
import UIKit

/// 由 UIKit 自定义全屏宿主注入的显式关闭动作；nil 时保留 SwiftUI 原生 dismiss。
private struct ReaderCoverDismissActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var readerCoverDismiss: (() -> Void)? {
        get { self[ReaderCoverDismissActionKey.self] }
        set { self[ReaderCoverDismissActionKey.self] = newValue }
    }
}

extension View {
    /// 调用自定义全屏宿主或 SwiftUI 原生 modal 的关闭动作。
    func dismissReaderPresentation(_ nativeDismiss: DismissAction, coverDismiss: (() -> Void)?) {
        if let coverDismiss {
            coverDismiss()
        } else {
            nativeDismiss()
        }
    }
}

/// 阅读器全屏呈现：从被点击的书籍位置展开进入阅读器，退出时收回。
/// 仅替换书架到阅读器的模态呈现，不改变阅读器内部的 SwiftUI dismiss 语义。
struct ReaderCoverPresentationModifier: ViewModifier {
    @Binding var item: BookshelfReaderPresentation?
    let sourceFrame: CGRect?
    private let content: (BookshelfReaderPresentation) -> AnyView

    init(
        item: Binding<BookshelfReaderPresentation?>,
        sourceFrame: CGRect?,
        content: @escaping (BookshelfReaderPresentation) -> AnyView
    ) {
        self._item = item
        self.sourceFrame = sourceFrame
        self.content = content
    }

    func body(content base: Content) -> some View {
        base.background(
            ReaderCoverPresentationAnchor(
                item: $item,
                sourceFrame: sourceFrame,
                content: content
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
    }
}

extension View {
    func readerCoverPresentation<ReaderContent: View>(
        item: Binding<BookshelfReaderPresentation?>,
        sourceFrame: CGRect?,
        @ViewBuilder content: @escaping (BookshelfReaderPresentation) -> ReaderContent
    ) -> some View {
        modifier(ReaderCoverPresentationModifier(
            item: item,
            sourceFrame: sourceFrame,
            content: { AnyView(content($0)) }
        ))
    }
}

private struct ReaderCoverPresentationAnchor: UIViewRepresentable {
    @Binding var item: BookshelfReaderPresentation?
    let sourceFrame: CGRect?
    let content: (BookshelfReaderPresentation) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(content: content)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.content = content
        context.coordinator.update(item: item, sourceFrame: sourceFrame, from: uiView, binding: $item)
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.retryIfNeeded(from: self)
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            coordinator?.retryIfNeeded(from: self)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIViewControllerTransitioningDelegate {
        var content: (BookshelfReaderPresentation) -> AnyView
        private var latestItem: BookshelfReaderPresentation?
        private var latestSourceFrame: CGRect?
        private var latestBinding: Binding<BookshelfReaderPresentation?>?
        private var presentedController: UIHostingController<AnyView>?
        private var presentedItemID: String?
        private var presentationSourceFrame: CGRect = .zero
        private weak var presentationSourceWindow: UIWindow?
        private var isPresenting = false
        private var isDismissing = false
        private var observerTask: Task<Void, Never>?
        private var retryTask: Task<Void, Never>?

        init(content: @escaping (BookshelfReaderPresentation) -> AnyView) {
            self.content = content
            super.init()
        }

        func update(
            item: BookshelfReaderPresentation?,
            sourceFrame: CGRect?,
            from anchor: UIView,
            binding: Binding<BookshelfReaderPresentation?>
        ) {
            latestItem = item
            latestSourceFrame = sourceFrame
            latestBinding = binding
            guard let item else {
                if presentedController != nil, !isDismissing {
                    dismissPresented()
                }
                return
            }
            guard presentedController == nil, !isPresenting, !isDismissing else { return }
            presentIfPossible(item, sourceFrame: sourceFrame ?? .zero, from: anchor)
        }

        func retryIfNeeded(from anchor: UIView) {
            guard let item = latestItem, presentedController == nil, !isPresenting, !isDismissing else { return }
            presentIfPossible(item, sourceFrame: latestSourceFrame ?? .zero, from: anchor)
        }

        private func presentIfPossible(_ item: BookshelfReaderPresentation, sourceFrame: CGRect, from anchor: UIView) {
            guard anchor.window != nil else { return }
            guard let presenter = anchor.lfOwningViewController(),
                  presenter.presentedViewController == nil else {
                scheduleRetry(from: anchor)
                return
            }
            presentationSourceFrame = sourceFrame
            presentationSourceWindow = anchor.window
            let root = content(item)
                .environmentObject(BookService.shared)
                .environmentObject(SourceService.shared)
                .environmentObject(LocalBookService.shared)
                .environmentObject(ReadingSettings.shared)
                .environmentObject(ChapterCacheService.shared)
                .environmentObject(AppErrorPresenter.shared)
                .environmentObject(ReadingStatisticsService.shared)
                .environment(\.readerCoverDismiss, { [weak self] in
                    self?.dismissPresented()
                })
            let host = UIHostingController(rootView: AnyView(root))
            host.modalPresentationStyle = .fullScreen
            host.transitioningDelegate = self
            presentedController = host
            presentedItemID = item.id
            // 延迟到下一次主循环再 present，避免在 SwiftUI 视图更新期间修改 UIKit 模态栈。
            Task { @MainActor [weak self, weak host] in
                guard let self, let host, self.presentedController === host, !self.isDismissing else { return }
                self.isPresenting = true
                presenter.present(host, animated: true) { [weak self, weak host] in
                    Task { @MainActor in
                        guard let self, let host, self.presentedController === host else { return }
                        self.isPresenting = false
                    }
                }
                self.startObserver(for: host)
            }
        }

        private func scheduleRetry(from anchor: UIView) {
            retryTask?.cancel()
            retryTask = Task { @MainActor [weak self, weak anchor] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self, let anchor else { return }
                self.retryIfNeeded(from: anchor)
            }
        }

        private func startObserver(for host: UIHostingController<AnyView>) {
            observerTask?.cancel()
            observerTask = Task { @MainActor [weak self, weak host] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    guard let self, let host, self.presentedController === host else { return }
                    if host.presentingViewController != nil {
                        continue
                    }
                    if !self.isPresenting && !host.isBeingPresented && !host.isBeingDismissed {
                        self.finishDismissal(itemID: self.presentedItemID)
                        return
                    }
                }
            }
        }

        private func dismissPresented() {
            guard let host = presentedController, !isDismissing else { return }
            isDismissing = true
            if host.presentingViewController != nil {
                host.dismiss(animated: true)
            } else if !isPresenting {
                finishDismissal(itemID: presentedItemID)
            }
        }

        private func finishDismissal(itemID: String?) {
            guard presentedItemID == itemID else { return }
            observerTask?.cancel()
            observerTask = nil
            presentedController = nil
            presentedItemID = nil
            isPresenting = false
            isDismissing = false
            if let binding = latestBinding, binding.wrappedValue?.id == itemID {
                binding.wrappedValue = nil
            }
        }

        func animationController(
            forPresented presented: UIViewController,
            presenting: UIViewController,
            source: UIViewController
        ) -> UIViewControllerAnimatedTransitioning? {
            guard presentationSourceFrame.width > 1, presentationSourceFrame.height > 1 else { return nil }
            return ReaderCoverAnimator(
                isPresenting: true,
                sourceFrame: presentationSourceFrame,
                sourceWindow: presentationSourceWindow
            )
        }

        func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
            guard presentationSourceFrame.width > 1, presentationSourceFrame.height > 1 else { return nil }
            return ReaderCoverAnimator(
                isPresenting: false,
                sourceFrame: presentationSourceFrame,
                sourceWindow: presentationSourceWindow
            )
        }
    }
}

@MainActor
private final class ReaderCoverAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    private let sourceFrame: CGRect
    private weak var sourceWindow: UIWindow?

    init(isPresenting: Bool, sourceFrame: CGRect, sourceWindow: UIWindow?) {
        self.isPresenting = isPresenting
        self.sourceFrame = sourceFrame
        self.sourceWindow = sourceWindow
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        isPresenting ? 0.36 : 0.30
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        if isPresenting {
            animatePresentation(using: transitionContext)
        } else {
            animateDismissal(using: transitionContext)
        }
    }

    private func sourceRect(in container: UIView) -> CGRect {
        if let window = sourceWindow {
            return container.convert(sourceFrame, from: window)
        }
        return sourceFrame
    }

    private func animatePresentation(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        guard let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        container.addSubview(toView)
        toView.frame = container.bounds
        toView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        toView.layoutIfNeeded()
        let source = sourceRect(in: container)
        let targetWidth = max(toView.bounds.width, 1)
        let scale = min(max(source.width / targetWidth, 0.08), 1)
        toView.transform = CGAffineTransform(scaleX: scale, y: scale)
        toView.center = CGPoint(x: source.midX, y: source.midY)
        toView.alpha = 0.18
        toView.layer.cornerRadius = 14
        toView.layer.cornerCurve = .continuous
        toView.clipsToBounds = true
        UIView.animate(
            withDuration: transitionDuration(using: transitionContext),
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.15,
            options: [.curveEaseInOut, .allowUserInteraction]
        ) {
            toView.transform = .identity
            toView.center = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
            toView.alpha = 1
            toView.layer.cornerRadius = 0
        } completion: { finished in
            toView.transform = .identity
            toView.frame = container.bounds
            toView.alpha = 1
            toView.layer.cornerRadius = 0
            toView.clipsToBounds = false
            transitionContext.completeTransition(finished && !transitionContext.transitionWasCancelled)
        }
    }

    private func animateDismissal(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        guard let fromView = transitionContext.view(forKey: .from) else {
            transitionContext.completeTransition(false)
            return
        }
        let source = sourceRect(in: container)
        let targetWidth = max(fromView.bounds.width, 1)
        let scale = min(max(source.width / targetWidth, 0.08), 1)
        UIView.animate(
            withDuration: transitionDuration(using: transitionContext),
            delay: 0,
            options: [.curveEaseInOut]
        ) {
            fromView.transform = CGAffineTransform(scaleX: scale, y: scale)
            fromView.center = CGPoint(x: source.midX, y: source.midY)
            fromView.alpha = 0
            fromView.layer.cornerRadius = 14
            fromView.layer.cornerCurve = .continuous
            fromView.clipsToBounds = true
        } completion: { _ in
            fromView.transform = .identity
            fromView.alpha = 1
            fromView.layer.cornerRadius = 0
            fromView.clipsToBounds = false
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
    }
}

private extension UIView {
    func lfOwningViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController {
                return controller
            }
            responder = current.next
        }
        return nil
    }
}
