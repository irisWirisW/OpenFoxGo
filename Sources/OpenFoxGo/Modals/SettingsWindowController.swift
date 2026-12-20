import AppKit
import Combine
import Foundation
import YehuGoKit

/// Top-level categories shown in the native macOS Settings window (`⌘,`).
enum SettingsTab: Int, CaseIterable {
    case general = 0
    case gameplay = 1
    case audio = 2
    case ai = 3
    case network = 4

    var title: String {
        switch self {
        case .general: return "通用与外观"
        case .gameplay: return "对弈与交互"
        case .audio: return "音效与提醒"
        case .ai: return "AI 与可视化"
        case .network: return "网络与数据"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .gameplay: return "circle.grid.3x3"
        case .audio: return "speaker.wave.2"
        case .ai: return "sparkles"
        case .network: return "network"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        switch self {
        case .general: return NSToolbarItem.Identifier("openfoxgo.settings.tab.general")
        case .gameplay: return NSToolbarItem.Identifier("openfoxgo.settings.tab.gameplay")
        case .audio: return NSToolbarItem.Identifier("openfoxgo.settings.tab.audio")
        case .ai: return NSToolbarItem.Identifier("openfoxgo.settings.tab.ai")
        case .network: return NSToolbarItem.Identifier("openfoxgo.settings.tab.network")
        }
    }

    static func from(toolbarIdentifier: NSToolbarItem.Identifier) -> SettingsTab? {
        allCases.first { $0.toolbarIdentifier == toolbarIdentifier }
    }
}

/// Flipped container so scrollable Settings panes always anchor cleanly to the top.
private final class FlippedSettingsContentView: NSView {
    override var isFlipped: Bool { true }
}

/// Native macOS AppKit Settings window (`⌘,`) with `.preference` toolbar navigation,
/// instant live apply, and full persistence backed by `AppStore` and `DemoCredentialStore`.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let store: AppStore
    private let onOpenAccountOrLogin: () -> Void
    private let onOpenDiagnosticsTab: (Int) -> Void
    private let onOpenUpdateSheet: () -> Void

    private var cancellables = Set<AnyCancellable>()
    private var activeTab: SettingsTab = .general
    private var isReloadingUI = false
    private var volumeSaveTask: Task<Void, Never>?

    private let contentHost = NSView()
    private var paneViews: [SettingsTab: NSView] = [:]

    // MARK: - Pane 0: General & Appearance
    private let appearanceSegment = NSSegmentedControl(
        labels: AppAppearanceMode.allCases.map(\.displayName),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let boardThemeSegment = NSSegmentedControl(
        labels: BoardAppearanceTheme.allCases.map(\.displayName),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let coordStylePopup = NSPopUpButton()
    private let accountStatusPill = PillBadge(text: "离线摆棋", color: StudioTheme.secondaryText)
    private let accountSummaryLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 2)
    private let accountManageBtn = UIFactory.button(title: "登录 / 账号管理…", symbol: "person.crop.circle", controlSize: .small)
    private let rememberCredsCheck = NSButton(checkboxWithTitle: "记住登录账号与会话凭据（仅存本机 0600 权限文件）", target: nil, action: nil)
    private let autoLoginCheck = NSButton(checkboxWithTitle: "启动应用时自动登录上次账号", target: nil, action: nil)
    private let updateStatusPill = PillBadge(text: "v0.1.0", color: StudioTheme.secondaryText)
    private let updateSummaryLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 2)
    private let checkUpdatesBtn = UIFactory.button(title: "检查更新…", symbol: "arrow.triangle.2.circlepath", controlSize: .small)
    private let autoCheckUpdatesCheck = NSButton(checkboxWithTitle: "启动时自动检查 GitHub Releases 新版本（每 12 小时至多检查一次）", target: nil, action: nil)

