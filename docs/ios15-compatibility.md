# iOS 15 兼容改造

当前代码的最低部署目标为 iOS 15.0。向 `ci/ios15-device` 分支推送时，GitHub Actions 先用真机 SDK 检查 Swift 源码，再构建 arm64 引擎和未签名 IPA。每次运行的日志和成功构建的 IPA 在 Actions 页面保留 7 天。安装前需要签名，iOS 15 真机运行情况需单独验证。

> **Build 10 用户操作流程未通过验收，勿继续使用。** 用户在 iOS 15.3.1 反馈“点击阅读闪退”和“导入书源闪退”。针对已定位的两个崩溃点已有修复；真实 iOS 15.2 x86_64 模拟器的完整 UI 回归已通过（见运行 50323687927）。交付的 Build 11 是 ARM64 未签名设备包，仍需重新签名；iOS 15.3.1 ARM64 真机安装和运行尚未验证，不应宣称真机已验收。


## 导入与阅读流程回归（iOS 15.2 模拟器通过，ARM64 真机待验）

新增独立 `LeaflowUIFlow` XCUITest scheme，使用真实 UI 操作，不直接调用应用服务、不写入应用数据库、不预填书源和书架。首轮基线保留 Build 10 的业务逻辑，只增加 accessibility 标识及测试工程：

1. 设置 → 配置 → URL 导入 → 输入本机书源 URL → 点击导入，验证列表中出现书源。
2. 搜索 → 选择已导入的单源 → 输入书名 → 结果详情 → 加入书架 → 点击开始阅读。
3. 断言实际可见 WKWebView 正文中的第一章哨兵文本，点击下一章，断言第二章正文；不以 HTTP 200 或加载提示代替渲染成功。
4. 退出阅读器 → 书架 → 进入后台并终止 → 重新启动 → 从书架打开，验证第二章恢复。
5. 另一个测试通过文本编辑器输入 JSON、点击导入，再重启验证源和分组持久化。

构建检查发现 UI 测试 bundle 与 Runner 可执行文件声明的最低系统版本不高于 iOS 15.2；这不等于它们或其依赖已在该系统上成功加载。首次检查只发现两个非 Fat Mach-O，未覆盖 Xcode 通过符号链接嵌入的 XCTest frameworks；工作副本已改为遍历 framework links、切片检查 x86_64 Fat Mach-O。之前日志也只收集了应用进程，工作副本已扩大到 XCTest Runner、xctestd 与 testmanagerd。这些检查需后续一次干净 UI build 的 artifact 确认生效，仍不能绕过运行时通过条件。

