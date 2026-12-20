import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import YehuGoKit

private extension NSToolbarItem.Identifier {
    static let connectionStatus = NSToolbarItem.Identifier("openfoxgo.toolbar.status")
    static let soundToggle = NSToolbarItem.Identifier("openfoxgo.toolbar.sound")
    static let boardAppearance = NSToolbarItem.Identifier("openfoxgo.toolbar.appearance")
    static let accountAction = NSToolbarItem.Identifier("openfoxgo.toolbar.account")
    static let settings = NSToolbarItem.Identifier("openfoxgo.toolbar.settings")
    static let diagnostics = NSToolbarItem.Identifier("openfoxgo.toolbar.diagnostics")
}

/// Main native macOS window hosting Scheme A:
/// Top Multi-Tab Room Bar (`[棋室大厅]` + dynamic closable room tabs),
/// unified Go Hall (`LobbyViewController`) + unified Room hosts (`PlayViewController` / `ArchiveViewController`),
/// unified `NSToolbar`, transient toast banner, and modal sheet presentation.
@MainActor
final class MainWindowController: NSWindowController {
    let store: AppStore
    private var cancellables = Set<AnyCancellable>()

    private let shellVC = NSViewController()
    private let roomTabBar = RoomTabBarView()
    private let contentHostVC = NSViewController()

    private var lobbyVC: LobbyViewController!
    private var boardRoomVC: PlayViewController!
    private var reviewRoomVC: ArchiveViewController!
    private weak var currentDisplayedVC: NSViewController?

    // Toolbar views & items
    private let toolbarStatusPill = PillBadge(text: "离线大厅", color: StudioTheme.secondaryText)
    private var soundToolbarItem: NSToolbarItem?
    private let toolbarAppearanceMenu = NSMenu()
    private let accountItem = NSMenuToolbarItem(itemIdentifier: .accountAction)

    // Floating toast banner
    private let toastCard = CardView()
    private let toastLabel = UIFactory.label("", size: 12, weight: .medium, lines: 2)
    private var toastDismissTask: Task<Void, Never>?

    // Global invite / match prompt overlay (shown when user is on a Review room where Lobby/Play banners are hidden)
    private enum GlobalPromptKind {
        case matchConfirm
        case ruleConfirm
        case autoInviteMakeRule
        case outgoingInvite
    }
    private var activeGlobalPromptKind: GlobalPromptKind?
    private let globalInviteCard = CardView()
    private let globalInviteLabel = UIFactory.label("", size: 12, weight: .semibold, lines: 2)
    private let globalInviteSecondaryBtn = UIFactory.button(title: "修改规则…", controlSize: .small)
    private let globalInviteDeclineBtn = UIFactory.button(title: "拒绝", destructive: true, controlSize: .small)
    private let globalInviteAcceptBtn = UIFactory.button(title: "同意", prominent: true, controlSize: .small)

    private var diagnosticsWindowController: DiagnosticsWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var kataGoConfigWindowController: KataGoConfigWindowController?

