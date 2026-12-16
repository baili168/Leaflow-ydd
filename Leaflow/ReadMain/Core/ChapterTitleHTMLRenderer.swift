import UIKit
import WebKit

extension Notification.Name {
    static let chapterTitleHeightChanged = Notification.Name("chapterTitleHeightChanged")
}

/// 章节标题 HTML 构建与模板解析。
/// 截图渲染由 ChapterTitleSnapshotService 负责。
final class ChapterTitleHTMLRenderer: NSObject {

    static let shared = ChapterTitleHTMLRenderer()

    private override init() { super.init() }

    // MARK: - 模板解析

    /// 从 legado 格式（cmt: 前缀）或纯 HTML 中提取模板内容
    static func parseTemplate(from raw: String) -> String {
        var content = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // legado 格式：以 "cmt:" 或 "cmt: " 开头
        if content.hasPrefix("cmt:") {
            content = String(content.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return content
    }

    /// 默认模板示例
    static let defaultTemplate: String = """
    <div style="
        background-color: rgba(58,70,84,0.1);
        border-radius: 12px;
        padding: 16px;
        text-align: center;
    ">
        <h3 style="color:#3a4654; margin:0 0 8px 0; font-size:0.9em; font-weight:200; font-family:章节数字体;">章节数</h3>
        <h4 style="color:#3a4654; margin:0; font-size:1.2em; font-weight:600; font-family:章节名字体;">章节名</h4>
    </div>
    """

    /// 预设模板集合（浅色 + 深色）
    static let presetTemplates: [(name: String, icon: String, template: String, darkTemplate: String)] = [
        (
            name: "简约居中",
            icon: "text.aligncenter",
            template: """
            <div style="text-align:center; padding:20px 0;">
                <p style="color:#888; font-size:0.85em; margin:0 0 6px 0; font-family:章节数字体;">章节数</p>
                <h2 style="color:#333; font-size:1.4em; font-weight:600; margin:0; font-family:章节名字体;">章节名</h2>
            </div>
            """,
            darkTemplate: """
            <div style="text-align:center; padding:20px 0;">
                <p style="color:#888; font-size:0.85em; margin:0 0 6px 0; font-family:章节数字体;">章节数</p>
                <h2 style="color:#E8E8E8; font-size:1.4em; font-weight:600; margin:0; font-family:章节名字体;">章节名</h2>
            </div>
            """
        ),
        (
            name: "水墨留白",
            icon: "paintbrush.pointed",
            template: """
            <div style="padding:24px 0 20px 0; text-align:center;">
                <p style="color:#999; font-size:0.75em; margin:0 0 10px 0; letter-spacing:4px; font-family:章节数字体;">章节数</p>
                <h2 style="color:#333; font-size:1.5em; font-weight:300; margin:0; letter-spacing:3px; font-family:章节名字体;">章节名</h2>
                <div style="width:40px; height:2px; background:#ccc; margin:14px auto 0; border-radius:1px;"></div>
            </div>
            """,
            darkTemplate: """
            <div style="padding:24px 0 20px 0; text-align:center;">
                <p style="color:#777; font-size:0.75em; margin:0 0 10px 0; letter-spacing:4px; font-family:章节数字体;">章节数</p>
                <h2 style="color:#E8E8E8; font-size:1.5em; font-weight:300; margin:0; letter-spacing:3px; font-family:章节名字体;">章节名</h2>
                <div style="width:40px; height:2px; background:#444; margin:14px auto 0; border-radius:1px;"></div>
            </div>
            """
        ),
        (
            name: "竖线引用",
            icon: "text.quote",
            template: """
            <div style="padding:18px 0 18px 18px; border-left:3px solid #b0b0b0;">
                <p style="color:#aaa; font-size:0.72em; margin:0 0 6px 0; letter-spacing:2px; font-family:章节数字体;">章节数</p>
                <h2 style="color:#444; font-size:1.25em; font-weight:500; margin:0; line-height:1.5; font-family:章节名字体;">章节名</h2>
            </div>
            """,
            darkTemplate: """
            <div style="padding:18px 0 18px 18px; border-left:3px solid #555;">
                <p style="color:#777; font-size:0.72em; margin:0 0 6px 0; letter-spacing:2px; font-family:章节数字体;">章节数</p>
                <h2 style="color:#D8D8D8; font-size:1.25em; font-weight:500; margin:0; line-height:1.5; font-family:章节名字体;">章节名</h2>
            </div>
            """
        ),
        (
            name: "上下分隔",
            icon: "rectangle.split.1x2",
            template: """
            <div style="padding:12px 0; text-align:center;">
                <div style="height:1px; background:linear-gradient(to right, transparent, #ccc, transparent); margin-bottom:14px;"></div>
                <p style="color:#aaa; font-size:0.72em; margin:0 0 6px 0; letter-spacing:3px; text-transform:uppercase; font-family:章节数字体;">章节数</p>
                <h2 style="color:#333; font-size:1.3em; font-weight:600; margin:0; font-family:章节名字体;">章节名</h2>
                <div style="height:1px; background:linear-gradient(to right, transparent, #ccc, transparent); margin-top:14px;"></div>
            </div>
            """,
            darkTemplate: """
            <div style="padding:12px 0; text-align:center;">
                <div style="height:1px; background:linear-gradient(to right, transparent, #444, transparent); margin-bottom:14px;"></div>
                <p style="color:#777; font-size:0.72em; margin:0 0 6px 0; letter-spacing:3px; text-transform:uppercase; font-family:章节数字体;">章节数</p>
                <h2 style="color:#E8E8E8; font-size:1.3em; font-weight:600; margin:0; font-family:章节名字体;">章节名</h2>
                <div style="height:1px; background:linear-gradient(to right, transparent, #444, transparent); margin-top:14px;"></div>
            </div>
            """
        ),
        (
            name: "右对齐",
            icon: "text.alignright",
            template: """
            <div style="padding:20px 0; text-align:right;">
                <h2 style="color:#333; font-size:1.3em; font-weight:600; margin:0 0 6px 0; font-family:章节名字体;">章节名</h2>
                <p style="color:#aaa; font-size:0.72em; margin:0; letter-spacing:2px; font-family:章节数字体;">章节数</p>
            </div>
            """,
            darkTemplate: """
            <div style="padding:20px 0; text-align:right;">
                <h2 style="color:#E8E8E8; font-size:1.3em; font-weight:600; margin:0 0 6px 0; font-family:章节名字体;">章节名</h2>
                <p style="color:#777; font-size:0.72em; margin:0; letter-spacing:2px; font-family:章节数字体;">章节数</p>
            </div>
            """
        ),
        (
            name: "菱形装饰",
            icon: "diamond",
            template: """
            <div style="padding:16px 0; text-align:center;">
                <div style="margin:0 0 10px 0; color:#ccc; font-size:0.7em; letter-spacing:6px;">◇ ◆ ◇</div>
                <h2 style="color:#333; font-size:1.3em; font-weight:500; margin:0 0 4px 0; font-family:章节名字体;">章节名</h2>
                <p style="color:#aaa; font-size:0.72em; margin:0; letter-spacing:1px; font-family:章节数字体;">章节数</p>
            </div>
            """,
            darkTemplate: """
            <div style="padding:16px 0; text-align:center;">
                <div style="margin:0 0 10px 0; color:#555; font-size:0.7em; letter-spacing:6px;">◇ ◆ ◇</div>
                <h2 style="color:#E8E8E8; font-size:1.3em; font-weight:500; margin:0 0 4px 0; font-family:章节名字体;">章节名</h2>
                <p style="color:#777; font-size:0.72em; margin:0; letter-spacing:1px; font-family:章节数字体;">章节数</p>
            </div>
            """
        ),
    ]

    // MARK: - HTML 构建

    nonisolated func buildHTML(template: String, title: String, chapterIndex: Int, width: CGFloat, height: CGFloat = 0, chapterNumberRegex: String, fontFamily: String, useCustomFont: Bool, embeddedFontFaceCSS: String?, showChapterName: Bool = true, chapterNumberFont: String = "", chapterNameFont: String = "", extraFontFaceCSS: String = "") -> String {
        let w = Int(width)

        // ⚠️ 字体占位符必须先于内容占位符替换，因为 "章节数字体" 包含 "章节数" 子串
        // 当 useCustomFont 开启且个别字体已指定时，加 !important 覆盖全局 body * 规则
        let numFontCSS = cssFontPlaceholderValue(chapterNumberFont, alias: "__qr_cnum_font__", readingFont: fontFamily)
        let nameFontCSS = cssFontPlaceholderValue(chapterNameFont, alias: "__qr_cn_font__", readingFont: fontFamily)
        let numImportant = (useCustomFont && !chapterNumberFont.isEmpty) ? " !important" : ""
        let nameImportant = (useCustomFont && !chapterNameFont.isEmpty) ? " !important" : ""
        var body = template
            .replacingOccurrences(of: "章节数字体", with: "\(numFontCSS)\(numImportant)")
            .replacingOccurrences(of: "章节名字体", with: "\(nameFontCSS)\(nameImportant)")

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)

        // 正则提取章节数：从完整标题中匹配章节序号，剩余部分作为章节名
        let chapterNumberStr: String
        let chapterNameStr: String
        if !chapterNumberRegex.isEmpty,
           let regex = try? NSRegularExpression(pattern: chapterNumberRegex),
           let match = regex.firstMatch(in: trimmedTitle,
                                        range: NSRange(trimmedTitle.startIndex..., in: trimmedTitle)),
           let matchRange = Range(match.range, in: trimmedTitle) {
            chapterNumberStr = String(trimmedTitle[matchRange])
            var remaining = trimmedTitle
            remaining.removeSubrange(matchRange)
            chapterNameStr = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            // 没有匹配或没有正则，使用自动生成的章节数
            chapterNumberStr = "第\(Self.toChineseNumeral(chapterIndex + 1))章"
            chapterNameStr = trimmedTitle
        }

        // 原始标题：始终为完整标题（不受正则影响）
        body = body.replacingOccurrences(of: "原始标题", with: escapeHTML(trimmedTitle))

        // 内容占位符：章节名 = 提取后的名称（或完整标题），章节数 = 提取的序号（或自动生成）
        if showChapterName {
            body = body.replacingOccurrences(of: "章节名", with: escapeHTML(chapterNameStr))
        } else {
            body = removeStandaloneChapterNumberElements(in: body, placeholder: "章节名")
            body = body.replacingOccurrences(of: "章节名", with: "")
        }

        body = body.replacingOccurrences(of: "章节数", with: escapeHTML(chapterNumberStr))

        // height > 0：固定高度 + overflow:hidden，保证截图区域精确
        // height == 0：自动高度模式，body 不撑满 viewport，用 #__qr_wrap 包裹测量
        let heightCSS: String
        let bodyContent: String
        if height > 0 {
            heightCSS = "height:\(Int(height))px;overflow:hidden;"
            bodyContent = body
        } else {
            heightCSS = "height:auto;min-height:0;"
            bodyContent = "<div id='__qr_wrap'>\(body)</div>"
        }

        return """
        <!DOCTYPE html><html><head>\
        <meta charset="utf-8">\
        <meta name="viewport" content="width=\(w),initial-scale=1,user-scalable=no">\
        <style>*{margin:0;padding:0;box-sizing:border-box}\
        html,body{width:\(w)px;\(heightCSS)background:transparent}\
        \(fontOverrideCSS(fontFamily: fontFamily, useCustomFont: useCustomFont, embeddedFontFaceCSS: embeddedFontFaceCSS))\
        \(extraFontFaceCSS)</style>\
        </head><body>\(bodyContent)</body></html>
        """
    }

    nonisolated func buildResponsiveHTML(template: String, title: String, chapterIndex: Int, chapterNumberRegex: String, fontFamily: String, useCustomFont: Bool, embeddedFontFaceCSS: String?, showChapterName: Bool = true, chapterNumberFont: String = "", chapterNameFont: String = "", extraFontFaceCSS: String = "") -> String {
        let numFontCSS = cssFontPlaceholderValue(chapterNumberFont, alias: "__qr_cnum_font__", readingFont: fontFamily)
        let nameFontCSS = cssFontPlaceholderValue(chapterNameFont, alias: "__qr_cn_font__", readingFont: fontFamily)
        let numImportant = (useCustomFont && !chapterNumberFont.isEmpty) ? " !important" : ""
        let nameImportant = (useCustomFont && !chapterNameFont.isEmpty) ? " !important" : ""
        var body = template
            .replacingOccurrences(of: "章节数字体", with: "\(numFontCSS)\(numImportant)")
            .replacingOccurrences(of: "章节名字体", with: "\(nameFontCSS)\(nameImportant)")

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapterNumberStr: String
        let chapterNameStr: String
        if !chapterNumberRegex.isEmpty,
           let regex = try? NSRegularExpression(pattern: chapterNumberRegex),
           let match = regex.firstMatch(
            in: trimmedTitle,
            range: NSRange(trimmedTitle.startIndex..., in: trimmedTitle)
           ),
           let matchRange = Range(match.range, in: trimmedTitle) {
            chapterNumberStr = String(trimmedTitle[matchRange])
            var remaining = trimmedTitle
            remaining.removeSubrange(matchRange)
            chapterNameStr = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            chapterNumberStr = "第\(Self.toChineseNumeral(chapterIndex + 1))章"
            chapterNameStr = trimmedTitle
        }

        body = body.replacingOccurrences(of: "原始标题", with: escapeHTML(trimmedTitle))
        if showChapterName {
            body = body.replacingOccurrences(of: "章节名", with: escapeHTML(chapterNameStr))
        } else {
            body = removeStandaloneChapterNumberElements(in: body, placeholder: "章节名")
            body = body.replacingOccurrences(of: "章节名", with: "")
        }
        body = body.replacingOccurrences(of: "章节数", with: escapeHTML(chapterNumberStr))

        return """
        <!DOCTYPE html><html><head>\
        <meta charset="utf-8">\
        <meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no">\
        <style>*{margin:0;padding:0;box-sizing:border-box}\
        html,body{display:block;width:100%;background:transparent}\
        html{font:initial;color:initial;letter-spacing:normal;text-align:start}\
        body{display:flow-root}\
        \(fontOverrideCSS(fontFamily: fontFamily, useCustomFont: useCustomFont, embeddedFontFaceCSS: embeddedFontFaceCSS))\
        \(extraFontFaceCSS)</style>\
        </head><body>\(body)</body></html>
        """
    }

    private nonisolated func removeStandaloneChapterNumberElements(in template: String, placeholder: String = "章节数") -> String {
        let escaped = NSRegularExpression.escapedPattern(for: placeholder)
        let pattern = "(?is)<([a-zA-Z][a-zA-Z0-9:-]*)([^>]*)>\\s*\(escaped)\\s*</\\1>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return template
        }
        let range = NSRange(template.startIndex..<template.endIndex, in: template)
        return regex.stringByReplacingMatches(in: template, range: range, withTemplate: "")
    }

