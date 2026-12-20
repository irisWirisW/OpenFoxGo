import AppKit
import Combine
import Foundation
import YehuGoKit

/// Unified Go Hall landing screen (`棋室大厅`).
///
/// Consolidates the real-time pillars onto a single wide desktop canvas:
/// 1. **当前对局** (Left / Center): Full-height live broadcast games with filter & search.
/// 2. **大厅在线人员** (Top-Right): Real-time subscribed online players (`20046`) with rank, status, profile popover & one-click chat.
/// 3. **在线对弈** (Middle-Right): Matchmaking field selection, auto-match & friend/AI challenge.
/// 4. **大厅聊天** (Bottom-Right): Public Hall Chat (`OLD_CHAT_IP:8010` `roomID == 0`) + Integrated Private Chat (`好友私聊`).
@MainActor
final class LobbyViewController: NSViewController {
    private let store: AppStore
    private let onOpenLogin: () -> Void
    private let onOpenChallengeSheet: () -> Void
    private let onOpenInvitePlayerSheet: (InviteTargetPlayer) -> Void
    private let onOpenCounterRuleSheet: (GameRuleConfirmNotify) -> Void
    private var cancellables = Set<AnyCancellable>()
    private var lastRenderedInviteTargetUID: Int64?
    private var lastRenderedInviteBlocked: Bool = false

    // MARK: - Inline Match / Invite / Reconnect Prompt Banner
    private enum LobbyPromptKind {
        case activeGameLock
        case matchConfirm
        case ruleConfirm
        case autoInviteMakeRule
        case outgoingInvite
    }
    private var activePromptKind: LobbyPromptKind?
    private let promptBanner = CardView()
    private let promptTitleLabel = UIFactory.label("", size: 13, weight: .semibold)
    private let promptDetailLabel = UIFactory.label("", size: 11.5, color: StudioTheme.secondaryText, lines: 2)
    private let promptSecondaryBtn = UIFactory.button(title: "修改规则…", controlSize: .small)
    private let promptAcceptBtn = UIFactory.button(title: "接受", prominent: true, controlSize: .small)
    private let promptDeclineBtn = UIFactory.button(title: "拒绝", destructive: true, controlSize: .small)

    // MARK: - Middle-Right Pane: 在线对弈 (Matchmaking & Challenge)
    private let quickBarCard = CardView()
    private let fieldPopup = NSPopUpButton()
    private let adjoinCheck = NSButton(checkboxWithTitle: "仅邻近段位", target: nil, action: nil)
    private let matchBtn = UIFactory.button(title: "开始自动匹配", symbol: "bolt.fill", prominent: true, controlSize: .regular)
    private let challengeBtn = UIFactory.button(title: "好友约战 / 云端AI", symbol: "flag.2.crossed", controlSize: .regular)

    // MARK: - Left Pane: 当前对局 (Live Broadcast Games)
    private let gamesCard = CardView()
    private let gamesHeaderLabel = UIFactory.label("当前对局", size: 15, weight: .bold)
    private let gamesSummaryPill = PillBadge(text: "实时观战", color: StudioTheme.jade)
    private let gamesFilterSegment = NSSegmentedControl(labels: ["推荐", "高段", "热门", "飞刀"], trackingMode: .selectOne, target: nil, action: nil)
    private let gamesSearchField = NSSearchField()
    private let refreshGamesBtn = UIFactory.button(title: "刷新", symbol: "arrow.clockwise", controlSize: .small)
    private let enterSpectateBtn = UIFactory.button(title: "进入观战房间", symbol: "eye.fill", prominent: true, controlSize: .small)
    private let gamesTable = NSTableView()
    private let gamesEmptyLabel = UIFactory.label("登录野狐账号即可浏览实时对局，双击任意棋局进入观战房间", size: 12.5, color: StudioTheme.tertiaryText, lines: 2)
    private let gamesLoginBtn = UIFactory.button(title: "登录野狐围棋账号…", symbol: "person.crop.circle.badge.checkmark", prominent: true, controlSize: .regular)
    private let gamesEmptyOverlay = NSStackView()
    private var filteredRooms: [LiveRoomBrief] = []

    // MARK: - Top-Right Pane: 大厅在线人员 (Lobby Online Users)
    private let usersCard = CardView()
    private let usersHeaderLabel = UIFactory.label("大厅在线人员", size: 14, weight: .bold)
    private let usersCountPill = PillBadge(text: "未连接", color: StudioTheme.secondaryText)
    private let usersStatusSegment = NSSegmentedControl(labels: ["全部", "空闲", "对局中", "观战中"], trackingMode: .selectOne, target: nil, action: nil)
    private let usersRankTierPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let usersOnlyFollowedCheck = NSButton(checkboxWithTitle: "仅关注", target: nil, action: nil)
    private let usersSearchField = NSSearchField()
    private let refreshUsersBtn = UIFactory.button(title: "", symbol: "arrow.clockwise", controlSize: .small)
    private let usersTable = NSTableView()
    private let usersEmptyLabel = UIFactory.label("登录后自动同步大厅在线棋友", size: 12, color: StudioTheme.tertiaryText, lines: 2)
    private var filteredUsers: [LobbyPlayerEntry] = []

    // MARK: - Bottom-Right Pane: 大厅聊天 (Lobby Public Chat + Private Chat)
    private let chatCard = CardView()
    private let chatModeSegment = NSSegmentedControl(labels: ["大厅公屏", "好友私聊"], trackingMode: .selectOne, target: nil, action: nil)
    private let chatStatusPill = PillBadge(text: "离线", color: StudioTheme.secondaryText)
    private let announcementBanner = CardView()
    private let announcementLabel = UIFactory.label("", size: 11, color: StudioTheme.amber, lines: 1)

    // Mode 0: Public Hall Chat
    private let lobbyChatContainer = NSView()
    private let lobbyChatScrollView = NSScrollView()
    private let lobbyChatTable = NSTableView()
    private var lobbyChatScrollController: ChatTableScrollController!
    private let lobbyJumpBottomBtn = UIFactory.button(title: "回到底部", symbol: "arrow.down.circle.fill", prominent: true, controlSize: .mini, tint: StudioTheme.jade)
    private let lobbyChatEmptyLabel = UIFactory.label("大厅公屏已就绪，登录野狐账号即可实时收发大厅聊天", size: 11.5, color: StudioTheme.tertiaryText, lines: 2)
    private let lobbyChatInputField = UIFactory.textField(placeholder: "在大厅公屏发言（回车发送）…", controlSize: .small)
    private let lobbyChatSendBtn = UIFactory.button(title: "发送", prominent: true, controlSize: .small)

    // Mode 1: Integrated Private Chat
    private let privateChatContainer = NSView()
    private let privatePeerPopup = NSPopUpButton()
    private let privateInvitePeerBtn = UIFactory.button(title: "约战", symbol: "flag.2.crossed", controlSize: .mini, tint: StudioTheme.jade)
    private let privateBlacklistBtn = UIFactory.button(title: "黑名单", symbol: "nosign", controlSize: .mini)
    private let privateRefreshPeersBtn = UIFactory.button(title: "", symbol: "arrow.clockwise", controlSize: .mini)
    private let privateDeletePeerBtn = UIFactory.button(title: "", symbol: "trash", destructive: true, controlSize: .mini)
    private let privateChatScrollView = NSScrollView()
    private let privateChatTable = NSTableView()
    private var privateChatScrollController: ChatTableScrollController!
    private let privateJumpBottomBtn = UIFactory.button(title: "回到底部", symbol: "arrow.down.circle.fill", prominent: true, controlSize: .mini, tint: StudioTheme.indigo)
    private let privateChatEmptyLabel = UIFactory.label("点击上方在线棋友的「私聊」按钮，或从下拉列表选择好友发起私信", size: 11.5, color: StudioTheme.tertiaryText, lines: 2)
    private let privateChatInputField = UIFactory.textField(placeholder: "发送私信（回车发送）…", controlSize: .small)
    private let privateChatSendBtn = UIFactory.button(title: "发送", prominent: true, controlSize: .small)
    private var lastRenderedPrivatePeerUID: Int64?

