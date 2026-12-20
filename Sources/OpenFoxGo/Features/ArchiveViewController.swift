import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import YehuGoKit

/// Review Room ViewController (`查看棋谱` room):
/// Interactive SGF replay, variation exploration, KataGo local/remote evaluation,
/// full-game scan, winrate curve, HumanSL rank estimation, Tsumego framing & Photo OCR.
@MainActor
final class ArchiveViewController: NSViewController {
    private let store: AppStore
    private var cancellables = Set<AnyCancellable>()

    // Top Room Header
    private let headerTitle = UIFactory.label("空白复盘房间 · 点击「打开 SGF…」或拖入 .sgf 文件", size: 14, weight: .semibold)
    private let headerSubtitle = UIFactory.label("支持点击棋盘任意空点进入「试下变化」，或调用本地 KataGo 深度复盘", size: 12, color: StudioTheme.secondaryText)
    private let openSGFBtn = UIFactory.button(title: "打开 SGF…", symbol: "folder", controlSize: .small)
    private let exportSGFBtn = UIFactory.button(title: "导出 SGF…", symbol: "square.and.arrow.down", controlSize: .small)
    private let variationPill = PillBadge(text: "试下分支", color: StudioTheme.amber)
    private let variationSaveBtn = UIFactory.button(title: "存为分支", symbol: "arrow.triangle.branch", prominent: true, controlSize: .small, tint: StudioTheme.jade)
    private let variationUndoBtn = UIFactory.button(title: "悔一手", symbol: "arrow.uturn.backward", controlSize: .small)
    private let variationResetBtn = UIFactory.button(title: "回到主线", symbol: "arrow.uturn.left.circle.fill", prominent: true, controlSize: .small, tint: StudioTheme.amber)
    private let deleteBranchBtn = UIFactory.button(title: "删分支", symbol: "trash", destructive: true, controlSize: .small)
    private let boardView = GoBoardCanvasView()

    // Variation Tree, SGF Node Comment (`C[]`) & Board Markup (`TR`/`SQ`/`CR`/`LB`) Editor Bar
    private let branchPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let branchCountPill = PillBadge(text: "主线", color: StudioTheme.secondaryText)
    private let markupSegment = NSSegmentedControl(
        labels: SGFBoardMarkupTool.allCases.map(\.displayName),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let clearMarkupBtn = UIFactory.button(title: "清标", controlSize: .mini)
    private let commentField = UIFactory.textField(placeholder: "当前手 SGF 批注 C[]（回车保存）…", controlSize: .small)
    private let saveCommentBtn = UIFactory.button(title: "保存批注", controlSize: .mini, tint: StudioTheme.indigo)
    private let prevBlunderBtn = UIFactory.button(title: "上一恶手", symbol: "chevron.left.2", controlSize: .small, tint: StudioTheme.vermilion)
    private let nextBlunderBtn = UIFactory.button(title: "下一恶手", symbol: "chevron.right.2", controlSize: .small, tint: StudioTheme.vermilion)

    // Transport scrubber & Auto-Play
    private var backwardButtons: [NSButton] = []
    private var forwardButtons: [NSButton] = []
    private let moveSlider = NSSlider()
    private let moveCounterLabel = UIFactory.label("0 / 0", size: 12, weight: .semibold, monospacedDigits: true)
    private let autoPlayBtn = UIFactory.button(title: "自动", symbol: "play.fill", controlSize: .small)
    private let autoSpeedPopup = NSPopUpButton()
    private let playbackSpeeds = [0.5, 1.0, 1.5, 2.0, 3.0]
    private let captureLabel = UIFactory.label("提子 黑 0 · 白 0", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)

    // AI Analysis Strip beneath board
    private let blackWinTile = MetricCardView(title: "本地 KataGo (黑胜率 / 目差)", value: "—", accent: StudioTheme.jade)
    private let whiteWinTile = MetricCardView(title: "远端云分析 (黑胜率 / 目差)", value: "—", accent: StudioTheme.indigo)
    private let leadTile = MetricCardView(title: "本手变化 Δ (本地 / 远端)", value: "—", accent: StudioTheme.amber)
    private let winRateChart = WinRateCurveCanvasView()
    private let localKataBtn = UIFactory.button(title: "本地 KataGo 分析", symbol: "cpu", prominent: true, controlSize: .small, tint: StudioTheme.indigo)
    private let localFullScanBtn = UIFactory.button(title: "本地全盘扫描", symbol: "waveform.path.ecg", controlSize: .small, tint: StudioTheme.jade)
    private let kataQuickConfigBtn = UIFactory.button(title: "引擎配置", symbol: "gearshape", controlSize: .small, tint: StudioTheme.jade)
    private var activeQuickConfigPopover: NSPopover?
    private let archiveAutoCheck = NSButton(checkboxWithTitle: "自动", target: nil, action: nil)
    private let localAutoCheck = NSButton(checkboxWithTitle: "本地AI", target: nil, action: nil)
    private let remoteAutoCheck = NSButton(checkboxWithTitle: "远端云", target: nil, action: nil)
    private let kataBtn = UIFactory.button(title: "云端形势", symbol: "sparkles", controlSize: .small)
    private let jueyiBtn = UIFactory.button(title: "绝艺曲线", symbol: "chart.xyaxis.line", controlSize: .small)
    private let ocrBtn = UIFactory.button(title: "拍照识谱…", symbol: "camera.viewfinder", controlSize: .small)
    private let exportAnnotatedBtn = UIFactory.button(title: "导出评注SGF", symbol: "doc.badge.plus", controlSize: .small, tint: StudioTheme.indigo)
    private let showMoveNumsCheck = NSButton(checkboxWithTitle: "显示手数", target: nil, action: nil)

    // Advanced KataGo controls (Ponder, Region, Find Alternatives, Multi-select Board Overlays, Collapsible Review Summary)
    private let ponderBtn = UIFactory.button(title: "后台思考", symbol: "brain", controlSize: .small, tint: StudioTheme.jade)
    private let regionBtn = UIFactory.button(title: "局部框选", symbol: "rectangle.dashed", controlSize: .small, tint: StudioTheme.indigo)
    private let findAlternativesBtn = UIFactory.button(title: "找其他下法", symbol: "arrow.triangle.branch", controlSize: .small, tint: StudioTheme.indigo)
    private let tsumegoFrameBtn = UIFactory.button(title: "死活框定", symbol: "viewfinder", controlSize: .small, tint: StudioTheme.jade)
    private let rankEstimateBtn = UIFactory.button(title: "棋力估算", symbol: "graduationcap", controlSize: .small, tint: StudioTheme.amber)
    private let reviewQueueBtn = UIFactory.button(title: "后台队列", symbol: "tray.full", controlSize: .small, tint: StudioTheme.indigo)
    private let candidatesCheck = NSButton(checkboxWithTitle: "选点", target: nil, action: nil)
    private let territoryCheck = NSButton(checkboxWithTitle: "领地", target: nil, action: nil)
    private let policyCheck = NSButton(checkboxWithTitle: "Policy", target: nil, action: nil)
    private let stdevCheck = NSButton(checkboxWithTitle: "不确定度", target: nil, action: nil)
    private let deadStoneCheck = NSButton(checkboxWithTitle: "死子", target: nil, action: nil)
    private let reviewToggleBtn = UIFactory.button(title: "复盘报告 ▸", symbol: "chart.bar.doc.horizontal", controlSize: .small, tint: StudioTheme.amber)
    private let reviewPanelCard = CardView()
    private let reviewBlackLabel = UIFactory.label("黑方：暂无足够步数评估", size: 11, weight: .medium, monospacedDigits: true)
    private let reviewWhiteLabel = UIFactory.label("白方：暂无足够步数评估", size: 11, weight: .medium, monospacedDigits: true)
    private let reviewPhaseLabel = UIFactory.label("", size: 10.5, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let reviewRankLabel = UIFactory.label("", size: 10.5, weight: .medium, color: StudioTheme.indigo, monospacedDigits: true)
    private let reviewBlunderStack = UIFactory.hStack(spacing: 4, alignment: .centerY, views: [])
    private let copyReviewReportBtn = UIFactory.button(title: "复制报告", symbol: "doc.on.doc", controlSize: .small)
    private var isReviewPanelExpanded: Bool = false
    nonisolated(unsafe) private var keyMonitor: Any?

    init(store: AppStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func loadView() {
        view = NSView()
        setupLayout()
        bindStore()
        installKeyboardNavigation()
        renderArchive()
    }

    private func installKeyboardNavigation() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if let window = self.view.window, window === event.window, window.isKeyWindow,
               window.attachedSheet == nil, !self.view.isHiddenOrHasHiddenAncestor,
               !(window.firstResponder is NSText), !(window.firstResponder is NSControl),
               event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
                if event.charactersIgnoringModifiers == "[" {
                    self.store.archive.jumpToPreviousBlunder()
                    return nil
                } else if event.charactersIgnoringModifiers == "]" {
                    self.store.archive.jumpToNextBlunder()
                    return nil
                }
            }
            guard let command = BoardNavigation.command(for: event, in: self.view) else { return event }
            return self.store.archive.navigateArchive(command) ? nil : event
        }
    }

