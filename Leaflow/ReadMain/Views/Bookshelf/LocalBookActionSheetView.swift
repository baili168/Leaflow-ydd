import SwiftUI

/// 本地书籍长按弹出的半屏操作面板
struct LocalBookActionSheetView: View {
    let book: LocalBook
    let onOpenReader: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var localBookService: LocalBookService
    @EnvironmentObject private var bookService: BookService

    @State private var showEditBook = false
    @State private var showDeleteConfirm = false
    @State private var showGroupPicker = false
    @State private var isReparsing = false

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color(.systemGray4))
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .padding(.bottom, 12)

            VStack(spacing: 10) {
                bookInfoCard
                actionButtons
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)

            Spacer(minLength: 0)
        }
        .modifier(ActionSheetGlassBackground())
        .sheet(isPresented: $showEditBook) {
            LocalBookImportView(mode: .edit(book)) {}
        }
        .sheet(isPresented: $showGroupPicker) {
            GroupPickerView(bookIds: [], localBookIds: [book.id]) {
                showGroupPicker = false
            }
        }
        .alert("删除本地书籍", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                localBookService.deleteBook(book)
                dismiss()
            }
        } message: {
            Text("确定要删除《\(book.title)》吗？")
        }
    }

    // MARK: - 书籍信息卡片

    private var bookInfoCard: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Color(.systemGray6))
                .frame(width: 56, height: 78)
                .overlay {
                    LocalBookCoverImage(bookId: book.id, title: book.title, author: book.author, fileType: book.fileType)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(0.1), radius: 3, x: 0, y: 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.themed(size: 16, weight: .bold))
                    .lineLimit(2)
                    .appThemeText(.primary)

                Text(book.author ?? "")
                    .font(.themed(size: 13))
                    .appThemeText(.secondary)
                    .lineLimit(1)

                if let chapterTitle = book.lastReadChapterTitle {
                    HStack(spacing: 4) {
                        Text(book.readingProgressText)
                            .font(.themed(size: 12, weight: .semibold))
                            .foregroundColor(.accentColor)
                        Text("·")
                            .appThemeText(.secondary)
                        Text(chapterTitle)
                            .lineLimit(1)
                            .appThemeText(.secondary)
                    }
                    .font(.themed(size: 12))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .glassListCardStyle()
    }

    private var isPinned: Bool {
        localBookService.isPinned(book.id)
    }

    // MARK: - 操作按钮

    private var actionButtons: some View {
        HStack(spacing: 0) {
            actionButton(
                icon: isPinned ? "pin.slash" : "pin",
                title: isPinned ? "取消置顶" : "置顶",
                color: .orange
            ) {
                localBookService.togglePinned(book.id)
            }
            actionButton(icon: "pencil", title: "编辑", color: .cyan) {
                showEditBook = true
            }
            actionButton(icon: "folder", title: "分组", color: .blue) {
                showGroupPicker = true
            }
            actionButton(icon: "arrow.clockwise", title: "重新分章", color: .green, isLoading: isReparsing) {
                reparseChapters()
            }
            actionButton(icon: "trash", title: "删除", color: .red) {
                showDeleteConfirm = true
            }
        }
        .padding(10)
        .glassListCardStyle()
    }

    private func actionButton(icon: String, title: String, color: Color, isLoading: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.12))
                        .frame(width: 40, height: 40)

                    if isLoading {
                        ProgressView()
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 16))
                            .foregroundColor(color)
                    }
                }

                Text(title)
                    .font(.themed(size: 11))
                    .appThemeText(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
    }

    // MARK: - 重新分章

    private func reparseChapters() {
        guard !isReparsing else { return }
        isReparsing = true
        Task {
            _ = await localBookService.reparseChapters(book)
            isReparsing = false
        }
    }
}
