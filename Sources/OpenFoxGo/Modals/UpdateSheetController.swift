import AppKit
import Combine
import Foundation

/// Native macOS sheet for checking GitHub Releases, inspecting release notes,
/// downloading with live progress, verifying SHA-256 integrity, and applying atomic updates.
@MainActor
final class UpdateSheetController: NSViewController {
    private let store: AppStore
    private let triggerCheckOnAppear: Bool
    private var cancellables = Set<AnyCancellable>()

    // Header
    private let iconView = NSImageView()
    private let titleLabel = UIFactory.label("检查软件更新", size: 16, weight: .bold)
    private let subtitleLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 2)
    private let versionPill = PillBadge(text: "", color: StudioTheme.jade)

    // Live-game caution banner (shown if a live match is in progress)
    private let liveGameBanner = CardView()
    private let liveGameBannerLabel = UIFactory.label(
        "当前正在进行实时对弈或匹配中。安装更新会自动重启应用，建议等待本局结束后再执行安装。",
        size: 11,
        weight: .medium,
        color: StudioTheme.amber,
        lines: 2
    )

    // Release notes card
    private let notesCard = CardView()
    private let notesHeaderLabel = UIFactory.label("更新说明", size: 11, weight: .semibold, color: StudioTheme.secondaryText)
    private let notesTextView = NSTextView()
    private let notesScrollView = NSScrollView()

    // Progress & status area
    private let progressBar = NSProgressIndicator()
    private let statusLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 3)

    // Footer buttons
    private let skipVersionBtn = UIFactory.button(title: "跳过此版本", controlSize: .regular)
    private let openGitHubBtn = UIFactory.button(title: "在 GitHub 查看", symbol: "safari", controlSize: .regular)
    private let copyBrewBtn = UIFactory.button(title: "拷贝 Brew 更新命令", symbol: "terminal", controlSize: .regular)
    private let secondaryBtn = UIFactory.button(title: "关闭", controlSize: .regular)
    private let primaryBtn = UIFactory.button(title: "重新检查", prominent: true, controlSize: .regular)

    init(store: AppStore, triggerCheckOnAppear: Bool = false) {
        self.store = store
        self.triggerCheckOnAppear = triggerCheckOnAppear
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 420))
        setupUI()
        bindStore()
        renderState()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if triggerCheckOnAppear && !store.updates.state.isBusy {
            Task { [weak self] in
                await self?.store.updates.checkForUpdates(userInitiated: true)
            }
        }
    }

    // MARK: - UI Setup

    private func setupUI() {
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = resolvedAppIconImage()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 52),
            iconView.heightAnchor.constraint(equalToConstant: 52),
        ])

        let titleRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            titleLabel, versionPill, UIFactory.spacer()
        ])
        let headerTextCol = UIFactory.vStack(spacing: 3, alignment: .leading, views: [titleRow, subtitleLabel])
        titleRow.widthAnchor.constraint(equalTo: headerTextCol.widthAnchor).isActive = true
        let headerRow = UIFactory.hStack(spacing: 14, alignment: .centerY, views: [iconView, headerTextCol])

        // Live-game warning banner
        liveGameBanner.cornerRadius = 8
        liveGameBanner.fillColor = StudioTheme.amber.withAlphaComponent(0.10)
        liveGameBanner.borderColor = StudioTheme.amber.withAlphaComponent(0.35)
        let warnIcon = NSImageView(image: UIFactory.symbolImage("exclamationmark.triangle.fill", pointSize: 14, weight: .medium, tint: StudioTheme.amber) ?? NSImage())
        warnIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            warnIcon.widthAnchor.constraint(equalToConstant: 16),
            warnIcon.heightAnchor.constraint(equalToConstant: 16),
        ])
        let bannerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [warnIcon, liveGameBannerLabel])
        liveGameBanner.addAutoLayoutSubview(bannerRow)
        bannerRow.pinEdges(to: liveGameBanner, insets: .init(top: 8, left: 10, bottom: 8, right: 10))
        liveGameBanner.isHidden = true

        // Release notes scrollable box
        notesCard.cornerRadius = 9
        notesTextView.isEditable = false
        notesTextView.isSelectable = true
        notesTextView.drawsBackground = false
        notesTextView.font = NSFont.systemFont(ofSize: 12)
        notesTextView.textColor = StudioTheme.primaryText
        notesTextView.textContainerInset = NSSize(width: 4, height: 6)
        notesTextView.isVerticallyResizable = true
        notesTextView.isHorizontallyResizable = false
        notesTextView.autoresizingMask = [.width]
        notesTextView.textContainer?.widthTracksTextView = true

        notesScrollView.documentView = notesTextView
        notesScrollView.hasVerticalScroller = true
        notesScrollView.hasHorizontalScroller = false
        notesScrollView.drawsBackground = false
        notesScrollView.borderType = .noBorder
        notesScrollView.autohidesScrollers = true
        notesScrollView.translatesAutoresizingMaskIntoConstraints = false
        notesScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        let notesStack = UIFactory.vStack(spacing: 6, alignment: .leading, views: [
            notesHeaderLabel, UIFactory.divider(), notesScrollView
        ])
        notesScrollView.widthAnchor.constraint(equalTo: notesStack.widthAnchor).isActive = true
        notesCard.addAutoLayoutSubview(notesStack)
        notesStack.pinEdges(to: notesCard, insets: .init(top: 10, left: 12, bottom: 10, right: 12))

        // Progress bar
        progressBar.style = .bar
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.isIndeterminate = false
        progressBar.controlSize = .regular
        progressBar.isHidden = true

        // Actions
        skipVersionBtn.target = self
        skipVersionBtn.action = #selector(skipVersionClicked)

        openGitHubBtn.target = self
        openGitHubBtn.action = #selector(openGitHubClicked)

        copyBrewBtn.target = self
        copyBrewBtn.action = #selector(copyBrewClicked)

        secondaryBtn.target = self
        secondaryBtn.action = #selector(secondaryClicked)

        primaryBtn.target = self
        primaryBtn.action = #selector(primaryClicked)

        let footerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            skipVersionBtn,
            openGitHubBtn,
            copyBrewBtn,
            UIFactory.spacer(),
            secondaryBtn,
            primaryBtn,
        ])

        let mainStack = UIFactory.vStack(spacing: 12, alignment: .leading, views: [
            headerRow,
            liveGameBanner,
            notesCard,
            progressBar,
            statusLabel,
            UIFactory.divider(),
            footerRow,
        ])
        for v in [headerRow, liveGameBanner, notesCard, progressBar, statusLabel, footerRow] {
            v.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }

        view.addAutoLayoutSubview(mainStack)
        mainStack.pinEdges(to: view, insets: .init(top: 18, left: 20, bottom: 16, right: 20))
    }

    private func resolvedAppIconImage() -> NSImage? {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let name = isDark ? "AppIcon-Dark" : "AppIcon-Default"
        if let url = Bundle.module.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSApp.applicationIconImage
    }

    // MARK: - Store Binding & Rendering

    private func bindStore() {
        store.didChange
            .filter { $0 == .updates || $0 == .liveGame }
            .sink { [weak self] _ in
                self?.renderState()
            }
            .store(in: &cancellables)
    }

    private func renderState() {
        let updates = store.updates
        let currentTag = updates.currentVersion.displayTag
        let arch = updates.currentArchitecture
        let isInLiveMatch = store.accountSwitchBlocked

        liveGameBanner.isHidden = true
        skipVersionBtn.isHidden = true
        openGitHubBtn.isHidden = true
        copyBrewBtn.isHidden = true
        progressBar.isHidden = true
        progressBar.stopAnimation(nil)
        statusLabel.textColor = StudioTheme.secondaryText

        switch updates.state {
        case .idle:
            titleLabel.stringValue = "检查 OpenFoxGo 更新"
            subtitleLabel.stringValue = "当前版本：\(currentTag)（\(arch)） · 仓库：\(updates.repository)"
            versionPill.configure(text: currentTag, color: StudioTheme.secondaryText)
            notesCard.isHidden = true
            statusLabel.stringValue = "点击「立即检查」从 GitHub Releases 查询最新版本。"
            secondaryBtn.title = "关闭"
            secondaryBtn.isEnabled = true
            primaryBtn.title = "立即检查"
            primaryBtn.isEnabled = true
            primaryBtn.isHidden = false

        case .checking:
            titleLabel.stringValue = "正在检查更新…"
            let sourceText = updates.activeSourceLabel ?? "GitHub 官方直连"
            subtitleLabel.stringValue = "当前版本：\(currentTag)（\(arch)） · 通道：\(sourceText)"
            versionPill.configure(text: "检查中", color: StudioTheme.indigo)
            notesCard.isHidden = true
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            statusLabel.stringValue = "正在通过 \(sourceText) 获取最新版本信息（直连失败将自动切换国内加速节点）…"
            secondaryBtn.title = "关闭"
            secondaryBtn.isEnabled = true
            primaryBtn.title = "检查中…"
            primaryBtn.isEnabled = false
            primaryBtn.isHidden = false

        case .upToDate(let checkedAt):
            titleLabel.stringValue = "OpenFoxGo 已是最新版本"
            subtitleLabel.stringValue = "当前版本：\(currentTag)（\(arch)） · 检查时间：\(Self.formatTimestamp(checkedAt))"
            versionPill.configure(text: "已是最新", color: StudioTheme.jade)
            notesCard.isHidden = true
            statusLabel.stringValue = "您当前正在使用最新发布的 OpenFoxGo。"
            openGitHubBtn.isHidden = false
            secondaryBtn.title = "完成"
            secondaryBtn.isEnabled = true
            primaryBtn.title = "重新检查"
            primaryBtn.isEnabled = true
            primaryBtn.isHidden = false

        case .available(let release):
            configureReleaseHeaderAndNotes(release: release, currentTag: currentTag, arch: arch)
            liveGameBanner.isHidden = !isInLiveMatch
            skipVersionBtn.isHidden = false
            openGitHubBtn.isHidden = false

            if updates.installMode.supportsInPlaceInstall && release.zipAsset != nil {
                statusLabel.stringValue = "更新包将直接通过 HTTPS 下载，经 SHA-256 与代码签名双重校验后自动替换并重启。"
                secondaryBtn.title = "稍后提醒"
                secondaryBtn.isEnabled = true
                primaryBtn.title = "下载并安装更新"
                primaryBtn.isEnabled = true
                primaryBtn.isHidden = false
            } else {
                copyBrewBtn.isHidden = false
                switch updates.installMode {
                case .developmentBuild:
                    statusLabel.stringValue = "当前为源码开发运行模式，不支持原地覆盖安装。请前往 GitHub 发布页下载安装包，或使用 Homebrew 升级。"
                case .unwritableBundle(let url):
                    statusLabel.stringValue = "应用所在目录（\(url.deletingLastPathComponent().path)）当前不可写或处于系统隔离区，请前往 GitHub 发布页下载或使用 Homebrew 升级。"
                case .inPlaceBundle:
                    statusLabel.stringValue = "该版本未附带当前架构（\(arch)）的 .zip 自动更新包，请前往 GitHub 发布页手动下载。"
                }
                secondaryBtn.title = "关闭"
                secondaryBtn.isEnabled = true
                primaryBtn.title = "前往发布页下载"
                primaryBtn.isEnabled = true
                primaryBtn.isHidden = false
            }

        case .downloading(let release, let progress, let received, let total):
            configureReleaseHeaderAndNotes(release: release, currentTag: currentTag, arch: arch)
            let sourcePrefix = updates.activeSourceLabel.map { "[\($0)] " } ?? ""
            progressBar.isHidden = false
            progressBar.isIndeterminate = total <= 0
            if total <= 0 {
                progressBar.startAnimation(nil)
                statusLabel.stringValue = "\(sourcePrefix)正在下载更新包… \(Self.formatBytes(received))"
            } else {
                progressBar.doubleValue = progress
                let pct = Int((progress * 100).rounded())
                statusLabel.stringValue = "\(sourcePrefix)正在下载更新包… \(Self.formatBytes(received)) / \(Self.formatBytes(total))（\(pct)%）"
            }
            secondaryBtn.title = "取消下载"
            secondaryBtn.isEnabled = true
            primaryBtn.title = "下载中…"
            primaryBtn.isEnabled = false
            primaryBtn.isHidden = false

        case .verifying(let release):
            configureReleaseHeaderAndNotes(release: release, currentTag: currentTag, arch: arch)
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            statusLabel.stringValue = "正在校验 SHA-256 哈希完整性…"
            secondaryBtn.title = "取消"
            secondaryBtn.isEnabled = true
            primaryBtn.title = "校验中…"
            primaryBtn.isEnabled = false
            primaryBtn.isHidden = false

        case .installing(let release):
            configureReleaseHeaderAndNotes(release: release, currentTag: currentTag, arch: arch)
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            statusLabel.stringValue = "正在解压应用包、校验签名并准备无缝重启…"
            secondaryBtn.title = "关闭"
            secondaryBtn.isEnabled = false
            primaryBtn.title = "安装中…"
            primaryBtn.isEnabled = false
            primaryBtn.isHidden = false

        case .readyToRelaunch(let release):
            configureReleaseHeaderAndNotes(release: release, currentTag: currentTag, arch: arch)
            progressBar.isHidden = false
            progressBar.isIndeterminate = true
            progressBar.startAnimation(nil)
            statusLabel.stringValue = "更新已就绪，正在退出并重新启动 OpenFoxGo \(release.version.displayTag)…"
            secondaryBtn.title = "关闭"
            secondaryBtn.isEnabled = false
            primaryBtn.title = "重启中…"
            primaryBtn.isEnabled = false
            primaryBtn.isHidden = false

        case .failed(let message):
            titleLabel.stringValue = "检查或安装更新失败"
            subtitleLabel.stringValue = "当前版本：\(currentTag)（\(arch)）"
            versionPill.configure(text: "出错", color: StudioTheme.vermilion)
            notesCard.isHidden = true
            statusLabel.textColor = StudioTheme.vermilion
            statusLabel.stringValue = message
            openGitHubBtn.isHidden = false
            secondaryBtn.title = "关闭"
            secondaryBtn.isEnabled = true
            primaryBtn.title = "重试检查"
            primaryBtn.isEnabled = true
            primaryBtn.isHidden = false
        }
    }

    private func configureReleaseHeaderAndNotes(release: AppReleaseInfo, currentTag: String, arch: String) {
        titleLabel.stringValue = "发现新版本 OpenFoxGo \(release.version.displayTag)"
        var metaParts: [String] = ["\(currentTag) → \(release.version.displayTag)", arch]
        if let size = release.zipAsset?.size, size > 0 {
            metaParts.append(Self.formatBytes(size))
        }
        if let date = release.publishedAt {
            metaParts.append("发布于 \(Self.formatDate(date))")
        }
        subtitleLabel.stringValue = metaParts.joined(separator: " · ")
        versionPill.configure(text: "可升级", color: StudioTheme.jade)

        notesCard.isHidden = false
        notesHeaderLabel.stringValue = "\(release.name) 更新说明"
        let notes = release.releaseNotes.isEmpty
            ? "该版本暂无详细发布说明，点击左下角「在 GitHub 查看」可浏览完整提交记录。"
            : release.releaseNotes
        if notesTextView.string != notes {
            notesTextView.string = notes
        }
    }

    // MARK: - Actions

    @objc private func primaryClicked() {
        switch store.updates.state {
        case .idle, .upToDate, .failed:
            Task { [weak self] in
                await self?.store.updates.checkForUpdates(userInitiated: true)
            }
        case .available(let release):
            if store.updates.installMode.supportsInPlaceInstall && release.zipAsset != nil {
                store.updates.startDownloadAndInstall()
            } else {
                NSWorkspace.shared.open(release.htmlURL)
            }
        default:
            break
        }
    }

    @objc private func secondaryClicked() {
        switch store.updates.state {
        case .downloading, .verifying:
            store.updates.cancelActiveTask()
        default:
            dismiss(nil)
        }
    }

    @objc private func skipVersionClicked() {
        if case .available(let release) = store.updates.state {
            store.updates.skipVersion(release.version)
            dismiss(nil)
        }
    }

    @objc private func openGitHubClicked() {
        let url = store.updates.availableRelease?.htmlURL ?? store.updates.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    @objc private func copyBrewClicked() {
        let cmd = store.updates.homebrewUpgradeCommand
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        store.context.showToast("已拷贝命令：\(cmd)")
    }

    // MARK: - Formatting Helpers

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private static func formatDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: date)
    }
}
