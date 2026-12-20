import AppKit
import Combine
import Foundation
import YehuGoKit

enum BoardNavigation: Equatable {
    case step(Int)
    case start, end, escape, togglePlayback
}

enum PlayStageMode: Equatable {
    case sandbox
    case livePlaying
    case spectating
}

enum LocalGTPOpponentMode: Int, CaseIterable {
    case off = 0
    case aiWhite = 1
    case aiBlack = 2

    var displayName: String {
        switch self {
        case .off: return "双人摆棋"
        case .aiWhite: return "本地 AI 执白"
        case .aiBlack: return "本地 AI 执黑"
        }
    }

    var aiColor: GoStoneColor? {
        switch self {
        case .off: return nil
        case .aiWhite: return .white
        case .aiBlack: return .black
        }
    }
}

/// Rectangular board region used to restrict KataGo analysis (`allowMoves`) to a local area or corner fight.
struct AnalysisRegionRect: Equatable, Hashable, Sendable {
    var minX: Int
    var maxX: Int
    var minY: Int
    var maxY: Int

    init(minX: Int, maxX: Int, minY: Int, maxY: Int) {
        self.minX = min(minX, maxX)
        self.maxX = max(minX, maxX)
        self.minY = min(minY, maxY)
        self.maxY = max(minY, maxY)
    }

    var signature: String { "\(minX),\(minY)-\(maxX),\(maxY)" }

    func displayLabel(boardSize: Int) -> String {
        let tl = GoBoardPoint(x: minX, y: minY).displayLabel(boardSize: boardSize)
        let br = GoBoardPoint(x: maxX, y: maxY).displayLabel(boardSize: boardSize)
        return "\(tl)~\(br)"
    }
}

@MainActor
final class AppStore {
    let context: AppContext
    // Connection Stability & Auto-Reconnect
    var isReconnectingFGW: Bool = false
    var reconnectAttempt: Int = 0
    let maxReconnectAttempts: Int = 5
    var reconnectStatusText: String = ""
    var lastSessionRenewedAt: Date?
    private var globalPushTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var userInitiatedDisconnect: Bool = false
    private(set) var loginRevision: UInt64 = 0
    private var remembersCurrentSession = true
    private var sessionRevision: UInt64 = 0
    private(set) var isDisconnecting = false
    var isChangingAccount: Bool { context.isLoggingIn || isDisconnecting || isReconnectingFGW }
    var accountSwitchBlocked: Bool {
        play.isAutoMatching || (play.playMode == .livePlaying && play.liveSnapshot?.isGameOver != true)
    }

    let play: PlayStore
    let spectate: SpectateStore
    let archive: ArchiveStore
    let rooms: RoomManagerStore
    let reviewQueue: BackgroundReviewQueueStore
    let mistakeDrills: MistakeDrillStore
    let settings: SettingsStore
    let community: CommunityStore
    let account: AccountStore
    let diagnostics: DiagnosticsStore
    let updates: UpdateStore

    var didChange: PassthroughSubject<StoreDomain, Never> { context.didChange }

    convenience init(sdk: YehuGoSDK? = nil) {
        var loaded = DemoCredentialStore.load()
        let deviceID = DemoCredentialStore.ensureDeviceID(in: &loaded)
        let client = sdk ?? YehuGoSDK(configuration: YehuGoConfiguration(deviceID: deviceID))
        self.init(sdk: client, preferences: loaded, sound: .shared)
        startObservers()
    }

    convenience init(sdk: YehuGoSDK, preferences loaded: SavedDemoCredentials, sound: GoSoundEngine? = nil) {
        let context = AppContext(sdk: sdk, preferences: loaded, sound: sound)
        self.init(context: context)
    }