    private nonisolated func fontOverrideCSS(fontFamily: String, useCustomFont: Bool, embeddedFontFaceCSS: String?) -> String {
        var css = ""

        // 始终注入 @font-face —— 让模板 CSS 始终可通过 font-family 引用阅读字体
        // 模板中可用：font-family: '__qireader_chapter_title_font__' 或阅读字体名
        if let embeddedFontFaceCSS, !embeddedFontFaceCSS.isEmpty {
            css += embeddedFontFaceCSS
        }

        // "跟随阅读字体"开启时，强制全局覆盖
        if useCustomFont {
            if !css.isEmpty {
                let fallbacks = cssFontFamily("System")
                css += "body,body *{font-family:'__qireader_chapter_title_font__',\(fallbacks) !important;}"
            } else {
                let family = cssFontFamily(fontFamily)
                css += "body,body *{font-family:\(family) !important;}"
            }
        }

        return css
    }

    private nonisolated func cssFontFamily(_ fontFamily: String) -> String {
        let fallbacks = "-apple-system,BlinkMacSystemFont,'SF Pro Text','PingFang SC','Helvetica Neue',sans-serif"
        guard fontFamily != "System" else { return fallbacks }
        return "'\(escapeCSSString(fontFamily))',\(fallbacks)"
    }

