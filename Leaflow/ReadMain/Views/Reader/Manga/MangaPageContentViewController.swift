import UIKit

/// 漫画单页图片显示控制器
///
/// 包含 ZoomableImageScrollView（捏合/双击缩放）+ 加载进度 + 错误重试。
/// 用于 MangaPagedView 中 UIPageViewController 的每一页。
class MangaPageContentViewController: UIViewController {

    /// 当前页数据
    var page: MangaPage?

    /// 点击中间区域回调
    var onCenterTap: (() -> Void)?
    /// 点击左侧区域
    var onLeftTap: (() -> Void)?
    /// 点击右侧区域
    var onRightTap: (() -> Void)?

    private let zoomView = ZoomableImageScrollView()
    private let activityIndicator = UIActivityIndicatorView(style: .large)
    private let pageLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    private var loadTask: Task<Void, Never>?

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        setupZoomView()
        setupActivityIndicator()
        setupPageLabel()
        setupRetryButton()
        setupTapGesture()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if zoomView.imageView.image == nil {
            loadImage()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        loadTask?.cancel()
    }

    deinit {
        loadTask?.cancel()
    }

    // MARK: - Setup

    private func setupZoomView() {
        zoomView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(zoomView)
        NSLayoutConstraint.activate([
            zoomView.topAnchor.constraint(equalTo: view.topAnchor),
            zoomView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            zoomView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            zoomView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    private func setupActivityIndicator() {
        activityIndicator.color = .white
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        view.addSubview(activityIndicator)
        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func setupPageLabel() {
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        pageLabel.textColor = .white.withAlphaComponent(0.6)
        pageLabel.textAlignment = .center
        pageLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageLabel)
        NSLayoutConstraint.activate([
            pageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pageLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
    }

    private func setupRetryButton() {
        retryButton.setTitle("加载失败，点击重试", for: .normal)
        retryButton.setTitleColor(.white, for: .normal)
        retryButton.titleLabel?.font = .systemFont(ofSize: 15)
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        view.addSubview(retryButton)
        NSLayoutConstraint.activate([
            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryButton.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func setupTapGesture() {
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        // 双击手势在 ZoomableImageScrollView 中处理
        singleTap.require(toFail: zoomView.gestureRecognizers?.first(where: { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 }) ?? singleTap)
        view.addGestureRecognizer(singleTap)
    }

    // MARK: - Configure

    func configure(page: MangaPage, totalPages: Int) {
        self.page = page
        pageLabel.text = "\(page.pageIndex + 1) / \(totalPages)"
        zoomView.imageView.accessibilityLabel = "第\(page.pageIndex + 1)页，共\(totalPages)页"

        // 如果已有缓存图片直接显示
        if let cached = MangaImageCacheService.shared.getCachedImage(
            for: page.imageURL,
            requestContext: page.imageRequestContext
        ) {
            zoomView.setImage(cached)
            activityIndicator.stopAnimating()
            retryButton.isHidden = true
        } else {
            zoomView.imageView.image = nil
            loadImage()
        }
    }

    // MARK: - 图片加载

    func loadImage() {
        guard let page else { return }

        loadTask?.cancel()
        retryButton.isHidden = true
        activityIndicator.startAnimating()

        loadTask = Task { [weak self] in
            let image = await MangaImageCacheService.shared.getImage(
                url: page.imageURL,
                requestContext: page.imageRequestContext
            )

            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                self.activityIndicator.stopAnimating()
                if let image {
                    self.zoomView.setImage(image)
                    self.retryButton.isHidden = true
                } else {
                    self.retryButton.isHidden = false
                }
            }
        }
    }

    // MARK: - Actions

    @objc private func retryTapped() {
        loadImage()
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        // 缩放状态下不处理翻页点击
        if zoomView.zoomScale > zoomView.minimumZoomScale + 0.1 {
            return
        }

        let location = gesture.location(in: view)
        let width = view.bounds.width
        let leftZone = width * 0.3
        let rightZone = width * 0.7

        if location.x < leftZone {
            onLeftTap?()
        } else if location.x > rightZone {
            onRightTap?()
        } else {
            onCenterTap?()
        }
    }

    /// 页面离开时重置缩放
    func resetZoomIfNeeded() {
        zoomView.resetZoom()
    }
}
