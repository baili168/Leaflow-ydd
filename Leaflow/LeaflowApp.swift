//
//  LeaflowApp.swift
//  Leaflow
//
//

import SwiftUI

enum AppInfo {
    static var marketingVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

    static var buildNumber: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    static var displayVersion: String {
        "\(marketingVersion) (\(buildNumber))"
    }

}

enum AppRuntime {
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

enum AppDebugConfiguration {
    enum LogPreset {
        case development
        case sourceParsing
        case production
        case quiet
    }

    #if DEBUG
    static let logPreset: LogPreset = .development
    /// 配置规则详细调试（会打开 AnalyzeRule.debugMode，对规则执行链路更啰嗦）
    static let enableSourceRuleDebug = true

    /// SourceParser 内存调试（[SourceParserMemDebug] / [MEM-TRACE]）
    static let enableSourceParserMemoryLogs = false

    static func apply() {
        switch logPreset {
        case .development:
            Logger.enableDevMode()
        case .sourceParsing:
            Logger.enableSourceParsingMode()
        case .production:
            Logger.enableProdMode()
        case .quiet:
            Logger.enableQuietMode()
        }

        Logger.sourceParserMemoryLogsEnabled = enableSourceParserMemoryLogs
    }
    #else
    static func apply() {
        Logger.enableQuietMode()
        Logger.sourceParserMemoryLogsEnabled = false
    }
    #endif
}

#if targetEnvironment(simulator)
nonisolated enum LaunchProbe {
    static func record(_ stage: String) {
        NSLog("LeaflowSmoke %@", stage)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("leaflow-" + stage)
        try? Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: url, options: .atomic)
    }
}
#endif

@main
struct LeaflowApp: App {
    init() {
        #if targetEnvironment(simulator)
        LaunchProbe.record("init")
        #endif
        // 统一调试入口：在这里集中控制日志预设、配置规则调试、SourceParser 内存调试
        AppDebugConfiguration.apply()

        JSBridgeDeviceIdentifier.prepare()
        guard !AppRuntime.isRunningUnitTests else {
            return
        }

        Task(priority: .utility) {
            await BlockingIOExecutor.run {
                CopiedFileImportService.shared.removeAbandonedCopies()
            }
        }

        // 注册用户导入的自定义字体（必须在 AppThemeManager 初始化之前，否则 UIFont(name:) 找不到字体）
        CustomFontService.shared.registerAllFonts()
        
        // 提前在主线程初始化 @MainActor 单例，防止后台线程先触发 dispatch_once 导致死锁
        // 所有在 body 中通过 .environment() 注入的单例都需要在此预初始化
        let initialThreadCount = ReadingSettings.shared.threadCount
        _ = AppDatabase.shared
        _ = LegadoStateStore.shared
        _ = SourceService.shared
        _ = BookService.shared
        _ = LocalBookService.shared
        _ = ReplaceRuleService.shared
        _ = HttpTtsSourceRepository.shared
        _ = McpServerManager.shared
        _ = BookmarkService.shared
        _ = ChapterCacheService.shared
        _ = AppErrorPresenter.shared
        _ = ReadingStatisticsService.shared
        _ = AppThemeManager.shared
        #if targetEnvironment(simulator)
        LaunchProbe.record("services")
        #endif

        // 通过 controlQueue 异步预热 LegadoCoreEngine 并同步线程数，避免阻塞主线程或占用全局 GCD 线程
        LegadoIO.setThreadCount(initialThreadCount)
        Task(priority: .userInitiated) {
            await LegadoCoreEngineRuntime.ensureBooted()
            #if targetEnvironment(simulator)
            await SimulatorRuleSmoke.runIfRequested()
            #endif
        }
        
        Task { @MainActor in
            GlobalSourceVerificationPresenter.shared.isEnabled = true
            SourceVerificationCoordinator.shared.registerPresenter(GlobalSourceVerificationPresenter.shared)
            McpServerManager.shared.startIfEnabledOnLaunch()
        }

        // 监听内存警告，及时释放缓存
        setupMemoryWarningObserver()
        setupPersistenceFlushObservers()
        
        // 统一交给主题管理器配置 TabBar，避免启动时覆盖“隐藏标签文字”等主题设置。
        AppThemeManager.shared.applyUIKitAppearance()
    }
    
