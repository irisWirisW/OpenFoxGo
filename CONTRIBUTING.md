# 贡献指南 (Contributing)

感谢你对 **OpenFoxGo** 的关注与贡献！在提交 Issue 或 Pull Request 前，请先阅读以下约定、[开发与架构指南](docs/DEVELOPMENT.md) 以及 [YehuGoKit 框架使用指南](docs/YEHUGOKIT_SDK.md)。

## 开发流程

1. Fork 本仓库并从 `main` 创建功能或修复分支（例如 `feat/board-theme` 或 `fix/clock-layout`）。
2. 在本地完成代码修改，并补充或更新 `Tests/OpenFoxGoTests/` 中的单元测试。
3. 提交前在仓库根目录执行完整验证：
   ```bash
   # 1. 确保全部单元测试（含架构边界与账号隔离测试）通过
   swift test --parallel

   # 2. 验证 Release 应用打包与签名正常
   ./scripts/package_app.sh
   ```
4. 发起 Pull Request，清晰说明改动背景、实现方式及测试覆盖情况。

## 代码与架构约定

- **Swift 6 并发安全**：UI 控制器与领域 Store 均运行在 `@MainActor` 隔离域内，避免引入未受保护的跨线程共享可变状态。
- **遵守单向 Store 边界**：`Features/`、`Shell/`、`Modals/` 与 `UI/` 层只能读写 Store 状态并调用 Store 方法，不可直接触碰 `context.sdk` 或本地 KataGo 引擎（`DependencyBoundaryTests` 会在 CI 中自动检查）。
- **纯代码 AppKit 布局**：界面统一采用纯代码 AppKit + Auto Layout 及 `StudioTheme` 视觉令牌，不引入 Storyboard / XIB 或重型第三方 UI 依赖。

## 隐私与安全须知

- **切勿提交敏感信息**：请勿在代码、测试数据、Issue 描述、日志文件或截图中包含真实账号密码、手机号、Session Token 或未打码的个人账号截图。
- **专注桌面客户端体验**：本仓库专注于开源 macOS 客户端界面与对弈复盘体验，不接受与商业化付费、广告或抽奖相关的功能提交。