    /// 将字体占位符替换为实际 CSS font-family 值。
    /// 空 = 跟随阅读字体，"System" = 系统字体，其他 = 自定义字体（通过 @font-face alias 引用）。
    private nonisolated func cssFontPlaceholderValue(_ font: String, alias: String, readingFont: String) -> String {
        let fallbacks = "-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif"
        if font.isEmpty {
            // 跟随阅读字体
            if readingFont == "System" { return fallbacks }
            return "'\(escapeCSSString(readingFont))','__qireader_chapter_title_font__',\(fallbacks)"
        }
        if font == "System" { return fallbacks }
        if font == readingFont, readingFont != "System" {
            return "'\(escapeCSSString(readingFont))','__qireader_chapter_title_font__',\(fallbacks)"
        }
        return "'\(escapeCSSString(font))','\(alias)',\(fallbacks)"
    }

    private nonisolated func escapeCSSString(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    private nonisolated func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 将阿拉伯数字转为中文数字（支持到 9999）
    private nonisolated static func toChineseNumeral(_ num: Int) -> String {
        let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        guard num > 0 else { return digits[0] }

        var n = num
        var parts: [String] = []

        // 千位
        if n >= 1000 {
            parts.append(digits[n / 1000] + "千")
            n %= 1000
            if n > 0 && n < 100 { parts.append("零") }
        }
        // 百位
        if n >= 100 {
            parts.append(digits[n / 100] + "百")
            n %= 100
            if n > 0 && n < 10 { parts.append("零") }
        }
        // 十位
        if n >= 10 {
            let tens = n / 10
            // "一十" → "十" (仅在首位时省略)
            if tens == 1 && parts.isEmpty {
                parts.append("十")
            } else {
                parts.append(digits[tens] + "十")
            }
            n %= 10
        }
        // 个位
        if n > 0 {
            parts.append(digits[n])
        }

        return parts.joined()
    }
}

// MARK: - 后台截图服务

/// 离屏 WKWebView 截图服务。
/// 支持两种模式：
/// - 固定高度（h > 0）：直接按指定尺寸截图
/// - 自动高度（h == 0）：等待字体就绪后读取 DOM 内容高度，
///   不把 UIScrollView 尚未同步的 viewport 高度当成标题高度。
final class ChapterTitleSnapshotService: NSObject, WKNavigationDelegate {
    static let shared = ChapterTitleSnapshotService()

