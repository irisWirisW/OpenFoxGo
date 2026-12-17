import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import YehuGoKit

/// Developer & power-user engineering workbench (`⌘D` / `⌘P`).
/// - Tab 0: 节点与连接稳定性 (Dynamic nodes, TCP probe, auto-reconnect, `20001:3` session renewal)
/// - Tab 1: FGW 实时抓包监视器 (Live TX/RX/PUSH/OP_ERR packet sniffer, Protobuf tree inspector, JSON export, 1-click replay)
/// - Tab 2: 通用 FGW RPC 调试台 (Presets, custom Hex sender, recursive wire tree, RPC history replay)
/// - Tab 3: 本地 KataGo 引擎 (Auto-discovery, binary/model/config paths, visits/rules, 1-click self-test & stderr log)
/// - Tab 4: 实时日志 (`~/Library/Logs/YehuGoKit/yehugokit.log`)
@MainActor
final class DiagnosticsWindowController: NSWindowController {
    private let store: AppStore
    private var cancellables = Set<AnyCancellable>()

    private let tabView = NSTabView()

    // MARK: - Tab 0: Nodes & Connection Stability
    private let summaryLabel = UIFactory.label("点击「刷新节点」拉取动态服务器列表", size: 12, color: StudioTheme.secondaryText, lines: 2)
    private let autoReconnectCheck = NSButton(checkboxWithTitle: "断线自动指数退避重连 (1s→15s)", target: nil, action: nil)
    private let sessionRenewLabel = UIFactory.label("最近续期：—", size: 11, color: StudioTheme.secondaryText)
    private let nodesTextView = NSTextView()
    private let logTextView = NSTextView()

    // MARK: - Tab 1: FGW Real-Time Packet Sniffer
    private var allPackets: [FGWPacketRecord] = []
    private var filteredPackets: [FGWPacketRecord] = []
    private var isSnifferPaused: Bool = false
    private var packetStreamTask: Task<Void, Never>?

    private let snifferDirSegment = NSSegmentedControl(labels: ["全部", "TX", "RX", "PUSH", "OP_ERR"], trackingMode: .selectOne, target: nil, action: nil)
    private let hideHeartbeatCheck = NSButton(checkboxWithTitle: "隐藏心跳包", target: nil, action: nil)
    private let snifferFilterField = UIFactory.textField(placeholder: "过滤服务名 / ServerType / MsgID…", controlSize: .small)
    private let snifferPauseBtn = UIFactory.button(title: "暂停捕获", symbol: "pause.fill", controlSize: .small)
    private let snifferCountLabel = UIFactory.label("0 条报文", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let snifferTable = NSTableView()
    private let snifferDetailMetaLabel = UIFactory.label("点击上方任意报文查看 Protobuf 递归解析与原始 Hex", size: 11, color: StudioTheme.secondaryText)
    private let snifferReplayBtn = UIFactory.button(title: "导入 RPC 调试台重放", symbol: "arrow.uturn.right.circle.fill", prominent: true, controlSize: .small, tint: StudioTheme.indigo)
    private let snifferDetailTextView = NSTextView()

    // MARK: - Tab 2: Generic FGW RPC Console
    private struct RPCPreset {
        let title: String
        let serverType: UInt32
        let serverID: UInt32
        let messageID: Int32
        let needsUIDField1: Bool
        let fixedBodyHex: String
    }

    private let rpcPresets: [RPCPreset] = [
        RPCPreset(title: "自定义 RPC…", serverType: 30004, serverID: 0, messageID: 4008, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "20001:3 — 无感续期网关会话 (UPDATE_SESSION_REQUEST)", serverType: 20001, serverID: 0, messageID: 3, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "30004:4008 — 查询 VIP 会员状态 (GET_ALL_VIP_INFO)", serverType: 30004, serverID: 0, messageID: 4008, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "20028:1001 — 待领任务奖励列表 (FETCH_TASK_AWARD_LIST)", serverType: 20028, serverID: 0, messageID: 1001, needsUIDField1: true, fixedBodyHex: ""),
        RPCPreset(title: "20028:1007 — 当前任务进度列表 (FETCH_TASK_CUR_STATUS_LIST)", serverType: 20028, serverID: 0, messageID: 1007, needsUIDField1: true, fixedBodyHex: ""),
        RPCPreset(title: "20028:1020 — App 在线摇钱树状态 (FETCH_APP_ONLINE_TREE_STATUS)", serverType: 20028, serverID: 0, messageID: 1020, needsUIDField1: true, fixedBodyHex: ""),
        RPCPreset(title: "20037:1009 — 近期系统通知 (GET_RECENT_SYSTEM_NOTICE_LIST)", serverType: 20037, serverID: 0, messageID: 1009, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "20036:1003 — 近期私聊联系人 (GET_CHATUSER)", serverType: 20036, serverID: 0, messageID: 1003, needsUIDField1: false, fixedBodyHex: "18 1e"),
        RPCPreset(title: "20036:1009 — 私聊未读数 (GET_UNREAD_COUNT)", serverType: 20036, serverID: 0, messageID: 1009, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "20047:2004 — 关注列表 (FETCH_FOLLOW_LIST)", serverType: 20047, serverID: 0, messageID: 2004, needsUIDField1: true, fixedBodyHex: ""),
        RPCPreset(title: "20043:1001 — 本人资料面板 (FETCH_PANEL_USER_INFO)", serverType: 20043, serverID: 0, messageID: 1001, needsUIDField1: true, fixedBodyHex: ""),
        RPCPreset(title: "30006:100145 — 各棋室在线人数 (FETCH_ALL_FIELD_INFO)", serverType: 30006, serverID: 0, messageID: 100145, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "30006:100115 — 查询当前对局锁 (QUERY_GAME_LOCK)", serverType: 30006, serverID: 0, messageID: 100115, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "30016:110 — 首页实时直播间 (GET_HOME_ROOM_LIST)", serverType: 30016, serverID: 0, messageID: 110, needsUIDField1: false, fixedBodyHex: "08 00 10 0a"),
        RPCPreset(title: "20055:1001 — 今日 AI 对弈剩余次数 (FETCH_AGAINST_AI_COUNT)", serverType: 20055, serverID: 0, messageID: 1001, needsUIDField1: true, fixedBodyHex: ""),
        RPCPreset(title: "20078:1001 — 幸运宝箱当前轮次 (FETCH_LUCKY_BOX_INFO)", serverType: 20078, serverID: 0, messageID: 1001, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "20087:1005 — 奖池与勋章汇总 (GET_LOTTERY_SUMMARY)", serverType: 20087, serverID: 0, messageID: 1005, needsUIDField1: false, fixedBodyHex: ""),
        RPCPreset(title: "20124:1001 — 首页 Banner 列表 (FETCH_BANNER_LIST)", serverType: 20124, serverID: 0, messageID: 1001, needsUIDField1: false, fixedBodyHex: ""),
    ]

    private let presetPopup = NSPopUpButton()
    private let rpcHistoryPopup = NSPopUpButton()
    private let serverTypeField = UIFactory.textField(placeholder: "30004", controlSize: .small)
    private let serverIDField = UIFactory.textField(placeholder: "0", controlSize: .small)
    private let msgIDField = UIFactory.textField(placeholder: "4008", controlSize: .small)
    private let timeoutField = UIFactory.textField(placeholder: "6.0", controlSize: .small)
    private let bodyHexField = UIFactory.textField(placeholder: "可选 Protobuf Hex，例如 08 f1 d5 8b 01（留空发送 0 字节）", controlSize: .small)
    private let sendRPCBtn = UIFactory.button(title: "发送 RPC", symbol: "paperplane.fill", prominent: true, controlSize: .small)
    private let rpcStatusLabel = UIFactory.label("选择上方预设或填写 ServerType / MsgID 后点击「发送 RPC」", size: 12, color: StudioTheme.secondaryText)
    private let rpcTreeTextView = NSTextView()
    private let rpcRawHexTextView = NSTextView()

    // MARK: - Tab 3: Local KataGo Engine Configuration (Full Workbench)
    private var discoveredKataModels: [DiscoveredKataGoModel] = []
    private let kataStatusPill = PillBadge(text: "检测中", color: StudioTheme.secondaryText)
    private let kataStopBtn = UIFactory.button(title: "停止进程", symbol: "stop.circle", controlSize: .small, tint: StudioTheme.vermilion)
    private let kataClearCacheBtn = UIFactory.button(title: "清空内存缓存", symbol: "sparkles", controlSize: .small)
    private let kataPreviewCfgBtn = UIFactory.button(title: "预览 .cfg", symbol: "doc.text.magnifyingglass", controlSize: .small)
    private let kataEnvProbeBtn = UIFactory.button(title: "环境探测", symbol: "cpu.fill", controlSize: .small, tint: StudioTheme.jade)
    private let kataBenchmarkBtn = UIFactory.button(title: "线程调优", symbol: "gauge.with.dots.needle.67percent", controlSize: .small, tint: StudioTheme.amber)
    private let kataSelfTestBtn = UIFactory.button(title: "自检基准 (19路)", symbol: "bolt.circle", controlSize: .small, tint: StudioTheme.indigo)

    // 1. Paths & Models
    private let kataBinaryField = UIFactory.textField(placeholder: "/opt/homebrew/bin/katago", controlSize: .small)
    private let kataDiscoveredModelPopup = NSPopUpButton()
    private let kataModelField = UIFactory.textField(placeholder: "/opt/homebrew/share/katago/kata1-...bin.gz", controlSize: .small)
    private let kataHumanModelField = UIFactory.textField(placeholder: "可选：b18c384nbt-humanv0.bin.gz 人类棋风权重路径", controlSize: .small)
    private let kataHumanProfilePopup = NSPopUpButton()
    private let kataEnvSummaryLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 2)

