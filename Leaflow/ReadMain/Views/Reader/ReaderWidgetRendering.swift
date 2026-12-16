import SwiftUI
import UIKit

extension Notification.Name {
    /// 进入布局组件编辑模式
    static let readerEnterWidgetEditMode = Notification.Name("readerEnterWidgetEditMode")
}

/// 阅读器布局组件是否处于编辑模式（全局共享，所有页面渲染器读取）。
@MainActor
enum ReaderWidgetEditMode {
    static var isActive = false
}

struct ReaderWidgetSymbolState: Hashable {
    let name: String
    let variableValue: Double?
    let fontSize: CGFloat
    let tintColor: UIColor
}

@MainActor
private enum ReaderWidgetSymbolImageCache {
    private static var storage: [ReaderWidgetSymbolState: UIImage] = [:]
    private static var order: [ReaderWidgetSymbolState] = []
    private static let capacity = 16

    static func image(for state: ReaderWidgetSymbolState, create: () -> UIImage?) -> UIImage? {
        if let cached = storage[state] { return cached }
        guard let created = create() else { return nil }
        storage[state] = created
        order.append(state)
        if order.count > capacity {
            let evicted = order.removeFirst()
            storage.removeValue(forKey: evicted)
        }
        return created
    }
}

struct ReaderWidgetConfiguration: Equatable {
    let widgets: [LayoutWidget]
    let fontName: String
    let editing: Bool

    init(settings: ReadingSettings) {
        widgets = settings.layoutWidgets
        fontName = settings.widgetFont(size: 12).fontName
        editing = ReaderWidgetEditMode.isActive
    }
}

// MARK: - Widget Labels（自由定位组件）

@MainActor
protocol ReaderWidgetRendering: AnyObject {
    var isInteractive: Bool { get }
    var showsLayoutWidgets: Bool { get }
    var pageData: PageData? { get }
    var settings: ReadingSettings? { get set }
    var bookName: String { get set }
    var totalChapters: Int { get set }
    var widgetRefreshDriver: ReaderWidgetRefreshDriver { get }
    var widgetLabels: [UUID: UILabel] { get set }
    var widgetImageViews: [UUID: UIImageView] { get set }
    var lastWidgetIds: Set<UUID>? { get set }
    var renderedWidgetSymbols: [UUID: (view: ObjectIdentifier, state: ReaderWidgetSymbolState)] { get set }
    var renderedWidgetConfiguration: ReaderWidgetConfiguration? { get set }
}

extension ReaderWidgetRendering where Self: UIViewController {
    
    // MARK: - 动态内容定时刷新
    
    func startDynamicRefreshTimer() {
        updateDynamicRefreshRequirements()
        widgetRefreshDriver.setVisible(true)
    }
    
    func stopDynamicRefreshTimer() {
        widgetRefreshDriver.setVisible(false)
    }

    func updateDynamicRefreshRequirements() {
        guard let settings, let pageData else { return }
        widgetRefreshDriver.configure(
            widgets: settings.layoutWidgets,
            isFirstPage: pageData.isFirstPageOfChapter,
            enabled: isInteractive && showsLayoutWidgets && !ReaderWidgetEditMode.isActive
                && !pageData.isLoadingPlaceholder && !pageData.isErrorPlaceholder
        )
    }

    func makeWidgetContext(for pageData: PageData) -> ReaderDisplayContext {
        let tracker = ReadingDurationTracker.shared
        let remainingPagesInChapter = max(0, pageData.chapterTotalPages - pageData.pageIndex - 1)
        var context = ReaderDisplayContext(
            bookName: bookName,
            chapterTitle: pageData.chapterTitle,
            currentChapterIndex: pageData.chapterIndex,
            totalChapters: totalChapters,
            currentPageInChapter: pageData.pageIndex,
            totalPagesInChapter: pageData.chapterTotalPages,
            isFirstPageOfChapter: pageData.isFirstPageOfChapter
        )
        context.readingDurationMinutes = tracker.currentSessionMinutes
        context.estimatedRemainingMinutes = tracker.estimateRemainingMinutes(remainingPages: remainingPagesInChapter)
        context.chapterTitleShortMaxLength = 10
        
        return context
    }

