import SwiftUI
import UniformTypeIdentifiers
import WebKit

func restoreDefaultLayoutWidgets(_ settings: ReadingSettings) {
    settings.applyLayoutTemplate(.classic)
}

func restoreDefaultLayoutSettings(_ settings: ReadingSettings) {
    restoreDefaultLayoutWidgets(settings)
    settings.chapterTitleConfig = ChapterTitleConfig.default
    settings.layoutTemplate = .classic
    settings.widgetUseCustomFont = false
    settings.leftPageMargin = 16
    settings.rightPageMargin = 16
    settings.topInsetExtra = 0
    settings.bottomInsetExtra = 0
    settings.textIndent = 2
    settings.letterSpacing = 0
    settings.textAlignment = .justified
    settings.paragraphSeparatorLines = 0
}

// MARK: - 内嵌布局设置组件（直接嵌入主设置页面）

struct LayoutSettingsSection: View {
    @ObservedObject private var observedCustomFontService = CustomFontService.shared

    @ObservedObject var settings: ReadingSettings
    @Environment(\.dismiss) private var dismissSettings

    @State private var showResetAlert = false

    init(settings: Binding<ReadingSettings>) {
        _settings = ObservedObject(wrappedValue: settings.wrappedValue)
    }

    var body: some View {
        VStack(spacing: 12) {
            // ========== 自由定位编辑 ==========
            Button {
                NotificationCenter.default.post(name: .readerEnterWidgetEditMode, object: nil)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "hand.draw")
                        .font(.system(size: 14))
                    Text("在阅读页面上编辑位置")
                        .font(.readerUI(.subheadline).weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12))
                        .appThemeText(.secondary)
                }
                .foregroundColor(.accentColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)

            // ========== 组件使用自定义字体 ==========
            HStack(spacing: 10) {
                Image(systemName: "textformat")
                    .font(.system(size: 16))
                    .foregroundColor(settings.widgetUseCustomFont ? .accentColor : .secondary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text("组件使用自定义字体")
                        .font(.readerUI(.subheadline).weight(.medium))
                        .appThemeText(.primary)
                    if settings.widgetUseCustomFont && settings.fontFamily != "System" {
                        Text("当前：\(CustomFontService.shared.displayName(forFontFamily: settings.fontFamily))")
                            .font(.readerUI(.caption2))
                            .appThemeText(.secondary)
                    }
                }

                Spacer()

                Toggle("", isOn: $settings.widgetUseCustomFont)
                    .labelsHidden()
                    .tint(.accentColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(0.06))
            )
            .padding(.horizontal, 8)

            // ========== 恢复默认 ==========
            Button("恢复默认设置", role: .destructive) {
                showResetAlert = true
            }
            .font(.readerUI(.caption))
            .padding(.top, 4)
            .alert("恢复默认设置", isPresented: $showResetAlert) {
                Button("仅恢复页眉页脚", role: .destructive) {
                    restoreDefaultLayoutWidgets(settings)
                    settings.layoutTemplate = .classic
                }
                Button("恢复全部", role: .destructive) {
                    restoreDefaultLayoutSettings(settings)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅恢复页眉页脚会重置页面组件；恢复全部还将重置章节标题和排版设置。")
            }
        }
    }
}

// MARK: - 显示项网格选择器（不含"无"选项，用于 Widget 类型选择）

struct DisplayItemGrid: View {
    @Binding var selection: ReaderDisplayItem
    
    private let groups: [(String, [ReaderDisplayItem])] = [
        ("基础", [.bookName, .chapterTitle, .chapterTitleShort]),
        ("进度", [.pageProgress, .pageProgressText, .totalProgress, .totalProgressBar]),
        ("章节", [.chapterCount, .chapterCountShort]),
        ("时间", [.currentTime, .currentTimeWithSeconds, .currentDate, .customDateFormat, .weekday]),
        ("电量", [.batteryLevel, .batteryIcon, .batteryIconWithNumber, .batteryBar]),
        ("统计", [.readingDuration, .remainingTime]),
        ("其他", [.customText])
    ]
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(groups, id: \.0) { group in
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.0)
                        .font(.readerUI(size: 9))
                        .appThemeText(.secondary)
                    