    var body: some Scene {
        WindowGroup {
            if AppRuntime.isRunningUnitTests {
                Color.clear
            } else {
                ZStack {
                    MainTabView()
                        .modifier(GlobalJSToastModifier())
                        .environmentObject(SourceService.shared)
                        .environmentObject(BookService.shared)
                        .environmentObject(LocalBookService.shared)
                        .environmentObject(ReadingSettings.shared)
                        .environmentObject(ChapterCacheService.shared)
                        .environmentObject(AppErrorPresenter.shared)
                        .environmentObject(ReadingStatisticsService.shared)
                        .onOpenURL { url in
                            handleOpenURL(url)
                        }

                    // 主题启动图（开屏图）：仅冷启动显示一次，自管显示/淡出
                    SplashOverlayView()
                }
                .systemAppearanceMonitor()
            }
        }
    }
    
    /// 处理外部打开的文件（配置 / 朗读源 / 替换规则 / 主题）或 URL Scheme 导入
    @MainActor
    private func handleOpenURL(_ url: URL) {
        // MARK: - URL Scheme 导入（网页点击链接触发）
        // 支持格式：
        //   leaflow://import?src=<encoded_url>
        //   qireader://import?src=<encoded_url>（兼容旧链接）
        //   yuedu://booksource/importonline?src=<encoded_url>
        //   yuedu://rsssource/importonline?src=<encoded_url>
        //   yuedu://replaceRule/importonline?src=<encoded_url>
        //   yuedu://importonline?src=<encoded_url>
        if SourceBrowserURLRouting.shouldOpenInHostApp(url) {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let srcParam = components.queryItems?.first(where: { $0.name == "src" })?.value,
                  let srcURL = URL(string: srcParam) else {
                AppErrorPresenter.shared.error("链接格式不正确，缺少 src 参数")
                return
            }
            AppErrorPresenter.shared.show("正在从网络导入...")
            Task {
                if let result = await SmartImportService.smartImportFromURL(srcURL) {
                    if result.isSuccess {
                        AppErrorPresenter.shared.success(result.message)
                    } else {
                        AppErrorPresenter.shared.error(result.message)
                    }
                } else {
                    AppErrorPresenter.shared.error("无法识别的 JSON 格式")
                }
            }
            return
        }
        
        guard url.isFileURL else { return }
        Task {
            do {
                let files = try await BlockingIOExecutor.run {
                    try CopiedFileImportService.shared.copyFiles([url])
                }
                guard let file = files.first else { return }
                handleCopiedFile(file)
            } catch {
                AppErrorPresenter.shared.error("文件复制失败：\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func handleCopiedFile(_ file: CopiedImportFile) {
        let url = file.url
        defer { withExtendedLifetime(file) {} }

        // MARK: - 本地书文件导入
        if ["txt", "epub", "pdf"].contains(url.pathExtension.lowercased()) {
            LocalBookService.shared.pendingExternalImportFile = file
            return
        }

        // MARK: - 文件导入
        // 处理 .styles 章节标题样式文件
        if url.pathExtension.lowercased() == "styles" {
            do {
                let result = try ChapterTitleStyleFileService.importFile(from: url)
                AppErrorPresenter.shared.success(chapterTitleStyleImportMessage(result))
            } catch {
                AppErrorPresenter.shared.error(".styles 导入失败：\(error.localizedDescription)")
            }
            return
        }
        
        // 处理 .qihighlight 正则高亮规则文件
        if url.pathExtension.lowercased() == "qihighlight" {
            do {
                // 从外部打开的文件没有确认环节：含脚本的条目导入为未启用。
                let result = try HighlightRuleFileService.importFile(from: url, enableScripts: false)
                AppErrorPresenter.shared.success(HighlightRuleFileService.importMessage(result))
            } catch {
                AppErrorPresenter.shared.error(".qihighlight 导入失败：\(error.localizedDescription)")
            }
            return
        }

        // 处理 .qitheme 主题文件
        if url.pathExtension.lowercased() == "qitheme" {
            do {
                let imported = try AppThemeManager.shared.importTheme(from: url)
                AppThemeManager.shared.applyTheme(imported)
                AppErrorPresenter.shared.success("主题「\(imported.name)」导入成功")
            } catch {
                AppErrorPresenter.shared.error("主题导入失败：\(error.localizedDescription)")
            }
            return
        }

        // 处理 .red 主题文件（Red App）
        if url.pathExtension.lowercased() == "red" {
            do {
                let imported = try AppThemeManager.shared.importTheme(from: url)
                AppThemeManager.shared.applyTheme(imported)
                AppErrorPresenter.shared.success("主题「\(imported.name)」导入成功")
            } catch {
                AppErrorPresenter.shared.error("主题导入失败：\(error.localizedDescription)")
            }
            return
        }

        // 处理字体文件（.ttf / .otf / .ttc）
        let fontExtensions = ["ttf", "otf", "ttc"]
        if fontExtensions.contains(url.pathExtension.lowercased()) {
            let result = CustomFontService.shared.importFont(from: url)
            switch result {
            case .success(let info):
                AppErrorPresenter.shared.success("字体「\(info.displayName)」导入成功")
            case .failure(let error):
                switch error {
                case .alreadyImported:
                    AppErrorPresenter.shared.warning("该字体已导入")
                case .invalidFont:
                    AppErrorPresenter.shared.error("无法识别字体文件")
                case .copyFailed, .registerFailed:
                    AppErrorPresenter.shared.error("字体导入失败：\(error.localizedDescription)")
                }
            }
            return
        }

        // 处理 .qipreset 阅读预设文件
        if url.pathExtension.lowercased() == "qipreset" {
            do {
                let imported = try ThemeManager.shared.importPreset(from: url)
                ThemeManager.shared.applyTheme(imported)
                AppErrorPresenter.shared.success("阅读预设「\(imported.name)」导入成功")
            } catch {
                AppErrorPresenter.shared.error("阅读预设导入失败：\(error.localizedDescription)")
            }
            return
        }
        
        // 处理 .qibackup 备份文件
        if url.pathExtension.lowercased() == "qibackup" {
            AppErrorPresenter.shared.show("正在恢复备份...")
            Task {
                defer { withExtendedLifetime(file) {} }
                do {
                    let result = try await BackupService.shared.restoreBackup(from: url)
                    AppErrorPresenter.shared.success("\(result.message)，已立即生效")
                } catch {
                    AppErrorPresenter.shared.error("备份恢复失败：\(error.localizedDescription)")
                }
            }
            return
        }
        
        // 后台读取外部 JSON 文件，再智能识别类型并导入
        Task {
            defer { withExtendedLifetime(file) {} }
            let jsonString: String? = await BlockingIOExecutor.run {
                guard let data = try? Data(contentsOf: url) else { return nil }
                return String(data: data, encoding: .utf8)
            }
            guard let jsonString else {
                AppErrorPresenter.shared.error("无法读取文件")
                return
            }
            if let result = await SmartImportService.smartImport(from: jsonString) {
                if result.isSuccess {
                    AppErrorPresenter.shared.success(result.message)
                } else {
                    AppErrorPresenter.shared.error(result.message)
                }
            } else {
                AppErrorPresenter.shared.error("无法识别的 JSON 格式")
            }
        }
    }

    private func chapterTitleStyleImportMessage(_ result: ChapterTitleStyleImportSummary) -> String {
        if result.importedCount == 1, let name = result.primaryName {
            return "章节标题样式「\(name)」已导入到我的预设"
        }
        return "已导入 \(result.importedCount) 个章节标题样式到我的预设"
    }
    
    /// 注册内存警告监听，在系统内存压力下释放可重建的缓存
    private func setupMemoryWarningObserver() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            Logger.warning("收到系统内存警告，开始释放缓存", module: .general)
            Logger.warning(
                SourceParserMemoryDebug.compose(
                    component: "LeaflowApp",
                    event: "memoryWarning.begin",
                    extraParts: ["triggersParserCleanup=1"]
                ),
                module: .general
            )
            
            // 1. 清空 WebView 池与 DataStore 内存句柄（每个 WKWebView ~30-50MB）
            Task { @MainActor in
                WebViewPool.shared.drain()
                WebViewDataStoreRegistry.trimMemoryCache()
            }
            
            // 2. 清空 URLSession/URLCache/JVM 内存缓存
            PlatformHTTP.clearIdleRuntimeCaches()
            
            // 3. 图片内存缓存（NSCache 本身会自动清理，但主动触发更快）
            ImageCacheService.shared.trimMemoryCache()
            
            // 4. 漫画图片与听书音频内存缓存
            MangaImageCacheService.shared.trimMemoryCache()
            Task { @MainActor in
                HttpTtsAudioCache.shared.trimMemoryCache()
            }

            SourceParserMemoryReclaimer.relieveAllocator(reason: "app.memoryWarning.afterImageTrim")
            
            Logger.warning("内存缓存释放完成", module: .general)
            Logger.warning(
                SourceParserMemoryDebug.compose(
                    component: "LeaflowApp",
                    event: "memoryWarning.end",
                    extraParts: ["triggersParserCleanup=1"]
                ),
                module: .general
            )
        }
    }

    /// App 进入非活跃/后台前同步落盘防抖保存，避免系统快速挂起或用户强杀时丢失整批设置变更。
    private func setupPersistenceFlushObservers() {
        let flush: @MainActor () -> Void = {
            ReadingSettings.shared.flushPendingSave()
            AppThemeManager.shared.flushPendingSave()
            UserDefaults.standard.synchronize()
        }
        let suspendScreenAwake: @MainActor () -> Void = {
            ReadingSettings.shared.suspendScreenAwakeSettingForInactiveApp()
        }
        let refreshScreenAwake: @MainActor () -> Void = {
            ReadingSettings.shared.refreshScreenAwakeSettingForActiveApp()
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            // 通知在主队列投递，同步落盘——避免用 Task 延迟到下一个 runloop，
            // 否则 App 在 Task 执行前被挂起/强杀时，防抖中的设置写入会丢失
            MainActor.assumeIsolated {
                flush()
                suspendScreenAwake()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            let checkpointLease: BackgroundTaskLease = MainActor.assumeIsolated {
                // 1. 确定性顺序：先让活跃阅读器同步将最新进度入队，再落盘防抖设置并开启后台租约
                AppLifecycleCoordinator.shared.runBeforeBackgroundHooks()
                flush()
                suspendScreenAwake()
                return BackgroundTaskLease.begin(name: "Leaflow-SQLiteMaintenance")
            }
            Task(priority: .utility) {
                defer { checkpointLease.end() }
                // 2. 在专属 BlockingIOExecutor 上排空并 checkpoint 三个 SQLite WAL 库
                await BlockingIOExecutor.run {
                    LegadoStateStore.shared.performBackgroundMaintenance()
                    AppDatabase.shared.flushAndCheckpoint(truncate: false)
                    ChapterCacheDatabase.shared.flushAndCheckpoint(truncate: false)
                }
                // 3. 刷盘完成后再按策略触发自动备份，确保最新阅读进度被包含
                await MainActor.run {
                    AutoBackupCoordinator.triggerIfDue()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { JSBridgeDeviceIdentifier.prepare() }
            Task { @MainActor in refreshScreenAwake() }
        }
    }
}
