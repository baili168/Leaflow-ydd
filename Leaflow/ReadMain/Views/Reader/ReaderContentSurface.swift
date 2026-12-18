import SwiftUI

struct ReaderContentSurface<MenuOverlay: View, WidgetOverlay: View>: View {
    @Environment(\.displayScale) private var displayScale
    @ObservedObject var vm: ReaderViewModel
    let colorVersion: Int
    let readerColorScheme: ColorScheme
    let gestureDismissController: ReaderPresentationDismissController
    let isWidgetEditMode: Bool
    @Binding var chapterSliderValue: Double
    @Binding var chapterSliderDraftValue: Double?
    @Binding var showMenu: Bool
    @Binding var showChapterList: Bool
    @Binding var showChangeSource: Bool
    @Binding var isSliderChanging: Bool

    let pageTurnCommand: ReaderPageTurnCommand?
    let onDismiss: () -> Void
    let onGestureDismiss: () -> Void
    let onSwipeUpProgress: (ReaderGestureDismissState) -> Void
    let onSwipeUpCancel: () -> Void
    let onMenuDismiss: () -> Void
    @ViewBuilder let widgetEditOverlay: () -> WidgetOverlay
    @ViewBuilder let menuOverlay: (GeometryProxy) -> MenuOverlay

    private var currentChapterPageRange: (start: Int, end: Int, count: Int) {
        vm.chapterPageMeta[vm.currentChapterIndex] ?? (0, 0, 1)
    }

    private var currentPageInChapter: Int {
        let range = currentChapterPageRange
        return max(0, vm.currentPageIndex - range.start)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ReaderContentBackground(settings: vm.settings, size: geometry.size)

                let isDoublePageActive = ReaderDoublePagePolicy.isEffective(
                    settings: vm.settings,
                    containerSize: geometry.size
                )

                mainContent(isDoublePageActive: isDoublePageActive)

                if let message = vm.loadingIndicatorMessage {
                    ReaderLoadingIndicatorOverlay(
                        message: message,
                        safeAreaTop: geometry.safeAreaInsets.top,
                        isCancellable: vm.canCancelLoadingIndicator,
                        onCancel: { vm.handleLoadingIndicatorTap() }
                    )
                }

                widgetEditOverlay()

                if showMenu {
                    menuOverlay(geometry)
                }

                ReaderUITestMenuTrigger(isPresented: $showMenu, identifier: "reader.test.showMenu")
            }
            .readerGestureDismissEffect(controller: gestureDismissController)
            .onAppear {
                if vm.updatePaginationBoundsIfNeeded(size: geometry.size) {
                    vm.requestRebuild()
                }
            }
            .lfOnChange(of: geometry.size) { _, newSize in
                if vm.updatePaginationBoundsIfNeeded(size: newSize) {
                    vm.requestRebuild()
                }
            }
            .lfOnChange(of: showMenu) { _, isOpen in
                if isOpen {
                    isSliderChanging = false
                    chapterSliderDraftValue = nil
                    chapterSliderValue = Double(currentPageInChapter)
                } else {
                    onMenuDismiss()
                }
            }
        }
        .accessibilityIdentifier("reader.surface")
    }

    @ViewBuilder
    private func mainContent(isDoublePageActive: Bool) -> some View {
        if let error = vm.loadError {
            ReaderErrorView(
                textColor: vm.settings.textColor,
                message: error,
                onDismiss: onDismiss
            ) {
                VStack(spacing: 12) {
                    ReaderRetryButton { Task { await vm.retryLoading() } }

                    Button {
                        showChangeSource = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("换源")
                        }
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(vm.settings.textColor.opacity(0.1))
                        .foregroundColor(vm.settings.textColor)
                        .cornerRadius(12)
                    }
                }
            }
        } else if vm.settings.pageMode == .verticalScroll {
            if vm.chapters.isEmpty {
                ReaderLoadingView(settings: vm.settings, showsIndicator: !vm.isRestoringCachedBook) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showMenu.toggle()
                    }
                }
            } else {
                WebViewVerticalScrollReader(
                    vm: vm,
                    colorVersion: colorVersion &* 31 &+ vm.renderCommitVersion,
                    settingsVersion: vm.webViewSettingsVersion
                        &* 31 &+ vm.settings.appearanceVersion
                        &* 31 &+ vm.webViewSettingsSignature,
                    navigationVersion: vm.webViewNavigationVersion,
                    menuVisible: showMenu || isWidgetEditMode,
                    onTap: {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            showMenu.toggle()
                        }
                    }
                )
                .id("webview-vertical-scroll")
                .ignoresSafeArea()
            }
        } else if vm.pages.isEmpty {
            ReaderLoadingView(settings: vm.settings, showsIndicator: !vm.isRestoringCachedBook) {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showMenu.toggle()
                }
            }
        } else {
            PageViewController(
                pages: vm.pages,
                currentPageIndex: vm.currentPageIndex,
                settings: vm.settings,
                bookName: vm.book.bookname,
                totalChapters: vm.chapters.count,
                speechHighlight: ReaderSpeechHighlight(anchor: vm.activeReadAloudAnchor, pages: vm.pages),
                // Chapter commits update PageData without invalidating unrelated page caches.
                colorVersion: (colorVersion &* 31 &+ vm.settings.appearanceVersion)
                    &* 31 &+ vm.settings.contentCustomizationVersion,
                isRebuildPending: vm.isRenderRebuildPending || vm.paginationFailure != nil || vm.settings.needsRepagination,
                isDoublePageActive: isDoublePageActive,
                menuVisible: showMenu || isWidgetEditMode,
                pageTurnCommand: pageTurnCommand,
                openingPage: vm.preparedOpeningPage,
                onTap: {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showMenu.toggle()
                    }
                },
                onSwipeUp: onGestureDismiss,
                onSwipeUpDown: {
                    showChapterList = true
                },
                onSwipeUpProgress: onSwipeUpProgress,
                onSwipeUpCancel: onSwipeUpCancel,
                onPageCommitted: { commit in
                    vm.commitPageTurn(commit)
                },
                onCommentTap: { comment, chapterIndex in
                    vm.handleParagraphCommentTap(comment, chapterIndex: chapterIndex)
                }
            )
            .id("\(vm.settings.pageMode.pagedSurfaceIdentity.rawValue)-\(isDoublePageActive ? "double" : "single")")
            .ignoresSafeArea()
            .onAppear {
                let visibleIndices = visiblePageIndices(
                    for: vm.currentPageIndex,
                    isDoublePageActive: isDoublePageActive
                )
                vm.activateCurrentVisiblePages(visibleIndices, reason: "surface.onAppear")
            }
            .lfOnChange(of: vm.currentPageIndex) { oldIndex, newIndex in
                guard oldIndex != newIndex else { return }
                let didChangeLogicalPage = vm.onPageIndexChanged(from: oldIndex, to: newIndex)
                guard didChangeLogicalPage else { return }
                let visibleIndices = visiblePageIndices(
                    for: newIndex,
                    isDoublePageActive: isDoublePageActive
                )
                vm.onVisiblePageIndicesChanged(visibleIndices)
                if showMenu {
                    let slider = Double(currentPageInChapter)
                    if chapterSliderValue != slider {
                        chapterSliderValue = slider
                    }
                }
            }
        }
    }

    private func visiblePageIndices(for pageIndex: Int, isDoublePageActive: Bool) -> [Int] {
        isDoublePageActive
            ? ReaderDoublePagePolicy.visiblePageIndices(for: pageIndex, pageCount: vm.pages.count)
            : [pageIndex]
    }
}