    // 2. Hardware & Acceleration
    private let kataPresetSegment = NSSegmentedControl(
        labels: KataGoPerformancePreset.allCases.map(\.displayName),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let kataBackendPopup = NSPopUpButton()
    private let kataAnalysisThreadsField = UIFactory.textField(placeholder: "2", controlSize: .small)
    private let kataSearchThreadsField = UIFactory.textField(placeholder: "6", controlSize: .small)
    private let kataBatchSizeField = UIFactory.textField(placeholder: "16", controlSize: .small)
    private let kataCachePowerField = UIFactory.textField(placeholder: "20", controlSize: .small)
    private let kataEvalCacheCheck = NSButton(checkboxWithTitle: "启用子树评估缓存 (useEvalCache)", target: nil, action: nil)
    private let kataDiskCacheCheck = NSButton(checkboxWithTitle: "启用本地磁盘缓存 (秒开历史局面)", target: nil, action: nil)
    private let kataDiskCacheLabel = UIFactory.label("磁盘缓存：—", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let kataClearDiskCacheBtn = UIFactory.button(title: "清空磁盘缓存", symbol: "trash", controlSize: .small)

    // 3. Per-Scenario Search Budgets
    private let kataAutoVisitsField = UIFactory.textField(placeholder: "100", controlSize: .small)
    private let kataVisitsField = UIFactory.textField(placeholder: "300", controlSize: .small)
    private let kataScanVisitsField = UIFactory.textField(placeholder: "60", controlSize: .small)
    private let kataScanStridePopup = NSPopUpButton()
    private let kataMaxTimeField = UIFactory.textField(placeholder: "0", controlSize: .small)
    private let kataWideRootNoiseField = UIFactory.textField(placeholder: "0.04", controlSize: .small)
    private let kataStreamIntervalField = UIFactory.textField(placeholder: "0.25", controlSize: .small)
    private let kataPonderVisitsField = UIFactory.textField(placeholder: "5000", controlSize: .small)
    private let kataPDAField = UIFactory.textField(placeholder: "0.0", controlSize: .small)
    private let kataIncludePolicyCheck = NSButton(checkboxWithTitle: "请求 Policy 先验分布（供热力图展示）", target: nil, action: nil)

    // 4. Rules, Komi & Board Overlay Visualization
    private let kataRulesPopup = NSPopUpButton()
    private let kataAutoSyncKomiCheck = NSButton(checkboxWithTitle: "切换规则时自动同步推荐贴目", target: nil, action: nil)
    private let kataDefaultKomiField = UIFactory.textField(placeholder: "7.5", controlSize: .small)
    private let kataConservativePassCheck = NSButton(checkboxWithTitle: "稳健停招 (conservativePass)", target: nil, action: nil)
    private let kataPreventCleanupCheck = NSButton(checkboxWithTitle: "禁止强行清死子 (preventCleanupPhase)", target: nil, action: nil)
    private let kataMaxCandidatesField = UIFactory.textField(placeholder: "6", controlSize: .small)
    private let kataMinVisitRatioField = UIFactory.textField(placeholder: "0.015", controlSize: .small)
    private let kataPVLenField = UIFactory.textField(placeholder: "10", controlSize: .small)
    private let kataOwnershipThresholdField = UIFactory.textField(placeholder: "0.55", controlSize: .small)

    // 5. GTP Human-vs-AI Settings
    private let kataSingleEngineCheck = NSButton(checkboxWithTitle: "人机对弈复用单 Analysis 引擎进程（免起双进程，节省约 50% 显存/内存）", target: nil, action: nil)
    private let kataGTPVisitsField = UIFactory.textField(placeholder: "160", controlSize: .small)
    private let kataGTPTimeField = UIFactory.textField(placeholder: "0", controlSize: .small)
    private let kataHandicapPopup = NSPopUpButton()
    private let kataMoveDelayField = UIFactory.textField(placeholder: "0.25", controlSize: .small)
    private let kataAllowResignCheck = NSButton(checkboxWithTitle: "允许 AI 认输", target: nil, action: nil)
    private let kataResignThresholdField = UIFactory.textField(placeholder: "5.0", controlSize: .small)

    // 6. Advanced External Configs & Custom Overrides
    private let kataUseExternalCfgCheck = NSButton(checkboxWithTitle: "使用外部自定义 .cfg 配置文件（默认关闭，由应用自动生成干净无日志污染的配置）", target: nil, action: nil)
    private let kataAnalysisCfgField = UIFactory.textField(placeholder: "外部 analysis.cfg 路径（仅勾选上方开关时生效）", controlSize: .small)
    private let kataGTPCfgField = UIFactory.textField(placeholder: "外部 gtp.cfg 路径（仅勾选上方开关时生效）", controlSize: .small)
    private let kataCustomOverrideField = UIFactory.textField(placeholder: "附加 -override-config 参数，例如: rootNumSymmetriesToSample=2, cpuctExploration=1.0", controlSize: .small)

    private let kataOutputTextView = NSTextView()
    private let kataHandicapChoices: [(Int, String)] = [
        (0, "分先 (无让子)"), (2, "让 2 子"), (3, "让 3 子"), (4, "让 4 子"),
        (5, "让 5 子"), (6, "让 6 子"), (7, "让 7 子"), (8, "让 8 子"), (9, "让 9 子"),
    ]

    // MARK: - Tab 4: Live Log Viewer
    private let logFilterSegment = NSSegmentedControl(labels: ["全部", "TX", "RX", "PUSH", "OP_ERR", "TIMEOUT", "HTTP", "KATAGO"], trackingMode: .selectOne, target: nil, action: nil)
    private let autoRefreshCheck = NSButton(checkboxWithTitle: "自动刷新 (2s)", target: nil, action: nil)
    private let logPathLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText)
    private let liveLogTextView = NSTextView()
    private var logRefreshTask: Task<Void, Never>?
    private var logLoadTask: Task<Void, Never>?
    private var runtimeBadgeTask: Task<Void, Never>?

    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    init(store: AppStore) {
        self.store = store
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "工程诊断、FGW 抓包监视器与本地 KataGo 引擎"
        win.minSize = NSSize(width: 780, height: 540)
        win.center()
        super.init(window: win)
        setupUI()
        bindStore()
        startPacketTraceSubscription()
        loadKataGoFieldsFromStore()
        render()
        reloadLiveLog()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        logRefreshTask?.cancel()
        logLoadTask?.cancel()
        runtimeBadgeTask?.cancel()
        packetStreamTask?.cancel()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        applyKataGoConfigToFields(store.context.localKataGoConfig)
        render()
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.refreshDiscoveredLocalKataGoModels()
            await self.store.settings.refreshKataGoDiskCacheStats()
        }
    }

    func selectTab(index: Int) {
        guard index >= 0, index < tabView.numberOfTabViewItems else { return }
        tabView.selectTabViewItem(at: index)
        if index == 3 {
            Task { [weak self] in
                guard let self else { return }
                await self.store.settings.refreshDiscoveredLocalKataGoModels()
                await self.store.settings.refreshKataGoDiskCacheStats()
            }
        } else if index == 4 {
            reloadLiveLog()
        }
    }

    private func setupUI() {
        guard let content = window?.contentView else { return }

        let nodesTab = NSTabViewItem(identifier: "nodes")
        nodesTab.label = "节点与连接稳定"
        nodesTab.view = buildNodesTab()

        let snifferTab = NSTabViewItem(identifier: "sniffer")
        snifferTab.label = "FGW 抓包监视器"
        snifferTab.view = buildPacketSnifferTab()

        let rpcTab = NSTabViewItem(identifier: "rpc")
        rpcTab.label = "通用 RPC 调试台"
        rpcTab.view = buildRPCTab()

        let kataTab = NSTabViewItem(identifier: "katago")
        kataTab.label = "本地 KataGo 引擎"
        kataTab.view = buildKataGoTab()

        let logTab = NSTabViewItem(identifier: "logs")
        logTab.label = "实时日志"
        logTab.view = buildLiveLogTab()

        tabView.addTabViewItem(nodesTab)
        tabView.addTabViewItem(snifferTab)
        tabView.addTabViewItem(rpcTab)
        tabView.addTabViewItem(kataTab)
        tabView.addTabViewItem(logTab)

        content.addAutoLayoutSubview(tabView)
        tabView.pinEdges(to: content, insets: .init(top: 10, left: 12, bottom: 12, right: 12))
    }

    // MARK: - Tab 0: Nodes & Connection Stability

    private func buildNodesTab() -> NSView {
        let container = NSView()
        let refreshBtn = UIFactory.button(title: "刷新动态节点 & 版本", symbol: "arrow.clockwise", prominent: true, controlSize: .small, target: self, action: #selector(refreshCfg))
        let probeBtn = UIFactory.button(title: "TCP 握手探测", symbol: "waveform.path.ecg", controlSize: .small, target: self, action: #selector(runProbe))
        let renewBtn = UIFactory.button(title: "无感续期 Session (20001:3)", symbol: "key.radiowaves.forward", controlSize: .small, tint: StudioTheme.jade, target: self, action: #selector(renewSessionNow))
        let reconnectBtn = UIFactory.button(title: "立即重连 FGW", symbol: "bolt.horizontal.circle", controlSize: .small, tint: StudioTheme.amber, target: self, action: #selector(manualReconnectNow))

        autoReconnectCheck.controlSize = .small
        autoReconnectCheck.target = self
        autoReconnectCheck.action = #selector(toggleAutoReconnect)

        let topRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            refreshBtn, probeBtn, renewBtn, reconnectBtn, UIFactory.spacer()
        ])
        let stabilityRow = UIFactory.hStack(spacing: 12, alignment: .centerY, views: [
            autoReconnectCheck, sessionRenewLabel, UIFactory.spacer()
        ])

        configureMonoTextView(nodesTextView)
        configureMonoTextView(logTextView)

        let nodesScroll = makeScroll(for: nodesTextView)
        let logScroll = makeScroll(for: logTextView)

        let stack = UIFactory.vStack(spacing: 9, alignment: .leading, views: [
            topRow,
            stabilityRow,
            summaryLabel,
            UIFactory.label("动态网关节点列表 (FetchFoxwqCfg2)", size: 12, weight: .semibold),
            nodesScroll,
            UIFactory.label("探测、续期与自动重连事件日志", size: 12, weight: .semibold),
            logScroll,
        ])
        for v in [topRow, stabilityRow, nodesScroll, logScroll] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        nodesScroll.heightAnchor.constraint(equalToConstant: 180).isActive = true

        container.addAutoLayoutSubview(stack)
        stack.pinEdges(to: container, insets: .init(top: 12, left: 12, bottom: 12, right: 12))
        return container
    }

    // MARK: - Tab 1: FGW Real-Time Packet Sniffer

    private func buildPacketSnifferTab() -> NSView {
        let container = NSView()

        snifferDirSegment.segmentStyle = .rounded
        snifferDirSegment.controlSize = .small
        snifferDirSegment.selectedSegment = 0
        snifferDirSegment.target = self
        snifferDirSegment.action = #selector(refilterPackets)

        hideHeartbeatCheck.controlSize = .small
        hideHeartbeatCheck.state = .on
        hideHeartbeatCheck.target = self
        hideHeartbeatCheck.action = #selector(refilterPackets)

        snifferFilterField.target = self
        snifferFilterField.action = #selector(refilterPackets)
        snifferFilterField.widthAnchor.constraint(equalToConstant: 190).isActive = true

        snifferPauseBtn.target = self
        snifferPauseBtn.action = #selector(togglePauseSniffer)

        let clearBtn = UIFactory.button(title: "清空", symbol: "trash", controlSize: .small, target: self, action: #selector(clearCapturedPackets))
        let exportBtn = UIFactory.button(title: "导出 JSON…", symbol: "square.and.arrow.up", controlSize: .small, target: self, action: #selector(exportCapturedPacketsJSON))

        let filterRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            snifferDirSegment,
            hideHeartbeatCheck,
            snifferFilterField,
            UIFactory.spacer(),
            snifferCountLabel,
            snifferPauseBtn,
            clearBtn,
            exportBtn,
        ])

        let columns: [(String, String, CGFloat)] = [
            ("id", "#", 48),
            ("time", "时间", 88),
            ("dir", "方向", 56),
            ("svr", "服务 (ServerType)", 180),
            ("msg", "MsgID", 76),
            ("len", "字节", 56),
            ("rtt", "RTT / 备注", 220),
        ]
        for (id, title, width) in columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            col.minWidth = 42
            snifferTable.addTableColumn(col)
        }
        snifferTable.rowHeight = 22
        snifferTable.usesAlternatingRowBackgroundColors = true
        snifferTable.delegate = self
        snifferTable.dataSource = self

        let tableScroll = NSScrollView()
        tableScroll.documentView = snifferTable
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
        tableScroll.heightAnchor.constraint(equalToConstant: 225).isActive = true

        snifferReplayBtn.target = self
        snifferReplayBtn.action = #selector(importSelectedPacketToRPCConsole)
        snifferReplayBtn.isEnabled = false

        let detailHeader = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            snifferDetailMetaLabel,
            UIFactory.spacer(),
            snifferReplayBtn,
        ])