    init(store: AppStore) {
        self.store = store

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1320, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "OpenFoxGo"
        window.subtitle = "棋室大厅"
        window.minSize = NSSize(width: 1080, height: 700)
        window.toolbarStyle = .unified

        super.init(window: window)
        store.context.onRequestSwitchWorkspace = { [weak self] ws in
            self?.selectWorkspace(ws)
        }
        store.context.onOpenDiagnosticsTab = { [weak self] tabIdx in
            self?.showDiagnosticsWindow(initialTab: tabIdx)
        }
        store.context.onOpenSettingsTab = { [weak self] tabIdx in
            self?.showSettingsWindow(initialTab: SettingsTab(rawValue: tabIdx))
        }
        store.context.onOpenModelManager = { [weak self] in
            self?.showKataGoConfigWindow(initialTab: .models)
        }
        store.context.onOpenKataGoConfig = { [weak self] in
            self?.showKataGoConfigWindow(initialTab: nil)
        }
        setupRoomShellArchitecture()
        setupToolbar()
        setupToastOverlay()
        bindStore()
        syncRoomNavigationAndTabs()
        window.setContentSize(NSSize(width: 1320, height: 840))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupRoomShellArchitecture() {
        let rootView = NSView()
        shellVC.view = rootView
        contentHostVC.view = NSView()

        roomTabBar.onSelectLobby = { [weak self] in
            self?.store.rooms.selectLobby()
        }
        roomTabBar.onSelectRoom = { [weak self] roomID in
            self?.store.rooms.selectRoom(id: roomID)
        }
        roomTabBar.onCloseRoom = { [weak self] roomID in
            self?.store.rooms.closeRoom(id: roomID)
        }
        roomTabBar.onNewLocalAIRoom = { [weak self] mode in
            self?.store.rooms.enterLocalPlayRoom(opponentMode: mode)
        }
        roomTabBar.onOpenLocalSGFRoom = { [weak self] in
            self?.promptOpenSGFFile()
        }
        roomTabBar.onOpenPhotoImportRoom = { [weak self] in
            self?.openPhotoImportInReviewRoom()
        }
        roomTabBar.onOpenUpdates = { [weak self] in
            self?.presentUpdateSheet(triggerCheck: false)
        }

        shellVC.addChild(contentHostVC)
        rootView.addAutoLayoutSubview(roomTabBar)
        rootView.addAutoLayoutSubview(contentHostVC.view)

        NSLayoutConstraint.activate([
            roomTabBar.topAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor),
            roomTabBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            roomTabBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),

            contentHostVC.view.topAnchor.constraint(equalTo: roomTabBar.bottomAnchor),
            contentHostVC.view.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            contentHostVC.view.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            contentHostVC.view.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])

        window?.contentViewController = shellVC