private struct ReaderContentBackground: View {
    @ObservedObject var settings: ReadingSettings
    let size: CGSize

    var body: some View {
        Group {
            if let bgImage = settings.backgroundUIImage {
                Image(uiImage: bgImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                settings.backgroundColor
            }
        }
        .ignoresSafeArea()
    }
}

private struct ReaderLoadingView: View {
    @ObservedObject var settings: ReadingSettings
    var showsIndicator = true
    let onTap: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if showsIndicator {
                ProgressView()
                    .controlSize(.large)
                    .tint(settings.textColor.opacity(0.5))
                Text("加载中...")
                    .font(.headline)
                    .foregroundColor(settings.textColor.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

struct ReaderLoadingIndicatorOverlay: View {
    let message: String
    let safeAreaTop: CGFloat
    let isCancellable: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack {
            Spacer().frame(height: safeAreaTop + 12)
            if isCancellable {
                Button(action: onCancel) {
                    ReaderLoadingIndicatorLabel(message: message, showsCancelIcon: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消加载")
                .accessibilityHint("点击取消当前章节加载")
            } else {
                ReaderLoadingIndicatorLabel(message: message, showsCancelIcon: false)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(isCancellable)
        .transition(.opacity)
    }
}

private struct ReaderLoadingIndicatorLabel: View {
    let message: String
    let showsCancelIcon: Bool

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(message)
                .font(.caption)
                .appThemeText(.secondary)
            if showsCancelIcon {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .appThemeText(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.clear)
        .ifAvailableRegularGlassCapsule(interactive: showsCancelIcon)
        .clipShape(Capsule())
        .shadow(radius: 2)
    }
}