        configureMonoTextView(snifferDetailTextView)
        let detailScroll = makeScroll(for: snifferDetailTextView)

        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            filterRow,
            tableScroll,
            detailHeader,
            detailScroll,
        ])
        for v in [filterRow, tableScroll, detailHeader, detailScroll] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        container.addAutoLayoutSubview(stack)
        stack.pinEdges(to: container, insets: .init(top: 12, left: 12, bottom: 12, right: 12))
        return container
    }

    // MARK: - Tab 2: Generic FGW RPC Console

    private func buildRPCTab() -> NSView {
        let container = NSView()

        presetPopup.controlSize = .small
        for p in rpcPresets { presetPopup.addItem(withTitle: p.title) }
        presetPopup.selectItem(at: 2)
        presetPopup.target = self
        presetPopup.action = #selector(presetSelected)

        rpcHistoryPopup.controlSize = .small
        rpcHistoryPopup.target = self
        rpcHistoryPopup.action = #selector(historyItemSelected)
        rpcHistoryPopup.widthAnchor.constraint(equalToConstant: 240).isActive = true
        rebuildRPCHistoryPopup()

        serverTypeField.stringValue = "30004"
        serverIDField.stringValue = "0"
        msgIDField.stringValue = "4008"
        timeoutField.stringValue = "6.0"
        bodyHexField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)

        serverTypeField.widthAnchor.constraint(equalToConstant: 82).isActive = true
        serverIDField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        msgIDField.widthAnchor.constraint(equalToConstant: 88).isActive = true
        timeoutField.widthAnchor.constraint(equalToConstant: 56).isActive = true

        sendRPCBtn.target = self
        sendRPCBtn.action = #selector(sendRawRPC)

        let fillUIDBtn = UIFactory.button(title: "填入 [1] 当前 UID", controlSize: .small, target: self, action: #selector(fillCurrentUIDHex))
        let clearBodyBtn = UIFactory.button(title: "清空 Body", controlSize: .small, target: self, action: #selector(clearBodyHex))
        let copyResultBtn = UIFactory.button(title: "复制解析结果", symbol: "doc.on.doc", controlSize: .small, target: self, action: #selector(copyRPCResult))

        let presetRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("预设接口:", size: 12, weight: .medium),
            presetPopup,
            UIFactory.label("历史回放:", size: 11, color: StudioTheme.secondaryText),
            rpcHistoryPopup,
        ])

        let paramsRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("ServerType:", size: 11, color: StudioTheme.secondaryText),
            serverTypeField,
            UIFactory.label("ServerID:", size: 11, color: StudioTheme.secondaryText),
            serverIDField,
            UIFactory.label("MsgID:", size: 11, color: StudioTheme.secondaryText),
            msgIDField,
            UIFactory.label("超时(s):", size: 11, color: StudioTheme.secondaryText),
            timeoutField,
            UIFactory.spacer(),
            sendRPCBtn,
        ])

        let bodyRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("Body Hex:", size: 11, color: StudioTheme.secondaryText),
            bodyHexField,
            fillUIDBtn,
            clearBodyBtn,
        ])

        let statusRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            rpcStatusLabel,
            UIFactory.spacer(),
            copyResultBtn,
        ])

        configureMonoTextView(rpcTreeTextView)
        configureMonoTextView(rpcRawHexTextView)
        let treeScroll = makeScroll(for: rpcTreeTextView)
        let hexScroll = makeScroll(for: rpcRawHexTextView)
        hexScroll.heightAnchor.constraint(equalToConstant: 80).isActive = true

        let stack = UIFactory.vStack(spacing: 9, alignment: .leading, views: [
            presetRow,
            paramsRow,
            bodyRow,
            UIFactory.divider(),
            statusRow,
            UIFactory.label("Protobuf 递归解析树", size: 12, weight: .semibold),
            treeScroll,
            UIFactory.label("原始响应 Hex", size: 12, weight: .semibold),
            hexScroll,
        ])
        for v in [presetRow, paramsRow, bodyRow, statusRow, treeScroll, hexScroll] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        container.addAutoLayoutSubview(stack)
        stack.pinEdges(to: container, insets: .init(top: 12, left: 12, bottom: 12, right: 12))
        return container
    }

    // MARK: - Tab 3: Local KataGo Engine Configuration

    private final class FlippedFormHostView: NSView {
        override var isFlipped: Bool { true }
    }

    private func buildKataGoTab() -> NSView {
        let container = NSView()

        let autoBtn = UIFactory.button(title: "自动探测", symbol: "wand.and.stars", controlSize: .small, target: self, action: #selector(autoDiscoverKataGo))
        kataStopBtn.target = self
        kataStopBtn.action = #selector(stopKataGoProcesses)
        kataClearCacheBtn.target = self
        kataClearCacheBtn.action = #selector(clearKataGoEvalCacheAction)
        kataPreviewCfgBtn.target = self
        kataPreviewCfgBtn.action = #selector(previewGeneratedKataGoCfg)
        kataEnvProbeBtn.target = self
        kataEnvProbeBtn.action = #selector(probeKataGoEnvironmentAction)
        kataBenchmarkBtn.target = self
        kataBenchmarkBtn.action = #selector(runKataGoBenchmarkAction)
        kataSelfTestBtn.target = self
        kataSelfTestBtn.action = #selector(runKataGoSelfTest)
        kataDiskCacheCheck.target = self
        kataDiskCacheCheck.action = #selector(toggleKataDiskCacheAction)
        kataClearDiskCacheBtn.target = self
        kataClearDiskCacheBtn.action = #selector(clearKataDiskCacheAction)
        let saveBtn = UIFactory.button(title: "保存并应用配置", symbol: "checkmark.circle.fill", prominent: true, controlSize: .small, target: self, action: #selector(saveKataGoConfig))

        let headerRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            kataStatusPill,
            UIFactory.spacer(),
            autoBtn,
            kataEnvProbeBtn,
            kataBenchmarkBtn,
            kataStopBtn,
            kataClearCacheBtn,
            kataPreviewCfgBtn,
            kataSelfTestBtn,
            saveBtn,
        ])

        for f in [kataBinaryField, kataModelField, kataHumanModelField, kataAnalysisCfgField, kataGTPCfgField, kataCustomOverrideField] {
            f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        }

        let numericFields: [(NSTextField, CGFloat)] = [
            (kataAnalysisThreadsField, 54), (kataSearchThreadsField, 54),
            (kataBatchSizeField, 54), (kataCachePowerField, 54),
            (kataAutoVisitsField, 66), (kataVisitsField, 66), (kataScanVisitsField, 66),
            (kataMaxTimeField, 58), (kataWideRootNoiseField, 58),
            (kataStreamIntervalField, 58), (kataPonderVisitsField, 66), (kataPDAField, 54),
            (kataDefaultKomiField, 58),
            (kataMaxCandidatesField, 54), (kataMinVisitRatioField, 64),
            (kataPVLenField, 54), (kataOwnershipThresholdField, 58),
            (kataGTPVisitsField, 66), (kataGTPTimeField, 58),
            (kataMoveDelayField, 58), (kataResignThresholdField, 58),
        ]
        for (f, width) in numericFields {
            f.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            f.alignment = .right
            f.widthAnchor.constraint(equalToConstant: width).isActive = true
        }

        // Configure popups, segments & checkboxes
        kataDiscoveredModelPopup.controlSize = .small
        kataDiscoveredModelPopup.target = self
        kataDiscoveredModelPopup.action = #selector(discoveredModelSelected)

        for p in KataGoHumanSLProfilePreset.allCases {
            kataHumanProfilePopup.addItem(withTitle: p.displayName)
        }
        kataHumanProfilePopup.controlSize = .small

        kataPresetSegment.segmentStyle = .rounded
        kataPresetSegment.controlSize = .small
        kataPresetSegment.target = self
        kataPresetSegment.action = #selector(kataPresetSegmentChanged)

        for m in KataGoComputeBackendMode.allCases {
            kataBackendPopup.addItem(withTitle: m.displayName)
        }
        kataBackendPopup.controlSize = .small

        for s in KataGoFullScanStrideMode.allCases {
            kataScanStridePopup.addItem(withTitle: s.displayName)
        }
        kataScanStridePopup.controlSize = .small

        for r in KataGoRuleSet.allCases {
            kataRulesPopup.addItem(withTitle: r.displayName)
        }
        kataRulesPopup.controlSize = .small
        kataRulesPopup.target = self
        kataRulesPopup.action = #selector(kataRulesSelectionChanged)

        for (_, title) in kataHandicapChoices {
            kataHandicapPopup.addItem(withTitle: title)
        }
        kataHandicapPopup.controlSize = .small

        for chk in [
            kataEvalCacheCheck, kataDiskCacheCheck, kataIncludePolicyCheck, kataSingleEngineCheck,
            kataAutoSyncKomiCheck, kataConservativePassCheck,
            kataPreventCleanupCheck, kataAllowResignCheck, kataUseExternalCfgCheck,
        ] {
            chk.controlSize = .small
        }
        kataUseExternalCfgCheck.target = self
        kataUseExternalCfgCheck.action = #selector(kataExternalCfgCheckboxChanged)

        let pickBinBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickKataBinary))
        let pickModelBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickKataModel))
        let pickHumanBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickKataHumanModel))
        let clearHumanBtn = UIFactory.button(title: "清除", controlSize: .small, target: self, action: #selector(clearKataHumanModel))
        let pickAnalysisCfgBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickKataAnalysisCfg))
        let pickGTPCfgBtn = UIFactory.button(title: "浏览…", controlSize: .small, target: self, action: #selector(pickKataGTPCfg))

        func sectionHeader(_ title: String, subtitle: String) -> NSStackView {
            UIFactory.hStack(spacing: 8, alignment: .firstBaseline, views: [
                UIFactory.label(title, size: 12, weight: .bold, color: StudioTheme.primaryText),
                UIFactory.label(subtitle, size: 11, color: StudioTheme.tertiaryText),
                UIFactory.spacer(),
            ])
        }

        func formRow(_ title: String, views: [NSView]) -> NSStackView {
            let lbl = UIFactory.label(title, size: 11.5, weight: .medium, color: StudioTheme.secondaryText)
            lbl.widthAnchor.constraint(equalToConstant: 138).isActive = true
            return UIFactory.hStack(spacing: 8, alignment: .centerY, views: [lbl] + views)
        }

        // Section 1: Paths & Models
        let s1Header = sectionHeader("1. 引擎与神经网络权重", subtitle: "自动扫描 /opt/homebrew/share/katago 等目录，支持双模型拟人分析")
        let rBin = formRow("KataGo 可执行文件:", views: [kataBinaryField, pickBinBtn])
        let rModelDisc = formRow("已发现本机权重:", views: [kataDiscoveredModelPopup, UIFactory.spacer()])
        let rModelPath = formRow("主权重文件路径:", views: [kataModelField, pickModelBtn])
        let rHumanModel = formRow("Human SL 拟人权重:", views: [kataHumanModelField, pickHumanBtn, clearHumanBtn])
        let rHumanProfile = formRow("人类段位/年代棋风:", views: [kataHumanProfilePopup, UIFactory.label("（配置 humanv0 权重后生效）", size: 11, color: StudioTheme.tertiaryText), UIFactory.spacer()])
        kataEnvSummaryLabel.isHidden = true
        let rEnvSummary = formRow("二进制与硬件诊断:", views: [kataEnvSummaryLabel])

        // Section 2: Hardware & Apple Silicon Acceleration
        let s2Header = sectionHeader("2. 性能预设与 Apple Silicon 硬件加速", subtitle: "支持 Metal GPU 与 CoreML 神经网络引擎 (ANE) 异构并行")
        let rPreset = formRow("算力档位预设:", views: [kataPresetSegment, UIFactory.spacer()])
        let rBackend = formRow("推理后端调度:", views: [kataBackendPopup, UIFactory.spacer()])
        let rThreads = formRow("并发与批处理:", views: [
            UIFactory.label("分析并行盘面:", size: 11, color: StudioTheme.secondaryText), kataAnalysisThreadsField,
            UIFactory.label("MCTS搜索线程:", size: 11, color: StudioTheme.secondaryText), kataSearchThreadsField,
            UIFactory.label("NN最大Batch:", size: 11, color: StudioTheme.secondaryText), kataBatchSizeField,
            UIFactory.label("哈希表(2^N):", size: 11, color: StudioTheme.secondaryText), kataCachePowerField,
            UIFactory.spacer(),
        ])
        let rCache = formRow("内存与磁盘缓存:", views: [kataEvalCacheCheck, kataDiskCacheCheck, kataDiskCacheLabel, kataClearDiskCacheBtn, UIFactory.spacer()])

        // Section 3: Per-Scenario Search Budgets
        let s3Header = sectionHeader("3. 分场景搜索计算量、流式增量与探索度", subtitle: "彻底解除固定上限，支持流式推送、后台思考上限、PDA 偏置与 Policy 输出")
        let rVisits = formRow("各场景 Visits:", views: [
            UIFactory.label("逐手自动:", size: 11, color: StudioTheme.secondaryText), kataAutoVisitsField,
            UIFactory.label("手动深度:", size: 11, color: StudioTheme.secondaryText), kataVisitsField,
            UIFactory.label("全盘扫描:", size: 11, color: StudioTheme.secondaryText), kataScanVisitsField,
            UIFactory.label("扫描步长:", size: 11, color: StudioTheme.secondaryText), kataScanStridePopup,
            UIFactory.spacer(),
        ])
        let rTimeNoise = formRow("限时与探索噪声:", views: [
            UIFactory.label("单步限时(秒,0=不限):", size: 11, color: StudioTheme.secondaryText), kataMaxTimeField,
            UIFactory.label("wideRootNoise(0~0.2):", size: 11, color: StudioTheme.secondaryText), kataWideRootNoiseField,
            UIFactory.label("PDA(-3~3):", size: 11, color: StudioTheme.secondaryText), kataPDAField,
            UIFactory.spacer(),
        ])
        let rStreamPonder = formRow("流式思考与策略:", views: [
            UIFactory.label("流式间隔(秒,0=关):", size: 11, color: StudioTheme.secondaryText), kataStreamIntervalField,
            UIFactory.label("后台思考上限(V):", size: 11, color: StudioTheme.secondaryText), kataPonderVisitsField,
            kataIncludePolicyCheck,
            UIFactory.spacer(),
        ])

        // Section 4: Rules, Komi & Board Overlay
        let s4Header = sectionHeader("4. 棋规贴目与棋盘可视化叠加", subtitle: "控制选点数量、低访问量长尾噪音过滤、悬停变化图深度与领地判定阈值")
        let rRules = formRow("围棋规则与贴目:", views: [
            kataRulesPopup,
            UIFactory.label("默认贴目:", size: 11, color: StudioTheme.secondaryText), kataDefaultKomiField,
            kataAutoSyncKomiCheck,
            UIFactory.spacer(),
        ])
        let rEndgame = formRow("终局行为微调:", views: [
            kataConservativePassCheck,
            kataPreventCleanupCheck,
            UIFactory.spacer(),
        ])
        let rViz = formRow("棋盘叠加显示:", views: [
            UIFactory.label("最多选点数:", size: 11, color: StudioTheme.secondaryText), kataMaxCandidatesField,
            UIFactory.label("最低访问占比:", size: 11, color: StudioTheme.secondaryText), kataMinVisitRatioField,
            UIFactory.label("悬停变化图手数:", size: 11, color: StudioTheme.secondaryText), kataPVLenField,
            UIFactory.label("领地阈值:", size: 11, color: StudioTheme.secondaryText), kataOwnershipThresholdField,
            UIFactory.spacer(),
        ])

        // Section 5: Local GTP Human-vs-AI
        let s5Header = sectionHeader("5. 本地离线人机对弈 (单引擎 / GTP)", subtitle: "支持复用 Analysis 单进程省内存或独立 GTP，2~9 子让子与认输阈值")
        let rGTP0 = formRow("对弈引擎架构:", views: [kataSingleEngineCheck, UIFactory.spacer()])
        let rGTP1 = formRow("对弈强度与让子:", views: [
            UIFactory.label("对弈Visits:", size: 11, color: StudioTheme.secondaryText), kataGTPVisitsField,
            UIFactory.label("限时(秒,0=不限):", size: 11, color: StudioTheme.secondaryText), kataGTPTimeField,
            UIFactory.label("固定让子:", size: 11, color: StudioTheme.secondaryText), kataHandicapPopup,
            UIFactory.label("落子延迟(秒):", size: 11, color: StudioTheme.secondaryText), kataMoveDelayField,
            UIFactory.spacer(),
        ])
        let rGTP2 = formRow("认输策略:", views: [
            kataAllowResignCheck,
            UIFactory.label("认输胜率阈值(%):", size: 11, color: StudioTheme.secondaryText), kataResignThresholdField,
            UIFactory.spacer(),
        ])

        // Section 6: Advanced External Config & Custom Override
        let s6Header = sectionHeader("6. 高级外部配置与自定义键值覆盖", subtitle: "支持外部 .cfg 或直接注入任意 KataGo 原生配置项")
        let rExtToggle = formRow("外部配置文件:", views: [kataUseExternalCfgCheck, UIFactory.spacer()])
        let rExtAnalysis = formRow("外部 Analysis.cfg:", views: [kataAnalysisCfgField, pickAnalysisCfgBtn])
        let rExtGTP = formRow("外部 GTP.cfg:", views: [kataGTPCfgField, pickGTPCfgBtn])
        let rOverride = formRow("附加 override-config:", views: [kataCustomOverrideField])

        let formRows: [NSView] = [
            s1Header, rBin, rModelDisc, rModelPath, rHumanModel, rHumanProfile, rEnvSummary,
            UIFactory.divider(),
            s2Header, rPreset, rBackend, rThreads, rCache,
            UIFactory.divider(),
            s3Header, rVisits, rTimeNoise, rStreamPonder,
            UIFactory.divider(),
            s4Header, rRules, rEndgame, rViz,
            UIFactory.divider(),
            s5Header, rGTP0, rGTP1, rGTP2,
            UIFactory.divider(),
            s6Header, rExtToggle, rExtAnalysis, rExtGTP, rOverride,
        ]

        let formStack = UIFactory.vStack(spacing: 7, alignment: .leading, views: formRows)
        for row in formRows {
            row.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
        }

        let docView = FlippedFormHostView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addAutoLayoutSubview(formStack)
        formStack.pinEdges(to: docView, insets: .init(top: 10, left: 12, bottom: 12, right: 14))

        let formScroll = NSScrollView()
        formScroll.documentView = docView
        formScroll.hasVerticalScroller = true
        formScroll.drawsBackground = true
        formScroll.backgroundColor = StudioTheme.cardSurface
        formScroll.borderType = .bezelBorder

        if let clip = formScroll.contentView as NSClipView? {
            NSLayoutConstraint.activate([
                docView.widthAnchor.constraint(equalTo: clip.widthAnchor),
            ])
        }

        configureMonoTextView(kataOutputTextView)
        kataOutputTextView.string = "点击「自检基准 (19路)」测试当前 Metal/ANE 后端吞吐速度 (Visits/s)，或点击「预览 .cfg」审阅应用生成的完整配置。"
        let outScroll = makeScroll(for: kataOutputTextView)
        outScroll.heightAnchor.constraint(equalToConstant: 145).isActive = true

        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            headerRow,
            formScroll,
            UIFactory.label("引擎基准自检、配置预览与进程诊断输出", size: 11.5, weight: .semibold),
            outScroll,
        ])
        for v in [headerRow, formScroll, outScroll] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        container.addAutoLayoutSubview(stack)
        stack.pinEdges(to: container, insets: .init(top: 10, left: 12, bottom: 10, right: 12))
        return container
    }

    // MARK: - Tab 4: Live Log Viewer

    private func buildLiveLogTab() -> NSView {
        let container = NSView()

        logFilterSegment.segmentStyle = .rounded
        logFilterSegment.controlSize = .small
        logFilterSegment.selectedSegment = 0
        logFilterSegment.target = self
        logFilterSegment.action = #selector(reloadLiveLog)

        autoRefreshCheck.controlSize = .small
        autoRefreshCheck.state = .off
        autoRefreshCheck.target = self
        autoRefreshCheck.action = #selector(toggleAutoRefreshLog)

        let refreshBtn = UIFactory.button(title: "刷新", symbol: "arrow.clockwise", controlSize: .small, target: self, action: #selector(reloadLiveLog))
        let revealBtn = UIFactory.button(title: "在 Finder 显示", symbol: "folder", controlSize: .small, target: self, action: #selector(revealLogInFinder))
        let copyLogBtn = UIFactory.button(title: "复制日志", symbol: "doc.on.doc", controlSize: .small, target: self, action: #selector(copyFilteredLog))

        let topRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            logFilterSegment, UIFactory.spacer(), autoRefreshCheck, refreshBtn, revealBtn, copyLogBtn
        ])

        logPathLabel.stringValue = "日志文件：\(store.diagnostics.logFileURL.path)"

        configureMonoTextView(liveLogTextView)
        let logScroll = makeScroll(for: liveLogTextView)

        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            topRow,
            logPathLabel,
            logScroll,
        ])
        for v in [topRow, logScroll] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        container.addAutoLayoutSubview(stack)
        stack.pinEdges(to: container, insets: .init(top: 12, left: 12, bottom: 12, right: 12))
        return container
    }

    private func configureMonoTextView(_ tv: NSTextView) {
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.backgroundColor = StudioTheme.cardSurface
    }

    private func makeScroll(for tv: NSTextView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        return scroll
    }

    // MARK: - Packet Sniffer Subscription

    private func startPacketTraceSubscription() {
        allPackets = store.diagnostics.recentPacketTrace()
        applyPacketFilter()

        let stream = store.diagnostics.subscribePacketTrace()
        packetStreamTask = Task { [weak self] in
            for await pkt in stream {
                guard let self, !Task.isCancelled else { break }
                if self.isSnifferPaused { continue }
                self.allPackets.append(pkt)
                if self.allPackets.count > 500 {
                    self.allPackets.removeFirst(self.allPackets.count - 500)
                }
                self.applyPacketFilter()
            }
        }
    }

    @objc private func refilterPackets() {
        applyPacketFilter()
    }

    private func applyPacketFilter() {
        let selectedRecordID: UInt64? = {
            let r = snifferTable.selectedRow
            guard r >= 0, r < filteredPackets.count else { return nil }
            return filteredPackets[r].id
        }()

        let dirIdx = snifferDirSegment.selectedSegment
        let hideHB = (hideHeartbeatCheck.state == .on)
        let query = snifferFilterField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        filteredPackets = allPackets.filter { pkt in
            if hideHB && pkt.isHeartbeat { return false }
            switch dirIdx {
            case 1 where pkt.direction != .tx: return false
            case 2 where pkt.direction != .rxRPC: return false
            case 3 where pkt.direction != .rxPush: return false
            case 4 where pkt.direction != .rxOpError: return false
            default: break
            }
            if !query.isEmpty {
                let hay = "\(pkt.serviceName) \(pkt.serverType) \(pkt.messageID) \(pkt.note)".lowercased()
                if !hay.contains(query) { return false }
            }
            return true
        }

        snifferCountLabel.stringValue = "\(filteredPackets.count) / \(allPackets.count) 条报文"
        snifferTable.reloadData()

        if let id = selectedRecordID,
           let restoredRow = filteredPackets.firstIndex(where: { $0.id == id }) {
            snifferTable.selectRowIndexes(IndexSet(integer: restoredRow), byExtendingSelection: false)
        } else if !filteredPackets.isEmpty && snifferTable.selectedRow < 0 {
            snifferTable.scrollRowToVisible(filteredPackets.count - 1)
        }
    }

    @objc private func togglePauseSniffer() {
        isSnifferPaused.toggle()
        snifferPauseBtn.title = isSnifferPaused ? "恢复捕获" : "暂停捕获"
        snifferPauseBtn.image = NSImage(systemSymbolName: isSnifferPaused ? "play.fill" : "pause.fill", accessibilityDescription: nil)
    }

    @objc private func clearCapturedPackets() {
        store.diagnostics.clearPacketTrace()
        allPackets.removeAll()
        filteredPackets.removeAll()
        snifferTable.reloadData()
        snifferCountLabel.stringValue = "0 条报文"
        snifferDetailTextView.string = ""
        snifferReplayBtn.isEnabled = false
    }

    @objc private func exportCapturedPacketsJSON() {
        let panel = NSSavePanel()
        panel.title = "导出 FGW 抓包记录 (JSON)"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "fgw_packets_\(Int(Date().timeIntervalSince1970)).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.diagnostics.exportPackets(filteredPackets, to: url)
            store.context.showToast("已导出 \(filteredPackets.count) 条抓包记录")
        } catch {
            store.context.showToast("导出 JSON 失败：\(error.localizedDescription)", isError: true)
        }
    }

    @objc private func importSelectedPacketToRPCConsole() {
        let row = snifferTable.selectedRow
        guard row >= 0, row < filteredPackets.count else { return }
        let pkt = filteredPackets[row]
        presetPopup.selectItem(at: 0)
        serverTypeField.stringValue = "\(pkt.serverType)"
        serverIDField.stringValue = "\(pkt.serverID)"
        msgIDField.stringValue = "\(pkt.messageID)"
        bodyHexField.stringValue = pkt.note.contains("redacted") ? "" : pkt.rawHex
        rpcStatusLabel.stringValue = "已从抓包 #\(pkt.id) (\(pkt.serviceName) \(pkt.serverType):\(pkt.messageID)) 导入，点击「发送 RPC」即可重放"
        rpcStatusLabel.textColor = StudioTheme.indigo
        selectTab(index: 2)
    }

    // MARK: - Store Binding & Rendering

    private func bindStore() {
        store.didChange
            .filter { $0 == .diagnostics || $0 == .auth || $0 == .settings }
            .sink { [weak self] domain in
                guard let self, self.window?.isVisible == true else { return }
                if domain == .diagnostics || domain == .settings {
                    self.applyKataGoConfigToFields(self.store.context.localKataGoConfig)
                }
                self.render()
            }
            .store(in: &cancellables)
    }

    private func render() {
        autoReconnectCheck.state = store.context.autoReconnectEnabled ? .on : .off
        if let renewed = store.lastSessionRenewedAt {
            sessionRenewLabel.stringValue = "最近续期：\(timeFormatter.string(from: renewed))"
        } else {
            sessionRenewLabel.stringValue = "最近续期：尚未触发（连接后每 25 分钟自动静默续期）"
        }

        var parts: [String] = []
        if let st = store.context.fgwStatus {
            let rtt = st.lastHeartbeatLatencyMs.map { String(format: "%.0fms", $0) } ?? "—"
            parts.append("FGW 已连接 \(st.host):\(st.port) (UID \(st.uid), RTT \(rtt))")
        } else if store.isReconnectingFGW {
            parts.append("FGW 正在自动恢复连接：\(store.reconnectStatusText)")
        } else {
            parts.append("FGW 未连接")
        }
        if let ver = store.diagnostics.versionUpdate {
            let verLabel = ver.targetVersion.isEmpty ? store.diagnostics.clientVersion : ver.targetVersion
            parts.append("版本状态：\(verLabel)\(ver.hasUpdate ? "（有更新）" : "（最新）")")
        }
        summaryLabel.stringValue = parts.joined(separator: "  ·  ")

        if let cfg = store.diagnostics.dynamicConfig {
            let lines = cfg.nodes.map { "\($0.type?.displayName ?? "Type(\($0.serverType))")  \($0.ip):\($0.port)  [\($0.areaLabel)]" }
            nodesTextView.string = lines.joined(separator: "\n")
        } else {
            nodesTextView.string = "尚未拉取节点列表，请点击上方「刷新动态节点」"
        }

        let combined = store.diagnostics.probeLog + [""] + store.context.recentPushLog
        logTextView.string = combined.joined(separator: "\n")

        rebuildRPCHistoryPopup()
        updateKataGoStatusBadge()
    }

    private func rebuildRPCHistoryPopup() {
        rpcHistoryPopup.removeAllItems()
        if store.diagnostics.rpcDebugHistory.isEmpty {
            rpcHistoryPopup.addItem(withTitle: "暂无已发送记录")
            rpcHistoryPopup.isEnabled = false
            return
        }
        rpcHistoryPopup.isEnabled = true
        rpcHistoryPopup.addItem(withTitle: "选择历史请求回放 (\(store.diagnostics.rpcDebugHistory.count))…")
        for entry in store.diagnostics.rpcDebugHistory {
            let mark = entry.succeeded ? "✓" : "✗"
            let t = timeFormatter.string(from: entry.timestamp)
            rpcHistoryPopup.addItem(withTitle: "\(mark) [\(t)] \(entry.serverType):\(entry.messageID) (\(Int(entry.latencyMs))ms)")
        }
    }

    // MARK: - KataGo Config Helpers

    private func loadKataGoFieldsFromStore() {
        applyKataGoConfigToFields(store.context.localKataGoConfig)
        updateKataGoStatusBadge()
    }

    private func applyKataGoConfigToFields(_ cfg: LocalKataGoConfig) {
        kataBinaryField.stringValue = cfg.binaryPath
        kataModelField.stringValue = cfg.modelPath
        kataHumanModelField.stringValue = cfg.humanModelPath

        // Discovered models dropdown
        discoveredKataModels = store.settings.discoveredLocalKataGoModels().filter { !$0.isHumanSLModel }
        kataDiscoveredModelPopup.removeAllItems()
        if discoveredKataModels.isEmpty {
            kataDiscoveredModelPopup.addItem(withTitle: "未在常见目录发现权重（可手动浏览选择）")
        } else {
            kataDiscoveredModelPopup.addItem(withTitle: "从本机已发现的 \(discoveredKataModels.count) 个权重中快速切换…")
            var matched = 0
            for (idx, m) in discoveredKataModels.enumerated() {
                kataDiscoveredModelPopup.addItem(withTitle: m.displayTitle)
                if m.path == cfg.modelPath {
                    matched = idx + 1
                }
            }
            kataDiscoveredModelPopup.selectItem(at: matched)
        }

        if let hpIdx = KataGoHumanSLProfilePreset.allCases.firstIndex(where: { $0.rawValue == cfg.humanSLProfile }) {
            kataHumanProfilePopup.selectItem(at: hpIdx)
        } else {
            kataHumanProfilePopup.selectItem(at: 0)
        }

        if let pIdx = KataGoPerformancePreset.allCases.firstIndex(of: cfg.preset) {
            kataPresetSegment.selectedSegment = pIdx
        }
        if let bIdx = KataGoComputeBackendMode.allCases.firstIndex(of: cfg.computeBackend) {
            kataBackendPopup.selectItem(at: bIdx)
        }
        kataAnalysisThreadsField.stringValue = "\(cfg.numAnalysisThreads)"
        kataSearchThreadsField.stringValue = "\(cfg.numSearchThreads)"
        kataBatchSizeField.stringValue = "\(cfg.nnMaxBatchSize)"
        kataCachePowerField.stringValue = "\(cfg.nnCacheSizePowerOfTwo)"
        kataEvalCacheCheck.state = cfg.useEvalCache ? .on : .off
        kataDiskCacheCheck.state = store.context.diskAnalysisCacheEnabled ? .on : .off
        if let stats = store.settings.kataGoDiskCacheStats {
            let mb = Double(stats.totalBytes) / (1024.0 * 1024.0)
            kataDiskCacheLabel.stringValue = String(format: "%d条 · %.2fMB", stats.fileCount, mb)
            kataClearDiskCacheBtn.isEnabled = stats.fileCount > 0
        } else {
            kataDiskCacheLabel.stringValue = "磁盘缓存：—"
            kataClearDiskCacheBtn.isEnabled = true
        }

        var envNotes: [String] = []
        if let rep = store.settings.kataGoEnvReport {
            envNotes.append(rep.summaryText)
            if let warn = rep.compatibilityWarning { envNotes.append("⚠ \(warn)") }
        }
        if let bench = store.settings.kataGoBenchmarkResult {
            envNotes.append("基准：\(bench.summaryText)")
        }
        kataEnvSummaryLabel.stringValue = envNotes.joined(separator: "\n")
        kataEnvSummaryLabel.isHidden = envNotes.isEmpty
        kataEnvProbeBtn.title = store.settings.isProbingKataGoEnv ? "探测中…" : "环境探测"
        kataEnvProbeBtn.isEnabled = !store.settings.isProbingKataGoEnv && cfg.isBinaryAvailable
        kataBenchmarkBtn.title = store.settings.isRunningKataGoBenchmark ? "调优中…" : "线程调优"
        kataBenchmarkBtn.isEnabled = !store.settings.isRunningKataGoBenchmark && cfg.isReadyForAnalysis

        kataAutoVisitsField.stringValue = "\(cfg.autoStepMaxVisits)"
        kataVisitsField.stringValue = "\(cfg.maxVisits)"
        kataScanVisitsField.stringValue = "\(cfg.fullScanMaxVisits)"
        if let sIdx = KataGoFullScanStrideMode.allCases.firstIndex(of: cfg.fullScanStrideMode) {
            kataScanStridePopup.selectItem(at: sIdx)
        }
        kataMaxTimeField.stringValue = cfg.maxTimeSeconds > 0 ? String(format: "%.1f", cfg.maxTimeSeconds) : "0"
        kataWideRootNoiseField.stringValue = String(format: "%.2f", cfg.wideRootNoise)
        kataStreamIntervalField.stringValue = cfg.streamingReportIntervalSeconds > 0
            ? String(format: "%.2f", cfg.streamingReportIntervalSeconds)
            : "0"
        kataPonderVisitsField.stringValue = "\(cfg.ponderMaxVisits)"
        kataPDAField.stringValue = String(format: "%.1f", cfg.playoutDoublingAdvantage)
        kataIncludePolicyCheck.state = cfg.includePolicyInAnalysis ? .on : .off

        if let rIdx = KataGoRuleSet.allCases.firstIndex(where: { $0.rawValue == cfg.rules.lowercased() }) {
            kataRulesPopup.selectItem(at: rIdx)
        }
        kataAutoSyncKomiCheck.state = cfg.autoSyncKomiWithRules ? .on : .off
        kataDefaultKomiField.stringValue = String(format: "%.1f", cfg.defaultKomi)
        kataConservativePassCheck.state = cfg.conservativePass ? .on : .off
        kataPreventCleanupCheck.state = cfg.preventCleanupPhase ? .on : .off
        kataMaxCandidatesField.stringValue = "\(cfg.maxCandidateCount)"
        kataMinVisitRatioField.stringValue = String(format: "%.3f", cfg.minCandidateVisitRatio)
        kataPVLenField.stringValue = "\(cfg.pvMaxLength)"
        kataOwnershipThresholdField.stringValue = String(format: "%.2f", cfg.ownershipThreshold)

        kataSingleEngineCheck.state = cfg.useSingleEngineForPlay ? .on : .off
        kataGTPVisitsField.stringValue = "\(cfg.gtpMaxVisits)"
        kataGTPTimeField.stringValue = cfg.gtpMaxTimeSeconds > 0 ? String(format: "%.1f", cfg.gtpMaxTimeSeconds) : "0"
        if let hIdx = kataHandicapChoices.firstIndex(where: { $0.0 == cfg.gtpHandicapStones }) {
            kataHandicapPopup.selectItem(at: hIdx)
        } else {
            kataHandicapPopup.selectItem(at: 0)
        }
        kataMoveDelayField.stringValue = String(format: "%.2f", cfg.gtpMoveDelaySeconds)
        kataAllowResignCheck.state = cfg.gtpAllowResignation ? .on : .off
        kataResignThresholdField.stringValue = String(format: "%.1f", cfg.gtpResignThresholdPercent)

        kataUseExternalCfgCheck.state = cfg.useExternalConfigFiles ? .on : .off
        kataAnalysisCfgField.stringValue = cfg.analysisConfigPath
        kataGTPCfgField.stringValue = cfg.gtpConfigPath
        kataCustomOverrideField.stringValue = cfg.customOverrideConfig
        updateExternalCfgFieldEnablement()
    }

    private func updateExternalCfgFieldEnablement() {
        let enabled = (kataUseExternalCfgCheck.state == .on)
        kataAnalysisCfgField.isEnabled = enabled
        kataGTPCfgField.isEnabled = enabled
    }

    private func collectKataGoConfigFromFields() -> LocalKataGoConfig {
        var cfg = store.context.localKataGoConfig

        func intVal(_ field: NSTextField, fallback: Int, range: ClosedRange<Int>) -> Int {
            let v = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
            return min(range.upperBound, max(range.lowerBound, v))
        }

        func doubleVal(_ field: NSTextField, fallback: Double, range: ClosedRange<Double>) -> Double {
            let v = Double(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
            return min(range.upperBound, max(range.lowerBound, v))
        }

        cfg.binaryPath = kataBinaryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.modelPath = kataModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.humanModelPath = kataHumanModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        let hpAll = KataGoHumanSLProfilePreset.allCases
        let hpIdx = kataHumanProfilePopup.indexOfSelectedItem
        if hpIdx >= 0, hpIdx < hpAll.count {
            cfg.humanSLProfile = hpAll[hpIdx].rawValue
        }

        let pAll = KataGoPerformancePreset.allCases
        let pIdx = kataPresetSegment.selectedSegment
        if pIdx >= 0, pIdx < pAll.count {
            cfg.preset = pAll[pIdx]
        }

        let bAll = KataGoComputeBackendMode.allCases
        let bIdx = kataBackendPopup.indexOfSelectedItem
        if bIdx >= 0, bIdx < bAll.count {
            cfg.computeBackend = bAll[bIdx]
        }

        cfg.numAnalysisThreads = intVal(kataAnalysisThreadsField, fallback: 2, range: 1...16)
        cfg.numSearchThreads = intVal(kataSearchThreadsField, fallback: 6, range: 1...64)
        cfg.nnMaxBatchSize = intVal(kataBatchSizeField, fallback: 16, range: 1...256)
        cfg.nnCacheSizePowerOfTwo = intVal(kataCachePowerField, fallback: 20, range: 14...25)
        cfg.useEvalCache = (kataEvalCacheCheck.state == .on)

        cfg.autoStepMaxVisits = intVal(kataAutoVisitsField, fallback: 100, range: 10...5_000)
        cfg.maxVisits = intVal(kataVisitsField, fallback: 300, range: 10...20_000)
        cfg.fullScanMaxVisits = intVal(kataScanVisitsField, fallback: 60, range: 10...5_000)

        let sAll = KataGoFullScanStrideMode.allCases
        let sIdx = kataScanStridePopup.indexOfSelectedItem
        if sIdx >= 0, sIdx < sAll.count {
            cfg.fullScanStrideMode = sAll[sIdx]
        }
        cfg.maxTimeSeconds = doubleVal(kataMaxTimeField, fallback: 0, range: 0...300)
        cfg.wideRootNoise = doubleVal(kataWideRootNoiseField, fallback: 0.04, range: 0...0.50)
        cfg.streamingReportIntervalSeconds = doubleVal(kataStreamIntervalField, fallback: 0.25, range: 0...5.0)
        cfg.ponderMaxVisits = intVal(kataPonderVisitsField, fallback: 5000, range: 200...50_000)
        cfg.playoutDoublingAdvantage = doubleVal(kataPDAField, fallback: 0.0, range: -3.0...3.0)
        cfg.includePolicyInAnalysis = (kataIncludePolicyCheck.state == .on)

        let rAll = KataGoRuleSet.allCases
        let rIdx = kataRulesPopup.indexOfSelectedItem
        if rIdx >= 0, rIdx < rAll.count {
            cfg.rules = rAll[rIdx].rawValue
        }
        cfg.autoSyncKomiWithRules = (kataAutoSyncKomiCheck.state == .on)
        cfg.defaultKomi = doubleVal(kataDefaultKomiField, fallback: 7.5, range: -50...50)
        cfg.conservativePass = (kataConservativePassCheck.state == .on)
        cfg.preventCleanupPhase = (kataPreventCleanupCheck.state == .on)

        cfg.maxCandidateCount = intVal(kataMaxCandidatesField, fallback: 6, range: 1...15)
        cfg.minCandidateVisitRatio = doubleVal(kataMinVisitRatioField, fallback: 0.015, range: 0...0.25)
        cfg.pvMaxLength = intVal(kataPVLenField, fallback: 10, range: 2...30)
        cfg.ownershipThreshold = doubleVal(kataOwnershipThresholdField, fallback: 0.55, range: 0.15...0.95)

        cfg.useSingleEngineForPlay = (kataSingleEngineCheck.state == .on)
        cfg.gtpMaxVisits = intVal(kataGTPVisitsField, fallback: 160, range: 10...10_000)
        cfg.gtpMaxTimeSeconds = doubleVal(kataGTPTimeField, fallback: 0, range: 0...300)
        let hIdx = kataHandicapPopup.indexOfSelectedItem
        if hIdx >= 0, hIdx < kataHandicapChoices.count {
            cfg.gtpHandicapStones = kataHandicapChoices[hIdx].0
        }
        cfg.gtpMoveDelaySeconds = doubleVal(kataMoveDelayField, fallback: 0.25, range: 0...5.0)
        cfg.gtpAllowResignation = (kataAllowResignCheck.state == .on)
        cfg.gtpResignThresholdPercent = doubleVal(kataResignThresholdField, fallback: 5.0, range: 1.0...25.0)

        cfg.useExternalConfigFiles = (kataUseExternalCfgCheck.state == .on)
        cfg.analysisConfigPath = kataAnalysisCfgField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.gtpConfigPath = kataGTPCfgField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.customOverrideConfig = kataCustomOverrideField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return cfg
    }

    private func updateKataGoStatusBadge() {
        runtimeBadgeTask?.cancel()
        let cfg = store.context.localKataGoConfig
        if !cfg.isBinaryAvailable {
            kataStatusPill.configure(text: "未找到 katago", color: StudioTheme.vermilion)
            kataStopBtn.isEnabled = false
            return
        }
        if !cfg.isReadyForAnalysis {
            kataStatusPill.configure(text: "缺少权重文件", color: StudioTheme.amber)
            kataStopBtn.isEnabled = false
            return
        }
        runtimeBadgeTask = Task { [weak self] in
            guard let self else { return }
            let st = await self.store.settings.fetchLocalKataGoRuntimeStatus()
            guard !Task.isCancelled else { return }
            let color = st.anyProcessRunning ? StudioTheme.jade : StudioTheme.indigo
            self.kataStatusPill.configure(text: st.summaryBadgeText, color: color)
            self.kataStopBtn.isEnabled = st.anyProcessRunning
            self.kataClearCacheBtn.isEnabled = st.analysisRunning
        }
    }

    // MARK: - Actions (Nodes, Stability, RPC, KataGo, Logs)

    @objc private func refreshCfg() {
        Task { await store.diagnostics.refreshDiagnosticsConfig() }
    }

    @objc private func runProbe() {
        Task { await store.diagnostics.runTCPProbe() }
    }

    @objc private func toggleAutoReconnect() {
        store.setAutoReconnectEnabled(autoReconnectCheck.state == .on)
    }

    @objc private func renewSessionNow() {
        Task { await store.triggerSessionTokenRenewal(silent: false) }
    }

    @objc private func manualReconnectNow() {
        Task { await store.triggerManualReconnect() }
    }

    @objc private func presetSelected() {
        let idx = presetPopup.indexOfSelectedItem
        guard idx > 0, idx < rpcPresets.count else { return }
        let preset = rpcPresets[idx]
        serverTypeField.stringValue = "\(preset.serverType)"
        serverIDField.stringValue = "\(preset.serverID)"
        msgIDField.stringValue = "\(preset.messageID)"
        if preset.needsUIDField1 {
            fillCurrentUIDHex()
        } else {
            bodyHexField.stringValue = preset.fixedBodyHex
        }
    }

    @objc private func historyItemSelected() {
        let idx = rpcHistoryPopup.indexOfSelectedItem - 1
        guard idx >= 0, idx < store.diagnostics.rpcDebugHistory.count else { return }
        let entry = store.diagnostics.rpcDebugHistory[idx]
        presetPopup.selectItem(at: 0)
        serverTypeField.stringValue = "\(entry.serverType)"
        serverIDField.stringValue = "\(entry.serverID)"
        msgIDField.stringValue = "\(entry.messageID)"
        bodyHexField.stringValue = entry.bodyHex
        rpcStatusLabel.stringValue = "已载入历史请求 \(entry.serverType):\(entry.messageID)，点击「发送 RPC」重新执行"
    }

    @objc private func fillCurrentUIDHex() {
        guard store.context.myUID > 0 else {
            rpcStatusLabel.stringValue = "当前未登录，无法自动填入 UID"
            return
        }
        var w = ProtobufWriter()
        w.writeInt64Field(fieldNumber: 1, value: store.context.myUID)
        bodyHexField.stringValue = ProtobufInspector.dataToHex(w.data)
    }

    @objc private func clearBodyHex() {
        bodyHexField.stringValue = ""
    }

    @objc private func sendRawRPC() {
        guard let svrType = UInt32(serverTypeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              let msgID = Int32(msgIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            rpcStatusLabel.stringValue = "请输入有效的整数 ServerType 和 MsgID"
            return
        }
        let svrID = UInt32(serverIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let timeout = Double(timeoutField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 6.0
        let hex = bodyHexField.stringValue

        sendRPCBtn.isEnabled = false
        rpcStatusLabel.stringValue = "正在发送 \(svrType)/\(svrID) : \(msgID) …"
        Task { [weak self] in
            guard let self else { return }
            let result = await self.store.diagnostics.sendDebugRawRPC(
                serverType: svrType,
                serverID: svrID,
                messageID: msgID,
                bodyHex: hex,
                timeoutSeconds: max(0.5, min(30.0, timeout))
            )
            self.sendRPCBtn.isEnabled = true
            self.rpcStatusLabel.stringValue = result.summary
            self.rpcStatusLabel.textColor = result.succeeded ? StudioTheme.jade : StudioTheme.vermilion
            self.rpcTreeTextView.string = result.decodedTree
            self.rpcRawHexTextView.string = result.rawHex
            self.reloadLiveLog()
        }
    }

    @objc private func copyRPCResult() {
        let combined = "\(rpcStatusLabel.stringValue)\n\n--- Decoded Protobuf ---\n\(rpcTreeTextView.string)\n\n--- Raw Hex ---\n\(rpcRawHexTextView.string)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(combined, forType: .string)
    }

    @objc private func autoDiscoverKataGo() {
        kataOutputTextView.string = "正在后台扫描本机 KataGo 可执行文件与神经网络权重…"
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.autoDetectLocalKataGoConfig()
            self.loadKataGoFieldsFromStore()
            let cfg = self.store.context.localKataGoConfig
            let discoveredList = self.store.settings.discoveredLocalKataGoModels().map { "  • \($0.displayTitle) -> \($0.path)" }.joined(separator: "\n")
            self.kataOutputTextView.string = """
            ✓ 自动探测完成：
            Binary      : \(cfg.binaryPath)
            Main Model  : \(cfg.modelPath)
            Human Model : \(cfg.humanModelPath.isEmpty ? "(未检测到，可手动指定 b18c384nbt-humanv0.bin.gz)" : cfg.humanModelPath)

            已扫描到的本机权重列表：
            \(discoveredList.isEmpty ? "  (无)" : discoveredList)
            """
        }
    }

    @objc private func saveKataGoConfig() {
        let cfg = collectKataGoConfigFromFields()
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.updateLocalKataGoConfig(cfg)
            self.loadKataGoFieldsFromStore()
        }
    }

    @objc private func discoveredModelSelected() {
        let idx = kataDiscoveredModelPopup.indexOfSelectedItem - 1
        guard idx >= 0, idx < discoveredKataModels.count else { return }
        kataModelField.stringValue = discoveredKataModels[idx].path
    }

    @objc private func kataPresetSegmentChanged() {
        let idx = kataPresetSegment.selectedSegment
        let all = KataGoPerformancePreset.allCases
        guard idx >= 0, idx < all.count else { return }
        let preset = all[idx]
        guard preset != .custom else { return }
        let draft = collectKataGoConfigFromFields().applyingPreset(preset)
        applyKataGoConfigToFields(draft)
    }

    @objc private func kataRulesSelectionChanged() {
        guard kataAutoSyncKomiCheck.state == .on else { return }
        let all = KataGoRuleSet.allCases
        let idx = kataRulesPopup.indexOfSelectedItem
        guard idx >= 0, idx < all.count else { return }
        kataDefaultKomiField.stringValue = String(format: "%.1f", all[idx].recommendedKomi)
    }

    @objc private func kataExternalCfgCheckboxChanged() {
        updateExternalCfgFieldEnablement()
    }

    @objc private func stopKataGoProcesses() {
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.stopLocalKataGoEngines()
            self.updateKataGoStatusBadge()
            self.kataOutputTextView.string = "✓ 已终止后台 KataGo Analysis / GTP 子进程并释放神经网络统一内存。"
        }
    }

    @objc private func clearKataGoEvalCacheAction() {
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.clearLocalKataGoEvalCache()
            self.kataOutputTextView.string = "✓ 已向 KataGo Analysis 发送 clear_cache 指令清空评估缓存。"
        }
    }

    @objc private func toggleKataDiskCacheAction() {
        store.settings.setDiskAnalysisCacheEnabled(kataDiskCacheCheck.state == .on)
    }

    @objc private func clearKataDiskCacheAction() {
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.clearKataGoDiskCache()
            self.loadKataGoFieldsFromStore()
            self.kataOutputTextView.string = "✓ 已清空本地磁盘持久化分析缓存。"
        }
    }

    @objc private func probeKataGoEnvironmentAction() {
        let cfg = collectKataGoConfigFromFields()
        kataOutputTextView.string = "正在运行 `katago version` 探测引擎版本、编译后端与 HumanSL / Eigen / Metal 兼容性…"
        Task { [weak self] in
            guard let self else { return }
            if cfg != self.store.context.localKataGoConfig {
                await self.store.settings.updateLocalKataGoConfig(cfg, silentToast: true)
            }
            await self.store.settings.probeLocalKataGoEnvironment()
            await self.store.settings.refreshKataGoDiskCacheStats()
            self.loadKataGoFieldsFromStore()
            if let rep = self.store.settings.kataGoEnvReport {
                let warnLine = rep.compatibilityWarning.map { "\n⚠ 兼容性警告：\($0)" } ?? "\n✓ 引擎版本与当前配置完全兼容"
                self.kataOutputTextView.string = """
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
                self.kataOutputTextView.string = "✗ \(reason)"
            }
        }
    }

    @objc private func runKataGoBenchmarkAction() {
        let cfg = collectKataGoConfigFromFields()
        kataOutputTextView.string = "正在执行 `katago benchmark` 自动搜索最优 MCTS 线程数（约需 15~35 秒，界面保持流畅可用）…"
        Task { [weak self] in
            guard let self else { return }
            if cfg != self.store.context.localKataGoConfig {
                await self.store.settings.updateLocalKataGoConfig(cfg, silentToast: true)
            }
            await self.store.settings.runLocalKataGoBenchmark(autoApplyRecommendedThreads: true)
            self.loadKataGoFieldsFromStore()
            if let bench = self.store.settings.kataGoBenchmarkResult {
                let appliedNote = bench.recommendedSearchThreads.map {
                    "已自动将 MCTS 搜索线程更新为 \($0) 并保存配置。"
                } ?? "未解析出推荐线程数，保留当前线程配置。"
                self.kataOutputTextView.string = """
                === KataGo 自动线程基准调优完成 ===
                \(bench.summaryText)
                \(appliedNote)

                --- Benchmark 原始输出 ---
                \(bench.rawOutput)
                """
            } else {
                self.kataOutputTextView.string = "✗ 线程基准调优未能返回结果（请检查 katago 二进制与主权重路径是否正确）。"
            }
        }
    }

    @objc private func previewGeneratedKataGoCfg() {
        let draft = collectKataGoConfigFromFields()
        let overrides = draft.parsedCustomOverrideItems()
        let overrideDesc = overrides.isEmpty ? "(无)" : overrides.joined(separator: ", ")
        kataOutputTextView.string = """
        === 自动生成的 Analysis 配置 (analysis_managed.cfg) ===
        \(draft.generateAnalysisConfigText())
        === 自动生成的 GTP 对弈配置 (gtp_managed.cfg) ===
        \(draft.generateGTPConfigText())
        === 附加 CLI -override-config ===
        \(overrideDesc)
        """
    }

    @objc private func pickKataBinary() {
        let panel = NSOpenPanel()
        panel.title = "选择 katago 可执行文件"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            kataBinaryField.stringValue = url.path
        }
    }

    @objc private func pickKataModel() {
        let panel = NSOpenPanel()
        panel.title = "选择 KataGo 神经网络主权重 (.bin.gz / .txt.gz)"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/share/katago")
        if panel.runModal() == .OK, let url = panel.url {
            kataModelField.stringValue = url.path
        }
    }

    @objc private func pickKataHumanModel() {
        let panel = NSOpenPanel()
        panel.title = "选择 KataGo Human SL 拟人权重 (例如 b18c384nbt-humanv0.bin.gz)"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/share/katago")
        if panel.runModal() == .OK, let url = panel.url {
            kataHumanModelField.stringValue = url.path
        }
    }

    @objc private func clearKataHumanModel() {
        kataHumanModelField.stringValue = ""
        kataHumanProfilePopup.selectItem(at: 0)
    }

    @objc private func pickKataAnalysisCfg() {
        let panel = NSOpenPanel()
        panel.title = "选择外部 KataGo Analysis .cfg 配置文件"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/share/katago/configs")
        if panel.runModal() == .OK, let url = panel.url {
            kataAnalysisCfgField.stringValue = url.path
            kataUseExternalCfgCheck.state = .on
            updateExternalCfgFieldEnablement()
        }
    }

    @objc private func pickKataGTPCfg() {
        let panel = NSOpenPanel()
        panel.title = "选择外部 KataGo GTP .cfg 配置文件"
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/share/katago/configs")
        if panel.runModal() == .OK, let url = panel.url {
            kataGTPCfgField.stringValue = url.path
            kataUseExternalCfgCheck.state = .on
            updateExternalCfgFieldEnablement()
        }
    }

    @objc private func runKataGoSelfTest() {
        let cfg = collectKataGoConfigFromFields()
        let benchVisits = DiagnosticsStore.selfTestVisits(for: cfg)
        kataSelfTestBtn.isEnabled = false
        kataOutputTextView.string = "正在应用配置并测试 19×19 盘面 (\(benchVisits) visits · \(cfg.computeBackend.displayName))…"
        Task { [weak self] in
            guard let self else { return }
            await self.store.settings.updateLocalKataGoConfig(cfg)
            self.loadKataGoFieldsFromStore()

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

                self.kataOutputTextView.string = """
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
                self.kataOutputTextView.string = """
                ✗ 自检失败：\(error.localizedDescription)

                --- 引擎进程输出 (stderr) ---
                \(stderrLines.joined(separator: "\n"))
                """
            }
            self.kataSelfTestBtn.isEnabled = true
            self.updateKataGoStatusBadge()
        }
    }

    @objc private func reloadLiveLog() {
        let url = store.diagnostics.logFileURL
        let filterIdx = logFilterSegment.selectedSegment
        let keyword: String?
        switch filterIdx {
        case 1: keyword = "[FGW.TX]"
        case 2: keyword = "[FGW.RX]"
        case 3: keyword = "[FGW.PUSH]"
        case 4: keyword = "[FGW.OP_ERR]"
        case 5: keyword = "[FGW.TIMEOUT]"
        case 6: keyword = "[HTTP."
        case 7: keyword = "[KATAGO."
        default: keyword = nil
        }

        logLoadTask?.cancel()
        logLoadTask = Task { [weak self] in
            let text = await DiagnosticsStore.readLogTail(at: url, matching: keyword)
            guard let self, !Task.isCancelled else { return }
            if let text {
                self.liveLogTextView.string = text.isEmpty
                    ? "（最近 400 行中无匹配「\(keyword ?? "全部")」的日志条目）"
                    : text
            } else {
                self.liveLogTextView.string = "（日志文件尚未创建或无法读取：\(url.path)）"
            }
            self.liveLogTextView.scrollToEndOfDocument(nil)
        }
    }

    @objc private func toggleAutoRefreshLog() {
        logRefreshTask?.cancel()
        logRefreshTask = nil
        if autoRefreshCheck.state == .on {
            logRefreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard let self, !Task.isCancelled else { break }
                    if self.window?.isVisible == true {
                        self.reloadLiveLog()
                    }
                }
            }
        }
    }

    @objc private func revealLogInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([store.diagnostics.logFileURL])
    }

    @objc private func copyFilteredLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(liveLogTextView.string, forType: .string)
    }
}