    func refreshAllWidgetContent() {
        updateDynamicRefreshRequirements()
        guard showsLayoutWidgets, let settings, let pageData else { return }
        setupWidgetLabels(settings: settings)
        guard !pageData.isLoadingPlaceholder else { hideWidgetLabels(); return }
        updateWidgetLabels(context: makeWidgetContext(for: pageData), settings: settings, isFirstPage: pageData.isFirstPageOfChapter)
        renderedWidgetConfiguration = ReaderWidgetConfiguration(settings: settings)
    }

    func refreshWidgetConfigurationIfNeeded(settings: ReadingSettings, bookName: String, totalChapters: Int) {
        let contextChanged = self.bookName != bookName || self.totalChapters != totalChapters
        self.settings = settings
        self.bookName = bookName
        self.totalChapters = totalChapters
        guard isViewLoaded, contextChanged || renderedWidgetConfiguration != ReaderWidgetConfiguration(settings: settings) else { return }
        refreshAllWidgetContent()
    }

    func refreshDynamicContent(event: ReaderWidgetRefreshEvent = .all) {
        guard showsLayoutWidgets, !ReaderWidgetEditMode.isActive, let pageData, let settings,
              !pageData.isLoadingPlaceholder, !pageData.isErrorPlaceholder,
              settings.layoutWidgets.contains(where: {
                  $0.pageScope.shouldShow(isFirstPage: pageData.isFirstPageOfChapter) && event.includes($0)
              }) else { return }
        refreshWidgetLabels(context: makeWidgetContext(for: pageData), settings: settings, event: event)
    }
    
    // MARK: - Widget 创建与管理
    
    /// 创建/更新 widget labels，确保数量与 settings.layoutWidgets 一致
    func setupWidgetLabels(settings: ReadingSettings) {
        guard showsLayoutWidgets else {
            hideWidgetLabels()
            return
        }
        let widgets = settings.layoutWidgets
        let targetIds = Set(widgets.map { $0.id })
        
        // widget 配置在翻页间不变，相同时跳过
        if lastWidgetIds == targetIds { return }
        lastWidgetIds = targetIds
        
        let currentIds = Set(widgetLabels.keys)
        
        // 移除多余的
        for id in currentIds.subtracting(targetIds) {
            widgetLabels[id]?.removeFromSuperview()
            widgetLabels.removeValue(forKey: id)
            widgetImageViews[id]?.removeFromSuperview()
            widgetImageViews.removeValue(forKey: id)
            renderedWidgetSymbols.removeValue(forKey: id)
        }
        
        // 添加缺失的
        for widget in widgets {
            if widgetLabels[widget.id] == nil {
                let label = UILabel()
                label.numberOfLines = 1
                label.lineBreakMode = .byTruncatingTail
                view.addSubview(label)
                widgetLabels[widget.id] = label

                let imageView = UIImageView()
                imageView.contentMode = .scaleAspectFit
                imageView.isHidden = true
                view.addSubview(imageView)
                widgetImageViews[widget.id] = imageView
            }
        }

        // 编辑模式下新建的 labels 也立即隐藏
        if ReaderWidgetEditMode.isActive {
            for (_, label) in widgetLabels { label.isHidden = true }
            for (_, iv) in widgetImageViews { iv.isHidden = true }
        }
    }
    
    // MARK: - Widget 更新
    
