import AppKit
import Combine
import Foundation
import YehuGoKit

/// Compact macOS `NSPopover` controller accessible directly from the Play & Archive analysis bars,
/// enabling 1-click preset switching, model hot-swapping, Metal/ANE backend selection, overlay tuning,
/// GTP handicap/strength setup, and instant engine process stop to free unified memory.
@MainActor
final class KataGoQuickConfigPopoverController: NSViewController {
    private let store: AppStore
    private weak var enclosingPopover: NSPopover?
    private var cancellables = Set<AnyCancellable>()
    private var discoveredMainModels: [DiscoveredKataGoModel] = []
    private var runtimeRefreshTask: Task<Void, Never>?

    // Header
    private let statusPill = PillBadge(text: "检测中", color: StudioTheme.secondaryText)
    private let recoverEngineBtn = UIFactory.button(title: "恢复引擎", symbol: "arrow.clockwise.circle", controlSize: .small, tint: StudioTheme.amber)
    private let stopEngineBtn = UIFactory.button(title: "停止释放内存", symbol: "stop.circle", controlSize: .small, tint: StudioTheme.vermilion)
    private let openAdvancedBtn = UIFactory.button(title: "引擎与模型管理…", symbol: "slider.horizontal.3", controlSize: .small, tint: StudioTheme.indigo)

    // Switches
    private let localAutoCheck = NSButton(checkboxWithTitle: "本地 KataGo 逐手自动跟算", target: nil, action: nil)
    private let remoteAutoCheck = NSButton(checkboxWithTitle: "远端野狐云局势自动请求", target: nil, action: nil)

    // Preset & Model & Backend
    private let presetSegment = NSSegmentedControl(
        labels: KataGoPerformancePreset.allCases.map(\.shortBadgeText),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let modelPopup = NSPopUpButton()
    private let backendPopup = NSPopUpButton()

    // Visits & Stride
    private let autoVisitsField = UIFactory.textField(placeholder: "100", controlSize: .small)
    private let deepVisitsField = UIFactory.textField(placeholder: "300", controlSize: .small)
    private let scanVisitsField = UIFactory.textField(placeholder: "60", controlSize: .small)
    private let scanStridePopup = NSPopUpButton()

    // Visualization
    private let candidatesPopup = NSPopUpButton()
    private let pvLenPopup = NSPopUpButton()
    private let ownershipPopup = NSPopUpButton()
    private let policyHeatCheck = NSButton(checkboxWithTitle: "Policy 热力", target: nil, action: nil)
    private let stdevHeatCheck = NSButton(checkboxWithTitle: "不确定度", target: nil, action: nil)
    private let deadStoneCheck = NSButton(checkboxWithTitle: "死子 ×", target: nil, action: nil)

    // Rules & GTP Human-vs-AI
    private let rulesPopup = NSPopUpButton()
    private let komiField = UIFactory.textField(placeholder: "7.5", controlSize: .small)
    private let pdaPopup = NSPopUpButton()
    private let gtpVisitsField = UIFactory.textField(placeholder: "160", controlSize: .small)
    private let handicapPopup = NSPopUpButton()
    private let allowResignCheck = NSButton(checkboxWithTitle: "允许 AI 认输", target: nil, action: nil)
    private let singleEngineCheck = NSButton(checkboxWithTitle: "单进程对弈省内存", target: nil, action: nil)
    private let humanProfilePopup = NSPopUpButton()

    private let candidateOptions = [1, 2, 3, 4, 5, 6, 8, 10, 12]
    private let pvLengthOptions = [4, 6, 8, 10, 12, 15, 20, 25]
    private let pdaOptions: [(Double, String)] = [
        (0.0, "PDA 0.0 (均势)"),
        (1.0, "PDA +1.0 (让子激进)"),
        (2.0, "PDA +2.0 (强让子)"),
        (-1.0, "PDA -1.0 (稳健)"),
    ]
    private let ownershipOptions: [(Double, String)] = [
        (0.35, "0.35 (宽松)"),
        (0.45, "0.45 (偏积极)"),
        (0.55, "0.55 (标准)"),
        (0.65, "0.65 (稳健)"),
        (0.75, "0.75 (严格实空)"),
    ]
    private let handicapOptions: [(Int, String)] = [
        (0, "分先 (不让子)"),
        (2, "让 2 子"),
        (3, "让 3 子"),
        (4, "让 4 子"),
        (5, "让 5 子"),
        (6, "让 6 子"),
        (7, "让 7 子"),
        (8, "让 8 子"),
        (9, "让 9 子"),
    ]

    init(store: AppStore, popover: NSPopover? = nil) {
        self.store = store
        self.enclosingPopover = popover
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func present(from anchorView: NSView, store: AppStore) -> NSPopover {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        let vc = KataGoQuickConfigPopoverController(store: store, popover: pop)
        pop.contentViewController = vc
        pop.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        return pop
    }

    deinit {
        runtimeRefreshTask?.cancel()
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 416, height: 470))
        setupUI()
        bindStore()
        reloadFromStore()
        refreshRuntimeStatus()
        Task { [weak self] in
            await self?.store.settings.refreshDiscoveredLocalKataGoModels()
        }
    }