首轮 [49985481605](https://github.com/baili168/Leaflow-ydd/actions/runs/49985481605) 已在 iOS 15.2 实际点到 URL 导入按钮，并复现 PID 41390 的空 PC 崩溃；该测试未能进入阅读器，另一个小型文本导入/重启测试通过。现场 IPS 指向 `SmartImportService.urlDataLoaderStorage` 的一次初始化和 `LockedState<@Sendable (String) async throws -> Data>` 的类型信息访问器，且测试服务没有收到 `/sources.json`：请求还没开始，并非 JSON 数值或 HTTP 错误。该泛型闭包类型需要的 `swift_getExtendedFunctionTypeMetadata` 为弱链接，旧运行时缺失；现用具体的加锁下载器类型保存同一闭包，避免这次泛型类型信息求值，不改变网络行为。修复后的真实 UI 结果仍待确认。

在同一首轮 XCTest 中，独立文本导入用例确实通过了真实编辑器输入、导入以及重启后源分组可见的断言；这只覆盖**文本导入**，不能证明 URL 导入、阅读器或整套流程成功。

包含上述下载器修复的 [49993391138](https://github.com/baili168/Leaflow-ydd/actions/runs/49993391138) 的两个 UI run attempt 都没有执行应用用例：XCTest 报告 `The test runner hung before establishing connection.`、0 passed；两份保留的 hang spindump 都显示 runner 单线程挂在 `_dyld_start`，fixture 只有 `/health`、没有书源 URL 请求。故此记录不支持 URL 修复成功或失败，也没有进入阅读器；也不是应用崩溃栈的证据。

首轮还发现旧 `SIMCTL_CHILD_LEAFLOW_SMOKE_BASE` 在模拟器启动前被继承，日志中出现了额外的接口自测，属于测试隔离缺陷。UI 模式从模拟器启动前即不设置该变量，并在测试应用 launchEnvironment 显式置空；UI XCTest 通过还要求 fixture 记录到真实界面所需路由（URL 导入、搜索、书籍、目录及两章正文），避免只靠旧 API smoke 误报。framework-symlink 依赖检查和 XCTest runner 日志也已纳入提交 `709f9b4`。

另外，宽松书源数值解码的 `Double → Int/Int64` 越界转换会直接触发 Swift trap，不会被 JSON 解码的 `try?` 捕获。Build 11 将浮点数检查为有限值，再用 `.rounded(.towardZero)` 与 `Int(exactly:)` / `Int64(exactly:)` 保留向零截断语义且拒绝越界转换。MacOS runner 直接编译生产 `BookSource.swift`；**40 项** Foundation Host case 已全部通过，包含默认值、合法整数字符串、Int64 极值、小数向零截断，以及 5 个实际数值字段上的 ±2^63、Double 舍入边界和 ±1e100 越界值。这是数据模型/JSON 解码测试，不是 iOS UI 回归，亦未证明用户实际源 JSON 含溢出值；它与首轮 URL 请求发起前的函数元数据崩溃是两个独立问题。

Build 11 [50007485066](https://github.com/baili168/Leaflow-ydd/actions/runs/50007485066) 的 UI runner/framework 扫描找到 **10 个**实际嵌入的 x86_64 Mach-O，最低部署版本为 iOS 13 或 15，因而均不晚于 iOS 15.2。这排除了“已检查的某个 runner framework 最低版本高于 15.2”，但不能解释 runner 为什么未连接。iOS 15.2 `.xcresult` 汇总仍是 0 通过、0 已执行；设备日志显示 `testmanagerd` 建立 IDE 控制会话、等待 runner session 配对，最终只生成 `LeaflowUITests-Runner` 挂在 `_dyld_start` 的 spindump。iOS 18.5 对照则建立了测试 session、真的操作 URL 导入与搜索/详情，并 GET 到 `/chapter/1`，但等待 WebKit 正文 sentinel 的测试 case 用尽其 5 分钟时间上限；没有 `/chapter/2`，也没有 leaflow crash report。该失败不等于 reader SIGSEGV，不过也不能据它宣称阅读成功。新一轮将等待可见正文而非 ReaderContentSurface 容器的 Accessibility ID、延长 timeout 并保留两个 run 的 xcresult summaries/attachments。

已追加一次**仅为排查测试基础设施**的 iOS 18.5 UI Runner 对照：同一 iOS 18.5 App 启动、URL 导入、搜索、详情、加入书架均完成，随后真实 Read tap 时 chapter1 fixture HTTP 200，但 WKWebView 可访问 sentinel 检查一直未通过，chapter2 与重新启动未执行；`.xcresult` 未被旧 export step 输出为可读 summary，runner/ app 无 IPS。这个较新系统的对照说明导入修复后的 UI 可走到阅读器入口附近，却不能代替 15.2，也不能仅凭该测试失败确认 reader 崩溃。测试现改为不再将 ReaderContentSurface 的 Accessibility ID 当作打开证据，而要求实际 hittable WKWebView 正文哨兵；为免慢速 AX 查询用尽单个测试预算，也延长用例时间。诊断与实际阅读回归状态仍需新一轮 Xcode run 验证。

## 后续实际 UI 回归记录（2026-12-18）

- **旧运行时 reader SIGSEGV 已定位并修复。** [50314795075](https://github.com/baili168/Leaflow-ydd/actions/runs/50314795075) 的保留 IPS/HotSpot `hs_err_pid36614.log` 记录 iOS 15.2 simulator 上 Leaflow PID 36614 的 `SIGSEGV`，PC/地址为 `0x0`。IPS faulting main-thread 栈为 `swift_getTypeByMangledNodeImpl` → `_forEachField(of:options:body:)` → `ObservableObject<>.objectWillChange.getter` → `ReadAloudCoordinator.init` / 初始化 `ReadAloudCoordinator.shared`，发生在详情页点击“开始阅读”后；当时还没有 `/chapter/1` 请求。修复是在 `ReadAloudPreferences` 和 `ReadAloudCoordinator` 显式提供 `ObservableObjectPublisher`，避免 Combine 默认 publisher 对 `@Published` 属性执行反射枚举；保持现有 `@Published` 通知/协调器转发。提交 `bd8410e` 增加该修复与 UI 阶段日志；独立审阅确认 `@Published` 会向显式 publisher 发送变更。之后相同 iOS 15.2 全流程运行通过，未再产生该崩溃。

- **完整真实 UI 流程通过。** [50323687927](https://github.com/baili168/Leaflow-ydd/actions/runs/50323687927) 使用提交 `bd8410e`、真实 iOS **15.2 / 19C51、iPhone 13、x86_64 simulator**：`UIFlow-summary.json` 为 2 passed / 0 failed；fixture 真实界面请求 `/sources.json`、`/search`、两次 `/book`、两次 `/toc`、`/chapter/1` 与 `/chapter/2` 全部 HTTP 200。XCTest milestones 依次确认 URL 导入、搜索详情、加入书架、第一章和第二章 WebKit sentinel 可见、书架关闭/重新启动后第二章恢复，以及文本导入分组持久化。注意此测试中 reader 的 swipe dismiss 在旧模拟器被拒绝时，helper 采用前台终止 App 后重启，再从书架恢复；故它证明应用退出/重启后的读取进度恢复，但**不单独证明 swipe-to-dismiss 手势成功**。workflow 的 `startup` 与 `device` jobs 均成功。

- **Build 11 最终候选设备包（由上述全流程通过的同一提交构建）。** [设备构建 50323687927](https://github.com/baili168/Leaflow-ydd/actions/runs/50323687927) 产物 `Leaflow-unsigned.ipa` 已下载并复核：内部 IPA **66,769,172 字节**，SHA-256 `d81beb36669449c7a17ef54b19e720ad2db9d9779116088a2fdae0058ebaed4c`；版本 **3.0 / Build 11**，`MinimumOSVersion=15.0`。App 与 `LegadoCoreEngine` 均为 thin ARM64、iOS platform 2；检查未发现硬链接 `libswiftWebKit.dylib`，ZIP CRC 验证通过。未签名，安装前须按设备配置签名。

- [50057821824](https://github.com/baili168/Leaflow-ydd/actions/runs/50057821824) 的 iOS 18.5 XCTest 从真实 UI 完成 URL 导入、搜索、加入书架和进入阅读器；诊断日志确认 `/chapter/1`、`/chapter/2` 均为 HTTP 200，且 `SIMULATOR_CHAPTER_ONE` 实际显示在 WKWebView。随后测试在阅读器菜单可访问性查找/点击处失败；没有应用崩溃报告。这是可见章节渲染的部分证据，不是“下一章、退出、重启恢复”完整流程通过，也不是 iOS 15 验收。
- 为避开菜单点击，`50100465663` 与 `50114995893` 将回归改为实际翻页及上滑退出；两轮 iOS 18.5 对照均已发出两章请求并显示第一章，但上滑未开启时阅读器不能退出，测试仍失败。随后测试为其启动参数开启上滑退出。另将 fixture 正文规则简化为 `#article@html`，不再运行无关的行内 JavaScript 替换。
- [50128539110](https://github.com/baili168/Leaflow-ydd/actions/runs/50128539110) 与 [50144999398](https://github.com/baili168/Leaflow-ydd/actions/runs/50144999398) 的 iOS 18.5 对照在 URL 导入请求 `/sources.json` 后，导入 sheet 未按 UI 断言及时关闭；后者将等待时间加到 180 秒仍失败。随后增加了 fetch、解析、数据库写入、dismiss 阶段日志。
- [50253542214](https://github.com/baili168/Leaflow-ydd/actions/runs/50253542214) 的 iOS 18.5 对照将 URL 导入阶段日志跑全：真实点击触发 fetch，读取 538 bytes，SmartImport parse 成功，SourceService 写入完成，导入结果 success=true，并执行 dismiss；UI 也写入了 `url-import-completed` checkpoint。因此“URL 数据未取回/未解码/未持久化/未发起 dismiss”不再是这轮 sheet 留存的解释。用例随后在搜索结果详情的 `book.detail.addShelf` 可访问性快照查询超时，没到阅读步骤；fixture 只有 `/sources.json`。这是 UI/AX 查询超时，不是 URL 导入业务失败或应用崩溃，也不等于模拟器端重新启动后导入持久化整条流程已验收。
- [50157655702](https://github.com/baili168/Leaflow-ydd/actions/runs/50157655702) 的 iOS 15.2 runner 失败于 `Timed out while loading Accessibility`，仍未执行用例；这是 XCTest/Accessibility 初始化失败，非应用业务崩溃。
- [50128539110](https://github.com/baili168/Leaflow-ydd/actions/runs/50128539110) 的设备 job 成功产出 **Build 11** 未签名 ARM64 IPA（内部大小 66,760,519 字节，SHA-256 `9210e3c018bba03f6a7f971120af463abf4b627cd0f34909890a110edb0095e8`）。包内 App 和引擎均为 ARM64 / iOS platform 2，最低系统 15.0，未发现强制 `libswiftWebKit.dylib` 依赖。该包属于候选构建；虽然静态验包通过，但完整 UI 回归未通过、iOS 15.3.1 ARM64 真机未验证，**不得作为已验收修复包推荐**。
- [50189190085](https://github.com/baili168/Leaflow-ydd/actions/runs/50189190085) 的 iOS 18.5 对照确认两章正文都从 fixture 返回 HTTP 200，第一章 sentinel 在实际 WKWebView 可见；8 次 XCTest 翻页操作未能让第二章 sentinel 可见。证据将问题缩小至模拟器 UI 手势/分页推进，而不是 source 或章节 HTTP 取数；没有应用崩溃报告。改为显式快速水平拖动后，当前 iOS 15.2 runner 启动阶段却超时于加载 Accessibility，0 个用例执行，故拖动修复尚未被该模拟器验证。
- [50167049171](https://github.com/baili168/Leaflow-ydd/actions/runs/50167049171) 加入的 URL 导入阶段诊断在当前修订上未能运行：iOS 15.2 XCTest 再次于 Accessibility 初始化超时，0 个用例；没有新 `/sources.json` 记录，因此仍不能判断那几轮较新系统 URL sheet 未关闭的最后阶段。
- [50177981812](https://github.com/baili168/Leaflow-ydd/actions/runs/50177981812) 的 iOS 18.5 对照已到达第一章真实渲染及第二章加载链路，但章节下一页的 XCTest 操作仍未使第二章 sentinel 可见；无 app crash。随后替换为 iOS 15 page-curl 控制器所用的右侧点击翻页区域，并将 fixture content rule 简化为无 JS 的 HTML 抽取，以便隔离识别翻页推进与规则执行影响。
- [50200634043](https://github.com/baili168/Leaflow-ydd/actions/runs/50200634043) 最新 UI run 在 iOS 15.2 runner 初始化期 `Timed out while loading Accessibility`，0 用例执行；iOS 18.5 诊断进入真实 URL 导入流程，但在导入 sheet 完成/关闭断言失败，fixture 收到 `/sources.json`，没有后续 search 路由。另一路径将 checkpoint 改为不截屏以避免模拟器截图超时，后续需先取得用例运行证据再判断。
- 上述早期的 Accessibility runner 挂起结论已被 **50323687927** 的 iOS 15.2 全流程通过覆盖：目前已有同一修订的真实 iOS 15.2 x86_64 UI pass、设备 ARM64 Build 11 静态验包和 reader 初始化崩溃栈修复。仍未完成的是为实际 iOS 15.3.1 ARM64 设备签名、安装和运行验收；该结果不能从模拟器或包检查推断。
- [50253542214](https://github.com/baili168/Leaflow-ydd/actions/runs/50253542214) 的 iOS 18.5 诊断确认 URL 导入阶段完整完成（fetch、parse、SQLite write、success、dismiss），随后导入 sheet 关闭；但继续搜索时 `book.detail.addShelf` 的 AX 查询超时。iOS 15.2 侧仍为 runner/Accessibility 问题，不能将此轮当作完整用户流程通过。
- [50269916005](https://github.com/baili168/Leaflow-ydd/actions/runs/50269916005) 的 iOS 18.5 诊断在 URL 导入之后继续到搜索/详情，但 `book.detail.addShelf` 相关 UI 查询再次超时；没有进入阅读器，fixture 没有 chapter 路由，也没有应用 crash。`8a9e560` 的直接按钮查询降低了查询范围，但尚未解决旧模拟器 AX 超时。
- [50213481957](https://github.com/baili168/Leaflow-ydd/actions/runs/50213481957) 的 iOS 18.5 诊断失败于阅读器上滑退出；说明章节请求和第一章显示并不等于退出/恢复流程可验收。后续将退出 swipe 起点调整到生产代码规定的底部触发区，但当前仍未形成完整通过证据。
- [50301745568](https://github.com/baili168/Leaflow-ydd/actions/runs/50301745568) 的 iOS 18.5 diagnostic case **1 passed / 0 failed**，且 `ui-ios18-diagnostic.json` 收齐 `/sources.json`、`/search`、`/book`、`/toc`、`/chapter/1`、`/chapter/2` 的 HTTP 200。XCTest milestones 记录第一、二章正文、读者退出/重新启动后从书架打开并恢复第二章，故首次具备了**完整真实 UI 链路的较新系统对照通过**。但是同一 workflow 主目标 iOS 15.2 的 `.xcresult` 仍为 runner hung before establishing connection、0 个用例，fixture 仅 `/health`；因此绝不能记作 iOS 15.2 验收，更不是 iOS 15.3.1 ARM64 真机验证。
- [50290742675](https://github.com/baili168/Leaflow-ydd/actions/runs/50290742675) 的 iOS 18.5 对照已实际完成 URL 导入、搜索、详情、加入书架、开始阅读，并验证第一章和第二章 sentinel 均在真实 WKWebView 中可见；fixture 路由包含 `/sources.json`、`/search`、两次 `/book`、两次 `/toc`、`/chapter/1`、`/chapter/2` HTTP 200。但最后上滑退出断言失败，故 XCTest summary 仍是 **0 passed / 1 failed**，重启恢复步骤没有执行。对应 iOS 15.2 主 run 仍是 runner 在连接前挂起、0 用例；这个 iOS 18 成功对照仍不能替代 iOS 15 验收，也不是 ARM64 真机证明。
- **更正 50301745568 状态（以已下载 artifact 为准）**：iOS 18.5 的 `UIFlow-iOS18-diagnostic-summary.json` 实为 **1 passed / 0 failed**；XCTest milestone 记录两章正文及书架重启后第二章恢复。用例退出阅读器时生产 swipe 手势未触发，测试采用前台 terminate + relaunch 回退，因此完整业务主链通过了，但不证明正常 UI reader-dismiss 手势可用。该运行的 iOS 15.2 主用例仍失败为 runner hang before connection、0 case，不能据 iOS 18.5 结果宣称 iOS 15 验收。

## Build 10 历史设备安装包（用户已反馈操作闪退）

- [设备构建运行 49968833134](https://github.com/baili168/Leaflow-ydd/actions/runs/49968833134)：成功；打包提交 `d682f80a63726af3b4cb692b05afc9c417b3a2d4`，应用和引擎源码与下述通过模拟器测试的修订一致。
- 版本 **3.0 / Build 10**，ARM64 iPhone / iPad，最低系统 **iOS 15.0**；未签名，安装前需重新签名。
- IPA 大小：**66,754,436 字节（63.66 MiB）**。
- IPA SHA-256：`be8db7ece86adfba5cfce75f2b5d3d5f137bcee44f25c69e2e34a72d43b22c87`，本地文件与构建机记录一致。
- GitHub 外层归档 SHA-256：`92399e664ef4f6ce3e58da0185933e283ad2881990d1927cf40ce3f494e77b63`，下载后与官方摘要一致；该值不是内部 IPA 的摘要。
- 实际包内检查通过：应用和引擎均为 ARM64 / iOS platform 2、最低版本 15.0，无强制 `libswiftWebKit.dylib` 依赖；关键 JNI 导出、Legado/Rhino 类、协程服务注册、模块及安全资源齐全，IPA/JAR 的 ZIP CRC 正常。

以上包检查不等于签名或真机运行验证。原始 Build 1/2 等失败包不作为本次交付使用，本次没有重置或删除用户书库。

## 已完成的实际启动验证

2026-12-17，[运行 49958995329](https://github.com/baili168/Leaflow-ydd/actions/runs/49958995329)（提交 `dd22c9f8f0a32c0fe1f17d15763f7be3c3bbb376`，Build 10）在 Apple **iOS 15.2 / 19C51、iPhone 13、x86_64 模拟器**上通过：

| 检查 | 首次启动 PID 30763 | 终止后启动 PID 32026 |
| --- | --- | --- |
| 书架显示、主线程延迟回调 | 通过 | 通过 |
| 真实 OpenJDK Mobile Zero + Legado 初始化 | `jvm-ready` | `jvm-ready` |
| Rhino 表达式值为 `42` | 通过 | 通过 |
| 搜索、详情、两章目录、正文及 JS 替换 | 通过 | 通过 |
| 通过后继续存活并保存书架截图 | 通过 | 通过 |

归档中的服务日志记录了两组 `/search`、`/book`、`/toc`、`/chapter/1` 的 HTTP 200；两进程的标准错误都包含完整就绪标记，没有 `jvm-failed` / `rules-failed`，归档没有 HotSpot fatal report。下载归档的 SHA-256 为 `f0b531ebd3af9c04a098cb832af67cec9a49575f2578b6373b9472e78ffd50f1`，已与 GitHub 官方归档摘要核对。

这是本分支第一次完成真实 JVM 与规则层的旧系统启动回归，**不是仅编译通过，也不是 iOS 15.3.1 真机运行证明**。设备包使用相同的应用/引擎源代码修订，另行编译 ARM64 切片；重新签名后的安装结果、ARM64 运行行为和未覆盖的界面功能仍不能由 x86_64 模拟器代替。

## 启动失败调查记录

- 已在实际 iOS 15.2 模拟器复现 `UINavigationBarAppearance.prominentButtonAppearance` 的未识别 selector 异常。两处导航栏样式调用现仅在 iOS 26 使用该属性，旧系统使用 `doneButtonAppearance`。
- 已在 iOS 18.5 模拟器复现加载 `libswiftWebKit.dylib` 失败。WebKit async 脚本调用改走公开 Objective-C 接口，新包检查脚本禁止继续引入该强制依赖。这一项是在 18.5 上的证据，不应说成 15.3.1 设备的崩溃栈。
- iOS 15.2 随后到达书架，但内嵌 JVM 在加载首个 `java/lang/Object` 时出现 NULL PC。Zero 原有 Darwin 错误报告 stubs 会递归报错，已补上有界诊断路径，保留首发 SIGSEGV 的信息。
- 源码核查发现静态 `libjimage` 经 `dlopen(NULL, RTLD_FIRST)` 返回的主程序限定句柄寻找 `ZIP_InflateFully`，而该函数实际位于引擎 Framework。读取 zip-6 压缩的模块资源时，未找到的函数指针仍会被调用。静态 Darwin 构建现用精确 C ABI 直接链接该函数，动态构建不变；连同下面两处句柄修复，Build 10 已越过原故障点，完成真实 JVM 及规则层初始化。
- 同一查找范围还影响 HotSpot 的 bootstrap JNI 和 libjava 的内置库识别。两处只在静态 iOS 构建中用 `dladdr` 定位自身所在映像，再打开该 Framework 的普通引用计数句柄；不扩展为进程全局查找，其他平台和动态构建不变。
- 运行 `49853068562` 的 macOS 最小复现已确认主程序限定句柄找不到 Framework 内解压函数，直接链接可正常解压；应用和引擎亦编译成功。但该轮在应用启动前因测试页面服务就绪超时退出，没有生成新 JVM 运行证据。测试服务现先于模拟器启动，并具有明确超时和 HTTP 就绪检查。
- 运行 `49949971382` 的前置测试中，服务子进程只输出了解释器已启动，未及时发布 URL；同台主机归档上传出现 DNS `ENOTFOUND`。Python 默认 `HTTPServer.server_bind` 会对数值回环地址调用 `socket.getfqdn`，现已移除这项与固定页面无关的 DNS 依赖，增加禁止反查的回归测试。该轮尚未编译或运行修复后的应用，不能作为 JVM 修复结果。
- 运行 `49952024721` 实际启动了 iOS 15.2 应用并进入书架，但此前追加的诊断选项含不存在的 `signal` 标签，导致 JVM 在初始化前拒绝 `-Xlog`。已移除该标签，并在编译前用同版本 Host JDK 解析实际日志选项。逐方法调用日志降为默认关闭的 trace，避免诊断刷屏影响启动；该轮仍未确认 JVM 就绪。

## 桌面规则层辅助回归

2026-12-17 使用 Windows JDK 21 运行完整 `LegadoJvmEngine` JUnit 套件，**72 项通过，0 失败，0 跳过**，包含搜索、详情、目录、正文、Rhino、Cookie、并发、取消和 TTS。原沙箱测试把 `/etc/hosts` 当作通用绝对路径；Windows Java 实际将它视为相对路径，现改用测试目录之外的原生绝对路径，保留越界拒绝断言，不更改沙箱实现。

这一结果仅验证桌面 JVM 上的 Kotlin/Java 规则层，**不验证 iOS HotSpot、JNI Framework、系统 API 或设备签名**，不能替代下述启动回归。

## 启动回归的通过条件

`startup` job 使用从 Apple 签名包安装的 **iOS 15.2** 运行时；没有可运行的 iOS 15 时必须失败，不能自动换成新系统并当作旧系统通过。Apple 提供的目录没有 15.3.1 模拟器，因此 15.2 模拟器结果也不是 15.3.1 ARM64 真机验收。

每次测试均需安装真实的 OpenJDK/Legado 引擎并满足以下条件：

1. 从 `simctl launch` 取得 PID，确认书架可显示、主线程延迟回调正常执行、JVM 初始化完成。
2. 显式执行 Rhino 表达式，结果必须为 `42`。
3. 请求仅绑定本机回环的固定测试页面，经正式 Swift/JNI/Legado 路径执行搜索、书籍详情、目录和正文解析，检查章节正文及 JS 替换结果。
4. 终止应用后重新启动，再次完成上面检查；每个标记必须匹配当次 PID，旧文件不能充当成功证据。
5. 保存实际运行时编号、两次截图、标准输出与 JVM fatal report，失败时不得交付为“已修复”。

提交信息含 `[startup-only]` 时只跑这一项，避免反复编译设备包；`[device-only]` 只构建设备包，供同一引擎修订通过启动回归后单独打包；含 `[read-smoke]` 时只读取指定旧归档。GitHub 托管 runner 未分配导致的取消不是应用测试失败，更不是测试成功。产物下载可使用 GitHub 官方 API，并对比官方 SHA-256，不必依赖第三方下载代理。

## 已修改的范围

- 应用 Debug/Release 的部署目标从 26.0 调整为 15.0，移除未使用且旧系统不存在的 AppIntents 强链接。
- Observation 状态观察迁移至 Combine：ObservableObject、Published、StateObject、ObservedObject 和 EnvironmentObject；嵌套阅读状态和服务转发变更通知。
- 导航、相册、弹窗、统计图、流式布局、工具栏、动画及玻璃效果按系统版本提供兼容实现。iOS 15 使用 NavigationView、PHPicker、UIKit 输入弹窗、替代统计图和材质/模糊背景。
- 时钟、延时、锁和 I/O 执行器提供旧系统路径；iOS 15–17 的异步 I/O 工作流使用全局执行器，同步 I/O 保持有界 OperationQueue。iOS 18+ 保留 TaskExecutor。
- libffi、OpenJDK Mobile、JNI Framework 和 PoC 统一 iOS 15.0，缓存签名与 Mach-O 检查防止混入 iOS 16 产物。
- 传统 AppIcon 资源用于旧系统；高版本图标资源继续保留。传统资源由仓库内 256 像素图案生成，正式发布前可换为高分辨率原图。

## GitHub 上验证的顺序

构建机仍需支持本项目 Swift 6 和 iOS 26 API 的新版 Xcode。最低运行系统降为 iOS 15，不代表可以使用 Xcode 13 编译。

按引擎构建指南准备 JDK 21、Host OpenJDK 和工具链后，在 macOS 仓库根目录依次执行：

```bash
bash OpenJdkMobile/scripts/setup_toolchain.sh
bash OpenJdkMobile/scripts/build_openjdk_ios.sh all
bash LegadoJvmEngine/scripts/build_xcframework.sh
xcodebuild -project Leaflow.xcodeproj -scheme Leaflow \
  -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

最后一条仅验证无签名的真机构建，不能直接安装。安装到 iPhone 需配置签名、Provisioning Profile 和 IPA 导出。

必须重新构建本次兼容引擎，不能复用先前按 iOS 16 构建的 XCFramework。当前框架仅打包 arm64 真机与 x86_64 模拟器；Apple Silicon 的 arm64 模拟器切片仍未纳入打包脚本。优先验证真机目标构建，再安排 iOS 15 真机运行。

## 需要运行验证的行为

- 首次启动、导入书源、搜索、加入书架、打开正文、退出和恢复进度。
- 设置与发现页的多层导航、返回、切换标签页后清理路径。
- 相册重复选择同一照片、多选、主题/封面/阅读背景导入，以及输入弹窗确认与取消。
- TXT/EPUB/PDF、文字翻页和竖向滚动、漫画、听书、TTS 状态更新。
- 系统深浅色切换、应用进入后台后的进度保存与恢复。
- iOS 26 的原生导航、玻璃效果和图表回归。

静态语法扫描、架构边界检查与构建脚本测试仅是辅助证据，不能确认系统 API 可用性、Swift 类型检查或运行行为正确。

## 多项目同时打包

GitHub 托管 runner 为各 job 提供隔离环境。不同项目通常不会覆盖彼此的工作目录或工具链。它们会共享账号/组织的并发限制和适用的 Actions 额度，macOS job 可能排队或产生费用。

同一仓库若使用相同 concurrency group，且启用 cancel-in-progress，新任务可能取消旧任务。后续配置时应按项目、工作流和分支区分 group；缓存 key 应包含目标版本、SDK、架构及引擎输入。若项目位于不同仓库，原生 Actions cache 和 concurrency 通常也分别作用于各自仓库。

自建 runner 需要额外隔离 DerivedData、签名钥匙串和共享工具链目录。本项目原生脚本使用 `$HOME/.local/legado-toolchain`，重建会使其中缓存失效，不适合多个 job 同时修改；应串行构建或分别配置机器/用户目录。
