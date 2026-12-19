import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import YehuGoKit

/// Top-level pages inside the unified KataGo Engine & Model Management window.
enum KataGoCenterTab: Int, CaseIterable {
    case models = 0
    case parameters = 1
    case remote = 2

    var title: String {
        switch self {
        case .models: return "模型管理与下载"
        case .parameters: return "算力与参数调整"
        case .remote: return "远程算力 (GPU)"
        }
    }
}

/// Flipped container so scrollable cards and model lists anchor cleanly to the top.
private final class FlippedKataGoCenterView: NSView {
    override var isFlipped: Bool { true }
}

/// Closure-driven action button for dynamic model inventory rows.
@MainActor
private final class ModelRowActionButton: NSButton {
    private var handler: (() -> Void)?

    convenience init(
        title: String,
        symbol: String? = nil,
        prominent: Bool = false,
        destructive: Bool = false,
        tint: NSColor? = nil,
        controlSize: NSControl.ControlSize = .small,
        actionHandler: @escaping () -> Void
    ) {
        self.init(frame: .zero)
        self.title = title
        self.bezelStyle = .rounded
        self.controlSize = controlSize
        self.font = .systemFont(ofSize: controlSize == .mini ? 11 : 12, weight: prominent ? .semibold : .medium)
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? symbol : title) {
            self.image = img
            self.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        if destructive {
            self.hasDestructiveAction = true
            self.contentTintColor = StudioTheme.vermilion
        } else if prominent {
            self.bezelColor = tint ?? StudioTheme.jade
        } else if let tint {
            self.contentTintColor = tint
        }
        self.handler = actionHandler
        self.target = self
        self.action = #selector(handlePress)
    }

    @objc private func handlePress() {
        handler?()
    }
}

/// Unified native macOS window merging KataGo neural network model management
/// (`Application Support/OpenFoxGo/Models` storage, external migration, official verified downloads)
/// and detailed engine/model parameter configuration, benchmarks, and cache maintenance.
@MainActor
final class KataGoConfigWindowController: NSWindowController {
    private enum ModelSourceTab: Int {
        case local = 0
        case catalog = 1
    }

    private struct ModelListSignature: Equatable {
        let sourceTab: ModelSourceTab
        let managed: [ManagedKataGoModel]
        let external: [ManagedKataGoModel]
        let catalog: [KataGoModelCatalogEntry]
        let activeMainPath: String
        let activeHumanPath: String
        let downloadingID: String?
        let isCopying: Bool
        let isRefreshingCatalog: Bool
    }

    private let store: AppStore
    private var cancellables = Set<AnyCancellable>()
    private var runtimeBadgeTask: Task<Void, Never>?
    private var activeCenterTab: KataGoCenterTab = .models
    private var activeModelSourceTab: ModelSourceTab = .local
    private var lastSyncedConfig: LocalKataGoConfig?
    private var lastModelListSignature: ModelListSignature?
    private var isSyncingFields = false