                    if #available(iOS 16.0, *) {
                        FlowLayout(spacing: 6) {
                            ForEach(group.1, id: \.self) { item in
                                chipButton(item)
                            }
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), alignment: .leading)], alignment: .leading, spacing: 6) {
                            ForEach(group.1, id: \.self) { item in
                                chipButton(item)
                            }
                        }
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    private func chipButton(_ item: ReaderDisplayItem) -> some View {
        let isSelected = selection == item
        Button {
            selection = item
        } label: {
            Text(item.displayName)
                .font(.readerUI(size: 11))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.1))
                )
                .foregroundColor(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Flow Layout（标签自动换行布局）

@available(iOS 16.0, *)
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }
    
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (index, position) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), proposal: .unspecified)
        }
    }
    
    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxX: CGFloat = 0
        
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth && currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            positions.append(CGPoint(x: currentX, y: currentY))
            lineHeight = max(lineHeight, size.height)
            currentX += size.width + spacing
            maxX = max(maxX, currentX - spacing)
        }
        
        return (CGSize(width: maxX, height: currentY + lineHeight), positions)
    }
}

// MARK: - 紧凑型 Slider（标签和值在同一行）

struct CompactSlider: View {
    let label: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    var step: CGFloat = 1
    var unit: String = ""
    var multiplier: CGFloat = 1