    private let cache = NSCache<NSString, UIImage>()
    private var wv: WKWebView?
    private var pending: ((UIImage?) -> Void)?
    private var pendingKey: String?
    private var pendingAutoHeight = false
    /// 当前正在渲染的章节索引，随 notification 传递给 ReaderView 做增量重分页
    private var pendingChapterIndex: Int?
    private var measurementTimeoutTimer: Timer?
    private var jobTimeoutTimer: Timer?
    private var activeJobGeneration: UInt64 = 0
    private var measurementGeneration: UInt64 = 0
    private let diskQueue = AsyncSerialQueue()
    private var jobs: [(id: UUID, html: String, key: String, w: CGFloat, h: CGFloat, chapterIndex: Int, cb: (UIImage?) -> Void)] = []
    private var pendingJobId: UUID?
    private var busy = false

    /// 磁盘缓存目录（Caches/TitleSnapshot），系统低存储可清理
    private let diskCacheDir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("TitleSnapshot", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private override init() {
        super.init()
        cache.countLimit = 50
        cache.totalCostLimit = 30 * 1024 * 1024
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        handleTrustAllServerTrustChallenge(challenge)
    }

    func cachedSnapshot(for key: String, width: CGFloat) -> UIImage? {
        if let mem = cache.object(forKey: key as NSString) {
            restoreMeasuredHeight(from: mem, for: key)
            return mem
        }
        if let disk = loadFromDisk(key: key, width: width) {
            cache.setObject(disk, forKey: key as NSString)
            restoreMeasuredHeight(from: disk, for: key)
            return disk
        }
        return nil
    }

    private func restoreMeasuredHeight(from snapshot: UIImage, for key: String) {
        guard ChapterTitleHeightCache.shared.measuredHeight(for: key) == nil,
              snapshot.size.height.isFinite, snapshot.size.height > 0 else { return }
        ChapterTitleHeightCache.shared.setMeasuredHeight(snapshot.size.height, for: key)
    }

    func clearCache() {
        cache.removeAllObjects()
        clearDiskCache()
    }

    @MainActor
    func renderSnapshot(
        template: String, title: String, chapterIndex: Int,
        width: CGFloat, height: CGFloat,
        chapterNumberRegex: String, fontFamily: String,
        useCustomFont: Bool, showChapterName: Bool,
        bgColor: UIColor,
        chapterNumberFont: String = "", chapterNameFont: String = "",
        priority: Bool = false,
        completion: @escaping (UIImage?) -> Void
    ) {
        // ★ 使用确定性 FNV-1a 算法（与 ChapterTitleConfig.renderHash 保持一致），
        //   确保 premeasureTitleHeightIfNeeded 和 renderSnapshot 使用相同的缓存键
        let combined = "\(ChapterTitleConfig.renderCacheVersion)\0\(template)\0\(chapterNumberFont)\0\(chapterNameFont)\0\(useCustomFont)\0\(showChapterName)\0\(chapterNumberRegex)\0\(fontFamily)"
        var hash: UInt64 = 14695981039346656037 // FNV-1a offset basis
        for byte in combined.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211 // FNV-1a prime
        }
        let renderHash = Int(bitPattern: UInt(hash))

        let key = ChapterTitleHeightCache.cacheKey(
            templateHash: renderHash, title: title, width: width)
        if let img = cachedSnapshot(for: key, width: width) {
            completion(img); return
        }

        let fontCSS: String? = (fontFamily != "System")
            ? CustomFontService.shared.fontFaceCSSWithFileURL(
                for: fontFamily, cssFamilyName: "__qireader_chapter_title_font__")
            : nil

        // 为章节数/章节名各自的自定义字体生成 @font-face
        var extraFontFace = ""
        if !chapterNumberFont.isEmpty && chapterNumberFont != "System" && chapterNumberFont != fontFamily {
            if let css = CustomFontService.shared.fontFaceCSSWithFileURL(for: chapterNumberFont, cssFamilyName: "__qr_cnum_font__") {
                extraFontFace += css
            }
        }
        if !chapterNameFont.isEmpty && chapterNameFont != "System" && chapterNameFont != fontFamily {
            let nameAlias = "__qr_cn_font__"
            if chapterNameFont != chapterNumberFont {
                if let css = CustomFontService.shared.fontFaceCSSWithFileURL(for: chapterNameFont, cssFamilyName: nameAlias) {
                    extraFontFace += css
                }
            } else {
                // 相同字体但 alias 不同，也需要 @font-face
                if let css = CustomFontService.shared.fontFaceCSSWithFileURL(for: chapterNameFont, cssFamilyName: nameAlias) {
                    extraFontFace += css
                }
            }
        }

        let html = ChapterTitleHTMLRenderer.shared.buildHTML(
            template: template, title: title, chapterIndex: chapterIndex,
            width: width, height: height, chapterNumberRegex: chapterNumberRegex,
            fontFamily: fontFamily, useCustomFont: useCustomFont,
            embeddedFontFaceCSS: fontCSS, showChapterName: showChapterName,
            chapterNumberFont: chapterNumberFont, chapterNameFont: chapterNameFont,
            extraFontFaceCSS: extraFontFace)

        let jobId = UUID()
        let job = (jobId, html, key, width, height, chapterIndex, completion)
        if priority {
            jobs.insert(job, at: 0)
        } else {
            jobs.append(job)
        }
        drain()
    }

