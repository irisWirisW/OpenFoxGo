import AppKit
import Combine
import Foundation
import YehuGoKit

/// Compact sheet for launching AI Sparring, Friend Challenge / Room Code lookup,
/// or Challenge Arena (`CHALLENGE_MGR = 30070`) registration without cluttering the Play workspace.
@MainActor
final class ChallengeSheetController: NSViewController {
    private let store: AppStore
    private var cancellables = Set<AnyCancellable>()

    private let tabSegment = NSSegmentedControl(labels: ["AI 切磋", "好友约战", "擂台挑战赛"], trackingMode: .selectOne, target: nil, action: nil)
    private let aiPane = NSView()
    private let friendPane = NSView()
    private let arenaPane = NSView()

    // AI controls
    private let aiGradePopup = NSPopUpButton()
    private let aiBoardPopup = NSPopUpButton()
    private let aiColorPopup = NSPopUpButton()
    private let aiTimePopup = NSPopUpButton()

    // Friend controls
    private let targetUIDField = UIFactory.textField(placeholder: "输入对手野狐 UID")
    private let friendPlayingTypePopup = NSPopUpButton()
    private let friendBoardPopup = NSPopUpButton()
    private let friendRulePopup = NSPopUpButton()
    private let friendColorPopup = NSPopUpButton()
    private let friendMainTimePopup = NSPopUpButton()
    private let friendByoyomiPopup = NSPopUpButton()
    private let inviteStatusLabel = UIFactory.label("", size: 11, color: StudioTheme.amber, lines: 2)
    private let cancelInviteBtn = UIFactory.button(title: "取消当前约战", destructive: true, controlSize: .small)
    private let roomCodeField = UIFactory.textField(placeholder: "输入 6 位邀请码或挑战房 ID")
    private let lookupResultLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 2)

    // Challenge Arena (`CHALLENGE_MGR = 30070`) controls
    private let arenaStatusLabel = UIFactory.label("点击“刷新挑战赛”获取当前擂台房间", size: 12, color: StudioTheme.primaryText, lines: 2)
    private let arenaMetaLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, lines: 2)
    private let arenaRegisterBtn = UIFactory.button(title: "报名排队", symbol: "flag.checkered", prominent: true, controlSize: .small)
    private let arenaUnregisterBtn = UIFactory.button(title: "取消报名", destructive: true, controlSize: .small)
    private let arenaNotifyCheck = NSButton(checkboxWithTitle: "接收挑战赛开赛提醒", target: nil, action: nil)
    private let arenaQueueLabel = UIFactory.label("暂无报名队列", size: 11, color: StudioTheme.secondaryText, lines: 6)

    private let aiGrades: [(String, Int32)] = [
        ("业余 5K", 13), ("业余 1K", 17), ("业余 1段", 18),
        ("业余 3段", 20), ("业余 5段", 22), ("业余 7段", 24), ("野狐 9段", 26),
    ]

    init(store: AppStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 430))
        setupUI()
        bindStore()
        renderState()
        if store.context.isConnectedFGW {
            Task { await store.play.refreshFieldOnlineCountsIfNeeded() }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        Task { await store.play.unsubscribeChallengeList() }
    }

    private func setupUI() {
        let title = UIFactory.label("AI 切磋 · 好友约战 · 擂台挑战赛", size: 16, weight: .bold)

        tabSegment.segmentStyle = .rounded
        tabSegment.selectedSegment = 0
        tabSegment.target = self
        tabSegment.action = #selector(tabChanged)

        let host = NSView()
        buildAIPane()
        buildFriendPane()
        buildArenaPane()
        for pane in [aiPane, friendPane, arenaPane] {
            host.addAutoLayoutSubview(pane)
            pane.pinEdges(to: host)
        }
        friendPane.isHidden = true
        arenaPane.isHidden = true

        let closeBtn = UIFactory.button(title: "关闭", target: self, action: #selector(closeSheet))
        let footer = UIFactory.hStack(spacing: 8, views: [UIFactory.spacer(), closeBtn])

        let main = UIFactory.vStack(spacing: 12, alignment: .leading, views: [
            title, tabSegment, host, UIFactory.divider(), footer
        ])
        for v in [tabSegment, host, footer] {
            v.widthAnchor.constraint(equalTo: main.widthAnchor).isActive = true
        }
        view.addAutoLayoutSubview(main)
        main.pinEdges(to: view, insets: .init(top: 18, left: 20, bottom: 16, right: 20))
    }

    private func buildAIPane() {
        for g in aiGrades { aiGradePopup.addItem(withTitle: g.0) }
        aiGradePopup.selectItem(at: 4)
        aiBoardPopup.addItems(withTitles: ["19 路标准", "13 路", "9 路"])
        aiColorPopup.addItems(withTitles: ["猜先 / 随机", "执黑先行", "执白后行"])
        aiTimePopup.addItems(withTitles: ["10 分钟 + 30秒3次", "20 分钟 + 30秒3次", "5 分钟快棋"])

        let startAIBtn = UIFactory.button(title: "开始 AI 对局", symbol: "cpu", prominent: true, target: self, action: #selector(launchAI))
        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            UIFactory.label("AI 棋力水平", size: 11, color: StudioTheme.secondaryText),
            aiGradePopup,
            UIFactory.hStack(spacing: 8, views: [aiBoardPopup, aiColorPopup]),
            aiTimePopup,
            startAIBtn,
        ])
        for v in [aiGradePopup, aiTimePopup, startAIBtn] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        aiPane.addAutoLayoutSubview(stack)
        stack.pinEdges(to: aiPane)
    }

    private func buildFriendPane() {
        let preset = store.play.savedInviteRulePreset
        friendPlayingTypePopup.addItems(withTitles: ["友谊赛（不计升降）", "段位升降级"])
        friendPlayingTypePopup.selectItem(at: preset.playingType == 1 ? 1 : 0)

        friendBoardPopup.addItems(withTitles: ["19 路", "13 路", "9 路"])
        if let bIdx = SavedInviteRulePreset.allowedBoardSizes.firstIndex(of: preset.boardSize) {
            friendBoardPopup.selectItem(at: bIdx)
        }

        friendRulePopup.addItems(withTitles: ["中国规则", "日韩规则"])
        friendRulePopup.selectItem(at: preset.chessRule == 2 ? 1 : 0)

        friendColorPopup.addItems(withTitles: ["猜先", "我执黑", "我执白"])
        friendColorPopup.selectItem(at: max(0, min(2, preset.colorPreference.rawValue)))

        for mins in SavedInviteRulePreset.allowedMainMinutes {
            friendMainTimePopup.addItem(withTitle: "局时 \(mins) 分")
        }
        if let mIdx = SavedInviteRulePreset.allowedMainMinutes.firstIndex(of: preset.mainMinutes) {
            friendMainTimePopup.selectItem(at: mIdx)
        } else {
            friendMainTimePopup.selectItem(at: 2)
        }

        friendByoyomiPopup.addItems(withTitles: ["读秒 30秒×3次", "读秒 20秒×3次", "读秒 60秒×3次", "读秒 30秒×5次"])
        switch (preset.byoyomiSeconds, preset.byoyomiPeriods) {
        case (20, 3): friendByoyomiPopup.selectItem(at: 1)
        case (60, 3): friendByoyomiPopup.selectItem(at: 2)
        case (30, 5): friendByoyomiPopup.selectItem(at: 3)
        default: friendByoyomiPopup.selectItem(at: 0)
        }

        for p in [friendPlayingTypePopup, friendBoardPopup, friendRulePopup, friendColorPopup, friendMainTimePopup, friendByoyomiPopup] {
            p.controlSize = .small
        }

        let ruleRow1 = UIFactory.hStack(spacing: 6, views: [friendPlayingTypePopup, friendBoardPopup, friendRulePopup])
        let ruleRow2 = UIFactory.hStack(spacing: 6, views: [friendColorPopup, friendMainTimePopup, friendByoyomiPopup])

        let inviteBtn = UIFactory.button(title: "发送约战邀请", symbol: "paperplane.fill", prominent: true, target: self, action: #selector(sendInvite))
        cancelInviteBtn.target = self
        cancelInviteBtn.action = #selector(cancelInvite)
        let inviteRow = UIFactory.hStack(spacing: 8, views: [inviteBtn, cancelInviteBtn, UIFactory.spacer()])
        inviteStatusLabel.isHidden = true

        let lookupBtn = UIFactory.button(title: "查邀请码", controlSize: .small, target: self, action: #selector(lookupCode))
        let joinCodeBtn = UIFactory.button(title: "一键加入约战", symbol: "bolt.fill", prominent: true, controlSize: .small, target: self, action: #selector(joinInviteCode))
        let challengeRoomBtn = UIFactory.button(title: "查挑战房", controlSize: .small, target: self, action: #selector(lookupChallengeRoom))
        let codeRow = UIFactory.hStack(spacing: 6, views: [roomCodeField, lookupBtn, joinCodeBtn, challengeRoomBtn])

        let stack = UIFactory.vStack(spacing: 9, alignment: .leading, views: [
            UIFactory.label("指定对手 UID 约战（也可直接在大厅在线棋友列表中点击「约战」）", size: 11, color: StudioTheme.secondaryText),
            targetUIDField,
            ruleRow1,
            ruleRow2,
            inviteRow,
            inviteStatusLabel,
            UIFactory.divider(),
            UIFactory.label("邀请码 / 挑战房查询", size: 11, color: StudioTheme.secondaryText),
            codeRow,
            lookupResultLabel,
        ])
        for v in [targetUIDField, ruleRow1, ruleRow2, inviteRow, inviteStatusLabel, codeRow, lookupResultLabel] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        friendPane.addAutoLayoutSubview(stack)
        stack.pinEdges(to: friendPane)
    }

    private func buildArenaPane() {
        let refreshBtn = UIFactory.button(title: "刷新挑战赛", symbol: "arrow.clockwise", controlSize: .small, target: self, action: #selector(refreshArena))
        arenaRegisterBtn.target = self
        arenaRegisterBtn.action = #selector(registerArena)
        arenaUnregisterBtn.target = self
        arenaUnregisterBtn.action = #selector(unregisterArena)
        arenaNotifyCheck.font = .systemFont(ofSize: 11)
        arenaNotifyCheck.target = self
        arenaNotifyCheck.action = #selector(toggleArenaNotify)

        let actionRow = UIFactory.hStack(spacing: 8, views: [refreshBtn, arenaRegisterBtn, arenaUnregisterBtn, UIFactory.spacer()])
        let stack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            arenaStatusLabel,
            arenaMetaLabel,
            actionRow,
            arenaNotifyCheck,
            UIFactory.divider(),
            UIFactory.label("报名队列预览", size: 11, color: StudioTheme.secondaryText),
            arenaQueueLabel,
        ])
        for v in [arenaStatusLabel, arenaMetaLabel, actionRow, arenaQueueLabel] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        arenaPane.addAutoLayoutSubview(stack)
        stack.pinEdges(to: arenaPane)
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .liveGame }
            .sink { [weak self] _ in self?.renderState() }
            .store(in: &cancellables)
    }

    private func renderState() {
        if let outgoing = store.play.outgoingInvite {
            cancelInviteBtn.isHidden = false
            let codeTag = outgoing.roomCode.isEmpty ? "" : " · 邀请码 \(outgoing.roomCode)"
            inviteStatusLabel.stringValue = "等待 \(outgoing.targetName) 应答（剩余 \(outgoing.remainingSeconds)s）· \(outgoing.rule.summaryText)\(codeTag)"
            inviteStatusLabel.isHidden = false
        } else {
            cancelInviteBtn.isHidden = true
            inviteStatusLabel.isHidden = true
        }
        lookupResultLabel.stringValue = store.play.inviteLookupSummary

        arenaNotifyCheck.state = store.play.challengeAllowNotify ? .on : .off
        if let info = store.play.challengeRoomInfo, let rk = info.roomKey, rk.isValid {
            arenaStatusLabel.stringValue = "当前擂台：房间 #\(rk.roomID) · 状态：\(store.play.challengeUserState.displayText)"
            arenaMetaLabel.stringValue = "围观 \(info.obMemberCount) 人 · 已报名 \(store.play.challengeRegisterCount) 人 · 下局倒计时 \(store.play.challengeRemainSeconds)s · 抽中概率 \(store.play.challengeSelectedProbability)%"
            let canRegister = store.play.challengeUserState == .unregistered
            arenaRegisterBtn.isEnabled = canRegister && !store.play.isLoadingChallenge
            arenaUnregisterBtn.isEnabled = (store.play.challengeUserState == .registered) && !store.play.isLoadingChallenge
        } else {
            arenaStatusLabel.stringValue = store.play.isLoadingChallenge ? "正在查询擂台挑战赛…" : "当前暂无进行中的擂台挑战赛（或点击刷新）"
            arenaMetaLabel.stringValue = store.play.inviteLookupSummary
            arenaRegisterBtn.isEnabled = false
            arenaUnregisterBtn.isEnabled = false
        }

        if store.play.challengeRegisterList.isEmpty {
            arenaQueueLabel.stringValue = "暂无报名队列成员"
        } else {
            arenaQueueLabel.stringValue = store.play.challengeRegisterList.prefix(6).map { u in
                "• \(u.displayName)（\(u.rankDisplay)）· 胜\(u.challengeWinCount)/负\(u.challengeLossCount) · \(u.state.displayText)"
            }.joined(separator: "\n")
        }
    }

    @objc private func tabChanged() {
        let idx = tabSegment.selectedSegment
        aiPane.isHidden = idx != 0
        friendPane.isHidden = idx != 1
        arenaPane.isHidden = idx != 2
        if idx == 2, store.context.isConnectedFGW, store.play.challengeRoomInfo == nil {
            Task { await store.play.loadActiveChallengeRoom() }
        }
    }

    @objc private func launchAI() {
        let gradeIdx = max(0, min(aiGrades.count - 1, aiGradePopup.indexOfSelectedItem))
        let boardSizes: [Int32] = [19, 13, 9]
        let colors: [ProtoStoneColor] = [.empty, .black, .white]
        let mins: [Int32] = [10, 20, 5]
        let bSize = boardSizes[max(0, min(2, aiBoardPopup.indexOfSelectedItem))]
        let col = colors[max(0, min(2, aiColorPopup.indexOfSelectedItem))]
        let m = mins[max(0, min(2, aiTimePopup.indexOfSelectedItem))]
        Task {
            await store.play.startAISparring(aiGrade: aiGrades[gradeIdx].1, boardSize: bSize, color: col, mainMinutes: m)
            dismiss(nil)
        }
    }

    @objc private func sendInvite() {
        guard let uid = Int64(targetUIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), uid > 0 else {
            store.context.showToast("请输入有效的对手数字 UID", isError: true)
            return
        }
        var preset = store.play.savedInviteRulePreset
        preset.playingType = (friendPlayingTypePopup.indexOfSelectedItem == 1) ? 1 : 2
        let bIdx = max(0, min(SavedInviteRulePreset.allowedBoardSizes.count - 1, friendBoardPopup.indexOfSelectedItem))
        preset.boardSize = SavedInviteRulePreset.allowedBoardSizes[bIdx]
        preset.chessRule = (friendRulePopup.indexOfSelectedItem == 1) ? 2 : 1
        preset.colorPreference = InviteColorPreference(rawValue: friendColorPopup.indexOfSelectedItem) ?? .guess
        let mIdx = max(0, min(SavedInviteRulePreset.allowedMainMinutes.count - 1, friendMainTimePopup.indexOfSelectedItem))
        preset.mainMinutes = SavedInviteRulePreset.allowedMainMinutes[mIdx]
        let byoChoices: [(Int32, Int32)] = [(30, 3), (20, 3), (60, 3), (30, 5)]
        let byoIdx = max(0, min(byoChoices.count - 1, friendByoyomiPopup.indexOfSelectedItem))
        preset.byoyomiSeconds = byoChoices[byoIdx].0
        preset.byoyomiPeriods = byoChoices[byoIdx].1

        let knownLobbyUser = store.community.lobbyOnlineUsers.first(where: { $0.uid == uid })
        let target: InviteTargetPlayer = knownLobbyUser.map { InviteTargetPlayer(lobbyUser: $0) }
            ?? InviteTargetPlayer(uid: uid, displayName: "棋友 \(uid)")
        Task {
            _ = await store.play.invitePlayer(target: target, preset: preset)
        }
    }

    @objc private func cancelInvite() {
        Task { await store.play.cancelActiveInvite() }
    }

    @objc private func lookupCode() {
        let code = roomCodeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        Task { await store.play.lookupInviteRoomCode(code) }
    }

    @objc private func joinInviteCode() {
        let code = roomCodeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        Task { await store.play.joinInviteRoomCode(code) }
    }

    @objc private func lookupChallengeRoom() {
        guard let roomID = Int64(roomCodeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            store.context.showToast("请输入数字挑战房 ID", isError: true)
            return
        }
        Task { await store.play.fetchChallengeRoomInfo(roomID: roomID) }
    }

    @objc private func refreshArena() {
        Task { await store.play.loadActiveChallengeRoom() }
    }

    @objc private func registerArena() {
        Task { await store.play.registerActiveChallenge() }
    }

    @objc private func unregisterArena() {
        Task { await store.play.unregisterActiveChallenge() }
    }

    @objc private func toggleArenaNotify() {
        let allow = (arenaNotifyCheck.state == .on)
        Task { await store.play.setChallengeNoDisturb(allowNotify: allow) }
    }

    @objc private func closeSheet() {
        dismiss(nil)
    }
}
