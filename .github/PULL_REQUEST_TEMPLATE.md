## 变更概述

<!-- 简要描述本次 PR 解决的问题、优化的界面交互或新增的功能 -->

## 架构与测试自检

- [ ] `swift test` 本地全部通过（包含 `DependencyBoundaryTests` 与 `AccountIsolationTests`）
- [ ] UI / ViewController 层未直接访问 `context.sdk` 或本地 KataGo 引擎，所有副作用均经由 Store 层调用
- [ ] 未提交任何个人账号凭证、Session Token、未脱敏截图或私有文件

## 界面变更截图（如涉及 UI 改动，请确保账号信息已打码）

<!-- 在此粘贴变更前后的对比截图 -->
