import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - 子组件

struct ThemeButton: View {
    let name: String
    let textColor: Color
    let bgColor: Color
    let isSelected: Bool
    var canDelete: Bool = false
    let action: () -> Void
    var onDelete: (() -> Void)? = nil
    
    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(bgColor)
                    .frame(width: 50, height: 50)
                
                Text("文")
                    .foregroundColor(textColor)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .overlay(alignment: .topTrailing) {
                if canDelete && isSelected {
                    Button {
                        onDelete?()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.white, .red)
                    }
                    .offset(x: 4, y: -4)
                }
            }
            
            Text(name)
                .font(.caption)
                .appThemeText(.primary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            action()
        }
        .onLongPressGesture {
            if canDelete {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onDelete?()
            }
        }
    }
}

struct FontPickerView: View {
    @Binding var selectedFont: String
    @Environment(\.dismiss) private var dismiss
    
    @ObservedObject private var fontService = CustomFontService.shared
    @State private var showFileImporter = false
    @State private var importError: String?
    @State private var showImportError = false
    
    var body: some View {
        List {
            // MARK: - 系统字体
            Section("内置字体") {
                fontRow(name: "System", displayName: "系统默认", previewFont: .body)
            }
            .glassListMultiRowSection()
            
            // MARK: - 自定义字体
            Section {
                ForEach(fontService.importedFonts) { font in
                    fontRow(
                        name: font.postScriptName,
                        displayName: font.managementDisplayName,
                        previewFont: .custom(font.postScriptName, size: 17)
                    )
                }
                .onDelete { indexSet in
                    for index in indexSet {
                        let font = fontService.importedFonts[index]
                        // 如果删除的是当前选中的字体，回退到系统字体
                        if selectedFont == font.postScriptName {
                            selectedFont = "System"
                        }
                        fontService.deleteFont(font)
                    }
                }
                
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入字体文件", systemImage: "plus.circle")
                }
            } header: {
                Text("自定义字体")
            } footer: {
                Text("支持 .ttf、.otf、.ttc 格式的字体文件")
                    .font(.caption)
            }
        }
        .glassSettingsListStyle()
        .navigationTitle("选择字体")
        .copiedFileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.font],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let importResult = fontService.importFont(from: url)
                switch importResult {
                case .success(let info):
                    selectedFont = info.postScriptName
                case .failure(let error):
                    importError = error.localizedDescription
                    showImportError = true
                }
            case .failure(let error):
                importError = error.localizedDescription
                showImportError = true
            }
        }
        .alert("导入失败", isPresented: $showImportError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(importError ?? "未知错误")
        }
    }
    
    @ViewBuilder
    private func fontRow(name: String, displayName: String, previewFont: Font) -> some View {
        Button {
            selectedFont = name
            dismiss()
        } label: {
            HStack {
                Text("预览文字")
                    .font(previewFont)
                
                Spacer()
                
                Text(displayName)
                    .appThemeText(.secondary)
                
                if selectedFont == name {
                    Image(systemName: "checkmark")
                        .foregroundColor(.accentColor)
                }
            }
        }
        .appThemeText(.primary)
    }
}

// MARK: - 保存主题 Sheet

struct SaveThemeSheet: View {
    @Binding var themeName: String
    @Binding var isDark: Bool
    let onSave: () -> Void
    let onCancel: () -> Void
    
    var body: some View {
        LFNavigationStack {
            Form {
                Section("主题名称") {
                    TextField("输入主题名称", text: $themeName)
                }
                
                Section("主题类型") {
                    Picker("类型", selection: $isDark) {
                        Text("浅色主题").tag(false)
                        Text("深色主题").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("保存主题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: onSave)
                        .disabled(themeName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
