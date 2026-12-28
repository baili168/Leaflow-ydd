import SwiftUI
import UniformTypeIdentifiers

struct BookshelfReaderPresentation: Identifiable {
    let item: BookshelfItem
    let textReader: ReaderViewModel?

    var id: String { item.id }

    @MainActor
    static func prepare(for item: BookshelfItem, bookService: BookService) async -> Self? {
        guard !Task.isCancelled else { return nil }
        guard case .network(let book) = item else {
            return Self(item: item, textReader: nil)
        }
        let latestBook = ReaderRouter.latestBook(for: book, bookService: bookService)
        guard ReaderRouter.isTextBook(latestBook) else {
            return Self(item: .network(latestBook), textReader: nil)
        }
        let reader = ReaderViewModel(book: latestBook, bookService: bookService)
        await reader.prepareCachedBookForPresentation()
        guard !Task.isCancelled else {
            reader.cancelAllTasks()
            return nil
        }
        return Self(item: .network(latestBook), textReader: reader)
    }
}

private struct BookshelfPresentationsModifier: ViewModifier {
    @State private var readerPresentation: BookshelfReaderPresentation?
    @State private var continueImportQueue = false
    @ObservedObject var vm: BookshelfViewModel
    @ObservedObject var bookService: BookService
    @ObservedObject var localBookService: LocalBookService
    @ObservedObject var tabSelection: TabSelection
    @Binding
    var showingImport: Bool
    @Binding var isEditing: Bool
    @Binding var selectedBooks: Set<String>
    @Binding var readingItem: BookshelfItem?
    @Binding var readerSourceFrame: CGRect?
    @Binding var refreshFailed: (total: Int, failed: Int)?
    @Binding var showRefreshResult: Bool
    @Binding var showAddGroup: Bool
    @Binding var newGroupName: String
    @Binding var showGroupPicker: Bool
    @Binding var importFile: CopiedImportFile?
    @Binding var pendingImportFiles: [CopiedImportFile]
    @Binding var showMultiImportChoice: Bool
    let selectedNetworkBookIds: [String]
    let selectedLocalBookIds: [String]
    let selectedCount: Int
    let totalCount: Int
    let isTxtImport: (URL) -> Bool
    let showNextPendingImport: () -> Void
    let deleteSelectedBooks: () -> Void
    let selectAll: () -> Void

    func body(content: Content) -> some View {
        content
            .copiedFileImporter(
                isPresented: $showingImport,
                allowedContentTypes: [.plainText, .qireaderEPUB, .pdf],
                allowsMultipleSelection: true,
                onSelection: handleImport
            )
            .overlay(alignment: .bottom) {
                if isEditing && !selectedBooks.isEmpty {
                    BookshelfEditToolbar(
                        selectedCount: selectedCount,
                        totalCount: totalCount,
                        deleteSelectedBooks: deleteSelectedBooks,
                        showGroupPicker: { showGroupPicker = true },
                        selectAll: selectAll
                    )
                }
            }
            .overlay {
                if vm.isImporting {
                    BookshelfImportProgressOverlay(vm: vm)
                }
            }
            .alert("导入完成", isPresented: $vm.showImportSummary) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(vm.importSummaryText)
            }
            .alert("更新提示", isPresented: $showRefreshResult) {
                Button("确定", role: .cancel) {}
            } message: {
                if let result = refreshFailed {
                    Text("\(result.total)本书中有\(result.failed)本更新失败，已保留缓存章节")
                }
            }
            .settingsTextInputAlert("新建分组", isPresented: $showAddGroup, text: $newGroupName,
                                    placeholder: "分组名称", confirmTitle: "创建",
                                    onConfirm: createGroup, onCancel: { newGroupName = "" })
            .sheet(isPresented: $showGroupPicker) {
                GroupPickerView(bookIds: selectedNetworkBookIds, localBookIds: selectedLocalBookIds) {
                    showGroupPicker = false
                    selectedBooks.removeAll()
                    isEditing = false
                }
            }
            .sheet(item: $importFile, onDismiss: {
                if continueImportQueue {
                    continueImportQueue = false
                    showNextPendingImport()
                } else {
                    pendingImportFiles = []
                }
            }) { item in
                LocalBookImportView(mode: .importFile(item)) {
                    vm.invalidateCache()
                    continueImportQueue = true
                }
            }
            .alert("导入 \(pendingImportFiles.count) 本书籍", isPresented: $showMultiImportChoice) {
                Button("逐本编辑") {
                    showNextPendingImport()
                }
                Button("直接导入") {
                    let urls = pendingImportFiles
                    pendingImportFiles = []
                    vm.handleImport(.success(urls))
                }
                Button("取消", role: .cancel) {
                    pendingImportFiles = []
                }
            } message: {
                Text("是否逐本调整书籍信息？选择「直接导入」将使用默认信息批量导入。")
            }
            .lfOnChange(of: localBookService.pendingExternalImportFile?.id) {
                handlePendingExternalImport()
            }
            .task(id: readingItem?.id) {
                guard let item = readingItem else {
                    readerPresentation = nil
                    return
                }
                // Prepare cached text before the cover starts its opening animation.
                if let presentation = await BookshelfReaderPresentation.prepare(for: item, bookService: bookService) {
                    readerPresentation = presentation
                }
            }
            .readerCoverPresentation(item: Binding(
                get: { readerPresentation },
                set: { presentation in
                    readerPresentation = presentation
                    if presentation == nil { readingItem = nil }
                }
            ), sourceFrame: readerSourceFrame) { presentation in
                switch presentation.item {
                case .network(let book):
                    ReaderRouter(book: book, preparedTextReader: presentation.textReader)
                        .id(book.id)
                case .local(let book):
                    localReader(for: book)
                        .id(book.id)
                }
            }
    }

    private func handleImport(_ result: Result<[CopiedImportFile], Error>) {
        switch result {
        case .success(let urls):
            if urls.count == 1, let file = urls.first, isTxtImport(file.url) {
                // 单文件：弹出编辑界面
                importFile = file
            } else if urls.count > 1, urls.allSatisfy({ isTxtImport($0.url) }) {
                // 多文件：询问是否逐本编辑
                pendingImportFiles = urls
                showMultiImportChoice = true
            } else {
                vm.handleImport(.success(urls))
            }
        case .failure:
            vm.handleImport(result)
        }
    }

    private func createGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        _ = bookService.addGroup(name: name)
        newGroupName = ""
    }

    private func handlePendingExternalImport() {
        guard let file = localBookService.pendingExternalImportFile else { return }
        localBookService.pendingExternalImportFile = nil
        tabSelection.selectedTab = .bookshelf
        if isTxtImport(file.url) {
            importFile = file
        } else {
            vm.handleImport(.success([file]))
        }
    }

    @ViewBuilder
    private func localReader(for book: LocalBook) -> some View {
        if book.fileType == .pdf {
            LocalPDFReaderView(book: book)
        } else {
            LocalReaderView(book: book)
        }
    }
}