    init(
        store: AppStore,
        onOpenLogin: @escaping () -> Void,
        onOpenChallengeSheet: @escaping () -> Void,
        onOpenInvitePlayerSheet: @escaping (InviteTargetPlayer) -> Void = { _ in },
        onOpenCounterRuleSheet: @escaping (GameRuleConfirmNotify) -> Void = { _ in }
    ) {
        self.store = store
        self.onOpenLogin = onOpenLogin
        self.onOpenChallengeSheet = onOpenChallengeSheet
        self.onOpenInvitePlayerSheet = onOpenInvitePlayerSheet
        self.onOpenCounterRuleSheet = onOpenCounterRuleSheet
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let dropRoot = SGFLobbyDropRootView { [weak self] url in
            self?.store.archive.importLocalSGFFile(url: url)
        }
        view = dropRoot

        buildPromptBanner()
        buildQuickActionBar()
        buildLiveGamesCard()
        buildOnlineUsersCard()
        buildLobbyChatCard()

        // Left Column (~60%): Full-height Live Broadcast Games
        // Right Column (~40%): Online Users (Top) + Online Matchmaking (Middle) + Lobby/Private Chat (Bottom)
        let rightColumn = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            usersCard,
            quickBarCard,
            chatCard,
        ])
        usersCard.widthAnchor.constraint(equalTo: rightColumn.widthAnchor).isActive = true
        quickBarCard.widthAnchor.constraint(equalTo: rightColumn.widthAnchor).isActive = true
        chatCard.widthAnchor.constraint(equalTo: rightColumn.widthAnchor).isActive = true
        quickBarCard.setContentHuggingPriority(.required, for: .vertical)
        quickBarCard.setContentCompressionResistancePriority(.required, for: .vertical)
        usersCard.heightAnchor.constraint(equalTo: chatCard.heightAnchor, multiplier: 1.0).isActive = true

        let bodyRow = NSView()
        bodyRow.translatesAutoresizingMaskIntoConstraints = false
        bodyRow.addAutoLayoutSubview(gamesCard)
        bodyRow.addAutoLayoutSubview(rightColumn)

        NSLayoutConstraint.activate([
            gamesCard.topAnchor.constraint(equalTo: bodyRow.topAnchor),
            gamesCard.leadingAnchor.constraint(equalTo: bodyRow.leadingAnchor),
            gamesCard.bottomAnchor.constraint(equalTo: bodyRow.bottomAnchor),

            rightColumn.topAnchor.constraint(equalTo: bodyRow.topAnchor),
            rightColumn.leadingAnchor.constraint(equalTo: gamesCard.trailingAnchor, constant: 12),
            rightColumn.trailingAnchor.constraint(equalTo: bodyRow.trailingAnchor),
            rightColumn.bottomAnchor.constraint(equalTo: bodyRow.bottomAnchor),
            rightColumn.widthAnchor.constraint(equalTo: bodyRow.widthAnchor, multiplier: 0.39),
            rightColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 380),
        ])

        let mainStack = UIFactory.vStack(spacing: 12, alignment: .leading, views: [
            promptBanner,
            bodyRow,
        ])
        promptBanner.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        bodyRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        dropRoot.addAutoLayoutSubview(mainStack)
        mainStack.pinEdges(to: dropRoot, insets: .init(top: 12, left: 16, bottom: 14, right: 16))

        bindStore()
        renderAll()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if chatModeSegment.selectedSegment == 0 {
            lobbyChatScrollController?.syncAfterLayoutIfPinned()
        } else {
            privateChatScrollController?.syncAfterLayoutIfPinned()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard store.context.isConnectedFGW else { return }
        if store.spectate.isBroadcastRoomsStale && !store.spectate.isLoadingRooms {
            Task { await store.spectate.loadBroadcastRooms(filter: store.spectate.broadcastFilter) }
        }
        if !store.community.lobbyUserListSubscribed && !store.community.isLoadingLobbyUsers {
            Task { await store.community.subscribeLobbyOnlineUsers(lobbyID: 1) }
        }
        if !store.spectate.isLobbyChatConnected {
            Task { await store.spectate.connectLobbyChatIfNeeded() }
        }
        if store.play.isFieldOnlineCountsStale {
            Task { await store.play.refreshFieldOnlineCountsIfNeeded() }
        }
    }

    // MARK: - Subview Construction

    private func buildPromptBanner() {
        promptBanner.fillColor = StudioTheme.amber.withAlphaComponent(0.11)
        promptBanner.borderColor = StudioTheme.amber.withAlphaComponent(0.38)
        promptBanner.isHidden = true

        promptSecondaryBtn.target = self
        promptSecondaryBtn.action = #selector(handlePromptSecondary)
        promptSecondaryBtn.isHidden = true
        promptAcceptBtn.target = self
        promptAcceptBtn.action = #selector(handlePromptAccept)
        promptDeclineBtn.target = self
        promptDeclineBtn.action = #selector(handlePromptDecline)

        let textStack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [promptTitleLabel, promptDetailLabel])
        let row = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            textStack, UIFactory.spacer(), promptSecondaryBtn, promptDeclineBtn, promptAcceptBtn,
        ])
        promptBanner.addAutoLayoutSubview(row)
        row.pinEdges(to: promptBanner, insets: .init(top: 9, left: 14, bottom: 9, right: 14))
    }

    private func buildQuickActionBar() {
        fieldPopup.controlSize = .small
        fieldPopup.font = .systemFont(ofSize: 12)
        fieldPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fieldPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for f in FoxFieldConst.autoMatchFields {
            fieldPopup.addItem(withTitle: f.displayName)
        }
        fieldPopup.target = self
        fieldPopup.action = #selector(handleFieldSelectionChanged)

        adjoinCheck.controlSize = .small
        adjoinCheck.font = .systemFont(ofSize: 11.5)
        adjoinCheck.setContentHuggingPriority(.required, for: .horizontal)
        adjoinCheck.target = self
        adjoinCheck.action = #selector(handleAdjoinToggled)

        matchBtn.target = self
        matchBtn.action = #selector(handleToggleAutoMatch)
        matchBtn.setContentHuggingPriority(.defaultLow, for: .horizontal)

        challengeBtn.target = self
        challengeBtn.action = #selector(handleOpenChallenge)
        challengeBtn.setContentHuggingPriority(.required, for: .horizontal)

        let matchTitle = UIFactory.label("在线对弈", size: 13.5, weight: .bold)
        matchTitle.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            matchTitle,
            fieldPopup,
            adjoinCheck,
        ])
        let actionRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            matchBtn,
            challengeBtn,
        ])

        let cardStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            topRow,
            actionRow,
        ])
        topRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
        actionRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

        quickBarCard.addAutoLayoutSubview(cardStack)
        cardStack.pinEdges(to: quickBarCard, insets: .init(top: 10, left: 12, bottom: 10, right: 12))
    }

    private func buildLiveGamesCard() {
        gamesFilterSegment.selectedSegment = 0
        gamesFilterSegment.controlSize = .small
        gamesFilterSegment.target = self
        gamesFilterSegment.action = #selector(handleGamesFilterChanged)

        gamesSearchField.placeholderString = "按棋手昵称或段位筛选对局…"
        gamesSearchField.controlSize = .small
        gamesSearchField.font = .systemFont(ofSize: 12)
        gamesSearchField.sendsSearchStringImmediately = true
        gamesSearchField.target = self
        gamesSearchField.action = #selector(handleGamesSearchChanged)
        gamesSearchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 175).isActive = true

        refreshGamesBtn.target = self
        refreshGamesBtn.action = #selector(handleRefreshGames)

        enterSpectateBtn.target = self
        enterSpectateBtn.action = #selector(handleEnterSelectedSpectateRoom)
        enterSpectateBtn.isEnabled = false

        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            gamesHeaderLabel,
            gamesSummaryPill,
            UIFactory.spacer(),
            enterSpectateBtn,
            refreshGamesBtn,
        ])

        let filterRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            gamesFilterSegment,
            gamesSearchField,
        ])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LobbyGameCol"))
        gamesTable.addTableColumn(col)
        gamesTable.headerView = nil
        gamesTable.rowHeight = 56
        gamesTable.style = .inset
        gamesTable.usesAlternatingRowBackgroundColors = true
        gamesTable.backgroundColor = .clear
        gamesTable.delegate = self
        gamesTable.dataSource = self
        gamesTable.target = self
        gamesTable.doubleAction = #selector(handleGamesTableDoubleClick)

        let menu = NSMenu()
        let enterItem = NSMenuItem(title: "进入观战房间", action: #selector(handleContextEnterSpectate), keyEquivalent: "")
        enterItem.target = self
        menu.addItem(enterItem)
        let newTabItem = NSMenuItem(title: "在新房间标签页中打开观战", action: #selector(handleContextEnterSpectateNewTab), keyEquivalent: "")
        newTabItem.target = self
        menu.addItem(newTabItem)
        gamesTable.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = gamesTable
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        gamesEmptyLabel.alignment = .center
        gamesLoginBtn.target = self
        gamesLoginBtn.action = #selector(handleTapLogin)

        gamesEmptyOverlay.orientation = .vertical
        gamesEmptyOverlay.alignment = .centerX
        gamesEmptyOverlay.spacing = 10
        gamesEmptyOverlay.addArrangedSubview(gamesEmptyLabel)
        gamesEmptyOverlay.addArrangedSubview(gamesLoginBtn)

        gamesCard.addAutoLayoutSubview(headerRow)
        gamesCard.addAutoLayoutSubview(filterRow)
        gamesCard.addAutoLayoutSubview(scroll)
        gamesCard.addAutoLayoutSubview(gamesEmptyOverlay)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: gamesCard.topAnchor, constant: 12),
            headerRow.leadingAnchor.constraint(equalTo: gamesCard.leadingAnchor, constant: 14),
            headerRow.trailingAnchor.constraint(equalTo: gamesCard.trailingAnchor, constant: -14),

            filterRow.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 8),
            filterRow.leadingAnchor.constraint(equalTo: gamesCard.leadingAnchor, constant: 14),
            filterRow.trailingAnchor.constraint(equalTo: gamesCard.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: filterRow.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: gamesCard.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: gamesCard.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: gamesCard.bottomAnchor, constant: -8),

            gamesEmptyOverlay.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            gamesEmptyOverlay.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            gamesEmptyOverlay.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
        ])
    }

    private func buildOnlineUsersCard() {
        usersStatusSegment.selectedSegment = 0
        usersStatusSegment.controlSize = .mini
        usersStatusSegment.target = self
        usersStatusSegment.action = #selector(handleUsersFilterChanged)

        usersSearchField.placeholderString = "搜棋友昵称 / UID / 段位…"
        usersSearchField.controlSize = .small
        usersSearchField.font = .systemFont(ofSize: 11.5)
        usersSearchField.sendsSearchStringImmediately = true
        usersSearchField.target = self
        usersSearchField.action = #selector(handleUsersFilterChanged)

        refreshUsersBtn.target = self
        refreshUsersBtn.action = #selector(handleRefreshUsers)
        refreshUsersBtn.toolTip = "刷新大厅在线人员列表"

        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            usersHeaderLabel,
            usersCountPill,
            UIFactory.spacer(),
            usersStatusSegment,
            refreshUsersBtn,
        ])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LobbyUserCol"))
        usersTable.addTableColumn(col)
        usersTable.headerView = nil
        usersTable.rowHeight = 46
        usersTable.style = .plain
        usersTable.backgroundColor = .clear
        usersTable.delegate = self
        usersTable.dataSource = self
        usersTable.target = self
        usersTable.doubleAction = #selector(handleUsersTableDoubleClick)

        let menu = NSMenu()
        let inviteItem = NSMenuItem(title: "向该棋友发送对弈邀请…", action: #selector(handleContextInviteUser), keyEquivalent: "")
        inviteItem.target = self
        menu.addItem(inviteItem)
        let profileItem = NSMenuItem(title: "查看棋手资料与近期战绩", action: #selector(handleContextInspectUser), keyEquivalent: "")
        profileItem.target = self
        menu.addItem(profileItem)
        let dmItem = NSMenuItem(title: "向该棋友发起私聊", action: #selector(handleContextPrivateChatUser), keyEquivalent: "")
        dmItem.target = self
        menu.addItem(dmItem)
        let followItem = NSMenuItem(title: "关注该棋友", action: #selector(handleContextFollowUser), keyEquivalent: "")
        followItem.target = self
        menu.addItem(followItem)
        usersTable.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = usersTable
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        usersEmptyLabel.alignment = .center

        usersRankTierPopup.controlSize = .small
        usersRankTierPopup.font = .systemFont(ofSize: 11)
        for tier in LobbyRankTierFilter.allCases {
            usersRankTierPopup.addItem(withTitle: tier.displayName)
        }
        usersRankTierPopup.target = self
        usersRankTierPopup.action = #selector(handleUsersFilterChanged)

        usersOnlyFollowedCheck.controlSize = .small
        usersOnlyFollowedCheck.font = .systemFont(ofSize: 11)
        usersOnlyFollowedCheck.target = self
        usersOnlyFollowedCheck.action = #selector(handleUsersFilterChanged)

        let usersFilterRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            usersSearchField,
            usersRankTierPopup,
            usersOnlyFollowedCheck,
        ])

        usersCard.addAutoLayoutSubview(headerRow)
        usersCard.addAutoLayoutSubview(usersFilterRow)
        usersCard.addAutoLayoutSubview(scroll)
        usersCard.addAutoLayoutSubview(usersEmptyLabel)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: usersCard.topAnchor, constant: 11),
            headerRow.leadingAnchor.constraint(equalTo: usersCard.leadingAnchor, constant: 12),
            headerRow.trailingAnchor.constraint(equalTo: usersCard.trailingAnchor, constant: -12),

            usersFilterRow.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 7),
            usersFilterRow.leadingAnchor.constraint(equalTo: usersCard.leadingAnchor, constant: 12),
            usersFilterRow.trailingAnchor.constraint(equalTo: usersCard.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: usersFilterRow.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: usersCard.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: usersCard.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: usersCard.bottomAnchor, constant: -8),

            usersEmptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            usersEmptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            usersEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -24),
        ])
    }

    private func buildLobbyChatCard() {
        chatModeSegment.selectedSegment = 0
        chatModeSegment.controlSize = .small
        chatModeSegment.target = self
        chatModeSegment.action = #selector(handleChatModeChanged)

        let titleLbl = UIFactory.label("大厅聊天", size: 14, weight: .bold)
        let headerRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            titleLbl,
            chatStatusPill,
            UIFactory.spacer(),
            chatModeSegment,
        ])

        announcementBanner.cornerRadius = 7
        announcementBanner.fillColor = StudioTheme.amber.withAlphaComponent(0.09)
        announcementBanner.borderColor = StudioTheme.amber.withAlphaComponent(0.25)
        announcementBanner.isHidden = true
        let speakerIcon = NSImageView()
        speakerIcon.image = UIFactory.symbolImage("megaphone.fill", pointSize: 10.5, weight: .semibold)
        speakerIcon.contentTintColor = StudioTheme.amber
        let annRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [speakerIcon, announcementLabel])
        announcementBanner.addAutoLayoutSubview(annRow)
        annRow.pinEdges(to: announcementBanner, insets: .init(top: 4, left: 8, bottom: 4, right: 8))

        // 1. Public Lobby Chat Subpane
        let lobbyCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LobbyPublicChatCol"))
        lobbyChatTable.addTableColumn(lobbyCol)
        lobbyChatTable.headerView = nil
        lobbyChatTable.rowHeight = 38
        lobbyChatTable.backgroundColor = .clear
        lobbyChatTable.delegate = self
        lobbyChatTable.dataSource = self

        lobbyChatScrollView.documentView = lobbyChatTable
        lobbyChatScrollView.hasVerticalScroller = true
        lobbyChatScrollView.autohidesScrollers = true
        lobbyChatScrollView.drawsBackground = false
        lobbyChatScrollView.borderType = .noBorder

        lobbyJumpBottomBtn.target = self
        lobbyJumpBottomBtn.action = #selector(handleJumpLobbyChatToBottom)
        lobbyJumpBottomBtn.isHidden = true

        lobbyChatScrollController = ChatTableScrollController(
            scrollView: lobbyChatScrollView,
            tableView: lobbyChatTable
        )
        lobbyChatScrollController.onScrollStateChanged = { [weak self] isPinned, unread in
            guard let self else { return }
            self.lobbyJumpBottomBtn.isHidden = isPinned
            if !isPinned {
                self.lobbyJumpBottomBtn.title = unread > 0 ? "\(unread) 条新消息" : "回到底部"
            }
        }

        lobbyChatEmptyLabel.alignment = .center
        lobbyChatInputField.target = self
        lobbyChatInputField.action = #selector(handleSendLobbyChat)
        lobbyChatSendBtn.target = self
        lobbyChatSendBtn.action = #selector(handleSendLobbyChat)
        let lobbyInputRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [lobbyChatInputField, lobbyChatSendBtn])

        lobbyChatContainer.addAutoLayoutSubview(lobbyChatScrollView)
        lobbyChatContainer.addAutoLayoutSubview(lobbyChatEmptyLabel)
        lobbyChatContainer.addAutoLayoutSubview(lobbyJumpBottomBtn)
        lobbyChatContainer.addAutoLayoutSubview(lobbyInputRow)
        NSLayoutConstraint.activate([
            lobbyChatScrollView.topAnchor.constraint(equalTo: lobbyChatContainer.topAnchor),
            lobbyChatScrollView.leadingAnchor.constraint(equalTo: lobbyChatContainer.leadingAnchor),
            lobbyChatScrollView.trailingAnchor.constraint(equalTo: lobbyChatContainer.trailingAnchor),

            lobbyInputRow.topAnchor.constraint(equalTo: lobbyChatScrollView.bottomAnchor, constant: 6),
            lobbyInputRow.leadingAnchor.constraint(equalTo: lobbyChatContainer.leadingAnchor, constant: 4),
            lobbyInputRow.trailingAnchor.constraint(equalTo: lobbyChatContainer.trailingAnchor, constant: -4),
            lobbyInputRow.bottomAnchor.constraint(equalTo: lobbyChatContainer.bottomAnchor),

            lobbyJumpBottomBtn.trailingAnchor.constraint(equalTo: lobbyChatScrollView.trailingAnchor, constant: -10),
            lobbyJumpBottomBtn.bottomAnchor.constraint(equalTo: lobbyChatScrollView.bottomAnchor, constant: -8),

            lobbyChatEmptyLabel.centerXAnchor.constraint(equalTo: lobbyChatScrollView.centerXAnchor),
            lobbyChatEmptyLabel.centerYAnchor.constraint(equalTo: lobbyChatScrollView.centerYAnchor),
            lobbyChatEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: lobbyChatScrollView.widthAnchor, constant: -24),
        ])

        // 2. Private Chat Subpane
        privatePeerPopup.controlSize = .small
        privatePeerPopup.font = .systemFont(ofSize: 11.5)
        privatePeerPopup.target = self
        privatePeerPopup.action = #selector(handlePrivatePeerSelected)

        privateInvitePeerBtn.target = self
        privateInvitePeerBtn.action = #selector(handleInviteSelectedPrivatePeer)
        privateInvitePeerBtn.toolTip = "向当前私聊对象发送对弈邀请"

        privateBlacklistBtn.target = self
        privateBlacklistBtn.action = #selector(handleOpenBlacklistSheet)
        privateBlacklistBtn.toolTip = "查看与管理黑名单"

        privateRefreshPeersBtn.target = self
        privateRefreshPeersBtn.action = #selector(handleRefreshPrivatePeers)
        privateRefreshPeersBtn.toolTip = "刷新关注列表与最近私聊会话"

        privateDeletePeerBtn.target = self
        privateDeletePeerBtn.action = #selector(handleDeletePrivateConversation)
        privateDeletePeerBtn.toolTip = "删除当前私聊会话"

        let peerBar = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            UIFactory.label("对话:", size: 11, weight: .medium, color: StudioTheme.secondaryText),
            privatePeerPopup,
            privateInvitePeerBtn,
            privateBlacklistBtn,
            privateRefreshPeersBtn,
            privateDeletePeerBtn,
        ])

        let privCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LobbyPrivateChatCol"))
        privateChatTable.addTableColumn(privCol)
        privateChatTable.headerView = nil
        privateChatTable.rowHeight = 40
        privateChatTable.backgroundColor = .clear
        privateChatTable.delegate = self
        privateChatTable.dataSource = self

        privateChatScrollView.documentView = privateChatTable
        privateChatScrollView.hasVerticalScroller = true
        privateChatScrollView.autohidesScrollers = true
        privateChatScrollView.drawsBackground = false
        privateChatScrollView.borderType = .noBorder

        privateJumpBottomBtn.target = self
        privateJumpBottomBtn.action = #selector(handleJumpPrivateChatToBottom)
        privateJumpBottomBtn.isHidden = true

        privateChatScrollController = ChatTableScrollController(
            scrollView: privateChatScrollView,
            tableView: privateChatTable
        )
        privateChatScrollController.onScrollStateChanged = { [weak self] isPinned, unread in
            guard let self else { return }
            self.privateJumpBottomBtn.isHidden = isPinned
            if !isPinned {
                self.privateJumpBottomBtn.title = unread > 0 ? "\(unread) 条新私信" : "回到底部"
            }
        }

        privateChatEmptyLabel.alignment = .center
        privateChatInputField.target = self
        privateChatInputField.action = #selector(handleSendPrivateChat)
        privateChatSendBtn.target = self
        privateChatSendBtn.action = #selector(handleSendPrivateChat)
        let privInputRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [privateChatInputField, privateChatSendBtn])

        privateChatContainer.isHidden = true
        privateChatContainer.addAutoLayoutSubview(peerBar)
        privateChatContainer.addAutoLayoutSubview(privateChatScrollView)
        privateChatContainer.addAutoLayoutSubview(privateChatEmptyLabel)
        privateChatContainer.addAutoLayoutSubview(privateJumpBottomBtn)
        privateChatContainer.addAutoLayoutSubview(privInputRow)
        NSLayoutConstraint.activate([
            peerBar.topAnchor.constraint(equalTo: privateChatContainer.topAnchor),
            peerBar.leadingAnchor.constraint(equalTo: privateChatContainer.leadingAnchor, constant: 4),
            peerBar.trailingAnchor.constraint(equalTo: privateChatContainer.trailingAnchor, constant: -4),

            privateChatScrollView.topAnchor.constraint(equalTo: peerBar.bottomAnchor, constant: 5),
            privateChatScrollView.leadingAnchor.constraint(equalTo: privateChatContainer.leadingAnchor),
            privateChatScrollView.trailingAnchor.constraint(equalTo: privateChatContainer.trailingAnchor),

            privInputRow.topAnchor.constraint(equalTo: privateChatScrollView.bottomAnchor, constant: 6),
            privInputRow.leadingAnchor.constraint(equalTo: privateChatContainer.leadingAnchor, constant: 4),
            privInputRow.trailingAnchor.constraint(equalTo: privateChatContainer.trailingAnchor, constant: -4),
            privInputRow.bottomAnchor.constraint(equalTo: privateChatContainer.bottomAnchor),

            privateJumpBottomBtn.trailingAnchor.constraint(equalTo: privateChatScrollView.trailingAnchor, constant: -10),
            privateJumpBottomBtn.bottomAnchor.constraint(equalTo: privateChatScrollView.bottomAnchor, constant: -8),

            privateChatEmptyLabel.centerXAnchor.constraint(equalTo: privateChatScrollView.centerXAnchor),
            privateChatEmptyLabel.centerYAnchor.constraint(equalTo: privateChatScrollView.centerYAnchor),
            privateChatEmptyLabel.widthAnchor.constraint(lessThanOrEqualTo: privateChatScrollView.widthAnchor, constant: -24),
        ])

        let bodyHost = NSView()
        bodyHost.translatesAutoresizingMaskIntoConstraints = false
        bodyHost.addAutoLayoutSubview(lobbyChatContainer)
        bodyHost.addAutoLayoutSubview(privateChatContainer)
        lobbyChatContainer.pinEdges(to: bodyHost)
        privateChatContainer.pinEdges(to: bodyHost)

        let cardStack = UIFactory.vStack(spacing: 7, alignment: .leading, views: [
            headerRow,
            announcementBanner,
            bodyHost,
        ])
        headerRow.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
        announcementBanner.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
        bodyHost.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true

        chatCard.addAutoLayoutSubview(cardStack)
        cardStack.pinEdges(to: chatCard, insets: .init(top: 11, left: 10, bottom: 10, right: 10))
    }

    // MARK: - Store Binding & State Rendering

    private func bindStore() {
        store.didChange
            .filter {
                $0 == .auth || $0 == .rooms || $0 == .liveGame || $0 == .community || $0 == .chat || $0 == .accountInbox
            }
            .sink { [weak self] domain in
                guard let self else { return }
                switch domain {
                case .rooms:
                    self.renderLiveGames()
                case .community:
                    self.renderOnlineUsers()
                    self.renderChatArea()
                case .chat:
                    self.renderChatArea()
                case .accountInbox:
                    self.renderAnnouncementBanner()
                case .liveGame:
                    self.renderPromptBanner()
                    self.renderQuickActionBar()
                    let inviteUID = self.store.play.outgoingInvite?.targetUID
                    let blocked = (self.store.play.playMode == .livePlaying && self.store.play.liveSnapshot?.isGameOver != true) || self.store.play.isAutoMatching
                    if inviteUID != self.lastRenderedInviteTargetUID || blocked != self.lastRenderedInviteBlocked {
                        self.lastRenderedInviteTargetUID = inviteUID
                        self.lastRenderedInviteBlocked = blocked
                        self.renderOnlineUsers()
                    }
                default:
                    self.renderAll()
                }
            }
            .store(in: &cancellables)
    }

    private func renderAll() {
        renderPromptBanner()
        renderQuickActionBar()
        renderLiveGames()
        renderOnlineUsers()
        renderAnnouncementBanner()
        renderChatArea()
    }

    private func renderPromptBanner() {
        promptSecondaryBtn.isHidden = true
        promptAcceptBtn.isHidden = false
        promptDeclineBtn.isHidden = false
        promptBanner.fillColor = StudioTheme.amber.withAlphaComponent(0.11)
        promptBanner.borderColor = StudioTheme.amber.withAlphaComponent(0.38)

        if let lockRoom = store.play.pendingActiveGameLock, store.play.playMode != .livePlaying {
            activePromptKind = .activeGameLock
            promptTitleLabel.stringValue = "检测到未完成的在线对局（房间 #\(lockRoom.roomID)）"
            promptDetailLabel.stringValue = "点击「重连回局」将立即打开在线对局房间并恢复实时盘面与读秒计时。"
            promptAcceptBtn.title = "重连回局"
            promptDeclineBtn.title = "忽略"
            promptBanner.isHidden = false
        } else if let mc = store.play.pendingMatchConfirm {
            activePromptKind = .matchConfirm
            let rankStr = FoxRankFormatter.formatGrade(Int(mc.grade))
            promptTitleLabel.stringValue = "自动匹配成功：对手 \(mc.nickname)（\(rankStr)）"
            promptDetailLabel.stringValue = "请尽快确认开局，确认后将自动进入在线对局房间。"
            promptAcceptBtn.title = "接受开局"
            promptDeclineBtn.title = "放弃"
            promptBanner.isHidden = false
        } else if let rc = store.play.pendingRuleConfirm {
            activePromptKind = .ruleConfirm
            let info = store.play.formatRuleConfirmSummary(rc)
            promptBanner.fillColor = StudioTheme.indigo.withAlphaComponent(0.10)
            promptBanner.borderColor = StudioTheme.indigo.withAlphaComponent(0.38)
            promptTitleLabel.stringValue = info.title
            promptDetailLabel.stringValue = info.detail
            promptSecondaryBtn.title = "修改规则…"
            promptSecondaryBtn.isHidden = !info.canChangeRule
            promptAcceptBtn.title = "接受并进房"
            promptDeclineBtn.title = "婉拒"
            promptBanner.isHidden = false
        } else if let mr = store.play.pendingAutoInviteMakeRule {
            activePromptKind = .autoInviteMakeRule
            let opp = mr.inviteUsers.first { $0.uid != store.context.myUID }
            promptTitleLabel.stringValue = "协商规则确认：对手 \(opp?.nickname ?? "棋友")"
            promptDetailLabel.stringValue = "请确认标准 19 路对局规则以立即进入对局房间。"
            promptAcceptBtn.title = "确认开局"
            promptDeclineBtn.title = "取消"
            promptBanner.isHidden = false
        } else if let outgoing = store.play.outgoingInvite {
            activePromptKind = .outgoingInvite
            let rankSuffix = outgoing.targetRank.isEmpty ? "" : "（\(outgoing.targetRank)）"
            promptBanner.fillColor = StudioTheme.jade.withAlphaComponent(0.09)
            promptBanner.borderColor = StudioTheme.jade.withAlphaComponent(0.34)
            promptTitleLabel.stringValue = "正在等待 \(outgoing.targetName)\(rankSuffix) 应答约战 · 剩余 \(outgoing.remainingSeconds)s"
            let codePart = outgoing.roomCode.isEmpty ? "" : " · 邀请码 \(outgoing.roomCode)"
            promptDetailLabel.stringValue = "\(outgoing.rule.summaryText)\(codePart)"
            promptSecondaryBtn.title = "复制邀请码"
            promptSecondaryBtn.isHidden = outgoing.roomCode.isEmpty
            promptAcceptBtn.isHidden = true
            promptDeclineBtn.title = "取消邀请"
            promptBanner.isHidden = false
        } else {
            activePromptKind = nil
            promptBanner.isHidden = true
        }
    }

    private func renderQuickActionBar() {
        for (idx, f) in FoxFieldConst.autoMatchFields.enumerated() where idx < fieldPopup.numberOfItems {
            let count = store.play.fieldOnlineCounts.first(where: { $0.fieldID == f.rawValue })?.peopleNum
            let suffix = count.map { " (\($0)人)" } ?? ""
            fieldPopup.item(at: idx)?.title = "\(f.displayName)\(suffix)"
        }
        if let idx = FoxFieldConst.autoMatchFields.firstIndex(of: store.play.selectedMatchField) {
            fieldPopup.selectItem(at: idx)
        }
        adjoinCheck.state = store.play.onlyAdjoinGrade ? .on : .off

        if store.play.isAutoMatching {
            matchBtn.title = "取消匹配中…"
            matchBtn.bezelColor = StudioTheme.amber
        } else if store.play.playMode == .livePlaying, store.play.liveSnapshot?.isGameOver != true {
            matchBtn.title = "返回进行中对局"
            matchBtn.bezelColor = StudioTheme.vermilion
        } else {
            matchBtn.title = store.context.isConnectedFGW ? "开始自动匹配" : "登录并开始匹配"
            matchBtn.bezelColor = StudioTheme.jade
        }
    }

    private func renderLiveGames() {
        let filters: [BroadcastRoomFilterType] = [.homeAll, .proAndTopDan, .hotRooms, .feidao]
        if let fIdx = filters.firstIndex(of: store.spectate.broadcastFilter) {
            gamesFilterSegment.selectedSegment = fIdx
        }

        let query = gamesSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allRooms = store.spectate.broadcastRooms
        if query.isEmpty {
            filteredRooms = allRooms
        } else {
            filteredRooms = allRooms.filter { room in
                let bNick = (room.blackPlayer?.nick ?? "").lowercased()
                let wNick = (room.whitePlayer?.nick ?? "").lowercased()
                let bRank = (room.blackPlayer?.rankDisplay ?? "").lowercased()
                let wRank = (room.whitePlayer?.rankDisplay ?? "").lowercased()
                return bNick.contains(query) || wNick.contains(query) || bRank.contains(query) || wRank.contains(query)
            }
        }

        let selectedID: String? = {
            let row = gamesTable.selectedRow
            guard row >= 0, row < filteredRooms.count else { return store.spectate.activeSpectatingRoom?.id }
            return filteredRooms[row].id
        }()

        gamesTable.reloadData()
        if let selectedID, let idx = filteredRooms.firstIndex(where: { $0.id == selectedID }) {
            gamesTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }

        enterSpectateBtn.isEnabled = (gamesTable.selectedRow >= 0 && gamesTable.selectedRow < filteredRooms.count)

        if !store.context.isConnectedFGW {
            gamesSummaryPill.configure(text: "未登录", color: StudioTheme.secondaryText)
            gamesEmptyLabel.stringValue = "登录野狐账号后即可实时查看大厅全部对局、在线棋友与大厅公屏聊天\n离线状态下仍可点击顶部「+ 新建房间」进入人机对弈、自由摆棋或查看棋谱"
            gamesLoginBtn.isHidden = false
            gamesEmptyOverlay.isHidden = false
        } else {
            gamesLoginBtn.isHidden = true
            let totalRooms = store.spectate.totalUserListRoomCount
            let badgeText = totalRooms > 0
                ? "共 \(filteredRooms.count) 桌 · 全服 \(totalRooms) 房"
                : (store.spectate.isLoadingRooms ? "加载中…" : "\(filteredRooms.count) 桌直播中")
            gamesSummaryPill.configure(text: badgeText, color: StudioTheme.jade)

            if filteredRooms.isEmpty {
                gamesEmptyLabel.stringValue = store.spectate.isLoadingRooms
                    ? "正在同步野狐大厅实时对局…"
                    : (query.isEmpty ? "当前筛选下暂无可观战对局，请点击右上角刷新" : "没有找到匹配「\(query)」的对局")
                gamesEmptyOverlay.isHidden = false
            } else {
                gamesEmptyOverlay.isHidden = true
            }
        }
    }

    private func renderOnlineUsers() {
        let query = usersSearchField.stringValue
        let statusIdx = usersStatusSegment.selectedSegment
        let rankTier = LobbyRankTierFilter(rawValue: usersRankTierPopup.indexOfSelectedItem) ?? .all
        let onlyFollowed = (usersOnlyFollowedCheck.state == .on)
        let followedUIDs = Set(store.community.followList.map(\.uid))

        filteredUsers = LobbyUserFilterEngine.filterAndSort(
            users: store.community.lobbyOnlineUsers,
            query: query,
            statusIndex: statusIdx,
            rankTier: rankTier,
            onlyFollowed: onlyFollowed,
            followedUIDs: followedUIDs
        )

        usersTable.reloadData()

        if !store.context.isConnectedFGW {
            usersCountPill.configure(text: "离线", color: StudioTheme.secondaryText)
            usersEmptyLabel.stringValue = "登录野狐账号后实时展示大厅在线棋友"
            usersEmptyLabel.isHidden = false
        } else {
            let total = max(Int(store.community.lobbyOnlineTotalCount), store.community.lobbyOnlineUsers.count)
            usersCountPill.configure(
                text: store.community.isLoadingLobbyUsers ? "同步中…" : "在线 \(total) 人",
                color: StudioTheme.jade
            )
            if filteredUsers.isEmpty {
                usersEmptyLabel.stringValue = store.community.isLoadingLobbyUsers
                    ? "正在订阅大厅在线棋友…"
                    : "当前筛选条件下暂无棋友"
                usersEmptyLabel.isHidden = false
            } else {
                usersEmptyLabel.isHidden = true
            }
        }
    }

    private func renderAnnouncementBanner() {
        let ann = store.account.lobbyAnnouncement.trimmingCharacters(in: .whitespacesAndNewlines)
        if ann.isEmpty {
            announcementBanner.isHidden = true
        } else {
            announcementLabel.stringValue = ann
            announcementBanner.isHidden = false
        }
    }

    private func renderChatArea(forceScrollToBottom: Bool = false) {
        let totalUnread = store.community.privateUnreadCounts.values.reduce(0, +)
        let dmTitle = totalUnread > 0 ? "好友私聊 (\(totalUnread))" : "好友私聊"
        chatModeSegment.setLabel(dmTitle, forSegment: 1)

        let isPublicMode = (chatModeSegment.selectedSegment == 0)
        lobbyChatContainer.isHidden = !isPublicMode
        privateChatContainer.isHidden = isPublicMode

        let connected = store.context.isConnectedFGW
        if isPublicMode {
            if !connected {
                chatStatusPill.configure(text: "离线", color: StudioTheme.secondaryText)
            } else if store.spectate.isLobbyChatConnected {
                chatStatusPill.configure(text: "大厅公屏已连接", color: StudioTheme.jade)
            } else {
                chatStatusPill.configure(text: "连接中…", color: StudioTheme.amber)
            }

            lobbyChatInputField.isEnabled = connected
            lobbyChatSendBtn.isEnabled = connected
            let messages = store.spectate.lobbyChatMessages
            lobbyChatScrollController.update(
                messageIDs: messages.map(\.id),
                forceScrollToBottom: forceScrollToBottom
            )
            if !messages.isEmpty {
                lobbyChatEmptyLabel.isHidden = true
            } else {
                lobbyChatEmptyLabel.stringValue = connected
                    ? (store.spectate.isLobbyChatConnected ? "大厅公屏暂无新消息，来发第一条问候吧" : "正在接入野狐大厅聊天服…")
                    : "登录野狐账号后即可收发大厅公屏消息"
                lobbyChatEmptyLabel.isHidden = false
            }
        } else {
            let peers = store.community.mergedChatPeers
            privatePeerPopup.removeAllItems()
            if peers.isEmpty {
                privatePeerPopup.addItem(withTitle: "暂无会话（可在上方在线人员中点击私聊）")
                privatePeerPopup.isEnabled = false
            } else {
                privatePeerPopup.isEnabled = true
                for p in peers {
                    let unread = store.community.privateUnreadCounts[p.uid] ?? 0
                    let badge = unread > 0 ? " [\(unread)条未读]" : ""
                    privatePeerPopup.addItem(withTitle: "\(p.displayName) (\(p.rankDisplay))\(badge)")
                }
                if let sel = store.community.selectedChatPeer,
                   let idx = peers.firstIndex(where: { $0.uid == sel.uid }) {
                    privatePeerPopup.selectItem(at: idx)
                } else if let first = peers.first {
                    privatePeerPopup.selectItem(at: 0)
                    Task { await store.community.openPrivateChat(with: first) }
                }
            }

            let activePeer = store.community.selectedChatPeer
            if let activePeer {
                chatStatusPill.configure(text: activePeer.displayName, color: StudioTheme.indigo)
            } else {
                chatStatusPill.configure(text: connected ? "未选择好友" : "离线", color: StudioTheme.secondaryText)
            }

            let canSendDM = connected && activePeer != nil
            privateChatInputField.isEnabled = canSendDM
            privateChatSendBtn.isEnabled = canSendDM
            privateInvitePeerBtn.isEnabled = canSendDM
            privateBlacklistBtn.isEnabled = connected
            privateDeletePeerBtn.isEnabled = canSendDM
            privateRefreshPeersBtn.isEnabled = connected

            let peerChanged = (activePeer?.uid != lastRenderedPrivatePeerUID)
            lastRenderedPrivatePeerUID = activePeer?.uid
            let msgs = activePeer.flatMap { store.community.privateMessages[$0.uid] } ?? []
            let peerPrefix = activePeer.map { "\($0.uid):" } ?? ""
            let msgIDs = msgs.enumerated().map { idx, m in
                m.chatID != 0 ? "\(peerPrefix)\(m.chatID)" : "\(peerPrefix)local-\(idx)-\(m.senderUID)-\(m.timestamp)-\(m.content)"
            }
            privateChatScrollController.update(
                messageIDs: msgIDs,
                forceScrollToBottom: forceScrollToBottom || peerChanged
            )
            if !msgs.isEmpty {
                privateChatEmptyLabel.isHidden = true
            } else {
                privateChatEmptyLabel.stringValue = activePeer != nil
                    ? "与「\(activePeer?.displayName ?? "")」暂无私信记录"
                    : "点击上方在线棋友右侧的「私聊」按钮即可直接开始私信"
                privateChatEmptyLabel.isHidden = false
            }
        }
    }

    // MARK: - User Actions

    @objc private func handleTapLogin() {
        onOpenLogin()
    }

    @objc private func handleFieldSelectionChanged() {
        let all = FoxFieldConst.autoMatchFields
        let idx = fieldPopup.indexOfSelectedItem
        guard all.indices.contains(idx) else { return }
        store.play.selectedMatchField = all[idx]
    }

    @objc private func handleAdjoinToggled() {
        store.play.onlyAdjoinGrade = (adjoinCheck.state == .on)
    }

    @objc private func handleToggleAutoMatch() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        if store.play.playMode == .livePlaying, store.play.liveSnapshot?.isGameOver != true,
           let liveTab = store.rooms.openRooms.first(where: {
               if case .liveMatch = $0.kind { return true }
               return false
           }) {
            store.rooms.selectRoom(id: liveTab.id)
            return
        }
        Task { await store.play.toggleAutoMatch() }
    }

    @objc private func handleOpenChallenge() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        onOpenChallengeSheet()
    }

    @objc private func handleGamesFilterChanged() {
        let filters: [BroadcastRoomFilterType] = [.homeAll, .proAndTopDan, .hotRooms, .feidao]
        let idx = max(0, min(filters.count - 1, gamesFilterSegment.selectedSegment))
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        Task { await store.spectate.loadBroadcastRooms(filter: filters[idx]) }
    }

    @objc private func handleGamesSearchChanged() {
        renderLiveGames()
    }

    @objc private func handleRefreshGames() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        Task {
            await store.spectate.loadBroadcastRooms(filter: store.spectate.broadcastFilter)
            await store.play.refreshFieldOnlineCounts()
        }
    }

    @objc private func handleEnterSelectedSpectateRoom() {
        let row = gamesTable.selectedRow
        guard row >= 0, row < filteredRooms.count else { return }
        store.rooms.enterSpectateRoom(filteredRooms[row])
    }

    @objc private func handleGamesTableDoubleClick() {
        let row = gamesTable.clickedRow >= 0 ? gamesTable.clickedRow : gamesTable.selectedRow
        guard row >= 0, row < filteredRooms.count else { return }
        store.rooms.enterSpectateRoom(filteredRooms[row])
    }

    @objc private func handleContextEnterSpectate() {
        let row = gamesTable.clickedRow >= 0 ? gamesTable.clickedRow : gamesTable.selectedRow
        guard row >= 0, row < filteredRooms.count else { return }
        store.rooms.enterSpectateRoom(filteredRooms[row], createNewTab: false)
    }

    @objc private func handleContextEnterSpectateNewTab() {
        let row = gamesTable.clickedRow >= 0 ? gamesTable.clickedRow : gamesTable.selectedRow
        guard row >= 0, row < filteredRooms.count else { return }
        store.rooms.enterSpectateRoom(filteredRooms[row], createNewTab: true)
    }

    @objc private func handleUsersFilterChanged() {
        renderOnlineUsers()
    }

    @objc private func handleRefreshUsers() {
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        Task { await store.community.subscribeLobbyOnlineUsers(lobbyID: 1) }
    }

    @objc private func handleUsersTableDoubleClick() {
        let row = usersTable.clickedRow >= 0 ? usersTable.clickedRow : usersTable.selectedRow
        guard row >= 0, row < filteredUsers.count else { return }
        let user = filteredUsers[row]
        let anchor = usersTable.rowView(atRow: row, makeIfNecessary: false) ?? usersTable
        presentPlayerProfilePopover(for: user, anchorView: anchor)
    }

    @objc private func handleContextInviteUser() {
        let row = usersTable.clickedRow >= 0 ? usersTable.clickedRow : usersTable.selectedRow
        guard row >= 0, row < filteredUsers.count else { return }
        startInviteFromLobby(user: filteredUsers[row])
    }

    @objc private func handleContextInspectUser() {
        let row = usersTable.clickedRow >= 0 ? usersTable.clickedRow : usersTable.selectedRow
        guard row >= 0, row < filteredUsers.count else { return }
        let user = filteredUsers[row]
        let anchor = usersTable.rowView(atRow: row, makeIfNecessary: false) ?? usersTable
        presentPlayerProfilePopover(for: user, anchorView: anchor)
    }

    @objc private func handleContextPrivateChatUser() {
        let row = usersTable.clickedRow >= 0 ? usersTable.clickedRow : usersTable.selectedRow
        guard row >= 0, row < filteredUsers.count else { return }
        startPrivateChatFromLobby(user: filteredUsers[row])
    }

    @objc private func handleContextFollowUser() {
        let row = usersTable.clickedRow >= 0 ? usersTable.clickedRow : usersTable.selectedRow
        guard row >= 0, row < filteredUsers.count else { return }
        let uid = filteredUsers[row].uid
        guard uid > 0 else { return }
        Task { await store.community.followPlayer(targetUID: uid) }
    }

    private func startInviteFromLobby(user: LobbyPlayerEntry) {
        guard store.context.isConnectedFGW else {
            onOpenLogin()
            return
        }
        let eligibility = store.play.inviteEligibility(for: user.uid, status: user.status)
        if case .disabled(let reason) = eligibility {
            store.context.showToast(reason, isError: true)
            return
        }
        onOpenInvitePlayerSheet(InviteTargetPlayer(lobbyUser: user))
    }

    private func startPrivateChatFromLobby(user: LobbyPlayerEntry) {
        guard store.context.isConnectedFGW else {
            onOpenLogin()
            return
        }
        chatModeSegment.selectedSegment = 1
        renderChatArea()
        Task {
            await store.community.startPrivateChat(withLobbyUser: user)
        }
    }

    private func presentPlayerProfilePopover(for user: LobbyPlayerEntry, anchorView: NSView) {
        guard user.uid > 0 else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = PlayerProfilePopoverController(
            store: store,
            uid: user.uid,
            fallbackName: user.displayName,
            fallbackRank: user.rankDisplay,
            opponentUID: 0,
            isBlackSeat: true,
            onOpenArchiveGame: { [weak self, weak pop] summary in
                pop?.performClose(nil)
                guard let self else { return }
                Task { await self.store.archive.openChessBook(summary) }
            },
            onInvitePlayer: { [weak self, weak pop] target in
                pop?.performClose(nil)
                guard let self else { return }
                if !self.store.context.isConnectedFGW {
                    self.onOpenLogin()
                    return
                }
                self.onOpenInvitePlayerSheet(target)
            }
        )
        pop.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minX)
    }

    @objc private func handleChatModeChanged() {
        if chatModeSegment.selectedSegment == 1, store.context.isConnectedFGW, store.community.isFollowListStale {
            Task { await store.community.refreshFollowListIfNeeded() }
        }
        renderChatArea(forceScrollToBottom: false)
        if chatModeSegment.selectedSegment == 0 {
            lobbyChatScrollController.syncAfterLayoutIfPinned()
        } else {
            privateChatScrollController.syncAfterLayoutIfPinned()
        }
    }

    @objc private func handleJumpLobbyChatToBottom() {
        lobbyChatScrollController.scrollToBottom()
    }

    @objc private func handleJumpPrivateChatToBottom() {
        privateChatScrollController.scrollToBottom()
    }

    @objc private func handleSendLobbyChat() {
        let text = lobbyChatInputField.stringValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !store.context.isConnectedFGW {
            onOpenLogin()
            return
        }
        lobbyChatInputField.stringValue = ""
        lobbyChatScrollController.scrollToBottom()
        Task { await store.spectate.sendLobbyChat(text: text) }
    }

    @objc private func handlePrivatePeerSelected() {
        let peers = store.community.mergedChatPeers
        let idx = privatePeerPopup.indexOfSelectedItem
        guard peers.indices.contains(idx) else { return }
        let peer = peers[idx]
        Task { await store.community.openPrivateChat(with: peer) }
    }

    @objc private func handleInviteSelectedPrivatePeer() {
        guard store.context.isConnectedFGW else {
            onOpenLogin()
            return
        }
        guard let peer = store.community.selectedChatPeer, peer.uid > 0 else {
            store.context.showToast("请先选择一位私聊棋友", isError: true)
            return
        }
        let target = InviteTargetPlayer(
            uid: peer.uid,
            displayName: peer.displayName,
            rankDisplay: peer.rankDisplay,
            grade: peer.grade,
            status: nil
        )
        onOpenInvitePlayerSheet(target)
    }

    @objc private func handleOpenBlacklistSheet() {
        let vc = BlacklistSheetController(store: store)
        presentAsSheet(vc)
    }

    @objc private func handleRefreshPrivatePeers() {
        guard store.context.isConnectedFGW else {
            onOpenLogin()
            return
        }
        Task { await store.community.refreshFollowList() }
    }

    @objc private func handleDeletePrivateConversation() {
        guard let peer = store.community.selectedChatPeer else { return }
        Task { await store.community.deletePrivateConversation(targetUID: peer.uid) }
    }

    @objc private func handleSendPrivateChat() {
        guard let peer = store.community.selectedChatPeer else { return }
        let text = privateChatInputField.stringValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        privateChatInputField.stringValue = ""
        privateChatScrollController.scrollToBottom()
        Task { await store.community.sendPrivateMessage(to: peer.uid, content: text) }
    }

    @objc private func handlePromptSecondary() {
        guard let kind = activePromptKind else { return }
        switch kind {
        case .ruleConfirm:
            if let rc = store.play.pendingRuleConfirm {
                onOpenCounterRuleSheet(rc)
            }
        case .outgoingInvite:
            if let code = store.play.outgoingInvite?.roomCode, !code.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                store.context.showToast("已复制邀请码 \(code)")
            }
        default:
            break
        }
    }

    @objc private func handlePromptAccept() {
        guard let kind = activePromptKind else { return }
        Task {
            switch kind {
            case .activeGameLock:
                await store.play.reconnectPendingGameLock()
            case .matchConfirm:
                await store.play.answerAutoMatchConfirm(accept: true)
            case .ruleConfirm:
                await store.play.answerGameRuleConfirm(accept: true)
            case .autoInviteMakeRule:
                await store.play.answerAutoInviteMakeRule(accept: true)
            case .outgoingInvite:
                break
            }
        }
    }

    @objc private func handlePromptDecline() {
        guard let kind = activePromptKind else { return }
        Task {
            switch kind {
            case .activeGameLock:
                store.play.dismissPendingGameLock()
            case .matchConfirm:
                await store.play.answerAutoMatchConfirm(accept: false)
            case .ruleConfirm:
                await store.play.answerGameRuleConfirm(accept: false)
            case .autoInviteMakeRule:
                await store.play.answerAutoInviteMakeRule(accept: false)
            case .outgoingInvite:
                await store.play.cancelActiveInvite()
            }
        }
    }
}

