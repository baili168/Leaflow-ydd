import SwiftUI
import PhotosUI

/// 编辑书籍信息（书名、作者、封面）
struct BookEditView: View {
    let book: Book
    let onSave: (Book) -> Void
    
    @Environment(\.dismiss) private var dismiss
    
    @State private var bookname: String = ""
    @State private var author: String = ""
    @State private var coverUrl: String = ""
    @State private var selectedPhoto: LFPhotosPickerItem?
    @State private var localCoverImage: UIImage?
    @State private var showChangeCover = false
    
    var body: some View {
        LFNavigationStack {
            Form {
                // 封面预览
                Section {
                    HStack {
                        Spacer()
                        coverPreview
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                
                // 封面编辑
                Section("封面") {
                    TextField("封面图片 URL", text: $coverUrl)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    
                    LFPhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("从相册选择封面", systemImage: "photo.on.rectangle")
                    }
                    
                    Button {
                        showChangeCover = true
                    } label: {
                        Label("从配置获取封面", systemImage: "magnifyingglass")
                    }
                    
                    if localCoverImage != nil {
                        Button("清除已选图片", role: .destructive) {
                            localCoverImage = nil
                            selectedPhoto = nil
                        }
                    }
                }
                
                // 基本信息
                Section("书籍信息") {
                    HStack {
                        Text("书名")
                            .appThemeText(.secondary)
                            .frame(width: 50, alignment: .leading)
                        TextField("书名", text: $bookname)
                    }
                    
                    HStack {
                        Text("作者")
                            .appThemeText(.secondary)
                            .frame(width: 50, alignment: .leading)
                        TextField("作者", text: $author)
                    }
                }
            }
            .navigationTitle("编辑书籍")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveBook()
                    }
                    .lfFontWeight(.semibold)
                    .disabled(bookname.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .lfOnChange(of: selectedPhoto) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        localCoverImage = image
                    }
                }
            }
            .onAppear {
                bookname = book.bookname
                author = book.author ?? ""
                coverUrl = book.effectiveCoverUrl ?? ""
            }
            .sheet(isPresented: $showChangeCover) {
                ChangeCoverView(book: book) { newCoverUrl in
                    coverUrl = newCoverUrl
                    localCoverImage = nil
                    selectedPhoto = nil
                }
            }
        }
    }
    
    // MARK: - 封面预览
    
    @ViewBuilder
    private var coverPreview: some View {
        Group {
            if let image = localCoverImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(3/4, contentMode: .fill)
            } else if !coverUrl.isEmpty {
                CachedAsyncImage(url: coverUrl)
                    .aspectRatio(3/4, contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(.systemGray5))
                    .aspectRatio(3/4, contentMode: .fill)
                    .overlay {
                        VStack(spacing: 4) {
                            Image(systemName: "book.closed")
                                .font(.title)
                                .appThemeText(.secondary)
                            Text("无封面")
                                .font(.themed(.caption))
                                .appThemeText(.secondary)
                        }
                    }
            }
        }
        .frame(width: 100, height: 133)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.15), radius: 4, x: 0, y: 2)
    }
    
    // MARK: - 保存
    
    private func saveBook() {
        var updatedBook = book
        updatedBook.bookname = bookname.trimmingCharacters(in: .whitespaces)
        updatedBook.author = author.trimmingCharacters(in: .whitespaces).isEmpty ? nil : author.trimmingCharacters(in: .whitespaces)
        
        if let localImage = localCoverImage {
            // 本地图片：保存到缓存并生成本地 URL
            let savedUrl = saveLocalCover(localImage, bookId: book.id)
            updatedBook.customCoverUrl = savedUrl
        } else {
            let trimmedUrl = coverUrl.trimmingCharacters(in: .whitespaces)
            if trimmedUrl.isEmpty || trimmedUrl == (book.coverUrl ?? "") {
                // 为空或与配置封面相同 → 不需要自定义覆盖
                updatedBook.customCoverUrl = nil
            } else {
                updatedBook.customCoverUrl = trimmedUrl
            }
        }
        
        onSave(updatedBook)
        dismiss()
    }
    
    /// 将本地选择的图片保存到 Documents 目录
    private func saveLocalCover(_ image: UIImage, bookId: String) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.8) else { return nil }
        
        let fm = FileManager.default
        guard let documentsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        
        let coversDir = documentsDir.appendingPathComponent("BookCovers", isDirectory: true)
        try? fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        
        // 使用 SHA256 生成稳定文件名（hashValue 每次进程启动都会变化）
        let filename = "\(ImageCacheService.stableCacheKey(for: bookId)).jpg"
        let fileUrl = coversDir.appendingPathComponent(filename)
        
        do {
            try data.write(to: fileUrl)
            return fileUrl.absoluteString
        } catch {
            Logger.warning("[BookEdit] 保存封面失败: \(error)")
            return nil
        }
    }
}