    // MARK: - Pane 1: Gameplay & Board Interaction
    private let requireConfirmCheck = NSButton(checkboxWithTitle: "实时对弈开启二次点击确认落子（防止误触滑标）", target: nil, action: nil)
    private let showMoveNumsCheck = NSButton(checkboxWithTitle: "棋盘默认显示手数编号 (⌘N)", target: nil, action: nil)
    private let hoverPVModePopup = NSPopUpButton()
    private let hoverPVHintLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 2)
    private let sandboxSizeSegment = NSSegmentedControl(
        labels: ["9×9 小棋盘", "13×13 中棋盘", "19×19 标准棋盘"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let autoPlaySpeedPopup = NSPopUpButton()

    private let sandboxBoardSizes = [9, 13, 19]
    private let autoPlaySpeedOptions: [(seconds: Double, title: String)] = [
        (0.5, "0.5 秒 / 手（快速）"),
        (1.0, "1.0 秒 / 手（标准）"),
        (1.5, "1.5 秒 / 手（适中）"),
        (2.0, "2.0 秒 / 手（慢速）"),
        (3.0, "3.0 秒 / 手（精读）"),
    ]

    // MARK: - Pane 2: Audio & Alerts
    private let soundEnabledCheck = NSButton(checkboxWithTitle: "开启棋盘与对局音效 (⇧⌘M)", target: nil, action: nil)
    private let volumeSlider = NSSlider(value: 72, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let volumeValueLabel = UIFactory.label("72%", size: 12, weight: .medium, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let stoneSoundCheck = NSButton(checkboxWithTitle: "落子与提子木质声效", target: nil, action: nil)
    private let gameStartSoundCheck = NSButton(checkboxWithTitle: "对局开始提示音", target: nil, action: nil)
    private let turnChimeCheck = NSButton(checkboxWithTitle: "轮到我方落子与终局提示音", target: nil, action: nil)
    private let byoyomiTickCheck = NSButton(checkboxWithTitle: "读秒倒计时滴答音（最后 10 秒）", target: nil, action: nil)
    private let voiceCountdownCheck = NSButton(checkboxWithTitle: "中文语音读秒播报（10~1 倒数与最后一次读秒提醒）", target: nil, action: nil)
    private let autoSaveFinishedCheck = NSButton(checkboxWithTitle: "终局自动保存 SGF 棋谱到本地存档目录", target: nil, action: nil)
    private let autoQueueReviewCheck = NSButton(checkboxWithTitle: "终局自动加入后台 KataGo 复盘队列", target: nil, action: nil)
    private let autoRejoinReconnectCheck = NSButton(checkboxWithTitle: "断线重连后自动拉回进行中的对局", target: nil, action: nil)
    private let desktopNotificationsCheck = NSButton(checkboxWithTitle: "启用 macOS 桌面原生通知与 Dock 角标提醒（约战/轮到落子/私聊）", target: nil, action: nil)
    private var previewAudioButtons: [NSButton] = []

    // MARK: - Pane 3: AI & Board Visualization
    private let autoAnalyzePlayCheck = NSButton(checkboxWithTitle: "对弈", target: nil, action: nil)
    private let autoAnalyzeSpectateCheck = NSButton(checkboxWithTitle: "观战", target: nil, action: nil)
    private let autoAnalyzeArchiveCheck = NSButton(checkboxWithTitle: "打谱", target: nil, action: nil)
    private let localAnalysisCheck = NSButton(checkboxWithTitle: "启用本地 AI 引擎分析", target: nil, action: nil)
    private let remoteAnalysisCheck = NSButton(checkboxWithTitle: "启用野狐远端云 AI 局势分析（关闭后不请求云端）", target: nil, action: nil)
    private let overlayCandidatesCheck = NSButton(checkboxWithTitle: "推荐选点", target: nil, action: nil)
    private let overlayLocalTerritoryCheck = NSButton(checkboxWithTitle: "本地领地", target: nil, action: nil)
    private let overlayRemoteTerritoryCheck = NSButton(checkboxWithTitle: "远端云领地", target: nil, action: nil)
    private let policyHeatmapCheck = NSButton(checkboxWithTitle: "Policy 先验热力图", target: nil, action: nil)
    private let ownershipStdevCheck = NSButton(checkboxWithTitle: "领地不确定度 (Stdev)", target: nil, action: nil)
    private let deadStoneCheck = NSButton(checkboxWithTitle: "死子 × 标记", target: nil, action: nil)
    private let openEngineCenterBtn = UIFactory.button(
        title: "打开引擎与模型管理…",
        symbol: "square.stack.3d.up",
        prominent: true,
        controlSize: .small,
        tint: StudioTheme.indigo
    )

    // MARK: - Pane 4: Network, Logs & Data
    private let networkStatusPill = PillBadge(text: "离线", color: StudioTheme.secondaryText)
    private let networkDetailLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 2)
    private let autoReconnectCheck = NSButton(checkboxWithTitle: "断线自动指数退避重连 (1s → 15s)", target: nil, action: nil)
    private let reconnectNowBtn = UIFactory.button(title: "立即重连网关", symbol: "arrow.triangle.2.circlepath", controlSize: .small)
    private let configPathLabel = UIFactory.label(DemoCredentialStore.storageFileURL.path, size: 11, color: StudioTheme.secondaryText, monospaced: true, lines: 2)
    private let logPathLabel = UIFactory.label(YehuGoLogger.shared.logFileURL.path, size: 11, color: StudioTheme.secondaryText, monospaced: true, lines: 2)
    private let clearCredsBtn = UIFactory.button(title: "清除已保存的登录凭据…", symbol: "key.slash", destructive: true, controlSize: .small)
    private let resetPrefsBtn = UIFactory.button(title: "恢复默认偏好设置…", symbol: "arrow.counterclockwise", controlSize: .small)

    init(
        store: AppStore,
        onOpenAccountOrLogin: @escaping () -> Void,
        onOpenDiagnosticsTab: @escaping (Int) -> Void,
        onOpenUpdateSheet: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onOpenAccountOrLogin = onOpenAccountOrLogin
        self.onOpenDiagnosticsTab = onOpenDiagnosticsTab
        self.onOpenUpdateSheet = onOpenUpdateSheet

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 550),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "设置 — \(SettingsTab.general.title)"
        window.minSize = NSSize(width: 640, height: 460)
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false

        super.init(window: window)

        setupToolbar()
        setupContentHost()
        buildAllPanes()
        bindStore()
        selectTab(.general)
        reloadFromStore()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        volumeSaveTask?.cancel()
    }

    // MARK: - Public API

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        reloadFromStore()
    }

    func selectTab(_ tab: SettingsTab) {
        activeTab = tab
        window?.title = "设置 — \(tab.title)"
        window?.toolbar?.selectedItemIdentifier = tab.toolbarIdentifier

        for sub in contentHost.subviews {
            sub.removeFromSuperview()
        }
        if let pane = paneViews[tab] {
            contentHost.addAutoLayoutSubview(pane)
            pane.pinEdges(to: contentHost)
        }
        reloadFromStore()
    }

    func selectTab(index: Int) {
        selectTab(SettingsTab(rawValue: index) ?? .general)
    }

    // MARK: - Window Chrome & Pane Construction

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("OpenFoxGoSettingsToolbar"))
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window?.toolbar = toolbar
    }

    private func setupContentHost() {
        let root = NSView()
        root.addAutoLayoutSubview(contentHost)
        contentHost.pinEdges(to: root)
        window?.contentView = root
    }

    private func buildAllPanes() {
        paneViews[.general] = makeScrollablePane(cards: [buildAppearanceCard(), buildStartupAccountCard(), buildSoftwareUpdateCard()])
        paneViews[.gameplay] = makeScrollablePane(cards: [buildMoveInteractionCard(), buildPracticeAndArchiveCard()])
        paneViews[.audio] = makeScrollablePane(cards: [buildMasterAudioCard(), buildAudioCategoriesCard()])
        paneViews[.ai] = makeScrollablePane(cards: [buildAnalysisSwitchesCard(), buildExternalEngineEntryCard()])
        paneViews[.network] = makeScrollablePane(cards: [buildNetworkStabilityCard(), buildStorageLogsCard(), buildResetCard()])
    }

    private func makeScrollablePane(cards: [NSView]) -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true

        let doc = FlippedSettingsContentView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIFactory.vStack(spacing: 14, alignment: .leading, views: cards)
        for card in cards {
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        doc.addAutoLayoutSubview(stack)
        stack.pinEdges(to: doc, insets: .init(top: 16, left: 20, bottom: 20, right: 20))

        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        return scroll
    }

    private func makeSectionCard(title: String, subtitle: String? = nil, trailingBadge: NSView? = nil, rows: [NSView]) -> CardView {
        let card = CardView()
        card.cornerRadius = 11

        let titleLabel = UIFactory.label(title, size: 13, weight: .semibold)
        var headerLeftViews: [NSView] = [titleLabel]
        if let subtitle, !subtitle.isEmpty {
            headerLeftViews.append(UIFactory.label(subtitle, size: 11, color: StudioTheme.secondaryText, lines: 2))
        }
        let headerLeft = UIFactory.vStack(spacing: 2, alignment: .leading, views: headerLeftViews)
        var headerRowViews: [NSView] = [headerLeft, UIFactory.spacer()]
        if let trailingBadge {
            headerRowViews.append(trailingBadge)
        }
        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: headerRowViews)

        let divider = UIFactory.divider()
        var allViews: [NSView] = [headerRow, divider]
        allViews.append(contentsOf: rows)

        let stack = UIFactory.vStack(spacing: 10, alignment: .leading, views: allViews)
        for v in allViews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        card.addAutoLayoutSubview(stack)
        stack.pinEdges(to: card, insets: .init(top: 13, left: 15, bottom: 14, right: 15))
        return card
    }

    private func makeFormRow(label: String, control: NSView, hint: String? = nil, hintLabel: NSTextField? = nil) -> NSView {
        let titleLabel = UIFactory.label(label, size: 12, weight: .medium, color: StudioTheme.secondaryText)
        titleLabel.alignment = .right
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.widthAnchor.constraint(equalToConstant: 124).isActive = true

        let resolvedHint: NSTextField?
        if let hintLabel {
            resolvedHint = hintLabel
        } else if let hint, !hint.isEmpty {
            resolvedHint = UIFactory.label(hint, size: 11, color: StudioTheme.tertiaryText, lines: 2)
        } else {
            resolvedHint = nil
        }

        if let resolvedHint {
            let controlLine = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [control, UIFactory.spacer()])
            let rightCol = UIFactory.vStack(spacing: 4, alignment: .leading, views: [controlLine, resolvedHint])
            controlLine.widthAnchor.constraint(equalTo: rightCol.widthAnchor).isActive = true
            resolvedHint.widthAnchor.constraint(equalTo: rightCol.widthAnchor).isActive = true
            return UIFactory.hStack(spacing: 12, alignment: .top, views: [titleLabel, rightCol])
        } else {
            return UIFactory.hStack(spacing: 12, alignment: .centerY, views: [titleLabel, control, UIFactory.spacer()])
        }
    }

    // MARK: - Pane 0 Builders: General & Appearance

    private func buildAppearanceCard() -> CardView {
        appearanceSegment.segmentStyle = .rounded
        appearanceSegment.controlSize = .regular
        appearanceSegment.target = self
        appearanceSegment.action = #selector(appearanceChanged)

        boardThemeSegment.segmentStyle = .rounded
        boardThemeSegment.controlSize = .regular
        boardThemeSegment.target = self
        boardThemeSegment.action = #selector(boardThemeChanged)

        coordStylePopup.controlSize = .regular
        coordStylePopup.removeAllItems()
        for style in BoardCoordinateStyle.allCases {
            coordStylePopup.addItem(withTitle: style.displayName)
        }
        coordStylePopup.target = self
        coordStylePopup.action = #selector(coordStyleChanged)

        return makeSectionCard(
            title: "外观与棋盘显示",
            subtitle: "即时生效，同步应用于对弈与打谱复盘",
            rows: [
                makeFormRow(label: "应用界面主题", control: appearanceSegment),
                makeFormRow(label: "棋盘材质风格", control: boardThemeSegment),
                makeFormRow(label: "棋盘边缘坐标", control: coordStylePopup),
            ]
        )
    }

    private func buildStartupAccountCard() -> CardView {
        accountManageBtn.target = self
        accountManageBtn.action = #selector(openAccountSheet)

        rememberCredsCheck.controlSize = .regular
        rememberCredsCheck.target = self
        rememberCredsCheck.action = #selector(rememberCredsToggled)

        autoLoginCheck.controlSize = .regular
        autoLoginCheck.target = self
        autoLoginCheck.action = #selector(autoLoginToggled)

        let statusRow = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            accountSummaryLabel,
            UIFactory.spacer(),
            accountManageBtn,
        ])

        return makeSectionCard(
            title: "启动与账号会话",
            trailingBadge: accountStatusPill,
            rows: [
                statusRow,
                UIFactory.divider(),
                rememberCredsCheck,
                autoLoginCheck,
            ]
        )
    }

    private func buildSoftwareUpdateCard() -> CardView {
        checkUpdatesBtn.target = self
        checkUpdatesBtn.action = #selector(checkUpdatesClicked)

        autoCheckUpdatesCheck.controlSize = .regular
        autoCheckUpdatesCheck.target = self
        autoCheckUpdatesCheck.action = #selector(autoCheckUpdatesToggled)

        let topRow = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            updateSummaryLabel,
            UIFactory.spacer(),
            checkUpdatesBtn,
        ])

        return makeSectionCard(
            title: "软件更新",
            subtitle: "基于 GitHub Releases 与 SHA-256 完整性校验的一键原位更新",
            trailingBadge: updateStatusPill,
            rows: [
                topRow,
                UIFactory.divider(),
                autoCheckUpdatesCheck,
            ]
        )
    }

    // MARK: - Pane 1 Builders: Gameplay & Interaction

    private func buildMoveInteractionCard() -> CardView {
        requireConfirmCheck.controlSize = .regular
        requireConfirmCheck.target = self
        requireConfirmCheck.action = #selector(requireConfirmToggled)

        showMoveNumsCheck.controlSize = .regular
        showMoveNumsCheck.target = self
        showMoveNumsCheck.action = #selector(showMoveNumsToggled)

        hoverPVModePopup.controlSize = .regular
        hoverPVModePopup.removeAllItems()
        for mode in BoardHoverPVMode.allCases {
            hoverPVModePopup.addItem(withTitle: mode.displayName)
        }
        hoverPVModePopup.target = self
        hoverPVModePopup.action = #selector(hoverPVModeChanged)

        return makeSectionCard(
            title: "落子确认与 AI 变化图交互",
            subtitle: "优化落子流畅度，避免 AI 变化图或误触影响实战",
            rows: [
                requireConfirmCheck,
                showMoveNumsCheck,
                UIFactory.divider(),
                makeFormRow(label: "落子时选点悬停", control: hoverPVModePopup, hintLabel: hoverPVHintLabel),
            ]
        )
    }

    private func buildPracticeAndArchiveCard() -> CardView {
        sandboxSizeSegment.segmentStyle = .rounded
        sandboxSizeSegment.controlSize = .regular
        sandboxSizeSegment.target = self
        sandboxSizeSegment.action = #selector(sandboxSizeChanged)

        autoPlaySpeedPopup.controlSize = .regular
        autoPlaySpeedPopup.removeAllItems()
        for opt in autoPlaySpeedOptions {
            autoPlaySpeedPopup.addItem(withTitle: opt.title)
        }
        autoPlaySpeedPopup.target = self
        autoPlaySpeedPopup.action = #selector(autoPlaySpeedChanged)

        return makeSectionCard(
            title: "摆棋与打谱",
            rows: [
                makeFormRow(
                    label: "默认摆棋路数",
                    control: sandboxSizeSegment,
                    hint: "启动应用或本地空棋盘时自动采用所选路数"
                ),
                makeFormRow(label: "自动打谱速度", control: autoPlaySpeedPopup),
            ]
        )
    }

    // MARK: - Pane 2 Builders: Audio & Alerts

    private func buildMasterAudioCard() -> CardView {
        soundEnabledCheck.controlSize = .regular
        soundEnabledCheck.target = self
        soundEnabledCheck.action = #selector(soundEnabledToggled)

        volumeSlider.isContinuous = true
        volumeSlider.translatesAutoresizingMaskIntoConstraints = false
        volumeSlider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeSliderChanged)

        volumeValueLabel.alignment = .right
        volumeValueLabel.translatesAutoresizingMaskIntoConstraints = false
        volumeValueLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true

        let previewBtn = makePreviewButton(title: "试听音量", selector: #selector(previewStoneSound))
        let volumeRow = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            volumeSlider,
            volumeValueLabel,
            previewBtn,
        ])

        return makeSectionCard(
            title: "全局音量与开关",
            subtitle: "所有木质落子、提子与读秒音效由原生 AVAudioEngine 实时合成",
            rows: [
                soundEnabledCheck,
                makeFormRow(label: "主音量", control: volumeRow),
            ]
        )
    }

    private func buildAudioCategoriesCard() -> CardView {
        stoneSoundCheck.target = self
        stoneSoundCheck.action = #selector(stoneSoundToggled)

        gameStartSoundCheck.target = self
        gameStartSoundCheck.action = #selector(gameStartSoundToggled)

        turnChimeCheck.target = self
        turnChimeCheck.action = #selector(turnChimeToggled)

        byoyomiTickCheck.target = self
        byoyomiTickCheck.action = #selector(byoyomiTickToggled)

        voiceCountdownCheck.target = self
        voiceCountdownCheck.action = #selector(voiceCountdownToggled)

        let row1 = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            stoneSoundCheck,
            UIFactory.spacer(),
            makePreviewButton(title: "试听落子", selector: #selector(previewStoneSound)),
            makePreviewButton(title: "试听提子", selector: #selector(previewCaptureSound)),
        ])
        let row2 = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            gameStartSoundCheck,
            UIFactory.spacer(),
            makePreviewButton(title: "试听开局", selector: #selector(previewGameStartSound)),
        ])
        let row3 = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            turnChimeCheck,
            UIFactory.spacer(),
            makePreviewButton(title: "试听提示", selector: #selector(previewTurnChimeSound)),
        ])
        let row4 = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            byoyomiTickCheck,
            UIFactory.spacer(),
            makePreviewButton(title: "试听读秒", selector: #selector(previewByoyomiSound)),
        ])
        let row5 = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            voiceCountdownCheck,
            UIFactory.spacer(),
        ])

        return makeSectionCard(
            title: "分场景音效提醒",
            rows: [row1, row2, row3, row4, row5]
        )
    }

    private func makePreviewButton(title: String, selector: Selector) -> NSButton {
        let btn = UIFactory.button(title: title, symbol: "play.fill", controlSize: .small, target: self, action: selector)
        previewAudioButtons.append(btn)
        return btn
    }

    // MARK: - Pane 3 Builders: AI & Board Visualization

    private func buildAnalysisSwitchesCard() -> CardView {
        for chk in [autoAnalyzePlayCheck, autoAnalyzeSpectateCheck, autoAnalyzeArchiveCheck] {
            chk.target = self
            chk.action = #selector(autoAnalyzeSceneToggled)
        }
        autoAnalyzePlayCheck.toolTip = "在线对弈与本地摆棋/人机对练时逐手自动分析"
        autoAnalyzeSpectateCheck.toolTip = "观看在线直播对局时逐手自动分析"
        autoAnalyzeArchiveCheck.toolTip = "棋谱复盘与试下变化时逐手自动分析"

        let autoScenesRow = UIFactory.hStack(spacing: 18, alignment: .centerY, views: [
            autoAnalyzePlayCheck,
            autoAnalyzeSpectateCheck,
            autoAnalyzeArchiveCheck,
        ])

        localAnalysisCheck.target = self
        localAnalysisCheck.action = #selector(localAnalysisToggled)

        remoteAnalysisCheck.target = self
        remoteAnalysisCheck.action = #selector(remoteAnalysisToggled)

        for chk in [overlayCandidatesCheck, overlayLocalTerritoryCheck, overlayRemoteTerritoryCheck] {
            chk.target = self
            chk.action = #selector(overlayLayerToggled)
        }
        overlayCandidatesCheck.toolTip = "在棋盘上显示本地 AI 候选推荐选点与胜率"
        overlayLocalTerritoryCheck.toolTip = "在棋盘上显示本地 AI 实空归属色块"
        overlayRemoteTerritoryCheck.toolTip = "在棋盘上显示远端野狐云局势领地色块"

        policyHeatmapCheck.target = self
        policyHeatmapCheck.action = #selector(policyHeatmapToggled)

        ownershipStdevCheck.target = self
        ownershipStdevCheck.action = #selector(ownershipStdevToggled)

        deadStoneCheck.target = self
        deadStoneCheck.action = #selector(deadStoneToggled)

        let primaryOverlayRow = UIFactory.hStack(spacing: 18, alignment: .centerY, views: [
            overlayCandidatesCheck,
            overlayLocalTerritoryCheck,
            overlayRemoteTerritoryCheck,
        ])
        let extraOverlayRow = UIFactory.hStack(spacing: 18, alignment: .centerY, views: [
            policyHeatmapCheck,
            ownershipStdevCheck,
            deadStoneCheck,
        ])
        let overlayGroupStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            primaryOverlayRow,
            extraOverlayRow,
        ])

        return makeSectionCard(
            title: "局势分析与棋盘可视化",
            subtitle: "按需多选自动跟算场景、分析数据源与棋盘叠加图层",
            rows: [
                makeFormRow(
                    label: "逐手自动分析",
                    control: autoScenesRow,
                    hint: "可多选需要自动跟算的场景；未勾选场景不会自动消耗算力，仍可手动点击分析"
                ),
                UIFactory.divider(),
                localAnalysisCheck,
                remoteAnalysisCheck,
                UIFactory.divider(),
                makeFormRow(
                    label: "棋盘叠加图层",
                    control: overlayGroupStack,
                    hint: "可自由多选叠加在棋盘上的 AI 图层；全部取消勾选即隐藏所有棋盘 AI 标记"
                ),
            ]
        )
    }

    private func buildExternalEngineEntryCard() -> CardView {
        openEngineCenterBtn.target = self
        openEngineCenterBtn.action = #selector(openEngineCenterClicked)

        let row = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            openEngineCenterBtn,
            UIFactory.spacer(),
        ])

        return makeSectionCard(
            title: "本地引擎与神经网络模型",
            subtitle: "神经网络模型管理（Application Support 托管与在线下载）及引擎参数调整已合并至独立窗口",
            rows: [row]
        )
    }

    // MARK: - Pane 4 Builders: Network, Logs & Data

    private func buildNetworkStabilityCard() -> CardView {
        autoReconnectCheck.target = self
        autoReconnectCheck.action = #selector(autoReconnectToggled)

        autoRejoinReconnectCheck.target = self
        autoRejoinReconnectCheck.action = #selector(autoRejoinReconnectToggled)

        autoSaveFinishedCheck.target = self
        autoSaveFinishedCheck.action = #selector(autoSaveFinishedToggled)

        autoQueueReviewCheck.target = self
        autoQueueReviewCheck.action = #selector(autoQueueReviewToggled)

        desktopNotificationsCheck.target = self
        desktopNotificationsCheck.action = #selector(desktopNotificationsToggled)

        reconnectNowBtn.target = self
        reconnectNowBtn.action = #selector(reconnectNowClicked)

        let openDiagBtn = UIFactory.button(title: "打开工程诊断与抓包台 (⌘D)", symbol: "waveform.path.ecg.rectangle", controlSize: .small, target: self, action: #selector(openDiagnosticsClicked))

        let actionRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            reconnectNowBtn,
            openDiagBtn,
            UIFactory.spacer(),
        ])

        return makeSectionCard(
            title: "网关连接、终局自动化与通知",
            trailingBadge: networkStatusPill,
            rows: [
                networkDetailLabel,
                autoReconnectCheck,
                autoRejoinReconnectCheck,
                autoSaveFinishedCheck,
                autoQueueReviewCheck,
                desktopNotificationsCheck,
                actionRow,
            ]
        )
    }

    private func buildStorageLogsCard() -> CardView {
        configPathLabel.isSelectable = true
        logPathLabel.isSelectable = true

        let revealConfigBtn = UIFactory.button(title: "在 Finder 中显示", symbol: "folder", controlSize: .small, target: self, action: #selector(revealConfigInFinder))
        let revealLogBtn = UIFactory.button(title: "在 Finder 中显示", symbol: "folder", controlSize: .small, target: self, action: #selector(revealLogInFinder))
        let viewLogBtn = UIFactory.button(title: "查看实时日志", symbol: "doc.text", controlSize: .small, target: self, action: #selector(openLogsTab))

        let configRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            configPathLabel,
            UIFactory.spacer(),
            revealConfigBtn,
        ])
        let logRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            logPathLabel,
            UIFactory.spacer(),
            viewLogBtn,
            revealLogBtn,
        ])

        return makeSectionCard(
            title: "配置文件与运行日志",
            subtitle: "配置文件以 0600 仅本机用户可读权限保存，日志自动脱敏凭据与令牌",
            rows: [
                UIFactory.label("偏好与凭据存储", size: 11, weight: .semibold, color: StudioTheme.secondaryText),
                configRow,
                UIFactory.divider(),
                UIFactory.label("SDK 运行日志文件", size: 11, weight: .semibold, color: StudioTheme.secondaryText),
                logRow,
            ]
        )
    }

    private func buildResetCard() -> CardView {
        clearCredsBtn.target = self
        clearCredsBtn.action = #selector(clearCredentialsClicked)

        resetPrefsBtn.target = self
        resetPrefsBtn.action = #selector(resetPreferencesClicked)

        let row = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            resetPrefsBtn,
            clearCredsBtn,
            UIFactory.spacer(),
        ])
        let note = UIFactory.label(
            "「恢复默认偏好设置」会重置外观、交互、音效与 AI 开关，不会删除已保存的登录账号与 KataGo 路径。",
            size: 11,
            color: StudioTheme.tertiaryText,
            lines: 2
        )

        return makeSectionCard(
            title: "数据清理与恢复默认",
            rows: [row, note]
        )
    }

    // MARK: - Store Binding & State Sync

    private func bindStore() {
        store.didChange
            .filter { $0 == .settings || $0 == .auth || $0 == .liveGame || $0 == .archive || $0 == .diagnostics || $0 == .updates }
            .sink { [weak self] _ in
                guard let self, self.window?.isVisible == true else { return }
                self.reloadFromStore()
            }
            .store(in: &cancellables)
    }

    private func reloadFromStore() {
        isReloadingUI = true
        defer { isReloadingUI = false }

        // Pane 0: General & Appearance
        if let idx = AppAppearanceMode.allCases.firstIndex(of: store.settings.appAppearance) {
            appearanceSegment.selectedSegment = idx
        }
        if let idx = BoardAppearanceTheme.allCases.firstIndex(of: store.settings.boardTheme) {
            boardThemeSegment.selectedSegment = idx
        }
        if let idx = BoardCoordinateStyle.allCases.firstIndex(of: store.settings.coordinateStyle) {
            coordStylePopup.selectItem(at: idx)
        }

        if store.context.isConnectedFGW {
            accountStatusPill.configure(text: "已登录 · 在线", color: StudioTheme.jade)
            let rankStr = store.context.myUserPanel?.rankDisplay ?? ""
            let suffix = rankStr.isEmpty ? "UID \(store.context.myUID)" : "\(rankStr) · UID \(store.context.myUID)"
            accountSummaryLabel.stringValue = "当前账号：\(store.context.myNickname)（\(suffix)）"
            accountManageBtn.title = "账号详情…"
        } else if store.isReconnectingFGW {
            accountStatusPill.configure(text: "重连中", color: StudioTheme.amber)
            accountSummaryLabel.stringValue = store.reconnectStatusText.isEmpty ? "正在重新连接 FGW 网关…" : store.reconnectStatusText
            accountManageBtn.title = "登录 / 账号…"
        } else {
            accountStatusPill.configure(text: "未登录", color: StudioTheme.secondaryText)
            if !store.context.savedCredentials.lastUID.isEmpty {
                let lastNick = store.context.savedCredentials.lastNickname.isEmpty ? store.context.savedCredentials.lastUID : store.context.savedCredentials.lastNickname
                accountSummaryLabel.stringValue = "离线摆棋模式 · 上次登录：\(lastNick)"
            } else {
                accountSummaryLabel.stringValue = "当前为离线摆棋模式，登录后可在线匹配、观战与同步棋谱"
            }
            accountManageBtn.title = "登录野狐…"
        }

        rememberCredsCheck.state = store.context.savedCredentials.rememberCredentials ? .on : .off
        autoLoginCheck.state = (store.context.savedCredentials.rememberCredentials && store.context.savedCredentials.autoLoginOnLaunch) ? .on : .off
        autoLoginCheck.isEnabled = store.context.savedCredentials.rememberCredentials

        let upd = store.updates
        let versionInfo = "当前版本：\(upd.currentVersion.displayTag)（\(upd.currentArchitecture)）"
        autoCheckUpdatesCheck.state = upd.autoCheckUpdatesOnLaunch ? .on : .off
        if let release = upd.availableRelease {
            updateStatusPill.configure(text: "发现 \(release.version.displayTag)", color: StudioTheme.jade)
            updateSummaryLabel.stringValue = "\(versionInfo) · 已有新版本可一键升级"
            checkUpdatesBtn.title = "查看并安装…"
        } else if case .checking = upd.state {
            updateStatusPill.configure(text: "检查中", color: StudioTheme.indigo)
            updateSummaryLabel.stringValue = "\(versionInfo) · 正在查询 GitHub Releases…"
            checkUpdatesBtn.title = "检查中…"
        } else if case .upToDate = upd.state {
            updateStatusPill.configure(text: "已是最新", color: StudioTheme.jade)
            updateSummaryLabel.stringValue = "\(versionInfo) · 已是最新版本"
            checkUpdatesBtn.title = "检查更新…"
        } else {
            updateStatusPill.configure(text: upd.currentVersion.displayTag, color: StudioTheme.secondaryText)
            updateSummaryLabel.stringValue = "\(versionInfo) · 更新源：\(upd.repository)"
            checkUpdatesBtn.title = "检查更新…"
        }

        // Pane 1: Gameplay & Interaction
        requireConfirmCheck.state = store.context.requireMoveConfirm ? .on : .off
        showMoveNumsCheck.state = store.settings.showMoveNumbers ? .on : .off
        if let idx = BoardHoverPVMode.allCases.firstIndex(of: store.settings.activePlayHoverPVMode) {
            hoverPVModePopup.selectItem(at: idx)
        }
        switch store.settings.activePlayHoverPVMode {
        case .optionKey:
            hoverPVHintLabel.stringValue = "轮到自己落子或试下时，需按住 Option (⌥) 才展开变化图；观战与静默复盘时仍自动悬停预览。"
        case .automatic:
            hoverPVHintLabel.stringValue = "鼠标经过 AI 候选点时始终自动预览后续变化图（可能覆盖部分邻近交叉点）。"
        case .disabled:
            hoverPVHintLabel.stringValue = "所有模式下均不展开悬停变化图，仅保留棋盘上的候选点数字徽章。"
        }
        if let idx = sandboxBoardSizes.firstIndex(of: store.settings.defaultSandboxBoardSize) {
            sandboxSizeSegment.selectedSegment = idx
        }
        let nearestSpeedIdx = autoPlaySpeedOptions.enumerated().min(by: {
            abs($0.element.seconds - store.archive.autoPlayIntervalSeconds) < abs($1.element.seconds - store.archive.autoPlayIntervalSeconds)
        })?.offset ?? 1
        autoPlaySpeedPopup.selectItem(at: nearestSpeedIdx)

        // Pane 2: Audio & Alerts
        let audioOn = !store.settings.isSoundMuted
        soundEnabledCheck.state = audioOn ? .on : .off
        let volPct = Int(round(store.settings.soundVolume * 100))
        volumeSlider.doubleValue = Double(volPct)
        volumeSlider.isEnabled = audioOn
        volumeValueLabel.stringValue = "\(volPct)%"
        stoneSoundCheck.state = store.settings.stoneSoundEnabled ? .on : .off
        gameStartSoundCheck.state = store.settings.gameStartSoundEnabled ? .on : .off
        turnChimeCheck.state = store.settings.turnChimeEnabled ? .on : .off
        byoyomiTickCheck.state = store.settings.byoyomiTickEnabled ? .on : .off
        voiceCountdownCheck.state = store.settings.voiceCountdownEnabled ? .on : .off
        for chk in [stoneSoundCheck, gameStartSoundCheck, turnChimeCheck, byoyomiTickCheck, voiceCountdownCheck] {
            chk.isEnabled = audioOn
        }
        for btn in previewAudioButtons {
            btn.isEnabled = audioOn
        }

        // Pane 3: AI & Board Visualization
        let autoScenes = store.context.autoAnalyzeScenes
        autoAnalyzePlayCheck.state = autoScenes.contains(.play) ? .on : .off
        autoAnalyzeSpectateCheck.state = autoScenes.contains(.spectate) ? .on : .off
        autoAnalyzeArchiveCheck.state = autoScenes.contains(.archive) ? .on : .off
        localAnalysisCheck.state = store.context.localAnalysisEnabled ? .on : .off
        remoteAnalysisCheck.state = store.context.remoteAnalysisEnabled ? .on : .off

        let overlayLayers = store.play.playOverlayLayers
        overlayCandidatesCheck.state = overlayLayers.contains(.localCandidates) ? .on : .off
        overlayLocalTerritoryCheck.state = overlayLayers.contains(.localTerritory) ? .on : .off
        overlayRemoteTerritoryCheck.state = overlayLayers.contains(.remoteTerritory) ? .on : .off
        overlayRemoteTerritoryCheck.isEnabled = store.context.remoteAnalysisEnabled
        policyHeatmapCheck.state = store.context.showPolicyHeatmap ? .on : .off
        ownershipStdevCheck.state = store.context.showOwnershipStdev ? .on : .off
        deadStoneCheck.state = store.context.showDeadStoneMarkers ? .on : .off

        // Pane 4: Network & Data
        if let status = store.context.fgwStatus {
            let rtt = status.lastHeartbeatLatencyMs.map { String(format: " · RTT %.0fms", $0) } ?? ""
            networkStatusPill.configure(text: "网关在线\(rtt)", color: StudioTheme.jade)
            networkDetailLabel.stringValue = "已连接 \(status.host):\(status.port) · 会话 UID \(status.uid)"
        } else if store.isReconnectingFGW {
            networkStatusPill.configure(text: "重连中", color: StudioTheme.amber)
            networkDetailLabel.stringValue = store.reconnectStatusText.isEmpty ? "正在尝试恢复网关连接…" : store.reconnectStatusText
        } else {
            networkStatusPill.configure(text: "离线", color: StudioTheme.secondaryText)
            networkDetailLabel.stringValue = "当前未连接野狐 FGW 实时网关（本地摆棋、打谱与本地 AI 仍可完整离线使用）"
        }
        autoReconnectCheck.state = store.context.autoReconnectEnabled ? .on : .off
        autoRejoinReconnectCheck.state = store.settings.autoRejoinOnReconnect ? .on : .off
        autoSaveFinishedCheck.state = store.settings.autoSaveFinishedGames ? .on : .off
        autoQueueReviewCheck.state = store.settings.autoQueueFinishedGameReview ? .on : .off
        desktopNotificationsCheck.state = store.settings.desktopNotificationsEnabled ? .on : .off
        reconnectNowBtn.isEnabled = !store.isReconnectingFGW && (store.context.isConnectedFGW || store.context.savedCredentials.hasSavedLoginCredentials)
        clearCredsBtn.isEnabled = store.context.savedCredentials.hasSavedLoginCredentials
    }

    // MARK: - Actions: General & Appearance

    @objc private func appearanceChanged() {
        guard !isReloadingUI else { return }
        let all = AppAppearanceMode.allCases
        let idx = appearanceSegment.selectedSegment
        guard idx >= 0, idx < all.count else { return }
        store.settings.setAppAppearance(all[idx])
    }

    @objc private func boardThemeChanged() {
        guard !isReloadingUI else { return }
        let all = BoardAppearanceTheme.allCases
        let idx = boardThemeSegment.selectedSegment
        guard idx >= 0, idx < all.count else { return }
        store.settings.setBoardTheme(all[idx])
    }

    @objc private func coordStyleChanged() {
        guard !isReloadingUI else { return }
        let all = BoardCoordinateStyle.allCases
        let idx = coordStylePopup.indexOfSelectedItem
        guard idx >= 0, idx < all.count else { return }
        store.settings.setCoordinateStyle(all[idx])
    }

    @objc private func openAccountSheet() {
        onOpenAccountOrLogin()
    }

    @objc private func rememberCredsToggled() {
        guard !isReloadingUI else { return }
        store.settings.setRememberCredentials(rememberCredsCheck.state == .on)
    }

    @objc private func autoLoginToggled() {
        guard !isReloadingUI else { return }
        store.settings.setAutoLoginOnLaunch(autoLoginCheck.state == .on)
    }

    @objc private func checkUpdatesClicked() {
        onOpenUpdateSheet()
    }

    @objc private func autoCheckUpdatesToggled() {
        guard !isReloadingUI else { return }
        store.updates.setAutoCheckUpdatesOnLaunch(autoCheckUpdatesCheck.state == .on)
    }

    // MARK: - Actions: Gameplay & Interaction

    @objc private func requireConfirmToggled() {
        guard !isReloadingUI else { return }
        store.settings.setRequireMoveConfirm(requireConfirmCheck.state == .on)
    }

    @objc private func showMoveNumsToggled() {
        guard !isReloadingUI else { return }
        store.settings.setShowMoveNumbers(showMoveNumsCheck.state == .on)
    }

    @objc private func hoverPVModeChanged() {
        guard !isReloadingUI else { return }
        let all = BoardHoverPVMode.allCases
        let idx = hoverPVModePopup.indexOfSelectedItem
        guard idx >= 0, idx < all.count else { return }
        store.settings.setActivePlayHoverPVMode(all[idx])
    }

    @objc private func sandboxSizeChanged() {
        guard !isReloadingUI else { return }
        let idx = sandboxSizeSegment.selectedSegment
        guard idx >= 0, idx < sandboxBoardSizes.count else { return }
        store.settings.setDefaultSandboxBoardSize(sandboxBoardSizes[idx])
    }

    @objc private func autoPlaySpeedChanged() {
        guard !isReloadingUI else { return }
        let idx = autoPlaySpeedPopup.indexOfSelectedItem
        guard idx >= 0, idx < autoPlaySpeedOptions.count else { return }
        store.archive.setArchiveAutoPlaySpeed(autoPlaySpeedOptions[idx].seconds)
    }

    // MARK: - Actions: Audio & Alerts

    @objc private func soundEnabledToggled() {
        guard !isReloadingUI else { return }
        store.settings.setSoundMuted(soundEnabledCheck.state != .on, silentToast: true)
    }

    @objc private func volumeSliderChanged() {
        guard !isReloadingUI else { return }
        let pct = Int(round(volumeSlider.doubleValue))
        let normalized = Float(pct) / 100.0
        volumeValueLabel.stringValue = "\(pct)%"
        GoSoundEngine.shared.volume = normalized
        volumeSaveTask?.cancel()
        volumeSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, !Task.isCancelled else { return }
            self.store.settings.setSoundVolume(normalized)
        }
    }

    @objc private func stoneSoundToggled() {
        guard !isReloadingUI else { return }
        store.settings.setStoneSoundEnabled(stoneSoundCheck.state == .on)
    }

    @objc private func gameStartSoundToggled() {
        guard !isReloadingUI else { return }
        store.settings.setGameStartSoundEnabled(gameStartSoundCheck.state == .on)
    }

    @objc private func turnChimeToggled() {
        guard !isReloadingUI else { return }
        store.settings.setTurnChimeEnabled(turnChimeCheck.state == .on)
    }

    @objc private func byoyomiTickToggled() {
        guard !isReloadingUI else { return }
        store.settings.setByoyomiTickEnabled(byoyomiTickCheck.state == .on)
    }

    @objc private func voiceCountdownToggled() {
        guard !isReloadingUI else { return }
        store.settings.setVoiceCountdownEnabled(voiceCountdownCheck.state == .on)
    }

    @objc private func autoRejoinReconnectToggled() {
        guard !isReloadingUI else { return }
        store.settings.setAutoRejoinOnReconnect(autoRejoinReconnectCheck.state == .on)
    }

    @objc private func autoSaveFinishedToggled() {
        guard !isReloadingUI else { return }
        store.settings.setAutoSaveFinishedGames(autoSaveFinishedCheck.state == .on)
    }

    @objc private func autoQueueReviewToggled() {
        guard !isReloadingUI else { return }
        store.settings.setAutoQueueFinishedGameReview(autoQueueReviewCheck.state == .on)
    }

    @objc private func desktopNotificationsToggled() {
        guard !isReloadingUI else { return }
        store.settings.setDesktopNotificationsEnabled(desktopNotificationsCheck.state == .on)
    }

    @objc private func previewStoneSound() { GoSoundEngine.shared.playPreview(.stonePlace) }
    @objc private func previewCaptureSound() { GoSoundEngine.shared.playPreview(.capture) }
    @objc private func previewGameStartSound() { GoSoundEngine.shared.playPreview(.gameStart) }
    @objc private func previewTurnChimeSound() { GoSoundEngine.shared.playPreview(.turnChime) }
    @objc private func previewByoyomiSound() { GoSoundEngine.shared.playPreview(.byoyomiTick) }

    // MARK: - Actions: AI & Local KataGo

    @objc private func autoAnalyzeSceneToggled() {
        guard !isReloadingUI else { return }
        var scenes: AutoAnalyzeScenes = .none
        if autoAnalyzePlayCheck.state == .on {
            scenes.insert(.play)
        }
        if autoAnalyzeSpectateCheck.state == .on {
            scenes.insert(.spectate)
        }
        if autoAnalyzeArchiveCheck.state == .on {
            scenes.insert(.archive)
        }
        store.settings.setAutoAnalyzeScenes(scenes)
    }

    @objc private func localAnalysisToggled() {
        guard !isReloadingUI else { return }
        store.settings.setLocalAnalysisEnabled(localAnalysisCheck.state == .on)
    }

    @objc private func remoteAnalysisToggled() {
        guard !isReloadingUI else { return }
        store.settings.setRemoteAnalysisEnabled(remoteAnalysisCheck.state == .on)
    }

    @objc private func policyHeatmapToggled() {
        guard !isReloadingUI else { return }
        store.settings.setShowPolicyHeatmap(policyHeatmapCheck.state == .on)
    }

    @objc private func ownershipStdevToggled() {
        guard !isReloadingUI else { return }
        store.settings.setShowOwnershipStdev(ownershipStdevCheck.state == .on)
    }

    @objc private func deadStoneToggled() {
        guard !isReloadingUI else { return }
        store.settings.setShowDeadStoneMarkers(deadStoneCheck.state == .on)
    }

    @objc private func overlayLayerToggled() {
        guard !isReloadingUI else { return }
        var layers: PlayOverlayLayers = .none
        if overlayCandidatesCheck.state == .on {
            layers.insert(.localCandidates)
        }
        if overlayLocalTerritoryCheck.state == .on {
            layers.insert(.localTerritory)
        }
        if overlayRemoteTerritoryCheck.state == .on {
            layers.insert(.remoteTerritory)
        }
        store.play.setPlayOverlayLayers(layers)
    }

    @objc private func openEngineCenterClicked() {
        store.settings.openKataGoConfig()
    }

    // MARK: - Actions: Network, Logs & Data

    @objc private func autoReconnectToggled() {
        guard !isReloadingUI else { return }
        store.setAutoReconnectEnabled(autoReconnectCheck.state == .on)
    }

    @objc private func reconnectNowClicked() {
        Task { await store.triggerManualReconnect() }
    }

    @objc private func openDiagnosticsClicked() {
        onOpenDiagnosticsTab(DiagnosticsTab.nodes.rawValue)
    }

    @objc private func openLogsTab() {
        onOpenDiagnosticsTab(DiagnosticsTab.logs.rawValue)
    }

    @objc private func revealConfigInFinder() {
        let url = DemoCredentialStore.storageFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    @objc private func revealLogInFinder() {
        let url = YehuGoLogger.shared.logFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    @objc private func clearCredentialsClicked() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认清除本地保存的登录凭据？"
        alert.informativeText = "将清除已保存的账号、密码与会话令牌，并关闭自动登录；您的棋盘外观、音效和本地 KataGo 配置会被保留。"
        alert.addButton(withTitle: "清除凭据")
        alert.addButton(withTitle: "取消")
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    Task { @MainActor in
                        self?.store.settings.clearSavedLoginCredentials()
                    }
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            store.settings.clearSavedLoginCredentials()
        }
    }

    @objc private func resetPreferencesClicked() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "恢复默认偏好设置？"
        alert.informativeText = "将把外观主题、棋盘坐标、落子交互、音效音量与分析开关恢复为出厂默认值；不会删除已保存的登录账号与本地 KataGo 路径。"
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    Task { @MainActor in
                        self?.store.settings.resetPreferencesToDefaults()
                    }
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            store.settings.resetPreferencesToDefaults()
        }
    }

    @objc private func toolbarTabClicked(_ sender: NSToolbarItem) {
        if let tab = SettingsTab.from(toolbarIdentifier: sender.itemIdentifier) {
            selectTab(tab)
        }
    }
}

extension SettingsWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab.from(toolbarIdentifier: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(toolbarTabClicked(_:))
        return item
    }
}