// MARK: - Table View DataSource & Delegate

extension LobbyViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === gamesTable { return filteredRooms.count }
        if tableView === usersTable { return filteredUsers.count }
        if tableView === lobbyChatTable { return store.spectate.lobbyChatMessages.count }
        if tableView === privateChatTable {
            guard let peerID = store.community.selectedChatPeer?.uid else { return 0 }
            return store.community.privateMessages[peerID]?.count ?? 0
        }
        return 0
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if (notification.object as? NSTableView) === gamesTable {
            let row = gamesTable.selectedRow
            enterSpectateBtn.isEnabled = (row >= 0 && row < filteredRooms.count)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === gamesTable {
            guard row < filteredRooms.count else { return nil }
            return makeGameRowView(room: filteredRooms[row])
        }
        if tableView === usersTable {
            guard row < filteredUsers.count else { return nil }
            return makeOnlineUserRowView(user: filteredUsers[row])
        }
        if tableView === lobbyChatTable {
            let list = store.spectate.lobbyChatMessages
            guard row < list.count else { return nil }
            return makeLobbyChatRowView(msg: list[row])
        }
        if tableView === privateChatTable {
            guard let peerID = store.community.selectedChatPeer?.uid,
                  let list = store.community.privateMessages[peerID],
                  row < list.count else { return nil }
            return makePrivateChatRowView(msg: list[row])
        }
        return nil
    }

    private func makeGameRowView(room: LiveRoomBrief) -> NSView {
        let cell = NSView()
        let b = room.blackPlayer
        let w = room.whitePlayer

        let blackDot = StoneDotView(isBlack: true, size: 12)
        let blackName = UIFactory.label(b?.nick ?? "黑方", size: 13, weight: .semibold)
        let blackRank = PillBadge(text: b?.rankDisplay.isEmpty == false ? (b?.rankDisplay ?? "—") : "—", color: StudioTheme.jade)

        let vsLabel = UIFactory.label("VS", size: 10.5, weight: .bold, color: StudioTheme.tertiaryText)

        let whiteDot = StoneDotView(isBlack: false, size: 12)
        let whiteName = UIFactory.label(w?.nick ?? "白方", size: 13, weight: .semibold)
        let whiteRank = PillBadge(text: w?.rankDisplay.isEmpty == false ? (w?.rankDisplay ?? "—") : "—", color: StudioTheme.indigo)

        let playersRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            blackDot, blackName, blackRank,
            vsLabel,
            whiteDot, whiteName, whiteRank,
            UIFactory.spacer(),
        ])

        var metaParts: [String] = [room.stateDisplay]
        if let progress = room.progressSummary, !progress.isEmpty {
            metaParts.append(progress)
        } else if room.moveNum > 0 {
            metaParts.append("第 \(room.moveNum) 手")
        }
        if let wr = room.blackWinratePercent {
            metaParts.append("黑胜率 \(wr)%")
        }
        let metaLabel = UIFactory.label(
            metaParts.joined(separator: " · "),
            size: 11,
            color: StudioTheme.secondaryText,
            monospacedDigits: true
        )

        let isCurrentlyWatching = (store.spectate.activeSpectatingRoom?.id == room.id)
        let watchColor: NSColor = isCurrentlyWatching ? StudioTheme.jade : (room.obCount >= 100 ? StudioTheme.amber : StudioTheme.secondaryText)
        let watchText = isCurrentlyWatching ? "观战中 · \(room.obCount)人" : "👁 \(room.obCount) 人观战"
        let spectatorsPill = PillBadge(text: watchText, color: watchColor)

        let leftStack = UIFactory.vStack(spacing: 4, alignment: .leading, views: [playersRow, metaLabel])
        let rootRow = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [leftStack, UIFactory.spacer(), spectatorsPill])

        cell.addAutoLayoutSubview(rootRow)
        rootRow.pinEdges(to: cell, insets: .init(top: 6, left: 10, bottom: 6, right: 10))
        return cell
    }

    private func makeOnlineUserRowView(user: LobbyPlayerEntry) -> NSView {
        let cell = LobbyUserRowActionCell()
        let statusColor: NSColor = {
            switch user.status {
            case .playing: return StudioTheme.amber
            case .watching: return StudioTheme.indigo
            case .idle: return StudioTheme.jade
            case .matchOfflining: return StudioTheme.tertiaryText
            @unknown default: return StudioTheme.tertiaryText
            }
        }()

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = statusColor.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])

        let isFollowed = store.community.isFollowing(uid: user.uid)
        let displayTitle = isFollowed ? "★ \(user.displayName)" : user.displayName
        let name = UIFactory.label(
            displayTitle,
            size: 12,
            weight: .semibold,
            color: isFollowed ? StudioTheme.amber : StudioTheme.primaryText
        )
        let country = FoxRankFormatter.formatCountry(Int(user.country))
        let record = "\(user.totalWon)胜 \(user.totalLost)负"
        let sub = UIFactory.label("\(country) · \(record)", size: 10.5, color: StudioTheme.secondaryText, monospacedDigits: true)
        let textCol = UIFactory.vStack(spacing: 2, alignment: .leading, views: [name, sub])

        let rankPill = PillBadge(text: user.rankDisplay, color: user.occupation > 0 ? StudioTheme.amber : StudioTheme.jade)
        let statusPill = PillBadge(text: user.status.displayName, color: statusColor)

        let isSelfOrInvalid = (user.uid <= 0 || user.uid == store.context.myUID)
        let isWaitingThisUser = (store.play.outgoingInvite?.targetUID == user.uid)
        let eligibility = store.play.inviteEligibility(for: user.uid, status: user.status)

        // If the user is currently playing in an active broadcast room, show a direct "观战" button!
        let activePlayingRoom: LiveRoomBrief? = (user.status == .playing)
            ? store.spectate.broadcastRooms.first(where: {
                $0.blackPlayer?.uid == user.uid || $0.whitePlayer?.uid == user.uid
            })
            : nil

        let watchBtn = UIFactory.button(title: "观战", controlSize: .mini, tint: StudioTheme.indigo)
        watchBtn.isHidden = (activePlayingRoom == nil)
        if let room = activePlayingRoom {
            watchBtn.toolTip = "一键进入 \(user.displayName) 的正在对局房间观战"
            cell.onTapWatch = { [weak self] in
                guard let self else { return }
                self.store.rooms.enterSpectateRoom(room)
            }
            watchBtn.target = cell
            watchBtn.action = #selector(LobbyUserRowActionCell.handleWatchClick)
        }

        let inviteBtn = UIFactory.button(
            title: isWaitingThisUser ? "等待中" : "约战",
            controlSize: .mini,
            tint: isWaitingThisUser ? StudioTheme.amber : StudioTheme.jade
        )
        inviteBtn.isHidden = isSelfOrInvalid || (activePlayingRoom != nil)
        inviteBtn.isEnabled = isWaitingThisUser || eligibility.isEligible
        inviteBtn.toolTip = isWaitingThisUser
            ? "已向 \(user.displayName) 发送约战，点击可重新配置规则或查看"
            : (eligibility.disabledReason ?? "向 \(user.displayName) 发送对弈邀请…")
        cell.onTapInvite = { [weak self] in
            self?.startInviteFromLobby(user: user)
        }
        inviteBtn.target = cell
        inviteBtn.action = #selector(LobbyUserRowActionCell.handleInviteClick)

        let dmBtn = UIFactory.button(title: "私聊", controlSize: .mini)
        dmBtn.isHidden = isSelfOrInvalid
        cell.onTapDM = { [weak self] in
            self?.startPrivateChatFromLobby(user: user)
        }
        dmBtn.target = cell
        dmBtn.action = #selector(LobbyUserRowActionCell.handleDMClick)

        let rowView = UIFactory.hStack(spacing: 5, alignment: .centerY, views: [
            dot, textCol, UIFactory.spacer(), rankPill, statusPill, watchBtn, inviteBtn, dmBtn,
        ])
        cell.addAutoLayoutSubview(rowView)
        rowView.pinEdges(to: cell, insets: .init(top: 5, left: 8, bottom: 5, right: 8))
        return cell
    }

    private func makeLobbyChatRowView(msg: RoomChatMessage) -> NSView {
        let cell = NSView()
        let isMe = (msg.senderUID > 0 && msg.senderUID == store.context.myUID)
        let isSystem = (msg.senderUID == 0)
        let senderText: String = {
            let base = msg.senderName.isEmpty ? "棋友\(msg.senderUID)" : msg.senderName
            if msg.grade > 0 {
                let rank = FoxRankFormatter.formatGrade(Int(msg.grade))
                return rank.isEmpty ? base : "\(base) [\(rank)]"
            }
            return base
        }()
        let senderColor: NSColor = isSystem ? StudioTheme.amber : (isMe ? StudioTheme.indigo : StudioTheme.jade)
        let header = UIFactory.label("\(senderText)：", size: 11, weight: .semibold, color: senderColor)
        let body = UIFactory.label(msg.content, size: 12, lines: 2)
        let stack = UIFactory.vStack(spacing: 1, alignment: .leading, views: [header, body])
        cell.addAutoLayoutSubview(stack)
        stack.pinEdges(to: cell, insets: .init(top: 3, left: 6, bottom: 3, right: 6))
        return cell
    }

    private func makePrivateChatRowView(msg: PrivateChatMessage) -> NSView {
        let cell = NSView()
        let isMe = (msg.senderUID == store.context.myUID)
        let peerName = store.community.selectedChatPeer?.displayName ?? "棋友 \(msg.senderUID)"
        let header = UIFactory.label(
            isMe ? "我：" : "\(peerName)：",
            size: 11,
            weight: .semibold,
            color: isMe ? StudioTheme.indigo : StudioTheme.jade
        )
        let body = UIFactory.label(msg.content, size: 12, lines: 2)
        let stack = UIFactory.vStack(spacing: 1, alignment: .leading, views: [header, body])
        cell.addAutoLayoutSubview(stack)
        stack.pinEdges(to: cell, insets: .init(top: 4, left: 6, bottom: 4, right: 6))
        return cell
    }
}

// MARK: - Helper Views

@MainActor
private final class LobbyUserRowActionCell: NSView {
    var onTapInvite: (() -> Void)?
    var onTapDM: (() -> Void)?
    var onTapWatch: (() -> Void)?
    @objc func handleInviteClick() {
        onTapInvite?()
    }
    @objc func handleDMClick() {
        onTapDM?()
    }
    @objc func handleWatchClick() {
        onTapWatch?()
    }
}

@MainActor
private final class SGFLobbyDropRootView: NSView {
    private let onDropSGF: (URL) -> Void

    init(onDropSGF: @escaping (URL) -> Void) {
        self.onDropSGF = onDropSGF
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        extractSGFURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = extractSGFURL(from: sender) else { return false }
        onDropSGF(url)
        return true
    }

    private func extractSGFURL(from sender: any NSDraggingInfo) -> URL? {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] else {
            return nil
        }
        return urls.first { $0.pathExtension.lowercased() == "sgf" }
    }
}