    private func setupUI() {
        recoverEngineBtn.target = self
        recoverEngineBtn.action = #selector(handleRecoverEngine)
        recoverEngineBtn.toolTip = "一键重启并重新预热本地 KataGo 分析引擎（卡死或异常时快速恢复）"
        stopEngineBtn.target = self
        stopEngineBtn.action = #selector(handleStopEngine)
        openAdvancedBtn.target = self
        openAdvancedBtn.action = #selector(handleOpenAdvanced)

        let topBar = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            UIFactory.label("本地 KataGo 引擎速调", size: 13, weight: .bold),
            statusPill,
            UIFactory.spacer(),
            recoverEngineBtn,
            stopEngineBtn,
            openAdvancedBtn,
        ])

        localAutoCheck.controlSize = .small
        localAutoCheck.target = self
        localAutoCheck.action = #selector(handleToggleLocalAuto)
        remoteAutoCheck.controlSize = .small
        remoteAutoCheck.target = self
        remoteAutoCheck.action = #selector(handleToggleRemoteAuto)

        let switchRow = UIFactory.hStack(spacing: 14, alignment: .centerY, views: [
            localAutoCheck, remoteAutoCheck, UIFactory.spacer()
        ])

        presetSegment.segmentStyle = .rounded
        presetSegment.controlSize = .small
        presetSegment.target = self
        presetSegment.action = #selector(handlePresetChanged)

        modelPopup.controlSize = .small
        modelPopup.target = self
        modelPopup.action = #selector(handleModelChanged)

        for mode in KataGoComputeBackendMode.allCases {
            backendPopup.addItem(withTitle: mode.displayName)
        }
        backendPopup.controlSize = .small
        backendPopup.target = self
        backendPopup.action = #selector(handleImmediatePopupChange)

        for field in [autoVisitsField, deepVisitsField, scanVisitsField, komiField, gtpVisitsField] {
            field.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            field.alignment = .right
            field.target = self
            field.action = #selector(handleTextNumericCommit)
            field.widthAnchor.constraint(equalToConstant: 58).isActive = true
        }

        for strideMode in KataGoFullScanStrideMode.allCases {
            scanStridePopup.addItem(withTitle: strideMode.displayName)
        }
        scanStridePopup.controlSize = .small
        scanStridePopup.target = self
        scanStridePopup.action = #selector(handleImmediatePopupChange)

        for n in candidateOptions {
            candidatesPopup.addItem(withTitle: "\(n) 个")
        }
        candidatesPopup.controlSize = .small
        candidatesPopup.target = self
        candidatesPopup.action = #selector(handleImmediatePopupChange)

        for len in pvLengthOptions {
            pvLenPopup.addItem(withTitle: "\(len) 手")
        }
        pvLenPopup.controlSize = .small
        pvLenPopup.target = self
        pvLenPopup.action = #selector(handleImmediatePopupChange)

        for (_, label) in ownershipOptions {
            ownershipPopup.addItem(withTitle: label)
        }
        ownershipPopup.controlSize = .small
        ownershipPopup.target = self
        ownershipPopup.action = #selector(handleImmediatePopupChange)

        for rule in KataGoRuleSet.allCases {
            rulesPopup.addItem(withTitle: rule.displayName)
        }
        rulesPopup.controlSize = .small
        rulesPopup.target = self
        rulesPopup.action = #selector(handleRulesPopupChanged)

        for (_, title) in handicapOptions {
            handicapPopup.addItem(withTitle: title)
        }
        handicapPopup.controlSize = .small
        handicapPopup.target = self
        handicapPopup.action = #selector(handleImmediatePopupChange)

        allowResignCheck.controlSize = .small
        allowResignCheck.target = self
        allowResignCheck.action = #selector(handleImmediatePopupChange)

        singleEngineCheck.controlSize = .small
        singleEngineCheck.target = self
        singleEngineCheck.action = #selector(handleImmediatePopupChange)
        singleEngineCheck.toolTip = "开启后本地人机对弈直接复用 Analysis 引擎进程，节省一半显存/内存"

        for (_, title) in pdaOptions {
            pdaPopup.addItem(withTitle: title)
        }
        pdaPopup.controlSize = .small
        pdaPopup.target = self
        pdaPopup.action = #selector(handleImmediatePopupChange)
        pdaPopup.toolTip = "Playout Doubling Advantage：让子棋下调节 AI 激进/稳健程度"

        for (chk, sel) in [
            (policyHeatCheck, #selector(handleTogglePolicyHeat)),
            (stdevHeatCheck, #selector(handleToggleStdevHeat)),
            (deadStoneCheck, #selector(handleToggleDeadStones)),
        ] {
            chk.controlSize = .small
            chk.target = self
            chk.action = sel
        }

        for p in KataGoHumanSLProfilePreset.allCases {
            humanProfilePopup.addItem(withTitle: p.displayName)
        }
        humanProfilePopup.controlSize = .small
        humanProfilePopup.target = self
        humanProfilePopup.action = #selector(handleImmediatePopupChange)

        func labeledRow(_ title: String, control: NSView) -> NSStackView {
            let lbl = UIFactory.label(title, size: 11.5, weight: .medium, color: StudioTheme.secondaryText)
            lbl.widthAnchor.constraint(equalToConstant: 84).isActive = true
            return UIFactory.hStack(spacing: 8, alignment: .centerY, views: [lbl, control])
        }

        let visitsRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("逐手Visits:", size: 11.5, color: StudioTheme.secondaryText),
            autoVisitsField,
            UIFactory.label("深度:", size: 11.5, color: StudioTheme.secondaryText),
            deepVisitsField,
            UIFactory.label("全盘:", size: 11.5, color: StudioTheme.secondaryText),
            scanVisitsField,
            UIFactory.spacer(),
        ])

        let vizRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            UIFactory.label("选点:", size: 11.5, color: StudioTheme.secondaryText),
            candidatesPopup,
            UIFactory.label("变化图:", size: 11.5, color: StudioTheme.secondaryText),
            pvLenPopup,
            UIFactory.label("领地:", size: 11.5, color: StudioTheme.secondaryText),
            ownershipPopup,
        ])

        let vizLayerRow = UIFactory.hStack(spacing: 12, alignment: .centerY, views: [
            UIFactory.label("高级图层:", size: 11.5, color: StudioTheme.secondaryText),
            policyHeatCheck,
            stdevHeatCheck,
            deadStoneCheck,
            UIFactory.spacer(),
        ])

        let rulesRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("规则与贴目:", size: 11.5, weight: .medium, color: StudioTheme.secondaryText),
            rulesPopup,
            komiField,
            pdaPopup,
        ])

        let gtpRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("人机Visits:", size: 11.5, color: StudioTheme.secondaryText),
            gtpVisitsField,
            handicapPopup,
            allowResignCheck,
            UIFactory.spacer(),
        ])

        let gtpRow2 = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            singleEngineCheck,
            UIFactory.spacer(),
        ])

        let applyBtn = UIFactory.button(
            title: "应用数值修改",
            symbol: "checkmark.circle.fill",
            prominent: true,
            controlSize: .small,
            target: self,
            action: #selector(handleTextNumericCommit)
        )
        let footerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("切换档位/下拉框即时生效；修改数字后回车或点右侧应用", size: 10.5, color: StudioTheme.tertiaryText),
            UIFactory.spacer(),
            applyBtn,
        ])

        let rPreset = labeledRow("算力档位:", control: presetSegment)
        let rModel = labeledRow("权重模型:", control: modelPopup)
        let rBackend = labeledRow("硬件加速:", control: backendPopup)
        let rStride = labeledRow("全盘步长:", control: scanStridePopup)
        let rHuman = labeledRow("拟人棋风:", control: humanProfilePopup)

        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            topBar,
            switchRow,
            UIFactory.divider(),
            rPreset,
            rModel,
            rBackend,
            UIFactory.divider(),
            UIFactory.label("搜索计算量与棋盘叠加显示", size: 11.5, weight: .semibold),
            visitsRow,
            rStride,
            vizRow,
            vizLayerRow,
            UIFactory.divider(),
            UIFactory.label("棋规贴目与本地人机对弈", size: 11.5, weight: .semibold),
            rulesRow,
            gtpRow,
            gtpRow2,
            rHuman,
            UIFactory.divider(),
            footerRow,
        ])

        for row in [topBar, switchRow, rPreset, rModel, rBackend, visitsRow, rStride, vizRow, vizLayerRow, rulesRow, gtpRow, gtpRow2, rHuman, footerRow] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        view.addAutoLayoutSubview(stack)
        stack.pinEdges(to: view, insets: .init(top: 12, left: 14, bottom: 12, right: 14))
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 492),
        ])
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .liveGame || $0 == .archive || $0 == .diagnostics || $0 == .settings }
            .sink { [weak self] _ in
                self?.reloadFromStore()
                self?.refreshRuntimeStatus()
            }
            .store(in: &cancellables)
    }

    private func reloadFromStore() {
        let cfg = store.context.localKataGoConfig
        localAutoCheck.state = store.context.localAnalysisEnabled ? .on : .off
        remoteAutoCheck.state = store.context.remoteAnalysisEnabled ? .on : .off

        if let pIdx = KataGoPerformancePreset.allCases.firstIndex(of: cfg.preset) {
            presetSegment.selectedSegment = pIdx
        }
        rebuildModelPopup(selectedPath: cfg.modelPath)

        if let bIdx = KataGoComputeBackendMode.allCases.firstIndex(of: cfg.computeBackend) {
            backendPopup.selectItem(at: bIdx)
        }

        autoVisitsField.stringValue = "\(cfg.autoStepMaxVisits)"
        deepVisitsField.stringValue = "\(cfg.maxVisits)"
        scanVisitsField.stringValue = "\(cfg.fullScanMaxVisits)"
        if let sIdx = KataGoFullScanStrideMode.allCases.firstIndex(of: cfg.fullScanStrideMode) {
            scanStridePopup.selectItem(at: sIdx)
        }

        let candIdx = candidateOptions.enumerated().min(by: { abs($0.element - cfg.maxCandidateCount) < abs($1.element - cfg.maxCandidateCount) })?.offset ?? 5
        candidatesPopup.selectItem(at: candIdx)

        let pvIdx = pvLengthOptions.enumerated().min(by: { abs($0.element - cfg.pvMaxLength) < abs($1.element - cfg.pvMaxLength) })?.offset ?? 3
        pvLenPopup.selectItem(at: pvIdx)

        let ownIdx = ownershipOptions.enumerated().min(by: { abs($0.element.0 - cfg.ownershipThreshold) < abs($1.element.0 - cfg.ownershipThreshold) })?.offset ?? 2
        ownershipPopup.selectItem(at: ownIdx)

        if let rIdx = KataGoRuleSet.allCases.firstIndex(where: { $0.rawValue == cfg.rules.lowercased() }) {
            rulesPopup.selectItem(at: rIdx)
        }
        komiField.stringValue = String(format: "%.1f", cfg.defaultKomi)

        let pdaIdx = pdaOptions.enumerated().min(by: { abs($0.element.0 - cfg.playoutDoublingAdvantage) < abs($1.element.0 - cfg.playoutDoublingAdvantage) })?.offset ?? 0
        pdaPopup.selectItem(at: pdaIdx)
        policyHeatCheck.state = store.context.showPolicyHeatmap ? .on : .off
        stdevHeatCheck.state = store.context.showOwnershipStdev ? .on : .off
        deadStoneCheck.state = store.context.showDeadStoneMarkers ? .on : .off

        gtpVisitsField.stringValue = "\(cfg.gtpMaxVisits)"
        if let hIdx = handicapOptions.firstIndex(where: { $0.0 == cfg.gtpHandicapStones }) {
            handicapPopup.selectItem(at: hIdx)
        } else {
            handicapPopup.selectItem(at: 0)
        }
        allowResignCheck.state = cfg.gtpAllowResignation ? .on : .off
        singleEngineCheck.state = cfg.useSingleEngineForPlay ? .on : .off

        if let hpIdx = KataGoHumanSLProfilePreset.allCases.firstIndex(where: { $0.rawValue == cfg.humanSLProfile }) {
            humanProfilePopup.selectItem(at: hpIdx)
        } else {
            humanProfilePopup.selectItem(at: 0)
        }
        humanProfilePopup.isEnabled = cfg.isHumanModelAvailable
        humanProfilePopup.toolTip = cfg.isHumanModelAvailable
            ? "已检测到 Human SL 权重，可选择人类段位棋风"
            : "需在「完整引擎配置」或「模型管理」中指定 b18c384nbt-humanv0.bin.gz 拟人权重后启用"
    }

    private func rebuildModelPopup(selectedPath: String) {
        modelPopup.removeAllItems()
        let allModels = store.settings.discoveredLocalKataGoModels()
        discoveredMainModels = allModels.filter { !$0.isHumanSLModel }

        if discoveredMainModels.isEmpty {
            if selectedPath.isEmpty {
                modelPopup.addItem(withTitle: "未检测到权重文件…")
            } else {
                let name = URL(fileURLWithPath: selectedPath).lastPathComponent
                discoveredMainModels = [DiscoveredKataGoModel(path: selectedPath, fileName: name, fileSizeMB: 0, isHumanSLModel: false)]
                modelPopup.addItem(withTitle: name)
            }
        } else {
            var matchedIndex: Int?
            for (idx, m) in discoveredMainModels.enumerated() {
                modelPopup.addItem(withTitle: m.displayTitle)
                if m.path == selectedPath {
                    matchedIndex = idx
                }
            }
            if matchedIndex == nil, !selectedPath.isEmpty {
                let name = URL(fileURLWithPath: selectedPath).lastPathComponent
                let custom = DiscoveredKataGoModel(path: selectedPath, fileName: name, fileSizeMB: 0, isHumanSLModel: false)
                discoveredMainModels.insert(custom, at: 0)
                modelPopup.insertItem(withTitle: custom.displayTitle, at: 0)
                matchedIndex = 0
            }
            if let matchedIndex {
                modelPopup.selectItem(at: matchedIndex)
            }
        }
        modelPopup.menu?.addItem(.separator())
        let manageItem = NSMenuItem(title: "管理模型（导入 / 下载至 Application Support）…", action: nil, keyEquivalent: "")
        manageItem.tag = -101
        modelPopup.menu?.addItem(manageItem)
        let browseItem = NSMenuItem(title: "浏览选择其他 .bin.gz 权重…", action: nil, keyEquivalent: "")
        browseItem.tag = -102
        modelPopup.menu?.addItem(browseItem)
    }

    private func refreshRuntimeStatus() {
        runtimeRefreshTask?.cancel()
        runtimeRefreshTask = Task { [weak self] in
            guard let self else { return }
            let st = await self.store.settings.fetchLocalKataGoRuntimeStatus()
            guard !Task.isCancelled else { return }
            let color: NSColor
            if !st.isConfigured {
                color = StudioTheme.vermilion
            } else {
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
            }
            self.statusPill.configure(text: st.summaryBadgeText, color: color)
            self.stopEngineBtn.isEnabled = st.anyProcessRunning
            self.recoverEngineBtn.isEnabled = st.isConfigured && !self.store.settings.isRecoveringKataGoEngine
            self.recoverEngineBtn.title = self.store.settings.isRecoveringKataGoEngine ? "恢复中…" : "恢复引擎"
        }
    }

    private func collectModifiedConfig(markCustomPresetIfVisitsChanged: Bool) -> LocalKataGoConfig {
        var cfg = store.context.localKataGoConfig
        let bAll = KataGoComputeBackendMode.allCases
        let bIdx = backendPopup.indexOfSelectedItem
        if bIdx >= 0, bIdx < bAll.count {
            if cfg.computeBackend != bAll[bIdx], markCustomPresetIfVisitsChanged {
                cfg.preset = .custom
            }
            cfg.computeBackend = bAll[bIdx]
        }

        if let v = Int(autoVisitsField.stringValue.trimmingCharacters(in: .whitespaces)), v > 0 {
            if v != cfg.autoStepMaxVisits, markCustomPresetIfVisitsChanged { cfg.preset = .custom }
            cfg.autoStepMaxVisits = max(10, min(5_000, v))
        }
        if let v = Int(deepVisitsField.stringValue.trimmingCharacters(in: .whitespaces)), v > 0 {
            if v != cfg.maxVisits, markCustomPresetIfVisitsChanged { cfg.preset = .custom }
            cfg.maxVisits = max(10, min(20_000, v))
        }
        if let v = Int(scanVisitsField.stringValue.trimmingCharacters(in: .whitespaces)), v > 0 {
            if v != cfg.fullScanMaxVisits, markCustomPresetIfVisitsChanged { cfg.preset = .custom }
            cfg.fullScanMaxVisits = max(10, min(5_000, v))
        }

        let sAll = KataGoFullScanStrideMode.allCases
        let sIdx = scanStridePopup.indexOfSelectedItem
        if sIdx >= 0, sIdx < sAll.count {
            cfg.fullScanStrideMode = sAll[sIdx]
        }

        let cIdx = candidatesPopup.indexOfSelectedItem
        if cIdx >= 0, cIdx < candidateOptions.count {
            cfg.maxCandidateCount = candidateOptions[cIdx]
        }
        let pIdx = pvLenPopup.indexOfSelectedItem
        if pIdx >= 0, pIdx < pvLengthOptions.count {
            cfg.pvMaxLength = pvLengthOptions[pIdx]
        }
        let oIdx = ownershipPopup.indexOfSelectedItem
        if oIdx >= 0, oIdx < ownershipOptions.count {
            cfg.ownershipThreshold = ownershipOptions[oIdx].0
        }

        let rAll = KataGoRuleSet.allCases
        let rIdx = rulesPopup.indexOfSelectedItem
        if rIdx >= 0, rIdx < rAll.count {
            cfg.rules = rAll[rIdx].rawValue
        }
        if let km = Double(komiField.stringValue.trimmingCharacters(in: .whitespaces)) {
            cfg.defaultKomi = max(-50.0, min(50.0, km))
        }
        let pdaIdx = pdaPopup.indexOfSelectedItem
        if pdaIdx >= 0, pdaIdx < pdaOptions.count {
            cfg.playoutDoublingAdvantage = pdaOptions[pdaIdx].0
        }

        if let gv = Int(gtpVisitsField.stringValue.trimmingCharacters(in: .whitespaces)), gv > 0 {
            cfg.gtpMaxVisits = max(10, min(10_000, gv))
        }
        let hIdx = handicapPopup.indexOfSelectedItem
        if hIdx >= 0, hIdx < handicapOptions.count {
            cfg.gtpHandicapStones = handicapOptions[hIdx].0
        }
        cfg.gtpAllowResignation = (allowResignCheck.state == .on)
        cfg.useSingleEngineForPlay = (singleEngineCheck.state == .on)

        let hpAll = KataGoHumanSLProfilePreset.allCases
        let hpIdx = humanProfilePopup.indexOfSelectedItem
        if hpIdx >= 0, hpIdx < hpAll.count, cfg.isHumanModelAvailable {
            cfg.humanSLProfile = hpAll[hpIdx].rawValue
        }
        return cfg
    }

    // MARK: - Actions

    @objc private func handleToggleLocalAuto() {
        if (localAutoCheck.state == .on) != store.context.localAnalysisEnabled {
            store.settings.toggleLocalAnalysisEnabled()
        }
    }

    @objc private func handleToggleRemoteAuto() {
        if (remoteAutoCheck.state == .on) != store.context.remoteAnalysisEnabled {
            store.settings.toggleRemoteAnalysisEnabled()
        }
    }

    @objc private func handleTogglePolicyHeat() {
        store.settings.setShowPolicyHeatmap(policyHeatCheck.state == .on)
    }

    @objc private func handleToggleStdevHeat() {
        store.settings.setShowOwnershipStdev(stdevHeatCheck.state == .on)
    }

    @objc private func handleToggleDeadStones() {
        store.settings.setShowDeadStoneMarkers(deadStoneCheck.state == .on)
    }

    @objc private func handlePresetChanged() {
        let idx = presetSegment.selectedSegment
        let all = KataGoPerformancePreset.allCases
        guard idx >= 0, idx < all.count else { return }
        Task { [weak self] in
            await self?.store.settings.applyLocalKataGoPreset(all[idx])
        }
    }

    @objc private func handleModelChanged() {
        let selectedTag = modelPopup.selectedItem?.tag ?? 0
        if selectedTag == -101 {
            enclosingPopover?.performClose(nil)
            store.settings.openKataGoModelManager()
            return
        }
        if selectedTag == -102 {
            let panel = NSOpenPanel()
            panel.title = "选择 KataGo 神经网络权重 (.bin.gz / .txt.gz)"
            panel.allowsMultipleSelection = false
            let managedDir = store.settings.modelsDirectoryURL
            panel.directoryURL = FileManager.default.fileExists(atPath: managedDir.path)
                ? managedDir
                : URL(fileURLWithPath: "/opt/homebrew/share/katago")
            if panel.runModal() == .OK, let url = panel.url {
                var cfg = store.context.localKataGoConfig
                cfg.modelPath = url.path
                Task { [weak self] in
                    await self?.store.settings.updateLocalKataGoConfig(cfg)
                }
            } else {
                reloadFromStore()
            }
            return
        }

        let idx = modelPopup.indexOfSelectedItem
        if idx >= 0 && idx < discoveredMainModels.count {
            var cfg = store.context.localKataGoConfig
            cfg.modelPath = discoveredMainModels[idx].path
            Task { [weak self] in
                await self?.store.settings.updateLocalKataGoConfig(cfg)
            }
        }
    }

    @objc private func handleRulesPopupChanged() {
        let rAll = KataGoRuleSet.allCases
        let rIdx = rulesPopup.indexOfSelectedItem
        if rIdx >= 0, rIdx < rAll.count, store.context.localKataGoConfig.autoSyncKomiWithRules {
            komiField.stringValue = String(format: "%.1f", rAll[rIdx].recommendedKomi)
        }
        handleImmediatePopupChange()
    }

    @objc private func handleImmediatePopupChange() {
        let updated = collectModifiedConfig(markCustomPresetIfVisitsChanged: true)
        Task { [weak self] in
            await self?.store.settings.updateLocalKataGoConfig(updated, silentToast: true)
        }
    }

    @objc private func handleTextNumericCommit() {
        let updated = collectModifiedConfig(markCustomPresetIfVisitsChanged: true)
        Task { [weak self] in
            await self?.store.settings.updateLocalKataGoConfig(updated)
        }
    }

    @objc private func handleRecoverEngine() {
        Task { [weak self] in
            await self?.store.settings.recoverLocalKataGoEngine()
            self?.refreshRuntimeStatus()
        }
    }

    @objc private func handleStopEngine() {
        Task { [weak self] in
            await self?.store.settings.stopLocalKataGoEngines()
            self?.refreshRuntimeStatus()
        }
    }

    @objc private func handleOpenAdvanced() {
        enclosingPopover?.performClose(nil)
        store.settings.openKataGoAdvancedSettings()
    }
}
