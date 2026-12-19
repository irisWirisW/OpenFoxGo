<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Sources/OpenFoxGo/Resources/AppIcon-Dark.png">
    <source media="(prefers-color-scheme: light)" srcset="Sources/OpenFoxGo/Resources/AppIcon-Default.png">
    <img alt="OpenFoxGo App Icon" src="Sources/OpenFoxGo/Resources/AppIcon-Default.png" width="128" height="128">
  </picture>
</p>

<h1 align="center">OpenFoxGo</h1>

<p align="center">
  A native <strong>macOS 26+</strong> desktop client for Fox Go (FoxWQ / 野狐围棋), built with Swift 6 and AppKit featuring Liquid Glass design for Apple Silicon.
</p>

<p align="center">
  <a href="README.zh-CN.md">
    <img src="https://img.shields.io/badge/%F0%9F%8C%90_Translate-%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-0A84FF?style=for-the-badge" alt="简体中文 README">
  </a>
  <a href="https://github.com/irisWirisW/OpenFoxGo/issues/new">
    <img src="https://img.shields.io/badge/%E2%9D%A4%EF%B8%8F_Support-Sponsor_AI_Tokens-FF2D55?style=for-the-badge" alt="Sponsor AI Tokens">
  </a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/play-spectate-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/play-spectate-light.png">
    <img alt="OpenFoxGo Live Play & Broadcast Spectating on macOS 26" src="docs/images/play-spectate-dark.png" width="900">
  </picture>
</p>

> [!IMPORTANT]
> ### 💖 Seeking AI / LLM Token & API Quota Sponsorship
> Rapid iteration, UI polishing, and ongoing maintenance of **OpenFoxGo** consume a substantial amount of AI coding model tokens. If you enjoy using this native macOS client, **sponsorships or donations of AI / LLM API tokens and compute credits** are deeply appreciated to help keep development moving fast!
> - **How to Reach Out**: Visit **[`@irisWirisW`](https://github.com/irisWirisW)** on GitHub or open a **[GitHub Issue](https://github.com/irisWirisW/OpenFoxGo/issues/new)** to coordinate (*please do not paste plaintext API keys directly in a public issue*).

## Screenshots

| Unified Lobby & Top Room Tabs | SGF Review Room & Local KataGo Analysis |
| :---: | :---: |
| <img alt="Unified Lobby with Live Broadcasts, Online Players, Matchmaking & Lobby Chat" src="docs/images/lobby-dark.png"> | <img alt="SGF Review Room & Local KataGo Analysis" src="docs/images/archive-katago-dark.png"> |

<details>
<summary>View Light & Dark Appearance Comparison</summary>

| Light Mode (`macOS 26 Liquid Glass`) | Dark Mode (`macOS 26 Liquid Glass`) |
| :---: | :---: |
| <img alt="OpenFoxGo Light Appearance" src="docs/images/play-spectate-light.png"> | <img alt="OpenFoxGo Dark Appearance" src="docs/images/play-spectate-dark.png"> |

</details>

## Features

- **Unified Lobby & Room Tabs**: One-screen **Hall Lobby** combining live broadcasts, online players, quick matchmaking, and lobby/private chat—with an **"Everything is a Room"** top tab bar to switch seamlessly across live matches, broadcast spectating, local AI sparring, and multiple SGF review tabs.
- **Live Play & Spectating**: Online auto-matching, direct player challenges, real-time high-dan broadcast spectating, match support predictions, dual byo-yomi clocks, room chat & spectator lists, and stone sound effects.
- **Deep KataGo AI Analysis & Review**: Managed local **KataGo** model downloads, dedicated engine configuration window, dual-track local + cloud win-rate & score-lead curves, candidate move markers with hover PV preview, territory/policy/uncertainty overlays, region-restricted Tsumego framing, two-stage full-game background review queue, HumanSL rank estimation, FSRS mistake drills, and remote KataGo over WebSocket/SSH.
- **Multi-Account & Keychain Security**: Secure macOS Keychain storage for one-click multi-account switching, QR/password login, and clean per-account state isolation.
- **Built-In Auto-Updates**: Native GitHub Releases update checker with release notes preview, SHA-256 checksum & code-signature verification, and one-click in-place upgrade and relaunch (`OpenFoxGo → Check for Updates…`).

## Download & Installation

Requires **macOS 26.0+** (Apple Silicon). Pick any installation method below:

### Option 1: Direct DMG Download (No Terminal Required)

1. Download the latest **`OpenFoxGo-<version>-macOS-arm64.dmg`** from **[GitHub Releases](https://github.com/irisWirisW/OpenFoxGo/releases)** and drag **`OpenFoxGo.app`** into `Applications`.
2. Double-click `OpenFoxGo.app`. When macOS warns that the developer cannot be verified, click **Done** (do not move to Trash), then open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

<details>
<summary>Alternative: Clear Gatekeeper quarantine with a single Terminal command</summary>

```bash
xattr -cr /Applications/OpenFoxGo.app
```

</details>

### Option 2: Homebrew Cask (Auto-removes quarantine & supports `brew upgrade`)

```bash
brew tap irisWirisW/openfoxgo https://github.com/irisWirisW/OpenFoxGo
brew install --cask irisWirisW/openfoxgo/openfoxgo
```

### Option 3: One-Line Terminal Installer (Bypasses browser quarantine automatically)

```bash
curl -fsSL https://raw.githubusercontent.com/irisWirisW/OpenFoxGo/main/scripts/install.sh | bash
```

## For Developers

Building locally requires **macOS 26.0+** and **Xcode 26+ (Swift 6.2+)**:

```bash
# Build and launch the client directly (links the Apple Silicon arm64 framework by default)
swift run OpenFoxGo

# Run the unit test suite
swift test --parallel

# Package a standalone macOS application bundle (outputs to dist/OpenFoxGo.app)
./scripts/package_app.sh
```

- **Intel (`x86_64`) Builds**: The project links `Frameworks/YehuGoKit-arm64.xcframework` by default. To build on or target Intel Macs, run `YEHUGOKIT_ARCH=x86_64 swift build --arch x86_64` (or change `defaultFrameworkArch` to `"x86_64"` in `Package.swift`).
- **Developer ID Signing & Notarization in GitHub Actions (Optional)**: The Release workflow works out of the box using ad-hoc signing with zero Secrets required. If you have a paid Apple Developer account, configure the repository Secrets documented in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) to enable automatic Developer ID signing and Apple notarization.
- **Architecture, SDK & Contributing**: See the **[Development & Architecture Guide](docs/DEVELOPMENT.md)**, **[YehuGoKit Framework Guide](docs/YEHUGOKIT_SDK.md)**, and **[Contributing Guidelines](CONTRIBUTING.md)**.

## License & Disclaimer

- **License**: The desktop application source code in this repository is licensed under the **[GNU AGPL-3.0](LICENSE)**. The precompiled `YehuGoKit` binary frameworks under `Frameworks/` are closed-source components (All Rights Reserved); the copyright holder grants an additional permission under Section 7 of the GNU AGPL-3.0 to link and distribute this application's source code with those precompiled frameworks.
- **Disclaimer**: This project is an unofficial third-party client created solely for personal learning and technical exchange. It is not affiliated with or endorsed by Tencent or Fox Go (FoxWQ). Commercial use or any activity violating platform rules is strictly prohibited.
