import AppKit
import Combine
import Foundation
import YehuGoKit

/// Workspace 1: 对弈与观战 (Board-first live gameplay, matchmaking, spectating, local sandbox,
/// real-time Remote + Local per-move positional analysis, room chat & spectators).
@MainActor
final class PlayViewController: NSViewController {
    private let store: AppStore
    private let onOpenLogin: () -> Void
    private let onOpenChallengeSheet: () -> Void
    private var cancellables = Set<AnyCancellable>()
    private var isUpdatingMoveTableSelection = false
    private var isUpdatingRoomsTableSelection = false

    // Board and right inspector
    private let stageStatusPill = PillBadge(text: "本地摆棋", color: StudioTheme.amber)
    private let stageHeadline = UIFactory.label("", size: 12, color: StudioTheme.secondaryText)
    private let clockBar = PlayerClockBarView()
    private let boardView = GoBoardCanvasView()

    // Dual-Engine Live Positional Analysis Card (hosted inside right "局势" inspector, collapsible)
    private static let dualAnalysisCollapsedKey = "openfoxgo.play.dualAnalysisCollapsed"
    private let dualAnalysisCard = CardView()
    private let dualAnalysisCollapseBtn = UIFactory.button(title: "收起", symbol: "chevron.down", controlSize: .mini)
    private let analysisStatusLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText)
    private let dualAnalysisBodyStack = UIFactory.vStack(spacing: 6, alignment: .leading)
    private var isDualAnalysisCollapsed = UserDefaults.standard.bool(forKey: PlayViewController.dualAnalysisCollapsedKey)
    private let autoAnalyzeCheck = NSButton(checkboxWithTitle: "自动", target: nil, action: nil)
    private let localAnalyzeCheck = NSButton(checkboxWithTitle: "本地", target: nil, action: nil)
    private let remoteAnalyzeCheck = NSButton(checkboxWithTitle: "云端", target: nil, action: nil)
    private let overlayPopup = NSPopUpButton()
    private let kataQuickConfigBtn = UIFactory.button(title: "引擎", symbol: "gearshape", controlSize: .mini, tint: StudioTheme.jade)
    private var activeQuickConfigPopover: NSPopover?
    private let inspectBackToLiveBtn = UIFactory.button(title: "回当前手", symbol: "arrow.uturn.right", controlSize: .mini)
    private let ponderToggleBtn = UIFactory.button(title: "深算", symbol: "infinity", controlSize: .mini, tint: StudioTheme.jade)
    private let regionSelectBtn = UIFactory.button(title: "框选", symbol: "rectangle.dashed", controlSize: .mini, tint: StudioTheme.indigo)
    private let layersMenuBtn = UIFactory.button(title: "图层", symbol: "square.3.layers.3d", controlSize: .mini)
    private var liveLocalKataBtn: NSButton!

    // Inline confirmation banner (active game lock / match confirm / undo / scoring / draw / rematch)
    private let promptCard = CardView()
    private let promptLabel = UIFactory.label("", size: 12, weight: .semibold, lines: 2)
    private let promptAcceptBtn = UIFactory.button(title: "同意", prominent: true, controlSize: .small)
    private let promptDeclineBtn = UIFactory.button(title: "拒绝", controlSize: .small)
    private enum PromptKind {
        case activeGameLock, matchConfirm, ruleConfirm, autoInviteMakeRule
        case undo, scoring, draw, admitWin, rematch, capitalMulti
    }
    private var activePromptKind: PromptKind?

    // Board preferences
    private let showMoveNumsCheck = NSButton(checkboxWithTitle: "显示手数", target: nil, action: nil)
    private let confirmMoveCheck = NSButton(checkboxWithTitle: "落子确认", target: nil, action: nil)

    // Fixed-height bottom action slot (swapped based on mode / move-confirm so boardView never shifts)
    private let actionBarSlot = NSView()
    private let sandboxBar = UIFactory.vStack(spacing: 6)
    private let liveBar = UIFactory.vStack(spacing: 6)
    private let moveConfirmBar = UIFactory.hStack(spacing: 8, alignment: .centerY)
    private let moveConfirmLabel = UIFactory.label("", size: 12, weight: .semibold, color: StudioTheme.vermilion)
    private let moveConfirmCancelBtn = UIFactory.button(title: "取消", controlSize: .small)
    private let moveConfirmAcceptBtn = UIFactory.button(title: "确认落子", prominent: true, controlSize: .small, tint: StudioTheme.jade)
    private let spectateBar = UIFactory.hStack(spacing: 8)
    private let spectateProgressBar = UIFactory.hStack(spacing: 6, alignment: .centerY)
    private let spectateSlider = NSSlider()
    private let spectateMoveLabel = UIFactory.label("0 / 0", size: 11, weight: .semibold, color: .secondaryLabelColor, monospaced: true)
    private let spectateLiveBtn = UIFactory.button(title: "回到实时", symbol: "dot.radiowaves.left.and.right", prominent: true, controlSize: .small, tint: StudioTheme.amber)
    private var spectateFirstBtn: NSButton!
    private var spectateBack10Btn: NSButton!
    private var spectatePrevBtn: NSButton!
    private var spectateNextBtn: NSButton!
    private var spectateFwd10Btn: NSButton!
    private var spectateLastBtn: NSButton!
    private var isUpdatingSpectateSlider = false
    nonisolated(unsafe) private var boardKeyMonitor: Any?
    private var playerProfilePopover: NSPopover?
    private static let sandboxSizes = [19, 13, 9]
    private let boardSizePopup = NSPopUpButton()
    private let localGTPPopup = NSPopUpButton()
    private var sbUndo: NSButton!
    private var sbPass: NSButton!
    private var sbClear: NSButton!
    private var sbLocalKataBtn: NSButton!
    private var sbFinalScoreBtn: NSButton!
    private var spLocalKataBtn: NSButton!
    private var spRemoteJudgeBtn: NSButton!

    // Live gameplay action buttons (for smart state-based enablement)
    private var livePassBtn: NSButton!
    private var liveUndoBtn: NSButton!
    private var liveScoreBtn: NSButton!
    private var liveDrawBtn: NSButton!
    private var liveJudgeBtn: NSButton!
    private var liveAIJudgeBtn: NSButton!
    private var liveResignBtn: NSButton!
    private var liveRematchBtn: NSButton!
    private var liveToArchiveBtn: NSButton!

    // Right inspector (Segmented: 局势 / 大厅 / 聊天 / 观众)
    private let inspectorSegment = NSSegmentedControl(labels: ["局势", "大厅", "聊天", "观众"], trackingMode: .selectOne, target: nil, action: nil)
    private let analysisPane = NSView()
    private let lobbyPane = NSView()
    private let chatPane = NSView()
    private let spectatorsPane = NSView()

    // Analysis pane (Dual Winrate Curve + Selected Move Detail + Scrollable Per-Move Change Table)
    private let playCurveView = WinRateCurveCanvasView()
    private let stepDetailTitleLabel = UIFactory.label("当前局面双引擎分析", size: 12, weight: .bold)
    private let stepGradePill = PillBadge(text: "待落子", color: StudioTheme.amber)
    private let stepDetailLocalLabel = UIFactory.label("", size: 11, color: StudioTheme.primaryText, monospacedDigits: true, lines: 2)
    private let stepDetailRemoteLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true, lines: 2)
    private let stepCandidatesLabel = UIFactory.label("", size: 11, color: StudioTheme.jade, monospacedDigits: true, lines: 2)
    private let moveStepsTable = NSTableView()
    private let moveStepsEmptyLabel = UIFactory.label("落子后将逐手记录【本地 KataGo + 远端云局势】的胜率与目差变化", size: 11.5, color: StudioTheme.tertiaryText, lines: 2)

    // Matchmaking card inside Lobby pane
    private let fieldPopup = NSPopUpButton()
    private let adjoinCheck = NSButton(checkboxWithTitle: "仅匹配相近段位", target: nil, action: nil)
    private let matchToggleBtn = UIFactory.button(title: "开始自动匹配", symbol: "bolt.fill", prominent: true)
    private let onlineSummaryLabel = UIFactory.label("登录后可查看各棋室实时在线人数", size: 11, color: StudioTheme.secondaryText)

    // Broadcast rooms table inside Lobby pane
    private let roomsTitleLabel = UIFactory.label("实时对局观战", size: 12, weight: .semibold, color: StudioTheme.secondaryText)
    private let roomFilterSegment = NSSegmentedControl(labels: ["推荐", "高段", "热门", "飞刀"], trackingMode: .selectOne, target: nil, action: nil)
    private let roomsTable = NSTableView()
    private let roomsEmptyLabel = UIFactory.label("登录后点击「刷新」加载实时高段观战", size: 12, color: StudioTheme.tertiaryText, lines: 2)

    // Chat pane
    private let chatHeaderLabel = UIFactory.label("房间聊天", size: 11.5, weight: .semibold, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let chatTable = NSTableView()
    private let chatInputField = UIFactory.textField(placeholder: "进入房间后可发送聊天消息…", controlSize: .small)
    private let chatSendBtn = UIFactory.button(title: "发送", prominent: true, controlSize: .small)

    // Spectators pane
    private let spectatorsHeaderLabel = UIFactory.label("房内成员", size: 11.5, weight: .semibold, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let spectatorsTable = NSTableView()

    init(store: AppStore, onOpenLogin: @escaping () -> Void, onOpenChallengeSheet: @escaping () -> Void) {
        self.store = store
        self.onOpenLogin = onOpenLogin
        self.onOpenChallengeSheet = onOpenChallengeSheet
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let monitor = boardKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func loadView() {
        view = NSView()
        GoSoundEngine.shared.warmUp()
        setupLayout()
        installBoardKeyboardNavigation()
        bindStore()
        renderAll()
        roomsTable.reloadData()
        spectatorsTable.reloadData()
    }

    private func installBoardKeyboardNavigation() {
        boardKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let command = BoardNavigation.command(for: event, in: self.view) else { return event }
            return self.store.play.navigatePlay(command) ? nil : event
        }
    }

    private func setupLayout() {
        let root = NSView()
        view.addAutoLayoutSubview(root)
        root.pinEdges(to: view, insets: .init(top: 12, left: 16, bottom: 14, right: 16))

        // Left Stage Container
        let stageCol = NSView()
        stageCol.translatesAutoresizingMaskIntoConstraints = false

        // Top meta row
        showMoveNumsCheck.controlSize = .small
        showMoveNumsCheck.target = self
        showMoveNumsCheck.action = #selector(toggleShowMoveNums)
        showMoveNumsCheck.setContentCompressionResistancePriority(.required, for: .horizontal)
        confirmMoveCheck.controlSize = .small
        confirmMoveCheck.target = self
        confirmMoveCheck.action = #selector(toggleConfirmMove)
        confirmMoveCheck.setContentCompressionResistancePriority(.required, for: .horizontal)
        spectateLiveBtn.target = self
        spectateLiveBtn.action = #selector(doSpectateLast)
        spectateLiveBtn.toolTip = "回到实时（Esc）"
        spectateLiveBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        spectateLiveBtn.isHidden = true
        let statusRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            stageStatusPill, spectateLiveBtn, stageHeadline, UIFactory.spacer(), showMoveNumsCheck, confirmMoveCheck
        ])

        // Prompt card (hidden unless pending confirmation)
        promptCard.cornerRadius = 9
        promptCard.fillColor = StudioTheme.indigo.withAlphaComponent(0.09)
        promptCard.borderColor = StudioTheme.indigo.withAlphaComponent(0.35)
        promptCard.isHidden = true
        promptAcceptBtn.target = self
        promptAcceptBtn.action = #selector(handlePromptAccept)
        promptDeclineBtn.target = self
        promptDeclineBtn.action = #selector(handlePromptDecline)
        let promptRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            promptLabel, UIFactory.spacer(), promptDeclineBtn, promptAcceptBtn
        ])
        promptCard.addAutoLayoutSubview(promptRow)
        promptRow.pinEdges(to: promptCard, insets: .init(top: 8, left: 10, bottom: 8, right: 10))

        // Board
        boardView.onSelectIntersection = { [weak self] x, y in
            self?.store.play.handlePlayBoardClick(x: x, y: y)
        }
        boardView.onSelectAnalysisRegion = { [weak self] crop in
            self?.store.play.setPlayAnalysisRegion(
                AnalysisRegionRect(minX: crop.minX, maxX: crop.maxX, minY: crop.minY, maxY: crop.maxY)
            )
        }
        boardView.onDropSGFURL = { [weak self] url in
            self?.store.archive.importLocalSGFFile(url: url)
        }
        boardView.setContentHuggingPriority(.defaultLow, for: .vertical)
        boardView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        boardView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        boardView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Action Bars hosted in a single fixed-height slot so switching to moveConfirmBar never shifts the board
        buildActionBars()
        actionBarSlot.translatesAutoresizingMaskIntoConstraints = false
        actionBarSlot.setContentHuggingPriority(.required, for: .vertical)
        actionBarSlot.setContentCompressionResistancePriority(.required, for: .vertical)
        for bar in [sandboxBar, liveBar, moveConfirmBar, spectateBar] {
            bar.setClippingResistancePriority(.defaultLow, for: .horizontal)
            actionBarSlot.addAutoLayoutSubview(bar)
            bar.pinEdges(to: actionBarSlot)
        }

        let stageStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            statusRow,
            promptCard,
            boardView,
            spectateProgressBar,
            actionBarSlot,
        ])
        for child in [statusRow, promptCard, boardView, spectateProgressBar, actionBarSlot] {
            child.widthAnchor.constraint(equalTo: stageStack.widthAnchor).isActive = true
        }
        stageCol.addAutoLayoutSubview(stageStack)
        stageStack.pinEdges(to: stageCol)

        // Right Inspector Panel (356pt to comfortably fit dual-engine per-move deltas + lobby)
        let inspectorCard = CardView()
        inspectorCard.cornerRadius = 12
        inspectorCard.translatesAutoresizingMaskIntoConstraints = false
        setupInspector(inside: inspectorCard)

        root.addAutoLayoutSubview(stageCol)
        root.addAutoLayoutSubview(inspectorCard)

        NSLayoutConstraint.activate([
            stageCol.topAnchor.constraint(equalTo: root.topAnchor),
            stageCol.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stageCol.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            inspectorCard.topAnchor.constraint(equalTo: root.topAnchor),
            inspectorCard.leadingAnchor.constraint(equalTo: stageCol.trailingAnchor, constant: 14),
            inspectorCard.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            inspectorCard.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            inspectorCard.widthAnchor.constraint(equalToConstant: 356),
        ])
    }

    private func buildDualAnalysisStrip() {
        dualAnalysisCard.cornerRadius = 9
        dualAnalysisCard.fillColor = StudioTheme.subtleFill

        dualAnalysisCollapseBtn.target = self
        dualAnalysisCollapseBtn.action = #selector(toggleDualAnalysisCollapsed)
        dualAnalysisCollapseBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        inspectBackToLiveBtn.target = self
        inspectBackToLiveBtn.action = #selector(resetInspectedTurn)
        inspectBackToLiveBtn.isHidden = true
        inspectBackToLiveBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let sectionTitle = UIFactory.label("局势分析", size: 12, weight: .semibold, color: StudioTheme.primaryText)
        sectionTitle.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            sectionTitle,
            analysisStatusLabel,
            UIFactory.spacer(),
            inspectBackToLiveBtn,
            dualAnalysisCollapseBtn,
        ])

        autoAnalyzeCheck.controlSize = .small
        autoAnalyzeCheck.target = self
        autoAnalyzeCheck.action = #selector(toggleAutoAnalyze)
        autoAnalyzeCheck.toolTip = "每下一步棋自动触发已勾选的分析引擎"
        autoAnalyzeCheck.setContentCompressionResistancePriority(.required, for: .horizontal)

        localAnalyzeCheck.controlSize = .small
        localAnalyzeCheck.target = self
        localAnalyzeCheck.action = #selector(toggleLocalAnalyze)
        localAnalyzeCheck.toolTip = "开启或暂停本地 KataGo 逐手自动跟算"
        localAnalyzeCheck.setContentCompressionResistancePriority(.required, for: .horizontal)

        remoteAnalyzeCheck.controlSize = .small
        remoteAnalyzeCheck.target = self
        remoteAnalyzeCheck.action = #selector(toggleRemoteAnalyze)
        remoteAnalyzeCheck.toolTip = "开启或关闭远端野狐云端局势请求（关闭后仅使用本地 KataGo，零云端请求）"
        remoteAnalyzeCheck.setContentCompressionResistancePriority(.required, for: .horizontal)

        for src in PlayOverlaySource.allCases {
            overlayPopup.addItem(withTitle: src.displayName)
        }
        overlayPopup.controlSize = .small
        overlayPopup.target = self
        overlayPopup.action = #selector(overlaySourceChanged)
        overlayPopup.toolTip = "落子时悬停选点不再自动弹出变化图以防遮挡；按住 Option (⌥) 键悬停可随时预览后续变化"

        kataQuickConfigBtn.target = self
        kataQuickConfigBtn.action = #selector(openKataQuickConfigPopover)
        kataQuickConfigBtn.toolTip = "快速调节本地 KataGo 算力档位、权重模型、Metal/ANE 加速、选点个数与让子参数"
        kataQuickConfigBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let refreshNowBtn = UIFactory.button(
            title: "重算",
            symbol: "waveform.path.ecg",
            controlSize: .mini,
            target: self,
            action: #selector(forceRefreshDualAnalysis)
        )
        refreshNowBtn.toolTip = "重算当前手"
        refreshNowBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topControlsRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            autoAnalyzeCheck,
            localAnalyzeCheck,
            remoteAnalyzeCheck,
            UIFactory.spacer(),
            kataQuickConfigBtn,
            refreshNowBtn,
        ])

        ponderToggleBtn.target = self
        ponderToggleBtn.action = #selector(togglePlayPonder)
        ponderToggleBtn.toolTip = "开启持续后台深算（Pondering），自动流式刷新不断加深搜索"
        ponderToggleBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        regionSelectBtn.target = self
        regionSelectBtn.action = #selector(handlePlayRegionButton)
        regionSelectBtn.toolTip = "在棋盘拖动框选局部区域限定 KataGo 搜索；再次点击清除限定"
        regionSelectBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        layersMenuBtn.target = self
        layersMenuBtn.action = #selector(showOverlayLayersMenu)
        layersMenuBtn.toolTip = "切换先验热图、归属波动光晕与死子标记"
        layersMenuBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        let bottomControlsRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            overlayPopup,
            UIFactory.spacer(),
            ponderToggleBtn,
            regionSelectBtn,
            layersMenuBtn,
        ])

        dualAnalysisBodyStack.setViews([
            topControlsRow,
            bottomControlsRow,
        ], in: .leading)
        topControlsRow.widthAnchor.constraint(equalTo: dualAnalysisBodyStack.widthAnchor).isActive = true
        bottomControlsRow.widthAnchor.constraint(equalTo: dualAnalysisBodyStack.widthAnchor).isActive = true

        let outerStack = UIFactory.vStack(spacing: 6, alignment: .leading, views: [
            headerRow,
            dualAnalysisBodyStack,
        ])
        headerRow.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true
        dualAnalysisBodyStack.widthAnchor.constraint(equalTo: outerStack.widthAnchor).isActive = true

        dualAnalysisCard.addAutoLayoutSubview(outerStack)
        outerStack.pinEdges(to: dualAnalysisCard, insets: .init(top: 7, left: 9, bottom: 7, right: 9))
        applyDualAnalysisCollapseState()
    }

    private func buildActionBars() {
        func addRows(to bar: NSStackView, actions: [NSView], tools: [NSView]) {
            for group in [actions, tools] {
                let row = UIFactory.hStack(spacing: 6, views: group)
                bar.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
            }
        }

        // Sandbox bar
        boardSizePopup.addItems(withTitles: Self.sandboxSizes.map { "\($0) 路" })
        boardSizePopup.setAccessibilityLabel("棋盘大小")
        boardSizePopup.controlSize = .small
        boardSizePopup.target = self
        boardSizePopup.action = #selector(changeSandboxSize)

        for mode in LocalGTPOpponentMode.allCases {
            localGTPPopup.addItem(withTitle: mode.displayName)
        }
        localGTPPopup.controlSize = .small
        localGTPPopup.setAccessibilityLabel("对弈模式")
        localGTPPopup.toolTip = "无需登录即可与本机 KataGo 引擎离线对弈"
        localGTPPopup.target = self
        localGTPPopup.action = #selector(changeLocalGTPMode)

        sbUndo = UIFactory.button(title: "悔棋", symbol: "arrow.uturn.backward", controlSize: .small, target: self, action: #selector(doSandboxUndo))
        sbPass = UIFactory.button(title: "停一手", controlSize: .small, target: self, action: #selector(doSandboxPass))
        sbLocalKataBtn = UIFactory.button(title: "本地分析", symbol: "cpu", prominent: true, controlSize: .small, tint: StudioTheme.jade, target: self, action: #selector(doSandboxLocalKata))
        sbFinalScoreBtn = UIFactory.button(title: "终局点目", symbol: "checkerboard.rectangle", controlSize: .small, tint: StudioTheme.amber, target: self, action: #selector(doSandboxFinalScore))
        sbFinalScoreBtn.toolTip = "使用本地 KataGo 计算精确终局胜负并标记死子"
        let sbJudge = UIFactory.button(title: "云分析", symbol: "icloud", controlSize: .small, tint: StudioTheme.indigo, target: self, action: #selector(doSandboxJudge))
        let sbToArchive = UIFactory.button(title: "转入复盘", symbol: "arrow.up.right.square", controlSize: .small, target: self, action: #selector(doSendToArchive))
        sbClear = UIFactory.button(title: "清空棋盘", symbol: "trash", destructive: true, controlSize: .small, target: self, action: #selector(doSandboxClear))
        sbClear.toolTip = sbClear.title
        sbClear.setAccessibilityLabel(sbClear.title)
        sbClear.imagePosition = .imageOnly
        sbUndo.toolTip = "悔棋（⌘Z）"

        addRows(to: sandboxBar,
                actions: [boardSizePopup, localGTPPopup, sbUndo, sbPass, UIFactory.spacer(), sbClear],
                tools: [sbLocalKataBtn, sbJudge, sbFinalScoreBtn, UIFactory.spacer(), sbToArchive])

        // Live playing bar (supports BOTH Remote Judge + Local KataGo analysis right inside live games)
        livePassBtn = UIFactory.button(title: "停一手", controlSize: .small, target: self, action: #selector(doLivePass))
        liveUndoBtn = UIFactory.button(title: "悔棋", controlSize: .small, target: self, action: #selector(doLiveUndo))
        liveScoreBtn = UIFactory.button(title: "点目", controlSize: .small, target: self, action: #selector(doLiveScoring))
        liveDrawBtn = UIFactory.button(title: "和棋", controlSize: .small, target: self, action: #selector(doLiveDraw))
        liveJudgeBtn = UIFactory.button(title: "远端形势", controlSize: .small, tint: StudioTheme.indigo, target: self, action: #selector(doLiveRemoteAndRoomJudge))
        liveLocalKataBtn = UIFactory.button(title: "本地AI分析", symbol: "cpu", controlSize: .small, tint: StudioTheme.jade, target: self, action: #selector(doSandboxLocalKata))
        liveAIJudgeBtn = UIFactory.button(title: "AI裁判", controlSize: .small, target: self, action: #selector(doLiveAIJudge))
        liveRematchBtn = UIFactory.button(title: "再来一局", symbol: "arrow.triangle.2.circlepath", prominent: true, controlSize: .small, target: self, action: #selector(doLiveRematch))
        liveRematchBtn.isHidden = true
        liveToArchiveBtn = UIFactory.button(title: "转入复盘", symbol: "arrow.up.right.square", controlSize: .small, target: self, action: #selector(doSendToArchive))
        liveToArchiveBtn.isHidden = true
        liveResignBtn = UIFactory.button(title: "认输", destructive: true, controlSize: .small, target: self, action: #selector(doLiveResign))
        let bMore = UIFactory.button(title: "更多", symbol: "ellipsis.circle", controlSize: .small, target: self, action: #selector(doLiveMoreActions(_:)))
        let bLeave = UIFactory.button(title: "返回摆棋", controlSize: .small, target: self, action: #selector(doLeaveRoom))

        addRows(to: liveBar,
                actions: [livePassBtn, liveUndoBtn, liveScoreBtn, liveDrawBtn, liveRematchBtn, liveToArchiveBtn, UIFactory.spacer(), liveResignBtn, bLeave],
                tools: [liveLocalKataBtn, liveJudgeBtn, liveAIJudgeBtn, UIFactory.spacer(), bMore])
        liveBar.isHidden = true

        // Two-click move confirmation bar (replaces liveBar in-place so boardView never shifts)
        moveConfirmLabel.lineBreakMode = .byTruncatingTail
        moveConfirmLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        moveConfirmCancelBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        moveConfirmAcceptBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        moveConfirmCancelBtn.target = self
        moveConfirmCancelBtn.action = #selector(doCancelPendingMove)
        moveConfirmCancelBtn.toolTip = "取消待确认的落子（Esc）"
        moveConfirmAcceptBtn.target = self
        moveConfirmAcceptBtn.action = #selector(doConfirmPendingMove)
        moveConfirmBar.setViews([moveConfirmLabel, UIFactory.spacer(), moveConfirmCancelBtn, moveConfirmAcceptBtn], in: .leading)
        moveConfirmBar.isHidden = true

        // Spectate progress bar (shown only while spectating)
        spectateFirstBtn = UIFactory.button(title: "", symbol: "backward.end.fill", controlSize: .small, target: self, action: #selector(doSpectateFirst))
        spectateBack10Btn = UIFactory.button(title: "-10", controlSize: .small, target: self, action: #selector(doSpectateBack10))
        spectatePrevBtn = UIFactory.button(title: "", symbol: "chevron.left", controlSize: .small, target: self, action: #selector(doSpectatePrev))
        spectateNextBtn = UIFactory.button(title: "", symbol: "chevron.right", controlSize: .small, target: self, action: #selector(doSpectateNext))
        spectateFwd10Btn = UIFactory.button(title: "+10", controlSize: .small, target: self, action: #selector(doSpectateFwd10))
        spectateLastBtn = UIFactory.button(title: "", symbol: "forward.end.fill", controlSize: .small, target: self, action: #selector(doSpectateLast))

        let navigation: [(NSButton, String, String)] = [
            (spectateFirstBtn, "回到开局", "Home"), (spectateBack10Btn, "后退十手", "⇧←"),
            (spectatePrevBtn, "上一手", "←"), (spectateNextBtn, "下一手", "→"),
            (spectateFwd10Btn, "前进十手", "⇧→"), (spectateLastBtn, "最新一手", "End"),
        ]
        for (button, label, shortcut) in navigation {
            button.setAccessibilityLabel(label)
            button.toolTip = "\(label)（\(shortcut)）"
        }
        spectateSlider.setAccessibilityLabel("观战进度")
        spectateSlider.minValue = 0
        spectateSlider.maxValue = 1
        spectateSlider.isContinuous = true
        spectateSlider.controlSize = .small
        spectateSlider.target = self
        spectateSlider.action = #selector(spectateSliderMoved)
        spectateSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spectateSlider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        spectateMoveLabel.alignment = .right
        spectateMoveLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        spectateMoveLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true

        spectateProgressBar.setHuggingPriority(.required, for: .vertical)
        spectateProgressBar.setClippingResistancePriority(.defaultLow, for: .horizontal)
        spectateProgressBar.setViews([
            spectateFirstBtn, spectateBack10Btn, spectatePrevBtn,
            spectateSlider,
            spectateNextBtn, spectateFwd10Btn, spectateLastBtn,
            spectateMoveLabel,
        ], in: .leading)
        spectateProgressBar.isHidden = true

        // Spectate bar
        spLocalKataBtn = UIFactory.button(title: "本地 KataGo 分析", symbol: "cpu", prominent: true, controlSize: .small, tint: StudioTheme.jade, target: self, action: #selector(doSandboxLocalKata))
        spRemoteJudgeBtn = UIFactory.button(title: "远端云分析", symbol: "icloud", controlSize: .small, tint: StudioTheme.indigo, target: self, action: #selector(doSandboxJudge))
        let spInteractBtn = UIFactory.button(title: "互动", symbol: "sparkles", controlSize: .small, target: self, action: #selector(doSpectateInteractMenu(_:)))
        let spToArchive = UIFactory.button(title: "转入复盘", symbol: "arrow.up.right.square", controlSize: .small, target: self, action: #selector(doSendToArchive))
        let spLeave = UIFactory.button(title: "退出观战", symbol: "xmark.circle", controlSize: .small, target: self, action: #selector(doLeaveRoom))
        for button: NSButton in [spLocalKataBtn, spRemoteJudgeBtn, spInteractBtn] {
            button.toolTip = button.title
            button.setAccessibilityLabel(button.title)
            button.imagePosition = .imageOnly
        }
        spectateBar.setViews([spLocalKataBtn, spRemoteJudgeBtn, spInteractBtn, UIFactory.spacer(), spToArchive, spLeave], in: .leading)
        spectateBar.isHidden = true
    }

    private func setupInspector(inside container: NSView) {
        inspectorSegment.segmentStyle = .rounded
        inspectorSegment.selectedSegment = 0
        inspectorSegment.target = self
        inspectorSegment.action = #selector(inspectorSegmentChanged)

        let bodyHost = NSView()
        bodyHost.translatesAutoresizingMaskIntoConstraints = false

        buildAnalysisPane()
        buildLobbyPane()
        buildChatPane()
        buildSpectatorsPane()

        for pane in [analysisPane, lobbyPane, chatPane, spectatorsPane] {
            bodyHost.addAutoLayoutSubview(pane)
            pane.pinEdges(to: bodyHost)
        }
        lobbyPane.isHidden = true
        chatPane.isHidden = true
        spectatorsPane.isHidden = true

        let headerRow = UIFactory.hStack(spacing: 8, views: [inspectorSegment])
        inspectorSegment.widthAnchor.constraint(equalTo: headerRow.widthAnchor).isActive = true

        container.addAutoLayoutSubview(clockBar)
        container.addAutoLayoutSubview(headerRow)
        container.addAutoLayoutSubview(bodyHost)

        NSLayoutConstraint.activate([
            clockBar.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            clockBar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            clockBar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),

            headerRow.topAnchor.constraint(equalTo: clockBar.bottomAnchor, constant: 10),
            headerRow.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            headerRow.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),

            bodyHost.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            bodyHost.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            bodyHost.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            bodyHost.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])
    }

    private func buildAnalysisPane() {
        buildDualAnalysisStrip()

        let curveHeader = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            UIFactory.label("双引擎实时黑胜率走势", size: 12, weight: .semibold, color: StudioTheme.secondaryText),
            UIFactory.spacer(),
            UIFactory.label("拖动可回看任一手", size: 10.5, color: StudioTheme.tertiaryText),
        ])

        playCurveView.translatesAutoresizingMaskIntoConstraints = false
        playCurveView.heightAnchor.constraint(equalToConstant: 108).isActive = true
        playCurveView.onSelectMove = { [weak self] moveNum in
            self?.store.play.inspectPlayTurn(moveNum)
        }

        // Selected move breakdown card
        let detailCard = CardView()
        detailCard.cornerRadius = 9
        detailCard.fillColor = StudioTheme.subtleFill
        let detailTop = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            stepDetailTitleLabel, UIFactory.spacer(), stepGradePill
        ])
        let detailStack = UIFactory.vStack(spacing: 4, alignment: .leading, views: [
            detailTop,
            stepDetailLocalLabel,
            stepDetailRemoteLabel,
            stepCandidatesLabel,
        ])
        detailTop.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        detailCard.addAutoLayoutSubview(detailStack)
        detailStack.pinEdges(to: detailCard, insets: .init(top: 8, left: 9, bottom: 8, right: 9))

        // Per-Move Change Table
        let listHeader = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            UIFactory.label("每一步变化实测记录（本地 + 远端）", size: 12, weight: .semibold, color: StudioTheme.secondaryText),
            UIFactory.spacer(),
        ])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MoveStepCol"))
        col.title = ""
        moveStepsTable.addTableColumn(col)
        moveStepsTable.headerView = nil
        moveStepsTable.rowHeight = 56
        moveStepsTable.style = .plain
        moveStepsTable.backgroundColor = .clear
        moveStepsTable.delegate = self
        moveStepsTable.dataSource = self

        let scroll = NSScrollView()
        scroll.documentView = moveStepsTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        moveStepsEmptyLabel.alignment = .center

        analysisPane.addAutoLayoutSubview(dualAnalysisCard)
        analysisPane.addAutoLayoutSubview(curveHeader)
        analysisPane.addAutoLayoutSubview(playCurveView)
        analysisPane.addAutoLayoutSubview(detailCard)
        analysisPane.addAutoLayoutSubview(listHeader)
        analysisPane.addAutoLayoutSubview(scroll)
        analysisPane.addAutoLayoutSubview(moveStepsEmptyLabel)

        NSLayoutConstraint.activate([
            dualAnalysisCard.topAnchor.constraint(equalTo: analysisPane.topAnchor),
            dualAnalysisCard.leadingAnchor.constraint(equalTo: analysisPane.leadingAnchor),
            dualAnalysisCard.trailingAnchor.constraint(equalTo: analysisPane.trailingAnchor),

            curveHeader.topAnchor.constraint(equalTo: dualAnalysisCard.bottomAnchor, constant: 8),
            curveHeader.leadingAnchor.constraint(equalTo: analysisPane.leadingAnchor),
            curveHeader.trailingAnchor.constraint(equalTo: analysisPane.trailingAnchor),

            playCurveView.topAnchor.constraint(equalTo: curveHeader.bottomAnchor, constant: 5),
            playCurveView.leadingAnchor.constraint(equalTo: analysisPane.leadingAnchor),
            playCurveView.trailingAnchor.constraint(equalTo: analysisPane.trailingAnchor),

            detailCard.topAnchor.constraint(equalTo: playCurveView.bottomAnchor, constant: 8),
            detailCard.leadingAnchor.constraint(equalTo: analysisPane.leadingAnchor),
            detailCard.trailingAnchor.constraint(equalTo: analysisPane.trailingAnchor),

            listHeader.topAnchor.constraint(equalTo: detailCard.bottomAnchor, constant: 10),
            listHeader.leadingAnchor.constraint(equalTo: analysisPane.leadingAnchor),
            listHeader.trailingAnchor.constraint(equalTo: analysisPane.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: listHeader.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: analysisPane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: analysisPane.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: analysisPane.bottomAnchor),

            moveStepsEmptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            moveStepsEmptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            moveStepsEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -16),
        ])
    }

    private func buildLobbyPane() {
        // 1. Quick Match Section
        let matchCard = CardView()
        matchCard.cornerRadius = 10
        matchCard.fillColor = StudioTheme.subtleFill

        fieldPopup.controlSize = .small
        for f in FoxFieldConst.autoMatchFields {
            fieldPopup.addItem(withTitle: f.displayName)
        }
        if let idx = FoxFieldConst.autoMatchFields.firstIndex(of: store.play.selectedMatchField) {
            fieldPopup.selectItem(at: idx)
        }
        fieldPopup.target = self
        fieldPopup.action = #selector(matchFieldChanged)

        adjoinCheck.controlSize = .small
        adjoinCheck.target = self
        adjoinCheck.action = #selector(adjoinChanged)

        matchToggleBtn.target = self
        matchToggleBtn.action = #selector(toggleAutoMatch)

        let challengeBtn = UIFactory.button(title: "AI 切磋 / 好友约战…", symbol: "person.2", controlSize: .small, target: self, action: #selector(openChallengeModal))

        let matchTitle = UIFactory.label("快速对弈", size: 12, weight: .semibold, color: StudioTheme.secondaryText)
        let matchStack = UIFactory.vStack(spacing: 7, alignment: .leading, views: [
            matchTitle,
            fieldPopup,
            adjoinCheck,
            matchToggleBtn,
            challengeBtn,
            onlineSummaryLabel,
        ])
        for v in [fieldPopup, matchToggleBtn, challengeBtn] {
            v.widthAnchor.constraint(equalTo: matchStack.widthAnchor).isActive = true
        }
        matchCard.addAutoLayoutSubview(matchStack)
        matchStack.pinEdges(to: matchCard, insets: .init(top: 10, left: 10, bottom: 10, right: 10))

        // 2. Live Broadcast Rooms Section
        let refreshBtn = UIFactory.button(title: "", symbol: "arrow.clockwise", controlSize: .small, target: self, action: #selector(refreshRooms))
        let roomsHeader = UIFactory.hStack(spacing: 6, views: [roomsTitleLabel, UIFactory.spacer(), refreshBtn])

        roomFilterSegment.segmentStyle = .rounded
        roomFilterSegment.controlSize = .small
        roomFilterSegment.selectedSegment = 0
        roomFilterSegment.target = self
        roomFilterSegment.action = #selector(roomFilterChanged)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RoomCol"))
        col.title = ""
        roomsTable.addTableColumn(col)
        roomsTable.headerView = nil
        roomsTable.rowHeight = 52
        roomsTable.style = .plain
        roomsTable.usesAlternatingRowBackgroundColors = false
        roomsTable.backgroundColor = .clear
        roomsTable.delegate = self
        roomsTable.dataSource = self
        roomsTable.action = #selector(roomTableClicked)
        roomsTable.doubleAction = #selector(roomTableDoubleClicked)
        roomsTable.target = self

        let scroll = NSScrollView()
        scroll.documentView = roomsTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        roomsEmptyLabel.alignment = .center

        lobbyPane.addAutoLayoutSubview(matchCard)
        lobbyPane.addAutoLayoutSubview(roomsHeader)
        lobbyPane.addAutoLayoutSubview(roomFilterSegment)
        lobbyPane.addAutoLayoutSubview(scroll)
        lobbyPane.addAutoLayoutSubview(roomsEmptyLabel)

        NSLayoutConstraint.activate([
            matchCard.topAnchor.constraint(equalTo: lobbyPane.topAnchor),
            matchCard.leadingAnchor.constraint(equalTo: lobbyPane.leadingAnchor),
            matchCard.trailingAnchor.constraint(equalTo: lobbyPane.trailingAnchor),

            roomsHeader.topAnchor.constraint(equalTo: matchCard.bottomAnchor, constant: 12),
            roomsHeader.leadingAnchor.constraint(equalTo: lobbyPane.leadingAnchor),
            roomsHeader.trailingAnchor.constraint(equalTo: lobbyPane.trailingAnchor),

            roomFilterSegment.topAnchor.constraint(equalTo: roomsHeader.bottomAnchor, constant: 6),
            roomFilterSegment.leadingAnchor.constraint(equalTo: lobbyPane.leadingAnchor),
            roomFilterSegment.trailingAnchor.constraint(equalTo: lobbyPane.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: roomFilterSegment.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: lobbyPane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: lobbyPane.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: lobbyPane.bottomAnchor),

            roomsEmptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            roomsEmptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            roomsEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -16),
        ])
    }

    private func buildChatPane() {
        let refreshCountBtn = UIFactory.button(title: "", symbol: "arrow.clockwise", controlSize: .mini, target: self, action: #selector(refreshChatPlayerCount))
        refreshCountBtn.toolTip = "刷新当前聊天室在线人数"
        let headerRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [chatHeaderLabel, UIFactory.spacer(), refreshCountBtn])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ChatCol"))
        chatTable.addTableColumn(col)
        chatTable.headerView = nil
        chatTable.rowHeight = 40
        chatTable.backgroundColor = .clear
        chatTable.delegate = self
        chatTable.dataSource = self

        let scroll = NSScrollView()
        scroll.documentView = chatTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        chatSendBtn.target = self
        chatSendBtn.action = #selector(sendChat)
        chatInputField.target = self
        chatInputField.action = #selector(sendChat)

        let inputRow = UIFactory.hStack(spacing: 6, views: [chatInputField, chatSendBtn])
        chatPane.addAutoLayoutSubview(headerRow)
        chatPane.addAutoLayoutSubview(scroll)
        chatPane.addAutoLayoutSubview(inputRow)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: chatPane.topAnchor),
            headerRow.leadingAnchor.constraint(equalTo: chatPane.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: chatPane.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: chatPane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: chatPane.trailingAnchor),

            inputRow.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            inputRow.leadingAnchor.constraint(equalTo: chatPane.leadingAnchor),
            inputRow.trailingAnchor.constraint(equalTo: chatPane.trailingAnchor),
            inputRow.bottomAnchor.constraint(equalTo: chatPane.bottomAnchor),
        ])
    }

    private func buildSpectatorsPane() {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SpecCol"))
        spectatorsTable.addTableColumn(col)
        spectatorsTable.headerView = nil
        spectatorsTable.rowHeight = 46
        spectatorsTable.backgroundColor = .clear
        spectatorsTable.delegate = self
        spectatorsTable.dataSource = self
        spectatorsTable.target = self
        spectatorsTable.action = #selector(doSpectatorClicked)

        let scroll = NSScrollView()
        scroll.documentView = spectatorsTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        spectatorsPane.addAutoLayoutSubview(spectatorsHeaderLabel)
        spectatorsPane.addAutoLayoutSubview(scroll)
        NSLayoutConstraint.activate([
            spectatorsHeaderLabel.topAnchor.constraint(equalTo: spectatorsPane.topAnchor),
            spectatorsHeaderLabel.leadingAnchor.constraint(equalTo: spectatorsPane.leadingAnchor),
            spectatorsHeaderLabel.trailingAnchor.constraint(equalTo: spectatorsPane.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: spectatorsHeaderLabel.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: spectatorsPane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: spectatorsPane.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: spectatorsPane.bottomAnchor),
        ])
    }

    private func updateRoomsChatSpectatorHeaders() {
        if store.spectate.totalUserListRoomCount > 0 {
            roomsTitleLabel.stringValue = "实时对局观战（全服 \(store.spectate.totalUserListRoomCount) 房）"
        } else {
            roomsTitleLabel.stringValue = "实时对局观战"
        }
        if store.spectate.roomChatPlayerCount > 0 {
            chatHeaderLabel.stringValue = "房间聊天 · \(store.spectate.roomChatPlayerCount) 人在线"
        } else if store.spectate.activePCChatRoomKey != nil {
            chatHeaderLabel.stringValue = "房间聊天 · PC服已连接"
        } else if store.spectate.activeChatNode != nil {
            chatHeaderLabel.stringValue = "房间聊天 · 已连接"
        } else {
            chatHeaderLabel.stringValue = "房间聊天"
        }
        let specCount = max(Int(store.spectate.activeRoomUsersTotalCount), store.spectate.roomSpectators.count)
        if specCount > 0 {
            let hist = store.spectate.activeRoomUsersHistoryCount > 0 ? "（累计 \(store.spectate.activeRoomUsersHistoryCount)）" : ""
            spectatorsHeaderLabel.stringValue = "房内成员 · \(specCount) 人\(hist)"
        } else {
            spectatorsHeaderLabel.stringValue = "房内成员"
        }
    }

    @objc private func refreshChatPlayerCount() {
        Task { await store.spectate.refreshRoomChatPlayerCount() }
    }

    // MARK: - Store Binding & Rendering

    private func bindStore() {
        store.didChange
            .filter { $0 == .liveGame || $0 == .rooms || $0 == .chat || $0 == .auth }
            .sink { [weak self] domain in
                guard let self else { return }
                switch domain {
                case .rooms:
                    self.updateRoomsChatSpectatorHeaders()
                    self.roomsTable.reloadData()
                    self.syncRoomsTableSelection()
                    self.roomsEmptyLabel.isHidden = !self.store.spectate.broadcastRooms.isEmpty
                    if !self.store.context.isConnectedFGW {
                        self.roomsEmptyLabel.stringValue = "登录野狐账号即可浏览高段实时对局"
                    } else if self.store.spectate.isLoadingRooms {
                        self.roomsEmptyLabel.stringValue = "正在刷新对局列表…"
                    } else {
                        self.roomsEmptyLabel.stringValue = "暂无可观战对局，请点击右上角刷新"
                    }
                case .chat:
                    self.updateRoomsChatSpectatorHeaders()
                    self.chatTable.reloadData()
                    if !self.store.spectate.roomChatMessages.isEmpty {
                        self.chatTable.scrollRowToVisible(self.store.spectate.roomChatMessages.count - 1)
                    }
                    self.spectatorsTable.reloadData()
                default:
                    self.updateRoomsChatSpectatorHeaders()
                    self.renderAll()
                }
            }
            .store(in: &cancellables)
    }

    private func formatLead(_ blackLead: Double) -> String {
        let side = blackLead >= 0 ? "黑+" : "白+"
        return String(format: "%@%.1f目", side, abs(blackLead))
    }

    private func formatSigned(_ v: Double, suffix: String) -> String {
        String(format: "%+.1f%@", v, suffix)
    }

    private func resolvedBoardOverlays(for grid: [[GoStoneColor?]]) -> (
        territory: [[GoStoneColor?]]?,
        policyGrid: [[Double]]?,
        ownershipStdevGrid: [[Double]]?,
        deadStonePoints: Set<GoBoardPoint>,
        candidates: [AICandidateMove],
        candidatesColor: GoStoneColor?
    ) {
        let step = store.play.displayedPlayStepAnalysis
        let isViewingLatest = (store.play.inspectedPlayTurn == nil)
        let displayedTurn = store.play.effectiveDisplayedPlayTurn
        let expectedNextColor = store.play.currentPlayNextColor
        let threshold = store.context.localKataGoConfig.ownershipThreshold
        let hideCandidatesDuringLiveClick = (store.play.playMode == .livePlaying && (store.play.isSubmittingLiveMove || store.play.pendingConfirmCoord != nil))

        // Only accept fallback `sandboxLocalAnalysis` when it strictly matches the current displayed turn.
        let matchingFallbackLocal: LocalKataGoAnalysisResult? = {
            guard isViewingLatest,
                  let fallback = store.play.sandboxLocalAnalysis,
                  fallback.turnNumber == displayedTurn else { return nil }
            return fallback
        }()
        let activeLocal = step?.local ?? matchingFallbackLocal

        let overlayVisible = (store.play.playOverlaySource != .none)
        let policyGrid: [[Double]]? = (overlayVisible && store.context.showPolicyHeatmap)
            ? (activeLocal?.humanPolicyGrid ?? activeLocal?.policyGrid)
            : nil
        let stdevGrid: [[Double]]? = (overlayVisible && store.context.showOwnershipStdev)
            ? activeLocal?.ownershipStdevGrid
            : nil

        var deadSet = Set<GoBoardPoint>()
        if store.play.playMode == .sandbox, let score = store.play.sandboxFinalScore {
            deadSet.formUnion(score.deadStones)
        }
        if overlayVisible && store.context.showDeadStoneMarkers, let loc = activeLocal {
            deadSet.formUnion(loc.deadStonePoints(on: grid))
        }

        switch store.play.playOverlaySource {
        case .localCandidatesAndTerritory:
            let terr = activeLocal?.territoryOverlay(threshold: threshold)
            // Candidate moves must belong to the current turn and side-to-move; never show stale opposite-side candidates.
            let cands: [AICandidateMove]
            if isViewingLatest,
               !hideCandidatesDuringLiveClick,
               let loc = activeLocal,
               loc.turnNumber == displayedTurn,
               loc.currentPlayer == expectedNextColor {
                cands = loc.candidates
            } else {
                cands = []
            }
            return (terr, policyGrid, stdevGrid, deadSet, cands, activeLocal?.currentPlayer ?? expectedNextColor)
        case .localTerritoryOnly:
            let terr = activeLocal?.territoryOverlay(threshold: threshold)
            return (terr, policyGrid, stdevGrid, deadSet, [], expectedNextColor)
        case .remoteTerritoryOnly:
            guard store.context.remoteAnalysisEnabled else { return (nil, policyGrid, stdevGrid, deadSet, [], expectedNextColor) }
            let terr = step?.remote?.territoryGrid ?? (isViewingLatest ? store.play.sandboxJudgment?.territoryGrid : nil)
            return (terr, policyGrid, stdevGrid, deadSet, [], expectedNextColor)
        case .none:
            return (nil, nil, nil, store.play.playMode == .sandbox ? deadSet : [], [], expectedNextColor)
        }
    }

    private func computeCurveMarkerTurns(from map: [Int: MoveStepAnalysis]) -> (blunders: Set<Int>, mistakes: Set<Int>) {
        var blunders = Set<Int>()
        var mistakes = Set<Int>()
        for (turn, step) in map where turn > 0 {
            guard let delta = step.localDelta(from: map[turn - 1]) ?? step.remoteDelta(from: map[turn - 1]) else { continue }
            switch delta.grade {
            case .blunder: blunders.insert(turn)
            case .mistake: mistakes.insert(turn)
            default: break
            }
        }
        return (blunders, mistakes)
    }

    private func renderDualAnalysisUI() {
        autoAnalyzeCheck.state = store.context.autoAnalyzeEveryMove ? .on : .off
        localAnalyzeCheck.state = store.context.localAnalysisEnabled ? .on : .off
        remoteAnalyzeCheck.state = store.context.remoteAnalysisEnabled ? .on : .off
        overlayPopup.selectItem(at: store.play.playOverlaySource.rawValue)
        inspectBackToLiveBtn.isHidden = (store.play.inspectedPlayTurn == nil)
        kataQuickConfigBtn.title = "引擎[\(store.context.localKataGoConfig.preset.shortBadgeText)]"

        let boardSize = store.play.currentPlayBoardAndMoves().boardSize
        ponderToggleBtn.title = store.play.isPonderingPlay ? "停止" : "深算"
        ponderToggleBtn.contentTintColor = store.play.isPonderingPlay ? StudioTheme.vermilion : StudioTheme.jade
        ponderToggleBtn.isEnabled = store.context.localKataGoConfig.isReadyForAnalysis

        if store.play.isSelectingPlayRegion {
            regionSelectBtn.title = "取消"
            regionSelectBtn.contentTintColor = StudioTheme.vermilion
        } else if let reg = store.play.playAnalysisRegion {
            regionSelectBtn.title = "\(reg.displayLabel(boardSize: boardSize))×"
            regionSelectBtn.contentTintColor = StudioTheme.amber
        } else {
            regionSelectBtn.title = "框选"
            regionSelectBtn.contentTintColor = StudioTheme.indigo
        }

        let activeLayerCount = [store.context.showPolicyHeatmap, store.context.showOwnershipStdev, store.context.showDeadStoneMarkers].filter { $0 }.count
        layersMenuBtn.title = activeLayerCount > 0 ? "图层(\(activeLayerCount))" : "图层"

        let turn = store.play.effectiveDisplayedPlayTurn
        let step = store.play.displayedPlayStepAnalysis
        let prevStep = store.play.displayedPreviousPlayStepAnalysis
        let locDelta = step?.localDelta(from: prevStep)
        let remDelta = step?.remoteDelta(from: prevStep)

        let position = store.play.displayedPositionSummary
        clockBar.summary.update(position)
        if let loc = step?.local {
            analysisStatusLabel.stringValue = loc.isDuringSearch ? "本地计算中…" : "本地 KataGo"
        } else if let rem = step?.remote {
            analysisStatusLabel.stringValue = rem.sourceLabel
        } else if position != nil {
            analysisStatusLabel.stringValue = "绝艺"
        } else if store.play.isEvaluatingPlayLocal || store.play.isEvaluatingPlayRemote {
            analysisStatusLabel.stringValue = "计算中…"
        } else if !store.context.localAnalysisEnabled && !store.context.remoteAnalysisEnabled {
            analysisStatusLabel.stringValue = "已暂停"
        } else {
            analysisStatusLabel.stringValue = "待分析"
        }

        // 2. Right Inspector Analysis Pane (Dual Curve + Selected Step Card + Per-Move Table)
        let markers = computeCurveMarkerTurns(from: store.play.playMoveAnalyses)
        playCurveView.points = store.play.playLocalWinRatePoints
        playCurveView.secondaryPoints = store.context.remoteAnalysisEnabled ? store.play.playRemoteWinRatePoints : []
        playCurveView.blunderTurnNumbers = markers.blunders
        playCurveView.mistakeTurnNumbers = markers.mistakes
        playCurveView.currentMove = turn

        stepDetailTitleLabel.stringValue = step?.moveTitle ?? (turn == 0 ? "初始局面" : "第 \(turn) 手")
        if let d = locDelta ?? remDelta {
            let pillColor: NSColor
            switch d.grade {
            case .topChoice, .good: pillColor = StudioTheme.jade
            case .normal: pillColor = StudioTheme.indigo
            case .inaccuracy: pillColor = StudioTheme.amber
            case .mistake, .blunder: pillColor = StudioTheme.vermilion
            @unknown default: pillColor = StudioTheme.indigo
            }
            stepGradePill.configure(text: d.grade.rawValue, color: pillColor)
        } else {
            stepGradePill.configure(text: turn == 0 ? "开局基准" : (store.play.isEvaluatingPlayLocal || store.play.isEvaluatingPlayRemote ? "计算中…" : "实测"), color: StudioTheme.amber)
        }

        if let loc = step?.local {
            if let d = locDelta {
                let rankNote: String
                if let r = d.matchedCandidateRank {
                    rankNote = "命中上步推荐#\(r)"
                } else if let best = d.previousBestMoveCoord {
                    rankNote = "上步AI首选 \(best)"
                } else {
                    rankNote = ""
                }
                stepDetailLocalLabel.stringValue = String(
                    format: "本地 KataGo：黑 %.1f%% (%@) · 本手 Δ胜率 %@ / Δ目差 %@ %@",
                    loc.blackWinRatePercent,
                    formatLead(loc.blackScoreLead),
                    formatSigned(d.moverWinRateDelta, suffix: "%"),
                    formatSigned(d.moverScoreLeadDelta, suffix: "目"),
                    rankNote
                )
            } else {
                stepDetailLocalLabel.stringValue = String(
                    format: "本地 KataGo：黑胜率 %.1f%% · 白胜率 %.1f%% · %@",
                    loc.blackWinRatePercent, loc.whiteWinRatePercent, formatLead(loc.blackScoreLead)
                )
            }
            let topCands = loc.candidates.prefix(3).map { c in
                String(format: "#%d %@(%.1f%%)", c.rank, c.coordLabel(boardSize: boardSize), c.winRatePercent)
            }
            stepCandidatesLabel.stringValue = topCands.isEmpty ? "" : "下一手推荐：" + topCands.joined(separator: "  ")
        } else {
            stepDetailLocalLabel.stringValue = !store.context.localAnalysisEnabled
                ? "本地 KataGo：自动分析已暂停"
                : (store.play.isEvaluatingPlayLocal ? "本地 KataGo：正在评估本手前后的实际变化…" : "本地 KataGo：暂无本手数据")
            stepCandidatesLabel.stringValue = ""
        }

        if let rem = step?.remote {
            if let rd = remDelta {
                stepDetailRemoteLabel.stringValue = String(
                    format: "%@：黑 %.1f%% (%@) · 本手 Δ胜率 %@ / Δ目差 %@",
                    rem.sourceLabel,
                    rem.blackWinRatePercent,
                    formatLead(rem.blackScoreLead),
                    formatSigned(rd.moverWinRateDelta, suffix: "%"),
                    formatSigned(rd.moverScoreLeadDelta, suffix: "目")
                )
            } else {
                stepDetailRemoteLabel.stringValue = String(
                    format: "%@：黑胜率 %.1f%% · %@ · 黑%.0f目 / 白%.0f目",
                    rem.sourceLabel, rem.blackWinRatePercent, formatLead(rem.blackScoreLead),
                    rem.blackPoints, rem.whitePoints
                )
            }
        } else if !store.context.remoteAnalysisEnabled {
            stepDetailRemoteLabel.stringValue = "远端云局势：已关闭"
        } else {
            stepDetailRemoteLabel.stringValue = step?.remoteErrorNote.map { "远端云局势：\($0)" }
                ?? (store.play.isEvaluatingPlayRemote ? "远端云局势：正在评估本手前后的实际变化…" : "远端云局势：暂无本手数据")
        }

        let rows = store.play.orderedPlayStepAnalyses
        moveStepsEmptyLabel.isHidden = !rows.isEmpty
        isUpdatingMoveTableSelection = true
        moveStepsTable.reloadData()
        if let idx = rows.firstIndex(where: { $0.turnNumber == turn }) {
            moveStepsTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        } else {
            moveStepsTable.deselectAll(nil)
        }
        isUpdatingMoveTableSelection = false
    }

    private func renderAll() {
        if store.play.playMode == .spectating, let snap = store.play.liveSnapshot {
            var parts = [store.play.liveStatusText]
            if let lastComment = snap.liveComments.last, !lastComment.displayText.isEmpty {
                parts.append("解说：\(lastComment.displayText.prefix(28))")
            }
            stageHeadline.stringValue = parts.joined(separator: "  ·  ")
        } else {
            stageHeadline.stringValue = store.play.liveStatusText
        }
        renderDualAnalysisUI()

        // Update matchmaking button & online summary
        if store.play.isAutoMatching {
            matchToggleBtn.title = "取消匹配中…"
            matchToggleBtn.bezelColor = StudioTheme.vermilion
        } else {
            matchToggleBtn.title = store.context.isConnectedFGW ? "开始自动匹配" : "登录并开始对弈"
            matchToggleBtn.bezelColor = StudioTheme.jade
        }

        if let info = store.play.fieldOnlineCounts.first(where: { $0.fieldID == store.play.selectedMatchField.rawValue }) {
            let cfgSuffix = store.play.fieldConfigs.first(where: { $0.fieldID == store.play.selectedMatchField.rawValue }).map { " · \($0.timeSummary)" } ?? ""
            onlineSummaryLabel.stringValue = "当前棋室在线 \(info.peopleNum) 人\(cfgSuffix)"
        } else if let quota = store.play.playAgainstAICount {
            onlineSummaryLabel.stringValue = "AI 切磋剩余次数：\(quota.count)"
        } else {
            onlineSummaryLabel.stringValue = store.context.isConnectedFGW ? "已连入野狐对弈大厅" : "登录后可匹配全球棋友"
        }

        showMoveNumsCheck.state = store.settings.showMoveNumbers ? .on : .off
        confirmMoveCheck.state = store.context.requireMoveConfirm ? .on : .off
        confirmMoveCheck.isHidden = (store.play.playMode != .livePlaying)

        // Prompt banner priority
        if let lockKey = store.play.pendingActiveGameLock {
            activePromptKind = .activeGameLock
            promptLabel.stringValue = "检测到未完成的在线对局（房间 #\(lockKey.roomID)），是否立即重连入座？"
            promptAcceptBtn.title = "重连入座"
            promptDeclineBtn.title = "暂不重连"
            promptCard.isHidden = false
        } else if let match = store.play.pendingMatchConfirm {
            activePromptKind = .matchConfirm
            promptLabel.stringValue = "匹配成功：\(match.nickname)（\(FoxRankFormatter.formatGrade(Int(match.grade)))）"
            promptAcceptBtn.title = "接受对局"
            promptDeclineBtn.title = "拒绝"
            promptCard.isHidden = false
        } else if let ruleConfirm = store.play.pendingRuleConfirm {
            activePromptKind = .ruleConfirm
            let sz = ruleConfirm.rule?.boardSize ?? 19
            promptLabel.stringValue = "对手提议约战规则（\(sz)路 · 会话 #\(ruleConfirm.sessionID)），是否接受？"
            promptAcceptBtn.title = "同意规则"
            promptDeclineBtn.title = "拒绝"
            promptCard.isHidden = false
        } else if let makeRule = store.play.pendingAutoInviteMakeRule {
            activePromptKind = .autoInviteMakeRule
            let oppName = makeRule.inviteUsers.first(where: { $0.uid != store.context.myUID })?.nickname ?? "对手"
            promptLabel.stringValue = "已匹配 \(oppName)，请确认标准 19 路规则开局或取消协商"
            promptAcceptBtn.title = "确认规则"
            promptDeclineBtn.title = "取消"
            promptCard.isHidden = false
        } else if let snap = store.play.liveSnapshot, snap.pendingUndo != nil {
            activePromptKind = .undo
            promptLabel.stringValue = "对手申请悔棋，是否同意？"
            promptAcceptBtn.title = "同意悔棋"
            promptDeclineBtn.title = "拒绝"
            promptCard.isHidden = false
        } else if let snap = store.play.liveSnapshot, snap.pendingScoring != nil {
            activePromptKind = .scoring
            promptLabel.stringValue = "对手发起点目清盘确认，是否同意？"
            promptAcceptBtn.title = "同意点目"
            promptDeclineBtn.title = "继续行棋"
            promptCard.isHidden = false
        } else if let snap = store.play.liveSnapshot, snap.pendingDraw != nil {
            activePromptKind = .draw
            promptLabel.stringValue = "对手提议和棋，是否同意？"
            promptAcceptBtn.title = "同意和棋"
            promptDeclineBtn.title = "拒绝"
            promptCard.isHidden = false
        } else if let snap = store.play.liveSnapshot, let admit = snap.pendingAdmitWin {
            activePromptKind = .admitWin
            promptLabel.stringValue = "对手在第 \(admit.hand) 手发起劝降（限时 \(admit.timeout)s），是否接受认输？"
            promptAcceptBtn.title = "同意结局"
            promptDeclineBtn.title = "继续行棋"
            promptCard.isHidden = false
        } else if let snap = store.play.liveSnapshot, snap.pendingRematch != nil {
            activePromptKind = .rematch
            promptLabel.stringValue = "对手邀请再来一局，是否接受？"
            promptAcceptBtn.title = "同意续战"
            promptDeclineBtn.title = "拒绝"
            promptCard.isHidden = false
        } else if let snap = store.play.liveSnapshot, let cap = snap.capitalMultiEvent, case .started(let leftSec) = cap.phase {
            activePromptKind = .capitalMulti
            promptLabel.stringValue = "加倍押注窗口已开启（剩余 \(leftSec)s），是否选择加倍？"
            promptAcceptBtn.title = "2 倍加倍"
            promptDeclineBtn.title = "保持 1 倍"
            promptCard.isHidden = false
        } else {
            activePromptKind = nil
            promptCard.isHidden = true
        }

        let activeGrid: [[GoStoneColor?]]
        switch store.play.playMode {
        case .sandbox:
            activeGrid = store.play.sandboxEngine.grid
        case .livePlaying:
            activeGrid = store.play.liveSnapshot?.grid ?? store.play.sandboxEngine.grid
        case .spectating:
            activeGrid = store.play.spectateDisplayBoard?.grid ?? store.play.liveSnapshot?.grid ?? store.play.sandboxEngine.grid
        }
        let overlays = resolvedBoardOverlays(for: activeGrid)
        let regionCrop = store.play.playAnalysisRegion.map {
            BoardRegionCrop(minX: $0.minX, maxX: $0.maxX, minY: $0.minY, maxY: $0.maxY)
        }

        // Mode-specific board, clocks, and action bar
        switch store.play.playMode {
        case .sandbox:
            let hcTag = store.play.sandboxSetupBlack.count >= 2 ? " · 让\(store.play.sandboxSetupBlack.count)子" : ""
            let pillTitle = (store.play.localGTPMode == .off ? "本地摆棋" : store.play.localGTPMode.displayName) + hcTag
            stageStatusPill.configure(text: pillTitle, color: store.play.localGTPMode == .off ? StudioTheme.amber : StudioTheme.indigo)
            if let finalScore = store.play.sandboxFinalScore {
                stageHeadline.stringValue = "\(finalScore.displaySummary) · \(store.play.liveStatusText)"
            }
            sandboxBar.isHidden = false
            liveBar.isHidden = true
            moveConfirmBar.isHidden = true
            spectateBar.isHidden = true
            spectateProgressBar.isHidden = true
            spectateLiveBtn.isHidden = true

            if let sizeIdx = Self.sandboxSizes.firstIndex(of: store.play.sandboxEngine.boardSize),
               boardSizePopup.indexOfSelectedItem != sizeIdx {
                boardSizePopup.selectItem(at: sizeIdx)
            }
            localGTPPopup.selectItem(at: store.play.localGTPMode.rawValue)
            sbUndo.isEnabled = store.play.canUndoSandboxMove
            sbPass.isEnabled = store.play.canPlaySandboxMove
            sbClear.isEnabled = !store.play.sandboxMoves.isEmpty
            sbLocalKataBtn.isEnabled = !store.play.isRunningSandboxLocalAnalysis
            sbFinalScoreBtn.isEnabled = !store.play.isComputingSandboxFinalScore && store.context.localKataGoConfig.isReadyForAnalysis
            sbFinalScoreBtn.title = store.play.isComputingSandboxFinalScore ? "点目中…" : "终局点目"

            let canPlaceSandbox = store.play.canPlaySandboxMove
            boardView.onSelectIntersection = canPlaceSandbox ? { [weak self] x, y in
                self?.store.play.handlePlayBoardClick(x: x, y: y)
            } : nil
            let sbMoveNums = store.settings.showMoveNumbers
                ? GoBoardCanvasView.buildMoveNumberGrid(boardSize: store.play.sandboxEngine.boardSize, board: store.play.sandboxEngine.grid, moves: store.play.sandboxMoves)
                : nil
            boardView.configure(
                boardSize: store.play.sandboxEngine.boardSize,
                board: store.play.sandboxEngine.grid,
                lastMoveCoord: store.play.sandboxLastMove,
                nextStoneColor: canPlaceSandbox ? store.play.sandboxNextColor : nil,
                territoryOverlay: overlays.territory,
                policyGrid: overlays.policyGrid,
                ownershipStdevGrid: overlays.ownershipStdevGrid,
                deadStonePoints: overlays.deadStonePoints,
                analysisRegionRect: regionCrop,
                isSelectingAnalysisRegion: store.play.isSelectingPlayRegion,
                aiCandidates: overlays.candidates,
                aiCandidatesColor: overlays.candidatesColor,
                pvMaxLength: store.context.localKataGoConfig.pvMaxLength,
                hoverPVMode: store.settings.resolvedHoverPVMode(isActivelyPlacing: canPlaceSandbox),
                moveNumbers: sbMoveNums,
                pendingConfirmCoord: nil,
                submittingMovePreview: nil,
                appearanceTheme: store.settings.boardTheme,
                coordinateStyle: store.settings.coordinateStyle
            )
            let bSeatName = store.play.localGTPMode == .aiBlack ? "KataGo" : "黑方"
            let wSeatName = store.play.localGTPMode == .aiWhite ? "KataGo" : "白方"
            let rankNote = "\(store.play.sandboxEngine.boardSize)路"
            clockBar.blackSeat.update(
                name: bSeatName,
                rank: rankNote,
                isMe: store.play.localGTPMode == .aiWhite,
                captures: store.play.sandboxEngine.blackCaptures,
                isActive: store.play.sandboxNextColor == .black,
                clock: nil,
                statusFallback: store.play.isLocalGTPThinking && store.play.sandboxNextColor == .black ? "AI 思考中…" : "轮到白方"
            )
            clockBar.whiteSeat.update(
                name: wSeatName,
                rank: rankNote,
                isMe: store.play.localGTPMode == .aiBlack,
                captures: store.play.sandboxEngine.whiteCaptures,
                isActive: store.play.sandboxNextColor == .white,
                clock: nil,
                statusFallback: store.play.isLocalGTPThinking && store.play.sandboxNextColor == .white ? "AI 思考中…" : "轮到黑方"
            )
            clockBar.blackSeat.onTap = nil
            clockBar.whiteSeat.onTap = nil

        case .livePlaying:
            let snap = store.play.liveSnapshot
            let isOver = snap?.isGameOver ?? false
            if isOver {
                stageStatusPill.configure(text: "对局已结束", color: StudioTheme.amber)
            } else if snap?.isPaused == true {
                stageStatusPill.configure(text: "对局暂停", color: StudioTheme.amber)
            } else if let off = snap?.opponentOffline {
                stageStatusPill.configure(text: "对手掉线 \(off.countdownTime)s", color: StudioTheme.vermilion)
            } else if let jg = snap?.judgingState, jg.isJudging {
                stageStatusPill.configure(text: jg.displayContent.isEmpty ? "AI 判定中" : jg.displayContent, color: StudioTheme.indigo)
            } else if let fc = snap?.flyCutterState {
                stageStatusPill.configure(text: fc.badgeSummary, color: fc.status == .trigger ? StudioTheme.vermilion : StudioTheme.indigo)
                if let prompt = fc.activePromptText {
                    stageHeadline.stringValue = prompt
                }
            } else {
                stageStatusPill.configure(text: "在线对弈", color: StudioTheme.jade)
            }
            let canPlaceLive = store.play.canPlayLiveMove
            let pendingMoveCoord = canPlaceLive ? store.play.pendingConfirmCoord : nil
            sandboxBar.isHidden = true
            liveBar.isHidden = (pendingMoveCoord != nil)
            moveConfirmBar.isHidden = (pendingMoveCoord == nil)
            spectateBar.isHidden = true
            spectateProgressBar.isHidden = true
            spectateLiveBtn.isHidden = true
            if let coord = pendingMoveCoord {
                let colLetters = Array("ABCDEFGHJKLMNOPQRST")
                let size = snap?.boardSize ?? 19
                let colChar = coord.x < colLetters.count ? String(colLetters[coord.x]) : "\(coord.x + 1)"
                moveConfirmLabel.stringValue = "落点　\(colChar)\(size - coord.y)"
            }

            // Smart action button enablement based on live game state
            let moveCount = snap?.moves.count ?? 0
            for button: NSButton in [livePassBtn, liveUndoBtn, liveScoreBtn, liveDrawBtn, liveResignBtn, liveAIJudgeBtn] {
                button.isHidden = isOver
            }
            livePassBtn.isEnabled = canPlaceLive
            liveUndoBtn.isEnabled = !isOver && moveCount >= 1
            liveScoreBtn.isEnabled = !isOver && moveCount >= 1
            liveDrawBtn.isEnabled = !isOver && moveCount >= 1
            liveJudgeBtn.isEnabled = true
            liveLocalKataBtn.isEnabled = !store.play.isRunningSandboxLocalAnalysis
            liveAIJudgeBtn.isEnabled = !isOver && moveCount >= 1
            liveResignBtn.isEnabled = store.play.canResignLiveGame
            liveRematchBtn.isHidden = !isOver
            liveToArchiveBtn.isHidden = !isOver

            if let snap {
                let lastMove: (x: Int, y: Int)? = snap.moves.last.flatMap { m in
                    guard let mx = m.x, let my = m.y else { return nil }
                    return (x: mx, y: my)
                }
                let liveMoveNums = store.settings.showMoveNumbers
                    ? GoBoardCanvasView.buildMoveNumberGrid(boardSize: snap.boardSize, board: snap.grid, moves: snap.moves)
                    : nil
                boardView.onSelectIntersection = canPlaceLive ? { [weak self] x, y in
                    self?.store.play.handlePlayBoardClick(x: x, y: y)
                } : nil
                boardView.configure(
                    boardSize: snap.boardSize,
                    board: snap.grid,
                    lastMoveCoord: lastMove,
                    nextStoneColor: canPlaceLive ? snap.myColor.goColor : nil,
                    territoryOverlay: overlays.territory,
                    policyGrid: overlays.policyGrid,
                    ownershipStdevGrid: overlays.ownershipStdevGrid,
                    deadStonePoints: overlays.deadStonePoints,
                    analysisRegionRect: regionCrop,
                    isSelectingAnalysisRegion: store.play.isSelectingPlayRegion,
                    aiCandidates: overlays.candidates,
                    aiCandidatesColor: overlays.candidatesColor,
                    pvMaxLength: store.context.localKataGoConfig.pvMaxLength,
                    hoverPVMode: store.settings.resolvedHoverPVMode(isActivelyPlacing: canPlaceLive),
                    moveNumbers: liveMoveNums,
                    pendingConfirmCoord: pendingMoveCoord,
                    submittingMovePreview: isOver ? nil : store.play.submittingLiveMove,
                    appearanceTheme: store.settings.boardTheme,
                    coordinateStyle: store.settings.coordinateStyle
                )
                let activeTurn = snap.clocks.activeColor ?? snap.currentTurn
                let bName = (snap.blackPlayer?.nickname.isEmpty == false ? snap.blackPlayer?.nickname : nil) ?? "黑方"
                let wName = (snap.whitePlayer?.nickname.isEmpty == false ? snap.whitePlayer?.nickname : nil) ?? "白方"
                let bUID = snap.blackPlayer?.uid ?? snap.rule?.blackUID ?? 0
                let wUID = snap.whitePlayer?.uid ?? snap.rule?.whiteUID ?? 0
                let bRank = snap.blackPlayer?.rankDisplay ?? ""
                let wRank = snap.whitePlayer?.rankDisplay ?? ""
                clockBar.blackSeat.update(
                    name: bName,
                    rank: bRank,
                    isMe: snap.myColor == .black,
                    captures: snap.blackCaptures,
                    isActive: !snap.isGameOver && activeTurn == .black,
                    clock: snap.clocks.black,
                    statusFallback: snap.isGameOver ? "对局已结束" : "等待计时"
                )
                clockBar.whiteSeat.update(
                    name: wName,
                    rank: wRank,
                    isMe: snap.myColor == .white,
                    captures: snap.whiteCaptures,
                    isActive: !snap.isGameOver && activeTurn == .white,
                    clock: snap.clocks.white,
                    statusFallback: snap.isGameOver ? "对局已结束" : "等待计时"
                )
                clockBar.blackSeat.onTap = bUID > 0 ? { [weak self] in
                    guard let self else { return }
                    self.presentPlayerProfile(anchorView: self.clockBar.blackSeat, uid: bUID, name: bName, rank: bRank, opponentUID: wUID, isBlackSeat: true)
                } : nil
                clockBar.whiteSeat.onTap = wUID > 0 ? { [weak self] in
                    guard let self else { return }
                    self.presentPlayerProfile(anchorView: self.clockBar.whiteSeat, uid: wUID, name: wName, rank: wRank, opponentUID: bUID, isBlackSeat: false)
                } : nil
            }

        case .spectating:
            let isOver = store.play.liveSnapshot?.isGameOver ?? false
            let spBoard = store.play.spectateDisplayBoard
            let isReviewing = spBoard?.isReviewingHistory ?? false
            if let spBoard, isReviewing {
                stageStatusPill.configure(
                    text: "回看第 \(spBoard.displayedTurn) / \(spBoard.totalTurns) 手",
                    color: StudioTheme.amber
                )
            } else {
                stageStatusPill.configure(
                    text: isOver ? "观战 · 已结束" : "实时观战",
                    color: isOver ? StudioTheme.amber : StudioTheme.indigo
                )
            }
            sandboxBar.isHidden = true
            liveBar.isHidden = true
            moveConfirmBar.isHidden = true
            spectateBar.isHidden = false
            spectateProgressBar.isHidden = false
            spLocalKataBtn.isEnabled = !store.play.isRunningSandboxLocalAnalysis

            let totalTurns = spBoard?.totalTurns ?? 0
            let displayedTurn = spBoard?.displayedTurn ?? 0
            isUpdatingSpectateSlider = true
            spectateSlider.minValue = 0
            spectateSlider.maxValue = Double(max(1, totalTurns))
            spectateSlider.integerValue = displayedTurn
            spectateSlider.isEnabled = totalTurns > 0
            isUpdatingSpectateSlider = false
            spectateMoveLabel.stringValue = "\(displayedTurn) / \(totalTurns)"
            spectateFirstBtn.isEnabled = displayedTurn > 0
            spectateBack10Btn.isEnabled = displayedTurn > 0
            spectatePrevBtn.isEnabled = displayedTurn > 0
            spectateNextBtn.isEnabled = displayedTurn < totalTurns
            spectateFwd10Btn.isEnabled = displayedTurn < totalTurns
            spectateLastBtn.isEnabled = displayedTurn < totalTurns
            spectateLiveBtn.isHidden = !isReviewing

            boardView.onSelectIntersection = nil
            if let snap = store.play.liveSnapshot, let spBoard {
                let spMoveNums = store.settings.showMoveNumbers
                    ? GoBoardCanvasView.buildMoveNumberGrid(boardSize: spBoard.boardSize, board: spBoard.grid, moves: spBoard.moves)
                    : nil
                boardView.configure(
                    boardSize: spBoard.boardSize,
                    board: spBoard.grid,
                    lastMoveCoord: spBoard.lastMove,
                    territoryOverlay: overlays.territory,
                    policyGrid: overlays.policyGrid,
                    ownershipStdevGrid: overlays.ownershipStdevGrid,
                    deadStonePoints: overlays.deadStonePoints,
                    analysisRegionRect: regionCrop,
                    isSelectingAnalysisRegion: store.play.isSelectingPlayRegion,
                    aiCandidates: overlays.candidates,
                    aiCandidatesColor: overlays.candidatesColor,
                    pvMaxLength: store.context.localKataGoConfig.pvMaxLength,
                    hoverPVMode: store.settings.resolvedHoverPVMode(isActivelyPlacing: false),
                    moveNumbers: spMoveNums,
                    pendingConfirmCoord: nil,
                    submittingMovePreview: nil,
                    appearanceTheme: store.settings.boardTheme,
                    coordinateStyle: store.settings.coordinateStyle
                )
                let activeTurn = snap.clocks.activeColor ?? snap.currentTurn
                let bName = (snap.blackPlayer?.nickname.isEmpty == false ? snap.blackPlayer?.nickname : nil)
                    ?? (store.spectate.activeSpectatingRoom?.blackPlayer?.nick.isEmpty == false ? store.spectate.activeSpectatingRoom?.blackPlayer?.nick : nil)
                    ?? "黑方"
                let wName = (snap.whitePlayer?.nickname.isEmpty == false ? snap.whitePlayer?.nickname : nil)
                    ?? (store.spectate.activeSpectatingRoom?.whitePlayer?.nick.isEmpty == false ? store.spectate.activeSpectatingRoom?.whitePlayer?.nick : nil)
                    ?? "白方"
                let bRank = (snap.blackPlayer?.rankDisplay.isEmpty == false ? snap.blackPlayer?.rankDisplay : nil)
                    ?? store.spectate.activeSpectatingRoom?.blackPlayer?.rankDisplay ?? ""
                let wRank = (snap.whitePlayer?.rankDisplay.isEmpty == false ? snap.whitePlayer?.rankDisplay : nil)
                    ?? store.spectate.activeSpectatingRoom?.whitePlayer?.rankDisplay ?? ""
                let bUID = snap.blackPlayer?.uid
                    ?? snap.rule?.blackUID
                    ?? store.spectate.activeSpectatingRoom?.blackPlayer?.uid
                    ?? 0
                let wUID = snap.whitePlayer?.uid
                    ?? snap.rule?.whiteUID
                    ?? store.spectate.activeSpectatingRoom?.whitePlayer?.uid
                    ?? 0
                clockBar.blackSeat.update(
                    name: bName,
                    rank: bRank,
                    isMe: false,
                    captures: spBoard.blackCaptures,
                    isActive: !snap.isGameOver && activeTurn == .black,
                    clock: snap.clocks.black,
                    statusFallback: snap.isGameOver ? "对局已结束" : "等待计时"
                )
                clockBar.whiteSeat.update(
                    name: wName,
                    rank: wRank,
                    isMe: false,
                    captures: spBoard.whiteCaptures,
                    isActive: !snap.isGameOver && activeTurn == .white,
                    clock: snap.clocks.white,
                    statusFallback: snap.isGameOver ? "对局已结束" : "等待计时"
                )
                clockBar.blackSeat.onTap = bUID > 0 ? { [weak self] in
                    guard let self else { return }
                    self.presentPlayerProfile(anchorView: self.clockBar.blackSeat, uid: bUID, name: bName, rank: bRank, opponentUID: wUID, isBlackSeat: true)
                } : nil
                clockBar.whiteSeat.onTap = wUID > 0 ? { [weak self] in
                    guard let self else { return }
                    self.presentPlayerProfile(anchorView: self.clockBar.whiteSeat, uid: wUID, name: wName, rank: wRank, opponentUID: bUID, isBlackSeat: false)
                } : nil
            }
        }

        roomsEmptyLabel.isHidden = !store.spectate.broadcastRooms.isEmpty
        syncRoomsTableSelection()
    }

    private func syncRoomsTableSelection() {
        let desiredRow: Int?
        if store.play.playMode == .spectating,
           let activeRoom = store.spectate.activeSpectatingRoom {
            desiredRow = store.spectate.broadcastRooms.firstIndex(where: { $0.id == activeRoom.id })
        } else {
            desiredRow = nil
        }

        let currentRow = roomsTable.selectedRow
        if let desiredRow {
            guard currentRow != desiredRow else { return }
            isUpdatingRoomsTableSelection = true
            roomsTable.selectRowIndexes(IndexSet(integer: desiredRow), byExtendingSelection: false)
            isUpdatingRoomsTableSelection = false
        } else if currentRow >= 0 {
            isUpdatingRoomsTableSelection = true
            roomsTable.deselectAll(nil)
            isUpdatingRoomsTableSelection = false
        }
    }

    // MARK: - Actions

    @objc private func inspectorSegmentChanged() {
        let idx = inspectorSegment.selectedSegment
        analysisPane.isHidden = idx != 0
        lobbyPane.isHidden = idx != 1
        chatPane.isHidden = idx != 2
        spectatorsPane.isHidden = idx != 3
        if idx == 1, store.context.isConnectedFGW {
            Task {
                if !store.spectate.isLoadingRooms, store.spectate.isBroadcastRoomsStale {
                    await store.spectate.loadBroadcastRooms(filter: store.spectate.broadcastFilter)
                }
                await store.play.refreshFieldOnlineCountsIfNeeded()
            }
        }
    }

    @objc private func toggleDualAnalysisCollapsed() {
        isDualAnalysisCollapsed.toggle()
        UserDefaults.standard.set(isDualAnalysisCollapsed, forKey: Self.dualAnalysisCollapsedKey)
        applyDualAnalysisCollapseState()
    }

    private func applyDualAnalysisCollapseState() {
        dualAnalysisBodyStack.isHidden = isDualAnalysisCollapsed
        dualAnalysisCollapseBtn.title = isDualAnalysisCollapsed ? "展开" : "收起"
        dualAnalysisCollapseBtn.image = NSImage(
            systemSymbolName: isDualAnalysisCollapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: dualAnalysisCollapseBtn.title
        )
    }

    @objc private func toggleAutoAnalyze() {
        store.settings.toggleAutoAnalyzeEveryMove()
    }

    @objc private func toggleLocalAnalyze() {
        store.settings.toggleLocalAnalysisEnabled()
    }

    @objc private func toggleRemoteAnalyze() {
        store.settings.toggleRemoteAnalysisEnabled()
    }

    @objc private func openKataQuickConfigPopover() {
        activeQuickConfigPopover?.performClose(nil)
        activeQuickConfigPopover = KataGoQuickConfigPopoverController.present(from: kataQuickConfigBtn, store: store)
    }

    @objc private func overlaySourceChanged() {
        let src = PlayOverlaySource(rawValue: overlayPopup.indexOfSelectedItem) ?? .localCandidatesAndTerritory
        store.play.setPlayOverlaySource(src)
    }

    @objc private func resetInspectedTurn() {
        store.play.inspectPlayTurn(nil)
    }

    @objc private func forceRefreshDualAnalysis() {
        store.play.schedulePlayDualMoveAnalysis(forceCurrent: true)
    }

    @objc private func togglePlayPonder() {
        store.play.togglePlayPonder()
    }

    @objc private func handlePlayRegionButton() {
        if store.play.playAnalysisRegion != nil && !store.play.isSelectingPlayRegion {
            store.play.setPlayAnalysisRegion(nil)
        } else {
            store.play.toggleSelectingPlayRegion()
        }
    }

    @objc private func showOverlayLayersMenu() {
        let menu = NSMenu()
        let policyItem = NSMenuItem(title: "先验概率热图 (Policy)", action: #selector(togglePolicyHeatmap), keyEquivalent: "")
        policyItem.target = self
        policyItem.state = store.context.showPolicyHeatmap ? .on : .off
        menu.addItem(policyItem)

        let stdevItem = NSMenuItem(title: "归属波动光晕 (Stdev)", action: #selector(toggleOwnershipStdev), keyEquivalent: "")
        stdevItem.target = self
        stdevItem.state = store.context.showOwnershipStdev ? .on : .off
        menu.addItem(stdevItem)

        let deadItem = NSMenuItem(title: "死子标记 (×)", action: #selector(toggleDeadStoneMarkers), keyEquivalent: "")
        deadItem.target = self
        deadItem.state = store.context.showDeadStoneMarkers ? .on : .off
        menu.addItem(deadItem)

        let origin = NSPoint(x: 0, y: layersMenuBtn.bounds.height + 2)
        menu.popUp(positioning: nil, at: origin, in: layersMenuBtn)
    }

    @objc private func togglePolicyHeatmap() {
        store.settings.setShowPolicyHeatmap(!store.context.showPolicyHeatmap)
    }

    @objc private func toggleOwnershipStdev() {
        store.settings.setShowOwnershipStdev(!store.context.showOwnershipStdev)
    }

    @objc private func toggleDeadStoneMarkers() {
        store.settings.setShowDeadStoneMarkers(!store.context.showDeadStoneMarkers)
    }

    @objc private func doSandboxFinalScore() {
        Task { await store.play.computeSandboxFinalScore() }
    }

    @objc private func matchFieldChanged() {
        let idx = fieldPopup.indexOfSelectedItem
        if idx >= 0 && idx < FoxFieldConst.autoMatchFields.count {
            store.play.selectedMatchField = FoxFieldConst.autoMatchFields[idx]
            renderAll()
        }
    }

    @objc private func adjoinChanged() {
        store.play.onlyAdjoinGrade = (adjoinCheck.state == .on)
    }

    @objc private func toggleAutoMatch() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        Task { await store.play.toggleAutoMatch() }
    }

    @objc private func openChallengeModal() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        onOpenChallengeSheet()
    }

    @objc private func roomFilterChanged() {
        let filters: [BroadcastRoomFilterType] = [.homeAll, .proAndTopDan, .hotRooms, .feidao]
        let idx = max(0, min(filters.count - 1, roomFilterSegment.selectedSegment))
        Task { await store.spectate.loadBroadcastRooms(filter: filters[idx]) }
    }

    @objc private func refreshRooms() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        Task {
            await store.spectate.loadBroadcastRooms(filter: store.spectate.broadcastFilter)
            await store.play.refreshFieldOnlineCounts()
        }
    }

    @objc private func roomTableClicked() {
        let row = roomsTable.clickedRow
        guard row >= 0, row < store.spectate.broadcastRooms.count else { return }
        let room = store.spectate.broadcastRooms[row]
        Task { await store.spectate.spectateRoom(room) }
    }

    @objc private func roomTableDoubleClicked() {
        let row = roomsTable.clickedRow >= 0 ? roomsTable.clickedRow : roomsTable.selectedRow
        guard row >= 0, row < store.spectate.broadcastRooms.count else { return }
        let room = store.spectate.broadcastRooms[row]
        Task { await store.spectate.spectateRoom(room, forceReenter: true) }
    }

    @objc private func sendChat() {
        let txt = chatInputField.stringValue
        guard !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        chatInputField.stringValue = ""
        Task { await store.spectate.sendRoomChat(text: txt) }
    }

    @objc private func changeSandboxSize() {
        let index = boardSizePopup.indexOfSelectedItem
        guard Self.sandboxSizes.indices.contains(index) else { return }
        let size = Self.sandboxSizes[index]
        let current = store.play.sandboxEngine.boardSize
        guard size != current else { return }
        if let selected = Self.sandboxSizes.firstIndex(of: current) {
            boardSizePopup.selectItem(at: selected)
        }
        requestSandboxReset(to: size)
    }

    private func requestSandboxReset(to newSize: Int? = nil) {
        let play = store.play
        guard play.playMode == .sandbox else { return }
        let moves = play.sandboxMoves
        let size = play.sandboxEngine.boardSize
        guard !moves.isEmpty else {
            if let newSize { play.clearSandbox(boardSize: newSize) }
            return
        }
        confirmDestructiveAction(
            title: newSize.map { "切换到 \($0) 路棋盘？" } ?? "清空棋盘？",
            detail: "当前棋局的 \(moves.count) 手记录将被清除，操作无法撤销。",
            action: newSize == nil ? "清空棋盘" : "清空并切换"
        ) { [weak self] in
            guard let self, self.view.window != nil, play.playMode == .sandbox else { return }
            guard play.sandboxMoves == moves, play.sandboxEngine.boardSize == size else {
                self.store.context.showToast("棋局已变化，已保留当前棋盘")
                return
            }
            play.clearSandbox(boardSize: newSize)
        }
    }

    @objc private func changeLocalGTPMode() {
        let mode = LocalGTPOpponentMode(rawValue: localGTPPopup.indexOfSelectedItem) ?? .off
        store.play.setLocalGTPMode(mode)
    }

    @objc private func doSandboxUndo() { store.play.undoSandboxMove() }
    @objc private func doSandboxPass() { store.play.passSandbox() }
    @objc private func doSandboxClear() { requestSandboxReset() }
    @objc private func doSandboxLocalKata() { Task { await store.play.runSandboxLocalKataGoAnalysis() } }
    @objc private func doSandboxJudge() { Task { await store.play.runSandboxKataGoJudgment() } }
    @objc private func doSendToArchive() { store.sendCurrentPlayBoardToArchive() }

    @objc private func toggleShowMoveNums() { store.settings.toggleShowMoveNumbers() }
    @objc private func toggleConfirmMove() { store.settings.toggleRequireMoveConfirm() }

    @objc private func doLivePass() { Task { await store.play.sendLivePass() } }
    @objc private func doLiveUndo() { Task { await store.play.sendLiveUndo() } }
    @objc private func doLiveScoring() { Task { await store.play.sendLiveScoring() } }
    @objc private func doLiveDraw() { Task { await store.play.sendLiveDraw() } }
    @objc private func doLiveRemoteAndRoomJudge() {
        Task {
            await store.play.runSandboxKataGoJudgment()
            if !(store.play.liveSnapshot?.isGameOver ?? true) {
                await store.play.sendLiveJudgment()
            }
        }
    }
    @objc private func doLiveAIJudge() { Task { await store.play.sendLiveAIJudge() } }
    @objc private func doLiveRematch() { Task { await store.play.sendLiveRematch() } }
    @objc private func doLeaveRoom() { Task { await store.play.leaveActiveRoomBackToSandbox() } }

    @objc private func doSpectateFirst() { store.play.inspectPlayTurn(0) }
    @objc private func doSpectateBack10() { store.play.stepSpectateTurn(by: -10) }
    @objc private func doSpectatePrev() { store.play.stepSpectateTurn(by: -1) }
    @objc private func doSpectateNext() { store.play.stepSpectateTurn(by: 1) }
    @objc private func doSpectateFwd10() { store.play.stepSpectateTurn(by: 10) }
    @objc private func doSpectateLast() { store.play.seekSpectateToLive() }
    @objc private func doSpectatorClicked() {
        let row = spectatorsTable.clickedRow
        guard row >= 0, row < store.spectate.roomSpectators.count else { return }
        let spec = store.spectate.roomSpectators[row]
        guard spec.uid > 0 else { return }
        let anchorView = spectatorsTable.rowView(atRow: row, makeIfNecessary: false) ?? spectatorsTable
        let bUID = store.play.liveSnapshot?.blackPlayer?.uid
            ?? store.play.liveSnapshot?.rule?.blackUID
            ?? store.spectate.activeSpectatingRoom?.blackPlayer?.uid
            ?? 0
        let wUID = store.play.liveSnapshot?.whitePlayer?.uid
            ?? store.play.liveSnapshot?.rule?.whiteUID
            ?? store.spectate.activeSpectatingRoom?.whitePlayer?.uid
            ?? 0
        let opponentUID: Int64 = (spec.uid == bUID) ? wUID : (spec.uid == wUID ? bUID : 0)
        presentPlayerProfile(
            anchorView: anchorView,
            uid: spec.uid,
            name: spec.displayName,
            rank: spec.rankDisplay,
            opponentUID: opponentUID,
            isBlackSeat: spec.uid == bUID
        )
    }

    @objc private func spectateSliderMoved() {
        guard !isUpdatingSpectateSlider else { return }
        store.play.inspectPlayTurn(spectateSlider.integerValue)
    }

    private func presentPlayerProfile(
        anchorView: NSView,
        uid: Int64,
        name: String,
        rank: String,
        opponentUID: Int64,
        isBlackSeat: Bool
    ) {
        playerProfilePopover?.close()
        let vc = PlayerProfilePopoverController(
            store: store,
            uid: uid,
            fallbackName: name,
            fallbackRank: rank,
            opponentUID: opponentUID,
            isBlackSeat: isBlackSeat
        ) { [weak self] game in
            guard let self else { return }
            self.playerProfilePopover?.close()
            self.store.context.onRequestSwitchWorkspace?(.archive)
            Task { await self.store.archive.openChessBook(game) }
        }
        let pop = NSPopover()
        pop.contentViewController = vc
        pop.behavior = .transient
        pop.contentSize = NSSize(width: 380, height: 420)
        pop.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        playerProfilePopover = pop
    }

    @objc private func doLiveResign() {
        guard store.play.canResignLiveGame, let room = store.play.liveSnapshot?.roomKey else { return }
        confirmDestructiveAction(
            title: "确认认输？",
            detail: "认输后本局将立即结算并结束对局。",
            action: "认输"
        ) { [weak self] in
            guard let self, self.view.window != nil else { return }
            Task { await self.store.play.sendLiveResign(in: room) }
        }
    }

    private func confirmDestructiveAction(
        title: String, detail: String, action: String, onConfirm: @escaping @MainActor () -> Void
    ) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        let cancel = alert.addButton(withTitle: "取消")
        let confirm = alert.addButton(withTitle: action)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { onConfirm() }
        }
    }

    @objc private func doConfirmPendingMove() {
        store.play.confirmPendingLiveMove()
    }

    @objc private func doCancelPendingMove() {
        store.play.cancelPendingLiveMove()
    }

    @objc private func doLiveMoreActions(_ sender: NSButton) {
        let menu = NSMenu()
        let isOver = store.play.liveSnapshot?.isGameOver ?? false
        let moveCount = store.play.liveSnapshot?.moves.count ?? 0

        let syncItem = NSMenuItem(title: "同步双方权威计时", action: #selector(doSyncLiveCountdown), keyEquivalent: "")
        syncItem.target = self
        menu.addItem(syncItem)

        if !isOver && moveCount >= 1 {
            let admitItem = NSMenuItem(title: "发起劝降 (Admit Win)", action: #selector(doLiveAdmitWin), keyEquivalent: "")
            admitItem.target = self
            menu.addItem(admitItem)

            let forceItem = NSMenuItem(title: "申请强制点目", action: #selector(doLiveForceCalculate), keyEquivalent: "")
            forceItem.target = self
            menu.addItem(forceItem)
        }
        if isOver {
            let cancelRematchItem = NSMenuItem(title: "取消再来一局请求", action: #selector(doCancelLiveRematch), keyEquivalent: "")
            cancelRematchItem.target = self
            menu.addItem(cancelRematchItem)
        }
        if let cap = store.play.liveSnapshot?.capitalMultiEvent, case .started = cap.phase {
            menu.addItem(.separator())
            for mult: Int32 in [1, 2, 4] {
                let item = NSMenuItem(title: "押注倍率：\(mult) 倍", action: #selector(doSelectCapitalMulti(_:)), keyEquivalent: "")
                item.target = self
                item.tag = Int(mult)
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func doSyncLiveCountdown() { Task { await store.play.syncLiveCountdown() } }
    @objc private func doLiveAdmitWin() { Task { await store.play.sendLiveAdmitWin() } }
    @objc private func doLiveForceCalculate() { Task { await store.play.sendLiveForceCalculate() } }
    @objc private func doCancelLiveRematch() { Task { await store.play.cancelLiveRematch() } }
    @objc private func doSelectCapitalMulti(_ sender: NSMenuItem) {
        let mult = Int32(max(1, sender.tag))
        Task { await store.play.selectLiveCapitalMulti(mult) }
    }

    @objc private func doSpectateInteractMenu(_ sender: NSButton) {
        let menu = NSMenu()

        func addItem(_ title: String, action: Selector, tag: Int = 0) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            menu.addItem(item)
        }

        addItem("重新同步观战盘面 (102)", action: #selector(doSpectateRefreshRoom))
        addItem("查看房间人数与押分概况 (121)", action: #selector(doSpectateShareInfo))
        menu.addItem(.separator())
        addItem("查询本局押分态势 (20041)", action: #selector(doSpectateFetchSupport))
        addItem("押黑方 1,000 野狐币", action: #selector(doSpectateBetBlack))
        addItem("押白方 1,000 野狐币", action: #selector(doSpectateBetWhite))
        menu.addItem(.separator())
        addItem("查询竞猜投票 (20073)", action: #selector(doSpectateFetchVote))
        addItem("免费投票 · 选项 A", action: #selector(doSpectateVoteChoice(_:)), tag: Int(VoteChoiceType.choiceA.rawValue))
        addItem("免费投票 · 选项 B", action: #selector(doSpectateVoteChoice(_:)), tag: Int(VoteChoiceType.choiceB.rawValue))
        addItem("免费投票 · 选项 C", action: #selector(doSpectateVoteChoice(_:)), tag: Int(VoteChoiceType.choiceC.rawValue))
        menu.addItem(.separator())
        for emoji in MagicEmojiType.allCases {
            addItem("发送魔法表情：\(emoji.displayName)", action: #selector(doSpectateMagicEmoji(_:)), tag: Int(emoji.rawValue))
        }
        menu.addItem(.separator())
        addItem("切换云端棋盘皮肤 (20093)", action: #selector(doSpectateCycleSkin))
        addItem("查看冠军打赏与榜单 (30071)", action: #selector(doSpectateChampionInfo))
        addItem("发送房间红包 1,000 币 / 5 份 (20080)", action: #selector(doSpectateRedPacket))

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func doSpectateRefreshRoom() { Task { await store.spectate.refreshSpectateRoomInfo() } }
    @objc private func doSpectateShareInfo() { Task { await store.spectate.fetchSpectateShareInfo() } }
    @objc private func doSpectateFetchSupport() { Task { await store.spectate.fetchRoomSupportBetInfo() } }
    @objc private func doSpectateBetBlack() { Task { await store.spectate.placeRoomSupportBet(blackSide: true) } }
    @objc private func doSpectateBetWhite() { Task { await store.spectate.placeRoomSupportBet(blackSide: false) } }
    @objc private func doSpectateFetchVote() { Task { await store.spectate.fetchRoomVoteInfo() } }
    @objc private func doSpectateVoteChoice(_ sender: NSMenuItem) {
        let choice = VoteChoiceType(rawValue: Int32(sender.tag)) ?? .choiceA
        Task { await store.spectate.submitRoomVote(choice: choice) }
    }
    @objc private func doSpectateMagicEmoji(_ sender: NSMenuItem) {
        let emoji = MagicEmojiType(rawValue: Int32(sender.tag)) ?? .baoquan
        Task { await store.spectate.sendRoomMagicEmoji(emoji) }
    }
    @objc private func doSpectateCycleSkin() { Task { await store.spectate.fetchBoardSkinsAndSelectNext() } }
    @objc private func doSpectateChampionInfo() { Task { await store.spectate.loadChampionGiftsAndTopList() } }
    @objc private func doSpectateRedPacket() { Task { await store.spectate.sendRoomRedPacket() } }

    @objc private func handlePromptAccept() {
        guard let kind = activePromptKind else { return }
        Task {
            switch kind {
            case .activeGameLock: await store.play.reconnectPendingGameLock()
            case .matchConfirm: await store.play.answerAutoMatchConfirm(accept: true)
            case .ruleConfirm: await store.play.answerGameRuleConfirm(accept: true)
            case .autoInviteMakeRule: await store.play.answerAutoInviteMakeRule(accept: true)
            case .undo: await store.play.answerLiveUndo(accept: true)
            case .scoring: await store.play.answerLiveScoring(accept: true)
            case .draw: await store.play.answerLiveDraw(accept: true)
            case .admitWin: await store.play.answerLiveAdmitWin(accept: true)
            case .rematch: await store.play.answerLiveRematch(accept: true)
            case .capitalMulti: await store.play.selectLiveCapitalMulti(2)
            }
        }
    }

    @objc private func handlePromptDecline() {
        guard let kind = activePromptKind else { return }
        Task {
            switch kind {
            case .activeGameLock: store.play.dismissPendingGameLock()
            case .matchConfirm: await store.play.answerAutoMatchConfirm(accept: false)
            case .ruleConfirm: await store.play.answerGameRuleConfirm(accept: false)
            case .autoInviteMakeRule: await store.play.answerAutoInviteMakeRule(accept: false)
            case .undo: await store.play.answerLiveUndo(accept: false)
            case .scoring: await store.play.answerLiveScoring(accept: false)
            case .draw: await store.play.answerLiveDraw(accept: false)
            case .admitWin: await store.play.answerLiveAdmitWin(accept: false)
            case .rematch: await store.play.answerLiveRematch(accept: false)
            case .capitalMulti: await store.play.selectLiveCapitalMulti(1)
            }
        }
    }
}

// MARK: - Table Views (Move Steps / Rooms / Chat / Spectators)

extension PlayViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === moveStepsTable { return store.play.orderedPlayStepAnalyses.count }
        if tableView === roomsTable { return store.spectate.broadcastRooms.count }
        if tableView === chatTable { return store.spectate.roomChatMessages.count }
        if tableView === spectatorsTable { return store.spectate.roomSpectators.count }
        return 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === moveStepsTable {
            let rows = store.play.orderedPlayStepAnalyses
            guard row < rows.count else { return nil }
            let step = rows[row]
            let prev = store.play.playMoveAnalyses[step.turnNumber - 1]
            let locDelta = step.localDelta(from: prev)
            let remDelta = step.remoteDelta(from: prev)

            let cell = NSView()
            let titleLbl = UIFactory.label(step.moveTitle, size: 11.5, weight: .bold, monospacedDigits: true)

            let badgeText: String
            let badgeColor: NSColor
            if let d = locDelta ?? remDelta {
                badgeText = "\(d.grade.rawValue) \(formatSigned(d.moverWinRateDelta, suffix: "%"))"
                switch d.grade {
                case .topChoice, .good: badgeColor = StudioTheme.jade
                case .normal: badgeColor = StudioTheme.indigo
                case .inaccuracy: badgeColor = StudioTheme.amber
                case .mistake, .blunder: badgeColor = StudioTheme.vermilion
                @unknown default: badgeColor = StudioTheme.indigo
                }
            } else {
                badgeText = (step.local != nil || step.remote != nil) ? "已评估" : "分析中…"
                badgeColor = StudioTheme.tertiaryText
            }
            let deltaLbl = UIFactory.label(badgeText, size: 11, weight: .semibold, color: badgeColor, monospacedDigits: true)
            let topRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [titleLbl, UIFactory.spacer(), deltaLbl])

            let localText: String
            if let loc = step.local {
                let dPart = locDelta.map { " (Δ\(formatSigned($0.moverWinRateDelta, suffix: "%"))/\(formatSigned($0.moverScoreLeadDelta, suffix: "目")))" } ?? ""
                localText = String(format: "本地: 黑%.1f%% %@%@", loc.blackWinRatePercent, formatLead(loc.blackScoreLead), dPart)
            } else {
                localText = step.localErrorNote.map { "本地: \($0)" }
                    ?? (!store.context.localAnalysisEnabled ? "本地: 已暂停" : "本地: 计算中…")
            }

            let remoteText: String
            if let rem = step.remote {
                let dPart = remDelta.map { " (Δ\(formatSigned($0.moverWinRateDelta, suffix: "%"))/\(formatSigned($0.moverScoreLeadDelta, suffix: "目")))" } ?? ""
                remoteText = String(format: "远端: 黑%.1f%% %@%@", rem.blackWinRatePercent, formatLead(rem.blackScoreLead), dPart)
            } else {
                remoteText = step.remoteErrorNote.map { "远端: \($0)" }
                    ?? (!store.context.remoteAnalysisEnabled ? "远端: 已关闭" : "远端: 计算中…")
            }

            let locRowLbl = UIFactory.label(localText, size: 10.5, color: StudioTheme.jade, monospacedDigits: true)
            let remRowLbl = UIFactory.label(remoteText, size: 10.5, color: StudioTheme.indigo, monospacedDigits: true)
            let stack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [topRow, locRowLbl, remRowLbl])
            topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            cell.addAutoLayoutSubview(stack)
            stack.pinEdges(to: cell, insets: .init(top: 4, left: 6, bottom: 4, right: 6))
            return cell
        }

        if tableView === roomsTable {
            let room = store.spectate.broadcastRooms[row]
            let cell = NSView()
            let b = room.blackPlayer
            let w = room.whitePlayer
            let matchup = UIFactory.label(
                "\(b?.nick ?? "黑") (\(b?.rankDisplay ?? ""))  vs  \(w?.nick ?? "白") (\(w?.rankDisplay ?? ""))",
                size: 12,
                weight: .semibold
            )
            var metaParts: [String] = [room.stateDisplay]
            if let progress = room.progressSummary {
                metaParts.append(progress)
            }
            if let wr = room.blackWinratePercent {
                metaParts.append("黑胜率 \(wr)%")
            }
            metaParts.append("\(room.obCount) 人观战")
            let meta = UIFactory.label(
                metaParts.joined(separator: " · "),
                size: 11,
                color: StudioTheme.secondaryText,
                monospacedDigits: true
            )
            let stack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [matchup, meta])
            cell.addAutoLayoutSubview(stack)
            stack.pinEdges(to: cell, insets: .init(top: 6, left: 6, bottom: 6, right: 6))
            return cell
        }

        if tableView === chatTable {
            let msg = store.spectate.roomChatMessages[row]
            let cell = NSView()
            let header = UIFactory.label(
                "\(msg.senderName.isEmpty ? "棋友 \(msg.senderUID)" : msg.senderName)：",
                size: 11,
                weight: .semibold,
                color: StudioTheme.jade
            )
            let body = UIFactory.label(msg.content, size: 12, lines: 2)
            let stack = UIFactory.vStack(spacing: 1, alignment: .leading, views: [header, body])
            cell.addAutoLayoutSubview(stack)
            stack.pinEdges(to: cell, insets: .init(top: 4, left: 4, bottom: 4, right: 4))
            return cell
        }

        let spec = store.spectate.roomSpectators[row]
        let cell = NSView()
        let blackUID = store.play.liveSnapshot?.blackPlayer?.uid
            ?? store.play.liveSnapshot?.rule?.blackUID
            ?? store.spectate.activeSpectatingRoom?.blackPlayer?.uid
            ?? 0
        let whiteUID = store.play.liveSnapshot?.whitePlayer?.uid
            ?? store.play.liveSnapshot?.rule?.whiteUID
            ?? store.spectate.activeSpectatingRoom?.whitePlayer?.uid
            ?? 0

        var tags: [String] = []
        if spec.uid > 0 && spec.uid == blackUID { tags.append("黑方") }
        else if spec.uid > 0 && spec.uid == whiteUID { tags.append("白方") }
        if !spec.countryDisplay.isEmpty { tags.append(spec.countryDisplay) }
        if spec.occupation > 0 { tags.append("职") }
        if spec.aiCertification > 0 { tags.append("AI") }
        if spec.amateurCertification > 0 { tags.append("业\(spec.amateurCertification)") }
        if spec.isGM { tags.append("GM") }
        if spec.vipLevel > 0 { tags.append("V\(spec.vipLevel)") }
        else if spec.memberType > 0 { tags.append("会员") }

        let nameText = spec.displayName
        let nameLabel = UIFactory.label(nameText, size: 12, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var topViews: [NSView] = [nameLabel]
        if !tags.isEmpty {
            let tagLbl = UIFactory.label(tags.joined(separator: "·"), size: 10, weight: .medium, color: StudioTheme.indigo)
            tagLbl.setContentCompressionResistancePriority(.required, for: .horizontal)
            topViews.append(tagLbl)
        }
        topViews.append(UIFactory.spacer())
        let rankLbl = UIFactory.label(
            spec.rankDisplay,
            size: 11.5,
            weight: .semibold,
            color: spec.occupation > 0 ? StudioTheme.amber : StudioTheme.jade,
            monospacedDigits: true
        )
        rankLbl.setContentCompressionResistancePriority(.required, for: .horizontal)
        topViews.append(rankLbl)
        let topRow = UIFactory.hStack(spacing: 5, alignment: .centerY, views: topViews)

        var subParts: [String] = []
        if spec.status != .idle {
            subParts.append(spec.status.displayName)
        }
        if !spec.recordDisplay.isEmpty {
            subParts.append(spec.recordDisplay)
        }
        if spec.money > 0 {
            subParts.append("狐币 \(spec.money)")
        }
        if !spec.globalName.isEmpty && spec.globalName != spec.nickname {
            subParts.append(spec.globalName)
        }
        if subParts.isEmpty {
            subParts.append("UID \(spec.uid)")
        }
        let subLabel = UIFactory.label(subParts.joined(separator: " · "), size: 10.5, color: StudioTheme.secondaryText, monospacedDigits: true)
        subLabel.lineBreakMode = .byTruncatingTail

        let stack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [topRow, subLabel])
        topRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        subLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        cell.addAutoLayoutSubview(stack)
        stack.pinEdges(to: cell, insets: .init(top: 5, left: 6, bottom: 5, right: 6))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tv = notification.object as? NSTableView else { return }
        if tv === moveStepsTable {
            guard !isUpdatingMoveTableSelection else { return }
            let row = moveStepsTable.selectedRow
            let rows = store.play.orderedPlayStepAnalyses
            guard row >= 0, row < rows.count else { return }
            store.play.inspectPlayTurn(rows[row].turnNumber)
            return
        }
        if tv === roomsTable {
            // Selection alone only highlights the row; entering a room requires an explicit click/double-click
            // so keyboard navigation or list refreshes never trigger multiple room entries.
            return
        }
    }
}
