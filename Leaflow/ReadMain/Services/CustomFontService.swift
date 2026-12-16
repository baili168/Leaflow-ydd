import Foundation
import Combine
import CoreText
import UIKit

/// 管理用户导入的自定义字体（导入、注册、删除、列表）
@MainActor
final class CustomFontService: ObservableObject {
    static let shared = CustomFontService()
    
    /// 已导入的字体信息列表
    struct FontInfo: Codable, Identifiable, Equatable {
        let id: String           // UUID
        let fileName: String     // 沙盒内存储文件名
        let originalFileName: String? // 用户导入时的原始文件名
        let postScriptName: String // PostScript 名称，用于 UIFont(name:)
        let displayName: String  // 用户可见的显示名称

        static func readableName(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            switch trimmed.lowercased() {
            case "undefined", "null", "nil", "(null)":
                return nil
            default:
                return trimmed
            }
        }

        var importDisplayFileName: String {
            if let originalFileName,
               !originalFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return originalFileName
            }
            return fileName
        }

        var hasOriginalFileName: Bool {
            guard let originalFileName else { return false }
            return !originalFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var internalDisplayName: String {
            Self.readableName(displayName) ?? Self.readableName(postScriptName) ?? fileName
        }

        var managementDisplayName: String {
            hasOriginalFileName ? importDisplayFileName : internalDisplayName
        }
    }
    
    /// 已导入字体列表（持久化）
    @Published private(set) var importedFonts: [FontInfo] = []
    
    private let fontsDirectoryName = "CustomFonts"
    private let database = AppDatabase.shared
    
    private init() {
        loadFontList()
    }
    
    // MARK: - 字体目录
    
    /// 字体存储目录
    var fontsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(fontsDirectoryName)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
    
    // MARK: - App 启动时注册所有已导入字体
    