    init(context: AppContext) {
        self.context = context
        play = PlayStore(context: context)
        spectate = SpectateStore(context: context, play: play)
        play.spectate = spectate
        archive = ArchiveStore(context: context)
        rooms = RoomManagerStore(context: context, play: play, spectate: spectate, archive: archive)
        archive.onReviewBoardWillReplace = { [weak rooms] in
            rooms?.prepareForExternalReviewImport()
        }
        archive.onReviewGameOpened = { [weak rooms] title, forceNew in
            _ = rooms?.openReviewRoomForCurrentArchive(preferredTitle: title, forceNewTab: forceNew)
        }
        reviewQueue = BackgroundReviewQueueStore(context: context)
        mistakeDrills = MistakeDrillStore(context: context)
        reviewQueue.onGameReviewed = { [weak mistakeDrills] sgf, gameKey, title, position, analyses in
            mistakeDrills?.importFromReview(
                sgf: sgf,
                gameKey: gameKey,
                gameTitle: title,
                position: position,
                mainlineAnalyses: analyses
            )
        }
        archive.onFullGameScanCompleted = { [weak mistakeDrills] sgf, gameKey, title, position, analyses in
            mistakeDrills?.importFromReview(
                sgf: sgf,
                gameKey: gameKey,
                gameTitle: title,
                position: position,
                mainlineAnalyses: analyses
            )
        }
        settings = SettingsStore(context: context, play: play, archive: archive)
        community = CommunityStore(context: context)
        account = AccountStore(context: context)
        diagnostics = DiagnosticsStore(context: context)
        updates = UpdateStore(context: context)
        context.onAutoQueueFinishedGame = { [weak reviewQueue] sgf, title in
            _ = reviewQueue?.enqueue(rawSGF: sgf.serialize(), title: title)
        }
        context.onRefreshDockBadge = { [weak self] in
            self?.refreshDockBadge()
        }
    }

    func refreshDockBadge() {
        var total = community.totalUnreadPrivateCount
        if play.pendingRuleConfirm != nil { total += 1 }
        if play.pendingMatchConfirm != nil { total += 1 }
        if play.pendingAutoInviteMakeRule != nil { total += 1 }
        context.notifications.setDockBadgeCount(total)
    }

    func startObservers() {
        startGlobalPushObserver()
        spectate.startPCChatObserver()
    }

    deinit {
        globalPushTask?.cancel()
        heartbeatTask?.cancel()
        reconnectTask?.cancel()
    }

    // MARK: - Launch Bootstrap

    func bootstrapOnLaunch() {
        let revision = sessionRevision
        settings.discoverKataGoIfNeeded()
        updates.scheduleLaunchCheckIfNeeded()
        Task { [weak self] in
            guard let self else { return }
            // Auto-reconnect if saved & enabled so the unified Go Hall immediately populates live games, online users & lobby chat
            if revision == self.sessionRevision, self.context.savedCredentials.autoLoginOnLaunch {
                await self.attemptAutoLoginOnLaunch()
            }
        }
    }

    func attemptAutoLoginOnLaunch() async {
        guard !isChangingAccount, !context.isConnectedFGW, context.savedCredentials.rememberCredentials else { return }
        if let uid = Int64(context.savedCredentials.lastUID), uid > 0,
           let token = context.savedToken(for: uid), !token.isEmpty {
            await loginWithToken(uid: uid, token: token)
            return
        }
        if context.savedAccounts.isEmpty, !context.savedCredentials.loginAccount.isEmpty, !context.savedCredentials.loginPassword.isEmpty {
            await loginWithPassword(
                account: context.savedCredentials.loginAccount,
                password: context.savedCredentials.loginPassword
            )
        }
    }

    // MARK: - Authentication & FGW Lifecycle

    func switchAccount(to uid: Int64) async {
        guard !isChangingAccount, !context.isConnectedFGW || uid != context.myUID else { return }
        guard !accountSwitchBlocked else {
            context.authFeedback = "对局或匹配进行中，暂时无法切换账号"
            context.notify(.auth)
            return
        }
        guard let token = context.savedToken(for: uid), !token.isEmpty else {
            context.authFeedback = "此账号需要重新登录"
            context.notify(.auth)
            return
        }
        await loginWithToken(uid: uid, token: token)
    }

    private func beginLogin(_ message: String, selectingAccount: Bool = false) async -> Bool {
        guard !isChangingAccount else { return false }
        guard !accountSwitchBlocked else {
            context.authFeedback = "对局或匹配进行中，暂时无法切换账号"
            context.notify(.auth)
            return false
        }
        context.isLoggingIn = true
        sessionRevision &+= 1
        if !selectingAccount {
            context.pendingMultiAccounts = []
            context.pendingMultiAccountLogin = nil
        }
        context.authFeedback = message
        context.notify(.auth)
        if context.isConnectedFGW || context.currentLogin != nil {
            await endSession()
        }
        return true
    }

    private func endLogin() {
        context.isLoggingIn = false
        context.notify(.auth)
    }

