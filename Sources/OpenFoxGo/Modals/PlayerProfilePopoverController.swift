import AppKit
import Foundation
import YehuGoKit

/// Rich popover displaying all available profile details, head-to-head history,
/// and recent games for a player clicked in the board clock bar.
@MainActor
final class PlayerProfilePopoverController: NSViewController {
    private let store: AppStore
    private let targetUID: Int64
    private let fallbackName: String
    private let fallbackRank: String
    private let opponentUID: Int64
    private let isBlackSeat: Bool
    private let onOpenArchiveGame: ((ChessBookSummary) -> Void)?
    private let onInvitePlayer: ((InviteTargetPlayer) -> Void)?

    private let headerNameLabel = UIFactory.label("", size: 15, weight: .bold)
    private let headerSubLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let statusPill = PillBadge(text: "加载中…", color: StudioTheme.indigo)
    private let inviteBtn = UIFactory.button(title: "约战", symbol: "flag.2.crossed", prominent: true, controlSize: .small, tint: StudioTheme.indigo)
    private let followBtn = UIFactory.button(title: "关注", symbol: "person.badge.plus", controlSize: .small, tint: StudioTheme.jade)
    private let copyUIDBtn = UIFactory.button(title: "复制 UID", symbol: "doc.on.doc", controlSize: .small)
    private let spinner = NSProgressIndicator()
    private let contentStack = UIFactory.vStack(spacing: 10, alignment: .leading)

    private var recentGames: [ChessBookSummary] = []
    private var loadedPanel: UserInfoPanelResponse?

