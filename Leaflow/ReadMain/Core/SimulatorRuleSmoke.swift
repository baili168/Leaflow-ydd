#if targetEnvironment(simulator)
import Foundation

/// Explicitly opted-in CI coverage through the same bridge used by the reader.
/// No fixture source is stored in the user's library and no public site is used.
nonisolated enum SimulatorRuleSmoke {
    static func runIfRequested() async {
        guard let base = ProcessInfo.processInfo.environment["LEAFLOW_SMOKE_BASE"],
              base.hasPrefix("http://127.0.0.1:") else { return }
        do {
            try await LegadoIO.run(timeout: 120) {
                let javascript = LegadoWebBookClient.evalJavaScriptOutcome("String(6 * 7)")
                guard javascript.exceptionMessage == nil, javascript.stringValue == "42" else {
                    throw failure("Rhino evaluation", javascript.exceptionMessage ?? javascript.stringValue ?? "nil")
                }
                LaunchProbe.record("rhino-ready")

                let rules: [String: Any] = [
                    "bookSourceUrl": base,
                    "bookSourceName": "Local CI fixture",
                    "bookSourceType": 0,
                    "searchUrl": "/search?q={{key}}&p={{page}}",
                    "ruleSearch": ["bookList": ".book-item", "name": "a.title@text",
                                   "author": ".author@text", "bookUrl": "a.title@href"],
                    "ruleBookInfo": ["name": "h1@text", "author": ".meta-author@text", "tocUrl": "a.toc@href"],
                    "ruleToc": ["chapterList": "#chapters li a", "chapterName": "text", "chapterUrl": "href"],
                    "ruleContent": ["content": "#article@html@js:result.replace('AD_BANNER', '')"]
                ]
                let json = try JSONSerialization.data(withJSONObject: rules)
                let source = try JSONDecoder().decode(BookSource.self, from: json)
                let results = try LegadoWebBookClient.searchBook(source: source, keyword: "fixture")
                guard results.count == 1, results[0].bookname == "Leaflow smoke book" else {
                    throw failure("search", "unexpected books: \(results.count)")
                }
                LaunchProbe.record("search-ready")
                let book = try LegadoWebBookClient.getBookInfo(source: source, book: results[0])
                let (chapters, updatedBook) = try LegadoWebBookClient.getChapterListWithBook(source: source, book: book)
                guard chapters.count == 2, chapters[0].name == "Chapter one" else {
                    throw failure("directory", "unexpected chapters: \(chapters.count)")
                }
                LaunchProbe.record("toc-ready")
                let content = try LegadoWebBookClient.getChapterContent(
                    source: source, book: updatedBook, chapter: chapters[0], nextChapterUrl: chapters[1].url
                )
                guard content.content.contains("SIMULATOR_CHAPTER_ONE"), !content.content.contains("AD_BANNER") else {
                    throw failure("chapter", "content extraction or JS replacement failed")
                }
                LaunchProbe.record("content-ready")
                LaunchProbe.record("rules-ready")
            }
        } catch {
            NSLog("LeaflowSmoke rule fixture failed: %@", error.localizedDescription)
            LaunchProbe.record("rules-failed")
        }
    }

    private static func failure(_ stage: String, _ detail: String) -> NSError {
        NSError(domain: "Leaflow.SimulatorRuleSmoke", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "\(stage): \(detail)"])
    }
}
#endif
