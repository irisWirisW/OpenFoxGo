import AppKit
import Combine
import Foundation
import YehuGoKit

/// Workspace 4: 发现与棋友 (Leaderboard & Player Profiles / Friends & Private Chat / Go News).
@MainActor
final class CommunityViewController: NSViewController {
    private let store: AppStore
    private let onOpenLogin: () -> Void
    private var cancellables = Set<AnyCancellable>()

    private let sectionSegment = NSSegmentedControl(labels: ["人气排行与档案", "大厅在线", "关注与私聊", "直播预告", "围棋资讯"], trackingMode: .selectOne, target: nil, action: nil)
    private let rankPane = NSView()
    private let lobbyOnlinePane = NSView()
    private let socialPane = NSView()
    private let livePreviewPane = NSView()
    private let newsPane = NSView()

    // Live Preview pane (`HomePageSvr = 20083`)
    private let livePreviewSummaryLabel = UIFactory.label("登录后查看野狐官方赛事直播预告并预约开播提醒", size: 12, weight: .semibold, color: StudioTheme.secondaryText)
    private let livePreviewTable = NSTableView()

    // Lobby Online Users pane
    private let lobbySearchField = NSSearchField()
    private let lobbyCountLabel = UIFactory.label("登录后订阅大厅在线人员", size: 12, weight: .semibold, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let lobbyUsersTable = NSTableView()
    private var filteredLobbyUsers: [LobbyPlayerEntry] = []

    // Rank & Profile pane
    private let rankTable = NSTableView()
    private let searchField = NSSearchField()
    private let profileAvatar = AsyncImageView()
    private let profileName = UIFactory.label("选择左侧棋手或搜索昵称 / UID", size: 18, weight: .bold)
    private let profileRankPill = PillBadge(text: "—", color: StudioTheme.jade)
    private let profileSub = UIFactory.label("", size: 12, color: StudioTheme.secondaryText)
    private let profileFollowBtn = UIFactory.button(title: "关注棋手", symbol: "person.badge.plus", prominent: true, controlSize: .small)
    private let profileBlacklistBtn = UIFactory.button(title: "拉黑", symbol: "hand.raised", destructive: true, controlSize: .small)
    private let profileTotalTile = MetricCardView(title: "总战绩", value: "—", accent: StudioTheme.jade)
    private let profileMatchTile = MetricCardView(title: "升降 / 比赛", value: "—", accent: StudioTheme.indigo)
    private let profileCoinTile = MetricCardView(title: "狐币资产", value: "—", accent: StudioTheme.amber)
    private let streakStack = UIFactory.hStack(spacing: 4)
    private let historySummaryLabel = UIFactory.label("登录后查看与该棋手的交手记录", size: 12, color: StudioTheme.secondaryText, lines: 5)

    // Friends & Private Chat pane
    private let followUIDField = UIFactory.textField(placeholder: "输入 UID 关注棋友", controlSize: .small)
    private let followTable = NSTableView()
    private let chatPeerHeader = UIFactory.label("选择左侧关注或近期私聊棋友开始对话", size: 14, weight: .semibold)
    private let deleteChatBtn = UIFactory.button(title: "删除会话", symbol: "trash", destructive: true, controlSize: .small)
    private let privateChatTable = NSTableView()
    private let privateInputField = UIFactory.textField(placeholder: "输入私聊消息并回车发送…", controlSize: .small)
    private var displayedSession: UInt64 = 0

    // News pane
    private let newsTable = NSTableView()

    init(store: AppStore, onOpenLogin: @escaping () -> Void) {
        self.store = store
        self.onOpenLogin = onOpenLogin
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView()
        setupLayout()
        bindStore()
        renderCommunity()
    }

    private func setupLayout() {
        let root = NSView()
        view.addAutoLayoutSubview(root)
        root.pinEdges(to: view, insets: .init(top: 12, left: 16, bottom: 14, right: 16))

        sectionSegment.segmentStyle = .rounded
        sectionSegment.selectedSegment = 0
        sectionSegment.target = self
        sectionSegment.action = #selector(sectionChanged)

        let refreshBtn = UIFactory.button(title: "刷新", symbol: "arrow.clockwise", controlSize: .small, target: self, action: #selector(refreshCurrentSection))
        let topBar = UIFactory.hStack(spacing: 10, views: [sectionSegment, UIFactory.spacer(), refreshBtn])

        let contentHost = NSView()
        buildRankPane()
        buildLobbyOnlinePane()
        buildSocialPane()
        buildLivePreviewPane()
        buildNewsPane()

        for pane in [rankPane, lobbyOnlinePane, socialPane, livePreviewPane, newsPane] {
            contentHost.addAutoLayoutSubview(pane)
            pane.pinEdges(to: contentHost)
        }
        lobbyOnlinePane.isHidden = true
        socialPane.isHidden = true
        livePreviewPane.isHidden = true
        newsPane.isHidden = true

        root.addAutoLayoutSubview(topBar)
        root.addAutoLayoutSubview(contentHost)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: root.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            contentHost.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            contentHost.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    // MARK: - Subpane 1: Leaderboard & Player Profile

    private func buildRankPane() {
        let leftCard = CardView()
        leftCard.cornerRadius = 12

        searchField.placeholderString = "按昵称或 UID 查询棋手…"
        searchField.controlSize = .small
        searchField.target = self
        searchField.action = #selector(searchProfile)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RankCol"))
        rankTable.addTableColumn(col)
        rankTable.headerView = nil
        rankTable.rowHeight = 52
        rankTable.backgroundColor = .clear
        rankTable.delegate = self
        rankTable.dataSource = self

        let scroll = NSScrollView()
        scroll.documentView = rankTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        leftCard.addAutoLayoutSubview(searchField)
        leftCard.addAutoLayoutSubview(scroll)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: leftCard.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: leftCard.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: leftCard.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leftCard.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: leftCard.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: leftCard.bottomAnchor, constant: -10),
        ])

        // Right Profile Detail Card
        let rightCard = CardView()
        rightCard.cornerRadius = 12

        profileAvatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            profileAvatar.widthAnchor.constraint(equalToConstant: 64),
            profileAvatar.heightAnchor.constraint(equalToConstant: 64),
        ])
        profileAvatar.layer?.cornerRadius = 32

        profileFollowBtn.target = self
        profileFollowBtn.action = #selector(followInspectedProfile)
        profileBlacklistBtn.target = self
        profileBlacklistBtn.action = #selector(toggleBlacklistInspectedProfile)

        let nameRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [profileName, profileRankPill, UIFactory.spacer(), profileBlacklistBtn, profileFollowBtn])
        let headerInfo = UIFactory.vStack(spacing: 4, alignment: .leading, views: [nameRow, profileSub])
        nameRow.widthAnchor.constraint(equalTo: headerInfo.widthAnchor).isActive = true

        let heroRow = UIFactory.hStack(spacing: 14, alignment: .centerY, views: [profileAvatar, headerInfo])
        let metricsRow = UIFactory.hStack(spacing: 10, views: [profileTotalTile, profileMatchTile, profileCoinTile])
        metricsRow.distribution = .fillEqually

        let streakTitle = UIFactory.label("近期 20 局胜负走势", size: 12, weight: .semibold, color: StudioTheme.secondaryText)
        let historyTitle = UIFactory.label("与我的历史交手记录", size: 12, weight: .semibold, color: StudioTheme.secondaryText)

        let detailStack = UIFactory.vStack(spacing: 14, alignment: .leading, views: [
            heroRow,
            UIFactory.divider(),
            metricsRow,
            streakTitle,
            streakStack,
            UIFactory.divider(),
            historyTitle,
            historySummaryLabel,
            UIFactory.spacer(horizontal: false),
        ])
        for v in [heroRow, metricsRow, historySummaryLabel] {
            v.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
        }
        rightCard.addAutoLayoutSubview(detailStack)
        detailStack.pinEdges(to: rightCard, insets: .init(top: 18, left: 20, bottom: 18, right: 20))

        rankPane.addAutoLayoutSubview(leftCard)
        rankPane.addAutoLayoutSubview(rightCard)
        NSLayoutConstraint.activate([
            leftCard.topAnchor.constraint(equalTo: rankPane.topAnchor),
            leftCard.leadingAnchor.constraint(equalTo: rankPane.leadingAnchor),
            leftCard.bottomAnchor.constraint(equalTo: rankPane.bottomAnchor),
            leftCard.widthAnchor.constraint(equalToConstant: 310),

            rightCard.topAnchor.constraint(equalTo: rankPane.topAnchor),
            rightCard.leadingAnchor.constraint(equalTo: leftCard.trailingAnchor, constant: 14),
            rightCard.trailingAnchor.constraint(equalTo: rankPane.trailingAnchor),
            rightCard.bottomAnchor.constraint(equalTo: rankPane.bottomAnchor),
        ])
    }

    // MARK: - Subpane 2: Friends & Private Chat

    private func buildSocialPane() {
        let leftCard = CardView()
        leftCard.cornerRadius = 12

        let addBtn = UIFactory.button(title: "关注", prominent: true, controlSize: .small, target: self, action: #selector(followByInputUID))
        let addRow = UIFactory.hStack(spacing: 6, views: [followUIDField, addBtn])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("FollowCol"))
        followTable.addTableColumn(col)
        followTable.headerView = nil
        followTable.rowHeight = 46
        followTable.backgroundColor = .clear
        followTable.delegate = self
        followTable.dataSource = self

        let scroll = NSScrollView()
        scroll.documentView = followTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        leftCard.addAutoLayoutSubview(addRow)
        leftCard.addAutoLayoutSubview(scroll)
        NSLayoutConstraint.activate([
            addRow.topAnchor.constraint(equalTo: leftCard.topAnchor, constant: 12),
            addRow.leadingAnchor.constraint(equalTo: leftCard.leadingAnchor, constant: 12),
            addRow.trailingAnchor.constraint(equalTo: leftCard.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: addRow.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leftCard.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: leftCard.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: leftCard.bottomAnchor, constant: -10),
        ])

        // Right Private Chat
        let rightCard = CardView()
        rightCard.cornerRadius = 12

        let chatCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PrivateChatCol"))
        privateChatTable.addTableColumn(chatCol)
        privateChatTable.headerView = nil
        privateChatTable.rowHeight = 42
        privateChatTable.backgroundColor = .clear
        privateChatTable.delegate = self
        privateChatTable.dataSource = self

        let chatScroll = NSScrollView()
        chatScroll.documentView = privateChatTable
        chatScroll.hasVerticalScroller = true
        chatScroll.drawsBackground = false
        chatScroll.borderType = .noBorder

        deleteChatBtn.target = self
        deleteChatBtn.action = #selector(deleteSelectedConversation)
        deleteChatBtn.isHidden = true
        let chatHeaderRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [chatPeerHeader, UIFactory.spacer(), deleteChatBtn])

        let sendBtn = UIFactory.button(title: "发送", prominent: true, controlSize: .small, target: self, action: #selector(sendPrivateMsg))
        privateInputField.target = self
        privateInputField.action = #selector(sendPrivateMsg)
        let inputRow = UIFactory.hStack(spacing: 8, views: [privateInputField, sendBtn])

        rightCard.addAutoLayoutSubview(chatHeaderRow)
        rightCard.addAutoLayoutSubview(chatScroll)
        rightCard.addAutoLayoutSubview(inputRow)

        NSLayoutConstraint.activate([
            chatHeaderRow.topAnchor.constraint(equalTo: rightCard.topAnchor, constant: 14),
            chatHeaderRow.leadingAnchor.constraint(equalTo: rightCard.leadingAnchor, constant: 16),
            chatHeaderRow.trailingAnchor.constraint(equalTo: rightCard.trailingAnchor, constant: -16),

            chatScroll.topAnchor.constraint(equalTo: chatHeaderRow.bottomAnchor, constant: 10),
            chatScroll.leadingAnchor.constraint(equalTo: rightCard.leadingAnchor, constant: 12),
            chatScroll.trailingAnchor.constraint(equalTo: rightCard.trailingAnchor, constant: -12),

            inputRow.topAnchor.constraint(equalTo: chatScroll.bottomAnchor, constant: 10),
            inputRow.leadingAnchor.constraint(equalTo: rightCard.leadingAnchor, constant: 14),
            inputRow.trailingAnchor.constraint(equalTo: rightCard.trailingAnchor, constant: -14),
            inputRow.bottomAnchor.constraint(equalTo: rightCard.bottomAnchor, constant: -14),
        ])

        socialPane.addAutoLayoutSubview(leftCard)
        socialPane.addAutoLayoutSubview(rightCard)
        NSLayoutConstraint.activate([
            leftCard.topAnchor.constraint(equalTo: socialPane.topAnchor),
            leftCard.leadingAnchor.constraint(equalTo: socialPane.leadingAnchor),
            leftCard.bottomAnchor.constraint(equalTo: socialPane.bottomAnchor),
            leftCard.widthAnchor.constraint(equalToConstant: 290),

            rightCard.topAnchor.constraint(equalTo: socialPane.topAnchor),
            rightCard.leadingAnchor.constraint(equalTo: leftCard.trailingAnchor, constant: 14),
            rightCard.trailingAnchor.constraint(equalTo: socialPane.trailingAnchor),
            rightCard.bottomAnchor.constraint(equalTo: socialPane.bottomAnchor),
        ])
    }

    // MARK: - Subpane 2: Lobby Online Users

    private func buildLobbyOnlinePane() {
        let card = CardView()
        card.cornerRadius = 12

        lobbySearchField.placeholderString = "筛选在线棋手昵称 / UID…"
        lobbySearchField.controlSize = .small
        lobbySearchField.target = self
        lobbySearchField.action = #selector(filterLobbyUsers)

        let chatBtn = UIFactory.button(title: "发起私聊", symbol: "bubble.left.and.bubble.right", prominent: true, controlSize: .small, target: self, action: #selector(chatWithSelectedLobbyUser))
        let profileBtn = UIFactory.button(title: "查看档案", symbol: "person.text.rectangle", controlSize: .small, target: self, action: #selector(inspectSelectedLobbyUser))
        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [lobbyCountLabel, UIFactory.spacer(), lobbySearchField, profileBtn, chatBtn])
        lobbySearchField.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LobbyUserCol"))
        lobbyUsersTable.addTableColumn(col)
        lobbyUsersTable.headerView = nil
        lobbyUsersTable.rowHeight = 46
        lobbyUsersTable.backgroundColor = .clear
        lobbyUsersTable.delegate = self
        lobbyUsersTable.dataSource = self
        lobbyUsersTable.doubleAction = #selector(chatWithSelectedLobbyUser)
        lobbyUsersTable.target = self

        let scroll = NSScrollView()
        scroll.documentView = lobbyUsersTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        card.addAutoLayoutSubview(headerRow)
        card.addAutoLayoutSubview(scroll)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            headerRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        lobbyOnlinePane.addAutoLayoutSubview(card)
        card.pinEdges(to: lobbyOnlinePane)
    }

    // MARK: - Subpane 3: Live Previews (`HomePageSvr = 20083`)

    private func buildLivePreviewPane() {
        let card = CardView()
        card.cornerRadius = 12

        let toggleBtn = UIFactory.button(title: "预约 / 取消选中场次", symbol: "bell.badge", prominent: true, controlSize: .small, target: self, action: #selector(toggleSelectedLivePreview))
        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [livePreviewSummaryLabel, UIFactory.spacer(), toggleBtn])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LivePreviewCol"))
        livePreviewTable.addTableColumn(col)
        livePreviewTable.headerView = nil
        livePreviewTable.rowHeight = 62
        livePreviewTable.backgroundColor = .clear
        livePreviewTable.delegate = self
        livePreviewTable.dataSource = self
        livePreviewTable.doubleAction = #selector(toggleSelectedLivePreview)
        livePreviewTable.target = self

        let scroll = NSScrollView()
        scroll.documentView = livePreviewTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        card.addAutoLayoutSubview(headerRow)
        card.addAutoLayoutSubview(scroll)
        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            headerRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        livePreviewPane.addAutoLayoutSubview(card)
        card.pinEdges(to: livePreviewPane)
    }

    // MARK: - Subpane 4: Go News

    private func buildNewsPane() {
        let card = CardView()
        card.cornerRadius = 12

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("NewsCol"))
        newsTable.addTableColumn(col)
        newsTable.headerView = nil
        newsTable.rowHeight = 68
        newsTable.backgroundColor = .clear
        newsTable.delegate = self
        newsTable.dataSource = self
        newsTable.doubleAction = #selector(openSelectedNews)
        newsTable.target = self

        let scroll = NSScrollView()
        scroll.documentView = newsTable
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        card.addAutoLayoutSubview(scroll)
        scroll.pinEdges(to: card, insets: .init(top: 10, left: 10, bottom: 10, right: 10))

        newsPane.addAutoLayoutSubview(card)
        card.pinEdges(to: newsPane)
    }

    // MARK: - Store Binding & Render

    private func bindStore() {
        store.didChange
            .filter { $0 == .community || $0 == .auth }
            .sink { [weak self] _ in
                self?.renderCommunity()
            }
            .store(in: &cancellables)
    }

    private func renderCommunity() {
        if displayedSession != store.community.sessionGeneration {
            displayedSession = store.community.sessionGeneration
            for field in [privateInputField, followUIDField, searchField] {
                field.abortEditing()
                field.stringValue = ""
            }
            followTable.deselectAll(nil)
            profileName.stringValue = ""
            profileRankPill.configure(text: "", color: StudioTheme.indigo)
            profileSub.stringValue = ""
            profileAvatar.load(url: nil)
            profileTotalTile.setValue("—")
            profileMatchTile.setValue("—")
            profileCoinTile.setValue("—")
            historySummaryLabel.stringValue = ""
            profileBlacklistBtn.title = "拉黑"
            for view in streakStack.arrangedSubviews {
                streakStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
        }
        rankTable.reloadData()
        updateFilteredLobbyUsers()
        lobbyUsersTable.reloadData()
        followTable.reloadData()
        privateChatTable.reloadData()
        livePreviewTable.reloadData()
        newsTable.reloadData()

        if !store.context.isConnectedFGW {
            livePreviewSummaryLabel.stringValue = "登录野狐账号后可拉取直播预告与预约开播提醒"
        } else if store.community.isLoadingLivePreviews {
            livePreviewSummaryLabel.stringValue = "正在加载野狐直播预告…"
        } else {
            let bannerNote = store.community.homeBanners.isEmpty ? "" : " · 首页活动专题 \(store.community.homeBanners.count) 条"
            livePreviewSummaryLabel.stringValue = "赛事直播预告：共 \(store.community.livePreviewItems.count) 场（双击预约或取消）\(bannerNote)"
        }

        if !store.context.isConnectedFGW {
            lobbyCountLabel.stringValue = "登录野狐账号后可查看大厅在线人员"
        } else if store.community.isLoadingLobbyUsers {
            lobbyCountLabel.stringValue = "正在同步大厅在线人员…"
        } else {
            lobbyCountLabel.stringValue = "大厅在线：\(store.community.lobbyOnlineTotalCount) 人（列表显示 \(filteredLobbyUsers.count) 人 · 双击发起私聊）"
        }

        if let p = store.community.inspectedProfile {
            profileName.stringValue = p.nickname.isEmpty ? "棋友 \(p.uid)" : p.nickname
            let pro = FoxRankFormatter.formatProGrade(p.sureGrade)
            let rankStr = pro.map { "\(FoxRankFormatter.formatGrade(p.grade)) · \($0)" } ?? FoxRankFormatter.formatGrade(p.grade)
            profileRankPill.configure(text: rankStr, color: pro != nil ? StudioTheme.amber : StudioTheme.jade)
            profileSub.stringValue = "UID \(p.uid) · \(FoxRankFormatter.formatCountry(p.country))" + (p.sureName.isEmpty ? "" : " · 实名认证：\(p.sureName)")

            let avatarStr = store.community.leaderboard.first(where: { $0.uid == p.uid })?.avatarURL
            profileAvatar.load(url: avatarStr.flatMap(URL.init(string:)))

            let total = p.won + p.lost
            let pct = total > 0 ? String(format: "%.1f%%", Double(p.won) / Double(total) * 100.0) : "—"
            profileTotalTile.setValue("\(p.won)胜 \(p.lost)负 (\(pct))")
            profileMatchTile.setValue("升降 \(p.promotionWon)胜\(p.promotionLost)负")
            profileCoinTile.setValue("\(p.money2)")

            for arranged in streakStack.arrangedSubviews {
                streakStack.removeArrangedSubview(arranged)
                arranged.removeFromSuperview()
            }
            for ch in p.lastPerf.prefix(20) {
                let badge = NSView()
                badge.wantsLayer = true
                badge.layer?.cornerRadius = 5
                let isWin = (ch == "+" || ch == "1" || ch == "W" || ch == "w")
                badge.layer?.backgroundColor = (isWin ? StudioTheme.jade : StudioTheme.vermilion).withAlphaComponent(0.18).cgColor
                let lbl = UIFactory.label(isWin ? "胜" : "负", size: 11, weight: .bold, color: isWin ? StudioTheme.jade : StudioTheme.vermilion)
                badge.addAutoLayoutSubview(lbl)
                lbl.pinEdges(to: badge, insets: .init(top: 3, left: 5, bottom: 3, right: 5))
                streakStack.addArrangedSubview(badge)
            }

            profileBlacklistBtn.title = store.community.inspectedIsBlacklisted ? "移出黑名单" : "拉黑"
            if !store.context.isConnectedFGW {
                historySummaryLabel.stringValue = "登录野狐账号后可查看与该棋手的交手记录"
            } else if store.community.inspectedHistoryMatches.isEmpty {
                historySummaryLabel.stringValue = "暂无历史交手记录"
            } else {
                let lines = store.community.inspectedHistoryMatches.prefix(5).map { m in
                    let rank = FoxRankFormatter.formatGrade(Int(m.winnerGrade))
                    return "• \(m.dateTime) · 胜方：\(m.winnerNickname)（\(rank)）· 共 \(m.totalRound) 手"
                }
                historySummaryLabel.stringValue = lines.joined(separator: "\n")
            }
        }

        if let peer = store.community.selectedChatPeer {
            chatPeerHeader.stringValue = "与 \(peer.displayName)（\(peer.rankDisplay)）私聊"
            deleteChatBtn.isHidden = !store.context.isConnectedFGW
        } else {
            chatPeerHeader.stringValue = store.context.isConnectedFGW ? "选择左侧关注或近期私聊棋友开始对话" : "登录野狐账号后可使用关注与私聊功能"
            deleteChatBtn.isHidden = true
        }
    }

    // MARK: - Actions

    override func viewWillAppear() {
        super.viewWillAppear()
        if sectionSegment.selectedSegment == 1, store.context.isConnectedFGW, !store.community.lobbyUserListSubscribed {
            Task { await store.community.subscribeLobbyOnlineUsers() }
        } else if sectionSegment.selectedSegment == 2, store.context.isConnectedFGW {
            Task { await store.community.refreshFollowListIfNeeded() }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if store.community.lobbyUserListSubscribed {
            Task { await store.community.unsubscribeLobbyOnlineUsers() }
        }
    }

    @objc private func sectionChanged() {
        let idx = sectionSegment.selectedSegment
        rankPane.isHidden = idx != 0
        lobbyOnlinePane.isHidden = idx != 1
        socialPane.isHidden = idx != 2
        livePreviewPane.isHidden = idx != 3
        newsPane.isHidden = idx != 4
        if idx == 1, store.context.isConnectedFGW, !store.community.lobbyUserListSubscribed {
            Task { await store.community.subscribeLobbyOnlineUsers() }
        } else if idx != 1, store.community.lobbyUserListSubscribed {
            Task { await store.community.unsubscribeLobbyOnlineUsers() }
        }
        if idx == 2, store.context.isConnectedFGW {
            Task { await store.community.refreshFollowListIfNeeded() }
        } else if idx == 3, store.context.isConnectedFGW, store.community.livePreviewItems.isEmpty {
            Task { await store.community.loadLivePreviewsAndBanners() }
        }
    }

    @objc private func refreshCurrentSection() {
        switch sectionSegment.selectedSegment {
        case 0: Task { await store.community.loadLeaderboard() }
        case 1:
            if !store.context.isConnectedFGW { onOpenLogin(); return }
            Task { await store.community.subscribeLobbyOnlineUsers() }
        case 2:
            if !store.context.isConnectedFGW { onOpenLogin(); return }
            Task { await store.community.refreshFollowList() }
        case 3:
            if !store.context.isConnectedFGW { onOpenLogin(); return }
            Task { await store.community.loadLivePreviewsAndBanners() }
        default: Task { await store.community.loadNews() }
        }
    }

    @objc private func toggleSelectedLivePreview() {
        let row = livePreviewTable.selectedRow
        guard row >= 0, row < store.community.livePreviewItems.count else { return }
        let item = store.community.livePreviewItems[row]
        Task { await store.community.toggleLivePreviewSubscription(item) }
    }

    private func updateFilteredLobbyUsers() {
        let q = lobbySearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filteredLobbyUsers = store.community.lobbyOnlineUsers
        } else {
            filteredLobbyUsers = store.community.lobbyOnlineUsers.filter { u in
                u.displayName.lowercased().contains(q)
                    || String(u.uid).contains(q)
                    || u.rankDisplay.lowercased().contains(q)
            }
        }
    }

    @objc private func filterLobbyUsers() {
        updateFilteredLobbyUsers()
        lobbyUsersTable.reloadData()
        if store.context.isConnectedFGW {
            lobbyCountLabel.stringValue = "大厅在线：\(store.community.lobbyOnlineTotalCount) 人（筛选匹配 \(filteredLobbyUsers.count) 人 · 双击发起私聊）"
        }
    }

    @objc private func chatWithSelectedLobbyUser() {
        let row = lobbyUsersTable.selectedRow
        guard row >= 0, row < filteredLobbyUsers.count else { return }
        if !store.context.isConnectedFGW { onOpenLogin(); return }
        let user = filteredLobbyUsers[row]
        sectionSegment.selectedSegment = 2
        sectionChanged()
        performChatAction { await $0.startPrivateChat(withLobbyUser: user) }
    }

    @objc private func inspectSelectedLobbyUser() {
        let row = lobbyUsersTable.selectedRow
        guard row >= 0, row < filteredLobbyUsers.count else { return }
        let uid = filteredLobbyUsers[row].uid
        sectionSegment.selectedSegment = 0
        sectionChanged()
        Task { await store.community.lookupPlayerProfile(uid: uid) }
    }

    @objc private func searchProfile() {
        let q = searchField.stringValue
        Task { await store.community.lookupPlayerProfile(nickname: q) }
    }

    @objc private func followInspectedProfile() {
        guard let uid = store.community.inspectedProfile?.uid else { return }
        if !store.context.isConnectedFGW { onOpenLogin(); return }
        Task { await store.community.followPlayer(targetUID: uid) }
    }

    @objc private func toggleBlacklistInspectedProfile() {
        guard let uid = store.community.inspectedProfile?.uid else { return }
        if !store.context.isConnectedFGW { onOpenLogin(); return }
        Task { await store.community.toggleBlacklist(targetUID: uid) }
    }

    @objc private func deleteSelectedConversation() {
        guard let peer = store.community.selectedChatPeer else { return }
        performChatAction { await $0.deletePrivateConversation(targetUID: peer.uid) }
    }

    @objc private func followByInputUID() {
        if !store.context.isConnectedFGW { onOpenLogin(); return }
        guard let uid = Int64(followUIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            store.context.showToast("请输入有效的数字 UID", isError: true)
            return
        }
        followUIDField.stringValue = ""
        Task { await store.community.followPlayer(targetUID: uid) }
    }

    @objc private func sendPrivateMsg() {
        guard let peer = store.community.selectedChatPeer else { return }
        let text = privateInputField.stringValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        privateInputField.stringValue = ""
        performChatAction { await $0.sendPrivateMessage(to: peer.uid, content: text) }
    }

    private func performChatAction(_ action: @escaping @MainActor (CommunityStore) async -> Void) {
        let generation = store.community.sessionGeneration
        Task {
            guard generation == store.community.sessionGeneration else { return }
            await action(store.community)
        }
    }

    @objc private func openSelectedNews() {
        let row = newsTable.selectedRow
        guard row >= 0, row < store.community.newsItems.count,
              let url = URL(string: store.community.newsItems[row].url) else { return }
        NSWorkspace.shared.open(url)
    }
}