    @MainActor
    func renderSnapshotAsync(
        template: String, title: String, chapterIndex: Int,
        width: CGFloat, height: CGFloat,
        chapterNumberRegex: String, fontFamily: String,
        useCustomFont: Bool, showChapterName: Bool,
        bgColor: UIColor,
        chapterNumberFont: String = "", chapterNameFont: String = "",
        priority: Bool = false
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let jobId = UUID()
        let resumed = LockedState<Bool>(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let finishOnce: @MainActor (UIImage?) -> Void = { image in
                    let shouldResume = resumed.withValue { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: image)
                    }
                }
                if Task.isCancelled {
                    finishOnce(nil)
                    return
                }
                renderSnapshot(
                    template: template,
                    title: title,
                    chapterIndex: chapterIndex,
                    width: width,
                    height: height,
                    chapterNumberRegex: chapterNumberRegex,
                    fontFamily: fontFamily,
                    useCustomFont: useCustomFont,
                    showChapterName: showChapterName,
                    bgColor: bgColor,
                    chapterNumberFont: chapterNumberFont,
                    chapterNameFont: chapterNameFont,
                    priority: priority,
                    jobId: jobId,
                    completion: finishOnce
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelJob(id: jobId)
            }
        }
    }

    @MainActor
    private func renderSnapshot(
        template: String, title: String, chapterIndex: Int,
        width: CGFloat, height: CGFloat,
        chapterNumberRegex: String, fontFamily: String,
        useCustomFont: Bool, showChapterName: Bool,
        bgColor: UIColor,
        chapterNumberFont: String, chapterNameFont: String,
        priority: Bool,
        jobId: UUID,
        completion: @escaping (UIImage?) -> Void
    ) {
        let combined = "\(ChapterTitleConfig.renderCacheVersion)\0\(template)\0\(chapterNumberFont)\0\(chapterNameFont)\0\(useCustomFont)\0\(showChapterName)\0\(chapterNumberRegex)\0\(fontFamily)"
        var hash: UInt64 = 14695981039346656037
        for byte in combined.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let renderHash = Int(bitPattern: UInt(hash))
        let key = ChapterTitleHeightCache.cacheKey(templateHash: renderHash, title: title, width: width)
        if let img = cachedSnapshot(for: key, width: width) {
            completion(img); return
        }
        let fontCSS: String? = (fontFamily != "System")
            ? CustomFontService.shared.fontFaceCSSWithFileURL(
                for: fontFamily, cssFamilyName: "__qireader_chapter_title_font__")
            : nil
        var extraFontFace = ""
        if !chapterNumberFont.isEmpty && chapterNumberFont != "System" && chapterNumberFont != fontFamily {
            if let css = CustomFontService.shared.fontFaceCSSWithFileURL(for: chapterNumberFont, cssFamilyName: "__qr_cnum_font__") {
                extraFontFace += css
            }
        }
        if !chapterNameFont.isEmpty && chapterNameFont != "System" && chapterNameFont != fontFamily {
            let nameAlias = "__qr_cn_font__"
            if let css = CustomFontService.shared.fontFaceCSSWithFileURL(for: chapterNameFont, cssFamilyName: nameAlias) {
                extraFontFace += css
            }
        }
        let html = ChapterTitleHTMLRenderer.shared.buildHTML(
            template: template, title: title, chapterIndex: chapterIndex,
            width: width, height: height, chapterNumberRegex: chapterNumberRegex,
            fontFamily: fontFamily, useCustomFont: useCustomFont,
            embeddedFontFaceCSS: fontCSS, showChapterName: showChapterName,
            chapterNumberFont: chapterNumberFont, chapterNameFont: chapterNameFont,
            extraFontFaceCSS: extraFontFace)
        let job = (jobId, html, key, width, height, chapterIndex, completion)
        if priority {
            jobs.insert(job, at: 0)
        } else {
            jobs.append(job)
        }
        drain()
    }

