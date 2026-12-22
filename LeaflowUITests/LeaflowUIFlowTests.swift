import Foundation
import Vision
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
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                              "-swipeUpToDismissEnabled", "YES",
                              "-pageMode", "滑动"]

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
        try launchApp()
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
        try require(app.tabBars.buttons["书架"].waitForExistence(timeout: 60), "The app did not launch into its primary bookshelf navigation.")
        try XCTContext.runActivity(named: "Import the source through Settings > Configuration > URL Import") { _ in
            try openSourceManagement()
            try tap(identifier: "sources.addMenu")
            try tap(identifier: "sources.import.url")
            let field = app.textFields["import.url.field"]
            try tap(field)
            let sourceURL = fixtureBase.appendingPathComponent("sources.json").absoluteString
            field.typeText(sourceURL)
            let submit = element(identifier: "import.url.submit")
            try require(wait(timeout: 15) { submit.isEnabled }, "The URL import confirmation stayed disabled after entering a valid address.")
            try tap(submit) // The real UI's import confirmation.
            try require(wait(timeout: 180) { !submit.exists }, "The URL importer did not dismiss after a successful fetch.")
            try assertOneFixtureSource()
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
            try tapSearchResult(bookTitle)
            let readButton = app.buttons["book.detail.read"]
            let shelfButton = app.buttons["book.detail.addShelf"]
            try require(readButton.waitForExistence(timeout: 90), "Book detail never appeared.")
            try require(shelfButton.waitForExistence(timeout: 15), "Missing detail Add to Shelf action.")
            if shelfButton.isEnabled {
                try tap(shelfButton)
            }
            try require(wait(timeout: 15) { !shelfButton.isEnabled && shelfButton.label.contains("已在书架") }, "Adding the book did not change the real detail button to 已在书架.")
            checkpoint("book-detail-added-to-shelf")
            try tap(readButton)
            checkpoint("reader-immediately-after-begin-reading")
        }

        try XCTContext.runActivity(named: "Verify rendered WebKit chapters by turning pages") { _ in
            // `reader.surface` is a layout accessibility identifier, not proof of
            // a successful presentation: UIPageViewController may expose only
            // its descendant WebKit views to XCTest on older simulator stacks.
            // Gate on actually rendered, visible WKWebView text instead.
            try require(wait(timeout: 120) { self.hasVisibleWebText(self.chapterOne) || self.hasVisibleWebText(self.chapterTwo) }, "No actual WKWebView displayed either fixture chapter.")
            checkpoint("reader-rendered-after-begin-reading")
            try assertVisibleWebText(chapterOne)
            checkpoint("reader-rendered-chapter-one")
            // Use real forward swipes in the explicitly configured slide mode;
            // its recognizer commits an unambiguous next-page turn.
            try turnForwardUntilVisible(chapterTwo, maximumTurns: 8)
            try require(wait(timeout: 30) { !self.hasVisibleWebText(self.chapterOne) }, "Chapter one remained visible after the fixture chapter turn.")
            checkpoint("reader-rendered-chapter-two")
            try showReaderMenu(identifier: "reader.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
            // With the menu visible, edge page turns are disabled but a center
            // tap remains the documented way to toggle the toolbar closed.
            let readerSurface = element(identifier: "reader.surface")
            readerSurface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).tap()
            try require(wait(timeout: 15) { !self.element(identifier: "reader.test.addBookmark").exists }, "A center tap did not dismiss the reader menu.")
            try showReaderMenu(identifier: "reader.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
            try tap(identifier: "reader.test.addBookmark", timeout: 30)
            try tap(identifier: "reader.test.bookmarkList", timeout: 30)
            try require(app.navigationBars["书签"].waitForExistence(timeout: 30), "The reader bookmark list did not open.")
            let savedBookmark = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Chapter two")).firstMatch
            try require(savedBookmark.waitForExistence(timeout: 15), "The chapter-two bookmark was not persisted and rendered in the list.")
            try tap(savedBookmark)
            try assertVisibleWebText(chapterTwo)
            try showReaderMenu(identifier: "reader.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
            try tap(identifier: "reader.test.bookmarkList", timeout: 30)
            try require(savedBookmark.waitForExistence(timeout: 15), "Navigating to a saved bookmark removed it from the list.")
            try tap(identifier: "reader.bookmarks.close")
            try require(element(identifier: "reader.surface").waitForExistence(timeout: 30), "Closing the reader bookmark list lost the reader.")
            checkpoint("reader-bookmark-save-list-jump")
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

    func test03PrimaryTabsAndBookshelfPresentation() throws {
        try ensureNetworkBookOnShelf()
        try XCTContext.runActivity(named: "Navigate every primary tab and keep the imported book visible") { _ in
            let tabs = app.tabBars.buttons
            try tap(tabs["搜索"])
            try require(app.searchFields["书名或作者"].waitForExistence(timeout: 30), "Search tab did not open its search field.")

            try tap(tabs["书签"])
            try require(app.navigationBars["浏览器"].waitForExistence(timeout: 30), "Explore/Browser tab did not open.")
            try tap(identifier: "explore.addSite")
            try require(app.navigationBars["添加站点"].waitForExistence(timeout: 30), "The add-site form did not open.")
            let siteName = app.textFields["explore.site.name"]
            let siteURL = app.textFields["explore.site.url"]
            try tap(siteName)
            siteName.typeText("UI Local Browser")
            try tap(siteURL)
            siteURL.typeText(fixtureBase.appendingPathComponent("book").absoluteString)
            try tap(identifier: "explore.site.save")
            let savedSite = element(identifier: "explore.site.UI Local Browser")
            try require(savedSite.waitForExistence(timeout: 30), "The locally hosted browser site was not saved.")
            try tap(savedSite)
            try require(wait(timeout: 60) {
                self.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", self.bookTitle)).firstMatch.exists
            }, "The in-app browser did not render the loopback fixture page.")
            try tap(app.buttons["添加书签"])
            try tap(app.buttons["关闭"])
            try require(app.navigationBars["浏览器"].waitForExistence(timeout: 30), "The in-app browser did not return to its site list.")
            try tap(tabs["书签"])
            try tap(identifier: "explore.source." + sourceName, timeout: 60)
            try require(app.staticTexts["UI category"].waitForExistence(timeout: 60), "The imported source discovery feed did not display its local Java-derived category.")
            try require(wait(timeout: 60) { self.app.staticTexts[self.bookTitle].exists }, "The imported source discovery category did not load its book card.")
            app.navigationBars.buttons.element(boundBy: 0).tap()

            try tap(tabs["设置"])
            try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "Settings tab did not open.")

            try tap(tabs["统计"])
            try require(app.navigationBars["阅读统计"].waitForExistence(timeout: 30), "The statistics tab did not open.")

            try tap(tabs["书架"])
            try require(element(identifier: "bookshelf.book." + bookTitle).waitForExistence(timeout: 30), "The imported network book is not shown on the bookshelf.")
            let layoutButton = element(identifier: "bookshelf.testControl.toggleGrid")
            try tap(layoutButton)
            try require(element(identifier: "bookshelf.book." + bookTitle).waitForExistence(timeout: 30), "Switching the bookshelf layout lost the book row.")
            try tap(element(identifier: "bookshelf.testControl.toggleGrid"))
            try require(element(identifier: "bookshelf.book." + bookTitle).waitForExistence(timeout: 30), "Switching back the bookshelf layout lost the book row.")
            checkpoint("primary-tabs-and-bookshelf-layout")
        }
    }

    func test04SettingsFeatureEntrySmoke() throws {
        try tap(app.tabBars.buttons["设置"])
        try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "Settings root is unavailable.")

        try XCTContext.runActivity(named: "Open reader settings and inspect theme, display and speech panels") { _ in
            try tap(identifier: "settings.reader")
            try require(app.navigationBars["阅读设置"].waitForExistence(timeout: 30), "Reader settings did not open.")
            // The production segmented Picker is not consistently exposed as a
            // stable AX control on iOS 15; diagnostics provide independent buttons.
            let displayTab = element(identifier: "reader.settings.displayTab")
            try tap(displayTab)
            try require(wait(timeout: 15) { (displayTab.value as? String) == "selected" }, "Reader display tab did not become selected.")
            try tap(identifier: "reader.settings.speechTab")
            let speechTab = element(identifier: "reader.settings.speechTab")
            try require(wait(timeout: 15) { (speechTab.value as? String) == "selected" }, "Reader speech tab did not become selected.")
            try require(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "朗读")).firstMatch.waitForExistence(timeout: 30), "Reader speech settings did not load.")
            try tap(app.buttons["完成"])
            try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "Reader settings did not return to Settings.")
            checkpoint("reader-settings-display-and-speech")
        }

        try XCTContext.runActivity(named: "Open app theme, TTS source management and cache management") { _ in
            try tap(identifier: "settings.theme")
            try require(app.navigationBars["外观主题"].waitForExistence(timeout: 30), "App theme settings did not open.")
            try tap(identifier: "appTheme.open.themeSwitch")
            try require(app.navigationBars["主题切换"].waitForExistence(timeout: 30), "Theme switch settings did not open.")
            let themeIDs = ["ocean", "sunset", "forest", "lavender", "rose", "amber"]
            let selectedThemeID = try XCTUnwrap(themeIDs.first { id in
                (element(identifier: "appTheme.theme." + id).value as? String) == "selected"
            }, "No built-in theme was selected in the theme UI.")
            let alternateThemeID = selectedThemeID == "rose" ? "ocean" : "rose"
            let selectedTheme = element(identifier: "appTheme.theme." + selectedThemeID)
            try tap(element(identifier: "appTheme.theme." + alternateThemeID))
            try require(wait(timeout: 15) { (self.element(identifier: "appTheme.theme." + alternateThemeID).value as? String) == "selected" }, "Selecting a different app theme did not update the visible selected state.")
            try tap(selectedTheme)
            try require(wait(timeout: 15) { (selectedTheme.value as? String) == "selected" }, "The original app theme was not restored after UI selection.")
            try tap(app.navigationBars["主题切换"].buttons.element(boundBy: 0))
            try require(app.navigationBars["外观主题"].waitForExistence(timeout: 30), "Theme switch did not return to app appearance settings.")
            try tap(app.navigationBars["外观主题"].buttons.element(boundBy: 0))
            try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "App appearance settings did not return to Settings.")

            try tap(identifier: "settings.ttsSources")
            try require(app.navigationBars["朗读管理"].waitForExistence(timeout: 30), "TTS source management did not open.")
            try importAndSelectLoopbackTTSSource()
            try tap(app.navigationBars["朗读管理"].buttons.element(boundBy: 0))
            try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "TTS source management did not return to Settings.")

            try revealSettingsRow("settings.cache")
            try tap(identifier: "settings.cache")
            try require(app.navigationBars["缓存管理"].waitForExistence(timeout: 30), "Cache management did not open.")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "Settings navigation stack did not return to root.")
            checkpoint("theme-tts-cache-settings-navigation")
        }
    }

    func test05SourceEnableDisableKeepsImportedConfiguration() throws {
        try ensureFixtureSourceImported()
        let enabledSwitch = element(identifier: "source.enabled." + sourceName)
        try require(enabledSwitch.waitForExistence(timeout: 30), "Imported source enable switch is missing.")

        let wasEnabled = (enabledSwitch.value as? String) == "1"
        try tap(enabledSwitch)
        try require(wait(timeout: 15) { ((enabledSwitch.value as? String) == "1") != wasEnabled }, "The source enable/disable control did not change state.")
        try tap(enabledSwitch)
        try require(wait(timeout: 15) { ((enabledSwitch.value as? String) == "1") == wasEnabled }, "The source could not be restored to its original enabled state.")
        try require(enabledSwitch.exists, "Toggling source availability removed the source configuration.")
        checkpoint("source-enable-disable-restored")
    }

    func test06BookshelfGroupAssignmentAndFiltering() throws {
        try ensureNetworkBookOnShelf()
        try tap(app.tabBars.buttons["书架"])
        let book = element(identifier: "bookshelf.book." + bookTitle)
        try require(book.waitForExistence(timeout: 30), "The saved network book is missing before group assignment.")

        try tap(identifier: "bookshelf.edit")
        try tap(book)
        try tap(identifier: "bookshelf.edit.group")
        try require(app.navigationBars["移动到分组"].waitForExistence(timeout: 30), "The bookshelf group assignment sheet did not open.")
        let groupField = app.textFields["bookshelf.groupPicker.testName"]
        try tap(groupField)
        groupField.typeText("UI regression group")
        try tap(identifier: "bookshelf.groupPicker.testCreate")
        try require(wait(timeout: 30) { !self.app.navigationBars["移动到分组"].exists }, "Creating the new group did not finish the real group-assignment flow.")

        try require(book.waitForExistence(timeout: 30), "Assigning the group removed the saved book from the bookshelf.")
        try tap(identifier: "bookshelf.testControl.selectGroup")
        let selectedGroup = element(identifier: "bookshelf.testControl.selectGroup")
        try require(wait(timeout: 15) { (selectedGroup.value as? String) == "UI regression group" }, "The newly created group was not selected in the bookshelf filter.")
        try require(book.waitForExistence(timeout: 30), "The book is not visible in its assigned group.")
        try tap(identifier: "bookshelf.testControl.selectAllGroups")
        try require(book.waitForExistence(timeout: 30), "The book did not return to the all-books view.")
        checkpoint("bookshelf-group-assigned-and-filtered")
    }

    func test07LocalTxtFilePickerImportAndReading() throws {
        try tap(app.tabBars.buttons["书架"])
        try tap(identifier: "bookshelf.testControl.import")

        // The UI-only action supplies a file already present in the test
        // sandbox to the production LocalBookImportView. It deliberately avoids
        // enabling global Files document sharing just to navigate Apple's
        // localized system picker UI in CI; import/edit/parse/read are real flows.
        try tap(identifier: "bookshelf.testControl.import.localFixture")

        try require(app.navigationBars["导入书籍"].waitForExistence(timeout: 30), "The real local TXT import editor did not open.")
        try require(app.textFields["localBook.import.title"].value as? String == "Local UI Book", "The imported TXT filename did not provide its book title.")
        try tapEnabled(identifier: "localBook.import.submit", timeout: 60)
        try require(wait(timeout: 60) { !self.app.navigationBars["导入书籍"].exists }, "The TXT import editor did not dismiss after saving; inspect the local-import diagnostic log.")
        try require(element(identifier: "bookshelf.book.Local UI Book").waitForExistence(timeout: 60), "The local TXT import did not return to the bookshelf.")
        try tapBookshelfBook("Local UI Book", readerIdentifier: "reader.surface")
        try require(element(identifier: "reader.surface").waitForExistence(timeout: 30), "The local TXT reader did not open.")
        // Local TXT books begin on their generated title/metadata page; prove
        // the real chapter body after a normal reader page turn.
        try turnForwardUntilVisible("LOCAL_BOOK_CHAPTER_ONE", maximumTurns: 8)
        try assertVisibleWebText("LOCAL_BOOK_CHAPTER_ONE")
        checkpoint("local-txt-import-rendered-reader")
        try showReaderMenu(identifier: "reader.local.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
        try tap(identifier: "reader.test.addBookmark", timeout: 30)
        try tap(identifier: "reader.test.bookmarkList", timeout: 30)
        try require(app.navigationBars["书签"].waitForExistence(timeout: 30), "The local reader bookmark list did not open.")
        try require(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "测试章节一")).firstMatch.waitForExistence(timeout: 15), "The local chapter bookmark was not saved.")
        try tap(identifier: "reader.bookmarks.close")
        try showReaderMenu(identifier: "reader.local.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
        try tap(identifier: "reader.local.dismiss", timeout: 30)
        try require(element(identifier: "bookshelf.book.Local UI Book").waitForExistence(timeout: 30), "Closing the local reader did not return to its bookshelf item.")
    }

    func test08HttpTtsPlayerUsesLoopbackSynthesis() throws {
        app.terminate()
        app.launchArguments.append(contentsOf: ["-ttsPlayerMode", "player"])
        try launchApp()
        try require(app.wait(for: .runningForeground, timeout: 60), "The app did not relaunch for the TTS playback smoke test.")
        // This test also runs alone. Do not rely on test04 to import/select TTS
        // or on test01 to have persisted the second chapter.
        try ensureNetworkBookOnShelf()
        try openTtsSourceManagement()
        try importAndSelectLoopbackTTSSource()
        try tap(app.tabBars.buttons["书架"])
        try tap(identifier: "bookshelf.book." + bookTitle, timeout: 60)
        try require(wait(timeout: 120) { self.hasVisibleWebText(self.chapterOne) || self.hasVisibleWebText(self.chapterTwo) }, "The TTS precondition did not display either fixture chapter.")
        try turnForwardUntilVisible(chapterTwo, maximumTurns: 8)
        try assertVisibleWebText(chapterTwo)
        try showReaderMenu(identifier: "reader.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
        try tap(element(identifier: "reader.toolbar.speech"), timeout: 30)

        let hint = app.alerts["朗读提示"]
        if hint.waitForExistence(timeout: 5) {
            try tap(hint.buttons["确定"])
        }

        // This launch argument opens the full-screen player, whose stable
        // playback-state control is distinct from the inline quick-settings
        // panel. The visible play/pause button reports its real engine state.
        let playbackStatus = element(identifier: "tts.player.fullscreen.playPause")
        try require(wait(timeout: 90) { (playbackStatus.value as? String) == "playing" }, "The player never entered its audible playing state after HTTP synthesis.")
        try tap(identifier: "tts.player.fullscreen.stop")
        try require(element(identifier: "reader.surface").waitForExistence(timeout: 30), "Stopping TTS did not return to the reader.")
        checkpoint("http-tts-loopback-playback-and-stop")
        try dismissReader()
    }

    func test09LocalEpubFileImportAndReading() throws {
        try tap(app.tabBars.buttons["书架"])
        try tap(identifier: "bookshelf.testControl.import")
        try tap(identifier: "bookshelf.testControl.import.epubFixture")
        try require(app.navigationBars["导入书籍"].waitForExistence(timeout: 30), "The real EPUB import editor did not open.")
        try require(app.textFields["localBook.import.title"].value as? String == "UI EPUB Book", "The EPUB metadata title was not parsed by the local import UI.")
        try tapEnabled(identifier: "localBook.import.submit", timeout: 60)
        try require(wait(timeout: 60) { !self.app.navigationBars["导入书籍"].exists }, "The EPUB import editor did not dismiss after saving; inspect the local-import diagnostic log.")
        try require(element(identifier: "bookshelf.book.UI EPUB Book").waitForExistence(timeout: 60), "The imported EPUB was not added to the bookshelf.")
        try tap(identifier: "bookshelf.book.UI EPUB Book", timeout: 30)
        try assertVisibleWebText("EPUB_CHAPTER_ONE_SENTINEL")
        checkpoint("local-epub-import-rendered-reader")
        try showReaderMenu(identifier: "reader.local.test.showMenu", visibleIdentifier: "reader.test.addBookmark")
        try tap(identifier: "reader.local.dismiss", timeout: 30)
        try require(element(identifier: "bookshelf.book.UI EPUB Book").waitForExistence(timeout: 30), "Closing the EPUB reader did not return to the bookshelf.")
    }

    func test10DeleteNetworkBookFromBookshelfEditMode() throws {
        try ensureNetworkBookOnShelf()
        try tap(app.tabBars.buttons["书架"])
        let book = element(identifier: "bookshelf.book." + bookTitle)
        try require(book.waitForExistence(timeout: 30), "The test network book is missing before bookshelf deletion.")
        try tap(identifier: "bookshelf.edit")
        try tap(book)
        let deleteButton = element(identifier: "bookshelf.edit.delete")
        try require(deleteButton.waitForExistence(timeout: 15), "The bookshelf batch edit toolbar was not shown after selecting a book.")
        try tap(deleteButton)
        try require(wait(timeout: 30) { !book.exists }, "Deleting the selected network book did not remove it from the bookshelf.")
        checkpoint("bookshelf-edit-delete-network-book")
    }

    func test11LocalPdfFileImportOpensPdfReader() throws {
        try tap(app.tabBars.buttons["书架"])
        try tap(identifier: "bookshelf.testControl.import")
        try tap(identifier: "bookshelf.testControl.import.pdfFixture")
        try require(app.navigationBars["导入书籍"].waitForExistence(timeout: 30), "The real PDF import editor did not open.")
        try require(app.textFields["localBook.import.title"].value as? String == "UI PDF Book", "The PDF filename did not provide its suggested title.")
        try tapEnabled(identifier: "localBook.import.submit", timeout: 60)
        try require(wait(timeout: 60) { !self.app.navigationBars["导入书籍"].exists }, "The PDF import editor did not dismiss after saving; inspect the local-import diagnostic log.")
        let pdfBook = element(identifier: "bookshelf.book.UI PDF Book")
        try require(pdfBook.waitForExistence(timeout: 60), "The PDF file was not added to the bookshelf.")
        try tap(pdfBook)
        let reader = element(identifier: "localPDF.reader.root")
        try require(reader.waitForExistence(timeout: 60), "The PDF reader did not present.")
        let renderedPDFPage = element(identifier: "reader.raster.page")
        try require(wait(timeout: 60) { (renderedPDFPage.value as? String) == "loaded" }, "The imported PDF page never rendered as a raster reader page.")
        try showReaderMenu(identifier: "reader.pdf.test.showMenu", visibleIdentifier: "reader.pdf.test.menuVisible")
        try require(app.staticTexts["UI PDF Book"].waitForExistence(timeout: 15), "The PDF reader did not expose its toolbar/title after the page tap.")
        checkpoint("local-pdf-imported-and-reader-presented")
        try tap(identifier: "reader.localPDF.dismiss")
        try require(pdfBook.waitForExistence(timeout: 30), "Closing the PDF reader did not return to the bookshelf.")
    }

    private func launchApp() throws {
        for attempt in 1...3 {
            app.launch()
            if app.wait(for: .runningForeground, timeout: 60) { return }
            if app.state != .notRunning { app.terminate() }
            Thread.sleep(forTimeInterval: 2)
            NSLog("LeaflowUIFlow app launch retry=%d", attempt)
        }
        throw FlowError.missingPrecondition("The simulator did not bring the app to the foreground after three launch attempts.")
    }

    private func relaunchApp() throws {
        // Termination followed by a fresh launch verifies on-disk persistence.
        // The Home-button injection is inconsistent on legacy simulator hosts.
        app.terminate()
        try require(app.wait(for: .notRunning, timeout: 15), "The app did not terminate.")
        try launchApp()
        try require(app.wait(for: .runningForeground, timeout: 60), "The app did not relaunch in the foreground.")
    }

    private func openSourceManagement() throws {
        try tap(app.tabBars.buttons["设置"], timeout: 90)
        // Selecting the tab preserves its existing navigation stack on iOS 15.
        if app.buttons["sources.addMenu"].exists { return }
        try tap(identifier: "settings.sources")
        try require(element(identifier: "sources.addMenu").waitForExistence(timeout: 60), "Configuration management did not load.")
    }

    /// Each XCTest method gets a fresh process and XCTest does not guarantee
    /// lexical ordering. Establish the network-book state through the same
    /// visible importer/search/detail controls instead of relying on test01.
    private func ensureNetworkBookOnShelf() throws {
        try tap(app.tabBars.buttons["书架"], timeout: 90)
        let book = element(identifier: "bookshelf.book." + bookTitle)
        if book.waitForExistence(timeout: 15) { return }

        try ensureFixtureSourceImported()
        try tap(app.tabBars.buttons["搜索"], timeout: 90)
        try tap(app.buttons["单源"], timeout: 30)
        let fixtureChoice = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", sourceName, fixtureBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        ).firstMatch
        try tap(fixtureChoice, timeout: 60)
        let search = app.searchFields["书名或作者"]
        try tap(search, timeout: 30)
        search.typeText(bookTitle + "\n")
        try tapSearchResult(bookTitle)
        let shelfButtonLabel = app.staticTexts["book.detail.addShelf.label"]
        try require(shelfButtonLabel.waitForExistence(timeout: 90), "Book detail never exposed its real Add to Shelf label.")
        let initialButtonState = shelfButtonLabel.value as? String ?? "unknown"
        try require(initialButtonState == "not-in-bookshelf", "Search result was unexpectedly marked in bookshelf before Add. State=\(initialButtonState).")
        try tap(shelfButtonLabel, timeout: 30)
        try require(wait(timeout: 30) { (shelfButtonLabel.value as? String) == "in-bookshelf" }, "The network book could not be added to the bookshelf precondition. label=\(shelfButtonLabel.label) value=\(shelfButtonLabel.value ?? "nil")")
        let initialButtonLabel = shelfButtonLabel.label
        try tap(identifier: "book.detail.close", timeout: 30)
        // Avoid querying the just-dismissed sheet's button: iOS 15 can emit a
        // malformed automation snapshot during that transition. A successful
        // tab activation is the real user-facing close/return confirmation.
        try tap(app.tabBars.buttons["书架"], timeout: 90)
        try require(book.waitForExistence(timeout: 60), "The network book is still missing after the independent precondition flow. detail initial=\(initialButtonState), detail final=\(initialButtonLabel).")
    }

    private func ensureFixtureSourceImported() throws {
        try openSourceManagement()
        let sourceSwitch = element(identifier: "source.enabled." + sourceName)
        if !sourceSwitch.exists {
            try tap(identifier: "sources.addMenu")
            try tap(identifier: "sources.import.url")
            let field = app.textFields["import.url.field"]
            try tap(field)
            field.typeText(fixtureBase.appendingPathComponent("sources.json").absoluteString)
            let submit = element(identifier: "import.url.submit")
            try require(wait(timeout: 15) { submit.isEnabled }, "The URL import confirmation stayed disabled while establishing the network-book precondition.")
            try tap(submit)
            try require(wait(timeout: 180) { !submit.exists }, "The URL importer did not dismiss while establishing the network-book precondition.")
            try require(sourceSwitch.waitForExistence(timeout: 30), "The fixture source did not appear while establishing the network-book precondition.")
        }
    }

    private func importAndSelectLoopbackTTSSource() throws {
        try require(app.navigationBars["朗读管理"].waitForExistence(timeout: 30), "TTS source management did not open.")
        if !element(identifier: "tts.source.UI Loopback TTS").exists {
            try tap(identifier: "tts.sources.addMenu")
            try tap(identifier: "tts.sources.import.url")
            try require(app.navigationBars["网络导入"].waitForExistence(timeout: 30), "The TTS network import sheet did not open.")
            let url = app.textFields["tts.import.url"]
            try tap(url)
            url.typeText(fixtureBase.appendingPathComponent("tts-source.json").absoluteString)
            try tapEnabled(identifier: "tts.import.submit")
        }
        // XCTestElement is a typed, lazily evaluated query. Before import the
        // row query resolves as Other on iOS 15; after insertion SwiftUI
        // exposes it as a Button. Resolve again instead of retaining the stale
        // pre-import query (which can never find the new row).
        try require(wait(timeout: 60) { self.element(identifier: "tts.source.UI Loopback TTS").exists }, "The loopback HTTP TTS source was not imported.")
        // Construct the picker query only after the source row exists; SwiftUI
        // inserts this Picker lazily with the non-empty source-list section.
        let selection = element(identifier: "tts.source.selection")
        try require(selection.waitForExistence(timeout: 30), "The TTS current-source picker is missing.")
        let currentLabel = (selection.label + " " + (selection.value as? String ?? "")).lowercased()
        if !currentLabel.contains("ui loopback tts") {
            let sourceChoice = element(identifier: "tts.source.UI Loopback TTS")
            try tap(sourceChoice)
            let sourceRow = element(identifier: "tts.source.UI Loopback TTS")
            if !wait(timeout: 10) { (sourceRow.value as? String) == "selected" } {
                // iOS 15 occasionally dispatches the List row tap without
                // refreshing its selection value. Use the same visible
                // current-source Picker as the production fallback, then
                // re-observe the real row after its state mutation.
                // The Picker's identifier is duplicated on its label and
                // control in the iOS 15 AX tree. `element(...)` resolves the
                // Button above, so this tap opens the menu rather than tapping
                // the separate StaticText label.
                try tap(selection)
                // Menu options have the exact source name; the source-list
                // Button also includes its type and URL in its AX label. The
                // exact Button match therefore targets the menu, not that row.
                let pickerChoice = app.buttons.matching(
                    NSPredicate(format: "label == %@", "UI Loopback TTS")
                ).firstMatch
                try require(wait(timeout: 10) {
                    pickerChoice.exists && pickerChoice.isHittable
                        && pickerChoice.isEnabled && !pickerChoice.frame.isEmpty
                }, "The current-source Picker did not open a hittable UI Loopback TTS menu option.")
                try tap(pickerChoice, timeout: 15)
            }
        }
        try require(wait(timeout: 15) {
            (self.element(identifier: "tts.source.UI Loopback TTS").value as? String) == "selected"
        }, "The loopback HTTP TTS source was not selected through the visible UI controls.")
    }

    private func openTtsSourceManagement() throws {
        try tap(app.tabBars.buttons["设置"], timeout: 90)
        if !app.navigationBars["设置"].waitForExistence(timeout: 1) {
            try tap(app.navigationBars.buttons.element(boundBy: 0), timeout: 30)
        }
        try require(app.navigationBars["设置"].waitForExistence(timeout: 30), "Settings root did not open from its preserved navigation stack.")
        try tap(identifier: "settings.ttsSources")
        try require(app.navigationBars["朗读管理"].waitForExistence(timeout: 30), "TTS source management did not open.")
    }

    private func tapSearchResult(_ title: String) throws {
        let result = element(identifier: "search.result." + title)
        let visibleTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
        try require(wait(timeout: 120) {
            (result.exists && !result.frame.isEmpty) || (visibleTitle.exists && !visibleTitle.frame.isEmpty)
        }, "Search result \(title) did not render in the result list.")
        // On legacy iOS the SwiftUI Button may be surfaced as `Other`. The
        // generic helper taps its real hit-target coordinate when needed; this
        // route has already reached /book and opened detail on the simulator.
        if result.exists && !result.frame.isEmpty {
            try tap(result, timeout: 15)
        } else {
            visibleTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        // On iOS 15 a SwiftUI Button's static-text descendant can receive the
        // first synthesized tap without invoking the card action. Re-observe
        // the real detail control and retry the same visible card coordinate
        // once before declaring the search-to-detail journey broken.
        let detailTitle = app.staticTexts["作品详情"]
        if !detailTitle.waitForExistence(timeout: 12), visibleTitle.exists && !visibleTitle.frame.isEmpty {
            visibleTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        try require(detailTitle.waitForExistence(timeout: 90), "Search result \(title) did not open the real book detail view.")
    }

    private func tapBookshelfBook(_ title: String, readerIdentifier: String) throws {
        let book = element(identifier: "bookshelf.book." + title)
        try require(book.waitForExistence(timeout: 60), "Bookshelf book did not render: \(title).")
        try tap(book, timeout: 30)
        if element(identifier: readerIdentifier).waitForExistence(timeout: 12) { return }
        // On iOS 15 the identifier may be propagated to a StaticText child of
        // an onTapGesture card. Re-dispatch at that visible card coordinate so
        // the parent gesture, not just the child accessibility node, receives
        // the real user tap.
        if !book.frame.isEmpty {
            book.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        try require(element(identifier: readerIdentifier).waitForExistence(timeout: 60), "Bookshelf book did not open its reader: \(title).")
    }

    private func assertImportFinished(submitIdentifier: String) throws {
        let submit = element(identifier: submitIdentifier)
        try require(wait(timeout: 180) { !submit.exists && self.element(identifier: "sources.addMenu").exists }, "Import did not succeed and dismiss its real sheet.")
        try assertOneFixtureSource()
    }

    private func assertOneFixtureSource() throws {
        let sources = app.staticTexts.matching(NSPredicate(format: "label == %@", sourceName))
        try require(sources.firstMatch.waitForExistence(timeout: 30), "Imported source \(sourceName) is not displayed.")
        try require(sources.count == 1, "Expected one fixture source after an idempotent import, found \(sources.count).")
    }

    private func dismissReader() throws {
        // The page-curl controller only recognizes swipe-up dismissal when it
        // starts in the lower quarter of the screen. A generic app.swipeUp()
        // begins near the center and is intentionally rejected by that gate.
        let surface = element(identifier: "reader.surface")
        try require(surface.waitForExistence(timeout: 30), "The reader surface disappeared before dismissal.")
        // The page-curl recognizer deliberately rejects its upward dismissal
        // while the reader menu is showing. Tests often close a bookmark sheet
        // without also hiding that menu, so go straight to the visible Back
        // button instead of waiting on a gesture that cannot be recognized.
        let menuIsOpen = element(identifier: "reader.test.addBookmark").exists
        var dismissedBySwipe = false
        if !menuIsOpen {
            let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.91))
            let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: XCUIGestureVelocity.fast, thenHoldForDuration: 0.1)
            dismissedBySwipe = wait(timeout: 10) { !self.element(identifier: "reader.surface").exists }
        }
        if !dismissedBySwipe {
            // Legacy simulator swipe injection can miss the production gesture
            // recognizer. Fall back only to the reader's actual visible Close
            // control; do not terminate/relaunch here, because that would mask a
            // broken user-visible exit path.
            try showReaderMenu(identifier: "reader.test.showMenu")
            try tap(identifier: "reader.dismiss", timeout: 30)
            try require(wait(timeout: 30) { !self.element(identifier: "reader.surface").exists }, "The reader did not close after tapping its visible Back control.")
        }
        try require(app.tabBars.firstMatch.waitForExistence(timeout: 30), "The main tabs did not reappear after exiting the reader.")
    }

    private func showReaderMenu(
        identifier: String = "reader.test.showMenu",
        visibleIdentifier: String = "reader.test.addBookmark",
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        if element(identifier: visibleIdentifier).exists { return }
        try tap(element(identifier: identifier), timeout: 30)
        try require(wait(timeout: 20) {
            self.element(identifier: visibleIdentifier).exists
        }, "The reader test menu trigger did not expose the toolbar.", file: file, line: line)
    }

    private func revealSettingsRow(_ identifier: String) throws {
        let settingsList = app.tables.firstMatch
        for _ in 0..<8 {
            let row = element(identifier: identifier)
            if row.exists && row.isHittable { return }

            // SwiftUI List on iOS 15 may not publish a far-off row in the AX
            // tree until scrolling brings it into the visible/materialized area.
            if settingsList.exists && settingsList.isHittable {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }

        let row = element(identifier: identifier)
        try require(row.exists && row.isHittable, "Settings row did not become visible after bounded scrolling: \(identifier).")
    }

    private func turnForwardUntilVisible(_ marker: String, maximumTurns: Int) throws {
        let surface = element(identifier: "reader.surface")
        try require(surface.waitForExistence(timeout: 30), "The reader surface disappeared before turning pages.")
        for _ in 0..<maximumTurns {
            if hasVisibleWebText(marker) { return }
            // A real leftward swipe invokes the reader's normal next-page
            // gesture. The fixture is short enough to reach chapter two quickly.
            surface.swipeLeft()
        }
        try require(wait(timeout: 30) { self.hasVisibleWebText(marker) }, "Repeated page-turn taps did not show \(marker).")
    }

    private func hasVisibleWebText(_ marker: String) -> Bool {
        // An iOS 15 WKWebView container need not itself be hittable even when
        // its body text is visible. Inspect the text nodes, not the container.
        let text = app.webViews
            .descendants(matching: .staticText)
            .matching(NSPredicate(format: "label CONTAINS %@", marker))
            .firstMatch
        if text.exists && text.isHittable && !text.frame.isEmpty {
            return true
        }
        // Legacy WebKit can omit visible body nodes from its AX tree entirely.
        // OCR only the actual on-screen pixels, never reader.test.chapterMarker
        // or view-model text. Hidden/preloaded chapters cannot satisfy this.
        return autoreleasepool {
            let screenshot = XCUIScreen.main.screenshot()
            guard let image = screenshot.image.cgImage else { return false }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                let normalize: (String) -> String = {
                    $0.uppercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
                }
                guard normalize(recognized).contains(normalize(marker)) else { return false }
                let pixels = XCTAttachment(screenshot: screenshot)
                pixels.name = "rendered-pixels-" + marker
                pixels.lifetime = .keepAlways
                add(pixels)
                let text = XCTAttachment(string: recognized)
                text.name = "rendered-ocr-" + marker
                text.lifetime = .keepAlways
                add(text)
                return true
            } catch {
                NSLog("Reader screenshot OCR failed: %@", String(describing: error))
                return false
            }
        }
    }

    private func assertVisibleWebText(_ marker: String) throws {
        try require(wait(timeout: 120) { self.hasVisibleWebText(marker) }, "No visible actual WKWebView text contained \(marker).")
    }

    private func element(identifier: String) -> XCUIElement {
        // Prefer a typed query: app.descendants(.any) forces a complete AX
        // snapshot and can monopolize the legacy simulator's main run loop.
        if identifier == "reader.surface" || identifier == "localPDF.reader.root" {
            return app.otherElements.matching(identifier: identifier).firstMatch
        }
        if identifier == "reader.test.chapterMarker" {
            return app.otherElements.matching(identifier: identifier).firstMatch
        }
        if identifier == "reader.settings.categories" {
            return app.segmentedControls.matching(identifier: identifier).firstMatch
        }
        if identifier == "tts.source.selection" {
            // iOS 15 exports both the Picker label and the interactive Picker
            // with this ID. Keep the typed Button query so `.firstMatch`
            // cannot resolve the adjacent StaticText label.
            return app.buttons.matching(identifier: identifier).firstMatch
        }
        if identifier.hasPrefix("source.enabled.") || identifier == "reader.settings.dismissSwipe" {
            return app.switches.matching(identifier: identifier).firstMatch
        }
        if identifier == "localBook.import.title" || identifier == "localBook.import.author"
            || identifier == "explore.site.name" || identifier == "explore.site.url"
            || identifier == "import.url.field" {
            return app.textFields.matching(identifier: identifier).firstMatch
        }
        if identifier.hasPrefix("reader.raster.") {
            return app.images.matching(identifier: identifier).firstMatch
        }
        if identifier.hasPrefix("bookshelf.book.") {
            // SwiftUI row identifiers on iOS 15 are propagated to the child
            // StaticText while the enclosing Button/Cell has no identifier.
            // Keep this query typed even when it is initially absent: callers
            // may hold it across the real add-to-shelf mutation.
            return app.staticTexts.matching(identifier: identifier).firstMatch
        }
        let button = app.buttons.matching(identifier: identifier).firstMatch
        if button.exists { return button }
        return app.otherElements.matching(identifier: identifier).firstMatch
    }

    private func tap(identifier: String, timeout: TimeInterval = 90) throws {
        try tap(element(identifier: identifier), timeout: timeout)
    }

    private func tapEnabled(identifier: String, timeout: TimeInterval = 90) throws {
        let target = element(identifier: identifier)
        try require(wait(timeout: timeout) { target.exists && target.isEnabled }, "Element did not become enabled: \(target).")
        try tap(target, timeout: 15)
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
        // Simulator screenshots can time out while the legacy WKWebView is
        // paginating; retain a lightweight named milestone instead of making
        // screenshot capture part of the pass/fail path.
        let milestone = XCTAttachment(string: "UI flow checkpoint: \(name)")
        milestone.name = name
        milestone.lifetime = .keepAlways
        add(milestone)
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
            "enabledExplore": true,
            "searchUrl": "/search?q={{key}}&p={{page}}",
            "exploreUrl": "@js:JSON.stringify([{title:'UI category',url:'/search?q=Leaflow%20smoke%20book&p=1'}])",
            "ruleSearch": ["bookList": ".book-item", "name": "a.title@text", "author": ".author@text", "bookUrl": "a.title@href"],
            "ruleExplore": ["bookList": ".book-item", "name": "a.title@text", "author": ".author@text", "bookUrl": "a.title@href"],
            "ruleBookInfo": ["name": "h1@text", "author": ".meta-author@text", "tocUrl": "a.toc@href"],
            "ruleToc": ["chapterList": "#chapters li a", "chapterName": "text", "chapterUrl": "href"],
            "ruleContent": ["content": "#article@html@js:result.replace('AD_BANNER', '')"]
        ]
        let data = try JSONSerialization.data(withJSONObject: [source], options: [.sortedKeys])
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }
}
