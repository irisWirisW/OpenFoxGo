<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Sources/OpenFoxGo/Resources/AppIcon-Dark.png">
    <source media="(prefers-color-scheme: light)" srcset="Sources/OpenFoxGo/Resources/AppIcon-Default.png">
    <img alt="OpenFoxGo App Icon" src="Sources/OpenFoxGo/Resources/AppIcon-Default.png" width="128" height="128">
  </picture>
</p>

<h1 align="center">OpenFoxGo</h1>

<p align="center">
  原生 <strong>macOS 26+</strong> 第三方野狐围棋桌面客户端，基于 Swift 6 与 AppKit 构建（适配 Liquid Glass 视觉风格，默认面向 Apple Silicon）。
</p>

<p align="center">
  <a href="README.md">
    <img src="https://img.shields.io/badge/%F0%9F%8C%90_Language-English-0A84FF?style=for-the-badge" alt="English README">
  </a>
</p>

## 功能一览

- **对弈与观战**：在线自动匹配、对局申请、实时直播观战、形势竞猜、读秒计时与落子音效。
- **棋谱与复盘**：浏览与下载云端高段棋谱、双击打开本地 `.sgf` 棋谱、19×19 自由摆棋与多分支试下。
- **AI 局势分析**：支持接入本地 **KataGo** 引擎，提供实时胜率/目差走势曲线、选点推荐、主变化悬停预览与局部框选分析。
- **棋友与多账号**：内置人气排行榜、棋手战绩卡片、房间聊天与私信，支持 macOS 钥匙串（Keychain）多账号一键切换。
- **内置应用自更新**：原生对接 GitHub Releases 自动检查新版本、展示更新日志，经 SHA-256 哈希与代码签名双重校验后一键原位更新并无缝重启（菜单「OpenFoxGo → 检查更新…」）。

## 下载与安装

需要 **macOS 26.0 及以上**（Apple Silicon），任选以下一种方式安装即可：

### 方式一：直接下载 DMG（零命令，图形界面打开）

1. 前往 **[GitHub Releases](https://github.com/irisWirisW/OpenFoxGo/releases)** 下载最新版本的 **`OpenFoxGo-<版本>-macOS-arm64.dmg`**，打开后将 **`OpenFoxGo.app`** 拖入 `Applications`（应用程序）文件夹。
2. 首次双击打开提示“无法验证开发者”时，点击 **「完成」**（不要点移到废纸篓），随后打开 **「系统设置 → 隐私与安全性」** 滑到底部，点击 **「仍要打开」** 即可永久正常启动。

<details>
<summary>备选：用一行终端命令直接解除拦截</summary>

```bash
xattr -cr /Applications/OpenFoxGo.app
```

</details>

### 方式二：Homebrew Cask 安装（自动解除隔离，支持 `brew upgrade` 升级）

```bash
brew tap irisWirisW/openfoxgo https://github.com/irisWirisW/OpenFoxGo
brew install --cask irisWirisW/openfoxgo/openfoxgo
```

### 方式三：终端一键下载安装脚本（天然无浏览器隔离弹窗）

```bash
curl -fsSL https://raw.githubusercontent.com/irisWirisW/OpenFoxGo/main/scripts/install.sh | bash
```

## 开发者指引

本地开发需要 **macOS 26.0+** 及 **Xcode 26+（Swift 6.2+）**：

```bash
# 编译并直接运行客户端（默认链接 Apple Silicon arm64 框架）
swift run OpenFoxGo

# 运行单元测试
swift test --parallel

# 打包独立应用程序 (输出至 dist/OpenFoxGo.app)
./scripts/package_app.sh
```

- **Intel (`x86_64`) 构建**：主工程默认使用 `Frameworks/YehuGoKit-arm64.xcframework`；如需在 Intel Mac 上构建，执行 `YEHUGOKIT_ARCH=x86_64 swift build --arch x86_64`（或将 `Package.swift` 中的 `defaultFrameworkArch` 改为 `"x86_64"`）。
- **GitHub Actions 正式签名与公证（可选）**：Release 工作流默认开箱即用（Ad-hoc 签名，无需任何 Secrets）；若你拥有付费 Apple Developer ID 证书，按 [开发与架构指南](docs/DEVELOPMENT.md#72-版本发布-githubworkflowsreleaseyml) 在仓库配置 Secrets 后，发版时会自动完成正式签名与 Apple 公证。
- **架构说明与贡献规范**：详见 **[开发与架构指南](docs/DEVELOPMENT.md)** 与 **[贡献指南](CONTRIBUTING.md)**。

## 开源协议与免责声明

- **开源协议**：本仓库桌面客户端源代码基于 **[GNU AGPL-3.0](LICENSE)** 协议开源。`Frameworks/` 目录下的预编译 `YehuGoKit` 二进制框架为闭源组件（保留所有权利），版权方依据 AGPL-3.0 第 7 条额外授予将本客户端源码与该预编译框架链接并分发的许可。
- **免责声明**：本项目仅为个人学习与技术交流开发的非官方第三方客户端，与腾讯野狐围棋官方无关，严禁用于任何商业用途或违反平台规则的行为。
