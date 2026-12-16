# iOS 15 兼容改造

当前代码的最低部署目标为 iOS 15.0。向 `ci/ios15-device` 分支推送时，GitHub Actions 先用真机 SDK 检查 Swift 源码，再构建 arm64 引擎和未签名 IPA。每次运行的日志和成功构建的 IPA 在 Actions 页面保留 7 天。安装前需要签名，iOS 15 真机运行情况需单独验证。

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
