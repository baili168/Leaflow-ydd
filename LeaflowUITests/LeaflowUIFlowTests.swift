import Foundation
import XCTest

/// End-to-end UI coverage. This target never imports Leaflow or calls its services.
/// The fixture URL belongs to the test runner; it is typed into the real importer.
final class LeaflowUIFlowTests: XCTestCase {
    private let bookTitle = "Leaflow smoke book"
    private let sourceName = "Local UI fixture"
    private let chapterOne = "SIMULATOR_CHAPTER_ONE"
    private let chapterTwo = "SIMULATOR_CHAPTER_TWO"
    private let textImportGroup = "UI text import persistence"
    private var app: XCUIApplication!
    private var fixtureBase: URL!
    private var isAttachingFailure = false

    private enum FlowError: Error {
        case missingPrecondition(String)
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.leaflow.app")
        // Do not copy ProcessInfo.environment: XCTestConfigurationFilePath would
        // select Leaflow's unit-test blank view, and SMOKE_BASE would bypass UI.
        app.launchEnvironment = ["AppleLanguages": "(zh-Hans)", "AppleLocale": "zh_CN",
                                 "LEAFLOW_SMOKE_BASE": "", "LEAFLOW_UI_DIAGNOSTICS": "1"]
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]

        let rawURL = try XCTUnwrap(
            ProcessInfo.processInfo.environment["LEAFLOW_UI_FIXTURE_URL"],
            "Set TEST_RUNNER_LEAFLOW_UI_FIXTURE_URL before xcodebuild so the runner receives LEAFLOW_UI_FIXTURE_URL."
        )
        let components = try XCTUnwrap(URLComponents(string: rawURL))
        guard components.scheme == "http", components.host == "127.0.0.1",
              let port = components.port, port > 0,
              components.query == nil, components.fragment == nil,
              components.user == nil, components.password == nil,
              components.path.isEmpty || components.path == "/",
              let url = components.url else {
            XCTFail("LEAFLOW_UI_FIXTURE_URL must be a numeric loopback base URL, http://127.0.0.1:<port>.")
            throw FlowError.missingPrecondition("invalid fixture URL")
        }
        fixtureBase = url
        launchApp()
    }

    override func tearDownWithError() throws {
        if let app = app, app.state != .notRunning {
            app.terminate()
        }
        app = nil
    }

    override func record(_ issue: XCTIssue) {
        super.record(issue)
    }

    func test01URLImportSearchReadAndRelaunch() throws {
        try XCTContext.runActivity(named: "Import the source through Settings > Configuration > URL Import") { _ in
            try openSourceManagement()
            try tap(identifier: "sources.addMenu")
            try tap(identifier: "sources.import.url")
            let field = app.textFields["import.url.field"]
            try tap(field)
            field.typeText(fixtureBase.appendingPathComponent("sources.json").absoluteString)
            try tap(identifier: "import.url.submit") // The real UI's import confirmation.
            try assertImportFinished(submitIdentifier: "import.url.submit")
            checkpoint("url-import-completed")
        }

        try XCTContext.runActivity(named: "Search only the imported source and open the real result detail") { _ in
            try tap(app.tabBars.buttons["搜索"])
            try tap(app.buttons["单源"])
            let fixtureChoice = app.buttons.matching(
                NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", sourceName, fixtureBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            ).firstMatch
            try tap(fixtureChoice)
            let search = app.searchFields["书名或作者"]
            try tap(search)
            search.typeText(bookTitle + "\n")
            try tap(identifier: "search.result." + bookTitle, timeout: 120)
            try require(element(identifier: "book.detail.read").waitForExistence(timeout: 60), "Book detail never appeared.")
            let shelfButton = element(identifier: "book.detail.addShelf")
            try require(shelfButton.waitForExistence(timeout: 15), "Missing detail Add to Shelf action.")
            if shelfButton.isEnabled {
                try tap(shelfButton)
            }
            try require(wait(timeout: 15) { !shelfButton.isEnabled && shelfButton.label.contains("已在书架") }, "Adding the book did not change the real detail button to 已在书架.")
            checkpoint("book-detail-added-to-shelf")
            try tap(identifier: "book.detail.read")
            checkpoint("reader-immediately-after-begin-reading")
        }

        try XCTContext.runActivity(named: "Wait for rendered WebKit chapter one, then tap Next Chapter") { _ in
            // `reader.surface` is a layout accessibility identifier, not proof of
            // a successful presentation: UIPageViewController may expose only
            // its descendant WebKit views to XCTest on older simulator stacks.
            // Gate on actually rendered, visible WKWebView text instead.
            try require(wait(timeout: 120) { self.hasVisibleWebText(self.chapterOne) || self.hasVisibleWebText(self.chapterTwo) }, "No actual WKWebView displayed either fixture chapter.")
            checkpoint("reader-rendered-after-begin-reading")
            // The suite does not reinstall or clear app storage. A rerun can start
            // at chapter two, so restore chapter one using the visible directory.
            if !hasVisibleWebText(chapterOne) {
                try showReaderMenu()
                try tap(app.buttons["目录"])
                try tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Chapter one")).firstMatch, timeout: 30)
                try hideReaderMenu()
            }
            try assertVisibleWebText(chapterOne)
            checkpoint("reader-rendered-chapter-one")
            try showReaderMenu()
            // This button is intentionally located by its existing accessibility
            // label. Fixture chapter one must contain more than one rendered page.
            try tap(app.buttons["下一章"], timeout: 30)
            try hideReaderMenu()
            try assertVisibleWebText(chapterTwo)
            try require(wait(timeout: 15) { !self.hasVisibleWebText(self.chapterOne) }, "Chapter one remained the visible WebKit page after Next Chapter.")
            checkpoint("reader-rendered-chapter-two")
            try dismissReader()
        }

        try XCTContext.runActivity(named: "Verify shelf persistence and reopen the saved chapter after relaunch") { _ in
            try tap(app.tabBars.buttons["书架"])
            try require(element(identifier: "bookshelf.book." + bookTitle).waitForExistence(timeout: 30), "The added book is missing from the real bookshelf.")
            checkpoint("bookshelf-before-relaunch")
            try relaunchApp()
            try tap(app.tabBars.buttons["书架"])
            try tap(identifier: "bookshelf.book." + bookTitle, timeout: 30)
            try assertVisibleWebText(chapterTwo)
            checkpoint("bookshelf-reopened-persisted-chapter-two")
            try dismissReader()
        }
    }

    func test02TextImportPersists() throws {
        try XCTContext.runActivity(named: "Type fixture JSON into the real text importer and confirm") { _ in
            try openSourceManagement()
            try tap(identifier: "sources.addMenu")
            try tap(identifier: "sources.import.text")
            let editor = app.textViews["import.text.editor"]
            try tap(editor)
            editor.typeText(try fixtureJSON())
            try tap(identifier: "import.text.submit")
            try assertImportFinished(submitIdentifier: "import.text.submit")
            try require(app.staticTexts[textImportGroup].firstMatch.waitForExistence(timeout: 30), "The text import did not update the fixture source's group.")
            checkpoint("text-import-completed")
        }

        try XCTContext.runActivity(named: "Relaunch without clearing data and inspect the imported source in UI") { _ in
            try relaunchApp()
            try openSourceManagement()
            try assertOneFixtureSource()
            try require(app.staticTexts[textImportGroup].firstMatch.waitForExistence(timeout: 30), "The group set by text import did not persist across relaunch.")
            checkpoint("text-import-persisted-after-relaunch")
        }
    }

    private func launchApp() {
        app.launch()
    }

    private func relaunchApp() throws {
        // A user-visible background transition exercises the normal persistence
        // notifications before termination; no files or defaults are edited.
        XCUIDevice.shared.press(.home)
        try require(wait(timeout: 15) {
            self.app.state == .runningBackground || self.app.state == .runningBackgroundSuspended
        }, "The app did not enter the background before relaunch.")
        app.terminate()
        try require(app.wait(for: .notRunning, timeout: 15), "The app did not terminate.")
        launchApp()
        try require(app.wait(for: .runningForeground, timeout: 60), "The app did not relaunch in the foreground.")
    }

    private func openSourceManagement() throws {
        try tap(app.tabBars.buttons["设置"], timeout: 90)
        try tap(identifier: "settings.sources")
        try require(element(identifier: "sources.addMenu").waitForExistence(timeout: 60), "Configuration management did not load.")
    }

    private func assertImportFinished(submitIdentifier: String) throws {
        let submit = element(identifier: submitIdentifier)
        try require(wait(timeout: 90) { !submit.exists && self.element(identifier: "sources.addMenu").exists }, "Import did not succeed and dismiss its real sheet.")
        try assertOneFixtureSource()
    }

    private func assertOneFixtureSource() throws {
        let sources = app.staticTexts.matching(NSPredicate(format: "label == %@", sourceName))
        try require(sources.firstMatch.waitForExistence(timeout: 30), "Imported source \(sourceName) is not displayed.")
        try require(sources.count == 1, "Expected one fixture source after an idempotent import, found \(sources.count).")
    }

    private func showReaderMenu() throws {
        let dismiss = element(identifier: "reader.dismiss")
        if dismiss.exists && dismiss.isHittable {
            return
        }
        // Prefer the marked container, but older page-curl accessibility trees
        // may expose the actual WKWebView without its wrapping SwiftUI node.
        let markedSurface = element(identifier: "reader.surface")
        let markedButton = app.buttons.matching(identifier: "reader.surface").firstMatch
        if markedButton.exists && markedButton.isHittable && !markedButton.frame.isEmpty {
            markedButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if wait(timeout: 15) { dismiss.exists && dismiss.isHittable } {
                return
            }
        } else if markedSurface.exists && !markedSurface.frame.isEmpty {
            markedSurface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if wait(timeout: 15) { dismiss.exists && dismiss.isHittable } {
                return
            }
        }

        if let surface = app.webViews.allElementsBoundByIndex.first(where: {
            $0.exists && $0.isHittable && !$0.frame.isEmpty
        }) {
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if wait(timeout: 15) { dismiss.exists && dismiss.isHittable } {
                return
            }
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try require(wait(timeout: 15) { dismiss.exists && dismiss.isHittable }, "A real center tap did not reveal the reader menu.")
    }

    private func dismissReader() throws {
        try showReaderMenu()
        try tap(identifier: "reader.dismiss")
        try require(wait(timeout: 30) { !self.element(identifier: "reader.surface").exists }, "The reader did not dismiss.")
        try require(app.tabBars.firstMatch.waitForExistence(timeout: 30), "The main tabs did not reappear after exiting the reader.")
    }

    private func hideReaderMenu() throws {
        let dismiss = element(identifier: "reader.dismiss")
        guard dismiss.exists else { return }
        // The menu's transparent full-screen layer intentionally obscures the
        // underlying WebView. Tap the center of the app window to hit that layer.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try require(wait(timeout: 15) { !dismiss.exists }, "A center tap did not close the reader menu.")
    }

    private func hasVisibleWebText(_ marker: String) -> Bool {
        // Page-curl stages hidden WKWebViews before installing the interactive,
        // visible renderer. Search only visible WebViews and all matching text
        // nodes so a hidden preload cannot shadow the actual chapter marker.
        let matchingText = NSPredicate(format: "label CONTAINS %@", marker)
        for webView in app.webViews.allElementsBoundByIndex {
            guard webView.exists && webView.isHittable && !webView.frame.isEmpty else { continue }
            let text = webView.descendants(matching: .staticText)
                .matching(matchingText).firstMatch
            if text.exists && text.isHittable && !text.frame.isEmpty {
                return true
            }
        }
        return false
    }

    private func assertVisibleWebText(_ marker: String) throws {
        try require(wait(timeout: 120) { self.hasVisibleWebText(marker) }, "No visible actual WKWebView text contained \(marker).")
    }

    private func element(identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(identifier: String, timeout: TimeInterval = 90) throws {
        try tap(element(identifier: identifier), timeout: timeout)
    }

    private func tap(_ element: XCUIElement, timeout: TimeInterval = 90) throws {
        try require(wait(timeout: timeout) { element.exists && !element.frame.isEmpty }, "Element did not appear: \(element).")
        if element.isHittable && element.isEnabled {
            element.tap()
        } else {
            // Older simulator accessibility snapshots can leave a visible
            // SwiftUI navigation row non-hittable while the app event-loop
            // idle notification is delayed. Its coordinate remains a valid
            // real UI hit target once the row has a nonempty frame.
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func wait(timeout: TimeInterval, condition: @escaping () -> Bool) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func require(_ condition: Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard condition else {
            XCTFail(message, file: file, line: line)
            throw FlowError.missingPrecondition(message)
        }
    }

    private func checkpoint(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func fixtureJSON() throws -> String {
        // The same source URL is upserted, never duplicated or preseeded through
        // a service. A distinct visible group proves the text import was saved.
        let source: [String: Any] = [
            "bookSourceUrl": fixtureBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            "bookSourceName": sourceName,
            "bookSourceGroup": textImportGroup,
            "bookSourceType": 0,
            "enabled": true,
            "searchUrl": "/search?q={{key}}&p={{page}}",
            "ruleSearch": ["bookList": ".book-item", "name": "a.title@text", "author": ".author@text", "bookUrl": "a.title@href"],
            "ruleBookInfo": ["name": "h1@text", "author": ".meta-author@text", "tocUrl": "a.toc@href"],
            "ruleToc": ["chapterList": "#chapters li a", "chapterName": "text", "chapterUrl": "href"],
            "ruleContent": ["content": "#article@html@js:result.replace('AD_BANNER', '')"]
        ]
        let data = try JSONSerialization.data(withJSONObject: [source], options: [.sortedKeys])
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }
}
