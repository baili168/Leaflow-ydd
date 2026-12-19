import UIKit

/// 支持捏合缩放和双击缩放的 UIScrollView 容器
///
/// 参考 Aidoku 的 ZoomableScrollView，简化实现。
/// 包含一个 imageView 作为唯一内容视图。
class ZoomableImageScrollView: UIScrollView, UIScrollViewDelegate {

    let imageView = UIImageView()

    /// 双击切换缩放（1x ↔ 2x）
    private lazy var doubleTapGesture: UITapGestureRecognizer = {
        let g = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        g.numberOfTapsRequired = 2
        return g
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        delegate = self
        minimumZoomScale = 1.0
        maximumZoomScale = 5.0
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bouncesZoom = true

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityIdentifier = "reader.raster.page"
        imageView.accessibilityLabel = "阅读器图片页"
        addSubview(imageView)
        addGestureRecognizer(doubleTapGesture)
    }

    /// 设置图片并更新布局
    func setImage(_ image: UIImage?) {
        imageView.image = image
        imageView.accessibilityValue = image == nil ? "loading" : "loaded"
        guard let image else { return }

        let imageSize = image.size
        let boundsSize = bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }

        // 计算使图片适配屏幕的缩放比例
        let widthRatio = boundsSize.width / imageSize.width
        let heightRatio = boundsSize.height / imageSize.height
        let fitScale = min(widthRatio, heightRatio)

        let scaledSize = CGSize(
            width: imageSize.width * fitScale,
            height: imageSize.height * fitScale
        )

        imageView.frame = CGRect(origin: .zero, size: scaledSize)
        contentSize = scaledSize

        minimumZoomScale = 1.0
        maximumZoomScale = max(5.0, 1.0 / fitScale)
        zoomScale = 1.0

        centerImageView()
    }

    /// 重置缩放到 1x
    func resetZoom(animated: Bool = false) {
        setZoomScale(1.0, animated: animated)
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImageView()
    }

    // MARK: - 双击缩放

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.1 {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let targetScale: CGFloat = min(2.5, maximumZoomScale)
            let size = CGSize(
                width: bounds.width / targetScale,
                height: bounds.height / targetScale
            )
            let origin = CGPoint(
                x: point.x - size.width / 2,
                y: point.y - size.height / 2
            )
            zoom(to: CGRect(origin: origin, size: size), animated: true)
        }
    }

    // MARK: - 居中

    private func centerImageView() {
        let boundsSize = bounds.size
        var frameToCenter = imageView.frame

        if frameToCenter.size.width < boundsSize.width {
            frameToCenter.origin.x = (boundsSize.width - frameToCenter.size.width) / 2
        } else {
            frameToCenter.origin.x = 0
        }

        if frameToCenter.size.height < boundsSize.height {
            frameToCenter.origin.y = (boundsSize.height - frameToCenter.size.height) / 2
        } else {
            frameToCenter.origin.y = 0
        }

        imageView.frame = frameToCenter
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if imageView.image != nil, zoomScale == 1.0 {
            setImage(imageView.image)
        }
    }
}
