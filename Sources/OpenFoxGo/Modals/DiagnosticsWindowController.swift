import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import YehuGoKit

/// Top-level tabs shown in the developer & power-user Diagnostics window (`⌘D` / `⌘P`).
enum DiagnosticsTab: Int, CaseIterable {
    case nodes = 0
    case sniffer = 1
    case rpc = 2
    case logs = 3
}

/// Developer & power-user engineering workbench (`⌘D` / `⌘P`).
/// - Tab 0: 节点与连接稳定性 (Dynamic nodes, TCP probe, auto-reconnect, `20001:3` session renewal)
/// - Tab 1: FGW 实时抓包监视器 (Live TX/RX/PUSH/OP_ERR packet sniffer, Protobuf tree inspector, JSON export, 1-click replay)
/// - Tab 2: 通用 FGW RPC 调试台 (Presets, custom Hex sender, recursive wire tree, RPC history replay)
/// - Tab 3: 实时日志 (`~/Library/Logs/YehuGoKit/yehugokit.log`)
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

    // MARK: - Tab 3: Live Log Viewer
    private let logFilterSegment = NSSegmentedControl(labels: ["全部", "TX", "RX", "PUSH", "OP_ERR", "TIMEOUT", "HTTP", "KATAGO"], trackingMode: .selectOne, target: nil, action: nil)
    private let autoRefreshCheck = NSButton(checkboxWithTitle: "自动刷新 (2s)", target: nil, action: nil)
    private let logPathLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText)
    private let liveLogTextView = NSTextView()
    private var logRefreshTask: Task<Void, Never>?
    private var logLoadTask: Task<Void, Never>?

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
        win.title = "工程诊断与 FGW 抓包监视器"
        win.minSize = NSSize(width: 780, height: 540)
        win.center()
        super.init(window: win)
        setupUI()
        bindStore()
        startPacketTraceSubscription()
        render()
        reloadLiveLog()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        logRefreshTask?.cancel()
        logLoadTask?.cancel()
        packetStreamTask?.cancel()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        render()
    }

    func selectTab(index: Int) {
        guard index >= 0, index < tabView.numberOfTabViewItems else { return }
        tabView.selectTabViewItem(at: index)
        if index == DiagnosticsTab.logs.rawValue {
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

        let logTab = NSTabViewItem(identifier: "logs")
        logTab.label = "实时日志"
        logTab.view = buildLiveLogTab()

        tabView.addTabViewItem(nodesTab)
        tabView.addTabViewItem(snifferTab)
        tabView.addTabViewItem(rpcTab)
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

    // MARK: - Tab 3: Live Log Viewer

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
        selectTab(index: DiagnosticsTab.rpc.rawValue)
    }

    // MARK: - Store Binding & Rendering

    private func bindStore() {
        store.didChange
            .filter { $0 == .diagnostics || $0 == .auth || $0 == .settings }
            .sink { [weak self] _ in
                guard let self, self.window?.isVisible == true else { return }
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

    // MARK: - Actions (Nodes, Stability, RPC, Logs)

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