    /// 更新 widget labels 的文本、样式和位置
    func updateWidgetLabels(context: ReaderDisplayContext, settings: ReadingSettings, isFirstPage: Bool) {
        guard showsLayoutWidgets else {
            hideWidgetLabels()
            return
        }
        // 编辑模式下隐藏所有 widget labels，直接返回
        if ReaderWidgetEditMode.isActive {
            hideWidgetLabels()
            return
        }

        let textColor = settings.textUIColor
        let pageWidth = view.bounds.width
        let pageHeight = view.bounds.height
        guard pageWidth > 0, pageHeight > 0 else { return }
        let visibleWidgets = settings.layoutWidgets.filter { $0.pageScope.shouldShow(isFirstPage: isFirstPage) }

        for widget in settings.layoutWidgets {
            guard let label = widgetLabels[widget.id],
                  let imageView = widgetImageViews[widget.id] else { continue }

            if !widget.pageScope.shouldShow(isFirstPage: isFirstPage) {
                label.isHidden = true
                imageView.isHidden = true
                continue
            }
            
            // 构建 per-widget context
            var ctx = context
            if widget.item == .customText {
                ctx.customDisplayText = widget.customText ?? ""
            }
            if widget.item == .customDateFormat {
                ctx.customDateFormatString = widget.customDateFormat ?? "yyyy/MM/dd HH:mm"
            }
            
            let content = widget.item.getContent(context: ctx)
            
            // 样式
            let color: UIColor
            if let hex = widget.customColorHex {
                color = UIColor(Color(hex: hex)).withAlphaComponent(widget.opacity)
            } else {
                color = textColor.withAlphaComponent(widget.opacity)
            }
            
            label.font = settings.widgetFont(size: widget.fontSize)
            label.textColor = color
            configureWidgetView(label: label, imageView: imageView, widget: widget, context: ctx, content: content, tintColor: color)
        }

        for widget in visibleWidgets {
            guard let label = widgetLabels[widget.id],
                  let imageView = widgetImageViews[widget.id] else { continue }
            applyWidgetLayout(label: label, imageView: imageView, widget: widget, pageWidth: pageWidth, pageHeight: pageHeight)
        }
    }
    
    /// 刷新动态 widget labels（定时器调用）
    func refreshWidgetLabels(context: ReaderDisplayContext, settings: ReadingSettings, event: ReaderWidgetRefreshEvent = .all) {
        guard showsLayoutWidgets else {
            hideWidgetLabels()
            return
        }
        // 编辑模式下跳过刷新，保持隐藏
        if ReaderWidgetEditMode.isActive {
            hideWidgetLabels()
            return
        }

        guard let pageData = pageData else { return }
        let isFirstPage = pageData.isFirstPageOfChapter
        let pageWidth = view.bounds.width
        let pageHeight = view.bounds.height
        
        for widget in settings.layoutWidgets {
            guard event.includes(widget),
                  let label = widgetLabels[widget.id],
                  let imageView = widgetImageViews[widget.id] else { continue }
            
            if !widget.pageScope.shouldShow(isFirstPage: isFirstPage) {
                label.isHidden = true
                imageView.isHidden = true
                continue
            }
            
            var ctx = context
            if widget.item == .customText {
                ctx.customDisplayText = widget.customText ?? ""
            }
            if widget.item == .customDateFormat {
                ctx.customDateFormatString = widget.customDateFormat ?? "yyyy/MM/dd HH:mm"
            }
            
            let content = widget.item.getContent(context: ctx)
            let tintColor = label.textColor ?? settings.textUIColor
            if configureWidgetView(label: label, imageView: imageView, widget: widget, context: ctx, content: content, tintColor: tintColor) {
                applyWidgetLayout(label: label, imageView: imageView, widget: widget, pageWidth: pageWidth, pageHeight: pageHeight)
            }
        }
    }

    func hideWidgetLabels() {
        for (_, label) in widgetLabels { label.isHidden = true }
        for (_, iv) in widgetImageViews { iv.isHidden = true }
    }

    // MARK: - Widget 布局

    func applyWidgetLayout(label: UILabel, imageView: UIImageView, widget: LayoutWidget, pageWidth: CGFloat, pageHeight: CGFloat) {
        let x = widget.xPercent * pageWidth
        let y = widget.yPercent * pageHeight
        let displayView: UIView = imageView.isHidden ? label : imageView
        let preferredSize = preferredWidgetSize(label: label, imageView: imageView, widget: widget)
        let preferredWidth = min(preferredSize.width, pageWidth)
        let preferredHeight = preferredSize.height

        let originX: CGFloat

        switch widget.textAlignment {
        case .left:
            label.textAlignment = .left
            originX = min(max(0, x), max(0, pageWidth - preferredWidth))
        case .right:
            label.textAlignment = .right
            originX = max(0, min(x - preferredWidth, pageWidth - preferredWidth))
        case .center:
            label.textAlignment = .center
            originX = min(max(0, x - preferredWidth / 2), max(0, pageWidth - preferredWidth))
        }

        displayView.frame = CGRect(
            x: originX,
            y: y - preferredHeight / 2,
            width: preferredWidth,
            height: preferredHeight
        )
    }