    init(
        store: AppStore,
        uid: Int64,
        fallbackName: String,
        fallbackRank: String,
        opponentUID: Int64,
        isBlackSeat: Bool,
        onOpenArchiveGame: ((ChessBookSummary) -> Void)? = nil,
        onInvitePlayer: ((InviteTargetPlayer) -> Void)? = nil
    ) {
        self.store = store
        self.targetUID = uid
        self.fallbackName = fallbackName
        self.fallbackRank = fallbackRank
        self.opponentUID = opponentUID
        self.isBlackSeat = isBlackSeat
        self.onOpenArchiveGame = onOpenArchiveGame
        self.onInvitePlayer = onInvitePlayer
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 420))
        view = root

        let stoneDot = StoneDotView(isBlack: isBlackSeat, size: 14)
        headerNameLabel.stringValue = fallbackName.isEmpty ? "棋手" : fallbackName
        headerNameLabel.lineBreakMode = .byTruncatingTail
        headerSubLabel.stringValue = [
            fallbackRank.isEmpty ? nil : fallbackRank,
            targetUID > 0 ? "UID \(targetUID)" : nil
        ].compactMap { $0 }.joined(separator: " · ")

        inviteBtn.target = self
        inviteBtn.action = #selector(doInvitePlayer)
        inviteBtn.isHidden = (targetUID <= 0 || targetUID == store.context.myUID || onInvitePlayer == nil)
        refreshInviteButtonState(panelStatus: nil)

        followBtn.target = self
        followBtn.action = #selector(doToggleFollow)
        followBtn.isHidden = (targetUID <= 0 || targetUID == store.context.myUID)
        updateFollowButton(isFollowing: store.community.isFollowing(uid: targetUID))

        copyUIDBtn.target = self
        copyUIDBtn.action = #selector(doCopyUID)
        copyUIDBtn.isHidden = (targetUID <= 0)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)

        let titleRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            stoneDot, headerNameLabel, statusPill, UIFactory.spacer(), spinner
        ])
        let actionRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            headerSubLabel, UIFactory.spacer(), copyUIDBtn, followBtn, inviteBtn
        ])
        let headerBox = UIFactory.vStack(spacing: 5, alignment: .leading, views: [titleRow, actionRow])
        titleRow.widthAnchor.constraint(equalTo: headerBox.widthAnchor).isActive = true
        actionRow.widthAnchor.constraint(equalTo: headerBox.widthAnchor).isActive = true

        let divider = NSBox()
        divider.boxType = .separator

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let docContainer = FlippedContentView()
        docContainer.translatesAutoresizingMaskIntoConstraints = false
        docContainer.addAutoLayoutSubview(contentStack)
        contentStack.pinEdges(to: docContainer, insets: .init(top: 2, left: 0, bottom: 8, right: 4))
        scroll.documentView = docContainer
        docContainer.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        let mainStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [headerBox, divider, scroll])
        headerBox.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        root.addAutoLayoutSubview(mainStack)
        mainStack.pinEdges(to: root, insets: .init(top: 12, left: 14, bottom: 12, right: 14))

        loadProfile()
    }

    private func loadProfile() {
        Task { [weak self] in
            guard let self else { return }
            let bundle = await store.community.fetchPlayerProfile(
                uid: targetUID,
                fallbackName: fallbackName,
                fallbackRank: fallbackRank,
                opponentUID: opponentUID,
                isBlackSeat: isBlackSeat
            )
            self.render(bundle)
        }
    }

    private func render(_ bundle: CommunityStore.PlayerProfileBundle) {
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        recentGames = bundle.recentGames
        loadedPanel = bundle.panel

        if let panel = bundle.panel {
            refreshInviteButtonState(panelStatus: panel.userStatus)
            let displayName = panel.username.isEmpty ? bundle.fallbackName : panel.username
            if !panel.englishName.isEmpty && panel.englishName != displayName {
                headerNameLabel.stringValue = "\(displayName) (\(panel.englishName))"
            } else {
                headerNameLabel.stringValue = displayName
            }
            let rank = panel.grade != 0 ? panel.rankDisplay : bundle.fallbackRank
            let country = countryName(panel.country)
            headerSubLabel.stringValue = [
                rank.isEmpty ? nil : rank,
                country,
                "UID \(bundle.uid)"
            ].compactMap { $0 }.joined(separator: " · ")

            let pillColor: NSColor = {
                switch panel.userStatus {
                case 2: return StudioTheme.jade
                case 3: return StudioTheme.indigo
                case 1: return StudioTheme.amber
                default: return StudioTheme.secondaryText
                }
            }()
            statusPill.configure(text: panel.statusDisplay, color: pillColor)
        } else {
            statusPill.configure(text: "基础资料", color: StudioTheme.secondaryText)
        }

        contentStack.arrangedSubviews.forEach {
            contentStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        // Section 1: Detailed profile metrics
        if let panel = bundle.panel {
            var rows: [(String, String)] = []
            if panel.qili > 0 { rows.append(("棋力值", "\(panel.qili)")) }
            if panel.money > 0 { rows.append(("狐币", "\(panel.money)")) }
            if panel.memberType > 0 || !panel.memberEndDate.isEmpty {
                let memText = panel.memberEndDate.isEmpty ? "会员 Lv.\(panel.memberType)" : "会员 Lv.\(panel.memberType)（至 \(panel.memberEndDate)）"
                rows.append(("会员", memText))
            }
            if panel.chessVIP > 0 { rows.append(("棋牌 VIP", "Lv.\(panel.chessVIP)")) }
            if panel.clubID > 0 { rows.append(("俱乐部 ID", "\(panel.clubID)")) }
            if !panel.registerTime.isEmpty { rows.append(("注册时间", panel.registerTime)) }
            if !panel.upDownCondition.isEmpty { rows.append(("升降级", panel.upDownCondition)) }
            if !panel.lastPerf.isEmpty { rows.append(("近期战绩", panel.lastPerf)) }

            if !rows.isEmpty {
                addSection(title: "棋手资料", rows: rows)
            }
        } else if let err = bundle.panelError {
            let errLabel = UIFactory.label("无法拉取详细资料：\(err)", size: 11, color: StudioTheme.secondaryText)
            errLabel.maximumNumberOfLines = 0
            contentStack.addArrangedSubview(errLabel)
        }

        // Section 1.5: Recent 20-game performance & Black/White winrate dashboard
        let perf = PlayerPerformanceStats.compute(
            uid: bundle.uid,
            panel: bundle.panel,
            recentGames: bundle.recentGames,
            maxGames: 20
        )
        let decidedCount = perf.wins + perf.losses
        if decidedCount > 0 {
            var perfRows: [(String, String)] = [
                ("总胜率", String(format: "%d胜 %d负（%.1f%%）", perf.wins, perf.losses, perf.winRatePercent)),
                ("黑白胜率", perf.blackWhiteSummary),
                ("近期走势", perf.recentTrendString),
            ]
            if !perf.upDownCondition.isEmpty {
                perfRows.insert(("升降进度", perf.upDownCondition), at: 0)
            }
            addSection(title: "近 \(decidedCount) 局战绩与胜率看板", rows: perfRows)
        }

        // Section 2: Head-to-head history
        if !bundle.headToHead.isEmpty {
            let h2hRows = bundle.headToHead.prefix(6).map { m in
                let winner = m.winnerNickname.isEmpty ? "未知" : m.winnerNickname
                let detail = "\(winner) 胜 · \(m.totalRound) 手"
                return (m.dateTime.isEmpty ? "历史交锋" : m.dateTime, detail)
            }
            addSection(title: "本局双方历史交锋（\(bundle.headToHead.count) 局）", rows: h2hRows)
        }

        // Section 3: Recent games
        if !bundle.recentGames.isEmpty {
            let title = UIFactory.label("近期对局（点击可转入复盘）", size: 11, weight: .semibold, color: StudioTheme.secondaryText)
            contentStack.addArrangedSubview(title)

            let card = CardView()
            card.cornerRadius = 8
            let listStack = UIFactory.vStack(spacing: 4, alignment: .leading)
            for (idx, game) in bundle.recentGames.enumerated() {
                let bName = game.blackNick.isEmpty ? "黑" : game.blackNick
                let wName = game.whiteNick.isEmpty ? "白" : game.whiteNick
                let resultStr = "\(game.resultSummary) · \(game.moveNum)手"
                let btn = NSButton(title: "\(bName)(\(game.blackRankDisplay)) vs \(wName)(\(game.whiteRankDisplay))  ·  \(resultStr)", target: self, action: #selector(doOpenRecentGame(_:)))
                btn.tag = idx
                btn.isBordered = false
                btn.alignment = .left
                btn.font = .systemFont(ofSize: 11.5)
                btn.contentTintColor = .labelColor
                btn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                listStack.addArrangedSubview(btn)
                btn.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
            card.addAutoLayoutSubview(listStack)
            listStack.pinEdges(to: card, insets: .init(top: 7, left: 9, bottom: 7, right: 9))
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }
    }

    private func addSection(title: String, rows: [(String, String)]) {
        let titleLabel = UIFactory.label(title, size: 11, weight: .semibold, color: StudioTheme.secondaryText)
        contentStack.addArrangedSubview(titleLabel)

        let card = CardView()
        card.cornerRadius = 8
        let stack = UIFactory.vStack(spacing: 5, alignment: .leading)
        for (k, v) in rows {
            let keyLabel = UIFactory.label(k, size: 11, color: StudioTheme.secondaryText)
            keyLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            keyLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true

            let valLabel = UIFactory.label(v, size: 11.5, weight: .medium, monospacedDigits: true)
            valLabel.maximumNumberOfLines = 2
            valLabel.lineBreakMode = .byWordWrapping
            valLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let row = UIFactory.hStack(spacing: 8, alignment: .top, views: [keyLabel, valLabel])
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        card.addAutoLayoutSubview(stack)
        stack.pinEdges(to: card, insets: .init(top: 7, left: 9, bottom: 7, right: 9))
        contentStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    private func updateFollowButton(isFollowing: Bool) {
        followBtn.title = isFollowing ? "已关注" : "关注"
        followBtn.image = NSImage(systemSymbolName: isFollowing ? "person.badge.minus" : "person.badge.plus", accessibilityDescription: nil)
    }

    private func countryName(_ code: Int32) -> String? {
        switch code {
        case 86: return "中国"
        case 82: return "韩国"
        case 81: return "日本"
        case 886: return "中国台湾"
        case 852: return "中国香港"
        case 1: return "美国/加拿大"
        default: return code > 0 ? "地区 \(code)" : nil
        }
    }

    @objc private func doToggleFollow() {
        followBtn.isEnabled = false
        Task { [weak self] in
            guard let self else { return }
            let nowFollowing = await store.community.toggleFollowPlayer(uid: targetUID)
            self.updateFollowButton(isFollowing: nowFollowing)
            self.followBtn.isEnabled = true
        }
    }

    private func refreshInviteButtonState(panelStatus: Int32?) {
        guard !inviteBtn.isHidden else { return }
        let mappedStatus: LobbyPlayerStatus? = {
            if let s = panelStatus {
                switch s {
                case 2: return .playing
                case 3: return .watching
                case 1: return .idle
                case 0: return .matchOfflining
                default: return nil
                }
            }
            return store.community.lobbyOnlineUsers.first(where: { $0.uid == targetUID })?.status
        }()
        let eligibility = store.play.inviteEligibility(for: targetUID, status: mappedStatus)
        inviteBtn.isEnabled = eligibility.isEligible
        inviteBtn.toolTip = eligibility.disabledReason ?? "向该棋友发送对弈邀请…"
    }

    @objc private func doInvitePlayer() {
        let panel = loadedPanel
        let name = (panel?.username.isEmpty == false ? panel?.username : nil) ?? fallbackName
        let rank = (panel?.grade ?? 0) != 0 ? (panel?.rankDisplay ?? fallbackRank) : fallbackRank
        let grade = Int32(panel?.grade ?? 0)
        let mappedStatus: LobbyPlayerStatus? = {
            if let s = panel?.userStatus {
                switch s {
                case 2: return .playing
                case 3: return .watching
                case 1: return .idle
                case 0: return .matchOfflining
                default: return nil
                }
            }
            return store.community.lobbyOnlineUsers.first(where: { $0.uid == targetUID })?.status
        }()
        let target = InviteTargetPlayer(
            uid: targetUID,
            displayName: name,
            rankDisplay: rank,
            grade: grade,
            status: mappedStatus
        )
        onInvitePlayer?(target)
    }

    @objc private func doCopyUID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(targetUID)", forType: .string)
        store.context.showToast("已复制 UID \(targetUID)")
    }

    @objc private func doOpenRecentGame(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < recentGames.count else { return }
        let game = recentGames[idx]
        onOpenArchiveGame?(game)
    }
}

private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}