    func requestSMSCode(phone: String, nationCode: String = "86") async -> Bool {
        let trimmed = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            context.authFeedback = "请输入手机号"
            context.notify(.auth)
            return false
        }
        do {
            let resp = try await context.sdk.httpClient.requestSMSVerificationCode(phoneNum: trimmed, nationCode: nationCode)
            context.authFeedback = resp.friendlyMessage
            context.showToast(resp.friendlyMessage, isError: !resp.isSuccess)
            context.notify(.auth)
            return resp.isSuccess
        } catch {
            context.authFeedback = "发送验证码失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
            context.notify(.auth)
            return false
        }
    }

    func requestEmailCode(email: String) async -> Bool {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            context.authFeedback = "请输入邮箱地址"
            context.notify(.auth)
            return false
        }
        do {
            let resp = try await context.sdk.httpClient.requestEmailVerificationCode(email: trimmed)
            context.authFeedback = resp.friendlyMessage
            context.showToast(resp.friendlyMessage, isError: !resp.isSuccess)
            context.notify(.auth)
            return resp.isSuccess
        } catch {
            context.authFeedback = "发送邮箱验证码失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
            context.notify(.auth)
            return false
        }
    }

    struct LoginPreferences {
        let remember: Bool
        let autoLogin: Bool
    }

    func loginWithPassword(account: String, password: String, preferences: LoginPreferences? = nil) async {
        let acct = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !acct.isEmpty, !password.isEmpty else {
            context.authFeedback = "请输入账号与密码"
            context.notify(.auth)
            return
        }
        guard await beginLogin("正在验证账号并连接野狐对弈网关…") else { return }
        defer { endLogin() }
        do {
            let outcome = try await context.sdk.auth.loginByPasswordWithAccountSelection(
                userIdentifier: acct,
                plainPassword: password
            )
            await handleLoginOutcome(outcome, preferences: preferences)
        } catch {
            context.authFeedback = "登录失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
        }
    }

    func loginWithSMS(phone: String, code: String, nationCode: String = "86", preferences: LoginPreferences? = nil) async {
        let trimmedPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPhone.isEmpty, !trimmedCode.isEmpty else {
            context.authFeedback = "请输入手机号和短信验证码"
            context.notify(.auth)
            return
        }
        guard await beginLogin("正在通过短信验证码登录…") else { return }
        defer { endLogin() }
        do {
            let outcome = try await context.sdk.auth.loginBySMSWithAccountSelection(
                phoneNum: trimmedPhone,
                code: trimmedCode,
                nationCode: nationCode
            )
            await handleLoginOutcome(outcome, preferences: preferences)
        } catch {
            context.authFeedback = "短信登录失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
        }
    }

    func loginWithEmail(email: String, code: String, preferences: LoginPreferences? = nil) async {
        let e = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !e.isEmpty, !c.isEmpty else {
            context.authFeedback = "请输入邮箱和验证码"
            context.notify(.auth)
            return
        }
        guard await beginLogin("正在通过邮箱验证码登录…") else { return }
        defer { endLogin() }
        do {
            let outcome = try await context.sdk.auth.loginByEmailAndConnectFGW(email: e, code: c)
            await handleLoginOutcome(outcome, preferences: preferences)
        } catch {
            context.authFeedback = "邮箱登录失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
        }
    }

    func loginWithToken(uid: Int64, token: String, preferences: LoginPreferences? = nil) async {
        guard uid > 0, !token.isEmpty else {
            context.authFeedback = "请输入有效的 UID 与 Token"
            context.notify(.auth)
            return
        }
        guard await beginLogin("正在登录账号 \(uid)…") else { return }
        defer { endLogin() }
        do {
            let (httpLogin, fgwLogin) = try await context.sdk.auth.autoLoginAndConnectFGW(uid: uid, token: token)
            await finishAuthenticatedSession(httpLogin: httpLogin, fgwLogin: fgwLogin, preferences: preferences)
        } catch {
            context.authFeedback = "自动登录失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
        }
    }

    func selectMultiAccount(_ account: MultiAccountInfo, preferences: LoginPreferences? = nil) async {
        guard let pending = context.pendingMultiAccountLogin else { return }
        guard await beginLogin("正在进入账号 \(account.displayName)…", selectingAccount: true) else { return }
        defer { endLogin() }
        do {
            let (resolved, fgwLogin) = try await context.sdk.auth.completeMultiAccountLogin(
                account: account,
                pendingLogin: pending
            )
            context.pendingMultiAccounts = []
            context.pendingMultiAccountLogin = nil
            await finishAuthenticatedSession(httpLogin: resolved, fgwLogin: fgwLogin, preferences: preferences)
        } catch {
            context.authFeedback = "切换账号失败：\(error.localizedDescription)"
            context.showToast(context.authFeedback, isError: true)
        }
    }

    func fetchLoginQRCode() async {
        do {
            let resp = try await context.sdk.httpClient.fetchThirdPartyLoginQRCode()
            context.qrCodeURL = resp.url
            context.authFeedback = resp.isSuccess ? "二维码已刷新，请使用野狐移动端扫码" : "获取二维码失败：\(FoxRoomErrorFormatter.describe(Int32(resp.result), domain: .auth))"
            context.notify(.auth)
        } catch {
            context.authFeedback = "获取二维码失败：\(error.localizedDescription)"
            context.notify(.auth)
        }
    }

    func disconnectSession() async {
        guard !context.isLoggingIn, !isDisconnecting else { return }
        sessionRevision &+= 1
        await endSession()
        context.authFeedback = "已退出登录"
        context.showToast("已断开野狐会话")
        context.notify(.auth)
    }

    private func endSession() async {
        isDisconnecting = true
        let observing = globalPushTask != nil
        globalPushTask?.cancel()
        globalPushTask = nil
        userInitiatedDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnectingFGW = false
        reconnectAttempt = 0
        reconnectStatusText = ""
        heartbeatTask?.cancel()
        heartbeatTask = nil
        spectate.invalidateRoomRequests()
        archive.endOnlineSession()
        await community.unsubscribeLobbyOnlineUsers()
        await play.unsubscribeChallengeList()
        await play.tearDownLiveSession()
        await context.sdk.pcChat.disconnect(sendLogout: true)
        await context.sdk.legacyTransit.disconnect()
        await context.sdk.sessionClient.disconnect()
        context.fgwStatus = nil
        context.currentLogin = nil
        context.pendingMultiAccounts = []
        context.pendingMultiAccountLogin = nil
        context.qrCodeURL = nil
        lastSessionRenewedAt = nil
        play.endOnlineSession()
        spectate.endOnlineSession()
        community.endOnlineSession()
        account.endOnlineSession()
        rooms.endOnlineSession()
        reviewQueue.reloadForCurrentAccount(autoStart: false)
        mistakeDrills.reloadForCurrentAccount()
        context.refreshedTokenOverride = nil
        if observing { startObservers() }
        isDisconnecting = false
        context.notify(.auth, .liveGame, .chat, .diagnostics, .community, .archive, .accountInbox, .rooms)
    }

    private func handleLoginOutcome(_ outcome: YehuLoginOutcome, preferences: LoginPreferences?) async {
        switch outcome {
        case .authenticated(let httpLogin, let fgwLogin):
            await finishAuthenticatedSession(httpLogin: httpLogin, fgwLogin: fgwLogin, preferences: preferences)
        case .requiresAccountSelection(let accounts, let pending):
            context.pendingMultiAccounts = accounts
            context.pendingMultiAccountLogin = pending
            context.authFeedback = "检测到 \(accounts.count) 个关联野狐账号，请选择要登录的账号"
            context.notify(.auth)
        @unknown default:
            break
        }
    }

    private func finishAuthenticatedSession(httpLogin: LoginResponse, fgwLogin: FGWLoginResponse, preferences: LoginPreferences?) async {
        userInitiatedDisconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnectingFGW = false
        reconnectAttempt = 0
        reconnectStatusText = ""

        context.currentLogin = httpLogin
        context.refreshedTokenOverride = nil
        context.fgwStatus = await context.sdk.sessionClient.currentStatus()
        context.authFeedback = "已登录野狐围棋"

        loginRevision &+= 1
        context.appendLog("FGW 登录成功 uid=\(context.myUID) serverID=\(fgwLogin.fgwServerID)")
        context.showToast("欢迎回来，\(context.myNickname)")
        saveLogin(uid: context.myUID, nickname: httpLogin.username ?? "", token: httpLogin.resolvedSessionToken, preferences: preferences)
        startSessionMaintenanceLoop()
        reviewQueue.reloadForCurrentAccount(autoStart: true)
        mistakeDrills.reloadForCurrentAccount()
        archive.refreshHumanSLRankTrend()
        await play.attachLiveGameSession()
        context.notify(.auth, .liveGame, .diagnostics, .archive)

        // Warm up post-login live data in background
        Task {
            await postLoginSync()
        }
    }

    private func postLoginSync(isReconnect: Bool = false) async {
        let revision = sessionRevision
        guard context.isConnectedFGW, !isDisconnecting else { return }
        let lock = try? await context.sdk.matchmaking.queryActiveGameLock()
        guard revision == sessionRevision, context.isConnectedFGW else { return }
        if let roomKey = lock?.activeRoomKey {
            play.pendingActiveGameLock = roomKey
            if isReconnect && context.autoRejoinOnReconnect {
                context.appendLog("断线重连后检测到进行中的对局 roomID=\(roomKey.roomID)，正在自动拉回房间")
                context.showToast("已检测到进行中的对局 #\(roomKey.roomID)，正在自动返回房间…")
                await play.reconnectPendingGameLock()
            } else {
                context.appendLog("检测到进行中的对局 roomID=\(roomKey.roomID)，等待用户确认重连")
                context.showToast("检测到未完成对局 #\(roomKey.roomID)，可在大厅顶部横幅一键重连返回房间")
                context.notify(.liveGame)
            }
        }

        _ = try? await context.sdk.social.reportOnlineState(.online)
        guard revision == sessionRevision, context.isConnectedFGW else { return }

        // Synchronize the 3 live pillars of the unified Go Hall in parallel:
        // 1. 当前对局 (live broadcast rooms + match field counts)
        // 2. 大厅在线人员 (lobby online users subscription + 25s heartbeat)
        // 3. 大厅聊天界面 (PC Chat room 0 public hall + follow/private chat unreads)
        async let roomsTask: Void = spectate.loadBroadcastRooms(filter: spectate.broadcastFilter)
        async let lobbyUsersTask: Void = community.subscribeLobbyOnlineUsers(lobbyID: 1)
        async let lobbyChatTask: Void = spectate.connectLobbyChatIfNeeded()
        async let fieldsTask: Void = play.refreshFieldOnlineCountsIfNeeded()
        async let followsTask: Void = community.refreshFollowListIfNeeded()
        _ = await (roomsTask, lobbyUsersTask, lobbyChatTask, fieldsTask, followsTask)
    }

    /// Periodically refreshes UI RTT status from `FGWSessionClient` (without sending duplicate heartbeats)
    /// and renews the FGW gateway session token via `20001:3` every ~25 minutes.
    private func startSessionMaintenanceLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled, self.context.isConnectedFGW else { break }
                ticks += 1
                self.context.fgwStatus = await self.context.sdk.sessionClient.currentStatus()
                self.context.notify(.auth, .diagnostics)

                // Every ~25 minutes (100 × 15s), silently renew the FGW session token
                if ticks % 100 == 0 {
                    await self.triggerSessionTokenRenewal(silent: true)
                }
            }
        }
    }

    func setAutoReconnectEnabled(_ enabled: Bool) {
        context.autoReconnectEnabled = enabled
        context.savedCredentials.autoReconnectEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        if !enabled {
            reconnectTask?.cancel()
            reconnectTask = nil
            isReconnectingFGW = false
            reconnectStatusText = ""
        }
        context.notify(.auth, .diagnostics, .settings)
    }

    func saveLogin(uid: Int64, nickname: String, token: String?, preferences: LoginPreferences?) {
        remembersCurrentSession = preferences?.remember ?? context.savedCredentials.rememberCredentials
        guard remembersCurrentSession, let token, !token.isEmpty else { return }
        let previous = context.savedCredentials
        if let preferences {
            context.savedCredentials.rememberCredentials = true
            context.savedCredentials.autoLoginOnLaunch = preferences.autoLogin
        }
        if !context.rememberAccount(uid: uid, nickname: nickname, token: token) {
            context.savedCredentials = previous
        }
    }

    private func updateSessionToken(_ token: String) {
        context.refreshedTokenOverride = token
        if remembersCurrentSession, context.savedAccounts.contains(where: { $0.uid == context.myUID }) {
            context.rememberAccount(uid: context.myUID, nickname: context.myNickname, token: token)
        }
    }

    func triggerSessionTokenRenewal(silent: Bool = false) async {
        let revision = sessionRevision
        guard context.isConnectedFGW else {
            if !silent { context.showToast("当前未连接 FGW 网关", isError: true) }
            return
        }
        do {
            let resp = try await context.sdk.sessionClient.updateSession()
            guard revision == sessionRevision, context.isConnectedFGW, !isDisconnecting else { return }
            if resp.isSuccess {
                lastSessionRenewedAt = Date()
                if !resp.sessionTokenBase64.isEmpty {
                    updateSessionToken(resp.sessionTokenBase64)
                }
                context.appendLog("FGW Session Token 续期成功")
                if !silent { context.showToast("FGW 会话 Token 已续期") }
            } else {
                context.appendLog("FGW Session 续期返回 opCode=\(resp.opCode)")
                if !silent { context.showToast("续期失败 (opCode=\(resp.opCode))", isError: true) }
            }
        } catch {
            context.appendLog("FGW Session 续期失败：\(error.localizedDescription)")
            if !silent { context.showToast("续期失败：\(error.localizedDescription)", isError: true) }
        }
        context.notify(.auth, .diagnostics)
    }

    func triggerManualReconnect() async {
        guard !isChangingAccount else { return }
        if context.currentLogin == nil {
            if let uid = Int64(context.savedCredentials.lastUID) { await switchAccount(to: uid) }
            return
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        userInitiatedDisconnect = false
        isReconnectingFGW = true
        reconnectAttempt = 1
        reconnectStatusText = "正在重连 FGW…"
        context.notify(.auth, .diagnostics)

        let ok = await attemptSingleReconnect()
        isReconnectingFGW = false
        if ok {
            reconnectAttempt = 0
            reconnectStatusText = ""
            context.showToast("已恢复 FGW 连接")
        } else {
            reconnectStatusText = "重连失败"
            context.showToast("FGW 重连失败，请检查网络或重新登录", isError: true)
        }
        context.notify(.auth, .liveGame, .diagnostics)
    }

    private func scheduleAutoReconnect(reason: String) {
        guard !userInitiatedDisconnect, context.autoReconnectEnabled else { return }
        guard !context.isLoggingIn, context.myUID > 0 else { return }
        guard reconnectTask == nil else { return }

        let delays: [UInt64] = [1, 2, 4, 8, 15]
        isReconnectingFGW = true
        reconnectAttempt = 0
        reconnectStatusText = "断线重连准备中…"
        context.notify(.auth, .diagnostics)

        reconnectTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.reconnectTask = nil
                }
            }
            for (idx, sec) in delays.enumerated() {
                guard let self, !Task.isCancelled, !self.userInitiatedDisconnect else { return }
                self.reconnectAttempt = idx + 1
                self.reconnectStatusText = "重连中 (\(idx + 1)/\(delays.count))…"
                self.context.appendLog("将在 \(sec)s 后执行第 \(idx + 1)/\(delays.count) 次 FGW 退避重连（原断开：\(reason)）")
                self.context.notify(.auth, .diagnostics)

                try? await Task.sleep(nanoseconds: sec * 1_000_000_000)
                guard !Task.isCancelled, !self.userInitiatedDisconnect, !self.context.isConnectedFGW else {
                    self.isReconnectingFGW = false
                    self.reconnectStatusText = ""
                    self.context.notify(.auth, .diagnostics)
                    return
                }

                if await self.attemptSingleReconnect() {
                    self.isReconnectingFGW = false
                    self.reconnectAttempt = 0
                    self.reconnectStatusText = ""
                    self.context.showToast("已自动恢复 FGW 连接")
                    self.context.notify(.auth, .liveGame, .diagnostics)
                    return
                }
            }
            guard let self else { return }
            self.isReconnectingFGW = false
            self.reconnectStatusText = "自动重连失败"
            self.context.appendLog("已达最大自动重连次数 (\(delays.count))，停止重试")
            self.context.showToast("网络已断开，自动重连失败，可前往诊断台或重新登录", isError: true)
            self.context.notify(.auth, .diagnostics)
        }
    }

    private func attemptSingleReconnect() async -> Bool {
        // 1. Try fast in-place FGW reconnect with saved login params
        if let loginResp = try? await context.sdk.sessionClient.reconnect(timeoutSeconds: 6.0) {
            context.fgwStatus = await context.sdk.sessionClient.currentStatus()
            context.appendLog("FGW 快速重连成功 svrID=\(loginResp.fgwServerID) handle=\(loginResp.fgwHandle)")
            startSessionMaintenanceLoop()
            await play.attachLiveGameSession()
            Task { await postLoginSync(isReconnect: true) }
            return true
        }

        // 2. Fallback: HTTP AutoLogin token refresh + FGW connect
        let uid = context.myUID > 0 ? context.myUID : (Int64(context.savedCredentials.lastUID) ?? 0)
        let token = context.myToken
        if uid > 0, !token.isEmpty {
            if let renewed = try? await context.sdk.auth.refreshSessionToken(uid: uid, currentToken: token),
               let loginResp = try? await context.sdk.sessionClient.reconnect(sessionTokenOverride: renewed, timeoutSeconds: 6.0) {
                context.fgwStatus = await context.sdk.sessionClient.currentStatus()
                updateSessionToken(renewed)
                context.appendLog("已通过 HTTP 刷新 Token 并恢复 FGW 连接 svrID=\(loginResp.fgwServerID)")
                startSessionMaintenanceLoop()
                await play.attachLiveGameSession()
                Task { await postLoginSync(isReconnect: true) }
                return true
            }
        }
        return false
    }

    // MARK: - Global FGW Push Observer

    private func startGlobalPushObserver() {
        globalPushTask?.cancel()
        let stream = context.sdk.sessionClient.subscribePushEvents()
        globalPushTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                self.handleGlobalPushEvent(event)
            }
        }
    }

    func handleGlobalPushEvent(_ event: FGWPushEvent) {
        switch event {
        case .autoInviteConfirm, .autoInviteTimeout, .autoInviteCancelled, .invitePlayerCancelled,
             .invitePlayerResult, .gameRuleConfirm, .autoInviteMakeRule, .clientTypeChanged, .undoExecuted,
             .opponentOffline, .opponentReconnect, .calculateAnswer, .drawAnswer, .admitWinAnswer,
             .continueGameResult, .roomDestroyed, .roomReadyTimeout, .challengeEvent, .enterRoom,
             .gameRoomOpError:
            play.handlePush(event)
        case .broadcastRoomClosed, .broadcastReset, .broadcastClearCache, .liveComment, .liveWinRate,
             .supportPush, .votePush, .magicEmoji, .championPresent, .championScoreChange, .redPacket,
             .roomChatMessage, .chatRoomSystemNotify, .chatRoomClosed, .chatRoomAnnouncement,
             .roomUserListChunk, .roomUserCount, .userEnterRoom, .userExitRoom, .roomUserInfoChange:
            spectate.handlePush(event)
        case .lobbyUserListChunk, .lobbyUserCount, .userEnterLobby, .userExitLobby, .lobbyUserInfoChange,
             .privateChatMessage:
            community.handlePush(event)
        case .gameMoneyChange, .userInfoUpdate, .taskAwardCount, .taskOnlineStatus, .taskAwardNotify,
             .roomVoteRebate, .systemNoticePush, .registerAwardMoney, .flyCutterRoomScore,
             .enterFlyCutterRoomSfx, .roomChampionScore, .lobbyBroadcast:
            account.handlePush(event)
        case .kickOut(let kick):
            userInitiatedDisconnect = true
            reconnectTask?.cancel()
            reconnectTask = nil
            isReconnectingFGW = false
            reconnectStatusText = ""
            context.fgwStatus = nil
            play.isAutoMatching = false
            context.showToast("账号在别处登录或被移出：\(kick.reasonPhrase)", isError: true)
            context.appendLog("KickOut: \(kick.reasonPhrase)")
            context.notify(.auth, .liveGame, .diagnostics)

        case .disconnected(let reason):
            context.fgwStatus = nil
            play.isAutoMatching = false
            context.appendLog("连接断开：\(reason)")
            context.notify(.auth, .liveGame, .diagnostics)
            scheduleAutoReconnect(reason: reason)

        default:
            break
        }
    }

    func refreshSessionToken() async {
        let revision = sessionRevision
        guard context.myUID > 0, !context.myToken.isEmpty else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.httpClient.updateToken(uid: context.myUID, token: context.myToken)
            guard revision == sessionRevision, context.isConnectedFGW, !isDisconnecting else { return }
            if resp.result == 0, let newToken = resp.token, !newToken.isEmpty {
                updateSessionToken(newToken)
                lastSessionRenewedAt = Date()
                context.showToast("已刷新野狐会话令牌")
                context.notify(.auth, .accountInbox)
            } else {
                context.showToast(resp.resultDesc ?? "刷新令牌失败：\(FoxRoomErrorFormatter.describe(Int32(resp.result), domain: .auth))", isError: true)
            }
        } catch {
            context.showToast("刷新会话令牌失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Transfer and export
    func sendCurrentPlayBoardToArchive() {
        let sgf = play.currentPlayStageSGF()
        let raw = sgf.serialize()
        let title = "\(sgf.blackPlayer) vs \(sgf.whitePlayer)（共 \(sgf.moves.count) 手）"
        _ = rooms.openReviewRoom(rawSGF: raw, sourceTitle: title, forceNewTab: true)
        context.onRequestSwitchWorkspace?(.archive)
        context.showToast("已将当前棋局转入复盘房间")
    }

    func openCompletedQueueItemInArchive(id: UUID) {
        guard let item = reviewQueue.items.first(where: { $0.id == id }) else { return }
        let sgfText = item.annotatedSGF ?? item.rawSGF
        mistakeDrills.exitDrillMode(notify: false)
        _ = rooms.openReviewRoom(rawSGF: sgfText, sourceTitle: item.title, forceNewTab: true)
        context.onRequestSwitchWorkspace?(.archive)
    }

    @discardableResult
    func extractMistakeCardsFromActiveArchive() -> Int {
        guard let sgf = archive.activeSGF, let pos = archive.archivePosition else { return 0 }
        var mainline: [Int: MoveStepAnalysis] = [:]
        for (k, v) in archive.archiveMoveAnalyses where k.hasPrefix("main-") {
            mainline[v.turnNumber] = v
        }
        let gameKey = archive.selectedChessBook?.chessID ?? "archive-\(sgf.moves.count)-\(sgf.blackPlayer)-\(sgf.whitePlayer)"
        let title = archive.selectedChessBook?.title.isEmpty == false
            ? (archive.selectedChessBook?.title ?? "本地棋谱")
            : "\(sgf.blackPlayer.isEmpty ? "黑" : sgf.blackPlayer) vs \(sgf.whitePlayer.isEmpty ? "白" : sgf.whitePlayer)"
        let added = mistakeDrills.importFromReview(
            sgf: sgf,
            gameKey: gameKey,
            gameTitle: title,
            position: pos,
            mainlineAnalyses: mainline
        )
        if added > 0 {
            context.showToast("已收录 \(added) 道个人错题至 FSRS 错题训练库")
        } else {
            context.showToast("当前棋谱暂无新增恶手（或均已收录在错题库中）")
        }
        return added
    }

    func exportArchiveSGF(to url: URL) throws {
        let raw: String
        if let sgf = archive.activeSGF {
            raw = archive.activeRawSGF.isEmpty ? sgf.serialize() : archive.activeRawSGF
        } else {
            raw = play.currentPlayStageSGF().serialize()
        }
        try raw.write(to: url, atomically: true, encoding: .utf8)
        context.showToast("棋谱已保存至 \(url.lastPathComponent)")
    }

    /// Exports the current Archive SGF (or Play board if no archive SGF is open) annotated with
    /// KataGo winrates, move grades, full-game summary report, and AI variation branches.
    func exportAnnotatedArchiveSGF(to url: URL, includeVariations: Bool = true) throws {
        let raw: String
        if let sgf = archive.activeSGF {
            var mainlineMap: [Int: MoveStepAnalysis] = [:]
            for (k, v) in archive.archiveMoveAnalyses where k.hasPrefix("main-") {
                mainlineMap[v.turnNumber] = v
            }
            let summary = GameReviewSummary.build(from: mainlineMap, boardSize: sgf.boardSize, preferLocal: true)
            raw = sgf.serializeAnnotated(
                analyses: mainlineMap,
                summary: summary.evaluatedTurnCount > 0 ? summary : nil,
                includeVariations: includeVariations,
                preferLocal: true
            )
        } else {
            let sgf = play.currentPlayStageSGF()
            let summary = GameReviewSummary.build(from: play.playMoveAnalyses, boardSize: sgf.boardSize, preferLocal: true)
            raw = sgf.serializeAnnotated(
                analyses: play.playMoveAnalyses,
                summary: summary.evaluatedTurnCount > 0 ? summary : nil,
                includeVariations: includeVariations,
                preferLocal: true
            )
        }
        try raw.write(to: url, atomically: true, encoding: .utf8)
        context.showToast("带 AI 评注的复盘棋谱已导出：\(url.lastPathComponent)")
    }
}
