# OpenFoxGo 开发与架构指南

本文档面向参与或二次开发 `OpenFoxGo` macOS 桌面客户端的开发者，介绍项目的分层架构、状态流转约定、架构守护测试、本地构建打包脚本以及 GitHub Actions CI/CD 流程。

---

## 目录

1. [开发环境要求](#1-开发环境要求)
2. [仓库目录与模块边界](#2-仓库目录与模块边界)
3. [客户端架构设计](#3-客户端架构设计)
   - [3.1 单向数据流与 Store 划分](#31-单向数据流与-store-划分)
   - [3.2 细粒度状态通知 (`StoreDomain`)](#32-细粒度状态通知-storedomain)
   - [3.3 架构铁律与自动化守护测试](#33-架构铁律与自动化守护测试)
4. [本地构建、测试与打包 `.app` / `.dmg`](#4-本地构建测试与打包-app--dmg)
5. [本地 KataGo 引擎联调与进程生命周期](#5-本地-katago-引擎联调与进程生命周期)
6. [运行时诊断与日志排障](#6-运行时诊断与日志排障)
7. [GitHub Actions 工作流与发版流程](#7-github-actions-工作流与发版流程)

---

## 1. 开发环境要求

- **操作系统**：macOS 26.0 (Tahoe) 及以上
- **编译工具链**：Xcode 26+ / Swift 6.2+（可通过 `swift --version` 检查）
- **可选依赖**：本地 [KataGo](https://github.com/lightvector/KataGo) 可执行文件（推荐 Metal / CoreML 后端，可通过 `brew install katago` 安装并在客户端内一键探测配置）

---

## 2. 仓库目录与模块边界

本项目仅开源 **macOS 原生桌面界面与交互状态层**，底层通信协议、棋盘规则引擎与本地 KataGo 进程驱动按架构独立编译为两个单架构二进制框架（公开 Swift API、并发模型与调用示例详见 **[YehuGoKit 框架使用指南](YEHUGOKIT_SDK.md)**）：
- `Frameworks/YehuGoKit-arm64.xcframework`：**主工程默认使用**（面向 Apple Silicon）。
- `Frameworks/YehuGoKit-x86_64.xcframework`：供有 Intel (`x86_64`) 构建需求的开发者自行切换（在 `Package.swift` 中将 `defaultFrameworkArch` 改为 `"x86_64"`，或在命令行传入环境变量 `YEHUGOKIT_ARCH=x86_64`）。

```text
OpenFoxGo/
├── Package.swift                       # SwiftPM 工程清单 (OpenFoxGo，默认链接 arm64 框架)
├── AppIcon.icon/                       # Icon Composer 自适应应用图标资源
├── Frameworks/
│   ├── YehuGoKit-arm64.xcframework/    # 核心通信、围棋规则、SGF 与 KataGo 驱动框架 (Apple Silicon，默认)
│   └── YehuGoKit-x86_64.xcframework/   # 核心通信、围棋规则、SGF 与 KataGo 驱动框架 (Intel x86_64，按需切换)
├── Sources/
│   ├── OpenFoxGoLauncher/              # 可执行入口模块 (OpenFoxGo)
│   │   └── main.swift                  # 调用 runOpenFoxGoDesktop() 启动 NSApplication
│   └── OpenFoxGo/                      # 桌面客户端核心模块 (OpenFoxGoDesktop)
│       ├── AppMain.swift               # AppDelegate、主菜单栏、SGF 文件关联与退出清理
│       ├── Core/                       # @MainActor 领域 Store、Keychain 账号隔离与共享上下文
│       ├── Shell/                      # 主窗口控制器 (MainWindowController) 与侧边导航栏
│       ├── Features/                   # 三大主工作区视图控制器（对弈与观战 / 棋谱与复盘 / 发现与棋友）
│       ├── Modals/                     # 登录、多账号切换、约战/AI切磋、偏好设置、棋手卡片与诊断弹窗
│       ├── UI/                         # 自绘棋盘画布 (GoBoardCanvasView)、胜率走势图、读秒计时条、音效与主题
│       └── Resources/                  # AppIcon.icns 与浅色/深色应用图标资源
├── Tests/
│   └── OpenFoxGoTests/                 # 桌面端交互状态、账号隔离与依赖边界单元测试
├── Casks/
│   └── openfoxgo.rb                    # 内置 Homebrew Cask 安装配方（发版时自动更新版本号与 SHA256）
├── scripts/
│   ├── install.sh                      # 终端一键下载安装脚本（免浏览器隔离属性）
│   └── package_app.sh                  # macOS .app 应用包 / .zip / .dmg 构建签名脚本
├── .github/
│   ├── CODEOWNERS                      # 核心目录（Frameworks / workflows / scripts）代码归属保护
│   └── workflows/
│       ├── ci.yml                      # Push / PR 持续集成（仓库卫生审计 + PR 框架篡改拦截 + 单元测试）
│       └── release.yml                 # 仅在推送 v*.*.* Tag 时触发 Release 打包 DMG / ZIP 并发布
```

---

## 3. 客户端架构设计

### 3.1 单向数据流与 Store 划分

客户端全面采用 **Swift 6 严格并发 (`@MainActor`) + 单向数据流** 设计，不使用 Storyboard/XIB，所有界面均由纯代码 AppKit + Auto Layout 构建：

```text
用户交互 / 服务端实时推送 (FGWPushEvent)
        │
        ▼
  领域 Store (@MainActor)  ──► 调用 YehuGoSDK / LocalKataGoEngine 异步方法
        │
        ▼
  更新 AppContext / Store 状态属性
        │
        ▼
  context.notify(StoreDomain) ──► Combine PassthroughSubject<StoreDomain, Never>
        │
        ▼
  ViewController 按需局部刷新 UI / GoBoardCanvasView
```

`Sources/OpenFoxGo/Core/` 下的核心职责划分：

| 类型 | 职责说明 |
| --- | --- |
| `AppContext` | 保存跨领域共享状态、`PassthroughSubject<StoreDomain, Never>` 事件总线、Keychain Token 存储接口与引擎句柄（仅限 `Core/` 内部访问底层句柄）。 |
| `AppStore` | 顶层协调器：负责启动引导、登录/多账号消歧、FGW 长连接心跳保活、断线指数退避重连、全局推送分发与账号切换期间的会话版本号（`sessionRevision`）隔离。 |
| `PlayStore` | 管理对弈工作区的三种舞台模式（`sandbox` 本地摆棋 / `livePlaying` 实时对弈 / `spectating` 实时观战）、落子二次确认防抖、终局点目结算、擂台赛与双引擎实时胜率分析。 |
| `SpectateStore` | 管理直播大厅列表筛选、进入/退出观战房间、观战心跳续期、房间聊天（含 PC 聊天服桥接）、观众列表与形势竞猜互动。 |
| `ArchiveStore` | 管理云端高段/精选棋谱分页拉取、本地 `.sgf` 导入导出（含带 AI 胜率评注导出）、分支试下、自动播放及整局 KataGo 后台扫描复盘。 |
| `AccountStore` | 管理用户面板资产信息、每日任务/发财树奖励领取及系统通知收件箱。 |
| `CommunityStore` | 管理月度人气排行榜、在线大厅棋友列表、好友关系、私信会话与围棋新闻资讯。 |
| `SettingsStore` | 管理应用外观（跟随系统/浅色/深色）、棋盘主题、坐标样式、落子音效开关及本地 KataGo 参数持久化。 |
| `DiagnosticsStore` | 管理网络连通性探测、FGW 实时抓包环形缓冲记录与运行日志读取过滤。 |
| `SavedAccounts` / `DemoCredentialStore` | 将非敏感偏好存入 `UserDefaults`，将账号 Session Token 隔离存储在 macOS **Keychain** 中。 |

### 3.2 细粒度状态通知 (`StoreDomain`)

为避免全量重绘导致棋盘拖拽或高频读秒卡顿，`StoreDomain` 将界面刷新拆分为独立域：

- `.auth` / `.liveGame` / `.rooms` / `.chat` / `.archive` / `.community` / `.accountInbox` / `.diagnostics` / `.settings` / `.toast`

各 `NSViewController` 仅订阅自身关心的 `StoreDomain` 并在主线程执行最小化 UI 更新。

### 3.3 架构铁律与自动化守护测试

编写或修改代码时，必须遵守以下三条由单元测试自动强制校验的架构约束：

1. **视图层严禁越权访问底层 SDK 与引擎**（由 `DependencyBoundaryTests.desktopAccess` 守护）：
   - `Core/` 以外的任何文件（`Features/`、`Shell/`、`Modals/`、`UI/`）**禁止**直接访问 `context.sdk`、`context.localKataGoAnalysis` 或 `context.localKataGoGTP`。所有网络请求与引擎调用必须封装在对应的 Store 方法中。
2. **对弈与复盘必须复用统一的分析输入构造器**（由 `DependencyBoundaryTests.sharedInput` 守护）：
   - 禁止在业务层零散手拼 `PositionalJudgementRequest(...)` 或 `LocalKataGoAnalysisCache.makeKey(...)`，应统一通过 `GoAnalysisPosition` 生成分析请求与缓存索引，确保让子棋、贴目与历史手数语义一致。
3. **多账号切换必须严格隔离异步回调与会话数据**（由 `AccountIsolationTests` 守护）：
   - 切换或登出账号时，前一个会话尚未返回的异步下载（如延迟返回的棋谱详情、收藏列表或分析结果）绝不能污染新登录账号的内存状态。编写跨 `await` 的 Store 逻辑时，请在挂起前后校验当前会话版本号或登录 UID。
4. **二进制框架枚举向后兼容**：
   - 由于 `YehuGoKit-arm64.xcframework` / `YehuGoKit-x86_64.xcframework` 启用了 Swift Library Evolution，对来自 `YehuGoKit` 的公开 `enum` 执行 `switch` 时，请始终提供合理的 `@unknown default:` 分支。

---

## 4. 本地构建、测试与打包 `.app` / `.dmg`

### 日常运行与测试（默认 Apple Silicon `arm64`）

```bash
# 直接编译并启动客户端（Debug 模式，默认使用 YehuGoKit-arm64.xcframework）
swift run OpenFoxGo

# 并行运行全部客户端单元测试
swift test --parallel

# 编译 Release 可执行文件
swift build -c release
```

### 切换到 Intel (`x86_64`) 框架构建

如果你在 Intel Mac 上开发或需要单独构建 `x86_64` 版本，可将 `Package.swift` 顶部的 `let defaultFrameworkArch = "arm64"` 改为 `"x86_64"`，或通过环境变量指定：

```bash
YEHUGOKIT_ARCH=x86_64 swift build --arch x86_64
```

### 打包标准 macOS 应用程序 (`OpenFoxGo.app` / `.zip` / `.dmg`)

仓库内置了 `scripts/package_app.sh`，可一键将 SwiftPM 产物组装为完整的 macOS `.app` 包（自动嵌入 `Bundle.module` 资源包、编译 `AppIcon.icon` 生成 Liquid Glass 自适应图标 `Assets.car`、配置 `.sgf` 文件双击关联并完成 Ad-hoc 代码签名）：

```bash
# 默认打包 Apple Silicon (arm64) 的 dist/OpenFoxGo.app 并生成 .zip 与 .dmg 安装镜像
./scripts/package_app.sh --arch arm64 --version 0.1.0 --zip --dmg

# 按需打包 Intel (x86_64) 版本
./scripts/package_app.sh --arch x86_64 --version 0.1.0 --zip --dmg
```

打包产物位于 `dist/` 目录（已被 `.gitignore` 忽略）：
- `dist/OpenFoxGo.app`
- `dist/OpenFoxGo-0.1.0-macOS-arm64.dmg`
- `dist/OpenFoxGo-0.1.0-macOS-arm64.zip`
- `dist/SHA256SUMS.txt`

---

## 5. 本地 KataGo 引擎联调与进程生命周期

- **双通道驱动**：
  - **Analysis JSON 引擎** (`LocalKataGoAnalysisEngine`)：用于对弈/观战/复盘时的多线程实时胜率、目差、候选选点、PV 变化图、策略热力图及局部框选（`allowMoves`）分析。
  - **GTP 对弈引擎** (`LocalKataGoGTPEngine`)：用于本地沙盒摆棋模式下的人机对弈落子。
- **零孤儿进程保障**：
  - 所有由客户端拉起的 KataGo 子进程与临时配置文件均注册在 `KataGoManagedProcessRegistry.shared` 中；`AppDelegate.applicationWillTerminate` 会在应用退出时同步回收全部子进程，避免后台残留高负载 GPU/CPU 进程。

---

## 6. 运行时诊断与日志排障

- **静默结构化日志文件**：
  - 客户端运行期间会将单行结构化日志静默写入：
    ```text
    ~/Library/Logs/YehuGoKit/yehugokit.log
    ```
  - 短信/邮箱验证码等敏感字段在落盘前已自动脱敏。
- **内置图形化调试工具**：
  - `⌘D`（菜单「工具 → 网络诊断与通用 RPC 调试台」）：查看节点测速、运行日志实时过滤及 KataGo 环境探测/基准测试。
  - `⌘P`（菜单「工具 → FGW 实时抓包监视器」）：实时查看收发的 FGW RPC 与服务端 Push 消息帧耗时和负载摘要。

---

## 7. GitHub Actions 工作流与发版流程

### 7.1 持续集成 (`.github/workflows/ci.yml`)

每次向 `main` 分支推送代码或提交 Pull Request 时自动触发：
1. **仓库与隐私卫生审计 + 预编译框架防篡改**：自动扫描 Git 跟踪文件列表（确保未误提交私有目录或密钥），并**自动拦截非仓库所有者修改 `Frameworks/` 二进制框架或 `.github/workflows/` 工作流的外部 PR**。
2. **自动化单元测试**：在 `macos-26` Runner 上选择最新 Xcode 工具链并执行 `swift test --parallel`。
3. **双架构编译检查**：额外执行 `YEHUGOKIT_ARCH=x86_64 swift build --arch x86_64` 快速检查，确保两个架构的编译与测试均不破坏（注：日常 CI **不会**打包 `.app`/`.dmg` 或发布安装包，仅做测试与编译校验；只有推送 `v*.*.*` 标签时才会触发 Release 打包发布）。

### 7.2 版本发布 (`.github/workflows/release.yml`)

当需要发布新版本时，只需推送符合 `v*.*.*` 格式的 Git 标签（或在 GitHub Actions 页面手动点击 `Run workflow`）：

```bash
git tag v0.1.0
git push origin v0.1.0
```

工作流在 `macos-26` Runner 上自动完成：
1. 全量运行单元测试；
2. 构建 macOS 26+ Apple Silicon (`arm64`) Release 版 `OpenFoxGo.app`（支持 Liquid Glass 图标 `Assets.car`）；
3. **默认采用 Ad-hoc 签名**（无需付费 Apple Developer 账号与任何 Secrets），生成 `.dmg`、`.zip` 与 `SHA256SUMS.txt`；
4. 自动创建对应的 GitHub Release、生成变更说明并挂载安装包附件（若标签含 `-beta` / `-rc` 等后缀会自动标记为 Pre-release）。

#### 可选：配置 Apple Developer ID 正式签名与公证

如果你拥有付费 Apple Developer Program 账号并希望用户下载后免 Gatekeeper 弹窗直接双击运行，只需在 GitHub 仓库的 **Settings → Secrets and variables → Actions** 中添加以下 Secrets，工作流即会自动切换为 Hardened Runtime 正式签名 + Apple 公证 + Staple：

| Secret 名称 | 说明 |
| --- | --- |
| `MACOS_CERT_BASE64` | 导出的 `Developer ID Application` 证书 `.p12` 文件的 Base64 编码（`base64 -i cert.p12 \| pbcopy`） |
| `MACOS_CERT_PASSWORD` | 导出 `.p12` 时设置的密码 |
| `MACOS_SIGN_IDENTITY` | 证书完整签名名称（如 `Developer ID Application: Your Name (TEAMID)`） |
| `APPLE_ID` | （公证可选）Apple Developer 账号邮箱 |
| `APPLE_TEAM_ID` | （公证可选）10 位 Apple Team ID |
| `APPLE_APP_SPECIFIC_PASSWORD` | （公证可选）在 `account.apple.com` 生成的 App 专用密码 |