    // Persistent top bar
    private let statusPill = PillBadge(text: "检测中", color: StudioTheme.secondaryText)
    private let headerSummaryLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 1)
    private let centerTabSegment = NSSegmentedControl(
        labels: KataGoCenterTab.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let autoDetectBtn = UIFactory.button(title: "自动探测", symbol: "wand.and.stars", controlSize: .small)
    private let recoverBtn = UIFactory.button(title: "恢复引擎", symbol: "arrow.clockwise.circle", controlSize: .small, tint: StudioTheme.amber)
    private let stopBtn = UIFactory.button(title: "停止引擎释放内存", symbol: "stop.circle", controlSize: .small, tint: StudioTheme.vermilion)

    private let pageHost = NSView()
    private let modelsPageView = NSView()
    private let parametersPageView = NSView()
    private let remotePageView = NSView()

    // MARK: - Page 0: Model Management & Binary Setup
    private let binaryField = UIFactory.textField(placeholder: "/opt/homebrew/bin/katago", controlSize: .small)
    private let applyBinaryBtn = UIFactory.button(title: "应用路径", controlSize: .small)
    private let statsPill = PillBadge(text: "0 个已托管", color: StudioTheme.indigo)
    private let storagePathLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospaced: true, lines: 1)
    private let importModelBtn = UIFactory.button(title: "导入本地权重…", symbol: "square.and.arrow.down", prominent: true, controlSize: .small)
    private let revealDirBtn = UIFactory.button(title: "打开托管目录", symbol: "folder", controlSize: .small)
    private let refreshModelsBtn = UIFactory.button(title: "刷新", symbol: "arrow.clockwise", controlSize: .small)

    private let activeMainLabel = UIFactory.label("", size: 12, weight: .medium, lines: 1)
    private let activeMainSourcePill = PillBadge(text: "未配置", color: StudioTheme.secondaryText)
    private let activeHumanLabel = UIFactory.label("", size: 11.5, color: StudioTheme.secondaryText, lines: 1)
    private let activeHumanSourcePill = PillBadge(text: "未配置", color: StudioTheme.secondaryText)
    private let humanProfilePopup = NSPopUpButton()
    private let migrateActiveBtn = UIFactory.button(title: "迁移当前模型到应用目录", symbol: "arrow.down.doc", controlSize: .small, tint: StudioTheme.amber)
    private let clearHumanBtn = UIFactory.button(title: "清除拟人", symbol: "xmark.circle", controlSize: .small)

    private let modelSourceSegment = NSSegmentedControl(
        labels: ["本地与已托管模型", "在线下载官方模型"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let refreshCatalogBtn = UIFactory.button(title: "同步官方最新权重", symbol: "arrow.triangle.2.circlepath", controlSize: .small, tint: StudioTheme.indigo)

    private let downloadBannerCard = CardView()
    private let downloadTitleLabel = UIFactory.label("", size: 12, weight: .semibold, lines: 1)
    private let downloadDetailLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true, lines: 2)
    private let downloadProgressBar = NSProgressIndicator()
    private let cancelDownloadBtn = UIFactory.button(title: "取消下载", symbol: "xmark.circle", destructive: true, controlSize: .small)
    private let dismissErrorBtn = UIFactory.button(title: "关闭提示", controlSize: .small)

    private let modelListScrollView = NSScrollView()
    private let modelListDocumentView = FlippedKataGoCenterView()
    private let modelListStack = UIFactory.vStack(spacing: 12, alignment: .leading)

    // MARK: - Page 1: Engine & Model Parameters + Cache Maintenance
    private let envProbeBtn = UIFactory.button(title: "环境探测", symbol: "cpu.fill", controlSize: .small, tint: StudioTheme.jade)
    private let benchmarkBtn = UIFactory.button(title: "线程基准调优", symbol: "gauge.with.dots.needle.67percent", controlSize: .small, tint: StudioTheme.amber)
    private let previewCfgBtn = UIFactory.button(title: "预览 .cfg", symbol: "doc.text.magnifyingglass", controlSize: .small)
    private let selfTestBtn = UIFactory.button(title: "自检基准 (19路)", symbol: "bolt.circle", controlSize: .small, tint: StudioTheme.indigo)
    private let saveParamsBtn = UIFactory.button(title: "保存并应用参数", symbol: "checkmark.circle.fill", prominent: true, controlSize: .small, tint: StudioTheme.indigo)

    private let presetSegment = NSSegmentedControl(
        labels: KataGoPerformancePreset.allCases.map(\.shortBadgeText),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let backendPopup = NSPopUpButton()
    private let backendHintLabel = UIFactory.label("", size: 11, color: StudioTheme.tertiaryText, lines: 2)
    private let analysisThreadsField = UIFactory.textField(placeholder: "2", controlSize: .small)
    private let searchThreadsField = UIFactory.textField(placeholder: "6", controlSize: .small)
    private let batchSizeField = UIFactory.textField(placeholder: "16", controlSize: .small)
    private let cachePowerField = UIFactory.textField(placeholder: "20", controlSize: .small)
    private let evalCacheCheck = NSButton(checkboxWithTitle: "启用子树评估缓存 (useEvalCache)", target: nil, action: nil)
    private let twoStageScanCheck = NSButton(checkboxWithTitle: "启用二阶段全盘复盘（先粗扫、再主引擎深算错着）", target: nil, action: nil)
    private let quickScanCoarseVisitsField = UIFactory.textField(placeholder: "24", controlSize: .small)
    private let envSummaryLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 2)
    private var envSummaryRow: NSView?

    private let autoVisitsField = UIFactory.textField(placeholder: "100", controlSize: .small)
    private let visitsField = UIFactory.textField(placeholder: "300", controlSize: .small)
    private let scanVisitsField = UIFactory.textField(placeholder: "60", controlSize: .small)
    private let scanStridePopup = NSPopUpButton()
    private let maxTimeField = UIFactory.textField(placeholder: "0", controlSize: .small)
    private let wideRootNoiseField = UIFactory.textField(placeholder: "0.04", controlSize: .small)
    private let streamIntervalField = UIFactory.textField(placeholder: "0.25", controlSize: .small)
    private let ponderVisitsField = UIFactory.textField(placeholder: "5000", controlSize: .small)
    private let pdaField = UIFactory.textField(placeholder: "0.0", controlSize: .small)
    private let includePolicyCheck = NSButton(checkboxWithTitle: "请求 Policy 先验分布（供热力图展示）", target: nil, action: nil)

    private let rulesPopup = NSPopUpButton()
    private let autoSyncKomiCheck = NSButton(checkboxWithTitle: "切换规则时自动同步推荐贴目", target: nil, action: nil)
    private let defaultKomiField = UIFactory.textField(placeholder: "7.5", controlSize: .small)
    private let conservativePassCheck = NSButton(checkboxWithTitle: "稳健停招 (conservativePass)", target: nil, action: nil)
    private let preventCleanupCheck = NSButton(checkboxWithTitle: "禁止强行清死子 (preventCleanupPhase)", target: nil, action: nil)
    private let maxCandidatesField = UIFactory.textField(placeholder: "6", controlSize: .small)
    private let minVisitRatioField = UIFactory.textField(placeholder: "0.015", controlSize: .small)
    private let pvLenField = UIFactory.textField(placeholder: "10", controlSize: .small)
    private let ownershipThresholdField = UIFactory.textField(placeholder: "0.55", controlSize: .small)

    private let singleEngineCheck = NSButton(checkboxWithTitle: "人机对弈复用单 Analysis 引擎进程（免起双进程，节省约 50% 显存/内存）", target: nil, action: nil)
    private let gtpVisitsField = UIFactory.textField(placeholder: "160", controlSize: .small)
    private let gtpTimeField = UIFactory.textField(placeholder: "0", controlSize: .small)
    private let handicapPopup = NSPopUpButton()
    private let moveDelayField = UIFactory.textField(placeholder: "0.25", controlSize: .small)
    private let allowResignCheck = NSButton(checkboxWithTitle: "允许 AI 认输", target: nil, action: nil)
    private let resignThresholdField = UIFactory.textField(placeholder: "5.0", controlSize: .small)
    private let resignTurnsField = UIFactory.textField(placeholder: "3", controlSize: .small)
    private let opponentModePopup = NSPopUpButton()
    private let calibratedRankField = UIFactory.textField(placeholder: "1.0", controlSize: .small)
    private let scoreLossStrengthField = UIFactory.textField(placeholder: "1.5", controlSize: .small)
    private let jigoLeadField = UIFactory.textField(placeholder: "0.5", controlSize: .small)
    private let autoHandicapPDACheck = NSButton(checkboxWithTitle: "让子局自动战斗 PDA", target: nil, action: nil)
    private let antiMirrorCheck = NSButton(checkboxWithTitle: "防模仿棋 (antiMirror)", target: nil, action: nil)
    private let naturalThinkDelayCheck = NSButton(checkboxWithTitle: "熵调自然思考节奏", target: nil, action: nil)
    private let smartPassCheck = NSButton(checkboxWithTitle: "归属定型智能停手", target: nil, action: nil)
    private let autoAdjustRankCheck = NSButton(checkboxWithTitle: "局后自动微调段位 (±0.5段)", target: nil, action: nil)

    // Cache maintenance & advanced manual overrides
    private let diskCacheCheck = NSButton(checkboxWithTitle: "启用本地磁盘分析缓存（历史复盘与常见局面秒开）", target: nil, action: nil)
    private let diskCacheStatsLabel = UIFactory.label("磁盘局面缓存：统计中…", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let clearDiskCacheBtn = UIFactory.button(title: "清空磁盘缓存", symbol: "trash", controlSize: .small)
    private let clearMemCacheBtn = UIFactory.button(title: "清空内存评估缓存", symbol: "sparkles", controlSize: .small)
    private let compiledCacheStatsLabel = UIFactory.label("CoreML/ANE 编译缓存：检测中…", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let clearCompiledCacheBtn = UIFactory.button(title: "清理 CoreML/ANE 编译缓存", symbol: "trash.slash", controlSize: .small)

    private let modelField = UIFactory.textField(placeholder: "主权重文件路径 (.bin.gz / .txt.gz)", controlSize: .small)
    private let humanModelField = UIFactory.textField(placeholder: "可选：Human SL 拟人权重路径 (b18c384nbt-humanv0.bin.gz)", controlSize: .small)
    private let useExternalCfgCheck = NSButton(checkboxWithTitle: "使用外部自定义 .cfg 配置文件（默认关闭，由应用自动生成干净无日志污染的配置）", target: nil, action: nil)
    private let analysisCfgField = UIFactory.textField(placeholder: "外部 analysis.cfg 路径（仅勾选上方开关时生效）", controlSize: .small)
    private let gtpCfgField = UIFactory.textField(placeholder: "外部 gtp.cfg 路径（仅勾选上方开关时生效）", controlSize: .small)
    private let customOverrideField = UIFactory.textField(placeholder: "附加 -override-config 参数，例如: rootNumSymmetriesToSample=2, cpuctExploration=1.0", controlSize: .small)

    private let outputTextView = NSTextView()

    // MARK: - Page 2: Remote GPU Compute (WebSocket / SSH Tunnel + Keychain Auth)
    private let remoteModeSegment = NSSegmentedControl(
        labels: KataGoComputeMode.allCases.map { mode in
            switch mode {
            case .local: return "本机进程"
            case .webSocket: return "WebSocket (ws/wss)"
            case .sshTunnel: return "SSH 隧道"
            @unknown default: return mode.displayName
            }
        },
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let remoteWSURLField = UIFactory.textField(placeholder: "wss://gpu.example.com/katago/analysis", controlSize: .small)
    private let remoteBearerField: NSSecureTextField = {
        let f = NSSecureTextField()
        f.placeholderString = "可选 Bearer Token（加密保存于 macOS Keychain，不写入配置文件）"
        f.controlSize = .small
        f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        return f
    }()
    private let remoteSSHHostField = UIFactory.textField(placeholder: "例如: gpu.example.com 或 192.168.1.50", controlSize: .small)
    private let remoteSSHPortField = UIFactory.textField(placeholder: "22", controlSize: .small)
    private let remoteSSHUserField = UIFactory.textField(placeholder: "例如: ubuntu", controlSize: .small)
    private let remoteSSHKeyField = UIFactory.textField(placeholder: "可选私钥路径，例如: ~/.ssh/id_ed25519（留空使用 SSH Agent）", controlSize: .small)
    private let remoteSSHCommandField = UIFactory.textField(placeholder: "例如: katago analysis -model ~/models/b18.bin.gz -config ~/analysis.cfg", controlSize: .small)
    private let remoteMaxReconnectField = UIFactory.textField(placeholder: "5", controlSize: .small)
    private let remoteBackoffBaseField = UIFactory.textField(placeholder: "1.0", controlSize: .small)
    private let remoteProbeBtn = UIFactory.button(title: "测试连通性 & 延迟", symbol: "network", controlSize: .small, tint: StudioTheme.jade)
    private let remoteSaveBtn = UIFactory.button(title: "保存并应用算力模式", symbol: "checkmark.circle.fill", prominent: true, controlSize: .small, tint: StudioTheme.indigo)
    private let remoteProbeStatusLabel = UIFactory.label("尚未测试远程算力连通性", size: 11.5, color: StudioTheme.secondaryText, lines: 3)
    private let remoteModeHintLabel = UIFactory.label("", size: 11, color: StudioTheme.tertiaryText, lines: 2)
    private var remoteWSCard: CardView?
    private var remoteSSHCard: CardView?

    private let handicapChoices: [(Int, String)] = [
        (0, "分先 (无让子)"), (2, "让 2 子"), (3, "让 3 子"), (4, "让 4 子"),
        (5, "让 5 子"), (6, "让 6 子"), (7, "让 7 子"), (8, "让 8 子"), (9, "让 9 子"),
    ]

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    init(store: AppStore, initialTab: KataGoCenterTab = .models) {
        self.store = store
        self.activeCenterTab = initialTab
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 930, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "KataGo 引擎与模型管理"
        win.minSize = NSSize(width: 780, height: 560)
        win.isReleasedWhenClosed = false
        super.init(window: win)

        setupUI()
        bindStore()
        selectTab(initialTab)
        loadFieldsFromStore(force: true)
        renderModelsPage(forceListRebuild: true)
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        runtimeBadgeTask?.cancel()
    }

    static func formatConfigSummary(_ cfg: LocalKataGoConfig) -> String {
        if cfg.remoteConfig.mode.isRemote {
            let ruleLabel = KataGoRuleSet(rawValue: cfg.rules.lowercased())?.displayName ?? cfg.rules
            return String(
                format: "%@ · %@ · 自动 %dV / 深度 %dV · %@ (%.1f 目)",
                cfg.remoteConfig.mode.displayName,
                cfg.remoteConfig.displayEndpointSummary,
                cfg.autoStepMaxVisits,
                cfg.maxVisits,
                ruleLabel,
                cfg.defaultKomi
            )
        }
        let backendLabel: String
        switch cfg.computeBackend {
        case .metalGPU:
            backendLabel = "Metal GPU"
        case .metalMux:
            backendLabel = "Metal GPU + ANE"
        case .metalANE:
            backendLabel = "CoreML ANE"
        case .defaultAuto:
            backendLabel = "自动后端"
        @unknown default:
            backendLabel = cfg.computeBackend.displayName
        }
        let ruleLabel = KataGoRuleSet(rawValue: cfg.rules.lowercased())?.displayName ?? cfg.rules
        let playMode = cfg.useSingleEngineForPlay ? "单进程对弈" : "独立 GTP 对弈"
        return String(
            format: "%@ · %@ · 自动 %dV / 深度 %dV · %@ (%.1f 目) · %@",
            cfg.preset.shortBadgeText,
            backendLabel,
            cfg.autoStepMaxVisits,
            cfg.maxVisits,
            ruleLabel,
            cfg.defaultKomi,
            playMode
        )
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        loadFieldsFromStore(force: true)
        renderModelsPage(forceListRebuild: true)
        refreshRuntimeAndCacheStatus()
        Task { [weak self] in
            await self?.store.settings.refreshDiscoveredLocalKataGoModels(force: true)
        }
    }

    func selectTab(_ tab: KataGoCenterTab) {
        activeCenterTab = tab
        centerTabSegment.selectedSegment = tab.rawValue
        window?.title = "KataGo 引擎与模型管理 — \(tab.title)"
        for sub in pageHost.subviews {
            sub.removeFromSuperview()
        }
        let targetView: NSView
        switch tab {
        case .models: targetView = modelsPageView
        case .parameters: targetView = parametersPageView
        case .remote: targetView = remotePageView
        }
        pageHost.addAutoLayoutSubview(targetView)
        targetView.pinEdges(to: pageHost)
        if tab == .models {
            renderModelsPage(forceListRebuild: false)
        } else {
            loadFieldsFromStore(force: false)
        }
        refreshRuntimeAndCacheStatus()
    }

    // MARK: - Root & Dual-Page Construction

    private func setupUI() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = StudioTheme.windowCanvas.cgColor

        centerTabSegment.segmentStyle = .rounded
        centerTabSegment.controlSize = .regular
        centerTabSegment.selectedSegment = activeCenterTab.rawValue
        centerTabSegment.target = self
        centerTabSegment.action = #selector(centerTabChanged)

        autoDetectBtn.target = self
        autoDetectBtn.action = #selector(autoDiscoverKataGo)
        recoverBtn.target = self
        recoverBtn.action = #selector(recoverProcesses)
        recoverBtn.toolTip = "一键重启并重新预热本地 KataGo 分析引擎（卡死或异常时快速恢复）"
        stopBtn.target = self
        stopBtn.action = #selector(stopProcesses)

        headerSummaryLabel.lineBreakMode = .byTruncatingMiddle

        let topBar = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            centerTabSegment,
            statusPill,
            headerSummaryLabel,
            UIFactory.spacer(),
            autoDetectBtn,
            recoverBtn,
            stopBtn,
        ])

        buildModelsPage()
        buildParametersPage()
        buildRemotePage()

        let divider = UIFactory.divider()
        let rootStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            topBar,
            divider,
            pageHost,
        ])
        for v in [topBar, divider, pageHost] {
            v.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
        pageHost.setContentHuggingPriority(.defaultLow, for: .vertical)

        root.addAutoLayoutSubview(rootStack)
        rootStack.pinEdges(to: root, insets: .init(top: 12, left: 16, bottom: 14, right: 16))
        window?.contentView = root
    }

    // MARK: - Page 0 Construction: Model Management & Binary Path

    private func buildModelsPage() {
        binaryField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        binaryField.target = self
        binaryField.action = #selector(applyBinaryPathFromModelsTab)
        applyBinaryBtn.target = self
        applyBinaryBtn.action = #selector(applyBinaryPathFromModelsTab)
        let pickBinBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickBinary))

        storagePathLabel.isSelectable = true
        storagePathLabel.lineBreakMode = .byTruncatingMiddle
        importModelBtn.target = self
        importModelBtn.action = #selector(importModelClicked)
        revealDirBtn.target = self
        revealDirBtn.action = #selector(revealModelsDirClicked)
        refreshModelsBtn.target = self
        refreshModelsBtn.action = #selector(refreshModelsClicked)

        migrateActiveBtn.target = self
        migrateActiveBtn.action = #selector(migrateActiveModelsClicked)
        clearHumanBtn.target = self
        clearHumanBtn.action = #selector(clearHumanModelClicked)

        for p in KataGoHumanSLProfilePreset.allCases {
            humanProfilePopup.addItem(withTitle: p.displayName)
        }
        humanProfilePopup.controlSize = .small
        humanProfilePopup.target = self
        humanProfilePopup.action = #selector(humanProfileChangedImmediately)

        activeMainLabel.lineBreakMode = .byTruncatingMiddle
        activeHumanLabel.lineBreakMode = .byTruncatingMiddle

        let binRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("KataGo 程序", size: 11.5, weight: .semibold, color: StudioTheme.secondaryText),
            binaryField,
            pickBinBtn,
            applyBinaryBtn,
        ])
        let activeMainRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("当前主权重", size: 11.5, weight: .semibold, color: StudioTheme.secondaryText),
            activeMainSourcePill,
            activeMainLabel,
            UIFactory.spacer(),
            migrateActiveBtn,
        ])
        let activeHumanRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("Human SL 拟人", size: 11.5, weight: .semibold, color: StudioTheme.secondaryText),
            activeHumanSourcePill,
            activeHumanLabel,
            UIFactory.spacer(),
            UIFactory.label("拟人棋风:", size: 11, color: StudioTheme.secondaryText),
            humanProfilePopup,
            clearHumanBtn,
        ])
        let storageRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("托管目录", size: 11.5, weight: .semibold, color: StudioTheme.secondaryText),
            statsPill,
            storagePathLabel,
            UIFactory.spacer(),
            importModelBtn,
            revealDirBtn,
            refreshModelsBtn,
        ])

        let activeCard = CardView()
        activeCard.cornerRadius = 10
        let activeRows = [binRow, UIFactory.divider(), activeMainRow, activeHumanRow, UIFactory.divider(), storageRow]
        let activeStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: activeRows)
        for r in activeRows {
            r.widthAnchor.constraint(equalTo: activeStack.widthAnchor).isActive = true
        }
        activeCard.addAutoLayoutSubview(activeStack)
        activeStack.pinEdges(to: activeCard, insets: .init(top: 11, left: 14, bottom: 11, right: 14))

        modelSourceSegment.segmentStyle = .rounded
        modelSourceSegment.selectedSegment = 0
        modelSourceSegment.target = self
        modelSourceSegment.action = #selector(modelSourceTabChanged)

        refreshCatalogBtn.target = self
        refreshCatalogBtn.action = #selector(refreshCatalogClicked)

        let sourceTabRow = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [
            modelSourceSegment,
            UIFactory.spacer(),
            refreshCatalogBtn,
        ])

        downloadBannerCard.cornerRadius = 10
        downloadProgressBar.style = .bar
        downloadProgressBar.minValue = 0
        downloadProgressBar.maxValue = 1
        downloadProgressBar.isIndeterminate = false
        downloadProgressBar.controlSize = .regular

        cancelDownloadBtn.target = self
        cancelDownloadBtn.action = #selector(cancelDownloadClicked)
        dismissErrorBtn.target = self
        dismissErrorBtn.action = #selector(dismissDownloadErrorClicked)

        let dlHeaderRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            downloadTitleLabel,
            UIFactory.spacer(),
            cancelDownloadBtn,
            dismissErrorBtn,
        ])
        let dlStack = UIFactory.vStack(spacing: 6, alignment: .leading, views: [
            dlHeaderRow,
            downloadProgressBar,
            downloadDetailLabel,
        ])
        for v in [dlHeaderRow, downloadProgressBar, downloadDetailLabel] {
            v.widthAnchor.constraint(equalTo: dlStack.widthAnchor).isActive = true
        }
        downloadBannerCard.addAutoLayoutSubview(dlStack)
        dlStack.pinEdges(to: downloadBannerCard, insets: .init(top: 10, left: 12, bottom: 10, right: 12))
        downloadBannerCard.isHidden = true

        modelListScrollView.drawsBackground = false
        modelListScrollView.borderType = .noBorder
        modelListScrollView.hasVerticalScroller = true
        modelListScrollView.autohidesScrollers = true

        modelListDocumentView.translatesAutoresizingMaskIntoConstraints = false
        modelListDocumentView.addAutoLayoutSubview(modelListStack)
        modelListStack.pinEdges(to: modelListDocumentView, insets: .init(top: 2, left: 0, bottom: 16, right: 2))
        modelListScrollView.documentView = modelListDocumentView
        modelListDocumentView.widthAnchor.constraint(equalTo: modelListScrollView.contentView.widthAnchor).isActive = true

        let pageStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            activeCard,
            sourceTabRow,
            downloadBannerCard,
            modelListScrollView,
        ])
        for v in [activeCard, sourceTabRow, downloadBannerCard, modelListScrollView] {
            v.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
        }
        modelListScrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        modelsPageView.addAutoLayoutSubview(pageStack)
        pageStack.pinEdges(to: modelsPageView)
    }

    // MARK: - Page 1 Construction: Engine & Model Parameters + Caches

    private func buildParametersPage() {
        envProbeBtn.target = self
        envProbeBtn.action = #selector(probeEnvironmentAction)
        benchmarkBtn.target = self
        benchmarkBtn.action = #selector(runBenchmarkAction)
        previewCfgBtn.target = self
        previewCfgBtn.action = #selector(previewGeneratedCfg)
        selfTestBtn.target = self
        selfTestBtn.action = #selector(runSelfTest)
        saveParamsBtn.target = self
        saveParamsBtn.action = #selector(saveConfig)

        let actionsBar = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("修改算力、规则或对弈参数后点击右侧保存即刻热更新至本地引擎", size: 11.5, color: StudioTheme.secondaryText),
            UIFactory.spacer(),
            envProbeBtn,
            benchmarkBtn,
            previewCfgBtn,
            selfTestBtn,
            saveParamsBtn,
        ])

        for f in [modelField, humanModelField, analysisCfgField, gtpCfgField, customOverrideField] {
            f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        }

        let numericFields: [(NSTextField, CGFloat)] = [
            (analysisThreadsField, 54), (searchThreadsField, 54),
            (batchSizeField, 54), (cachePowerField, 54),
            (autoVisitsField, 66), (visitsField, 66), (scanVisitsField, 66), (quickScanCoarseVisitsField, 54),
            (maxTimeField, 58), (wideRootNoiseField, 58),
            (streamIntervalField, 58), (ponderVisitsField, 66), (pdaField, 54),
            (defaultKomiField, 58),
            (maxCandidatesField, 54), (minVisitRatioField, 64),
            (pvLenField, 54), (ownershipThresholdField, 58),
            (gtpVisitsField, 66), (gtpTimeField, 58),
            (moveDelayField, 58), (resignThresholdField, 58),
        ]
        for (f, width) in numericFields {
            f.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            f.alignment = .right
            f.widthAnchor.constraint(equalToConstant: width).isActive = true
        }

        presetSegment.segmentStyle = .rounded
        presetSegment.controlSize = .small
        presetSegment.target = self
        presetSegment.action = #selector(presetSegmentChanged)

        for m in KataGoComputeBackendMode.allCases {
            backendPopup.addItem(withTitle: m.displayName)
        }
        backendPopup.controlSize = .small
        backendPopup.target = self
        backendPopup.action = #selector(backendSelectionChanged)

        for s in KataGoFullScanStrideMode.allCases {
            scanStridePopup.addItem(withTitle: s.displayName)
        }
        scanStridePopup.controlSize = .small

        for r in KataGoRuleSet.allCases {
            rulesPopup.addItem(withTitle: r.displayName)
        }
        rulesPopup.controlSize = .small
        rulesPopup.target = self
        rulesPopup.action = #selector(rulesSelectionChanged)

        for (_, title) in handicapChoices {
            handicapPopup.addItem(withTitle: title)
        }
        handicapPopup.controlSize = .small

        for mode in KataGoOpponentMode.allCases {
            opponentModePopup.addItem(withTitle: mode.displayName)
        }
        opponentModePopup.controlSize = .small

        for field in [resignTurnsField, calibratedRankField, scoreLossStrengthField, jigoLeadField] {
            field.widthAnchor.constraint(equalToConstant: 56).isActive = true
        }

        for chk in [
            evalCacheCheck, twoStageScanCheck, includePolicyCheck, singleEngineCheck,
            autoSyncKomiCheck, conservativePassCheck,
            preventCleanupCheck, allowResignCheck,
            autoHandicapPDACheck, antiMirrorCheck, naturalThinkDelayCheck, smartPassCheck, autoAdjustRankCheck,
            useExternalCfgCheck, diskCacheCheck,
        ] {
            chk.controlSize = .small
        }
        useExternalCfgCheck.target = self
        useExternalCfgCheck.action = #selector(externalCfgCheckboxChanged)

        diskCacheCheck.target = self
        diskCacheCheck.action = #selector(diskCacheToggled)
        clearDiskCacheBtn.target = self
        clearDiskCacheBtn.action = #selector(clearDiskCacheClicked)
        clearMemCacheBtn.target = self
        clearMemCacheBtn.action = #selector(clearMemoryCacheClicked)
        clearCompiledCacheBtn.target = self
        clearCompiledCacheBtn.action = #selector(clearCompiledCacheClicked)

        let pickModelBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickModel))
        let pickHumanBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickHumanModel))
        let pickAnalysisCfgBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickAnalysisCfg))
        let pickGTPCfgBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickGTPCfg))

        func formRow(_ title: String, views: [NSView]) -> NSStackView {
            let lbl = UIFactory.label(title, size: 11.5, weight: .medium, color: StudioTheme.secondaryText)
            lbl.widthAnchor.constraint(equalToConstant: 138).isActive = true
            return UIFactory.hStack(spacing: 8, alignment: .centerY, views: [lbl] + views)
        }

        func makeCard(title: String, subtitle: String, rows: [NSView]) -> CardView {
            let card = CardView()
            card.cornerRadius = 10
            let header = UIFactory.hStack(spacing: 8, alignment: .firstBaseline, views: [
                UIFactory.label(title, size: 12.5, weight: .bold, color: StudioTheme.primaryText),
                UIFactory.label(subtitle, size: 11, color: StudioTheme.tertiaryText),
                UIFactory.spacer(),
            ])
            let allRows: [NSView] = [header, UIFactory.divider()] + rows
            let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: allRows)
            for row in allRows {
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            card.addAutoLayoutSubview(stack)
            stack.pinEdges(to: card, insets: .init(top: 11, left: 14, bottom: 12, right: 14))
            return card
        }

        // Card 1: Hardware & Performance Preset
        let rPreset = formRow("算力档位预设:", views: [presetSegment, UIFactory.spacer()])
        let rBackend = formRow("推理后端调度:", views: [backendPopup, UIFactory.spacer()])
        backendHintLabel.isHidden = true
        let rThreads = formRow("并发与批处理:", views: [
            UIFactory.label("分析并行盘面:", size: 11, color: StudioTheme.secondaryText), analysisThreadsField,
            UIFactory.label("MCTS搜索线程:", size: 11, color: StudioTheme.secondaryText), searchThreadsField,
            UIFactory.label("NN最大Batch:", size: 11, color: StudioTheme.secondaryText), batchSizeField,
            UIFactory.label("哈希表(2^N):", size: 11, color: StudioTheme.secondaryText), cachePowerField,
            UIFactory.spacer(),
        ])
        let rEvalCache = formRow("子树评估缓存:", views: [evalCacheCheck, clearMemCacheBtn, UIFactory.spacer()])
        let rEnvSummary = formRow("二进制与硬件诊断:", views: [envSummaryLabel])
        rEnvSummary.isHidden = true
        envSummaryRow = rEnvSummary

        let card1 = makeCard(
            title: "1. 性能预设与 Apple Silicon 硬件加速",
            subtitle: "默认推荐使用 Metal GPU 优先；支持异构并行、线程数与批处理微调",
            rows: [rPreset, rBackend, backendHintLabel, rThreads, rEvalCache, rEnvSummary]
        )

        // Card 2: Per-Scenario Search Budgets
        let rVisits = formRow("各场景 Visits:", views: [
            UIFactory.label("逐手自动:", size: 11, color: StudioTheme.secondaryText), autoVisitsField,
            UIFactory.label("手动深度:", size: 11, color: StudioTheme.secondaryText), visitsField,
            UIFactory.label("全盘扫描:", size: 11, color: StudioTheme.secondaryText), scanVisitsField,
            UIFactory.label("扫描步长:", size: 11, color: StudioTheme.secondaryText), scanStridePopup,
            UIFactory.spacer(),
        ])
        let rTwoStage = formRow("二阶段全盘扫描:", views: [
            twoStageScanCheck,
            UIFactory.label("阶段1粗扫 Visits:", size: 11, color: StudioTheme.secondaryText), quickScanCoarseVisitsField,
            UIFactory.spacer(),
        ])
        let rTimeNoise = formRow("限时与探索噪声:", views: [
            UIFactory.label("单步限时(秒,0=不限):", size: 11, color: StudioTheme.secondaryText), maxTimeField,
            UIFactory.label("wideRootNoise(0~0.2):", size: 11, color: StudioTheme.secondaryText), wideRootNoiseField,
            UIFactory.label("PDA(-3~3):", size: 11, color: StudioTheme.secondaryText), pdaField,
            UIFactory.spacer(),
        ])
        let rStreamPonder = formRow("流式思考与策略:", views: [
            UIFactory.label("流式间隔(秒,0=关):", size: 11, color: StudioTheme.secondaryText), streamIntervalField,
            UIFactory.label("后台思考上限(V):", size: 11, color: StudioTheme.secondaryText), ponderVisitsField,
            includePolicyCheck,
            UIFactory.spacer(),
        ])

        let card2 = makeCard(
            title: "2. 分场景搜索计算量、流式增量与探索度",
            subtitle: "配置自动跟算、深度分析、全盘二阶段扫描、流式推送、后台思考上限与 PDA 偏置",
            rows: [rVisits, rTwoStage, rTimeNoise, rStreamPonder]
        )

        // Card 3: Rules, Komi & Candidate Thresholds
        let rRules = formRow("围棋规则与贴目:", views: [
            rulesPopup,
            UIFactory.label("默认贴目:", size: 11, color: StudioTheme.secondaryText), defaultKomiField,
            autoSyncKomiCheck,
            UIFactory.spacer(),
        ])
        let rEndgame = formRow("终局行为微调:", views: [
            conservativePassCheck,
            preventCleanupCheck,
            UIFactory.spacer(),
        ])
        let rViz = formRow("选点与领地阈值:", views: [
            UIFactory.label("最多选点数:", size: 11, color: StudioTheme.secondaryText), maxCandidatesField,
            UIFactory.label("最低访问占比:", size: 11, color: StudioTheme.secondaryText), minVisitRatioField,
            UIFactory.label("悬停变化图手数:", size: 11, color: StudioTheme.secondaryText), pvLenField,
            UIFactory.label("领地阈值:", size: 11, color: StudioTheme.secondaryText), ownershipThresholdField,
            UIFactory.spacer(),
        ])

        let card3 = makeCard(
            title: "3. 棋规贴目与选点过滤阈值",
            subtitle: "控制规则体系、默认贴目、选点数量、长尾过滤、变化图长度与领地归属阈值",
            rows: [rRules, rEndgame, rViz]
        )

        // Card 4: Local Human-vs-AI
        let rGTP0 = formRow("对弈引擎架构:", views: [singleEngineCheck, UIFactory.spacer()])
        let rGTP1 = formRow("对弈强度与让子:", views: [
            UIFactory.label("对弈Visits:", size: 11, color: StudioTheme.secondaryText), gtpVisitsField,
            UIFactory.label("限时(秒,0=不限):", size: 11, color: StudioTheme.secondaryText), gtpTimeField,
            UIFactory.label("固定让子:", size: 11, color: StudioTheme.secondaryText), handicapPopup,
            UIFactory.label("落子延迟(秒):", size: 11, color: StudioTheme.secondaryText), moveDelayField,
            UIFactory.spacer(),
        ])
        let rGTP2 = formRow("认输策略:", views: [
            allowResignCheck,
            UIFactory.label("认输胜率阈值(%):", size: 11, color: StudioTheme.secondaryText), resignThresholdField,
            UIFactory.label("连续手数:", size: 11, color: StudioTheme.secondaryText), resignTurnsField,
            UIFactory.spacer(),
        ])
        let rGTP3 = formRow("陪练性格与定段:", views: [
            opponentModePopup,
            UIFactory.label("定段(-19~9):", size: 11, color: StudioTheme.secondaryText), calibratedRankField,
            UIFactory.label("控损(目):", size: 11, color: StudioTheme.secondaryText), scoreLossStrengthField,
            UIFactory.label("半目目标:", size: 11, color: StudioTheme.secondaryText), jigoLeadField,
            UIFactory.spacer(),
        ])
        let rGTP4 = formRow("陪练增强开关:", views: [
            autoHandicapPDACheck, antiMirrorCheck, naturalThinkDelayCheck, smartPassCheck, autoAdjustRankCheck, UIFactory.spacer(),
        ])

        let card4 = makeCard(
            title: "4. 本地离线人机对弈与多性格陪练 (单引擎 / GTP)",
            subtitle: "8 种陪练性格（全力/拟人历代职业/定段/控损/半目/定型/实地/外势）、让子 PDA、防模仿棋与思考节奏",
            rows: [rGTP0, rGTP1, rGTP2, rGTP3, rGTP4]
        )

        // Card 5: Cache Maintenance & Advanced Path / .cfg Overrides
        let rDiskToggle = formRow("磁盘局面缓存:", views: [diskCacheCheck, UIFactory.spacer()])
        let rDiskStats = formRow("局面缓存统计:", views: [diskCacheStatsLabel, UIFactory.spacer(), clearDiskCacheBtn])
        let rCompiledStats = formRow("编译缓存维护:", views: [compiledCacheStatsLabel, UIFactory.spacer(), clearCompiledCacheBtn])
        let rManualMain = formRow("主权重路径覆盖:", views: [modelField, pickModelBtn])
        let rManualHuman = formRow("拟人权重路径覆盖:", views: [humanModelField, pickHumanBtn])
        let rExtToggle = formRow("外部配置文件:", views: [useExternalCfgCheck, UIFactory.spacer()])
        let rExtAnalysis = formRow("外部 Analysis.cfg:", views: [analysisCfgField, pickAnalysisCfgBtn])
        let rExtGTP = formRow("外部 GTP.cfg:", views: [gtpCfgField, pickGTPCfgBtn])
        let rOverride = formRow("附加 override-config:", views: [customOverrideField])

        let card5 = makeCard(
            title: "5. 缓存维护与高级路径 / .cfg 覆盖",
            subtitle: "管理本地磁盘缓存、CoreML/ANE 临时编译缓存，或手动指定权重与自定义 .cfg",
            rows: [
                rDiskToggle,
                rDiskStats,
                rCompiledStats,
                UIFactory.divider(),
                rManualMain,
                rManualHuman,
                rExtToggle,
                rExtAnalysis,
                rExtGTP,
                rOverride,
            ]
        )

        let cards: [NSView] = [card1, card2, card3, card4, card5]
        let formStack = UIFactory.vStack(spacing: 12, alignment: .leading, views: cards)
        for card in cards {
            card.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
        }

        let docView = FlippedKataGoCenterView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addAutoLayoutSubview(formStack)
        formStack.pinEdges(to: docView, insets: .init(top: 2, left: 2, bottom: 8, right: 2))

        let formScroll = NSScrollView()
        formScroll.documentView = docView
        formScroll.hasVerticalScroller = true
        formScroll.hasHorizontalScroller = false
        formScroll.drawsBackground = false
        formScroll.borderType = .noBorder
        formScroll.autohidesScrollers = true
        docView.widthAnchor.constraint(equalTo: formScroll.contentView.widthAnchor).isActive = true

        configureMonoTextView(outputTextView)
        outputTextView.string = "点击「自检基准 (19路)」测试当前后端吞吐速度 (Visits/s)，或点击「预览 .cfg」审阅应用生成的完整配置。"
        let outScroll = makeScroll(for: outputTextView)
        outScroll.heightAnchor.constraint(equalToConstant: 128).isActive = true

        let pageStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            actionsBar,
            formScroll,
            outScroll,
        ])
        for v in [actionsBar, formScroll, outScroll] {
            v.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
        }
        formScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        parametersPageView.addAutoLayoutSubview(pageStack)
        pageStack.pinEdges(to: parametersPageView)
    }

    // MARK: - Page 2 Construction: Remote GPU Compute (WebSocket / SSH Tunnel)

    private func buildRemotePage() {
        remoteModeSegment.segmentStyle = .rounded
        remoteModeSegment.controlSize = .regular
        remoteModeSegment.target = self
        remoteModeSegment.action = #selector(remoteModeChanged)

        remoteProbeBtn.target = self
        remoteProbeBtn.action = #selector(probeRemoteKataGoAction)
        remoteSaveBtn.target = self
        remoteSaveBtn.action = #selector(saveRemoteConfigAction)

        for f in [remoteWSURLField, remoteSSHHostField, remoteSSHUserField, remoteSSHKeyField, remoteSSHCommandField] {
            f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        }
        for (f, w) in [(remoteSSHPortField, CGFloat(64)), (remoteMaxReconnectField, CGFloat(54)), (remoteBackoffBaseField, CGFloat(58))] {
            f.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            f.alignment = .right
            f.widthAnchor.constraint(equalToConstant: w).isActive = true
        }

        let pickSSHKeyBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickSSHIdentityKey))

        func formRow(_ title: String, views: [NSView]) -> NSStackView {
            let lbl = UIFactory.label(title, size: 11.5, weight: .medium, color: StudioTheme.secondaryText)
            lbl.widthAnchor.constraint(equalToConstant: 138).isActive = true
            return UIFactory.hStack(spacing: 8, alignment: .centerY, views: [lbl] + views)
        }

        func makeCard(title: String, subtitle: String, rows: [NSView]) -> CardView {
            let card = CardView()
            card.cornerRadius = 10
            let header = UIFactory.hStack(spacing: 8, alignment: .firstBaseline, views: [
                UIFactory.label(title, size: 12.5, weight: .bold, color: StudioTheme.primaryText),
                UIFactory.label(subtitle, size: 11, color: StudioTheme.tertiaryText),
                UIFactory.spacer(),
            ])
            let allRows: [NSView] = [header, UIFactory.divider()] + rows
            let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: allRows)
            for row in allRows {
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            card.addAutoLayoutSubview(stack)
            stack.pinEdges(to: card, insets: .init(top: 11, left: 14, bottom: 12, right: 14))
            return card
        }

        let actionsBar = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("可将分析请求路由至局域网/云端 NVIDIA GPU 节点；凭据由 macOS Keychain 托管", size: 11.5, color: StudioTheme.secondaryText),
            UIFactory.spacer(),
            remoteProbeBtn,
            remoteSaveBtn,
        ])

        let modeCard = makeCard(
            title: "1. 分析引擎算力路由",
            subtitle: "实时复盘、双引擎局面分析、后台队列与死活分析共用当前算力通道",
            rows: [
                formRow("运行模式:", views: [remoteModeSegment, UIFactory.spacer()]),
                formRow("说明:", views: [remoteModeHintLabel]),
            ]
        )

        let wsCard = makeCard(
            title: "2. 远程 WebSocket 节点 (ws / wss)",
            subtitle: "兼容标准 KataGo Analysis JSON-Lines WebSocket 网关，支持断线指数退避重连与未完成查询重放",
            rows: [
                formRow("WebSocket 地址:", views: [remoteWSURLField]),
                formRow("Bearer 鉴权令牌:", views: [remoteBearerField]),
                formRow("自动重连策略:", views: [
                    UIFactory.label("最大次数", size: 11, color: StudioTheme.secondaryText),
                    remoteMaxReconnectField,
                    UIFactory.label("基础退避(秒)", size: 11, color: StudioTheme.secondaryText),
                    remoteBackoffBaseField,
                    UIFactory.spacer(),
                ]),
            ]
        )
        remoteWSCard = wsCard

        let sshCard = makeCard(
            title: "3. 远程 SSH 隧道节点",
            subtitle: "通过本机 /usr/bin/ssh 非交互隧道 (BatchMode=yes) 直接调用远端 katago analysis",
            rows: [
                formRow("主机与端口:", views: [
                    remoteSSHHostField,
                    UIFactory.label("端口", size: 11, color: StudioTheme.secondaryText),
                    remoteSSHPortField,
                ]),
                formRow("用户名:", views: [remoteSSHUserField]),
                formRow("SSH 私钥 (可选):", views: [remoteSSHKeyField, pickSSHKeyBtn]),
                formRow("远端启动命令:", views: [remoteSSHCommandField]),
            ]
        )
        remoteSSHCard = sshCard

        let probeCard = makeCard(
            title: "4. 连通性与延迟探测",
            subtitle: "发送 9路 1-visit 轻量握手请求验证远端 KataGo 协议与 RTT 延迟",
            rows: [
                formRow("最近探测结果:", views: [remoteProbeStatusLabel]),
            ]
        )

        let cards: [NSView] = [modeCard, wsCard, sshCard, probeCard]
        let formStack = UIFactory.vStack(spacing: 12, alignment: .leading, views: cards)
        for card in cards {
            card.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
        }

        let docView = FlippedKataGoCenterView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addAutoLayoutSubview(formStack)
        formStack.pinEdges(to: docView, insets: .init(top: 2, left: 2, bottom: 8, right: 2))

        let formScroll = NSScrollView()
        formScroll.documentView = docView
        formScroll.hasVerticalScroller = true
        formScroll.hasHorizontalScroller = false
        formScroll.drawsBackground = false
        formScroll.borderType = .noBorder
        formScroll.autohidesScrollers = true
        docView.widthAnchor.constraint(equalTo: formScroll.contentView.widthAnchor).isActive = true

        let pageStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            actionsBar,
            formScroll,
        ])
        for v in [actionsBar, formScroll] {
            v.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
        }
        formScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        remotePageView.addAutoLayoutSubview(pageStack)
        pageStack.pinEdges(to: remotePageView)
    }

    private func configureMonoTextView(_ tv: NSTextView) {
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.backgroundColor = StudioTheme.cardSurface
        tv.textContainerInset = NSSize(width: 8, height: 8)
    }

    private func makeScroll(for tv: NSTextView) -> NSScrollView {
        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        tv.autoresizingMask = [.width]
        return sv
    }

    // MARK: - Store Binding & Sync

    private func bindStore() {
        store.didChange
            .filter { $0 == .diagnostics || $0 == .settings }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.window?.isVisible == true else { return }
                let storedConfig = self.store.context.localKataGoConfig
                if self.lastSyncedConfig != storedConfig {
                    self.applyConfigToFields(storedConfig)
                    self.lastSyncedConfig = storedConfig
                } else {
                    self.refreshEnvAndProbeControls(cfg: storedConfig)
                }
                self.renderModelsPage(forceListRebuild: false)
                self.refreshRuntimeAndCacheStatus()
            }
            .store(in: &cancellables)
    }

    private func loadFieldsFromStore(force: Bool) {
        let cfg = store.context.localKataGoConfig
        if force || lastSyncedConfig != cfg {
            applyConfigToFields(cfg)
            lastSyncedConfig = cfg
        }
        diskCacheCheck.state = store.context.diskAnalysisCacheEnabled ? .on : .off
    }

    private func applyConfigToFields(_ cfg: LocalKataGoConfig) {
        isSyncingFields = true
        defer { isSyncingFields = false }

        binaryField.stringValue = cfg.binaryPath
        modelField.stringValue = cfg.modelPath
        humanModelField.stringValue = cfg.humanModelPath
        headerSummaryLabel.stringValue = Self.formatConfigSummary(cfg)

        if let hpIdx = KataGoHumanSLProfilePreset.allCases.firstIndex(where: { $0.rawValue == cfg.humanSLProfile }) {
            humanProfilePopup.selectItem(at: hpIdx)
        } else {
            humanProfilePopup.selectItem(at: 0)
        }

        if let pIdx = KataGoPerformancePreset.allCases.firstIndex(of: cfg.preset) {
            presetSegment.selectedSegment = pIdx
        }
        if let bIdx = KataGoComputeBackendMode.allCases.firstIndex(of: cfg.computeBackend) {
            backendPopup.selectItem(at: bIdx)
        }
        updateBackendHint(for: cfg.computeBackend)

        analysisThreadsField.stringValue = "\(cfg.numAnalysisThreads)"
        searchThreadsField.stringValue = "\(cfg.numSearchThreads)"
        batchSizeField.stringValue = "\(cfg.nnMaxBatchSize)"
        cachePowerField.stringValue = "\(cfg.nnCacheSizePowerOfTwo)"
        evalCacheCheck.state = cfg.useEvalCache ? .on : .off

        refreshEnvAndProbeControls(cfg: cfg)

        autoVisitsField.stringValue = "\(cfg.autoStepMaxVisits)"
        visitsField.stringValue = "\(cfg.maxVisits)"
        scanVisitsField.stringValue = "\(cfg.fullScanMaxVisits)"
        if let sIdx = KataGoFullScanStrideMode.allCases.firstIndex(of: cfg.fullScanStrideMode) {
            scanStridePopup.selectItem(at: sIdx)
        }
        twoStageScanCheck.state = cfg.enableTwoStageFullScan ? .on : .off
        quickScanCoarseVisitsField.stringValue = "\(cfg.quickScanCoarseVisits)"
        maxTimeField.stringValue = cfg.maxTimeSeconds > 0 ? String(format: "%.1f", cfg.maxTimeSeconds) : "0"
        wideRootNoiseField.stringValue = String(format: "%.2f", cfg.wideRootNoise)
        streamIntervalField.stringValue = cfg.streamingReportIntervalSeconds > 0
            ? String(format: "%.2f", cfg.streamingReportIntervalSeconds)
            : "0"
        ponderVisitsField.stringValue = "\(cfg.ponderMaxVisits)"
        pdaField.stringValue = String(format: "%.1f", cfg.playoutDoublingAdvantage)
        includePolicyCheck.state = cfg.includePolicyInAnalysis ? .on : .off

        if let rIdx = KataGoRuleSet.allCases.firstIndex(where: { $0.rawValue == cfg.rules.lowercased() }) {
            rulesPopup.selectItem(at: rIdx)
        }
        autoSyncKomiCheck.state = cfg.autoSyncKomiWithRules ? .on : .off
        defaultKomiField.stringValue = String(format: "%.1f", cfg.defaultKomi)
        conservativePassCheck.state = cfg.conservativePass ? .on : .off
        preventCleanupCheck.state = cfg.preventCleanupPhase ? .on : .off
        maxCandidatesField.stringValue = "\(cfg.maxCandidateCount)"
        minVisitRatioField.stringValue = String(format: "%.3f", cfg.minCandidateVisitRatio)
        pvLenField.stringValue = "\(cfg.pvMaxLength)"
        ownershipThresholdField.stringValue = String(format: "%.2f", cfg.ownershipThreshold)

        singleEngineCheck.state = cfg.useSingleEngineForPlay ? .on : .off
        gtpVisitsField.stringValue = "\(cfg.gtpMaxVisits)"
        gtpTimeField.stringValue = cfg.gtpMaxTimeSeconds > 0 ? String(format: "%.1f", cfg.gtpMaxTimeSeconds) : "0"
        if let hIdx = handicapChoices.firstIndex(where: { $0.0 == cfg.gtpHandicapStones }) {
            handicapPopup.selectItem(at: hIdx)
        } else {
            handicapPopup.selectItem(at: 0)
        }
        moveDelayField.stringValue = String(format: "%.2f", cfg.gtpMoveDelaySeconds)
        allowResignCheck.state = cfg.gtpAllowResignation ? .on : .off
        resignThresholdField.stringValue = String(format: "%.1f", cfg.gtpResignThresholdPercent)
        resignTurnsField.stringValue = "\(cfg.opponentConfig.resignConsecutiveTurns)"
        if let oIdx = KataGoOpponentMode.allCases.firstIndex(of: cfg.opponentConfig.mode) {
            opponentModePopup.selectItem(at: oIdx)
        }
        calibratedRankField.stringValue = String(format: "%.1f", cfg.opponentConfig.calibratedRankNumeric)
        scoreLossStrengthField.stringValue = String(format: "%.1f", cfg.opponentConfig.scoreLossStrength)
        jigoLeadField.stringValue = String(format: "%.1f", cfg.opponentConfig.jigoTargetLead)
        autoHandicapPDACheck.state = cfg.opponentConfig.enableAutoHandicapPDA ? .on : .off
        antiMirrorCheck.state = cfg.opponentConfig.enableAntiMirror ? .on : .off
        naturalThinkDelayCheck.state = cfg.opponentConfig.enableNaturalThinkDelay ? .on : .off
        smartPassCheck.state = cfg.opponentConfig.enableOwnershipSettledPass ? .on : .off
        autoAdjustRankCheck.state = cfg.opponentConfig.enableAutoRankAdjust ? .on : .off

        useExternalCfgCheck.state = cfg.useExternalConfigFiles ? .on : .off
        analysisCfgField.stringValue = cfg.analysisConfigPath
        gtpCfgField.stringValue = cfg.gtpConfigPath
        customOverrideField.stringValue = cfg.customOverrideConfig
        updateExternalCfgFieldEnablement()

        if let mIdx = KataGoComputeMode.allCases.firstIndex(of: cfg.remoteConfig.mode) {
            remoteModeSegment.selectedSegment = mIdx
        }
        remoteWSURLField.stringValue = cfg.remoteConfig.webSocketURL
        remoteBearerField.stringValue = store.settings.loadRemoteKataGoBearerToken(account: cfg.remoteConfig.bearerTokenKeychainAccount)
        remoteSSHHostField.stringValue = cfg.remoteConfig.sshHost
        remoteSSHPortField.stringValue = "\(cfg.remoteConfig.sshPort)"
        remoteSSHUserField.stringValue = cfg.remoteConfig.sshUsername
        remoteSSHKeyField.stringValue = cfg.remoteConfig.sshIdentityFile
        remoteSSHCommandField.stringValue = cfg.remoteConfig.sshRemoteCommand
        remoteMaxReconnectField.stringValue = "\(cfg.remoteConfig.maxReconnectAttempts)"
        remoteBackoffBaseField.stringValue = String(format: "%.2f", cfg.remoteConfig.reconnectBaseDelaySeconds)
        updateRemoteModeFieldEnablement(for: cfg.remoteConfig.mode)
        refreshRemoteProbeControls()
    }

    private func refreshEnvAndProbeControls(cfg: LocalKataGoConfig) {
        var envNotes: [String] = []
        if let rep = store.settings.kataGoEnvReport {
            envNotes.append(rep.summaryText)
            if let warn = rep.compatibilityWarning { envNotes.append("⚠ \(warn)") }
        }
        if let bench = store.settings.kataGoBenchmarkResult {
            envNotes.append("基准：\(bench.summaryText)")
        }
        envSummaryLabel.stringValue = envNotes.joined(separator: "\n")
        envSummaryRow?.isHidden = envNotes.isEmpty
        envProbeBtn.title = store.settings.isProbingKataGoEnv ? "探测中…" : "环境探测"
        envProbeBtn.isEnabled = !store.settings.isProbingKataGoEnv && cfg.isBinaryAvailable
        benchmarkBtn.title = store.settings.isRunningKataGoBenchmark ? "调优中…" : "线程基准调优"
        benchmarkBtn.isEnabled = !store.settings.isRunningKataGoBenchmark && cfg.isBinaryAvailable && cfg.isModelAvailable
        refreshRemoteProbeControls()
    }

    private func refreshRemoteProbeControls() {
        let mode = selectedRemoteModeFromSegment()
        remoteProbeBtn.title = store.settings.isProbingRemoteKataGo ? "探测中…" : "测试连通性 & 延迟"
        remoteProbeBtn.isEnabled = !store.settings.isProbingRemoteKataGo && mode.isRemote
        if let res = store.settings.lastRemoteProbeResult {
            remoteProbeStatusLabel.stringValue = res.summaryText
            remoteProbeStatusLabel.textColor = res.success ? StudioTheme.jade : StudioTheme.vermilion
        } else {
            remoteProbeStatusLabel.stringValue = mode.isRemote
                ? "点击右上角「测试连通性 & 延迟」发起 9路 1-visit 握手验证"
                : "当前为本机进程模式，切换到 WebSocket 或 SSH 隧道后可测试远程连通性"
            remoteProbeStatusLabel.textColor = StudioTheme.secondaryText
        }
    }

    private func selectedRemoteModeFromSegment() -> KataGoComputeMode {
        let all = KataGoComputeMode.allCases
        let idx = remoteModeSegment.selectedSegment
        if idx >= 0, idx < all.count { return all[idx] }
        return .local
    }

    private func updateRemoteModeFieldEnablement(for mode: KataGoComputeMode) {
        let isWS = (mode == .webSocket)
        let isSSH = (mode == .sshTunnel)
        remoteWSURLField.isEnabled = isWS
        remoteBearerField.isEnabled = isWS
        remoteMaxReconnectField.isEnabled = isWS
        remoteBackoffBaseField.isEnabled = isWS
        remoteSSHHostField.isEnabled = isSSH
        remoteSSHPortField.isEnabled = isSSH
        remoteSSHUserField.isEnabled = isSSH
        remoteSSHKeyField.isEnabled = isSSH
        remoteSSHCommandField.isEnabled = isSSH
        remoteWSCard?.alphaValue = isWS ? 1.0 : 0.62
        remoteSSHCard?.alphaValue = isSSH ? 1.0 : 0.62
        switch mode {
        case .local:
            remoteModeHintLabel.stringValue = "使用本机 Apple Silicon Metal / CPU 子进程运行 KataGo，支持离线双引擎快速粗扫。"
        case .webSocket:
            remoteModeHintLabel.stringValue = "通过 ws:// 或 wss:// 连接远端 KataGo Analysis WebSocket 服务；适合云端/局域网 NVIDIA GPU 工作站。"
        case .sshTunnel:
            remoteModeHintLabel.stringValue = "通过 SSH 密钥非交互隧道启动远端 katago analysis（请先确保免密 SSH 公钥登录已配置）。"
        @unknown default:
            remoteModeHintLabel.stringValue = ""
        }
    }

    private func updateBackendHint(for backend: KataGoComputeBackendMode) {
        switch backend {
        case .metalMux, .metalANE:
            backendHintLabel.stringValue = "提示：CoreML/ANE 模式仅支持 v8–v17 权重，且每次冷启动需编译临时 CoreML 模型；日常对局与复盘推荐使用「Metal GPU 优先」。"
            backendHintLabel.isHidden = false
        case .defaultAuto, .metalGPU:
            backendHintLabel.stringValue = ""
            backendHintLabel.isHidden = true
        @unknown default:
            backendHintLabel.stringValue = ""
            backendHintLabel.isHidden = true
        }
    }

    private func updateExternalCfgFieldEnablement() {
        let enabled = (useExternalCfgCheck.state == .on)
        analysisCfgField.isEnabled = enabled
        gtpCfgField.isEnabled = enabled
    }

    private func refreshRuntimeAndCacheStatus() {
        runtimeBadgeTask?.cancel()
        let cfg = store.context.localKataGoConfig
        headerSummaryLabel.stringValue = Self.formatConfigSummary(cfg)
        diskCacheCheck.state = store.context.diskAnalysisCacheEnabled ? .on : .off

        if cfg.remoteConfig.mode.isRemote {
            if !cfg.isReadyForAnalysis {
                statusPill.configure(text: "远程配置未完整", color: StudioTheme.amber)
                stopBtn.isEnabled = false
            }
        } else if !cfg.isBinaryAvailable {
            statusPill.configure(text: "未找到 katago", color: StudioTheme.vermilion)
            stopBtn.isEnabled = false
        } else if !cfg.isReadyForAnalysis {
            statusPill.configure(text: "缺少权重文件", color: StudioTheme.amber)
            stopBtn.isEnabled = false
        }

        runtimeBadgeTask = Task { [weak self] in
            guard let self else { return }
            async let statusTask = self.store.settings.fetchLocalKataGoRuntimeStatus()
            async let cacheStatsTask = self.store.settings.refreshKataGoDiskCacheStats(notifyObservers: false)
            let (st, stats) = await (statusTask, cacheStatsTask)
            guard !Task.isCancelled else { return }

            if cfg.isReadyForAnalysis {
                let color: NSColor
                switch st.lifecycleState {
                case .starting, .tuning, .warming, .reconnecting:
                    color = StudioTheme.amber
                case .failed:
                    color = StudioTheme.vermilion
                case .ready:
                    color = StudioTheme.jade
                case .stopped:
                    color = st.anyProcessRunning ? StudioTheme.jade : StudioTheme.indigo
                @unknown default:
                    color = st.anyProcessRunning ? StudioTheme.jade : StudioTheme.indigo
                }
                self.statusPill.configure(text: st.summaryBadgeText, color: color)
                self.stopBtn.isEnabled = st.anyProcessRunning
                self.recoverBtn.isEnabled = !self.store.settings.isRecoveringKataGoEngine
                self.recoverBtn.title = self.store.settings.isRecoveringKataGoEngine ? "恢复中…" : "恢复引擎"
            } else {
                self.recoverBtn.isEnabled = false
                self.recoverBtn.title = "恢复引擎"
            }

            let mb = Double(stats.totalBytes) / (1024.0 * 1024.0)
            self.diskCacheStatsLabel.stringValue = String(format: "%d 条局面记录 · %.2f MB", stats.fileCount, mb)
            self.clearDiskCacheBtn.isEnabled = stats.fileCount > 0

            if let compiled = self.store.settings.kataGoCompiledCacheStats {
                let cmb = Double(compiled.totalBytes) / (1024.0 * 1024.0)
                self.compiledCacheStatsLabel.stringValue = String(
                    format: "CoreML/ANE %d 项 (临时 %d / ANE %d) · %.1f MB",
                    compiled.totalCount, compiled.tempModelCount, compiled.aneBundleCount, cmb
                )
                self.clearCompiledCacheBtn.isEnabled = compiled.totalCount > 0
            } else {
                self.compiledCacheStatsLabel.stringValue = "CoreML/ANE 0 项 · 0.0 MB"
                self.clearCompiledCacheBtn.isEnabled = false
            }
        }
    }

    private func collectConfigFromFields() -> LocalKataGoConfig {
        var cfg = store.context.localKataGoConfig

        func intVal(_ field: NSTextField, fallback: Int, range: ClosedRange<Int>) -> Int {
            let v = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
            return min(range.upperBound, max(range.lowerBound, v))
        }

        func doubleVal(_ field: NSTextField, fallback: Double, range: ClosedRange<Double>) -> Double {
            let v = Double(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
            return min(range.upperBound, max(range.lowerBound, v))
        }

        cfg.binaryPath = binaryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.modelPath = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.humanModelPath = humanModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let hpAll = KataGoHumanSLProfilePreset.allCases
        let hpIdx = humanProfilePopup.indexOfSelectedItem
        if hpIdx >= 0, hpIdx < hpAll.count {
            cfg.humanSLProfile = hpAll[hpIdx].rawValue
        }

        let pAll = KataGoPerformancePreset.allCases
        let pIdx = presetSegment.selectedSegment
        if pIdx >= 0, pIdx < pAll.count {
            cfg.preset = pAll[pIdx]
        }

        let bAll = KataGoComputeBackendMode.allCases
        let bIdx = backendPopup.indexOfSelectedItem
        if bIdx >= 0, bIdx < bAll.count {
            cfg.computeBackend = bAll[bIdx]
        }

        cfg.numAnalysisThreads = intVal(analysisThreadsField, fallback: 2, range: 1...16)
        cfg.numSearchThreads = intVal(searchThreadsField, fallback: 6, range: 1...64)
        cfg.nnMaxBatchSize = intVal(batchSizeField, fallback: 16, range: 1...256)
        cfg.nnCacheSizePowerOfTwo = intVal(cachePowerField, fallback: 20, range: 14...25)
        cfg.useEvalCache = (evalCacheCheck.state == .on)

        cfg.autoStepMaxVisits = intVal(autoVisitsField, fallback: 100, range: 10...5_000)
        cfg.maxVisits = intVal(visitsField, fallback: 300, range: 10...20_000)
        cfg.fullScanMaxVisits = intVal(scanVisitsField, fallback: 60, range: 10...5_000)

        let sAll = KataGoFullScanStrideMode.allCases
        let sIdx = scanStridePopup.indexOfSelectedItem
        if sIdx >= 0, sIdx < sAll.count {
            cfg.fullScanStrideMode = sAll[sIdx]
        }
        cfg.enableTwoStageFullScan = (twoStageScanCheck.state == .on)
        cfg.quickScanCoarseVisits = intVal(quickScanCoarseVisitsField, fallback: 24, range: 1...500)
        cfg.maxTimeSeconds = doubleVal(maxTimeField, fallback: 0, range: 0...300)
        cfg.wideRootNoise = doubleVal(wideRootNoiseField, fallback: 0.04, range: 0...0.50)
        cfg.streamingReportIntervalSeconds = doubleVal(streamIntervalField, fallback: 0.25, range: 0...5.0)
        cfg.ponderMaxVisits = intVal(ponderVisitsField, fallback: 5000, range: 200...50_000)
        cfg.playoutDoublingAdvantage = doubleVal(pdaField, fallback: 0.0, range: -3.0...3.0)
        cfg.includePolicyInAnalysis = (includePolicyCheck.state == .on)

        let rAll = KataGoRuleSet.allCases
        let rIdx = rulesPopup.indexOfSelectedItem
        if rIdx >= 0, rIdx < rAll.count {
            cfg.rules = rAll[rIdx].rawValue
        }
        cfg.autoSyncKomiWithRules = (autoSyncKomiCheck.state == .on)
        cfg.defaultKomi = doubleVal(defaultKomiField, fallback: 7.5, range: -50...50)
        cfg.conservativePass = (conservativePassCheck.state == .on)
        cfg.preventCleanupPhase = (preventCleanupCheck.state == .on)

        cfg.maxCandidateCount = intVal(maxCandidatesField, fallback: 6, range: 1...15)
        cfg.minCandidateVisitRatio = doubleVal(minVisitRatioField, fallback: 0.015, range: 0...0.25)
        cfg.pvMaxLength = intVal(pvLenField, fallback: 10, range: 2...30)
        cfg.ownershipThreshold = doubleVal(ownershipThresholdField, fallback: 0.55, range: 0.15...0.95)

        cfg.useSingleEngineForPlay = (singleEngineCheck.state == .on)
        cfg.gtpMaxVisits = intVal(gtpVisitsField, fallback: 160, range: 10...10_000)
        cfg.gtpMaxTimeSeconds = doubleVal(gtpTimeField, fallback: 0, range: 0...300)
        let hIdx = handicapPopup.indexOfSelectedItem
        if hIdx >= 0, hIdx < handicapChoices.count {
            cfg.gtpHandicapStones = handicapChoices[hIdx].0
        }
        cfg.gtpMoveDelaySeconds = doubleVal(moveDelayField, fallback: 0.25, range: 0...5.0)
        cfg.gtpAllowResignation = (allowResignCheck.state == .on)
        cfg.gtpResignThresholdPercent = doubleVal(resignThresholdField, fallback: 5.0, range: 1.0...25.0)

        let oAll = KataGoOpponentMode.allCases
        let oIdx = opponentModePopup.indexOfSelectedItem
        if oIdx >= 0, oIdx < oAll.count {
            cfg.opponentConfig.mode = oAll[oIdx]
        }
        cfg.opponentConfig.resignConsecutiveTurns = intVal(resignTurnsField, fallback: 3, range: 1...6)
        cfg.opponentConfig.calibratedRankNumeric = doubleVal(calibratedRankField, fallback: 1.0, range: -19.0...9.0)
        cfg.opponentConfig.scoreLossStrength = doubleVal(scoreLossStrengthField, fallback: 1.5, range: 0.2...8.0)
        cfg.opponentConfig.jigoTargetLead = doubleVal(jigoLeadField, fallback: 0.5, range: -10.0...10.0)
        cfg.opponentConfig.enableAutoHandicapPDA = (autoHandicapPDACheck.state == .on)
        cfg.opponentConfig.enableAntiMirror = (antiMirrorCheck.state == .on)
        cfg.opponentConfig.enableNaturalThinkDelay = (naturalThinkDelayCheck.state == .on)
        cfg.opponentConfig.enableOwnershipSettledPass = (smartPassCheck.state == .on)
        cfg.opponentConfig.enableAutoRankAdjust = (autoAdjustRankCheck.state == .on)

        cfg.useExternalConfigFiles = (useExternalCfgCheck.state == .on)
        cfg.analysisConfigPath = analysisCfgField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.gtpConfigPath = gtpCfgField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.customOverrideConfig = customOverrideField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        cfg.remoteConfig = collectRemoteConfigFromFields(base: cfg.remoteConfig)
        return cfg
    }

    private func collectRemoteConfigFromFields(base: KataGoRemoteConfig) -> KataGoRemoteConfig {
        let port = Int(remoteSSHPortField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        let maxRec = Int(remoteMaxReconnectField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 5
        let baseDelay = Double(remoteBackoffBaseField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1.0
        return KataGoRemoteConfig(
            mode: selectedRemoteModeFromSegment(),
            webSocketURL: remoteWSURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            bearerTokenKeychainAccount: base.bearerTokenKeychainAccount,
            sshHost: remoteSSHHostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            sshPort: port,
            sshUsername: remoteSSHUserField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            sshIdentityFile: remoteSSHKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            sshRemoteCommand: remoteSSHCommandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            maxReconnectAttempts: maxRec,
            reconnectBaseDelaySeconds: baseDelay
        )
    }

    // MARK: - Page 0 Rendering: Managed, External & Official Models

    private func renderModelsPage(forceListRebuild: Bool) {
        let settings = store.settings
        let cfg = store.context.localKataGoConfig
        let stats = settings.kataGoModelStorageStats

        let pillText = stats.managedCount > 0
            ? String(format: "%d 个已托管 · %.1f MB", stats.managedCount, stats.managedSizeMB)
            : "0 个已托管"
        statsPill.configure(text: pillText, color: stats.managedCount > 0 ? StudioTheme.jade : StudioTheme.secondaryText)
        storagePathLabel.stringValue = abbreviatedPath(stats.directoryURL.path)
        importModelBtn.isEnabled = !settings.isCopyingKataGoModels
        refreshModelsBtn.isEnabled = !settings.isCopyingKataGoModels

        if cfg.isModelAvailable {
            activeMainLabel.stringValue = cfg.activeModelFileName
            activeMainLabel.toolTip = cfg.modelPath
            if settings.isActiveMainModelManaged {
                activeMainSourcePill.configure(text: "应用目录", color: StudioTheme.jade)
            } else {
                activeMainSourcePill.configure(text: "外部路径", color: StudioTheme.amber)
            }
        } else {
            activeMainLabel.stringValue = cfg.modelPath.isEmpty ? "尚未选择主权重（请从下方列表启用或在线下载）" : "路径不存在：\(cfg.modelPath)"
            activeMainLabel.toolTip = cfg.modelPath
            activeMainSourcePill.configure(text: "未就绪", color: StudioTheme.vermilion)
        }

        if cfg.isHumanModelAvailable {
            let humanName = URL(fileURLWithPath: cfg.humanModelPath).lastPathComponent
            activeHumanLabel.stringValue = humanName
            activeHumanLabel.toolTip = cfg.humanModelPath
            if settings.isActiveHumanModelManaged {
                activeHumanSourcePill.configure(text: "应用目录", color: StudioTheme.jade)
            } else {
                activeHumanSourcePill.configure(text: "外部路径", color: StudioTheme.amber)
            }
            clearHumanBtn.isHidden = false
            humanProfilePopup.isEnabled = true
        } else {
            activeHumanLabel.stringValue = "未启用（可选，配置 humanv0 后可模拟人类段位棋风）"
            activeHumanLabel.toolTip = nil
            activeHumanSourcePill.configure(text: "未启用", color: StudioTheme.secondaryText)
            clearHumanBtn.isHidden = true
            humanProfilePopup.isEnabled = false
        }

        let needsActiveMigration = (cfg.isModelAvailable && !settings.isActiveMainModelManaged)
            || (cfg.isHumanModelAvailable && !settings.isActiveHumanModelManaged)
        migrateActiveBtn.isHidden = !needsActiveMigration
        migrateActiveBtn.isEnabled = !settings.isCopyingKataGoModels

        let totalLocal = settings.managedKataGoModels.count + settings.externalKataGoModels.count
        modelSourceSegment.setLabel("本地与已托管模型 (\(totalLocal))", forSegment: 0)
        modelSourceSegment.setLabel("在线下载官方模型 (\(settings.officialModelCatalog.count))", forSegment: 1)
        modelSourceSegment.selectedSegment = activeModelSourceTab.rawValue
        refreshCatalogBtn.isHidden = (activeModelSourceTab != .catalog)
        refreshCatalogBtn.isEnabled = !settings.isRefreshingOfficialModelCatalog
        refreshCatalogBtn.title = settings.isRefreshingOfficialModelCatalog ? "正在同步…" : "同步官方最新权重"

        renderDownloadBanner(settings.modelDownloadState)

        let signature = ModelListSignature(
            sourceTab: activeModelSourceTab,
            managed: settings.managedKataGoModels,
            external: settings.externalKataGoModels,
            catalog: settings.officialModelCatalog,
            activeMainPath: cfg.modelPath,
            activeHumanPath: cfg.humanModelPath,
            downloadingID: settings.modelDownloadState.activeEntryID,
            isCopying: settings.isCopyingKataGoModels,
            isRefreshingCatalog: settings.isRefreshingOfficialModelCatalog
        )

        if forceListRebuild || signature != lastModelListSignature {
            lastModelListSignature = signature
            rebuildModelListContent()
        }
    }

    private func renderDownloadBanner(_ state: KataGoModelDownloadState) {
        switch state {
        case .idle:
            downloadBannerCard.isHidden = true
        case .downloading(let entry, let progress, let received, let total):
            downloadBannerCard.isHidden = false
            downloadBannerCard.fillColor = StudioTheme.indigo.withAlphaComponent(0.08)
            downloadBannerCard.borderColor = StudioTheme.indigo.withAlphaComponent(0.30)
            downloadTitleLabel.stringValue = "正在下载：\(entry.fileName)"
            downloadTitleLabel.textColor = StudioTheme.primaryText
            downloadProgressBar.isHidden = false
            downloadProgressBar.isIndeterminate = (total <= 0)
            if total > 0 {
                downloadProgressBar.stopAnimation(nil)
                downloadProgressBar.doubleValue = progress
                let recvMB = Double(received) / (1024.0 * 1024.0)
                let totMB = Double(total) / (1024.0 * 1024.0)
                let pct = Int((progress * 100.0).rounded())
                downloadDetailLabel.stringValue = String(
                    format: "%.1f MB / %.1f MB (%d%%) · 目标目录：Application Support/OpenFoxGo/Models",
                    recvMB, totMB, pct
                )
            } else {
                downloadProgressBar.startAnimation(nil)
                let recvMB = Double(received) / (1024.0 * 1024.0)
                downloadDetailLabel.stringValue = String(format: "已下载 %.1f MB · 目标目录：Application Support/OpenFoxGo/Models", recvMB)
            }
            cancelDownloadBtn.isHidden = false
            dismissErrorBtn.isHidden = true
        case .verifying(let entry):
            downloadBannerCard.isHidden = false
            downloadBannerCard.fillColor = StudioTheme.jade.withAlphaComponent(0.08)
            downloadBannerCard.borderColor = StudioTheme.jade.withAlphaComponent(0.32)
            downloadTitleLabel.stringValue = "正在校验完整性：\(entry.fileName)"
            downloadTitleLabel.textColor = StudioTheme.primaryText
            downloadProgressBar.isHidden = false
            downloadProgressBar.isIndeterminate = true
            downloadProgressBar.startAnimation(nil)
            downloadDetailLabel.stringValue = entry.expectedSHA256 != nil
                ? "正在校验 Gzip 文件头与 SHA-256 摘要，校验通过后自动写入 Application Support…"
                : "正在校验 Gzip 文件头并写入 Application Support…"
            cancelDownloadBtn.isHidden = false
            dismissErrorBtn.isHidden = true
        case .failed(let fileName, let message):
            downloadBannerCard.isHidden = false
            downloadBannerCard.fillColor = StudioTheme.vermilion.withAlphaComponent(0.08)
            downloadBannerCard.borderColor = StudioTheme.vermilion.withAlphaComponent(0.35)
            downloadTitleLabel.stringValue = "下载失败：\(fileName)"
            downloadTitleLabel.textColor = StudioTheme.vermilion
            downloadProgressBar.stopAnimation(nil)
            downloadProgressBar.isHidden = true
            downloadDetailLabel.stringValue = message
            cancelDownloadBtn.isHidden = true
            dismissErrorBtn.isHidden = false
        }
    }

    private func rebuildModelListContent() {
        for sub in modelListStack.arrangedSubviews {
            modelListStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        switch activeModelSourceTab {
        case .local:
            buildLocalModelsSections()
        case .catalog:
            buildOfficialCatalogSection()
        }
    }

    private func buildLocalModelsSections() {
        let settings = store.settings
        let cfg = store.context.localKataGoConfig
        let managed = settings.managedKataGoModels
        let external = settings.externalKataGoModels
        let managedNames = Set(managed.map(\.fileName))

        var managedRows: [NSView] = []
        if managed.isEmpty {
            managedRows.append(
                UIFactory.label(
                    "尚未保存模型到应用目录（Application Support/OpenFoxGo/Models）。\n可点击上方「导入本地权重…」、将下方外部模型复制到应用目录，或切换到「在线下载官方模型」一键获取。",
                    size: 12,
                    color: StudioTheme.secondaryText,
                    lines: 3
                )
            )
        } else {
            for (idx, model) in managed.enumerated() {
                if idx > 0 { managedRows.append(UIFactory.divider()) }
                managedRows.append(makeManagedModelRow(model, activeConfig: cfg))
            }
        }

        let managedCard = makeModelSectionCard(
            title: "已保存到 Application Support 的模型 (\(managed.count))",
            subtitle: "由 OpenFoxGo 独立托管，不受 Homebrew 升级或外部目录清理影响",
            trailingView: nil,
            rows: managedRows
        )
        modelListStack.addArrangedSubview(managedCard)
        managedCard.widthAnchor.constraint(equalTo: modelListStack.widthAnchor).isActive = true

        let uncopiedExternal = external.filter { !managedNames.contains($0.fileName) }
        let copyAllBtn: NSView? = uncopiedExternal.isEmpty ? nil : ModelRowActionButton(
            title: "全部复制到应用目录 (\(uncopiedExternal.count))",
            symbol: "doc.on.doc",
            tint: StudioTheme.indigo
        ) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.store.settings.copyAllExternalModelsToAppSupport()
            }
        }
        (copyAllBtn as? NSButton)?.isEnabled = !settings.isCopyingKataGoModels

        var externalRows: [NSView] = []
        if external.isEmpty {
            externalRows.append(
                UIFactory.label(
                    "未在 Homebrew (/opt/homebrew/share/katago)、~/.katago 或 ~/Downloads 发现其他外部权重文件。",
                    size: 12,
                    color: StudioTheme.tertiaryText,
                    lines: 2
                )
            )
        } else {
            for (idx, model) in external.enumerated() {
                if idx > 0 { externalRows.append(UIFactory.divider()) }
                let alreadyInAppSupport = managedNames.contains(model.fileName)
                externalRows.append(makeExternalModelRow(model, alreadyInAppSupport: alreadyInAppSupport, activeConfig: cfg))
            }
        }

        let externalCard = makeModelSectionCard(
            title: "本机外部发现的模型 (\(external.count))",
            subtitle: "来自 Homebrew、~/.katago 或下载目录；建议复制到应用目录以便统一管理（应用不会删除外部原文件）",
            trailingView: copyAllBtn,
            rows: externalRows
        )
        modelListStack.addArrangedSubview(externalCard)
        externalCard.widthAnchor.constraint(equalTo: modelListStack.widthAnchor).isActive = true
    }

    private func makeManagedModelRow(_ model: ManagedKataGoModel, activeConfig cfg: LocalKataGoConfig) -> NSView {
        let isActiveMain = (!model.isHumanSLModel && cfg.modelPath == model.path)
        let isActiveHuman = (model.isHumanSLModel && cfg.humanModelPath == model.path)
        let isActiveQuickScan = (!model.isHumanSLModel && cfg.quickScanModelPath == model.path)

        let nameLabel = UIFactory.label(model.fileName, size: 12.5, weight: .semibold, lines: 1)
        nameLabel.lineBreakMode = .byTruncatingMiddle

        var badges: [NSView] = [
            PillBadge(
                text: model.architectureSummary,
                color: model.isHumanSLModel ? StudioTheme.amber : StudioTheme.indigo
            ),
        ]
        if isActiveMain {
            badges.append(PillBadge(text: "当前主权重", color: StudioTheme.jade))
        } else if isActiveHuman {
            badges.append(PillBadge(text: "当前拟人权重", color: StudioTheme.jade))
        }
        if isActiveQuickScan {
            badges.append(PillBadge(text: "快速粗扫副权重", color: StudioTheme.amber))
        }

        let topLine = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [nameLabel] + badges + [UIFactory.spacer()])
        let dateDesc = model.modifiedAt.map { " · 更新于 \(dateFormatter.string(from: $0))" } ?? ""
        let metaLabel = UIFactory.label(
            "\(model.formattedSize)\(dateDesc)",
            size: 11,
            color: StudioTheme.secondaryText,
            monospacedDigits: true,
            lines: 1
        )
        let infoCol = UIFactory.vStack(spacing: 3, alignment: .leading, views: [topLine, metaLabel])
        topLine.widthAnchor.constraint(equalTo: infoCol.widthAnchor).isActive = true

        var actions: [NSView] = []
        if model.isHumanSLModel {
            if isActiveHuman {
                let disableBtn = ModelRowActionButton(title: "取消启用", symbol: "checkmark.circle.fill", tint: StudioTheme.jade) { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.store.settings.clearHumanKataGoModel()
                    }
                }
                actions.append(disableBtn)
            } else {
                let useHumanBtn = ModelRowActionButton(title: "设为拟人权重", symbol: "person.fill.checkmark", prominent: true, tint: StudioTheme.amber) { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.store.settings.activateHumanKataGoModel(model)
                    }
                }
                actions.append(useHumanBtn)
            }
        } else {
            if isActiveMain {
                let activeBtn = ModelRowActionButton(title: "使用中", symbol: "checkmark.circle.fill", tint: StudioTheme.jade) {}
                activeBtn.isEnabled = false
                actions.append(activeBtn)
            } else {
                let useMainBtn = ModelRowActionButton(title: "设为主权重", symbol: "checkmark.circle", prominent: true) { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.store.settings.activateMainKataGoModel(model)
                    }
                }
                actions.append(useMainBtn)
                if isActiveQuickScan {
                    let clearQSBtn = ModelRowActionButton(title: "取消快扫", symbol: "bolt.slash", tint: StudioTheme.amber) { [weak self] in
                        Task { @MainActor [weak self] in
                            await self?.store.settings.activateQuickScanKataGoModel(nil)
                        }
                    }
                    actions.append(clearQSBtn)
                } else {
                    let useQSBtn = ModelRowActionButton(title: "设为快扫", symbol: "bolt", tint: StudioTheme.indigo) { [weak self] in
                        Task { @MainActor [weak self] in
                            await self?.store.settings.activateQuickScanKataGoModel(model)
                        }
                    }
                    useQSBtn.toolTip = "将该轻量权重设为二阶段全盘扫描的阶段1快速粗扫引擎（空闲自动卸载释放内存）"
                    actions.append(useQSBtn)
                }
            }
        }

        let revealBtn = ModelRowActionButton(title: "", symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([model.url])
        }
        revealBtn.toolTip = "在 Finder 中显示"
        actions.append(revealBtn)

        let deleteBtn = ModelRowActionButton(title: "删除", symbol: "trash", destructive: true) { [weak self] in
            self?.confirmDeleteManagedModel(model)
        }
        deleteBtn.isEnabled = !store.settings.isCopyingKataGoModels
        actions.append(deleteBtn)

        let actionRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: actions)
        actionRow.setContentHuggingPriority(.required, for: .horizontal)
        actionRow.setContentCompressionResistancePriority(.required, for: .horizontal)

        return UIFactory.hStack(spacing: 10, alignment: .centerY, views: [infoCol, actionRow])
    }

    private func makeExternalModelRow(
        _ model: ManagedKataGoModel,
        alreadyInAppSupport: Bool,
        activeConfig cfg: LocalKataGoConfig
    ) -> NSView {
        let isActive = (cfg.modelPath == model.path) || (cfg.humanModelPath == model.path)

        let nameLabel = UIFactory.label(model.fileName, size: 12, weight: .medium, lines: 1)
        nameLabel.lineBreakMode = .byTruncatingMiddle

        var badges: [NSView] = [
            PillBadge(text: model.source.displayName, color: StudioTheme.secondaryText),
            PillBadge(text: model.architectureSummary, color: StudioTheme.indigo),
        ]
        if alreadyInAppSupport {
            badges.append(PillBadge(text: "已保存在应用目录", color: StudioTheme.jade))
        }
        if isActive {
            badges.append(PillBadge(text: "当前使用中", color: StudioTheme.amber))
        }

        let topLine = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [nameLabel] + badges + [UIFactory.spacer()])
        let pathLabel = UIFactory.label(
            "\(model.formattedSize) · \(abbreviatedPath(model.url.deletingLastPathComponent().path))",
            size: 11,
            color: StudioTheme.tertiaryText,
            monospacedDigits: true,
            lines: 1
        )
        pathLabel.lineBreakMode = .byTruncatingMiddle

        let infoCol = UIFactory.vStack(spacing: 3, alignment: .leading, views: [topLine, pathLabel])
        topLine.widthAnchor.constraint(equalTo: infoCol.widthAnchor).isActive = true

        var actions: [NSView] = []
        if alreadyInAppSupport {
            if isActive, let managedCopy = store.settings.managedModel(matchingFileName: model.fileName) {
                let switchBtn = ModelRowActionButton(title: "切至应用副本", symbol: "arrow.right.circle", tint: StudioTheme.jade) { [weak self] in
                    Task { @MainActor [weak self] in
                        if managedCopy.isHumanSLModel {
                            await self?.store.settings.activateHumanKataGoModel(managedCopy)
                        } else {
                            await self?.store.settings.activateMainKataGoModel(managedCopy)
                        }
                    }
                }
                actions.append(switchBtn)
            }
        } else {
            let copyBtn = ModelRowActionButton(title: "复制到应用目录", symbol: "doc.on.doc", prominent: isActive, tint: StudioTheme.indigo) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        _ = try await self.store.settings.copyExternalModelToAppSupport(model)
                    } catch {
                        self.store.context.showToast("复制模型失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
            copyBtn.isEnabled = !store.settings.isCopyingKataGoModels
            actions.append(copyBtn)
        }

        if !isActive {
            let useTitle = model.isHumanSLModel ? "直接设为拟人" : "直接使用"
            let useBtn = ModelRowActionButton(title: useTitle) { [weak self] in
                Task { @MainActor [weak self] in
                    if model.isHumanSLModel {
                        await self?.store.settings.activateHumanKataGoModel(model)
                    } else {
                        await self?.store.settings.activateMainKataGoModel(model)
                    }
                }
            }
            actions.append(useBtn)
        }

        let revealBtn = ModelRowActionButton(title: "", symbol: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([model.url])
        }
        revealBtn.toolTip = "在 Finder 中显示"
        actions.append(revealBtn)

        let actionRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: actions)
        actionRow.setContentHuggingPriority(.required, for: .horizontal)
        actionRow.setContentCompressionResistancePriority(.required, for: .horizontal)

        return UIFactory.hStack(spacing: 10, alignment: .centerY, views: [infoCol, actionRow])
    }

    private func buildOfficialCatalogSection() {
        let settings = store.settings
        let cfg = store.context.localKataGoConfig
        let updatedText = settings.officialModelCatalogUpdatedAt.map { "最近同步：\(dateFormatter.string(from: $0))" }
            ?? "内置精选官方清单（可点击右上角「同步官方最新权重」实时拉取 katagotraining.org 最新版）"

        var rows: [NSView] = []
        for (idx, entry) in settings.officialModelCatalog.enumerated() {
            if idx > 0 { rows.append(UIFactory.divider()) }
            rows.append(makeCatalogEntryRow(entry, activeConfig: cfg))
        }

        let card = makeModelSectionCard(
            title: "KataGo 官方神经网络目录",
            subtitle: "下载后自动校验 Gzip 与 SHA-256 并保存到 Application Support/OpenFoxGo/Models · \(updatedText)",
            trailingView: nil,
            rows: rows
        )
        modelListStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: modelListStack.widthAnchor).isActive = true
    }

    private func makeCatalogEntryRow(_ entry: KataGoModelCatalogEntry, activeConfig cfg: LocalKataGoConfig) -> NSView {
        let settings = store.settings
        let installedManaged = settings.managedModel(matchingFileName: entry.fileName)
        let isDownloadingThis = (settings.modelDownloadState.activeEntryID == entry.id)
        let isAnyDownloading = settings.modelDownloadState.isBusy
        let isActiveInstalled: Bool = {
            guard let m = installedManaged else { return false }
            return m.isHumanSLModel ? (cfg.humanModelPath == m.path) : (cfg.modelPath == m.path)
        }()

        let badgeColor: NSColor = {
            if entry.role == .humanSL { return StudioTheme.amber }
            if entry.badge == "推荐" { return StudioTheme.jade }
            if entry.badge == "旗舰" { return StudioTheme.indigo }
            return StudioTheme.secondaryText
        }()

        let titleLabel = UIFactory.label(entry.title, size: 12.5, weight: .semibold, lines: 1)
        var badges: [NSView] = [PillBadge(text: entry.badge, color: badgeColor)]
        if installedManaged != nil {
            badges.append(PillBadge(text: isActiveInstalled ? "已保存 · 使用中" : "已保存到应用目录", color: StudioTheme.jade))
        }

        let titleRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [titleLabel] + badges + [UIFactory.spacer()])
        let shaNote = entry.expectedSHA256 != nil ? " · 含 SHA-256 校验" : ""
        let dateNote = entry.publishedAt.map { " · \($0)" } ?? ""
        let fileLabel = UIFactory.label(
            "\(entry.fileName)  (\(entry.formattedSize)\(dateNote)\(shaNote))",
            size: 11,
            color: StudioTheme.secondaryText,
            monospaced: true,
            lines: 1
        )
        fileLabel.lineBreakMode = .byTruncatingMiddle
        let descLabel = UIFactory.label(entry.summary, size: 11.5, color: StudioTheme.secondaryText, lines: 2)

        let infoCol = UIFactory.vStack(spacing: 3, alignment: .leading, views: [titleRow, fileLabel, descLabel])
        titleRow.widthAnchor.constraint(equalTo: infoCol.widthAnchor).isActive = true
        fileLabel.widthAnchor.constraint(equalTo: infoCol.widthAnchor).isActive = true
        descLabel.widthAnchor.constraint(equalTo: infoCol.widthAnchor).isActive = true

        var actions: [NSView] = []
        if isDownloadingThis {
            let busyBtn = ModelRowActionButton(title: "下载中…", symbol: "arrow.down.circle", tint: StudioTheme.indigo) {}
            busyBtn.isEnabled = false
            actions.append(busyBtn)
        } else if let installed = installedManaged {
            if isActiveInstalled {
                let activeBtn = ModelRowActionButton(title: "使用中", symbol: "checkmark.circle.fill", tint: StudioTheme.jade) {}
                activeBtn.isEnabled = false
                actions.append(activeBtn)
            } else {
                let enableTitle = installed.isHumanSLModel ? "设为拟人权重" : "设为主权重"
                let enableBtn = ModelRowActionButton(title: enableTitle, symbol: "checkmark.circle", prominent: true) { [weak self] in
                    Task { @MainActor [weak self] in
                        if installed.isHumanSLModel {
                            await self?.store.settings.activateHumanKataGoModel(installed)
                        } else {
                            await self?.store.settings.activateMainKataGoModel(installed)
                        }
                    }
                }
                actions.append(enableBtn)
            }
        } else {
            let downloadBtn = ModelRowActionButton(
                title: "下载并保存",
                symbol: "arrow.down.circle.fill",
                prominent: true,
                tint: entry.role == .humanSL ? StudioTheme.amber : StudioTheme.jade
            ) { [weak self] in
                self?.store.settings.startOfficialModelDownload(entry)
            }
            downloadBtn.isEnabled = !isAnyDownloading
            actions.append(downloadBtn)
        }

        let actionRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: actions)
        actionRow.setContentHuggingPriority(.required, for: .horizontal)
        actionRow.setContentCompressionResistancePriority(.required, for: .horizontal)

        return UIFactory.hStack(spacing: 10, alignment: .centerY, views: [infoCol, actionRow])
    }

    private func makeModelSectionCard(
        title: String,
        subtitle: String,
        trailingView: NSView?,
        rows: [NSView]
    ) -> CardView {
        let card = CardView()
        card.cornerRadius = 10

        var headerViews: [NSView] = [
            UIFactory.label(title, size: 13, weight: .bold),
            UIFactory.spacer(),
        ]
        if let trailingView {
            headerViews.append(trailingView)
        }
        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: headerViews)
        let subLabel = UIFactory.label(subtitle, size: 11, color: StudioTheme.secondaryText, lines: 2)

        var allViews: [NSView] = [headerRow, subLabel, UIFactory.divider()]
        allViews.append(contentsOf: rows)

        let stack = UIFactory.vStack(spacing: 10, alignment: .leading, views: allViews)
        for v in allViews {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        card.addAutoLayoutSubview(stack)
        stack.pinEdges(to: card, insets: .init(top: 12, left: 14, bottom: 12, right: 14))
        return card
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    // MARK: - Actions: Navigation & Model Management

    @objc private func centerTabChanged() {
        if let tab = KataGoCenterTab(rawValue: centerTabSegment.selectedSegment) {
            selectTab(tab)
        }
    }

    @objc private func modelSourceTabChanged() {
        activeModelSourceTab = ModelSourceTab(rawValue: modelSourceSegment.selectedSegment) ?? .local
        renderModelsPage(forceListRebuild: true)
    }

    @objc private func applyBinaryPathFromModelsTab() {
        guard !isSyncingFields else { return }
        let newBin = binaryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard newBin != store.context.localKataGoConfig.binaryPath else { return }
        var updated = store.context.localKataGoConfig
        updated.binaryPath = newBin
        Task { [weak self] in
            await self?.store.settings.updateLocalKataGoConfig(updated)
        }
    }

    @objc private func humanProfileChangedImmediately() {
        guard !isSyncingFields else { return }
        let hpAll = KataGoHumanSLProfilePreset.allCases
        let hpIdx = humanProfilePopup.indexOfSelectedItem
        guard hpIdx >= 0, hpIdx < hpAll.count else { return }
        var updated = store.context.localKataGoConfig
        updated.humanSLProfile = hpAll[hpIdx].rawValue
        Task { [weak self] in
            await self?.store.settings.updateLocalKataGoConfig(updated)
        }
    }

    @objc private func refreshModelsClicked() {
        Task { [weak self] in
            await self?.store.settings.refreshDiscoveredLocalKataGoModels(force: true)
        }
    }

    @objc private func refreshCatalogClicked() {
        Task { [weak self] in
            await self?.store.settings.refreshOfficialModelCatalog()
        }
    }

    @objc private func revealModelsDirClicked() {
        let dirURL = store.settings.ensureModelsDirectoryURL()
        NSWorkspace.shared.open(dirURL)
    }

    @objc private func importModelClicked() {
        let panel = NSOpenPanel()
        panel.title = "导入 KataGo 神经网络权重到 Application Support"
        panel.message = "选择 .bin.gz 或 .txt.gz 权重文件，应用会校验后复制到 ~/Library/Application Support/OpenFoxGo/Models/"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let gzType = UTType(filenameExtension: "gz") {
            panel.allowedContentTypes = [gzType]
        }

        let handleSelection: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                await self?.performImport(from: url, replaceExisting: false)
            }
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: handleSelection)
        } else {
            handleSelection(panel.runModal())
        }
    }

    private func performImport(from url: URL, replaceExisting: Bool) async {
        do {
            _ = try await store.settings.importKataGoModel(
                from: url,
                replaceExisting: replaceExisting,
                activateAfterImport: true
            )
        } catch let err as KataGoModelManagerError {
            if case .fileAlreadyExists(let name) = err, !replaceExisting {
                confirmOverwriteImportedModel(sourceURL: url, fileName: name)
            } else {
                store.context.showToast(err.localizedDescription, isError: true)
            }
        } catch {
            store.context.showToast("导入模型失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func confirmOverwriteImportedModel(sourceURL: URL, fileName: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "覆盖已存在的同名模型？"
        alert.informativeText = "Application Support 模型目录中已存在内容不同的「\(fileName)」。是否使用新选择的文件覆盖它？"
        alert.addButton(withTitle: "覆盖并导入")
        alert.addButton(withTitle: "取消")

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor [weak self] in
                await self?.performImport(from: sourceURL, replaceExisting: true)
            }
        }

        if let window {
            alert.beginSheetModal(for: window, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    @objc private func migrateActiveModelsClicked() {
        Task { [weak self] in
            guard let self else { return }
            let cfg = self.store.context.localKataGoConfig
            var migrated = 0
            if cfg.isModelAvailable && !self.store.settings.isActiveMainModelManaged {
                let url = URL(fileURLWithPath: cfg.modelPath)
                if let ext = self.store.settings.externalKataGoModels.first(where: { $0.path == cfg.modelPath }) {
                    _ = try? await self.store.settings.copyExternalModelToAppSupport(ext, activateAfterCopy: true)
                    migrated += 1
                } else if (try? await self.store.settings.importKataGoModel(from: url, replaceExisting: false, activateAfterImport: true)) != nil {
                    migrated += 1
                }
            }
            if cfg.isHumanModelAvailable && !self.store.settings.isActiveHumanModelManaged {
                let url = URL(fileURLWithPath: cfg.humanModelPath)
                if let ext = self.store.settings.externalKataGoModels.first(where: { $0.path == cfg.humanModelPath }) {
                    _ = try? await self.store.settings.copyExternalModelToAppSupport(ext, activateAfterCopy: true)
                    migrated += 1
                } else if (try? await self.store.settings.importKataGoModel(from: url, replaceExisting: false, activateAfterImport: true)) != nil {
                    migrated += 1
                }
            }
            if migrated == 0 {
                self.store.context.showToast("当前启用模型已在应用目录中或无法读取源文件")
            }
        }
    }

    @objc private func clearHumanModelClicked() {
        Task { [weak self] in
            await self?.store.settings.clearHumanKataGoModel()
        }
    }

    @objc private func cancelDownloadClicked() {
        store.settings.cancelOfficialModelDownload()
    }

    @objc private func dismissDownloadErrorClicked() {
        store.settings.clearModelDownloadError()
    }

    private func confirmDeleteManagedModel(_ model: ManagedKataGoModel) {
        let cfg = store.context.localKataGoConfig
        let isActive = (cfg.modelPath == model.path || cfg.humanModelPath == model.path)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认删除模型「\(model.fileName)」？"
        var detail = "将从 ~/Library/Application Support/OpenFoxGo/Models/ 永久删除该文件（释放约 \(model.formattedSize) 空间）。"
        if isActive {
            detail += "\n\n注意：该模型正在被本地 KataGo 使用，删除前将自动停止引擎并切换到其他可用权重。"
        }
        alert.informativeText = detail
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        if let deleteBtn = alert.buttons.first {
            deleteBtn.hasDestructiveAction = true
        }

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.store.settings.deleteManagedKataGoModel(model)
                } catch {
                    self.store.context.showToast("删除模型失败：\(error.localizedDescription)", isError: true)
                }
            }
        }

        if let window {
            alert.beginSheetModal(for: window, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    // MARK: - Actions: Engine Parameters, Caches & Benchmarks

    @objc private func autoDiscoverKataGo() {
        outputTextView.string = "正在后台扫描本机 KataGo 可执行文件与神经网络权重…"
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.autoDetectLocalKataGoConfig()
            self.loadFieldsFromStore(force: true)
            self.renderModelsPage(forceListRebuild: true)
            let cfg = self.store.context.localKataGoConfig
            let discoveredList = self.store.settings.discoveredLocalKataGoModels()
                .map { "  • \($0.displayTitle) -> \($0.path)" }
                .joined(separator: "\n")
            self.outputTextView.string = """
            ✓ 自动探测完成：
            Binary      : \(cfg.binaryPath)
            Main Model  : \(cfg.modelPath)
            Human Model : \(cfg.humanModelPath.isEmpty ? "(未检测到，可在「模型管理与下载」标签页一键下载 b18c384nbt-humanv0.bin.gz)" : cfg.humanModelPath)

            已扫描到的本机权重列表：
            \(discoveredList.isEmpty ? "  (无)" : discoveredList)
            """
            self.refreshRuntimeAndCacheStatus()
        }
    }

    @objc private func saveConfig() {
        let cfg = collectConfigFromFields()
        _ = store.settings.saveRemoteKataGoBearerToken(
            remoteBearerField.stringValue,
            account: cfg.remoteConfig.bearerTokenKeychainAccount
        )
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.updateLocalKataGoConfig(cfg)
            self.loadFieldsFromStore(force: true)
            self.renderModelsPage(forceListRebuild: false)
            self.refreshRuntimeAndCacheStatus()
        }
    }

    @objc private func remoteModeChanged() {
        guard !isSyncingFields else { return }
        updateRemoteModeFieldEnablement(for: selectedRemoteModeFromSegment())
        refreshRemoteProbeControls()
    }

    @objc private func pickSSHIdentityKey() {
        let panel = NSOpenPanel()
        panel.title = "选择 SSH 私钥文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        let sshDir = URL(fileURLWithPath: ("~/.ssh" as NSString).expandingTildeInPath)
        if FileManager.default.fileExists(atPath: sshDir.path) {
            panel.directoryURL = sshDir
        }
        if panel.runModal() == .OK, let url = panel.url {
            remoteSSHKeyField.stringValue = url.path
        }
    }

    @objc private func probeRemoteKataGoAction() {
        let draftRemote = collectRemoteConfigFromFields(base: store.context.localKataGoConfig.remoteConfig)
        let bearerToken = remoteBearerField.stringValue
        remoteProbeStatusLabel.stringValue = "正在发起 9路 1-visit 远程握手探测…"
        remoteProbeStatusLabel.textColor = StudioTheme.amber
        Task { [weak self] in
            guard let self else { return }
            _ = await self.store.settings.probeRemoteKataGo(
                remoteConfig: draftRemote,
                ephemeralBearerToken: bearerToken
            )
            self.refreshRemoteProbeControls()
        }
    }

    @objc private func saveRemoteConfigAction() {
        saveConfig()
    }

    @objc private func presetSegmentChanged() {
        guard !isSyncingFields else { return }
        let idx = presetSegment.selectedSegment
        let all = KataGoPerformancePreset.allCases
        guard idx >= 0, idx < all.count else { return }
        let preset = all[idx]
        guard preset != .custom else { return }
        let draft = collectConfigFromFields().applyingPreset(preset)
        applyConfigToFields(draft)
    }

    @objc private func backendSelectionChanged() {
        guard !isSyncingFields else { return }
        let all = KataGoComputeBackendMode.allCases
        let idx = backendPopup.indexOfSelectedItem
        guard idx >= 0, idx < all.count else { return }
        updateBackendHint(for: all[idx])
    }

    @objc private func rulesSelectionChanged() {
        guard !isSyncingFields, autoSyncKomiCheck.state == .on else { return }
        let all = KataGoRuleSet.allCases
        let idx = rulesPopup.indexOfSelectedItem
        guard idx >= 0, idx < all.count else { return }
        defaultKomiField.stringValue = String(format: "%.1f", all[idx].recommendedKomi)
    }

    @objc private func externalCfgCheckboxChanged() {
        updateExternalCfgFieldEnablement()
    }

    @objc private func diskCacheToggled() {
        guard !isSyncingFields else { return }
        store.settings.setDiskAnalysisCacheEnabled(diskCacheCheck.state == .on)
    }

    @objc private func clearDiskCacheClicked() {
        Task { [weak self] in
            await self?.store.settings.clearKataGoDiskCache()
            self?.refreshRuntimeAndCacheStatus()
        }
    }

    @objc private func clearMemoryCacheClicked() {
        Task { [weak self] in
            await self?.store.settings.clearLocalKataGoEvalCache()
        }
    }

    @objc private func clearCompiledCacheClicked() {
        Task { [weak self] in
            await self?.store.settings.clearKataGoCompiledCaches()
            self?.refreshRuntimeAndCacheStatus()
        }
    }

    @objc private func recoverProcesses() {
        outputTextView.string = "正在重启并预热 KataGo 分析引擎…"
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.recoverLocalKataGoEngine()
            self.refreshRuntimeAndCacheStatus()
            let st = await self.store.settings.fetchLocalKataGoRuntimeStatus()
            self.outputTextView.string = "✓ 引擎恢复状态：\(st.summaryBadgeText)"
        }
    }

    @objc private func stopProcesses() {
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.stopLocalKataGoEngines()
            self.refreshRuntimeAndCacheStatus()
            self.outputTextView.string = "✓ 已终止后台 KataGo Analysis / GTP 子进程并释放神经网络统一内存。"
        }
    }

    @objc private func probeEnvironmentAction() {
        let cfg = collectConfigFromFields()
        outputTextView.string = "正在运行 `katago version` 探测引擎版本、编译后端与 HumanSL / Eigen / Metal 兼容性…"
        Task { [weak self] in
            guard let self else { return }
            if cfg != self.store.context.localKataGoConfig {
                await self.store.settings.updateLocalKataGoConfig(cfg, silentToast: true)
            }
            await self.store.settings.probeLocalKataGoEnvironment()
            self.loadFieldsFromStore(force: true)
            if let rep = self.store.settings.kataGoEnvReport {
                let warnLine = rep.compatibilityWarning.map { "\n⚠ 兼容性警告：\($0)" } ?? "\n✓ 引擎版本与当前配置完全兼容"
                self.outputTextView.string = """
                === 本地 KataGo 环境与硬件探测报告 ===
                摘要     : \(rep.summaryText)
                版本     : \(rep.versionText)
                后端     : \(rep.compiledBackend)
                Metal    : \(rep.supportsMetal ? "支持 Metal GPU 加速" : "非 Metal 编译版本")
                路径     : \(rep.binaryPath)\(warnLine)

                --- 原始输出 ---
                \(rep.rawOutput)
                """
            } else {
                let reason = self.store.context.toastMessage.isEmpty ? "请确认 katago 可执行文件路径有效且拥有执行权限。" : self.store.context.toastMessage
                self.outputTextView.string = "✗ \(reason)"
            }
        }
    }

    @objc private func runBenchmarkAction() {
        let cfg = collectConfigFromFields()
        outputTextView.string = "正在执行 `katago benchmark` 自动搜索最优 MCTS 线程数（约需 15~35 秒，界面保持流畅可用）…"
        Task { [weak self] in
            guard let self else { return }
            if cfg != self.store.context.localKataGoConfig {
                await self.store.settings.updateLocalKataGoConfig(cfg, silentToast: true)
            }
            await self.store.settings.runLocalKataGoBenchmark(autoApplyRecommendedThreads: true)
            self.loadFieldsFromStore(force: true)
            if let bench = self.store.settings.kataGoBenchmarkResult {
                let appliedNote = bench.recommendedSearchThreads.map {
                    "已自动将 MCTS 搜索线程更新为 \($0) 并保存配置。"
                } ?? "未解析出推荐线程数，保留当前线程配置。"
                self.outputTextView.string = """
                === KataGo 自动线程基准调优完成 ===
                \(bench.summaryText)
                \(appliedNote)

                --- Benchmark 原始输出 ---
                \(bench.rawOutput)
                """
            } else {
                self.outputTextView.string = "✗ 线程基准调优未能返回结果（请检查 katago 二进制与主权重路径是否正确）。"
            }
        }
    }

    @objc private func previewGeneratedCfg() {
        let draft = collectConfigFromFields()
        let overrides = draft.parsedCustomOverrideItems()
        let overrideDesc = overrides.isEmpty ? "(无)" : overrides.joined(separator: ", ")
        outputTextView.string = """
        === 自动生成的 Analysis 配置 (analysis_managed.cfg) ===
        \(draft.generateAnalysisConfigText())
        === 自动生成的 GTP 对弈配置 (gtp_managed.cfg) ===
        \(draft.generateGTPConfigText())
        === 附加 CLI -override-config ===
        \(overrideDesc)
        """
    }

    @objc private func pickBinary() {
        let panel = NSOpenPanel()
        panel.title = "选择 katago 可执行文件"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            binaryField.stringValue = url.path
            if activeCenterTab == .models {
                applyBinaryPathFromModelsTab()
            }
        }
    }

    @objc private func pickModel() {
        let panel = NSOpenPanel()
        panel.title = "选择 KataGo 神经网络主权重 (.bin.gz / .txt.gz)"
        panel.allowsMultipleSelection = false
        let managedDir = store.settings.modelsDirectoryURL
        panel.directoryURL = FileManager.default.fileExists(atPath: managedDir.path)
            ? managedDir
            : URL(fileURLWithPath: "/opt/homebrew/share/katago")
        if panel.runModal() == .OK, let url = panel.url {
            modelField.stringValue = url.path
        }
    }

    @objc private func pickHumanModel() {
        let panel = NSOpenPanel()
        panel.title = "选择 KataGo Human SL 拟人权重 (例如 b18c384nbt-humanv0.bin.gz)"
        panel.allowsMultipleSelection = false
        let managedDir = store.settings.modelsDirectoryURL
        panel.directoryURL = FileManager.default.fileExists(atPath: managedDir.path)
            ? managedDir
            : URL(fileURLWithPath: "/opt/homebrew/share/katago")
        if panel.runModal() == .OK, let url = panel.url {
            humanModelField.stringValue = url.path
        }
    }

    @objc private func pickAnalysisCfg() {
        let panel = NSOpenPanel()
        panel.title = "选择外部 KataGo Analysis .cfg 配置文件"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/share/katago/configs")
        if panel.runModal() == .OK, let url = panel.url {
            analysisCfgField.stringValue = url.path
            useExternalCfgCheck.state = .on
            updateExternalCfgFieldEnablement()
        }
    }

    @objc private func pickGTPCfg() {
        let panel = NSOpenPanel()
        panel.title = "选择外部 KataGo GTP .cfg 配置文件"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/share/katago/configs")
        if panel.runModal() == .OK, let url = panel.url {
            gtpCfgField.stringValue = url.path
            useExternalCfgCheck.state = .on
            updateExternalCfgFieldEnablement()
        }
    }

    @objc private func runSelfTest() {
        let cfg = collectConfigFromFields()
        let benchVisits = DiagnosticsStore.selfTestVisits(for: cfg)
        selfTestBtn.isEnabled = false
        outputTextView.string = "正在应用配置并测试 19×19 盘面 (\(benchVisits) visits · \(cfg.computeBackend.displayName))…"
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.updateLocalKataGoConfig(cfg)
            self.loadFieldsFromStore(force: true)

            do {
                let test = try await self.store.diagnostics.runKataGoSelfTest(config: cfg)
                let res = test.analysis
                let warmupMs = test.warmupMilliseconds
                let ms = test.elapsedSeconds * 1000
                let vps = test.visitsPerSecond
                let st = await self.store.settings.fetchLocalKataGoRuntimeStatus()
                let stderrLines = await self.store.diagnostics.recentKataGoOutput()
                let topStr = res.candidates.prefix(cfg.maxCandidateCount).map { c in
                    String(format: "#%d %-4@  胜率 %.1f%%  目差 %+.1f  (%d visits)  PV: %@",
                           c.rank, c.coordLabel(boardSize: 19) as NSString, c.winRatePercent, c.scoreLead, c.visits,
                           c.pv.prefix(min(8, cfg.pvMaxLength)).joined(separator: "→"))
                }.joined(separator: "\n")

                self.outputTextView.string = """
                ✓ 本地 KataGo 19×19 基准自检通过
                进程状态 : \(st.summaryBadgeText) ｜ 权重: \(st.modelName) ｜ 后端: \(cfg.computeBackend.displayName)
                首次预热 : \(String(format: "%.0f", warmupMs)) ms ｜ 稳态推理: \(res.rootVisits) visits 耗时 \(String(format: "%.0f", ms)) ms（约 \(String(format: "%.1f", vps)) visits/s）
                局势摘要 : \(res.summaryText)

                --- 候选推荐选点（最多 \(cfg.maxCandidateCount) 个，最低访问占比 \(String(format: "%.1f%%", cfg.minCandidateVisitRatio * 100))）---
                \(topStr)

                --- 引擎进程输出 (stderr) ---
                \(stderrLines.joined(separator: "\n"))
                """
            } catch {
                let stderrLines = await self.store.diagnostics.recentKataGoOutput()
                self.outputTextView.string = """
                ✗ 自检失败：\(error.localizedDescription)

                --- 引擎进程输出 (stderr) ---
                \(stderrLines.joined(separator: "\n"))
                """
            }
            self.selfTestBtn.isEnabled = true
            self.refreshRuntimeAndCacheStatus()
        }
    }
}
