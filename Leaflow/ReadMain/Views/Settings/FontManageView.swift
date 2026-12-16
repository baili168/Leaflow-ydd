import SwiftUI
import UniformTypeIdentifiers

struct FontManageView: View {
    @ObservedObject private var fontService = CustomFontService.shared
    
    @State private var showFileImporter = false
    @State private var importError: String?
    @State private var showImportError = false
    @State private var fontToDelete: CustomFontService.FontInfo?
    @State private var deleteUsages: [String] = []
    @State private var showDeleteConfirm = false
    @State private var refreshToken = 0
    
    var body: some View {
        List {
            if fontService.importedFonts.isEmpty {
                Section {
                    LFContentUnavailableView {
                        AppThemeSettingsLabel("暂无自定义字体", systemImage: "textformat", titleLevel: .secondary)
                    } description: {
                        Text("点击右上角导入 .ttf、.otf、.ttc 格式的字体文件")
                    }
                }
                .glassListSection()
            } else {
                Section {
                    ForEach(fontService.importedFonts) { font in
                        fontRow(font)
                    }
                    .onDelete { indexSet in
                        guard let index = indexSet.first else { return }
                        confirmDelete(fontService.importedFonts[index])
                    }
                } header: {
                    Text("\(fontService.importedFonts.count) 个自定义字体")
                }
                .glassListMultiRowSection()
            }
        }
        .glassSettingsListStyle()
        .id(refreshToken)
        .navigationTitle("字体管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .copiedFileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.font],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .alert("导入失败", isPresented: $showImportError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .alert("确认删除字体", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {
                fontToDelete = nil
            }
            Button("删除", role: .destructive) {
                if let font = fontToDelete {
                    fontService.deleteFont(font)
                    fontToDelete = nil
                    refreshToken += 1
                }
            }
        } message: {
            if let font = fontToDelete {
                if deleteUsages.isEmpty {
                    Text("确定要删除字体「\(font.managementDisplayName)」吗？")
                } else {
                    Text("字体「\(font.managementDisplayName)」正在被以下位置使用：\(deleteUsages.joined(separator: "、"))。\n删除后将自动回退为系统字体。")
                }
            }
        }
    }
    
    @ViewBuilder
    private func fontRow(_ font: CustomFontService.FontInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(font.managementDisplayName)
                        .font(.themed(.body).weight(.semibold))
                        .lineLimit(1)

                    Text(fontDetailText(font))
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                let usages = fontService.fontUsageDescriptions(font.postScriptName)
                if !usages.isEmpty {
                    Text(usages.joined(separator: " · "))
                        .font(.themed(.caption))
                        .appThemeText(.secondary)
                        .lineLimit(1)
                }
            }
            
            Text("落霞与孤鹜齐飞 秋水共长天一色 ABCDabcd1234")
                .font(.custom(font.postScriptName, size: 15))
                .appThemeText(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                confirmDelete(font)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func fontDetailText(_ font: CustomFontService.FontInfo) -> String {
        if font.hasOriginalFileName {
            return "\(font.internalDisplayName) · \(font.postScriptName)"
        }
        return "旧版未记录原文件名 · 存储文件 \(font.fileName)"
    }
    
    private func confirmDelete(_ font: CustomFontService.FontInfo) {
        fontToDelete = font
        deleteUsages = fontService.fontUsageDescriptions(font.postScriptName)
        showDeleteConfirm = true
    }
    
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var errors: [String] = []
            for url in urls {
                let importResult = fontService.importFont(from: url)
                if case .failure(let error) = importResult {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if !errors.isEmpty {
                importError = errors.joined(separator: "\n")
                showImportError = true
            }
            refreshToken += 1
            
        case .failure(let error):
            importError = error.localizedDescription
            showImportError = true
        }
    }
}