// MARK: - Packet Sniffer NSTableView Delegate & DataSource

extension DiagnosticsWindowController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        filteredPackets.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < filteredPackets.count, let id = tableColumn?.identifier.rawValue else { return nil }
        let pkt = filteredPackets[row]

        let text: String
        var color: NSColor = StudioTheme.primaryText
        switch id {
        case "id":
            text = "\(pkt.id)"
            color = StudioTheme.secondaryText
        case "time":
            text = timeFormatter.string(from: pkt.timestamp)
            color = StudioTheme.secondaryText
        case "dir":
            text = pkt.direction.rawValue
            switch pkt.direction {
            case .tx: color = StudioTheme.indigo
            case .rxRPC: color = StudioTheme.jade
            case .rxPush: color = StudioTheme.amber
            case .rxOpError: color = StudioTheme.vermilion
            @unknown default: color = StudioTheme.secondaryText
            }
        case "svr":
            text = "\(pkt.serviceName) (\(pkt.serverType))"
        case "msg":
            text = "\(pkt.messageID)"
        case "len":
            text = "\(pkt.body.count) B"
            color = StudioTheme.secondaryText
        default:
            let rttPart = pkt.latencyMs.map { String(format: "%.1f ms", $0) } ?? ""
            text = [rttPart, pkt.note].filter { !$0.isEmpty }.joined(separator: " · ")
            color = pkt.direction == .rxOpError ? StudioTheme.vermilion : StudioTheme.secondaryText
        }

        let lbl = UIFactory.label(text, size: 11, weight: id == "dir" ? .semibold : .regular, color: color, monospacedDigits: true)
        return lbl
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = snifferTable.selectedRow
        guard row >= 0, row < filteredPackets.count else {
            snifferReplayBtn.isEnabled = false
            return
        }
        let pkt = filteredPackets[row]
        snifferReplayBtn.isEnabled = (pkt.direction == .tx)
        let rttInfo = pkt.latencyMs.map { String(format: " · RTT %.1fms", $0) } ?? ""
        snifferDetailMetaLabel.stringValue = "报文 #\(pkt.id) [\(pkt.direction.rawValue)]  \(pkt.serviceName) (\(pkt.serverType)/\(pkt.serverID))  MsgID=\(pkt.messageID)  \(pkt.body.count) bytes\(rttInfo)"

        if pkt.note.contains("redacted") {
            snifferDetailTextView.string = "（敏感鉴权载荷已自动脱敏：\(pkt.note)）"
        } else {
            snifferDetailTextView.string = """
            --- Protobuf Wire Tree ---
            \(pkt.decodedTree)

            --- Raw Hex (\(pkt.body.count) bytes) ---
            \(pkt.rawHex)
            """
        }
    }
}