private struct BookshelfImportProgressOverlay: View {
    @ObservedObject var vm: BookshelfViewModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.2)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                ProgressView(value: Double(vm.importFinished), total: Double(max(vm.importTotal, 1)))
                    .progressViewStyle(.linear)

                Text("正在导入本地书籍")
                    .font(.themed(.headline))

                Text("\(vm.importFinished) / \(vm.importTotal)")
                    .font(.themed(.subheadline))
                    .appThemeText(.secondary)

                if vm.importFailedCount > 0 {
                    Text("失败 \(vm.importFailedCount) 本")
                        .font(.themed(.caption))
                        .foregroundColor(.red)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: 280)
            .background(AppThemeSurface.fill())
            .cornerRadius(14)
        }
    }
}

private struct BookshelfEditToolbar: View {
    let selectedCount: Int
    let totalCount: Int
    let deleteSelectedBooks: () -> Void
    let showGroupPicker: () -> Void
    let selectAll: () -> Void

    var body: some View {
        HStack {
            Button(action: deleteSelectedBooks) {
                VStack {
                    Image(systemName: "trash")
                    Text("删除")
                        .font(.themed(.caption))
                }
            }
            .foregroundColor(.red)
            .accessibilityIdentifier("bookshelf.edit.delete")

            Spacer()

            Button(action: showGroupPicker) {
                VStack {
                    Image(systemName: "folder")
                    Text("分组")
                        .font(.themed(.caption))
                }
            }
            .accessibilityIdentifier("bookshelf.edit.group")

            Spacer()

            Button(action: selectAll) {
                VStack {
                    Image(systemName: selectedCount == totalCount ? "checkmark.circle.fill" : "checkmark.circle")
                    Text(selectedCount == totalCount ? "取消全选" : "全选")
                        .font(.themed(.caption))
                }
            }
            .accessibilityIdentifier("bookshelf.edit.selectAll")
        }
        .padding()
        .background(AppThemeSurface.fill())
    }
}

extension View {
    func bookshelfPresentations(
        vm: BookshelfViewModel,
        bookService: BookService,
        localBookService: LocalBookService,
        tabSelection: TabSelection,
        showingImport: Binding<Bool>,
        isEditing: Binding<Bool>,
        selectedBooks: Binding<Set<String>>,
        readingItem: Binding<BookshelfItem?>,
        readerSourceFrame: Binding<CGRect?>,
        refreshFailed: Binding<(total: Int, failed: Int)?>,
        showRefreshResult: Binding<Bool>,
        showAddGroup: Binding<Bool>,
        newGroupName: Binding<String>,
        showGroupPicker: Binding<Bool>,
        importFile: Binding<CopiedImportFile?>,
        pendingImportFiles: Binding<[CopiedImportFile]>,
        showMultiImportChoice: Binding<Bool>,
        selectedNetworkBookIds: [String],
        selectedLocalBookIds: [String],
        selectedCount: Int,
        totalCount: Int,
        isTxtImport: @escaping (URL) -> Bool,
        showNextPendingImport: @escaping () -> Void,
        deleteSelectedBooks: @escaping () -> Void,
        selectAll: @escaping () -> Void
    ) -> some View {
        modifier(BookshelfPresentationsModifier(
            vm: vm,
            bookService: bookService,
            localBookService: localBookService,
            tabSelection: tabSelection,
            showingImport: showingImport,
            isEditing: isEditing,
            selectedBooks: selectedBooks,
            readingItem: readingItem,
            readerSourceFrame: readerSourceFrame,
            refreshFailed: refreshFailed,
            showRefreshResult: showRefreshResult,
            showAddGroup: showAddGroup,
            newGroupName: newGroupName,
            showGroupPicker: showGroupPicker,
            importFile: importFile,
            pendingImportFiles: pendingImportFiles,
            showMultiImportChoice: showMultiImportChoice,
            selectedNetworkBookIds: selectedNetworkBookIds,
            selectedLocalBookIds: selectedLocalBookIds,
            selectedCount: selectedCount,
            totalCount: totalCount,
            isTxtImport: isTxtImport,
            showNextPendingImport: showNextPendingImport,
            deleteSelectedBooks: deleteSelectedBooks,
            selectAll: selectAll
        ))
    }
}