    func registerAllFonts() {
        for font in importedFonts {
            let url = fontsDirectory.appendingPathComponent(font.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                Logger.warning("字体文件不存在，跳过注册: \(font.fileName)", module: .general)
                continue
            }
            var errorRef: Unmanaged<CFError>?
            let success = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &errorRef)
            if success {
                Logger.info("注册自定义字体成功: \(font.displayName)", module: .general)
            } else {
                // 已注册过不算错误
                let err = errorRef?.takeRetainedValue()
                let errCode = err.map { CFErrorGetCode($0) } ?? 0
                if errCode == CTFontManagerError.alreadyRegistered.rawValue {
                    Logger.debug("字体已注册: \(font.displayName)", module: .general)
                } else {
                    Logger.error("注册字体失败: \(font.displayName), error: \(String(describing: err))", module: .general)
                }
            }
        }
    }

    // MARK: - 备份/恢复整理

    @discardableResult
    func reloadPersistedFonts(pruneMissingFiles: Bool = false) -> [FontInfo] {
        loadFontList()
        if pruneMissingFiles {
            compactStoredFontList()
        }
        return importedFonts
    }

    func exportFontMetadataForBackup() -> Data? {
        compactStoredFontList()
        guard !importedFonts.isEmpty else { return nil }
        return try? JSONEncoder().encode(importedFonts)
    }

    func copyFontsForBackup(to destinationDirectory: URL) throws -> Int {
        compactStoredFontList()
        guard !importedFonts.isEmpty else { return 0 }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        var copiedFileNames = Set<String>()
        var copiedCount = 0
        for font in importedFonts where copiedFileNames.insert(font.fileName).inserted {
            let sourceURL = fontsDirectory.appendingPathComponent(font.fileName)
            guard fileManager.fileExists(atPath: sourceURL.path) else { continue }

            let destinationURL = destinationDirectory.appendingPathComponent(font.fileName)
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
            copiedCount += 1
        }

        if copiedCount == 0 {
            try? fileManager.removeItem(at: destinationDirectory)
        }
        return copiedCount
    }
    
    // MARK: - 导入字体
    
    /// 从文件 URL 导入字体，返回导入结果
    @discardableResult
    func importFont(from sourceURL: URL) -> Result<FontInfo, FontImportError> {
        // 确保安全访问
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        
        // 1. 提取字体信息
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(sourceURL as CFURL) as? [CTFontDescriptor],
              let firstDescriptor = descriptors.first else {
            return .failure(.invalidFont)
        }
        
        let originalFileName = importedFileName(from: sourceURL)
        let postScriptName = CTFontDescriptorCopyAttribute(firstDescriptor, kCTFontNameAttribute) as? String ?? sourceURL.deletingPathExtension().lastPathComponent
        let displayName = CTFontDescriptorCopyAttribute(firstDescriptor, kCTFontDisplayNameAttribute) as? String ?? postScriptName
        
        // 2. 检查是否已导入
        if let existingIndex = importedFonts.firstIndex(where: { $0.postScriptName == postScriptName }) {
            backfillOriginalFileName(originalFileName, at: existingIndex)
            return .failure(.alreadyImported)
        }
        
        // 3. 复制文件到字体目录
        let id = UUID().uuidString
        let ext = sourceURL.pathExtension.lowercased()
        let destFileName = "\(id).\(ext)"
        let destURL = fontsDirectory.appendingPathComponent(destFileName)
        
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
        } catch {
            Logger.error("复制字体文件失败: \(error)", module: .general)
            return .failure(.copyFailed)
        }
        
        // 4. 注册字体
        var errorRef: Unmanaged<CFError>?
        let success = CTFontManagerRegisterFontsForURL(destURL as CFURL, .process, &errorRef)
        if !success {
            let err = errorRef?.takeRetainedValue()
            let errCode = err.map { CFErrorGetCode($0) } ?? 0
            if errCode != CTFontManagerError.alreadyRegistered.rawValue {
                // 注册失败，清理文件
                try? FileManager.default.removeItem(at: destURL)
                Logger.error("注册字体失败: \(String(describing: err))", module: .general)
                return .failure(.registerFailed)
            }
        }
        
        // 5. 保存记录
        let info = FontInfo(
            id: id,
            fileName: destFileName,
            originalFileName: originalFileName,
            postScriptName: postScriptName,
            displayName: displayName
        )
        importedFonts.append(info)
        saveFontList()
        
        Logger.info("导入字体成功: \(displayName) (PostScript: \(postScriptName))", module: .general)
        return .success(info)
    }
    
    // MARK: - 从本地路径导入字体（供主题导入使用）
    
    /// 从本地文件路径导入字体到统一目录，如果已存在相同 postScriptName 则跳过复制并返回已有记录
    @discardableResult
    func importFontFromLocalFile(_ fileURL: URL) -> Result<FontInfo, FontImportError> {
        // 1. 提取字体信息
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fileURL as CFURL) as? [CTFontDescriptor],
              let firstDescriptor = descriptors.first else {
            return .failure(.invalidFont)
        }
        
        let originalFileName = importedFileName(from: fileURL)
        let postScriptName = CTFontDescriptorCopyAttribute(firstDescriptor, kCTFontNameAttribute) as? String ?? fileURL.deletingPathExtension().lastPathComponent
        let displayName = CTFontDescriptorCopyAttribute(firstDescriptor, kCTFontDisplayNameAttribute) as? String ?? postScriptName
        
        // 2. 如果已存在，直接返回已有记录
        if let existingIndex = importedFonts.firstIndex(where: { $0.postScriptName == postScriptName }) {
            backfillOriginalFileName(originalFileName, at: existingIndex)
            return .success(importedFonts[existingIndex])
        }
        
        // 3. 复制文件到统一字体目录
        let id = UUID().uuidString
        let ext = fileURL.pathExtension.lowercased()
        let destFileName = "\(id).\(ext)"
        let destURL = fontsDirectory.appendingPathComponent(destFileName)
        
        do {
            try FileManager.default.copyItem(at: fileURL, to: destURL)
        } catch {
            Logger.error("复制字体文件失败: \(error)", module: .general)
            return .failure(.copyFailed)
        }
        
        // 4. 注册字体
        var errorRef: Unmanaged<CFError>?
        let success = CTFontManagerRegisterFontsForURL(destURL as CFURL, .process, &errorRef)
        if !success {
            let err = errorRef?.takeRetainedValue()
            let errCode = err.map { CFErrorGetCode($0) } ?? 0
            if errCode != CTFontManagerError.alreadyRegistered.rawValue {
                try? FileManager.default.removeItem(at: destURL)
                Logger.error("注册字体失败: \(String(describing: err))", module: .general)
                return .failure(.registerFailed)
            }
        }
        
        // 5. 保存记录
        let info = FontInfo(
            id: id,
            fileName: destFileName,
            originalFileName: originalFileName,
            postScriptName: postScriptName,
            displayName: displayName
        )
        importedFonts.append(info)
        saveFontList()
        
        Logger.info("从本地文件导入字体成功: \(displayName) (PostScript: \(postScriptName))", module: .general)
        return .success(info)
    }
    
    // MARK: - 删除字体
    
    func deleteFont(_ font: FontInfo) {
        // 1. 注销字体
        let url = fontsDirectory.appendingPathComponent(font.fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            var errorRef: Unmanaged<CFError>?
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, &errorRef)
            try? FileManager.default.removeItem(at: url)
        }
        
        // 2. 从列表移除
        importedFonts.removeAll { $0.id == font.id }
        saveFontList()
        
        // 3. 回退引用该字体的设置
        resetFontReferences(font.postScriptName)
        
        Logger.info("删除字体: \(font.displayName)", module: .general)
    }
    
    /// 检查某个 fontFamily 是否是已导入的自定义字体
    func isCustomFont(_ fontFamily: String) -> Bool {
        importedFonts.contains { $0.postScriptName == fontFamily }
    }

    func displayName(forFontFamily fontFamily: String, systemName: String = "系统字体") -> String {
        if fontFamily == "System" { return systemName }
        if let font = importedFonts.first(where: { $0.postScriptName == fontFamily }) {
            return font.managementDisplayName
        }
        return FontInfo.readableName(fontFamily) ?? "自定义字体"
    }

    /// 为 HTML/WKWebView 生成 @font-face CSS（相对路径引用，适用于 HTML 在 Documents 目录下通过 loadFileURL 加载）。
    func fontFaceCSSWithFileURL(for postScriptName: String, cssFamilyName: String) -> String? {
        guard let font = importedFonts.first(where: { $0.postScriptName == postScriptName }) else {
            return nil
        }

        let fontURL = fontsDirectory.appendingPathComponent(font.fileName)
        guard FileManager.default.fileExists(atPath: fontURL.path) else { return nil }

        // HTML 文件在 Documents/ 下，字体在 Documents/CustomFonts/ 下，用相对路径
        // 文件名需要百分比编码（可能含中文/空格）
        let encodedName = font.fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? font.fileName
        let relativePath = "\(fontsDirectoryName)/\(encodedName)"
        let (_, formatName) = fontWebMetadata(forExtension: fontURL.pathExtension.lowercased())
        let source = "url('\(relativePath)')" + (formatName.map { " format('\($0)')" } ?? "")
        return "@font-face{font-family:'\(escapeCSSString(cssFamilyName))';src:\(source);font-style:normal;font-weight:400;font-display:swap;}"
    }

    // MARK: - 使用检查
    
    /// 返回字体的使用描述（nil = 未被使用）
    func fontUsageDescriptions(_ postScriptName: String) -> [String] {
        var usages: [String] = []
        
        // 检查阅读字体
        if ReadingSettings.shared.fontFamily == postScriptName {
            usages.append("阅读字体")
        }
        
        // 检查外观主题
        let appThemeManager = AppThemeManager.shared
        for theme in appThemeManager.themes where theme.fontFamily == postScriptName {
            usages.append("主题「\(theme.name)」")
        }
        
        // 检查阅读主题预设
        let readerThemeManager = ThemeManager.shared
        for theme in readerThemeManager.themes where theme.fontFamily == postScriptName {
            usages.append("阅读主题「\(theme.name)」")
        }
        
        return usages
    }
    
    /// 删除字体后，将引用该字体的阅读设置和主题回退到系统字体
    private func resetFontReferences(_ postScriptName: String) {
        // 回退阅读字体
        if ReadingSettings.shared.fontFamily == postScriptName {
            ReadingSettings.shared.fontFamily = "System"
        }
        
        // 回退外观主题字体
        let appThemeManager = AppThemeManager.shared
        for theme in appThemeManager.themes where theme.fontFamily == postScriptName {
            var updated = theme
            updated.fontFamily = nil
            appThemeManager.updateTheme(updated)
        }
        
        // 回退阅读主题预设字体
        let readerThemeManager = ThemeManager.shared
        for (index, theme) in readerThemeManager.themes.enumerated() where theme.fontFamily == postScriptName {
            readerThemeManager.themes[index].fontFamily = "System"
        }
    }
    
    // MARK: - 持久化
    
    private func saveFontList() {
        if let data = try? JSONEncoder().encode(importedFonts) {
            try? database.setBlob(key: AppDatabase.BlobKey.importedCustomFonts, data: data)
        }
    }
    
    private func loadFontList() {
        guard let data = database.getBlob(key: AppDatabase.BlobKey.importedCustomFonts),
              let list = try? JSONDecoder().decode([FontInfo].self, from: data) else {
            importedFonts = []
            return
        }
        importedFonts = list
    }

    private func compactStoredFontList() {
        var seenPostScriptNames = Set<String>()
        var seenFileNames = Set<String>()
        let compacted = importedFonts.filter { font in
            let fileName = font.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            let postScriptName = font.postScriptName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fileName.isEmpty, !postScriptName.isEmpty else { return false }
            guard FileManager.default.fileExists(atPath: fontsDirectory.appendingPathComponent(fileName).path) else { return false }
            guard seenFileNames.insert(fileName).inserted else { return false }
            guard seenPostScriptNames.insert(postScriptName).inserted else { return false }
            return true
        }

        if compacted != importedFonts {
            importedFonts = compacted
            saveFontList()
        }
    }

    private func importedFileName(from url: URL) -> String {
        let lastPathComponent = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lastPathComponent.isEmpty {
            return lastPathComponent
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private func backfillOriginalFileName(_ originalFileName: String, at index: Int) {
        let existing = importedFonts[index]
        guard existing.originalFileName?.isEmpty ?? true else { return }
        importedFonts[index] = FontInfo(
            id: existing.id,
            fileName: existing.fileName,
            originalFileName: originalFileName,
            postScriptName: existing.postScriptName,
            displayName: existing.displayName
        )
        saveFontList()
    }

    private func fontWebMetadata(forExtension fileExtension: String) -> (mimeType: String, formatName: String?) {
        switch fileExtension {
        case "ttf": return ("font/ttf", "truetype")
        case "otf": return ("font/otf", "opentype")
        case "ttc", "otc": return ("font/collection", "collection")
        case "woff": return ("font/woff", "woff")
        case "woff2": return ("font/woff2", "woff2")
        default: return ("application/octet-stream", nil)
        }
    }

    private func escapeCSSString(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }
    
    // MARK: - 错误类型
    
    enum FontImportError: LocalizedError {
        case invalidFont
        case alreadyImported
        case copyFailed
        case registerFailed
        
        var errorDescription: String? {
            switch self {
            case .invalidFont: return "无法识别的字体文件"
            case .alreadyImported: return "该字体已导入"
            case .copyFailed: return "字体文件复制失败"
            case .registerFailed: return "字体注册失败"
            }
        }
    }
}