    private var formattedValue: String {
        let displayValue = value * multiplier
        if displayValue.rounded() == displayValue {
            return "\(Int(displayValue))\(unit)"
        }
        return String(format: "%.1f%@", Double(displayValue), unit)
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(label)
                    .font(.readerUI(.subheadline))
                Spacer()
                Text(formattedValue)
                    .font(.readerUI(.subheadline))
                    .appThemeText(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}

// MARK: - 可选颜色选择器

struct OptionalColorPicker: View {
    let title: String
    @Binding var colorHex: String?
    let defaultLabel: String
    
    var body: some View {
        Toggle(title, isOn: Binding(
            get: { colorHex != nil },
            set: { newVal in
                if newVal {
                    colorHex = "999999"
                } else {
                    colorHex = nil
                }
            }
        ))
        
        if let hex = colorHex {
            ColorPicker("选择颜色", selection: Binding(
                get: { Color(hex: hex) },
                set: { newColor in
                    colorHex = newColor.toHex()
                }
            ))
        }
    }
}

private enum WidgetEditPageMode: String, CaseIterable, Identifiable {
    case firstPage = "首页"
    case normalPage = "正文"

    var id: String { rawValue }

    var isFirstPage: Bool {
        self == .firstPage
    }

    var widgetScope: WidgetPageScope {
        isFirstPage ? .firstPageOnly : .normalPageOnly
    }
}

// MARK: - 阅读页面原地编辑覆盖层

/// 直接覆盖在真实阅读页面上的 widget 编辑层
/// 底层是真实的 PageViewController，上面是透明交互层
struct WidgetEditOverlay: View {
    @ObservedObject var settings: ReadingSettings
    let onPreviewPageModeChange: (Bool) -> Void
    let onDismiss: () -> Void

    @State private var selectedWidgetId: UUID? = nil
    @State private var draggingWidgetId: UUID? = nil
    @State private var showAddPanel = false
    @State private var showEditPanel = false
    @State private var newWidgetItem: ReaderDisplayItem = .currentTime
    @State private var newCustomText: String = "自定义"

    /// 对齐辅助线
    @State private var hGuideY: CGFloat? = nil
    @State private var vGuideX: CGFloat? = nil
    /// 拖动开始时手指与 widget 锚点的偏移，防止拖拽瞬移
    @State private var dragStartOffset: CGSize = .zero
    /// 记录每个 widget 手柄尺寸，用于精确定位
    @State private var widgetHandleSizes: [UUID: CGSize] = [:]
    @State private var editToolbarFrame: CGRect = .zero
    @State private var editPageMode: WidgetEditPageMode

    @State private var canvasSize: CGSize = .zero
    private let snapThreshold: CGFloat = 0.02

    init(
        settings: ReadingSettings,
        isFirstPage: Bool,
        onPreviewPageModeChange: @escaping (Bool) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.settings = settings
        self.onPreviewPageModeChange = onPreviewPageModeChange
        self.onDismiss = onDismiss
        _editPageMode = State(initialValue: isFirstPage ? .firstPage : .normalPage)
    }

    private var visibleWidgets: [LayoutWidget] {
        settings.layoutWidgets.filter { $0.pageScope.shouldShow(isFirstPage: editPageMode.isFirstPage) }
    }

    /// 将 widget 的百分比坐标转换为 overlay 本地坐标
    private func localPos(_ widget: LayoutWidget, in frame: CGRect) -> CGPoint {
        CGPoint(
            x: widget.xPercent * frame.width,
            y: widget.yPercent * frame.height
        )
    }

    var body: some View {
        GeometryReader { geo in
            let frame = CGRect(origin: .zero, size: geo.size)

            ZStack {
                // 半透明暗色背景，点击空白区域取消选中
                Color.black.opacity(0.15)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            selectedWidgetId = nil
                        }
                    }

                // 对齐辅助线
                alignmentGuides(in: frame)

                // 可拖动的 widget 手柄
                ForEach(visibleWidgets) { widget in
                    if let index = settings.layoutWidgets.firstIndex(where: { $0.id == widget.id }) {
                        draggableHandle(widget: widget, index: index, in: frame)
                    }
                }

                // 选中 widget 旁的操作气泡
                selectedWidgetActions(in: frame)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    editToolbar
                        .padding(.horizontal, 12)
                        .background(
                            GeometryReader { toolbarGeo in
                                Color.clear
                                    .onAppear {
                                        editToolbarFrame = toolbarGeo.frame(in: .named("widgetEditOverlay"))
                                    }
                                    .lfOnChange(of: toolbarGeo.frame(in: .named("widgetEditOverlay"))) { _, newFrame in
                                        editToolbarFrame = newFrame
                                    }
                            }
                        )

                    Spacer(minLength: 0)
                }
            }
        }
        .coordinateSpace(name: "widgetEditOverlay")
        .lfOnGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
        .ignoresSafeArea()
        .sheet(isPresented: $showAddPanel) {
            addWidgetPanel
                .lfPresentationDetents([.medium])
                .appAppearanceColorScheme()
        }
        .sheet(isPresented: $showEditPanel) {
            if let selectedId = selectedWidgetId,
               let idx = settings.layoutWidgets.firstIndex(where: { $0.id == selectedId }) {
                editWidgetPanel(index: idx)
                    .lfPresentationDetents([.medium, .large])
                    .appAppearanceColorScheme()
            }
        }
        .lfOnChange(of: editPageMode) { _, _ in
            selectedWidgetId = nil
            draggingWidgetId = nil
            dragStartOffset = .zero
            hGuideY = nil
            vGuideX = nil
            showEditPanel = false
            onPreviewPageModeChange(editPageMode.isFirstPage)
        }
    }

    // MARK: - 可拖动手柄

    /// 与 UIKit applyWidgetLayout 完全一致的定位算法：
    /// 根据对齐方式和手柄尺寸，计算手柄中心坐标供 .position() 使用
    private func handleCenter(widget: LayoutWidget, localX: CGFloat, localY: CGFloat) -> CGPoint {
        let handleSize = widgetHandleSizes[widget.id] ?? .zero
        let w = handleSize.width
        let centerX: CGFloat
        switch widget.textAlignment {
        case .left:
            // UIKit: originX = x (文字左边缘 = 锚点)
            // 手柄内 16px padding → 手柄左边缘 = x - 16 → 手柄中心 = x - 16 + w/2
            centerX = w > 0 ? localX - 16 + w / 2 : localX
        case .right:
            // UIKit: originX = x - width (文字右边缘 = 锚点)
            // 手柄右边缘 = x + 16 → 手柄中心 = x + 16 - w/2
            centerX = w > 0 ? localX + 16 - w / 2 : localX
        case .center:
            // UIKit: originX = x - width/2 (文字中心 = 锚点)
            // 手柄中心 = x（padding 对称）
            centerX = localX
        }
        return CGPoint(x: centerX, y: localY)
    }

    @ViewBuilder
    private func draggableHandle(widget: LayoutWidget, index: Int, in frame: CGRect) -> some View {
        let isSelected = selectedWidgetId == widget.id
        let isDragging = draggingWidgetId == widget.id
        let pos = localPos(widget, in: frame)
        let center = handleCenter(widget: widget, localX: pos.x, localY: pos.y)

        let bgColor: Color = isSelected ? .accentColor.opacity(0.2) : .black.opacity(0.1)
        let borderColor: Color = isSelected ? .accentColor : .white.opacity(0.4)

        widgetHandlePreview(widget)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(handleBackground(bgColor: bgColor, borderColor: borderColor, isSelected: isSelected))
        .fixedSize()
        .background(handleSizeReader(widgetID: widget.id))
        .scaleEffect(isDragging ? 1.08 : 1.0)
        .animation(.easeInOut(duration: 0.12), value: isDragging)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedWidgetId = widget.id
            showEditPanel = true
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedWidgetId = selectedWidgetId == widget.id ? nil : widget.id
            }
        }
        .gesture(
            DragGesture(coordinateSpace: .named("widgetEditOverlay"))
                .onChanged { value in
                    handleDrag(widgetId: widget.id, location: value.location, startLocation: value.startLocation, size: frame.size)
                }
                .onEnded { _ in
                    draggingWidgetId = nil
                    dragStartOffset = .zero
                    hGuideY = nil
                    vGuideX = nil
                }
        )
        .position(x: center.x, y: center.y)
    }

    @ViewBuilder
    private func widgetHandlePreview(_ widget: LayoutWidget) -> some View {
        if widget.item == .batteryIconWithNumber {
            ZStack {
                Image(systemName: "battery.0")
                    .font(.system(size: widget.fontSize + 3, weight: .medium))
                Text("75")
                    .font(.system(size: widget.fontSize * 0.65, weight: .bold))
                    .offset(x: -(widget.fontSize + 3) * 0.1)
            }
            .foregroundColor(widgetColor(widget).opacity(widget.opacity))
        } else if widget.item == .batteryIcon {
            Image(systemName: "battery.75")
                .font(.system(size: widget.fontSize + 3, weight: .medium))
                .foregroundColor(widgetColor(widget).opacity(widget.opacity))
        } else {
            Text(widgetPreviewText(widget))
                .font(.system(size: widget.fontSize))
                .foregroundColor(widgetColor(widget).opacity(widget.opacity))
                .lineLimit(1)
        }
    }

    private func handleBackground(bgColor: Color, borderColor: Color, isSelected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(bgColor)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(borderColor, lineWidth: isSelected ? 2 : 1)
            )
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }

    private func handleSizeReader(widgetID: UUID) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { widgetHandleSizes[widgetID] = geo.size }
                .lfOnChange(of: geo.size) { _, newSize in widgetHandleSizes[widgetID] = newSize }
        }
    }

    // MARK: - 拖动处理（对齐吸附）

    private func handleDrag(widgetId: UUID, location: CGPoint, startLocation: CGPoint, size: CGSize) {
        guard let actualIndex = settings.layoutWidgets.firstIndex(where: { $0.id == widgetId }) else { return }

        // 自动拆分 allPages
        if settings.layoutWidgets[actualIndex].pageScope == .allPages {
            let original = settings.layoutWidgets[actualIndex]
            let otherScope: WidgetPageScope = editPageMode.isFirstPage ? .normalPageOnly : .firstPageOnly
            let currentScope: WidgetPageScope = editPageMode.widgetScope

            let otherWidget = LayoutWidget(
                item: original.item,
                xPercent: original.xPercent, yPercent: original.yPercent,
                fontSize: original.fontSize, opacity: original.opacity,
                customColorHex: original.customColorHex,
                customText: original.customText, customDateFormat: original.customDateFormat,
                pageScope: otherScope, textAlignment: original.textAlignment
            )
            settings.layoutWidgets[actualIndex].pageScope = currentScope
            settings.layoutWidgets.append(otherWidget)
        }

        // 第一次拖动事件：记录手指与 widget 锚点的偏移，后续拖动用偏移量计算新位置
        if draggingWidgetId != widgetId {
            let anchorX = settings.layoutWidgets[actualIndex].xPercent * size.width
            let anchorY = settings.layoutWidgets[actualIndex].yPercent * size.height
            dragStartOffset = CGSize(
                width: startLocation.x - anchorX,
                height: startLocation.y - anchorY
            )
        }

        draggingWidgetId = widgetId
        selectedWidgetId = widgetId

        // 用偏移量还原锚点位置，避免拖拽瞬间跳动
        var newX = (location.x - dragStartOffset.width) / size.width
        var newY = (location.y - dragStartOffset.height) / size.height

        let otherWidgets = settings.layoutWidgets.enumerated().filter { i, w in
            i != actualIndex && w.pageScope.shouldShow(isFirstPage: editPageMode.isFirstPage)
        }.map(\.element)

        var snappedVGuideX: CGFloat? = nil
        var snappedHGuideY: CGFloat? = nil

        for other in otherWidgets {
            if abs(newX - other.xPercent) < snapThreshold {
                newX = other.xPercent
                snappedVGuideX = other.xPercent * size.width
                break
            }
        }
        if abs(newX - 0.5) < snapThreshold {
            newX = 0.5
            snappedVGuideX = size.width / 2
        }

        for other in otherWidgets {
            if abs(newY - other.yPercent) < snapThreshold {
                newY = other.yPercent
                snappedHGuideY = other.yPercent * size.height
                break
            }
        }

        newX = max(0.02, min(0.98, newX))
        newY = max(0.02, min(0.98, newY))
        settings.layoutWidgets[actualIndex].xPercent = newX
        settings.layoutWidgets[actualIndex].yPercent = newY

        let oldH = hGuideY
        let oldV = vGuideX
        hGuideY = snappedHGuideY
        vGuideX = snappedVGuideX
        if (snappedHGuideY != nil && oldH == nil) || (snappedVGuideX != nil && oldV == nil) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    // MARK: - 对齐辅助线

    @ViewBuilder
    private func alignmentGuides(in frame: CGRect) -> some View {
        if let y = hGuideY {
            Rectangle()
                .fill(Color.cyan.opacity(0.6))
                .frame(width: frame.width, height: 0.5)
                .position(x: frame.width / 2, y: y - frame.minY)
                .allowsHitTesting(false)
        }
        if let x = vGuideX {
            Rectangle()
                .fill(Color.cyan.opacity(0.6))
                .frame(width: 0.5, height: frame.height)
                .position(x: x - frame.minX, y: frame.height / 2)
                .allowsHitTesting(false)
        }
    }

    // MARK: - 选中操作气泡

    @ViewBuilder
    private func selectedWidgetActions(in frame: CGRect) -> some View {
        if draggingWidgetId == nil,
           let selectedId = selectedWidgetId,
           let widget = settings.layoutWidgets.first(where: { $0.id == selectedId }) {
            let pos = localPos(widget, in: frame)
            let actionsY: CGFloat = pos.y > frame.height * 0.75 ? pos.y - 36 : pos.y + 32

            HStack(spacing: 10) {
                actionBubble(icon: "pencil", color: .accentColor) {
                    showEditPanel = true
                }
                actionBubble(icon: "trash", color: .red) {
                    withAnimation {
                        settings.layoutWidgets.removeAll { $0.id == selectedId }
                        selectedWidgetId = nil
                    }
                }
            }
            .position(x: pos.x, y: actionsY)
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func actionBubble(icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(color))
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        }
    }

    // MARK: - 顶部工具栏

    private var editToolbar: some View {
        VStack(alignment: .center, spacing: 10) {
            editPageModePicker

            overlayToolbarButton(icon: "plus", title: "添加组件") {
                showAddPanel = true
            }

            overlayToolbarButton(icon: "chevron.down", title: "退出编辑") {
                onDismiss()
            }
        }
    }

    private var editPageModePicker: some View {
        HStack(spacing: 4) {
            ForEach(WidgetEditPageMode.allCases) { mode in
                Button {
                    guard editPageMode != mode else { return }
                    editPageMode = mode
                } label: {
                    Text(mode.rawValue)
                        .font(.readerUI(size: 11, weight: .semibold))
                        .appThemeTextOrWhite(.primary, inverted: editPageMode == mode)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(
                            Capsule()
                                .fill(editPageMode == mode ? Color.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())
            }
        }
        .padding(4)
        .fixedSize()
        .modifier(GlassCardModifier(cornerRadius: 22))
    }

    private func defaultNewWidgetPosition() -> (x: CGFloat, y: CGFloat) {
        guard !editToolbarFrame.isEmpty else {
            return (0.76, 0.5)
        }

        let gap: CGFloat = 88
        let centerY = min(max(editToolbarFrame.midY / canvasSize.height, 0.12), 0.88)
        let rightX = (editToolbarFrame.maxX + gap) / canvasSize.width
        let leftX = (editToolbarFrame.minX - gap) / canvasSize.width

        let x: CGFloat
        if rightX <= 0.92 {
            x = rightX
        } else if leftX >= 0.08 {
            x = leftX
        } else {
            x = 0.76
        }

        return (min(max(x, 0.08), 0.92), centerY)
    }

    private func overlayToolbarButton(
        icon: String,
        title: String,
        foregroundColor: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.readerUI(.subheadline).weight(.medium))
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 16)
            .frame(height: 44)
        }
        .modifier(GlassCardModifier(cornerRadius: 22))
    }

    // MARK: - 添加组件面板

    private var addWidgetPanel: some View {
        LFNavigationStack {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("添加后可继续摆放")
                        .font(.readerUI(.subheadline).weight(.semibold))
                    Text("新组件会先避开中间工具栏出现，回到阅读页后再拖到想要的位置。")
                        .font(.readerUI(.caption))
                        .appThemeText(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.secondary.opacity(0.08))
                )
                .padding(.horizontal)

                DisplayItemGrid(selection: $newWidgetItem)
                    .padding(.horizontal)

                if newWidgetItem == .customText {
                    TextField("输入自定义文本", text: $newCustomText)
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal)
                }

                Button {
                    let position = defaultNewWidgetPosition()
                    var newWidget = LayoutWidget(
                        item: newWidgetItem, xPercent: position.x, yPercent: position.y,
                        fontSize: 12, opacity: 0.4,
                        pageScope: editPageMode.widgetScope
                    )
                    if newWidgetItem == .customText {
                        newWidget.customText = newCustomText.isEmpty ? "自定义" : newCustomText
                    }
                    withAnimation {
                        settings.layoutWidgets.append(newWidget)
                        selectedWidgetId = newWidget.id
                    }
                    showAddPanel = false
                } label: {
                    Text("添加组件")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal)

                Spacer()
            }
            .padding(.top)
            .navigationTitle(editPageMode.isFirstPage ? "添加首页组件" : "添加正文组件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消") { showAddPanel = false }
                }
            }
        }
    }

    // MARK: - 编辑组件面板

    @ViewBuilder
    private func editWidgetPanel(index: Int) -> some View {
        LFNavigationStack {
            List {
                Section("内容类型") {
                    DisplayItemGrid(selection: $settings.layoutWidgets[index].item)
                }

                if settings.layoutWidgets[index].item == .customText {
                    Section("自定义文本") {
                        TextField("输入文本", text: Binding(
                            get: { settings.layoutWidgets[index].customText ?? "" },
                            set: { settings.layoutWidgets[index].customText = $0 }
                        ))
                    }
                }

                if settings.layoutWidgets[index].item == .customDateFormat {
                    Section("日期格式") {
                        TextField("如 yyyy/MM/dd HH:mm", text: Binding(
                            get: { settings.layoutWidgets[index].customDateFormat ?? "yyyy/MM/dd HH:mm" },
                            set: { settings.layoutWidgets[index].customDateFormat = $0 }
                        ))
                    }
                }

                Section("样式") {
                    CompactSlider(label: "字号", value: $settings.layoutWidgets[index].fontSize,
                                  range: 8...24, step: 1, unit: "pt")
                    CompactSlider(label: "透明度", value: $settings.layoutWidgets[index].opacity,
                                  range: 0.1...1.0, step: 0.05, unit: "%", multiplier: 100)

                    Picker("对齐方式", selection: $settings.layoutWidgets[index].textAlignment) {
                        ForEach(WidgetTextAlignment.allCases, id: \.self) { align in
                            Text(align.displayName).tag(align)
                        }
                    }
                    .pickerStyle(.segmented)

                    OptionalColorPicker(
                        title: "自定义颜色",
                        colorHex: $settings.layoutWidgets[index].customColorHex,
                        defaultLabel: "跟随正文颜色"
                    )
                }

                Section("显示范围") {
                    Picker("显示页面", selection: $settings.layoutWidgets[index].pageScope) {
                        ForEach(WidgetPageScope.allCases, id: \.self) { scope in
                            Text(scope.displayName).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("精确位置") {
                    CompactSlider(label: "水平 X", value: $settings.layoutWidgets[index].xPercent,
                                  range: 0.02...0.98, step: 0.01, unit: "%", multiplier: 100)
                    CompactSlider(label: "垂直 Y", value: $settings.layoutWidgets[index].yPercent,
                                  range: 0.02...0.98, step: 0.01, unit: "%", multiplier: 100)
                }
            }
            .navigationTitle("编辑组件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showEditPanel = false }
                }
            }
        }
    }

    // MARK: - 辅助方法

    private func widgetPreviewText(_ widget: LayoutWidget) -> String {
        switch widget.item {
        case .bookName: return "书名示例"
        case .chapterTitle: return "第一章 初入江湖"
        case .chapterTitleShort: return "第一章 初..."
        case .pageProgress: return "1/10"
        case .pageProgressText: return "第1页/共10页"
        case .totalProgress: return "5.0%"
        case .totalProgressBar: return "●●●●●○○○○○"
        case .currentTime:
            let f = DateFormatter(); f.dateFormat = "HH:mm"
            return f.string(from: Date())
        case .currentTimeWithSeconds:
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            return f.string(from: Date())
        case .currentDate:
            let f = DateFormatter(); f.dateFormat = "MM-dd"
            return f.string(from: Date())
        case .customDateFormat:
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = widget.customDateFormat ?? "yyyy/MM/dd HH:mm"
            return f.string(from: Date())
        case .batteryLevel: return "85%"
        case .batteryIcon, .batteryIconWithNumber: return ""
        case .batteryBar: return "████░░"
        case .chapterCount: return "第1章/共100章"
        case .chapterCountShort: return "1/100"
        case .weekday:
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "EEEE"
            return f.string(from: Date())
        case .readingDuration: return "已读 32 分钟"
        case .remainingTime: return "约 15 分钟"
        case .customText: return widget.customText ?? "自定义文本"
        case .none: return ""
        }
    }

    private func widgetColor(_ widget: LayoutWidget) -> Color {
        if let hex = widget.customColorHex {
            return Color(hex: hex)
        }
        return settings.textColor
    }
}

#Preview {
    LayoutSettingsSection(settings: .constant(ReadingSettings.shared))
}
