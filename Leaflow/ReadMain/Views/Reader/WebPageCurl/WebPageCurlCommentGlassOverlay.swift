import UIKit

/// 翻页模式专属的原生液态玻璃（`UIGlassEffect`）卡片叠加层。
/// 贴合在 `WebPageCurlViewController.Front` 视图内、透明 `WKWebView` 之上，
/// 按 DOM `.comment-glass-slot` 回传的精确几何放置热评、本章说/讨论与作家说卡片。
@MainActor
final class WebPageCurlCommentGlassOverlay {
    struct Placement: Equatable {
        let faceIndex: Int
        let commentIndex: Int
        let frame: CGRect
        let presentation: WebViewCommentPresentationPayload
        let hasAction: Bool
    }

    private struct RenderSignature: Equatable {
        let placements: [Placement]
        let fontSize: CGFloat
        let fontName: String
        let textColorHex: String
        let isDarkMode: Bool
    }

    private final class PassThroughView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }

    private final class InteractiveGlassCardView: UIView {
        let faceIndex: Int
        let commentIndex: Int
        private let onTap: ((Int, Int) -> Void)?

        init(frame: CGRect, faceIndex: Int, commentIndex: Int, hasAction: Bool, onTap: ((Int, Int) -> Void)?) {
            self.faceIndex = faceIndex
            self.commentIndex = commentIndex
            self.onTap = hasAction ? onTap : nil
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = hasAction
            if hasAction {
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
                addGestureRecognizer(tap)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @objc private func handleTap() {
            onTap?(faceIndex, commentIndex)
        }
    }

    private let container: PassThroughView = {
        let view = PassThroughView()
        view.backgroundColor = .clear
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        return view
    }()

    private var lastSignature: RenderSignature?
    private var onSelect: ((Int, Int) -> Void)?

    var hasVisibleCards: Bool { !container.subviews.isEmpty }
    var view: UIView { container }

    func attach(to parent: UIViewController) {
        container.frame = parent.view.bounds
        parent.view.addSubview(container)
    }

    func update(
        placements: [Placement],
        readingFont: UIFont,
        textColor: UIColor,
        textColorHex: String,
        isDarkMode: Bool,
        onSelect: @escaping (Int, Int) -> Void
    ) {
        self.onSelect = onSelect
        let signature = RenderSignature(
            placements: placements,
            fontSize: readingFont.pointSize,
            fontName: readingFont.fontName,
            textColorHex: textColorHex,
            isDarkMode: isDarkMode
        )
        guard signature != lastSignature else { return }
        lastSignature = signature

        container.subviews.forEach { $0.removeFromSuperview() }
        guard !placements.isEmpty else { return }

        let style: UIUserInterfaceStyle = isDarkMode ? .dark : .light
        container.overrideUserInterfaceStyle = style

        for placement in placements {
            guard placement.frame.width >= 1, placement.frame.height >= 1 else { continue }
            guard let card = buildCard(
                placement: placement,
                readingFont: readingFont,
                textColor: textColor,
                interfaceStyle: style
            ) else { continue }
            container.addSubview(card)
        }
    }

    func snapshotImage(scale: CGFloat) -> UIImage? {
        guard hasVisibleCards, container.window != nil,
              container.bounds.width >= 1, container.bounds.height >= 1 else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: container.bounds.size, format: format).image { _ in
            container.drawHierarchy(in: container.bounds, afterScreenUpdates: false)
        }
    }

    // MARK: - 卡片构造

    private func buildCard(
        placement: Placement,
        readingFont: UIFont,
        textColor: UIColor,
        interfaceStyle: UIUserInterfaceStyle
    ) -> UIView? {
        switch placement.presentation.kind {
        case "hotReview":
            guard let info = placement.presentation.hotReview else { return nil }
            return buildHotReviewCard(
                placement: placement,
                info: info,
                readingFont: readingFont,
                textColor: textColor,
                interfaceStyle: interfaceStyle
            )
        case "chapterEndBanner":
            guard let info = placement.presentation.chapterEndBanner else { return nil }
            return buildChapterEndBannerCard(
                placement: placement,
                info: info,
                readingFont: readingFont,
                textColor: textColor,
                interfaceStyle: interfaceStyle
            )
        case "chapterEndCard":
            guard let info = placement.presentation.chapterEndCard else { return nil }
            return buildChapterEndCard(
                placement: placement,
                info: info,
                readingFont: readingFont,
                textColor: textColor,
                interfaceStyle: interfaceStyle
            )
        case "authorSay":
            guard let info = placement.presentation.authorSay else { return nil }
            return buildAuthorSayCard(
                placement: placement,
                info: info,
                readingFont: readingFont,
                textColor: textColor,
                interfaceStyle: interfaceStyle
            )
        default:
            return nil
        }
    }

    private func makeGlassContainer(
        frame: CGRect,
        cornerRadius: CGFloat,
        interfaceStyle: UIUserInterfaceStyle,
        isInteractive: Bool
    ) -> (effectView: UIVisualEffectView, contentView: UIView) {
        let effect: UIVisualEffect
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect()
            glass.isInteractive = isInteractive
            effect = glass
        } else {
            effect = UIBlurEffect(style: .systemUltraThinMaterial)
        }
        let effectView = UIVisualEffectView(effect: effect)
        effectView.overrideUserInterfaceStyle = interfaceStyle
        effectView.frame = frame
        effectView.layer.cornerRadius = cornerRadius
        effectView.layer.cornerCurve = .continuous
        effectView.clipsToBounds = true
        return (effectView, effectView.contentView)
    }

    private func buildHotReviewCard(
        placement: Placement,
        info: WebViewCommentPresentationPayload.HotReview,
        readingFont: UIFont,
        textColor: UIColor,
        interfaceStyle: UIUserInterfaceStyle
    ) -> UIView {
        let size = placement.frame.size
        let host = InteractiveGlassCardView(
            frame: placement.frame,
            faceIndex: placement.faceIndex,
            commentIndex: placement.commentIndex,
            hasAction: placement.hasAction,
            onTap: onSelect
        )
        let (glassView, content) = makeGlassContainer(
            frame: CGRect(origin: .zero, size: size),
            cornerRadius: size.height / 2,
            interfaceStyle: interfaceStyle,
            isInteractive: placement.hasAction
        )
        host.addSubview(glassView)

        let hPad: CGFloat = 16
        let badgeFont = UIFont.systemFont(ofSize: 11, weight: .semibold)
        let badgeText = info.badge
        let badgeTextSize = (badgeText as NSString).size(withAttributes: [.font: badgeFont])
        let badgeW = ceil(badgeTextSize.width) + 16
        let badgeH = ceil(badgeTextSize.height) + 6
        let badgeY = (size.height - badgeH) / 2

        let badgeBg = UIView(frame: CGRect(x: hPad, y: badgeY, width: badgeW, height: badgeH))
        badgeBg.backgroundColor = UIColor(red: 0.90, green: 0.27, blue: 0.27, alpha: 1.0)
        badgeBg.layer.cornerRadius = badgeH / 2
        badgeBg.layer.cornerCurve = .continuous
        content.addSubview(badgeBg)

        let badgeLbl = UILabel(frame: badgeBg.bounds)
        badgeLbl.font = badgeFont
        badgeLbl.textColor = .white
        badgeLbl.textAlignment = .center
        badgeLbl.text = badgeText
        badgeBg.addSubview(badgeLbl)

        let textX = badgeBg.frame.maxX + 8
        let textW = max(10, size.width - textX - hPad)
        let textLbl = UILabel(frame: CGRect(x: textX, y: 0, width: textW, height: size.height))
        textLbl.font = readingFont.withSize(readingFont.pointSize * 0.65)
        textLbl.textColor = textColor.withAlphaComponent(0.86)
        textLbl.numberOfLines = 1
        textLbl.lineBreakMode = .byTruncatingTail
        textLbl.text = info.content
        content.addSubview(textLbl)

        return host
    }

    private func buildChapterEndBannerCard(
        placement: Placement,
        info: WebViewCommentPresentationPayload.ChapterEndBanner,
        readingFont: UIFont,
        textColor: UIColor,
        interfaceStyle: UIUserInterfaceStyle
    ) -> UIView {
        let size = placement.frame.size
        let baseFontSize = readingFont.pointSize
        let host = InteractiveGlassCardView(
            frame: placement.frame,
            faceIndex: placement.faceIndex,
            commentIndex: placement.commentIndex,
            hasAction: placement.hasAction,
            onTap: onSelect
        )
        let (glassView, content) = makeGlassContainer(
            frame: CGRect(origin: .zero, size: size),
            cornerRadius: min(size.height / 2, 22),
            interfaceStyle: interfaceStyle,
            isInteractive: placement.hasAction
        )
        host.addSubview(glassView)

        let hPad: CGFloat = 16
        let titleLabel = UILabel()
        titleLabel.text = info.title
        titleLabel.font = UIFont.systemFont(ofSize: baseFontSize * 0.65, weight: .semibold)
        titleLabel.textColor = textColor.withAlphaComponent(0.66)
        titleLabel.sizeToFit()
        titleLabel.frame.origin = CGPoint(x: hPad, y: (size.height - titleLabel.frame.height) / 2)
        content.addSubview(titleLabel)

        let trailingLabel = UILabel()
        trailingLabel.text = info.trailingText.map { "\($0) ›" } ?? "查看评论 ›"
        trailingLabel.font = UIFont.systemFont(ofSize: baseFontSize * 0.58, weight: .regular)
        trailingLabel.textColor = textColor.withAlphaComponent(0.42)
        trailingLabel.sizeToFit()
        trailingLabel.frame.origin = CGPoint(
            x: size.width - hPad - trailingLabel.frame.width,
            y: (size.height - trailingLabel.frame.height) / 2
        )
        content.addSubview(trailingLabel)

        return host
    }

    private func buildChapterEndCard(
        placement: Placement,
        info: WebViewCommentPresentationPayload.ChapterEndCard,
        readingFont: UIFont,
        textColor: UIColor,
        interfaceStyle: UIUserInterfaceStyle
    ) -> UIView {
        let size = placement.frame.size
        let baseFontSize = readingFont.pointSize
        let hPad: CGFloat = 16
        let host = InteractiveGlassCardView(
            frame: placement.frame,
            faceIndex: placement.faceIndex,
            commentIndex: placement.commentIndex,
            hasAction: placement.hasAction,
            onTap: onSelect
        )
        let (glassView, content) = makeGlassContainer(
            frame: CGRect(origin: .zero, size: size),
            cornerRadius: min(size.height / 2, 24),
            interfaceStyle: interfaceStyle,
            isInteractive: placement.hasAction
        )
        host.addSubview(glassView)

        let titleFont = UIFont.systemFont(ofSize: baseFontSize * 0.65, weight: .semibold)
        let headerH: CGFloat = 12 + ceil(titleFont.lineHeight) + 12

        let titleLabel = UILabel()
        titleLabel.text = info.title
        titleLabel.font = titleFont
        titleLabel.textColor = textColor.withAlphaComponent(0.64)
        titleLabel.sizeToFit()
        titleLabel.frame.origin = CGPoint(x: hPad, y: (headerH - titleLabel.frame.height) / 2)
        content.addSubview(titleLabel)

        let countLabel = UILabel()
        countLabel.text = info.countText.map { "\($0) ›" } ?? "查看评论 ›"
        countLabel.font = UIFont.systemFont(ofSize: baseFontSize * 0.58, weight: .regular)
        countLabel.textColor = textColor.withAlphaComponent(0.38)
        countLabel.sizeToFit()
        countLabel.frame.origin = CGPoint(
            x: size.width - hPad - countLabel.frame.width,
            y: (headerH - countLabel.frame.height) / 2
        )
        content.addSubview(countLabel)

        var cursorY = headerH

        if info.items.isEmpty, let emptyMessage = info.emptyMessage, !emptyMessage.isEmpty {
            let sep = UIView(frame: CGRect(x: hPad, y: cursorY, width: size.width - hPad * 2, height: 0.5))
            sep.backgroundColor = textColor.withAlphaComponent(0.08)
            content.addSubview(sep)
            cursorY += 0.5

            let emptyLabel = UILabel(frame: CGRect(
                x: hPad,
                y: cursorY + 8,
                width: size.width - hPad * 2,
                height: max(18, size.height - cursorY - 16)
            ))
            emptyLabel.font = UIFont.systemFont(ofSize: baseFontSize * 0.60, weight: .regular)
            emptyLabel.textColor = textColor.withAlphaComponent(0.54)
            emptyLabel.textAlignment = .center
            emptyLabel.text = emptyMessage
            content.addSubview(emptyLabel)
            return host
        }

        let nameFont = UIFont.systemFont(ofSize: baseFontSize * 0.62, weight: .medium)
        let bodyFont = readingFont.withSize(baseFontSize * 0.62)
        let nameH = ceil(nameFont.lineHeight)
        let bodyLineH = ceil(bodyFont.lineHeight)

        for item in info.items {
            guard cursorY < size.height - 16 else { break }
            let sep = UIView(frame: CGRect(x: hPad, y: cursorY, width: size.width - hPad * 2, height: 0.5))
            sep.backgroundColor = textColor.withAlphaComponent(0.08)
            content.addSubview(sep)
            cursorY += 0.5

            let rowTop = cursorY + 11
            var nameMaxX = size.width - hPad

            if let likeCount = item.likeCount, !likeCount.isEmpty {
                let likeFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                let likeText = "♡ \(likeCount)"
                let likeTxtSize = (likeText as NSString).size(withAttributes: [.font: likeFont])
                let likeW = ceil(likeTxtSize.width) + 14
                let likeH = ceil(likeTxtSize.height) + 5
                let likeX = size.width - hPad - likeW
                let likeY = rowTop + (nameH - likeH) / 2

                let likeBg = UIView(frame: CGRect(x: likeX, y: likeY, width: likeW, height: likeH))
                likeBg.backgroundColor = textColor.withAlphaComponent(0.06)
                likeBg.layer.cornerRadius = likeH / 2
                likeBg.layer.cornerCurve = .continuous
                content.addSubview(likeBg)

                let likeLbl = UILabel(frame: likeBg.bounds)
                likeLbl.text = likeText
                likeLbl.font = likeFont
                likeLbl.textColor = textColor.withAlphaComponent(0.44)
                likeLbl.textAlignment = .center
                likeBg.addSubview(likeLbl)

                nameMaxX = likeX - 10
            }

            let nameLbl = UILabel(frame: CGRect(x: hPad, y: rowTop, width: max(10, nameMaxX - hPad), height: nameH))
            nameLbl.text = item.userName
            nameLbl.font = nameFont
            nameLbl.textColor = textColor.withAlphaComponent(0.58)
            nameLbl.numberOfLines = 1
            nameLbl.lineBreakMode = .byTruncatingTail
            content.addSubview(nameLbl)

            let bodyY = rowTop + nameH + 5
            let bodyW = size.width - hPad * 2
            let bodyLbl = UILabel(frame: CGRect(x: hPad, y: bodyY, width: bodyW, height: 0))
            bodyLbl.font = bodyFont
            bodyLbl.textColor = textColor.withAlphaComponent(0.84)
            bodyLbl.numberOfLines = 2
            bodyLbl.lineBreakMode = .byTruncatingTail
            bodyLbl.text = item.content
            bodyLbl.sizeToFit()
            let clampedBodyH = min(bodyLineH * 2, ceil(bodyLbl.frame.height))
            bodyLbl.frame = CGRect(x: hPad, y: bodyY, width: bodyW, height: clampedBodyH)
            content.addSubview(bodyLbl)

            cursorY = bodyLbl.frame.maxY + 11
        }

        return host
    }

    private func buildAuthorSayCard(
        placement: Placement,
        info: WebViewCommentPresentationPayload.AuthorSay,
        readingFont: UIFont,
        textColor: UIColor,
        interfaceStyle: UIUserInterfaceStyle
    ) -> UIView {
        let size = placement.frame.size
        let baseFontSize = readingFont.pointSize
        let hPad: CGFloat = 16
        let host = InteractiveGlassCardView(
            frame: placement.frame,
            faceIndex: placement.faceIndex,
            commentIndex: placement.commentIndex,
            hasAction: placement.hasAction,
            onTap: onSelect
        )
        let (glassView, content) = makeGlassContainer(
            frame: CGRect(origin: .zero, size: size),
            cornerRadius: min(size.height / 2, 24),
            interfaceStyle: interfaceStyle,
            isInteractive: placement.hasAction
        )
        host.addSubview(glassView)

        let badgeFont = UIFont.systemFont(ofSize: baseFontSize * 0.58, weight: .semibold)
        let badgeSize = (info.title as NSString).size(withAttributes: [.font: badgeFont])
        let badgeH = max(22, ceil(badgeFont.lineHeight) + 8)
        let badgeW = ceil(badgeSize.width) + 20
        let badgeY: CGFloat = 14

        let badgeView = UIView(frame: CGRect(x: hPad, y: badgeY, width: badgeW, height: badgeH))
        badgeView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.14)
        badgeView.layer.cornerRadius = badgeH / 2
        badgeView.layer.cornerCurve = .continuous
        content.addSubview(badgeView)

        let badgeLabel = UILabel(frame: badgeView.bounds)
        badgeLabel.text = info.title
        badgeLabel.font = badgeFont
        badgeLabel.textColor = .systemBlue
        badgeLabel.textAlignment = .center
        badgeView.addSubview(badgeLabel)

        if let authorName = info.authorName, !authorName.isEmpty {
            let nameX = badgeView.frame.maxX + 10
            let nameLbl = UILabel(frame: CGRect(
                x: nameX,
                y: badgeY,
                width: max(10, size.width - nameX - hPad),
                height: badgeH
            ))
            nameLbl.text = authorName
            nameLbl.font = UIFont.systemFont(ofSize: baseFontSize * 0.60, weight: .semibold)
            nameLbl.textColor = textColor.withAlphaComponent(0.68)
            nameLbl.numberOfLines = 1
            nameLbl.lineBreakMode = .byTruncatingTail
            content.addSubview(nameLbl)
        }

        let bodyY = badgeY + badgeH + 10
        let bodyW = size.width - hPad * 2
        let bodyFont = readingFont.withSize(baseFontSize * 0.66)
        let bodyLbl = UILabel(frame: CGRect(x: hPad, y: bodyY, width: bodyW, height: 0))
        bodyLbl.font = bodyFont
        bodyLbl.textColor = textColor.withAlphaComponent(0.84)
        bodyLbl.numberOfLines = 4
        bodyLbl.lineBreakMode = .byTruncatingTail
        bodyLbl.text = info.body
        bodyLbl.sizeToFit()
        let maxBodyH = ceil(bodyFont.lineHeight) * 4
        bodyLbl.frame = CGRect(x: hPad, y: bodyY, width: bodyW, height: min(maxBodyH, ceil(bodyLbl.frame.height)))
        content.addSubview(bodyLbl)

        if let expectText = info.expectText, !expectText.isEmpty {
            let expectY = bodyLbl.frame.maxY + 10
            var textX = hPad
            if let label = info.expectLabel, !label.isEmpty {
                let labelFont = UIFont.systemFont(ofSize: baseFontSize * 0.54, weight: .bold)
                let labelSize = (label as NSString).size(withAttributes: [.font: labelFont])
                let pillW = ceil(labelSize.width) + 16
                let pillH = ceil(labelSize.height) + 6
                let pill = UIView(frame: CGRect(x: hPad, y: expectY, width: pillW, height: pillH))
                pill.backgroundColor = UIColor(red: 0.90, green: 0.27, blue: 0.27, alpha: 0.14)
                pill.layer.cornerRadius = pillH / 2
                pill.layer.cornerCurve = .continuous
                content.addSubview(pill)

                let pillLbl = UILabel(frame: pill.bounds)
                pillLbl.text = label
                pillLbl.font = labelFont
                pillLbl.textColor = UIColor(red: 0.90, green: 0.27, blue: 0.27, alpha: 1.0)
                pillLbl.textAlignment = .center
                pill.addSubview(pillLbl)
                textX = pill.frame.maxX + 8
            }

            let expectLbl = UILabel(frame: CGRect(
                x: textX,
                y: expectY,
                width: max(10, size.width - textX - hPad),
                height: 20
            ))
            expectLbl.text = expectText
            expectLbl.font = UIFont.systemFont(ofSize: baseFontSize * 0.56, weight: .regular)
            expectLbl.textColor = textColor.withAlphaComponent(0.45)
            expectLbl.numberOfLines = 1
            expectLbl.lineBreakMode = .byTruncatingTail
            content.addSubview(expectLbl)
        }

        return host
    }
}
