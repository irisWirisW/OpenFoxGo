import AppKit
import Foundation
import YehuGoKit

/// Focused modal sheet for configuring rules and sending a game invitation to a specific
/// lobby/profile player (`100133`), or counter-proposing modified rules (`100142`) on an
/// incoming `GameRuleConfirmNotify`.
@MainActor
final class InvitePlayerSheetController: NSViewController {
    enum Mode {
        case invite(target: InviteTargetPlayer)
        case counterPropose(confirm: GameRuleConfirmNotify)
    }

    private let store: AppStore
    private let mode: Mode

    // Target header card
    private let titleLabel = UIFactory.label("", size: 16, weight: .bold)
    private let targetNameLabel = UIFactory.label("", size: 14, weight: .semibold)
    private let targetMetaLabel = UIFactory.label("", size: 11.5, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let targetRankPill = PillBadge(text: "—", color: StudioTheme.jade)
    private let targetStatusPill = PillBadge(text: "", color: StudioTheme.secondaryText)

    // Rule configuration controls
    private let playingTypeSegment = NSSegmentedControl(labels: ["友谊赛（不计升降）", "段位升降级"], trackingMode: .selectOne, target: nil, action: nil)
    private let boardSizeSegment = NSSegmentedControl(labels: ["19 路", "13 路", "9 路"], trackingMode: .selectOne, target: nil, action: nil)
    private let chessRuleSegment = NSSegmentedControl(labels: ["中国规则（3¾子）", "日韩规则（6.5目）"], trackingMode: .selectOne, target: nil, action: nil)
    private let colorSegment = NSSegmentedControl(labels: ["猜先", "我执黑", "我执白"], trackingMode: .selectOne, target: nil, action: nil)
    private let handicapPopup = NSPopUpButton()
    private let mainMinutesPopup = NSPopUpButton()
    private let byoyomiSecondsPopup = NSPopUpButton()
    private let byoyomiPeriodsPopup = NSPopUpButton()

    private let allowRetractCheck = NSButton(checkboxWithTitle: "允许悔棋", target: nil, action: nil)
    private let allowJudgeCheck = NSButton(checkboxWithTitle: "允许形势判断", target: nil, action: nil)
    private let allowDrawCheck = NSButton(checkboxWithTitle: "允许申请和棋", target: nil, action: nil)

    // Live preview & footer
    private let previewCard = CardView()
    private let previewLabel = UIFactory.label("", size: 11.5, color: StudioTheme.primaryText, lines: 2)
    private let komiNoteLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 1)
    private let cancelBtn = UIFactory.button(title: "取消", controlSize: .regular)
    private let submitBtn = UIFactory.button(title: "发送约战邀请", symbol: "paperplane.fill", prominent: true, controlSize: .regular)

    private var isSubmitting = false

    private let handicapOptions: [(title: String, value: Int32)] = [
        ("分先（标准贴目）", 0),
        ("让先（黑不贴目）", 1),
        ("让 2 子", 2),
        ("让 3 子", 3),
        ("让 4 子", 4),
        ("让 5 子", 5),
        ("让 6 子", 6),
        ("让 7 子", 7),
        ("让 8 子", 8),
        ("让 9 子", 9),
    ]