extension CommunityViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === rankTable { return store.community.leaderboard.count }
        if tableView === lobbyUsersTable { return filteredLobbyUsers.count }
        if tableView === followTable { return store.community.mergedChatPeers.count }
        if tableView === privateChatTable {
            guard let peerID = store.community.selectedChatPeer?.uid else { return 0 }
            return store.community.privateMessages[peerID]?.count ?? 0
        }
        if tableView === livePreviewTable { return store.community.livePreviewItems.count }
        if tableView === newsTable { return store.community.newsItems.count }
        return 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === rankTable {
            let p = store.community.leaderboard[row]
            let cell = NSView()
            let num = UIFactory.label("#\(row + 1)", size: 12, weight: .bold, color: row < 3 ? StudioTheme.amber : StudioTheme.tertiaryText, monospacedDigits: true)
            num.widthAnchor.constraint(equalToConstant: 28).isActive = true
            let name = UIFactory.label(p.nickname, size: 12, weight: .semibold)
            let sub = UIFactory.label("\(p.rankDisplay) · \(p.win)胜\(p.lost)负 · 人气 \(p.popularity)", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
            let stack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [name, sub])
            let rowView = UIFactory.hStack(spacing: 8, views: [num, stack])
            cell.addAutoLayoutSubview(rowView)
            rowView.pinEdges(to: cell, insets: .init(top: 6, left: 6, bottom: 6, right: 6))
            return cell
        }

        if tableView === lobbyUsersTable {
            guard row < filteredLobbyUsers.count else { return nil }
            let u = filteredLobbyUsers[row]
            let cell = NSView()

            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            let statusColor: NSColor = {
                switch u.status {
                case .playing: return StudioTheme.amber
                case .watching: return StudioTheme.indigo
                case .idle: return StudioTheme.jade
                case .matchOfflining: return StudioTheme.tertiaryText
                @unknown default: return StudioTheme.tertiaryText
                }
            }()
            dot.layer?.backgroundColor = statusColor.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])

            let name = UIFactory.label(u.displayName, size: 12, weight: .semibold)
            let sub = UIFactory.label("UID \(u.uid) · \(u.totalWon)胜 \(u.totalLost)负 · \(FoxRankFormatter.formatCountry(Int(u.country)))", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
            let leftStack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [name, sub])
            let rankPill = PillBadge(text: u.rankDisplay, color: u.occupation > 0 ? StudioTheme.amber : StudioTheme.jade)
            let statusPill = PillBadge(text: u.status.displayName, color: statusColor)

            let rowView = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [dot, leftStack, UIFactory.spacer(), rankPill, statusPill])
            cell.addAutoLayoutSubview(rowView)
            rowView.pinEdges(to: cell, insets: .init(top: 6, left: 8, bottom: 6, right: 8))
            return cell
        }

        if tableView === followTable {
            let peers = store.community.mergedChatPeers
            guard row < peers.count else { return nil }
            let u = peers[row]
            let cell = NSView()
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = (u.state != .offline ? StudioTheme.jade : StudioTheme.tertiaryText).cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])

            let name = UIFactory.label(u.displayName, size: 12, weight: .semibold)
            let unread = store.community.privateUnreadCounts[u.uid] ?? 0
            let meta = UIFactory.label(u.rankDisplay, size: 11, color: StudioTheme.secondaryText)
            var views: [NSView] = [dot, name, UIFactory.spacer(), meta]
            if unread > 0 {
                views.append(PillBadge(text: "\(unread)", color: StudioTheme.vermilion))
            }
            let rowView = UIFactory.hStack(spacing: 8, views: views)
            cell.addAutoLayoutSubview(rowView)
            rowView.pinEdges(to: cell, insets: .init(top: 8, left: 8, bottom: 8, right: 8))
            return cell
        }

        if tableView === privateChatTable {
            guard let peerID = store.community.selectedChatPeer?.uid,
                  let list = store.community.privateMessages[peerID],
                  row < list.count else { return nil }
            let m = list[row]
            let isMe = (m.senderUID == store.context.myUID)
            let cell = NSView()
            let who = UIFactory.label(isMe ? "我" : (store.community.selectedChatPeer?.nickname ?? "\(m.senderUID)"), size: 11, weight: .semibold, color: isMe ? StudioTheme.indigo : StudioTheme.jade)
            let body = UIFactory.label(m.content, size: 12, lines: 2)
            let stack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [who, body])
            cell.addAutoLayoutSubview(stack)
            stack.pinEdges(to: cell, insets: .init(top: 5, left: 6, bottom: 5, right: 6))
            return cell
        }

        if tableView === livePreviewTable {
            guard row < store.community.livePreviewItems.count else { return nil }
            let item = store.community.livePreviewItems[row]
            let cell = NSView()
            let titleText = item.isHotLive ? "🔥 \(item.title)" : item.title
            let title = UIFactory.label(titleText.isEmpty ? "赛事直播" : titleText, size: 13, weight: .semibold)
            let commentaryPart = item.commentary.isEmpty ? "" : " · 解说：\(item.commentary)"
            let meta = UIFactory.label("\(item.date) \(item.time) · \(item.player)\(commentaryPart)", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
            let left = UIFactory.vStack(spacing: 3, alignment: .leading, views: [title, meta])
            let subPill = PillBadge(
                text: item.isSubscribed ? "已预约" : "未预约",
                color: item.isSubscribed ? StudioTheme.jade : StudioTheme.tertiaryText
            )
            let rowView = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [left, UIFactory.spacer(), subPill])
            cell.addAutoLayoutSubview(rowView)
            rowView.pinEdges(to: cell, insets: .init(top: 6, left: 10, bottom: 6, right: 10))
            return cell
        }

        let item = store.community.newsItems[row]
        let cell = NSView()
        let thumb = AsyncImageView()
        thumb.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            thumb.widthAnchor.constraint(equalToConstant: 78),
            thumb.heightAnchor.constraint(equalToConstant: 52),
        ])
        thumb.load(url: URL(string: item.thumb), placeholderSymbol: "newspaper")

        let title = UIFactory.label(item.title, size: 13, weight: .semibold, lines: 2)
        let meta = UIFactory.label("\(item.author.isEmpty ? "野狐围棋" : item.author) · \(item.createTime) · 阅读 \(item.click)", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
        let textCol = UIFactory.vStack(spacing: 4, alignment: .leading, views: [title, meta])
        let rowView = UIFactory.hStack(spacing: 12, alignment: .centerY, views: [thumb, textCol])
        cell.addAutoLayoutSubview(rowView)
        rowView.pinEdges(to: cell, insets: .init(top: 7, left: 8, bottom: 7, right: 8))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tv = notification.object as? NSTableView else { return }
        if tv === rankTable {
            let row = rankTable.selectedRow
            guard row >= 0, row < store.community.leaderboard.count else { return }
            let uid = store.community.leaderboard[row].uid
            Task { await store.community.lookupPlayerProfile(uid: uid) }
        } else if tv === followTable {
            let row = followTable.selectedRow
            let peers = store.community.mergedChatPeers
            guard row >= 0, row < peers.count else { return }
            let peer = peers[row]
            performChatAction { await $0.openPrivateChat(with: peer) }
        }
    }
}