    @MainActor
    private func cancelJob(id: UUID) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            let removed = jobs.remove(at: idx)
            removed.cb(nil)
            return
        }
        if busy && pendingJobId == id {
            wv?.stopLoading()
            cleanupAutoHeight()
            done(nil)
        }
    }

    @MainActor
    func renderBatch(
        template: String, titles: [(title: String, chapterIndex: Int)],
        width: CGFloat, height: CGFloat,
        chapterNumberRegex: String, fontFamily: String,
        useCustomFont: Bool, showChapterName: Bool, bgColor: UIColor,
        chapterNumberFont: String = "", chapterNameFont: String = ""
    ) {
        for t in titles {
            renderSnapshot(template: template, title: t.title,
                           chapterIndex: t.chapterIndex, width: width, height: height,
                           chapterNumberRegex: chapterNumberRegex, fontFamily: fontFamily,
                           useCustomFont: useCustomFont, showChapterName: showChapterName,
                           bgColor: bgColor,
                           chapterNumberFont: chapterNumberFont, chapterNameFont: chapterNameFont,
                           completion: { _ in })
        }
    }

    // MARK: - 内部

    /// 临时 HTML 文件路径（用于 loadFileURL，避免 base64 字体导致 OOM）
    /// 放在 Documents 目录下，与字体文件同根，确保 allowingReadAccessTo 路径一致
    private let tempHTMLURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent(".chapter_title_render.html")
    }()

    @MainActor private func drain() {
        guard !busy, !jobs.isEmpty else { return }
        let job = jobs.removeFirst()
        if let img = cachedSnapshot(for: job.key, width: job.w) {
            job.cb(img); drain(); return
        }
        busy = true
        activeJobGeneration &+= 1
        let generation = activeJobGeneration
        pendingJobId = job.id
        pendingKey = job.key
        pending = job.cb
        pendingAutoHeight = (job.h <= 0)
        pendingChapterIndex = job.chapterIndex

        // 全局任务兜底超时：防止固定高度导航或 takeSnapshot 挂起导致 continuation 永久泄漏与队列锁死。
        jobTimeoutTimer?.invalidate()
        jobTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.busy, self.activeJobGeneration == generation else { return }
                self.wv?.stopLoading()
                self.cleanupAutoHeight()
                self.done(nil)
            }
        }

        // 自动高度由 DOM 内容决定，无需先撑起一个猜测的 viewport。
        let renderH = pendingAutoHeight ? 1 : job.h
        let webView = makeOrReuse(w: job.w, h: renderH)

        // 写入临时文件后用 loadFileURL 加载，这样 CSS 中的 file:// 字体 URL 可以正常访问，
        // 同时避免将大字体 base64 嵌入 HTML 字符串导致内存分配失败（OOM）。
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        try? job.html.data(using: .utf8)?.write(to: tempHTMLURL, options: .atomic)
        webView.loadFileURL(tempHTMLURL, allowingReadAccessTo: docsDir)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if pendingAutoHeight {
            // DOM 测量在 WebKit 进程内完成，避免 native contentSize 的异步滞后。
            startAutoHeightMeasurement(webView: webView)
        } else {
            // 固定高度模式：直接截图
            takeSnapshotAndFinish(webView: webView)
        }
    }

    func webView(_ wv: WKWebView, didFail n: WKNavigation!, withError e: Error) {
        cleanupAutoHeight(); done(nil)
    }
    func webView(_ wv: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        cleanupAutoHeight(); done(nil)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // 内存压力下 WebKit 进程被系统终止时，立即释放当前任务与重建 WebView，绝不泄漏 continuation 或锁死 busy。
        cleanupAutoHeight()
        resetWebView()
        done(nil)
    }

    @MainActor private func resetWebView() {
        wv?.stopLoading()
        wv?.navigationDelegate = nil
        wv?.removeFromSuperview()
        wv = nil
        offWin?.isHidden = true
        offWin = nil
    }

    // MARK: - DOM 自动高度

    @MainActor private func startAutoHeightMeasurement(webView: WKWebView) {
        measurementGeneration &+= 1
        let generation = measurementGeneration

        // 超时表示失败；不发布临时 viewport、配置高度或上一次任务的测量结果。
        measurementTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pendingAutoHeight, self.measurementGeneration == generation else { return }
                self.cleanupAutoHeight()
                self.done(nil)
            }
        }
        let script = """
        await document.fonts.ready;
        const wrap = document.getElementById('__qr_wrap');
        if (!wrap) throw new Error('Missing title wrapper');
        const contentHeight = () => Math.ceil(Math.max(
            wrap.getBoundingClientRect().bottom, wrap.scrollHeight,
            document.body.getBoundingClientRect().bottom, document.body.scrollHeight
        ));
        const element = wrap.firstElementChild;
        if (element && getComputedStyle(element).backgroundImage !== 'none') {
            // 背景图使用单行基准高度，长标题仍可 overflow，保持各章图案尺寸一致。
            const nodes = Array.from(wrap.querySelectorAll('*'));
            const styles = nodes.map(node => node.style.whiteSpace);
            nodes.forEach(node => node.style.whiteSpace = 'nowrap');
            const height = contentHeight();
            nodes.forEach((node, index) => node.style.whiteSpace = styles[index]);
            element.style.height = height + 'px';
            element.style.minHeight = height + 'px';
            element.style.overflow = 'visible';
            return height;
        }
        return contentHeight();
        """
        LFCallPageScript(webView, script, [:]) { [weak self] value, error in
            guard let self, self.pendingAutoHeight, self.measurementGeneration == generation else { return }
            self.cleanupAutoHeight()
            guard error == nil, let height = value as? Double,
                  height.isFinite, height > 1 else {
                self.done(nil)
                return
            }
            let measuredHeight = CGFloat(height)
            if let key = self.pendingKey {
                let previous = ChapterTitleHeightCache.shared.measuredHeight(for: key)
                ChapterTitleHeightCache.shared.setMeasuredHeight(measuredHeight, for: key)
                if previous == nil || abs(measuredHeight - (previous ?? 0)) > 3 {
                    var info: [AnyHashable: Any] = [:]
                    if let chapter = self.pendingChapterIndex { info["chapterIndex"] = chapter }
                    NotificationCenter.default.post(name: .chapterTitleHeightChanged, object: nil, userInfo: info)
                }
            }
            webView.scrollView.isScrollEnabled = false
            webView.frame = CGRect(origin: .zero, size: CGSize(width: webView.frame.width, height: measuredHeight))
            self.offWin?.frame = webView.frame
            // afterScreenUpdates 等待 WebKit 的重绘，不再额外安排固定延时。
            self.takeSnapshotAndFinish(webView: webView)
        }
    }

    private func cleanupAutoHeight() {
        measurementGeneration &+= 1
        measurementTimeoutTimer?.invalidate()
        measurementTimeoutTimer = nil
        pendingAutoHeight = false
    }

    // MARK: - 截图 & 完成

    private func takeSnapshotAndFinish(webView: WKWebView) {
        let generation = activeJobGeneration
        let cfg = WKSnapshotConfiguration()
        cfg.afterScreenUpdates = true
        cfg.rect = CGRect(origin: .zero, size: webView.bounds.size)
        webView.takeSnapshot(with: cfg) { [weak self] img, _ in
            guard let self, self.busy, self.activeJobGeneration == generation else { return }
            self.done(img)
        }
    }

    private func done(_ img: UIImage?) {
        jobTimeoutTimer?.invalidate()
        jobTimeoutTimer = nil
        if let img, let k = pendingKey {
            cache.setObject(img, forKey: k as NSString)
            // ★ 磁盘保存路由至串行 diskQueue + BlockingIOExecutor，避免 PNG 编码与 I/O 阻塞主线程或协作池
            let diskKey = k
            let imageBox = _SendableBox(img)
            let diskCacheDir = diskCacheDir
            diskQueue.enqueue(priority: .utility) {
                await BlockingIOExecutor.run {
                    Self.saveToDisk(image: imageBox.value, key: diskKey, diskCacheDir: diskCacheDir)
                }
            }
        }
        let callback = pending
        pending = nil; pendingJobId = nil; pendingKey = nil; pendingChapterIndex = nil; busy = false
        callback?(img)
        Task { @MainActor in drain() }
    }

    private var offWin: UIWindow?

    @MainActor private func makeOrReuse(w: CGFloat, h: CGFloat) -> WKWebView {
        if let v = wv {
            v.frame = CGRect(origin: .zero, size: CGSize(width: w, height: h))
            offWin?.frame = CGRect(origin: .zero, size: CGSize(width: w, height: h))
            return v
        }
        let c = WKWebViewConfiguration()
        c.suppressesIncrementalRendering = true
        c.setURLSchemeHandler(
            ChapterTitleAssetURLSchemeHandler(),
            forURLScheme: ChapterTitleAssetManager.assetScheme
        )
        let v = WKWebView(frame: CGRect(origin: .zero, size: CGSize(width: w, height: h)), configuration: c)
        v.isOpaque = false
        v.backgroundColor = .clear
        v.scrollView.backgroundColor = .clear
        v.scrollView.isScrollEnabled = false
        v.scrollView.contentInsetAdjustmentBehavior = .never
        v.navigationDelegate = self

        // 独立 UIWindow：无安全区域干扰，windowLevel 最低不会被用户看到
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            let win = UIWindow(windowScene: scene)
            win.windowLevel = UIWindow.Level(rawValue: -1)
            win.frame = CGRect(origin: .zero, size: CGSize(width: w, height: h))
            win.isHidden = false
            win.isUserInteractionEnabled = false
            win.rootViewController = UIViewController()
            win.rootViewController?.view.addSubview(v)
            offWin = win
        }
        wv = v
        return v
    }

    // MARK: - 磁盘缓存

    /// 将 cache key 转为安全文件名（key 可能包含中文标题，用 SHA256 摘要）
    private nonisolated static func diskFileName(for key: String) -> String {
        // 使用简单的 FNV-1a 哈希生成固定长度文件名
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(hash, radix: 16)
    }

    private nonisolated func diskPath(for key: String) -> URL {
        Self.diskPath(for: key, diskCacheDir: diskCacheDir)
    }

    private nonisolated static func diskPath(for key: String, diskCacheDir: URL) -> URL {
        diskCacheDir.appendingPathComponent(Self.diskFileName(for: key) + ".png")
    }

    private nonisolated static func saveToDisk(image: UIImage, key: String, diskCacheDir: URL) {
        guard let data = image.pngData() else { return }
        let url = diskPath(for: key, diskCacheDir: diskCacheDir)
        try? data.write(to: url, options: .atomic)
    }

    private nonisolated func loadFromDisk(key: String, width: CGFloat) -> UIImage? {
        let url = diskPath(for: key)
        guard width > 0,
              let data = try? Data(contentsOf: url),
              let cgImage = UIImage(data: data)?.cgImage else { return nil }
        // PNG 不保存 UIImage.scale；用截图的像素宽度和渲染宽度还原。
        let scale = CGFloat(cgImage.width) / width
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }

    private func clearDiskCache() {
        try? FileManager.default.removeItem(at: diskCacheDir)
        try? FileManager.default.createDirectory(at: diskCacheDir, withIntermediateDirectories: true)
    }
}