    init(store: AppStore, mode: Mode) {
        self.store = store
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 470))
        setupUI()
        loadInitialPreset()
        updatePreview()
    }

    private func setupUI() {
        // 1. Header + Target summary card
        let targetCard = CardView()
        targetCard.cornerRadius = 10
        targetCard.fillColor = StudioTheme.jade.withAlphaComponent(0.07)
        targetCard.borderColor = StudioTheme.jade.withAlphaComponent(0.24)

        switch mode {
        case .invite(let target):
            titleLabel.stringValue = "发送对弈邀请"
            targetNameLabel.stringValue = target.displayName
            targetMetaLabel.stringValue = "UID \(target.uid)"
            if !target.rankDisplay.isEmpty {
                targetRankPill.configure(text: target.rankDisplay, color: StudioTheme.jade)
                targetRankPill.isHidden = false
            } else {
                targetRankPill.isHidden = true
            }
            if let status = target.status {
                let color: NSColor = status == .idle ? StudioTheme.jade : (status == .watching ? StudioTheme.indigo : StudioTheme.amber)
                targetStatusPill.configure(text: status.displayName, color: color)
                targetStatusPill.isHidden = false
            } else {
                targetStatusPill.isHidden = true
            }
            submitBtn.title = "发送约战邀请"

        case .counterPropose(let confirm):
            let info = store.play.formatRuleConfirmSummary(confirm)
            titleLabel.stringValue = "修改约战规则并回发"
            targetNameLabel.stringValue = info.opponentName
            targetMetaLabel.stringValue = "UID \(info.opponentUID) · 会话 #\(confirm.sessionID)"
            if !info.opponentRank.isEmpty {
                targetRankPill.configure(text: info.opponentRank, color: StudioTheme.indigo)
                targetRankPill.isHidden = false
            } else {
                targetRankPill.isHidden = true
            }
            targetStatusPill.configure(text: "规则协商", color: StudioTheme.amber)
            targetStatusPill.isHidden = false
            submitBtn.title = "发送修改提议"
        }

        let targetLeft = UIFactory.vStack(spacing: 3, alignment: .leading, views: [targetNameLabel, targetMetaLabel])
        let targetRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            targetLeft, UIFactory.spacer(), targetRankPill, targetStatusPill,
        ])
        targetCard.addAutoLayoutSubview(targetRow)
        targetRow.pinEdges(to: targetCard, insets: .init(top: 9, left: 12, bottom: 9, right: 12))

        // 2. Rule form controls
        for seg in [playingTypeSegment, boardSizeSegment, chessRuleSegment, colorSegment] {
            seg.segmentStyle = .rounded
            seg.controlSize = .small
            seg.target = self
            seg.action = #selector(ruleControlChanged)
        }

        for opt in handicapOptions { handicapPopup.addItem(withTitle: opt.title) }
        for mins in SavedInviteRulePreset.allowedMainMinutes { mainMinutesPopup.addItem(withTitle: "\(mins) 分钟") }
        for secs in SavedInviteRulePreset.allowedByoyomiSeconds { byoyomiSecondsPopup.addItem(withTitle: "\(secs) 秒") }
        for cnt in SavedInviteRulePreset.allowedByoyomiPeriods { byoyomiPeriodsPopup.addItem(withTitle: "\(cnt) 次") }

        for popup in [handicapPopup, mainMinutesPopup, byoyomiSecondsPopup, byoyomiPeriodsPopup] {
            popup.controlSize = .small
            popup.target = self
            popup.action = #selector(ruleControlChanged)
        }

        for chk in [allowRetractCheck, allowJudgeCheck, allowDrawCheck] {
            chk.font = .systemFont(ofSize: 12)
            chk.controlSize = .small
            chk.target = self
            chk.action = #selector(ruleControlChanged)
        }

        let timeRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            mainMinutesPopup,
            UIFactory.label("+", size: 11, color: StudioTheme.secondaryText),
            byoyomiSecondsPopup,
            UIFactory.label("×", size: 11, color: StudioTheme.secondaryText),
            byoyomiPeriodsPopup,
        ])

        let checksRow = UIFactory.hStack(spacing: 14, alignment: .centerY, views: [
            allowRetractCheck, allowJudgeCheck, allowDrawCheck, UIFactory.spacer(),
        ])

        func formRow(_ label: String, control: NSView) -> NSStackView {
            let lbl = UIFactory.label(label, size: 12, weight: .medium, color: StudioTheme.secondaryText)
            lbl.alignment = .right
            lbl.translatesAutoresizingMaskIntoConstraints = false
            lbl.widthAnchor.constraint(equalToConstant: 74).isActive = true
            let row = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [lbl, control])
            return row
        }

        let formRows: [NSView] = [
            formRow("对局性质", control: playingTypeSegment),
            formRow("棋盘路数", control: boardSizeSegment),
            formRow("规则体系", control: chessRuleSegment),
            formRow("先后手", control: colorSegment),
            formRow("让子设置", control: handicapPopup),
            formRow("局时读秒", control: timeRow),
            formRow("附加选项", control: checksRow),
        ]
        let formStack = UIFactory.vStack(spacing: 10, alignment: .leading, views: formRows)
        for r in formRows {
            r.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
        }

        // 3. Live preview banner
        previewCard.cornerRadius = 8
        previewCard.fillColor = StudioTheme.subtleFill
        previewCard.borderColor = StudioTheme.hairline
        let previewStack = UIFactory.vStack(spacing: 3, alignment: .leading, views: [previewLabel, komiNoteLabel])
        previewCard.addAutoLayoutSubview(previewStack)
        previewStack.pinEdges(to: previewCard, insets: .init(top: 8, left: 10, bottom: 8, right: 10))

        // 4. Footer actions
        cancelBtn.target = self
        cancelBtn.action = #selector(handleCancel)
        cancelBtn.keyEquivalent = "\u{1b}"
        submitBtn.target = self
        submitBtn.action = #selector(handleSubmit)
        submitBtn.keyEquivalent = "\r"

        let footer = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.spacer(), cancelBtn, submitBtn,
        ])

        let main = UIFactory.vStack(spacing: 13, alignment: .leading, views: [
            titleLabel,
            targetCard,
            formStack,
            previewCard,
            UIFactory.divider(),
            footer,
        ])
        for v in [targetCard, formStack, previewCard, footer] {
            v.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true
        }

        view.addAutoLayoutSubview(main)
        main.pinEdges(to: view, insets: .init(top: 18, left: 20, bottom: 16, right: 20))
    }

    private func loadInitialPreset() {
        let preset: SavedInviteRulePreset = {
            switch mode {
            case .invite:
                return store.play.savedInviteRulePreset
            case .counterPropose(let confirm):
                if let rule = confirm.rule {
                    return SavedInviteRulePreset.fromProtoGameRule(rule, myUID: store.context.myUID)
                }
                return store.play.savedInviteRulePreset
            }
        }()

        playingTypeSegment.selectedSegment = (preset.playingType == 1) ? 1 : 0
        if let idx = SavedInviteRulePreset.allowedBoardSizes.firstIndex(of: preset.boardSize) {
            boardSizeSegment.selectedSegment = idx
        } else {
            boardSizeSegment.selectedSegment = 0
        }
        chessRuleSegment.selectedSegment = (preset.chessRule == 2) ? 1 : 0
        colorSegment.selectedSegment = max(0, min(2, preset.colorPreference.rawValue))

        if let hIdx = handicapOptions.firstIndex(where: { $0.value == preset.handicap }) {
            handicapPopup.selectItem(at: hIdx)
        } else {
            handicapPopup.selectItem(at: 0)
        }
        if let mIdx = SavedInviteRulePreset.allowedMainMinutes.firstIndex(of: preset.mainMinutes) {
            mainMinutesPopup.selectItem(at: mIdx)
        } else {
            mainMinutesPopup.selectItem(at: 2)
        }
        if let sIdx = SavedInviteRulePreset.allowedByoyomiSeconds.firstIndex(of: preset.byoyomiSeconds) {
            byoyomiSecondsPopup.selectItem(at: sIdx)
        } else {
            byoyomiSecondsPopup.selectItem(at: 2)
        }
        if let pIdx = SavedInviteRulePreset.allowedByoyomiPeriods.firstIndex(of: preset.byoyomiPeriods) {
            byoyomiPeriodsPopup.selectItem(at: pIdx)
        } else {
            byoyomiPeriodsPopup.selectItem(at: 1)
        }

        allowRetractCheck.state = preset.allowRetract ? .on : .off
        allowJudgeCheck.state = preset.allowJudgeSituation ? .on : .off
        allowDrawCheck.state = preset.allowDraw ? .on : .off
    }

    private func currentPreset() -> SavedInviteRulePreset {
        let playingType: Int32 = (playingTypeSegment.selectedSegment == 1) ? 1 : 2
        let boardIdx = max(0, min(SavedInviteRulePreset.allowedBoardSizes.count - 1, boardSizeSegment.selectedSegment))
        let boardSize = SavedInviteRulePreset.allowedBoardSizes[boardIdx]
        let chessRule: Int32 = (chessRuleSegment.selectedSegment == 1) ? 2 : 1
        let color = InviteColorPreference(rawValue: colorSegment.selectedSegment) ?? .guess
        let hIdx = max(0, min(handicapOptions.count - 1, handicapPopup.indexOfSelectedItem))
        let handicap = handicapOptions[hIdx].value
        let mIdx = max(0, min(SavedInviteRulePreset.allowedMainMinutes.count - 1, mainMinutesPopup.indexOfSelectedItem))
        let sIdx = max(0, min(SavedInviteRulePreset.allowedByoyomiSeconds.count - 1, byoyomiSecondsPopup.indexOfSelectedItem))
        let pIdx = max(0, min(SavedInviteRulePreset.allowedByoyomiPeriods.count - 1, byoyomiPeriodsPopup.indexOfSelectedItem))

        return SavedInviteRulePreset(
            playingType: playingType,
            boardSize: boardSize,
            chessRule: chessRule,
            handicap: handicap,
            colorPreference: color,
            mainMinutes: SavedInviteRulePreset.allowedMainMinutes[mIdx],
            byoyomiSeconds: SavedInviteRulePreset.allowedByoyomiSeconds[sIdx],
            byoyomiPeriods: SavedInviteRulePreset.allowedByoyomiPeriods[pIdx],
            allowRetract: allowRetractCheck.state == .on,
            allowJudgeSituation: allowJudgeCheck.state == .on,
            allowDraw: allowDrawCheck.state == .on
        )
    }

    private func updatePreview() {
        let preset = currentPreset()
        let rule = preset.toProtoGameRule(myUID: store.context.myUID, targetUID: 0)
        previewLabel.stringValue = "规则预览：\(rule.summaryText) · \(preset.colorPreference.displayName)"

        var notes: [String] = ["贴目：\(preset.komiDescription)"]
        if preset.playingType == 1 && preset.handicap > 0 {
            notes.append("提示：升降级对局通常采用分先，具体以野狐服务器校验为准")
        }
        var flags: [String] = []
        if preset.allowRetract { flags.append("可悔棋") }
        if preset.allowJudgeSituation { flags.append("可形势判断") }
        if preset.allowDraw { flags.append("可和棋") }
        if !flags.isEmpty {
            notes.append(flags.joined(separator: "/"))
        }
        komiNoteLabel.stringValue = notes.joined(separator: " · ")
    }

    @objc private func ruleControlChanged() {
        updatePreview()
    }

    @objc private func handleCancel() {
        dismiss(nil)
    }

    @objc private func handleSubmit() {
        guard !isSubmitting else { return }
        isSubmitting = true
        let preset = currentPreset()
        let originalTitle = submitBtn.title
        submitBtn.isEnabled = false
        submitBtn.title = "发送中…"

        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok: Bool
            switch self.mode {
            case .invite(let target):
                ok = await self.store.play.invitePlayer(target: target, preset: preset)
            case .counterPropose(let confirm):
                ok = await self.store.play.proposeChangedGameRule(for: confirm, preset: preset)
            }
            self.isSubmitting = false
            self.submitBtn.isEnabled = true
            self.submitBtn.title = originalTitle
            if ok {
                self.dismiss(nil)
            }
        }
    }
}