    func preferredWidgetSize(label: UILabel, imageView: UIImageView, widget: LayoutWidget) -> CGSize {
        if !imageView.isHidden, let image = imageView.image { return image.size }
        if widget.item == .batteryIcon || widget.item == .batteryIconWithNumber {
            return CGSize(width: ceil(widget.fontSize * 1.55 + 6), height: ceil(widget.fontSize + 3))
        }

        let preferredSize = label.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: ceil(label.font.lineHeight)))
        let intrinsicWidth = label.intrinsicContentSize.width
        return CGSize(width: ceil(max(preferredSize.width, intrinsicWidth)), height: ceil(label.font.lineHeight))
    }

    @discardableResult
    func configureWidgetView(label: UILabel, imageView: UIImageView, widget: LayoutWidget, context: ReaderDisplayContext, content: String, tintColor: UIColor) -> Bool {
        if let symbolName = widget.item.symbolName(context: context) {
            let state = ReaderWidgetSymbolState(name: symbolName, variableValue: widget.item.symbolVariableValue(context: context), fontSize: widget.fontSize, tintColor: tintColor)
            if let cached = renderedWidgetSymbols[widget.id], cached.view == ObjectIdentifier(imageView),
               cached.state == state, imageView.image != nil, !imageView.isHidden, label.isHidden { return false }
            if let image = ReaderWidgetSymbolImageCache.image(for: state, create: {
                makeWidgetSymbolImage(symbolName: symbolName, variableValue: state.variableValue, widget: widget, tintColor: tintColor)
            }) {
                renderedWidgetSymbols[widget.id] = (ObjectIdentifier(imageView), state)
                imageView.image = image
                imageView.isHidden = false
                label.attributedText = nil
                label.text = nil
                label.isHidden = true
                return true
            }
        }

        renderedWidgetSymbols.removeValue(forKey: widget.id)
        // UILabel may synthesize attributedText for plain text; its presence does
        // not mean the rendered value changed. These widgets own plain labels.
        guard label.text != content || label.isHidden
                || imageView.image != nil || !imageView.isHidden else { return false }
        imageView.image = nil
        imageView.isHidden = true
        label.attributedText = nil
        label.text = content
        label.isHidden = false
        return true
    }

    func makeWidgetSymbolImage(symbolName: String, variableValue: Double?, widget: LayoutWidget, tintColor: UIColor) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: widget.fontSize + 3, weight: .medium)        
        // 自定义带数字渲染的电池图标
        if symbolName.hasPrefix("custom.battery.number.") {
            let parts = symbolName.split(separator: ".")
            let text = parts.count > 3 ? String(parts[3]) : "--"
            guard let baseImage = UIImage(systemName: "battery.0", withConfiguration: config)?.withTintColor(tintColor, renderingMode: .alwaysOriginal) else { return nil }
            
            let format = UIGraphicsImageRendererFormat()
            format.scale = baseImage.scale
            let renderer = UIGraphicsImageRenderer(size: baseImage.size, format: format)
            let resultImage = renderer.image { _ in
                baseImage.draw(at: .zero)
                let font = UIFont.systemFont(ofSize: widget.fontSize * 0.65, weight: .bold)
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tintColor, .paragraphStyle: paragraphStyle]
                let tSize = text.size(withAttributes: attrs)
                let rect = CGRect(
                    x: (baseImage.size.width - tSize.width) / 2.0 - (baseImage.size.width * 0.05),
                    y: (baseImage.size.height - tSize.height) / 2.0,
                    width: tSize.width,
                    height: tSize.height
                )
                text.draw(in: rect, withAttributes: attrs)
            }
            return resultImage.withAlignmentRectInsets(baseImage.alignmentRectInsets)
                .withBaselineOffset(fromBottom: baseImage.baselineOffsetFromBottom ?? 0)
                .withRenderingMode(.alwaysOriginal)
        }
        let image: UIImage?
        if #available(iOS 16.0, *), let variableValue {
            image = UIImage(systemName: symbolName, variableValue: variableValue, configuration: config)
        } else {
            image = UIImage(systemName: symbolName, withConfiguration: config)
        }
        return image?.withTintColor(tintColor, renderingMode: .alwaysOriginal)
    }
}