        // Instantiate the unified Lobby + unified Room views
        lobbyVC = LobbyViewController(
            store: store,
            onOpenLogin: { [weak self] in self?.presentLoginSheet() },
            onOpenChallengeSheet: { [weak self] in self?.presentChallengeSheet() },
            onOpenInvitePlayerSheet: { [weak self] target in self?.presentInvitePlayerSheet(target: target) },
            onOpenCounterRuleSheet: { [weak self] confirm in self?.presentCounterRuleSheet(confirm: confirm) }
        )
        boardRoomVC = PlayViewController(store: store)
        boardRoomVC.onOpenInvitePlayerSheet = { [weak self] target in
            self?.presentInvitePlayerSheet(target: target)
        }
        boardRoomVC.onOpenCounterRuleSheet = { [weak self] confirm in
            self?.presentCounterRuleSheet(confirm: confirm)
        }
        reviewRoomVC = ArchiveViewController(store: store)
    }

    private func openPhotoImportInReviewRoom() {
        store.rooms.focusOrCreateReviewRoom()
        syncRoomNavigationAndTabs()
        reviewRoomVC.triggerPhotoImport()
    }

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("OpenFoxGoMainToolbar"))
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window?.toolbar = toolbar

        rebuildAppearancePullDown()

        accountItem.target = self
        accountItem.action = #selector(handleToolbarAccount)
        accountItem.showsIndicator = true
        accountItem.isBordered = true
        accountItem.autovalidates = false
        accountItem.menu = NSMenu(title: "切换账号")
        accountItem.menu.autoenablesItems = false
        accountItem.menu.delegate = self
        menuNeedsUpdate(accountItem.menu)
    }

    private func rebuildAppearancePullDown() {
        toolbarAppearanceMenu.removeAllItems()

        let themeHeader = NSMenuItem(title: "棋盘外观主题", action: nil, keyEquivalent: "")
        themeHeader.isEnabled = false
        toolbarAppearanceMenu.addItem(themeHeader)

        for (idx, theme) in BoardAppearanceTheme.allCases.enumerated() {
            let item = NSMenuItem(title: theme.displayName, action: #selector(handleSelectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (store.settings.boardTheme == theme) ? .on : .off
            toolbarAppearanceMenu.addItem(item)
        }

        toolbarAppearanceMenu.addItem(.separator())
        let coordHeader = NSMenuItem(title: "边缘坐标显示", action: nil, keyEquivalent: "")
        coordHeader.isEnabled = false
        toolbarAppearanceMenu.addItem(coordHeader)

        for (idx, coord) in BoardCoordinateStyle.allCases.enumerated() {
            let item = NSMenuItem(title: coord.displayName, action: #selector(handleSelectCoordStyle(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (store.settings.coordinateStyle == coord) ? .on : .off
            toolbarAppearanceMenu.addItem(item)
        }
    }

    private func setupToastOverlay() {
        toastCard.cornerRadius = 10
        toastCard.fillColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96)
        toastCard.borderColor = StudioTheme.jade.withAlphaComponent(0.45)
        toastCard.ignoresMouseEvents = true
        toastCard.alphaValue = 0
        toastCard.isHidden = true

        toastCard.addAutoLayoutSubview(toastLabel)
        toastLabel.pinEdges(to: toastCard, insets: .init(top: 9, left: 14, bottom: 9, right: 14))

        contentHostVC.view.addAutoLayoutSubview(toastCard)
        NSLayoutConstraint.activate([
            toastCard.trailingAnchor.constraint(equalTo: contentHostVC.view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            toastCard.bottomAnchor.constraint(equalTo: contentHostVC.view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            toastCard.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])

        // Global invite / match banner (visible only on Review tabs)
        globalInviteCard.cornerRadius = 10
        globalInviteCard.fillColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96)
        globalInviteCard.borderColor = StudioTheme.indigo.withAlphaComponent(0.45)
        globalInviteCard.isHidden = true

        globalInviteSecondaryBtn.target = self
        globalInviteSecondaryBtn.action = #selector(handleGlobalInviteSecondary)
        globalInviteDeclineBtn.target = self
        globalInviteDeclineBtn.action = #selector(handleGlobalInviteDecline)
        globalInviteAcceptBtn.target = self
        globalInviteAcceptBtn.action = #selector(handleGlobalInviteAccept)

        let globalRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            globalInviteLabel, UIFactory.spacer(), globalInviteSecondaryBtn, globalInviteDeclineBtn, globalInviteAcceptBtn,
        ])
        globalInviteCard.addAutoLayoutSubview(globalRow)
        globalRow.pinEdges(to: globalInviteCard, insets: .init(top: 8, left: 12, bottom: 8, right: 12))

        contentHostVC.view.addSubview(globalInviteCard, positioned: .below, relativeTo: toastCard)
        globalInviteCard.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            globalInviteCard.topAnchor.constraint(equalTo: contentHostVC.view.topAnchor, constant: 10),
            globalInviteCard.leadingAnchor.constraint(equalTo: contentHostVC.view.leadingAnchor, constant: 18),
            globalInviteCard.trailingAnchor.constraint(equalTo: contentHostVC.view.trailingAnchor, constant: -18),
        ])
    }

    private func bindStore() {
        store.didChange
            .filter {
                $0 == .auth || $0 == .accountInbox || $0 == .toast || $0 == .liveGame
                    || $0 == .diagnostics || $0 == .settings || $0 == .rooms || $0 == .community || $0 == .updates || $0 == .archive
            }
            .sink { [weak self] domain in
                guard let self else { return }
                switch domain {
                case .toast:
                    self.presentToast(self.store.context.toastMessage, isError: self.store.context.toastIsError)
                case .rooms, .updates, .community, .archive:
                    self.syncRoomNavigationAndTabs()
                default:
                    self.refreshToolbarState()
                    self.syncRoomNavigationAndTabs()
                }
            }
            .store(in: &cancellables)
        refreshToolbarState()
    }

    private func refreshToolbarState() {
        if store.context.isConnectedFGW {
            let rtt = store.context.fgwStatus?.lastHeartbeatLatencyMs.map { String(format: " · %.0fms", $0) } ?? ""
            toolbarStatusPill.configure(text: "在线\(rtt)", color: StudioTheme.jade)
        } else if store.isReconnectingFGW {
            let text = store.reconnectStatusText.isEmpty ? "自动重连中…" : store.reconnectStatusText
            toolbarStatusPill.configure(text: text, color: StudioTheme.amber)
        } else {
            let kataTag = store.context.localKataGoConfig.isReadyForAnalysis ? " · KataGo 就绪" : ""
            toolbarStatusPill.configure(text: "离线大厅\(kataTag)", color: StudioTheme.secondaryText)
        }
        let connected = store.context.isConnectedFGW
        let name = store.isChangingAccount ? "连接中" : (connected ? store.context.myNickname : "登录")
        if accountItem.label != name || accountItem.image == nil {
            accountItem.label = name
            accountItem.title = name.count > 10 ? String(name.prefix(9)) + "…" : name
            accountItem.image = NSImage(systemSymbolName: connected ? "person.crop.circle.fill" : "person.crop.circle", accessibilityDescription: name)
        }
        accountItem.toolTip = store.isChangingAccount ? "正在连接…" : "\(name) · 切换账号"
        accountItem.isEnabled = !store.isChangingAccount
        let soundSymbol = store.settings.isSoundMuted ? "speaker.slash" : "speaker.wave.2"
        soundToolbarItem?.image = NSImage(systemSymbolName: soundSymbol, accessibilityDescription: "音效")
        rebuildAppearancePullDown()
    }

    // MARK: - Unified Lobby & Room Navigation

    private func syncRoomNavigationAndTabs() {
        let unreadDM = store.community.privateUnreadCounts.values.reduce(0, +)
        let onlineTotal = max(Int(store.community.lobbyOnlineTotalCount), store.community.lobbyOnlineUsers.count)
        let lobbyBadgeText: String?
        let lobbyBadgeColor: NSColor
        if store.play.pendingRuleConfirm != nil {
            lobbyBadgeText = "约战"
            lobbyBadgeColor = StudioTheme.indigo
        } else if unreadDM > 0 {
            lobbyBadgeText = "\(unreadDM)私信"
            lobbyBadgeColor = StudioTheme.vermilion
        } else if store.context.isConnectedFGW && onlineTotal > 0 {
            lobbyBadgeText = "\(onlineTotal)人"
            lobbyBadgeColor = StudioTheme.jade
        } else {
            lobbyBadgeText = nil
            lobbyBadgeColor = StudioTheme.jade
        }

        roomTabBar.render(
            activeTarget: store.rooms.activeTarget,
            rooms: store.rooms.openRooms,
            lobbyBadgeText: lobbyBadgeText,
            lobbyBadgeColor: lobbyBadgeColor,
            availableUpdateVersion: store.updates.availableRelease?.tagName
        )

        let targetVC: NSViewController
        let subtitle: String
        switch store.rooms.activeTarget {
        case .lobby:
            targetVC = lobbyVC
            subtitle = "棋室大厅"
        case .room:
            if let activeRoom = store.rooms.activeRoom {
                subtitle = activeRoom.title
                switch activeRoom.kind {
                case .liveMatch, .spectate, .localPlay:
                    targetVC = boardRoomVC
                case .review:
                    targetVC = reviewRoomVC
                }
            } else {
                targetVC = lobbyVC
                subtitle = "棋室大厅"
            }
        }

        window?.subtitle = subtitle
        if currentDisplayedVC !== targetVC {
            for child in contentHostVC.children {
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
            contentHostVC.addChild(targetVC)
            contentHostVC.view.addSubview(targetVC.view, positioned: .below, relativeTo: globalInviteCard)
            targetVC.view.pinEdges(to: contentHostVC.view)
            currentDisplayedVC = targetVC
        }
        renderGlobalInviteBanner()
    }

    private func renderGlobalInviteBanner() {
        guard currentDisplayedVC === reviewRoomVC else {
            activeGlobalPromptKind = nil
            globalInviteCard.isHidden = true
            return
        }
        globalInviteSecondaryBtn.isHidden = true
        globalInviteAcceptBtn.isHidden = false
        globalInviteDeclineBtn.isHidden = false

        if let mc = store.play.pendingMatchConfirm {
            activeGlobalPromptKind = .matchConfirm
            let rankStr = FoxRankFormatter.formatGrade(Int(mc.grade))
            globalInviteLabel.stringValue = "匹配成功：\(mc.nickname)（\(rankStr)），是否立即开局？"
            globalInviteAcceptBtn.title = "接受开局"
            globalInviteDeclineBtn.title = "拒绝"
            globalInviteCard.borderColor = StudioTheme.amber.withAlphaComponent(0.45)
            globalInviteCard.isHidden = false
        } else if let rc = store.play.pendingRuleConfirm {
            activeGlobalPromptKind = .ruleConfirm
            let info = store.play.formatRuleConfirmSummary(rc)
            globalInviteLabel.stringValue = "\(info.title) · \(info.detail)"
            globalInviteSecondaryBtn.title = "修改规则…"
            globalInviteSecondaryBtn.isHidden = !info.canChangeRule
            globalInviteAcceptBtn.title = "接受并进房"
            globalInviteDeclineBtn.title = "婉拒"
            globalInviteCard.borderColor = StudioTheme.indigo.withAlphaComponent(0.48)
            globalInviteCard.isHidden = false
        } else if let mr = store.play.pendingAutoInviteMakeRule {
            activeGlobalPromptKind = .autoInviteMakeRule
            let oppName = mr.inviteUsers.first(where: { $0.uid != store.context.myUID })?.nickname ?? "棋友"
            globalInviteLabel.stringValue = "已匹配 \(oppName)，请确认规则开局"
            globalInviteAcceptBtn.title = "确认开局"
            globalInviteDeclineBtn.title = "取消"
            globalInviteCard.borderColor = StudioTheme.amber.withAlphaComponent(0.45)
            globalInviteCard.isHidden = false
        } else if let outgoing = store.play.outgoingInvite {
            activeGlobalPromptKind = .outgoingInvite
            globalInviteLabel.stringValue = "正在等待 \(outgoing.targetName) 应答约战（剩余 \(outgoing.remainingSeconds)s）· \(outgoing.rule.summaryText)"
            globalInviteSecondaryBtn.title = "复制邀请码"
            globalInviteSecondaryBtn.isHidden = outgoing.roomCode.isEmpty
            globalInviteAcceptBtn.isHidden = true
            globalInviteDeclineBtn.title = "取消邀请"
            globalInviteCard.borderColor = StudioTheme.jade.withAlphaComponent(0.45)
            globalInviteCard.isHidden = false
        } else {
            activeGlobalPromptKind = nil
            globalInviteCard.isHidden = true
        }
    }

    @objc private func handleGlobalInviteSecondary() {
        guard let kind = activeGlobalPromptKind else { return }
        switch kind {
        case .ruleConfirm:
            if let rc = store.play.pendingRuleConfirm {
                presentCounterRuleSheet(confirm: rc)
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

    @objc private func handleGlobalInviteAccept() {
        guard let kind = activeGlobalPromptKind else { return }
        Task {
            switch kind {
            case .matchConfirm: await store.play.answerAutoMatchConfirm(accept: true)
            case .ruleConfirm: await store.play.answerGameRuleConfirm(accept: true)
            case .autoInviteMakeRule: await store.play.answerAutoInviteMakeRule(accept: true)
            case .outgoingInvite: break
            }
        }
    }

    @objc private func handleGlobalInviteDecline() {
        guard let kind = activeGlobalPromptKind else { return }
        Task {
            switch kind {
            case .matchConfirm: await store.play.answerAutoMatchConfirm(accept: false)
            case .ruleConfirm: await store.play.answerGameRuleConfirm(accept: false)
            case .autoInviteMakeRule: await store.play.answerAutoInviteMakeRule(accept: false)
            case .outgoingInvite: await store.play.cancelActiveInvite()
            }
        }
    }

    func selectWorkspace(_ workspace: AppWorkspace) {
        switch workspace {
        case .play:
            if let existing = store.rooms.openRooms.first(where: {
                switch $0.kind {
                case .liveMatch, .spectate, .localPlay: return true
                case .review: return false
                }
            }) {
                store.rooms.selectRoom(id: existing.id)
            } else {
                store.rooms.selectLobby()
            }
        case .archive:
            store.rooms.focusOrCreateReviewRoom()
        case .community:
            store.rooms.selectLobby()
        }
        syncRoomNavigationAndTabs()
    }

    func selectLobby() {
        store.rooms.selectLobby()
        syncRoomNavigationAndTabs()
    }

    func enterLocalPlayRoom(opponentMode: LocalGTPOpponentMode) {
        store.rooms.enterLocalPlayRoom(opponentMode: opponentMode)
        syncRoomNavigationAndTabs()
    }

    func openOrFocusReviewRoom() {
        store.rooms.focusOrCreateReviewRoom()
        syncRoomNavigationAndTabs()
    }

    func closeCurrentRoomOrWindow(_ sender: Any?) {
        if store.rooms.activeTarget != .lobby {
            store.rooms.closeActiveRoomOrReturnLobby()
        } else {
            window?.performClose(sender)
        }
    }

    // MARK: - Modals & Utility Windows

    func presentAccountOrLoginSheet() {
        if store.context.isConnectedFGW {
            presentAccountSheet()
        } else {
            presentLoginSheet()
        }
    }

    func presentLoginSheet() {
        presentLoginSheet(addingAccount: false)
    }

    private func presentLoginSheet(addingAccount: Bool, retry: Bool = false) {
        guard window?.attachedSheet == nil, !store.isChangingAccount else { return }
        let sheet = LoginSheetController(store: store, addingAccount: addingAccount, retry: retry)
        contentHostVC.presentAsSheet(sheet)
    }

    func presentAccountSheet() {
        let sheet = AccountSheetController(store: store)
        contentHostVC.presentAsSheet(sheet)
    }

    func presentChallengeSheet() {
        guard window?.attachedSheet == nil else { return }
        let sheet = ChallengeSheetController(store: store)
        contentHostVC.presentAsSheet(sheet)
    }

    func presentInvitePlayerSheet(target: InviteTargetPlayer) {
        if !store.context.isConnectedFGW {
            presentLoginSheet()
            return
        }
        guard window?.attachedSheet == nil else { return }
        let sheet = InvitePlayerSheetController(store: store, mode: .invite(target: target))
        contentHostVC.presentAsSheet(sheet)
    }

    func presentCounterRuleSheet(confirm: GameRuleConfirmNotify) {
        guard window?.attachedSheet == nil else { return }
        let sheet = InvitePlayerSheetController(store: store, mode: .counterPropose(confirm: confirm))
        contentHostVC.presentAsSheet(sheet)
    }

    func presentUpdateSheet(triggerCheck: Bool = false) {
        window?.makeKeyAndOrderFront(nil)
        guard window?.attachedSheet == nil else { return }
        let shouldTrigger = triggerCheck && store.updates.availableRelease == nil
        let sheet = UpdateSheetController(store: store, triggerCheckOnAppear: shouldTrigger)
        contentHostVC.presentAsSheet(sheet)
    }

    func presentShortcutHelpSheet() {
        window?.makeKeyAndOrderFront(nil)
        guard window?.attachedSheet == nil else { return }
        contentHostVC.presentAsSheet(ShortcutHelpSheetController())
    }

    func showDiagnosticsWindow(initialTab: Int? = nil) {
        if diagnosticsWindowController == nil {
            diagnosticsWindowController = DiagnosticsWindowController(store: store)
        }
        diagnosticsWindowController?.showWindow(nil)
        if let initialTab {
            diagnosticsWindowController?.selectTab(index: initialTab)
        }
        diagnosticsWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    func showSettingsWindow(initialTab: SettingsTab? = nil) {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                store: store,
                onOpenAccountOrLogin: { [weak self] in
                    self?.window?.makeKeyAndOrderFront(nil)
                    self?.presentAccountOrLoginSheet()
                },
                onOpenDiagnosticsTab: { [weak self] tabIdx in
                    self?.showDiagnosticsWindow(initialTab: tabIdx)
                },
                onOpenUpdateSheet: { [weak self] in
                    self?.presentUpdateSheet(triggerCheck: true)
                }
            )
        }
        settingsWindowController?.showWindow(nil)
        if let initialTab {
            settingsWindowController?.selectTab(initialTab)
        }
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    func showKataGoConfigWindow(initialTab: KataGoCenterTab? = nil) {
        if kataGoConfigWindowController == nil {
            kataGoConfigWindowController = KataGoConfigWindowController(
                store: store,
                initialTab: initialTab ?? .models
            )
        } else if let initialTab {
            kataGoConfigWindowController?.selectTab(initialTab)
        }
        kataGoConfigWindowController?.showWindow(nil)
        kataGoConfigWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    func promptOpenSGFFile() {
        let panel = NSOpenPanel()
        panel.title = "打开本地 SGF 棋谱"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let sgfType = UTType(filenameExtension: "sgf") {
            panel.allowedContentTypes = [sgfType, .plainText]
        }
        if panel.runModal() == .OK, let url = panel.url {
            store.archive.importLocalSGFFile(url: url)
        }
    }

    func promptExportSGFFile() {
        let panel = NSSavePanel()
        panel.title = "导出 SGF 棋谱"
        if let sgfType = UTType(filenameExtension: "sgf") {
            panel.allowedContentTypes = [sgfType]
        }
        let isReviewRoomActive = (store.rooms.activeRoom?.kind == .review)
        let defaultName: String
        if isReviewRoomActive, let sgf = store.archive.activeSGF {
            let pb = sgf.blackPlayer.isEmpty ? "Black" : sgf.blackPlayer
            let pw = sgf.whitePlayer.isEmpty ? "White" : sgf.whitePlayer
            defaultName = "\(pb)_vs_\(pw).sgf"
        } else {
            let sgf = store.play.currentPlayStageSGF()
            defaultName = "\(sgf.blackPlayer)_vs_\(sgf.whitePlayer).sgf"
        }
        panel.nameFieldStringValue = defaultName.replacingOccurrences(of: "/", with: "_")
        if panel.runModal() == .OK, let url = panel.url {
            do {
                if isReviewRoomActive {
                    try store.exportArchiveSGF(to: url)
                } else {
                    try store.play.exportPlayBoardSGF(to: url)
                }
            } catch {
                store.context.showToast("导出 SGF 失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func promptExportAnnotatedSGFFile() {
        guard let sgf = store.archive.activeSGF else {
            store.context.showToast("当前复盘区没有打开的棋谱；请先打开棋谱或从对弈页转入复盘", isError: true)
            return
        }
        let panel = NSSavePanel()
        panel.title = "导出含 AI 胜率与变化图评注的 SGF 棋谱"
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

    // MARK: - Toast Presentation

    private func presentToast(_ message: String, isError: Bool) {
        guard !message.isEmpty else { return }
        toastDismissTask?.cancel()
        toastLabel.stringValue = message
        toastLabel.textColor = isError ? StudioTheme.vermilion : StudioTheme.primaryText
        toastCard.borderColor = (isError ? StudioTheme.vermilion : StudioTheme.jade).withAlphaComponent(0.50)
        toastCard.isHidden = false

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            toastCard.animator().alphaValue = 1
        }

        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard let self, !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.toastCard.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.toastCard.isHidden = true
                }
            })
        }
    }

    // MARK: - Actions

    @objc private func handleToolbarAccount() {
        presentAccountOrLoginSheet()
    }

    @objc private func handleToolbarSettings() {
        showSettingsWindow()
    }

    @objc private func handleToolbarDiagnostics() {
        showDiagnosticsWindow()
    }

    @objc private func handleToolbarToggleSound() {
        store.settings.toggleSoundMuted()
    }

    @objc private func handleSelectTheme(_ sender: NSMenuItem) {
        let all = BoardAppearanceTheme.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        store.settings.setBoardTheme(all[sender.tag])
    }

    @objc private func handleSelectCoordStyle(_ sender: NSMenuItem) {
        let all = BoardCoordinateStyle.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        store.settings.setCoordinateStyle(all[sender.tag])
    }
}

extension MainWindowController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === accountItem.menu else { return }
        menu.removeAllItems()
        let context = store.context
        let canSwitch = !store.isChangingAccount && !store.accountSwitchBlocked
        let saved = context.savedAccounts
        if !saved.isEmpty {
            let header = menu.addItem(withTitle: "切换账号", action: nil, keyEquivalent: "")
            header.isEnabled = false
        }
        for account in saved {
            let current = context.isConnectedFGW && account.uid == context.myUID
            let item = menu.addItem(withTitle: account.displayName, action: #selector(switchAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = account.uid
            item.state = current ? .on : .off
            item.isEnabled = !current && canSwitch
        }
        if !saved.isEmpty { menu.addItem(.separator()) }
        let add = menu.addItem(withTitle: "添加账号…", action: #selector(addAccount), keyEquivalent: "")
        add.target = self
        add.image = NSImage(systemSymbolName: "person.badge.plus", accessibilityDescription: nil)
        add.isEnabled = canSwitch
        if !saved.isEmpty {
            let remove = menu.addItem(withTitle: "移除本机账号", action: nil, keyEquivalent: "")
            remove.image = NSImage(systemSymbolName: "person.badge.minus", accessibilityDescription: nil)
            let submenu = NSMenu()
            for account in saved {
                let item = submenu.addItem(withTitle: account.displayName, action: #selector(forgetAccount(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = account.uid
            }
            remove.submenu = submenu
        }
    }

    @objc private func addAccount() {
        guard !store.accountSwitchBlocked else { return }
        presentLoginSheet(addingAccount: true)
    }

    @objc private func switchAccount(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? Int64, !store.isChangingAccount else { return }
        Task {
            await store.switchAccount(to: uid)
            if !store.context.isConnectedFGW || store.context.myUID != uid {
                presentLoginSheet(addingAccount: true, retry: true)
            }
        }
    }

    @objc private func forgetAccount(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? Int64, let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "从本机移除 \(sender.title)？"
        alert.informativeText = "将删除此账号的本机登录凭据，当前会话会保持在线。"
        alert.addButton(withTitle: "取消")
        let remove = alert.addButton(withTitle: "移除")
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.store.context.forgetAccount(uid: uid) }
        }
    }
}

extension MainWindowController: NSMenuItemValidation {
    private var canUndoBoardMove: Bool {
        guard let window, window.isKeyWindow, window.attachedSheet == nil,
              !(window.firstResponder is NSText), !(window.firstResponder is NSTextField) else { return false }
        return store.rooms.activeRoom?.kind == .localPlay && store.play.canUndoSandboxMove
    }

    @objc func undoEditOrMove(_ sender: Any?) {
        if canUndoBoardMove {
            store.play.undoSandboxMove()
        } else {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: sender)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(undoEditOrMove(_:)) else { return true }
        let board = canUndoBoardMove
        menuItem.title = board ? "悔棋" : "撤销"
        return board || NSApp.keyWindow?.firstResponder?.undoManager?.canUndo == true
    }
}

extension MainWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .connectionStatus, .boardAppearance, .soundToggle, .accountAction, .settings, .diagnostics]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .connectionStatus, .boardAppearance, .soundToggle, .accountAction, .settings, .diagnostics]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case .connectionStatus:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            toolbarStatusPill.usesGlassSurface = true
            let glass = NSGlassEffectView()
            glass.cornerRadius = 11
            glass.contentView = toolbarStatusPill
            item.view = glass
            item.label = "连接状态"
            return item
        case .boardAppearance:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "paintbrush", accessibilityDescription: "棋盘外观")
            item.menu = toolbarAppearanceMenu
            item.showsIndicator = true
            item.isBordered = true
            item.toolTip = "切换棋盘材质与坐标样式"
            item.label = "棋盘外观"
            return item
        case .soundToggle:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let soundSymbol = store.settings.isSoundMuted ? "speaker.slash" : "speaker.wave.2"
            item.image = NSImage(systemSymbolName: soundSymbol, accessibilityDescription: "音效")
            item.target = self
            item.action = #selector(handleToolbarToggleSound)
            item.isBordered = true
            item.toolTip = "开启 / 关闭落子与读秒音效"
            item.label = "棋盘音效"
            soundToolbarItem = item
            return item
        case .accountAction:
            return accountItem
        case .settings:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")
            item.target = self
            item.action = #selector(handleToolbarSettings)
            item.isBordered = true
            item.toolTip = "应用设置与偏好 (⌘,)"
            item.label = "设置"
            return item
        case .diagnostics:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "waveform.path.ecg.rectangle", accessibilityDescription: "工程诊断")
            item.target = self
            item.action = #selector(handleToolbarDiagnostics)
            item.isBordered = true
            item.toolTip = "协议抓包、RPC 调试、日志与网络诊断 (⌘D)"
            item.label = "工程诊断"
            return item
        default:
            return nil
        }
    }
}