    private func setupLayout() {
        let root = NSView()
        view.addAutoLayoutSubview(root)
        root.pinEdges(to: view, insets: .init(top: 12, left: 16, bottom: 14, right: 16))

        setupStudyStage(inside: root)
    }

    func triggerPhotoImport() {
        pickPhotoForOCR()
    }

    private func setupStudyStage(inside container: NSView) {
        openSGFBtn.target = self
        openSGFBtn.action = #selector(openLocalSGFDialog)
        exportSGFBtn.target = self
        exportSGFBtn.action = #selector(exportLocalSGFDialog)

        localKataBtn.target = self
        localKataBtn.action = #selector(runLocalKataGo)
        localFullScanBtn.target = self
        localFullScanBtn.action = #selector(runLocalFullScan)
        kataQuickConfigBtn.target = self
        kataQuickConfigBtn.action = #selector(openKataQuickConfigPopover)
        kataQuickConfigBtn.toolTip = "快速调节本地 KataGo 算力档位、全盘扫描步长、模型权重与棋盘叠加参数"
        archiveAutoCheck.controlSize = .small
        archiveAutoCheck.target = self
        archiveAutoCheck.action = #selector(toggleArchiveAutoAnalyze)
        archiveAutoCheck.toolTip = "开启或暂停「打谱」场景的逐手自动跟算（可在设置 → AI 与引擎中多选对弈/观战/打谱）"
        localAutoCheck.controlSize = .small
        localAutoCheck.target = self
        localAutoCheck.action = #selector(toggleLocalAnalyze)
        localAutoCheck.toolTip = "步进打谱时自动使用本地 KataGo 评估"
        remoteAutoCheck.controlSize = .small
        remoteAutoCheck.target = self
        remoteAutoCheck.action = #selector(toggleRemoteAnalyze)
        remoteAutoCheck.toolTip = "步进打谱时自动请求远端野狐云端局势（关闭后仅使用本地 KataGo）"
        kataBtn.target = self
        kataBtn.action = #selector(runKataGo)
        jueyiBtn.target = self
        jueyiBtn.action = #selector(loadJueyi)
        ocrBtn.target = self
        ocrBtn.action = #selector(pickPhotoForOCR)
        exportAnnotatedBtn.target = self
        exportAnnotatedBtn.action = #selector(exportAnnotatedSGFDialog)
        exportAnnotatedBtn.toolTip = "导出带有每手 KataGo 胜率、目差评注与主要变化图分支的 SGF 文件 (⇧⌘S)"

        ponderBtn.target = self
        ponderBtn.action = #selector(toggleArchivePonder)
        ponderBtn.toolTip = "后台持续加深算力（Pondering）分析当前复盘局面"
        regionBtn.target = self
        regionBtn.action = #selector(handleArchiveRegionButton)
        regionBtn.toolTip = "在棋盘上拖拽框选局部区域，集中算力仅分析框内变化（再次点击清除）"
        findAlternativesBtn.target = self
        findAlternativesBtn.action = #selector(findAlternativeMoves)
        findAlternativesBtn.toolTip = "使用 KataGo avoidMoves 排除当前首选变化，探索隐藏的替代下法（连续点击可逐层排除）"
        candidatesCheck.controlSize = .small
        candidatesCheck.target = self
        candidatesCheck.action = #selector(toggleArchiveCandidatesLayer)
        candidatesCheck.toolTip = "在复盘棋盘上叠加 AI 推荐候选选点"
        territoryCheck.controlSize = .small
        territoryCheck.target = self
        territoryCheck.action = #selector(toggleArchiveTerritoryLayer)
        territoryCheck.toolTip = "在复盘棋盘上叠加 AI 领地归属色块"
        policyCheck.controlSize = .small
        policyCheck.target = self
        policyCheck.action = #selector(togglePolicyHeatmap)
        policyCheck.toolTip = "显示神经网络 Policy 先验概率热力图"
        stdevCheck.controlSize = .small
        stdevCheck.target = self
        stdevCheck.action = #selector(toggleOwnershipStdev)
        stdevCheck.toolTip = "高亮领地归属不确定区域（激战/死活焦点）"
        deadStoneCheck.controlSize = .small
        deadStoneCheck.target = self
        deadStoneCheck.action = #selector(toggleDeadStoneMarkers)
        deadStoneCheck.toolTip = "根据归属度自动在死子上标注 ×"
        reviewToggleBtn.target = self
        reviewToggleBtn.action = #selector(toggleReviewPanel)
        reviewToggleBtn.toolTip = "展开 / 折叠全盘 AI 复盘统计报告（准确率、吻合率、阶段分析与恶手跳转）"
        rankEstimateBtn.target = self
        rankEstimateBtn.action = #selector(runHumanSLRankEstimate)
        rankEstimateBtn.toolTip = "使用 HumanSL 7 锚点（20k–9d）1-visit 批量估算本局双方段位与各阶段棋力"
        tsumegoFrameBtn.target = self
        tsumegoFrameBtn.action = #selector(handleTsumegoFrameButton)
        tsumegoFrameBtn.toolTip = "自动生成外围平衡活棋框，结合局部 allowMoves 与 ignorePreRootHistory 深度计算死活题（非破坏性，不改动原谱）"
        reviewQueueBtn.target = self
        reviewQueueBtn.action = #selector(showReviewQueueMenu)
        reviewQueueBtn.toolTip = "管理持久化后台多局批量复盘队列（支持断点续扫与手动暂停/恢复）"
        copyReviewReportBtn.target = self
        copyReviewReportBtn.action = #selector(copyReviewReport)

        variationSaveBtn.target = self
        variationSaveBtn.action = #selector(saveVariationBranch)
        variationSaveBtn.toolTip = "将当前试下变化永久写入 SGF 变化树"
        variationUndoBtn.target = self
        variationUndoBtn.action = #selector(undoVariation)
        variationResetBtn.target = self
        variationResetBtn.action = #selector(resetVariation)
        deleteBranchBtn.target = self
        deleteBranchBtn.action = #selector(deleteCurrentBranch)
        deleteBranchBtn.toolTip = "删除当前所在的非主线变化分支"
        variationPill.isHidden = true
        variationSaveBtn.isHidden = true
        variationUndoBtn.isHidden = true
        variationResetBtn.isHidden = true
        deleteBranchBtn.isHidden = true

        showMoveNumsCheck.controlSize = .small
        showMoveNumsCheck.target = self
        showMoveNumsCheck.action = #selector(toggleMoveNumbers)

        let titleStack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [headerTitle, headerSubtitle])
        let headerRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            titleStack,
            UIFactory.spacer(),
            variationPill,
            variationSaveBtn,
            variationUndoBtn,
            variationResetBtn,
            deleteBranchBtn,
            showMoveNumsCheck,
            openSGFBtn,
            exportSGFBtn,
            exportAnnotatedBtn,
            ocrBtn,
        ])

        // Interactive Try-Variation / Board Markup Editor, Regional Marquee Selection & SGF Drag-Drop on Board
        boardView.onSelectIntersection = { [weak self] x, y in
            self?.store.archive.handleBoardClick(x: x, y: y)
        }
        boardView.onSelectAnalysisRegion = { [weak self] crop in
            self?.store.archive.setArchiveAnalysisRegion(
                AnalysisRegionRect(minX: crop.minX, maxX: crop.maxX, minY: crop.minY, maxY: crop.maxY)
            )
        }
        boardView.onDropSGFURL = { [weak self] url in
            self?.store.archive.importLocalSGFFile(url: url)
        }

        // Transport bar + Auto-Play
        let btnFirst = UIFactory.button(title: "", symbol: "backward.end.fill", controlSize: .small, target: self, action: #selector(stepFirst))
        let btnBack10 = UIFactory.button(title: "-10", controlSize: .small, target: self, action: #selector(stepBack10))
        let btnPrev = UIFactory.button(title: "", symbol: "chevron.left", controlSize: .small, target: self, action: #selector(stepPrev))
        let btnNext = UIFactory.button(title: "", symbol: "chevron.right", controlSize: .small, target: self, action: #selector(stepNext))
        let btnFwd10 = UIFactory.button(title: "+10", controlSize: .small, target: self, action: #selector(stepFwd10))
        let btnLast = UIFactory.button(title: "", symbol: "forward.end.fill", controlSize: .small, target: self, action: #selector(stepLast))
        backwardButtons = [btnFirst, btnBack10, btnPrev]
        forwardButtons = [btnNext, btnFwd10, btnLast]
        for (button, label, shortcut) in [
            (btnFirst, "回到开局", "Home"), (btnBack10, "后退十手", "⇧←"),
            (btnPrev, "上一手", "←"), (btnNext, "下一手", "→"),
            (btnFwd10, "前进十手", "⇧→"), (btnLast, "跳到末手", "End"),
            (variationResetBtn, "回到主线", "Esc")
        ] {
            button.setAccessibilityLabel(label)
            button.toolTip = "\(label)（\(shortcut)）"
        }

        autoPlayBtn.target = self
        autoPlayBtn.action = #selector(toggleAutoPlay)
        autoSpeedPopup.addItems(withTitles: playbackSpeeds.map { "\($0)s/手" })
        autoSpeedPopup.toolTip = "自动打谱每手间隔"
        autoSpeedPopup.setAccessibilityLabel("自动打谱每手间隔")
        autoSpeedPopup.selectItem(at: 1)
        autoSpeedPopup.controlSize = .small
        autoSpeedPopup.target = self
        autoSpeedPopup.action = #selector(autoSpeedChanged)

        moveSlider.minValue = 0
        moveSlider.maxValue = 1
        moveSlider.setAccessibilityLabel("棋谱手数")
        moveSlider.toolTip = "拖动跳转至主线手数"
        moveSlider.isContinuous = true
        moveSlider.target = self
        moveSlider.action = #selector(sliderMoved)

        prevBlunderBtn.target = self
        prevBlunderBtn.action = #selector(jumpPreviousBlunder)
        prevBlunderBtn.toolTip = "跳转至上一个恶手/失着（快捷键 [）"
        nextBlunderBtn.target = self
        nextBlunderBtn.action = #selector(jumpNextBlunder)
        nextBlunderBtn.toolTip = "跳转至下一个恶手/失着（快捷键 ]）"

        let transportRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            btnFirst, btnBack10, btnPrev, moveSlider, btnNext, btnFwd10, btnLast, moveCounterLabel,
            prevBlunderBtn, nextBlunderBtn, autoPlayBtn, autoSpeedPopup
        ])

        // SGF Variation Tree, Node Comment (`C[]`) & Board Markup (`TR`/`SQ`/`CR`/`LB`) Row
        branchPopup.controlSize = .small
        branchPopup.font = .systemFont(ofSize: 11)
        branchPopup.target = self
        branchPopup.action = #selector(branchPopupSelected)
        branchPopup.toolTip = "在当前节点进入主线或已保存的变化分支"

        markupSegment.controlSize = .small
        markupSegment.selectedSegment = 0
        markupSegment.target = self
        markupSegment.action = #selector(markupToolChanged)
        markupSegment.toolTip = "切换棋盘点击工具：落子试下，或在当前手添加 SGF 标记 △ / □ / ○ / A-Z / 擦除"

        clearMarkupBtn.target = self
        clearMarkupBtn.action = #selector(clearNodeMarkup)
        clearMarkupBtn.toolTip = "清除当前手所有棋盘标记"

        commentField.target = self
        commentField.action = #selector(saveNodeComment)
        saveCommentBtn.target = self
        saveCommentBtn.action = #selector(saveNodeComment)

        let sgfEditorRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            branchCountPill,
            branchPopup,
            UIFactory.label("标记:", size: 11, color: StudioTheme.secondaryText),
            markupSegment,
            clearMarkupBtn,
            commentField,
            saveCommentBtn,
        ])

        // Bottom AI Card
        let aiCard = CardView()
        aiCard.cornerRadius = 11

        let metricsRow = UIFactory.hStack(spacing: 8, views: [blackWinTile, whiteWinTile, leadTile])
        metricsRow.distribution = .fillEqually

        winRateChart.translatesAutoresizingMaskIntoConstraints = false
        winRateChart.heightAnchor.constraint(equalToConstant: 82).isActive = true
        winRateChart.onSelectMove = { [weak self] move in
            self?.store.archive.seekArchiveMove(move)
        }

        let aiBar = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            localKataBtn, localFullScanBtn, kataQuickConfigBtn, archiveAutoCheck, localAutoCheck, remoteAutoCheck, kataBtn, jueyiBtn, UIFactory.spacer()
        ])
        let advancedAiRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            ponderBtn, regionBtn, findAlternativesBtn, tsumegoFrameBtn, rankEstimateBtn, reviewQueueBtn, candidatesCheck, territoryCheck, policyCheck, stdevCheck, deadStoneCheck, reviewToggleBtn, UIFactory.spacer(), captureLabel
        ])

        // Collapsible Full-Game Review Summary Panel
        reviewPanelCard.cornerRadius = 8
        reviewPanelCard.fillColor = NSColor.labelColor.withAlphaComponent(0.03)
        reviewPanelCard.borderColor = StudioTheme.amber.withAlphaComponent(0.32)
        reviewPanelCard.isHidden = true
        let blunderRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            UIFactory.label("关键失着:", size: 10.5, weight: .medium, color: StudioTheme.secondaryText),
            reviewBlunderStack,
            UIFactory.spacer(),
            copyReviewReportBtn,
        ])
        reviewRankLabel.isHidden = true
        let reviewStack = UIFactory.vStack(spacing: 4, alignment: .leading, views: [
            reviewBlackLabel,
            reviewWhiteLabel,
            reviewPhaseLabel,
            reviewRankLabel,
            blunderRow,
        ])
        for v in [reviewBlackLabel, reviewWhiteLabel, reviewPhaseLabel, reviewRankLabel, blunderRow] {
            v.widthAnchor.constraint(equalTo: reviewStack.widthAnchor).isActive = true
        }
        reviewPanelCard.addAutoLayoutSubview(reviewStack)
        reviewStack.pinEdges(to: reviewPanelCard, insets: .init(top: 7, left: 10, bottom: 7, right: 10))

        let aiStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [aiBar, advancedAiRow, metricsRow, reviewPanelCard, winRateChart])
        for v in [aiBar, advancedAiRow, metricsRow, reviewPanelCard, winRateChart] {
            v.widthAnchor.constraint(equalTo: aiStack.widthAnchor).isActive = true
        }
        aiCard.addAutoLayoutSubview(aiStack)
        aiStack.pinEdges(to: aiCard, insets: .init(top: 10, left: 12, bottom: 10, right: 12))

        boardView.setContentHuggingPriority(.defaultLow, for: .vertical)
        boardView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        boardView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            headerRow,
            boardView,
            transportRow,
            sgfEditorRow,
            aiCard,
        ])
        for v in [headerRow, boardView, transportRow, sgfEditorRow, aiCard] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        container.addAutoLayoutSubview(stack)
        stack.pinEdges(to: container)
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .archive || $0 == .settings }
            .sink { [weak self] _ in
                self?.renderArchive()
            }
            .store(in: &cancellables)
    }

    private func renderArchive() {
        if let book = store.archive.selectedChessBook {
            headerTitle.stringValue = "\(book.blackNick) (\(book.blackRankDisplay))  vs  \(book.whiteNick) (\(book.whiteRankDisplay))"
            headerSubtitle.stringValue = store.archive.aiStudyNote.isEmpty ? "\(book.resultSummary) · 共 \(book.moveNum) 手" : store.archive.aiStudyNote
        } else if let sgf = store.archive.activeSGF {
            headerTitle.stringValue = sgf.blackPlayer.isEmpty ? "本地 / 识谱棋局" : "\(sgf.blackPlayer) vs \(sgf.whitePlayer)"
            headerSubtitle.stringValue = store.archive.aiStudyNote
        } else {
            headerTitle.stringValue = "空白复盘房间 · 点击「打开 SGF…」或拖入 .sgf 文件"
            headerSubtitle.stringValue = "支持点击棋盘任意空点进入「试下变化」，或调用本地 KataGo 深度复盘"
        }

        let total = store.archive.activeSGF?.moves.count ?? 0
        for button in backwardButtons { button.isEnabled = store.archive.canStepBackward }
        for button in forwardButtons { button.isEnabled = store.archive.canStepForward }
        moveSlider.maxValue = Double(max(1, total))
        moveSlider.doubleValue = Double(store.archive.currentMoveIndex)
        moveSlider.isEnabled = total > 0
        moveSlider.setAccessibilityValueDescription("第 \(store.archive.currentMoveIndex) 手，共 \(total) 手")
        let isSideBranch = !store.archive.isOnMainlineBranch
        if store.archive.isInArchiveVariation {
            moveCounterLabel.stringValue = "第 \(store.archive.variationBaseMoveIndex ?? store.archive.currentMoveIndex) 手 + 试下 \(store.archive.variationMoves.count)"
        } else if isSideBranch {
            moveCounterLabel.stringValue = "分支 第 \(store.archive.currentMoveIndex) 手"
        } else {
            moveCounterLabel.stringValue = "\(store.archive.currentMoveIndex) / \(total)"
        }
        captureLabel.stringValue = "提子 黑 \(store.archive.replayCaptures.black) · 白 \(store.archive.replayCaptures.white)"

        variationPill.isHidden = !(store.archive.isInArchiveVariation || isSideBranch)
        variationPill.configure(
            text: store.archive.isInArchiveVariation ? "试下分支" : "变化树分支",
            color: store.archive.isInArchiveVariation ? StudioTheme.amber : StudioTheme.indigo
        )
        variationSaveBtn.isHidden = !store.archive.isInArchiveVariation
        variationUndoBtn.isHidden = !store.archive.isInArchiveVariation
        variationResetBtn.isHidden = !(store.archive.isInArchiveVariation || isSideBranch)
        deleteBranchBtn.isHidden = !isSideBranch || store.archive.isInArchiveVariation

        // Variation Tree Branch Selector, Markup Tool & Node Comment (`C[]`)
        let hasSGF = store.archive.activeSGF != nil
        let extraBranches = store.archive.variationBranchCount
        branchCountPill.configure(
            text: isSideBranch ? "变化分支(共\(extraBranches))" : (extraBranches > 0 ? "主线·\(extraBranches)分支" : "主线"),
            color: isSideBranch ? StudioTheme.indigo : (extraBranches > 0 ? StudioTheme.jade : StudioTheme.secondaryText)
        )
        let children = store.archive.availableChildBranches
        branchPopup.removeAllItems()
        if children.isEmpty {
            branchPopup.addItem(withTitle: hasSGF ? "无后续分支" : "分支")
            branchPopup.isEnabled = false
        } else {
            branchPopup.addItem(withTitle: children.count > 1 ? "选择分支(\(children.count))…" : "下一步: \(children[0].title)")
            for c in children {
                branchPopup.addItem(withTitle: c.title)
            }
            branchPopup.selectItem(at: 0)
            branchPopup.isEnabled = true
        }
        markupSegment.selectedSegment = store.archive.activeMarkupTool.rawValue
        markupSegment.isEnabled = hasSGF
        clearMarkupBtn.isEnabled = hasSGF && !store.archive.currentNodeMarkup.isEmpty
        commentField.isEnabled = hasSGF
        saveCommentBtn.isEnabled = hasSGF
        if view.window?.firstResponder !== commentField.currentEditor() {
            commentField.stringValue = store.archive.currentNodeComment
        }
        let blunderCount = store.archive.blunderTurnIndices.count
        prevBlunderBtn.isEnabled = blunderCount > 0
        nextBlunderBtn.isEnabled = blunderCount > 0
        prevBlunderBtn.title = blunderCount > 0 ? "上一恶手" : "上一恶手"
        nextBlunderBtn.title = blunderCount > 0 ? "下一恶手(\(blunderCount))" : "下一恶手"

        let playing = store.archive.isAutoPlayingArchive
        let restart = total > 0 && !store.archive.canStepForward
        let playbackLabel = playing ? "暂停自动打谱" : (restart ? "从开局重新播放" : "自动打谱")
        autoPlayBtn.title = playing ? "暂停" : (restart ? "重播" : "自动")
        autoPlayBtn.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: playbackLabel)
        autoPlayBtn.setAccessibilityLabel(playbackLabel)
        autoPlayBtn.toolTip = "\(playbackLabel)（空格）"
        autoPlayBtn.isEnabled = total > 0
        autoSpeedPopup.isEnabled = total > 0
        if let speedIdx = playbackSpeeds.enumerated().min(by: {
            abs($0.element - store.archive.autoPlayIntervalSeconds) < abs($1.element - store.archive.autoPlayIntervalSeconds)
        })?.offset, autoSpeedPopup.indexOfSelectedItem != speedIdx {
            autoSpeedPopup.selectItem(at: speedIdx)
        }

        showMoveNumsCheck.state = store.settings.showMoveNumbers ? .on : .off
        let boardSize = store.archive.activeSGF?.boardSize ?? 19
        let archiveMoveNums: [[Int?]]?
        if store.settings.showMoveNumbers, let sgf = store.archive.activeSGF {
            let baseCount = store.archive.variationBaseMoveIndex ?? store.archive.currentMoveIndex
            let prefixMoves = Array(sgf.moves.prefix(baseCount))
            archiveMoveNums = GoBoardCanvasView.buildMoveNumberGrid(boardSize: sgf.boardSize, board: store.archive.replayBoard, moves: prefixMoves)
        } else {
            archiveMoveNums = nil
        }

        let variationNums: [[Int?]]? = store.archive.isInArchiveVariation
            ? GoBoardCanvasView.buildMoveNumberGrid(boardSize: boardSize, board: store.archive.replayBoard, moves: store.archive.variationMoves)
            : nil

        let nextColorHint = store.archive.archiveNextColor

        let expectedTurn: Int = store.archive.isInArchiveVariation
            ? ((store.archive.variationBaseMoveIndex ?? store.archive.currentMoveIndex) + store.archive.variationMoves.count)
            : store.archive.currentMoveIndex
        let threshold = store.context.localKataGoConfig.ownershipThreshold
        let matchedLocal: LocalKataGoAnalysisResult? = {
            if let loc = store.archive.displayedArchiveStepAnalysis?.local, loc.turnNumber == expectedTurn {
                return loc
            }
            if let loc = store.archive.archiveLocalAnalysis, loc.turnNumber == expectedTurn {
                return loc
            }
            return nil
        }()
        let overlayLayers = store.play.playOverlayLayers
        let localTerr = overlayLayers.contains(.localTerritory)
            ? matchedLocal?.territoryOverlay(threshold: threshold)
            : nil
        let remoteTerr = (overlayLayers.contains(.remoteTerritory) && store.context.remoteAnalysisEnabled)
            ? (store.archive.displayedArchiveStepAnalysis?.remote?.territoryGrid ?? store.archive.archiveJudgment?.territoryGrid)
            : nil
        let territoryOverlay = localTerr ?? remoteTerr
        let policyGrid: [[Double]]? = store.context.showPolicyHeatmap
            ? (matchedLocal?.humanPolicyGrid ?? matchedLocal?.policyGrid)
            : nil
        let stdevGrid: [[Double]]? = store.context.showOwnershipStdev
            ? matchedLocal?.ownershipStdevGrid
            : nil
        let deadStonePoints: Set<GoBoardPoint> = (store.context.showDeadStoneMarkers && matchedLocal != nil)
            ? Set(matchedLocal?.deadStonePoints(on: store.archive.replayBoard) ?? [])
            : []
        let regionCrop = store.archive.activeTsumegoFrame.map { frame in
            BoardRegionCrop(
                minX: frame.problemRegion.minX,
                maxX: frame.problemRegion.maxX,
                minY: frame.problemRegion.minY,
                maxY: frame.problemRegion.maxY
            )
        } ?? store.archive.archiveAnalysisRegion.map {
            BoardRegionCrop(minX: $0.minX, maxX: $0.maxX, minY: $0.minY, maxY: $0.maxY)
        }
        let candidates: [AICandidateMove]
        let candidateInsights: [CandidateInsight]
        if let frame = store.archive.activeTsumegoFrame, let loc = store.archive.archiveLocalAnalysis {
            candidates = loc.candidates
            candidateInsights = CandidateInsightAnalyzer.analyze(loc)
            _ = frame
        } else if overlayLayers.contains(.localCandidates),
                  let loc = matchedLocal,
                  nextColorHint == nil || loc.currentPlayer == nextColorHint {
            candidates = loc.candidates
            candidateInsights = CandidateInsightAnalyzer.analyze(loc)
        } else {
            candidates = []
            candidateInsights = []
        }

        let displayBoard: [[GoStoneColor?]] = {
            guard let frame = store.archive.activeTsumegoFrame else {
                return store.archive.replayBoard
            }
            var combined = store.archive.replayBoard
            for pt in frame.frameBlackStones where pt.y < combined.count && pt.x < combined[pt.y].count {
                if combined[pt.y][pt.x] == nil { combined[pt.y][pt.x] = .black }
            }
            for pt in frame.frameWhiteStones where pt.y < combined.count && pt.x < combined[pt.y].count {
                if combined[pt.y][pt.x] == nil { combined[pt.y][pt.x] = .white }
            }
            return combined
        }()

        boardView.configure(
            boardSize: boardSize,
            board: displayBoard,
            lastMoveCoord: store.archive.replayLastMove,
            nextStoneColor: nextColorHint,
            territoryOverlay: territoryOverlay,
            policyGrid: policyGrid,
            ownershipStdevGrid: stdevGrid,
            deadStonePoints: deadStonePoints,
            analysisRegionRect: regionCrop,
            isSelectingAnalysisRegion: store.archive.isSelectingArchiveRegion,
            aiCandidates: candidates,
            aiCandidateInsights: candidateInsights,
            aiCandidatesColor: matchedLocal?.currentPlayer ?? nextColorHint,
            pvMaxLength: store.context.localKataGoConfig.pvMaxLength,
            hoverPVMode: store.settings.resolvedHoverPVMode(isActivelyPlacing: store.archive.isInArchiveVariation),
            moveNumbers: archiveMoveNums,
            variationMoveNumbers: variationNums,
            nodeMarkup: store.archive.currentNodeMarkup,
            appearanceTheme: store.settings.boardTheme,
            coordinateStyle: store.settings.coordinateStyle
        )

        kataQuickConfigBtn.title = "引擎[\(store.context.localKataGoConfig.preset.shortBadgeText)]"
        archiveAutoCheck.state = store.archive.isAutoAnalyzeEnabled ? .on : .off
        localAutoCheck.state = store.context.localAnalysisEnabled ? .on : .off
        remoteAutoCheck.state = store.context.remoteAnalysisEnabled ? .on : .off
        exportSGFBtn.isEnabled = store.archive.activeSGF != nil
        exportAnnotatedBtn.isEnabled = store.archive.activeSGF != nil

        ponderBtn.title = store.archive.isPonderingArchive ? "停止思考" : "后台思考"
        ponderBtn.contentTintColor = store.archive.isPonderingArchive ? StudioTheme.vermilion : StudioTheme.jade
        ponderBtn.isEnabled = store.context.localKataGoConfig.isReadyForAnalysis && store.archive.activeSGF != nil

        if store.archive.isSelectingArchiveRegion {
            regionBtn.title = "取消框选"
            regionBtn.contentTintColor = StudioTheme.vermilion
        } else if let reg = store.archive.archiveAnalysisRegion {
            regionBtn.title = "局部 \(reg.displayLabel(boardSize: boardSize)) ×"
            regionBtn.contentTintColor = StudioTheme.amber
        } else {
            regionBtn.title = "局部框选"
            regionBtn.contentTintColor = StudioTheme.indigo
        }
        candidatesCheck.state = overlayLayers.contains(.localCandidates) ? .on : .off
        territoryCheck.state = (overlayLayers.contains(.localTerritory) || overlayLayers.contains(.remoteTerritory)) ? .on : .off
        policyCheck.state = store.context.showPolicyHeatmap ? .on : .off
        stdevCheck.state = store.context.showOwnershipStdev ? .on : .off
        deadStoneCheck.state = store.context.showDeadStoneMarkers ? .on : .off

        let currStep = store.archive.displayedArchiveStepAnalysis
        let prevStep = store.archive.displayedPreviousArchiveStepAnalysis
        let locDelta = currStep?.localDelta(from: prevStep)
        let remDelta = currStep?.remoteDelta(from: prevStep)

        func fmtLead(_ lead: Double) -> String {
            lead >= 0 ? String(format: "黑+%.1f目", lead) : String(format: "白+%.1f目", abs(lead))
        }

        if let local = currStep?.local ?? store.archive.archiveLocalAnalysis {
            let streamTag = local.isDuringSearch ? "⟳ " : ""
            var val = String(format: "%@%.1f%% · %@", streamTag, local.blackWinRatePercent, fmtLead(local.blackScoreLead))
            if let humanWR = local.humanWinRatePercent {
                val += String(format: " (拟人%.0f%%)", humanWR)
            }
            blackWinTile.setValue(val)
        } else if let nearestPt = store.archive.jueyiPoints.min(by: { abs($0.moveNumber - store.archive.currentMoveIndex) < abs($1.moveNumber - store.archive.currentMoveIndex) }),
                  abs(nearestPt.moveNumber - store.archive.currentMoveIndex) <= 2 {
            blackWinTile.setValue(String(format: "%.1f%% (曲线)", nearestPt.blackWinRate))
        } else {
            blackWinTile.setValue(
                store.archive.isEvaluatingArchiveLocal
                    ? "分析中…"
                    : ((!store.context.localAnalysisEnabled || !store.archive.isAutoAnalyzeEnabled) ? "已暂停自动" : "—")
            )
        }

        if let rem = currStep?.remote {
            whiteWinTile.setValue(String(format: "%.1f%% · %@", rem.blackWinRatePercent, fmtLead(rem.blackScoreLead)))
        } else if let judge = store.archive.archiveJudgment, judge.isSuccess {
            whiteWinTile.setValue(String(format: "%.1f%% · %@", judge.blackWinRatePercent, fmtLead(-judge.whiteLead)))
        } else if !store.context.remoteAnalysisEnabled {
            whiteWinTile.setValue("已关闭")
        } else {
            whiteWinTile.setValue(store.archive.isEvaluatingArchiveRemote ? "分析中…" : "—")
        }

        if let ld = locDelta, let rd = remDelta, store.context.remoteAnalysisEnabled {
            leadTile.setValue(String(
                format: "%@ %+.1f%% ｜ 远端 %+.1f%%",
                ld.grade.rawValue, ld.moverWinRateDelta, rd.moverWinRateDelta
            ))
        } else if let ld = locDelta {
            leadTile.setValue(String(format: "%@ %+.1f%% / %+.1f目", ld.grade.rawValue, ld.moverWinRateDelta, ld.moverScoreLeadDelta))
        } else if let rd = remDelta, store.context.remoteAnalysisEnabled {
            leadTile.setValue(String(format: "远端 %+.1f%% / %+.1f目", rd.moverWinRateDelta, rd.moverScoreLeadDelta))
        } else {
            leadTile.setValue(store.archive.currentMoveIndex == 0 && !store.archive.isInArchiveVariation ? "开局基准" : "—")
        }

        // Update Collapsible GameReviewSummary Panel
        renderReviewSummaryPanel(store.archive.archiveReviewSummary)

        localKataBtn.isEnabled = !store.archive.isAnalyzingPosition && store.archive.activeSGF != nil
        findAlternativesBtn.isEnabled = !store.archive.isAnalyzingPosition && store.archive.activeSGF != nil && store.context.localKataGoConfig.isReadyForAnalysis
        let excludedCount = store.archive.archiveExcludedAlternativeMoves.count
        findAlternativesBtn.title = excludedCount > 0 ? "其他下法(避\(excludedCount))" : "找其他下法"

        if store.archive.activeTsumegoFrame != nil {
            tsumegoFrameBtn.title = "退出框定 ×"
            tsumegoFrameBtn.contentTintColor = StudioTheme.vermilion
        } else {
            tsumegoFrameBtn.title = "死活框定"
            tsumegoFrameBtn.contentTintColor = StudioTheme.jade
        }
        tsumegoFrameBtn.isEnabled = !store.archive.isAnalyzingPosition && store.archive.activeSGF != nil && store.context.localKataGoConfig.isReadyForAnalysis

        reviewQueueBtn.title = store.reviewQueue.toolbarButtonTitle
        reviewQueueBtn.contentTintColor = store.reviewQueue.isPaused ? StudioTheme.amber : StudioTheme.indigo

        if store.archive.isEstimatingHumanSLRank, let prog = store.archive.humanSLRankProgress {
            rankEstimateBtn.title = "估算中 \(prog.completedAnchors)/\(prog.totalAnchors)"
        } else {
            rankEstimateBtn.title = "棋力估算"
        }
        rankEstimateBtn.isEnabled = store.archive.activeSGF != nil && store.context.localKataGoConfig.isReadyForAnalysis
        if store.archive.isScanningFullGameLocalKataGo {
            let stageTag: String
            switch store.archive.localKataGoScanStage {
            case .coarseSweep: stageTag = "粗扫"
            case .deepRevisit: stageTag = "精算"
            @unknown default: stageTag = "扫描"
            }
            localFullScanBtn.title = "停止\(stageTag) (\(store.archive.localKataGoScanProgress.done)/\(store.archive.localKataGoScanProgress.total))"
        } else {
            localFullScanBtn.title = "本地全盘扫描"
        }
        localFullScanBtn.isEnabled = store.archive.activeSGF != nil
        kataBtn.isEnabled = !store.archive.isAnalyzingPosition && store.archive.activeSGF != nil
        jueyiBtn.isHidden = (store.archive.selectedChessBook == nil)
        jueyiBtn.isEnabled = !store.archive.isLoadingJueyi && store.archive.selectedChessBook != nil

        var blunders = Set<Int>()
        var mistakes = Set<Int>()
        for (key, step) in store.archive.archiveMoveAnalyses where key.hasPrefix("main-") && step.turnNumber > 0 {
            let prevStep = store.archive.archiveMoveAnalyses["main-\(step.turnNumber - 1)"]
            guard let delta = step.localDelta(from: prevStep)
                ?? step.remoteDelta(from: prevStep) else { continue }
            switch delta.grade {
            case .blunder: blunders.insert(step.turnNumber)
            case .mistake: mistakes.insert(step.turnNumber)
            default: break
            }
        }
        winRateChart.emptyHintText = "步进或点击「本地全盘扫描 / 绝艺曲线」生成本地 + 远端双胜率走势"
        winRateChart.points = store.archive.jueyiPoints
        winRateChart.secondaryPoints = store.context.remoteAnalysisEnabled ? store.archive.archiveRemotePoints : []
        winRateChart.blunderTurnNumbers = blunders
        winRateChart.mistakeTurnNumbers = mistakes
        winRateChart.currentMove = store.archive.currentMoveIndex
    }

    private func renderReviewSummaryPanel(_ summary: GameReviewSummary?) {
        let arrow = isReviewPanelExpanded ? "▾" : "▸"
        if let summary {
            let totalBlunders = summary.blackStats.blunderCount + summary.whiteStats.blunderCount
            reviewToggleBtn.title = totalBlunders > 0
                ? "复盘报告(\(totalBlunders)恶手) \(arrow)"
                : "复盘报告(\(summary.evaluatedTurnCount)手) \(arrow)"
            reviewToggleBtn.isEnabled = true
        } else {
            reviewToggleBtn.title = "复盘报告 \(arrow)"
            reviewToggleBtn.isEnabled = true
        }

        reviewPanelCard.isHidden = !isReviewPanelExpanded
        guard isReviewPanelExpanded else { return }

        if let rankEst = store.archive.currentHumanSLRankEstimate {
            let trendText = store.archive.humanSLRankTrend.map { "  ｜  \($0.formattedSummary)" } ?? ""
            reviewRankLabel.stringValue = rankEst.summaryBannerText + trendText
            reviewRankLabel.isHidden = false
        } else if let trend = store.archive.humanSLRankTrend {
            reviewRankLabel.stringValue = "历史棋力趋势：\(trend.formattedSummary)（点击「棋力估算」评估本局）"
            reviewRankLabel.isHidden = false
        } else {
            reviewRankLabel.stringValue = ""
            reviewRankLabel.isHidden = true
        }

        guard let summary else {
            reviewBlackLabel.stringValue = "暂无足够连续手数评估：点击「本地全盘扫描」或连续步进打谱后即可生成 AI 复盘统计"
            reviewWhiteLabel.stringValue = ""
            reviewPhaseLabel.stringValue = ""
            for v in reviewBlunderStack.arrangedSubviews {
                reviewBlunderStack.removeArrangedSubview(v)
                v.removeFromSuperview()
            }
            copyReviewReportBtn.isEnabled = false
            return
        }

        let b = summary.blackStats
        let w = summary.whiteStats
        reviewBlackLabel.stringValue = String(
            format: "● 黑方(%d手)：精准度 %.1f%% (复杂加权 %.1f%%) ｜ AI首推 %.0f%% / 前三 %.0f%% ｜ 均失 %.2f目 ｜ 恶手 %d / 失着 %d",
            b.evaluatedMoveCount, b.accuracyPercent, b.complexityWeightedAccuracyPercent, b.aiTop1MatchRate, b.aiTop3MatchRate, b.avgScoreLoss, b.blunderCount, b.mistakeCount
        )
        reviewWhiteLabel.stringValue = String(
            format: "○ 白方(%d手)：精准度 %.1f%% (复杂加权 %.1f%%) ｜ AI首推 %.0f%% / 前三 %.0f%% ｜ 均失 %.2f目 ｜ 恶手 %d / 失着 %d",
            w.evaluatedMoveCount, w.accuracyPercent, w.complexityWeightedAccuracyPercent, w.aiTop1MatchRate, w.aiTop3MatchRate, w.avgScoreLoss, w.blunderCount, w.mistakeCount
        )
        reviewPhaseLabel.stringValue = String(
            format: "阶段精准度 — 序盘 黑%.0f%%/白%.0f%% ｜ 中盘 黑%.0f%%/白%.0f%% ｜ 官子 黑%.0f%%/白%.0f%%",
            b.opening.accuracyPercent, w.opening.accuracyPercent,
            b.middleGame.accuracyPercent, w.middleGame.accuracyPercent,
            b.endgame.accuracyPercent, w.endgame.accuracyPercent
        )

        for v in reviewBlunderStack.arrangedSubviews {
            reviewBlunderStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if summary.topBlunders.isEmpty {
            reviewBlunderStack.addArrangedSubview(UIFactory.label("本局暂无明显失着", size: 10.5, color: StudioTheme.jade))
        } else {
            for entry in summary.topBlunders.prefix(6) {
                let side = entry.moverColor == .black ? "黑" : "白"
                let title = String(format: "#%d %@%@ (%.0f%%)", entry.turnNumber, side, entry.playedCoord, entry.moverWinRateDelta)
                let btn = UIFactory.button(
                    title: title,
                    controlSize: .mini,
                    tint: entry.grade == .blunder ? StudioTheme.vermilion : StudioTheme.amber,
                    target: self,
                    action: #selector(jumpToBlunderMove(_:))
                )
                btn.tag = entry.turnNumber
                if let best = entry.bestMoveCoord {
                    btn.toolTip = "点击跳转至第 \(entry.turnNumber) 手（实战 \(entry.playedCoord)，AI 推荐 \(best)，目差变化 \(String(format: "%+.1f", entry.moverScoreLeadDelta))目）"
                }
                reviewBlunderStack.addArrangedSubview(btn)
            }
        }
        copyReviewReportBtn.isEnabled = true
    }

    // MARK: - Actions

    @objc private func openLocalSGFDialog() {
        let panel = NSOpenPanel()
        panel.title = "打开本地 SGF 棋谱"
        panel.allowsMultipleSelection = false
        if let sgfType = UTType(filenameExtension: "sgf") {
            panel.allowedContentTypes = [sgfType, .plainText]
        }
        if panel.runModal() == .OK, let url = panel.url {
            store.archive.importLocalSGFFile(url: url)
        }
    }

    @objc private func exportLocalSGFDialog() {
        let panel = NSSavePanel()
        panel.title = "导出 SGF 棋谱"
        if let sgfType = UTType(filenameExtension: "sgf") {
            panel.allowedContentTypes = [sgfType]
        }
        let pb = store.archive.activeSGF?.blackPlayer.isEmpty == false ? (store.archive.activeSGF?.blackPlayer ?? "Black") : "Black"
        let pw = store.archive.activeSGF?.whitePlayer.isEmpty == false ? (store.archive.activeSGF?.whitePlayer ?? "White") : "White"
        panel.nameFieldStringValue = "\(pb)_vs_\(pw).sgf".replacingOccurrences(of: "/", with: "_")
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.exportArchiveSGF(to: url)
            } catch {
                store.context.showToast("导出 SGF 失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    @objc private func sliderMoved() {
        store.archive.seekArchiveMove(Int(round(moveSlider.doubleValue)))
    }

    @objc private func stepFirst() { store.archive.navigateArchive(.start) }
    @objc private func stepBack10() { store.archive.navigateArchive(.step(-10)) }
    @objc private func stepPrev() { store.archive.navigateArchive(.step(-1)) }
    @objc private func stepNext() { store.archive.navigateArchive(.step(1)) }
    @objc private func stepFwd10() { store.archive.navigateArchive(.step(10)) }
    @objc private func stepLast() { store.archive.navigateArchive(.end) }

    @objc private func toggleAutoPlay() { store.archive.navigateArchive(.togglePlayback) }
    @objc private func autoSpeedChanged() {
        let idx = autoSpeedPopup.indexOfSelectedItem
        guard playbackSpeeds.indices.contains(idx) else { return }
        store.archive.setArchiveAutoPlaySpeed(playbackSpeeds[idx])
    }

    @objc private func saveVariationBranch() {
        _ = store.archive.saveTrialMovesAsVariation(comment: commentField.stringValue)
    }
    @objc private func undoVariation() { store.archive.undoArchiveVariationMove() }
    @objc private func resetVariation() {
        if store.archive.isInArchiveVariation {
            store.archive.resetArchiveVariation()
        } else {
            store.archive.switchToMainlineBranch()
        }
    }
    @objc private func deleteCurrentBranch() {
        _ = store.archive.deleteCurrentVariationBranch()
    }
    @objc private func branchPopupSelected() {
        let idx = branchPopup.indexOfSelectedItem
        guard idx >= 1 else { return }
        store.archive.stepIntoChildBranch(idx - 1)
    }
    @objc private func markupToolChanged() {
        let tool = SGFBoardMarkupTool(rawValue: markupSegment.selectedSegment) ?? .none
        store.archive.setMarkupTool(tool)
    }
    @objc private func clearNodeMarkup() {
        store.archive.clearCurrentNodeMarkup()
    }
    @objc private func saveNodeComment() {
        store.archive.updateCurrentNodeComment(commentField.stringValue)
        view.window?.makeFirstResponder(nil)
    }
    @objc private func jumpPreviousBlunder() {
        store.archive.jumpToPreviousBlunder()
    }
    @objc private func jumpNextBlunder() {
        store.archive.jumpToNextBlunder()
    }

    @objc private func toggleMoveNumbers() { store.settings.toggleShowMoveNumbers() }
    @objc private func toggleArchiveAutoAnalyze() { store.settings.toggleAutoAnalyzeScene(.archive) }
    @objc private func toggleLocalAnalyze() { store.settings.toggleLocalAnalysisEnabled() }
    @objc private func toggleRemoteAnalyze() { store.settings.toggleRemoteAnalysisEnabled() }
    @objc private func openKataQuickConfigPopover() {
        activeQuickConfigPopover?.performClose(nil)
        activeQuickConfigPopover = KataGoQuickConfigPopoverController.present(from: kataQuickConfigBtn, store: store)
    }
    @objc private func runLocalKataGo() { Task { await store.archive.runArchiveLocalKataGoAnalysis() } }
    @objc private func findAlternativeMoves() { Task { await store.archive.findArchiveAlternativeMoves() } }
    @objc private func runLocalFullScan() { store.archive.scanArchiveFullGameWithLocalKataGo() }
    @objc private func runKataGo() { Task { await store.archive.runArchiveKataGoJudgment() } }
    @objc private func loadJueyi() { Task { await store.archive.loadJueyiWinRateCurve() } }

    @objc private func exportAnnotatedSGFDialog() {
        guard let sgf = store.archive.activeSGF else {
            store.context.showToast("当前没有可导出的棋谱", isError: true)
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出含 AI 评注与变化图的 SGF 棋谱"
        if let sgfType = UTType(filenameExtension: "sgf") {
            panel.allowedContentTypes = [sgfType]
        }
        let pb = sgf.blackPlayer.isEmpty ? "Black" : sgf.blackPlayer
        let pw = sgf.whitePlayer.isEmpty ? "White" : sgf.whitePlayer
        panel.nameFieldStringValue = "\(pb)_vs_\(pw)_AI评注.sgf".replacingOccurrences(of: "/", with: "_")
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try store.exportAnnotatedArchiveSGF(to: url, includeVariations: true)
            } catch {
                store.context.showToast("导出含评注 SGF 失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    @objc private func toggleArchivePonder() {
        store.archive.toggleArchivePonder()
    }

    @objc private func runHumanSLRankEstimate() {
        if !isReviewPanelExpanded {
            isReviewPanelExpanded = true
        }
        store.archive.runHumanSLRankEstimation()
    }

    @objc private func handleTsumegoFrameButton() {
        if store.archive.activeTsumegoFrame != nil {
            store.archive.clearTsumegoFrame()
            return
        }
        let menu = NSMenu(title: "死活框定分析")
        for bias in TsumegoKoThreatBias.allCases {
            let item = NSMenuItem(
                title: "框定局部死活（\(bias.displayName)）",
                action: #selector(runTsumegoFrameWithBias(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = bias.rawValue
            menu.addItem(item)
        }
        let origin = NSPoint(x: 0, y: tsumegoFrameBtn.bounds.height + 2)
        menu.popUp(positioning: nil, at: origin, in: tsumegoFrameBtn)
    }

    @objc private func runTsumegoFrameWithBias(_ sender: NSMenuItem) {
        let raw = sender.representedObject as? String ?? TsumegoKoThreatBias.neutral.rawValue
        let bias = TsumegoKoThreatBias(rawValue: raw) ?? .neutral
        Task { await store.archive.runTsumegoFramedAnalysis(koBias: bias) }
    }

    @objc private func showReviewQueueMenu() {
        let menu = NSMenu(title: "后台复盘队列")

        let enqueueCurrent = NSMenuItem(
            title: "将当前打开棋谱加入后台队列",
            action: #selector(enqueueCurrentArchiveSGF),
            keyEquivalent: ""
        )
        enqueueCurrent.target = self
        enqueueCurrent.isEnabled = store.archive.activeSGF != nil
        menu.addItem(enqueueCurrent)

        let enqueueFiles = NSMenuItem(
            title: "批量导入本地 SGF 文件 / 文件夹至队列…",
            action: #selector(enqueueMultipleSGFFiles),
            keyEquivalent: ""
        )
        enqueueFiles.target = self
        menu.addItem(enqueueFiles)

        let pauseItem = NSMenuItem(
            title: store.reviewQueue.isPaused ? "恢复后台复盘队列" : "暂停后台复盘队列",
            action: #selector(toggleReviewQueuePause),
            keyEquivalent: ""
        )
        pauseItem.target = self
        menu.addItem(pauseItem)

        if store.reviewQueue.items.contains(where: { $0.status == .failed }) {
            let retryItem = NSMenuItem(title: "重试失败任务", action: #selector(retryFailedReviewQueue), keyEquivalent: "")
            retryItem.target = self
            menu.addItem(retryItem)
        }

        if store.reviewQueue.completedCount > 0 {
            let clearItem = NSMenuItem(title: "清理已完成记录", action: #selector(clearCompletedReviewQueue), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }

        if !store.reviewQueue.items.isEmpty {
            menu.addItem(.separator())
            for item in store.reviewQueue.items.suffix(10).reversed() {
                let title = "\(item.title) — \(item.progressSummary)"
                let row = NSMenuItem(
                    title: title,
                    action: item.status == .completed ? #selector(openQueuedReviewItem(_:)) : nil,
                    keyEquivalent: ""
                )
                row.target = self
                row.representedObject = item.id.uuidString
                menu.addItem(row)
            }
        }

        let origin = NSPoint(x: 0, y: reviewQueueBtn.bounds.height + 2)
        menu.popUp(positioning: nil, at: origin, in: reviewQueueBtn)
    }

    @objc private func enqueueCurrentArchiveSGF() {
        guard let sgf = store.archive.activeSGF else { return }
        let raw = store.archive.activeRawSGF.isEmpty ? sgf.serialize() : store.archive.activeRawSGF
        let title = store.archive.selectedChessBook?.title ?? "\(sgf.blackPlayer) vs \(sgf.whitePlayer)"
        _ = store.reviewQueue.enqueue(rawSGF: raw, title: title)
    }

    @objc private func enqueueMultipleSGFFiles() {
        let panel = NSOpenPanel()
        panel.title = "选择要加入后台复盘队列的 SGF 文件或文件夹"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if let sgfType = UTType(filenameExtension: "sgf") {
            panel.allowedContentTypes = [sgfType, .plainText, .folder]
        }
        if panel.runModal() == .OK {
            _ = store.reviewQueue.enqueueFiles(panel.urls)
        }
    }

    @objc private func toggleReviewQueuePause() {
        store.reviewQueue.togglePaused()
    }

    @objc private func retryFailedReviewQueue() {
        store.reviewQueue.retryFailed()
    }

    @objc private func clearCompletedReviewQueue() {
        store.reviewQueue.clearCompleted()
    }

    @objc private func openQueuedReviewItem(_ sender: NSMenuItem) {
        guard let rawID = sender.representedObject as? String,
              let id = UUID(uuidString: rawID) else { return }
        store.openCompletedQueueItemInArchive(id: id)
    }

    @objc private func handleArchiveRegionButton() {
        if store.archive.archiveAnalysisRegion != nil && !store.archive.isSelectingArchiveRegion {
            store.archive.setArchiveAnalysisRegion(nil)
        } else {
            store.archive.toggleSelectingArchiveRegion()
        }
    }

    @objc private func toggleArchiveCandidatesLayer() {
        store.play.setPlayOverlayLayer(.localCandidates, enabled: candidatesCheck.state == .on)
    }

    @objc private func toggleArchiveTerritoryLayer() {
        let on = (territoryCheck.state == .on)
        var layers = store.play.playOverlayLayers
        if on {
            layers.insert(.localTerritory)
        } else {
            layers.remove(.localTerritory)
            layers.remove(.remoteTerritory)
        }
        store.play.setPlayOverlayLayers(layers)
    }

    @objc private func togglePolicyHeatmap() {
        store.settings.setShowPolicyHeatmap(policyCheck.state == .on)
    }

    @objc private func toggleOwnershipStdev() {
        store.settings.setShowOwnershipStdev(stdevCheck.state == .on)
    }

    @objc private func toggleDeadStoneMarkers() {
        store.settings.setShowDeadStoneMarkers(deadStoneCheck.state == .on)
    }

    @objc private func toggleReviewPanel() {
        isReviewPanelExpanded.toggle()
        renderReviewSummaryPanel(store.archive.archiveReviewSummary)
    }

    @objc private func copyReviewReport() {
        guard let summary = store.archive.archiveReviewSummary else { return }
        let pb = store.archive.activeSGF?.blackPlayer.isEmpty == false ? (store.archive.activeSGF?.blackPlayer ?? "黑方") : "黑方"
        let pw = store.archive.activeSGF?.whitePlayer.isEmpty == false ? (store.archive.activeSGF?.whitePlayer ?? "白方") : "白方"
        let text = "对局复盘报告：黑 \(pb) vs 白 \(pw)\n" + summary.formattedReportText
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.context.showToast("已复制全盘 AI 复盘统计报告至剪贴板")
    }

    @objc private func jumpToBlunderMove(_ sender: NSButton) {
        store.archive.seekArchiveMove(sender.tag)
    }

    @objc private func pickPhotoForOCR() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "选择一张围棋棋盘照片进行 AI 拍照识谱"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.archive.recognizeBoardPhoto(fileURL: url) }
        }
    }
}
