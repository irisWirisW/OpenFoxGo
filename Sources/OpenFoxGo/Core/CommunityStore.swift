import AppKit
import YehuGoKit

@MainActor
final class CommunityStore {
    let context: AppContext
    private(set) var sessionGeneration: UInt64 = 0
    var lastFollowListLoadedAt: Date?
    var isFollowListStale: Bool {
        guard let last = lastFollowListLoadedAt else { return true }
        return Date().timeIntervalSince(last) >= 120
    }
    // MARK: - Community (Rankings, Profiles, Friends, Private Chat, News)
    var leaderboard: [MonthlyRankPlayer] = []
    var isLoadingLeaderboard: Bool = false
    var inspectedProfile: PlayerProfile?
    var inspectedHistoryMatches: [HistoryMatchSummary] = []
    var inspectedIsBlacklisted: Bool = false
    var isLoadingProfile: Bool = false

    var followList: [FollowPlayerInfo] = []
    var recentChatPeers: [PrivateChatPeerInfo] = []
    var selectedChatPeer: FollowPlayerInfo?
    var privateMessages: [Int64: [PrivateChatMessage]] = [:]
    var privateUnreadCounts: [Int64: Int32] = [:]
    var totalUnreadPrivateCount: Int { Int(privateUnreadCounts.values.reduce(0, +)) }
    var blockedUsers: [BlockedUserRecord] {
        get { context.savedCredentials.blockedUsers }
        set {
            context.savedCredentials.blockedUsers = newValue
            context.savePreferences(context.savedCredentials)
        }
    }

    func isBlocked(uid: Int64) -> Bool {
        blockedUsers.contains(where: { $0.uid == uid })
    }

    // MARK: - Lobby Online Users (`SVR_TYPE_LOBBY_USER_LIST_SVR = 20046`)
    var lobbyOnlineUsers: [LobbyPlayerEntry] = []
    var lobbyOnlineTotalCount: Int32 = 0
    var isLoadingLobbyUsers: Bool = false
    var lobbyUserListSubscribed: Bool = false
    private var lobbyUserHeartbeatTask: Task<Void, Never>?

    /// Unified list combining followed players and recent private-chat peers (deduplicated by UID).
    var mergedChatPeers: [FollowPlayerInfo] {
        var result = followList
        var seen = Set(followList.map(\.uid))
        for peer in recentChatPeers where peer.uid > 0 && !seen.contains(peer.uid) {
            seen.insert(peer.uid)
            result.append(peer.toFollowPlayerInfo())
        }
        return result
    }

    var newsItems: [NewsItem] = []
    var isLoadingNews: Bool = false

    // MARK: - Home Page & Live Previews (`SVR_TYPE_HomePageSvr = 20083`)
    var homeBanners: [HomePageBannerItem] = []
    var livePreviewItems: [LivePreviewItem] = []
    var isLoadingLivePreviews: Bool = false

    init(context: AppContext) {
        self.context = context
    }

    deinit {
        lobbyUserHeartbeatTask?.cancel()
    }

    func endOnlineSession() {
        sessionGeneration &+= 1
        inspectedProfile = nil
        inspectedHistoryMatches = []
        inspectedIsBlacklisted = false
        isLoadingProfile = false
        selectedChatPeer = nil
        privateMessages.removeAll()
        privateUnreadCounts.removeAll()
        isLoadingLivePreviews = false
        lastFollowListLoadedAt = nil
        homeBanners = []
        livePreviewItems = []
        followList = []
        recentChatPeers = []
        lobbyUserHeartbeatTask?.cancel()
        lobbyUserHeartbeatTask = nil
        lobbyOnlineUsers = []
        lobbyOnlineTotalCount = 0
        lobbyUserListSubscribed = false
        isLoadingLobbyUsers = false
    }

    func handlePush(_ event: FGWPushEvent) {
        switch event {
        case .lobbyUserListChunk(let chunk):
            guard chunk.result == 0 else { return }
            if chunk.totalUserCount > 0 {
                lobbyOnlineTotalCount = chunk.totalUserCount
            }
            var indexByUID: [Int64: Int] = [:]
            indexByUID.reserveCapacity(lobbyOnlineUsers.count)
            for (idx, existing) in lobbyOnlineUsers.enumerated() {
                indexByUID[existing.uid] = idx
            }
            for user in chunk.users where user.uid > 0 {
                if let idx = indexByUID[user.uid] {
                    lobbyOnlineUsers[idx] = lobbyOnlineUsers[idx].merged(with: user)
                } else if lobbyOnlineUsers.count < 600 {
                    indexByUID[user.uid] = lobbyOnlineUsers.count
                    lobbyOnlineUsers.append(user)
                }
            }
            context.notify(.community)

        case .lobbyUserCount(let info):
            lobbyOnlineTotalCount = info.totalUserCount
            context.notify(.community)

        case .userEnterLobby(let info):
            lobbyOnlineTotalCount = info.totalUserCount
            if let user = info.user, user.uid > 0 {
                if let idx = lobbyOnlineUsers.firstIndex(where: { $0.uid == user.uid }) {
                    lobbyOnlineUsers[idx] = lobbyOnlineUsers[idx].merged(with: user)
                } else {
                    lobbyOnlineUsers.insert(user, at: 0)
                    if lobbyOnlineUsers.count > 600 { lobbyOnlineUsers.removeLast() }
                }
            }
            context.notify(.community)

        case .userExitLobby(let info):
            lobbyOnlineTotalCount = info.totalUserCount
            if info.uid > 0 {
                lobbyOnlineUsers.removeAll { $0.uid == info.uid }
            }
            context.notify(.community)

        case .lobbyUserInfoChange(let info):
            lobbyOnlineTotalCount = info.totalUserCount
            for user in info.users where user.uid > 0 {
                if let idx = lobbyOnlineUsers.firstIndex(where: { $0.uid == user.uid }) {
                    lobbyOnlineUsers[idx] = lobbyOnlineUsers[idx].merged(with: user)
                }
            }
            context.notify(.community)

        case .privateChatMessage(let msg):
            guard context.isConnectedFGW, context.myUID > 0,
                  msg.receiverUID == 0 || msg.receiverUID == context.myUID || msg.senderUID == context.myUID else { return }
            let peerID = msg.senderUID == context.myUID ? msg.receiverUID : msg.senderUID
            var list = privateMessages[peerID, default: []]
            list.append(msg)
            privateMessages[peerID] = list
            if selectedChatPeer?.uid != peerID && msg.senderUID != context.myUID {
                privateUnreadCounts[peerID, default: 0] += 1
            }
            let senderName = mergedChatPeers.first(where: { $0.uid == peerID })?.nickname ?? "棋友 \(peerID)"
            context.showToast("收到来自 \(senderName) 的私信")
            if msg.senderUID != context.myUID {
                context.notifications.deliver(
                    kind: .privateMessage,
                    title: "私信 · \(senderName)",
                    body: msg.content,
                    identifier: "pm.\(peerID)",
                    userInfo: ["uid": "\(peerID)"]
                )
            }
            context.onRefreshDockBadge?()
            context.notify(.community)
        default:
            break
        }
    }

    // MARK: - Community (Leaderboard, Profiles, Friends, Private Chat, News)

    func loadLeaderboard() async {
        let generation = sessionGeneration
        isLoadingLeaderboard = true
        context.notify(.community)
        defer {
            isLoadingLeaderboard = false
            context.notify(.community)
        }
        do {
            leaderboard = try await context.sdk.httpClient.fetchMonthlyLeaderboard()
            if generation == sessionGeneration, inspectedProfile == nil, let top = leaderboard.first {
                await lookupPlayerProfile(uid: top.uid)
            }
        } catch {
            context.showToast("加载月榜失败：\(error.localizedDescription)", isError: true)
        }
    }

    func lookupPlayerProfile(uid: Int64) async {
        await lookupPlayerProfile(errorText: nil) {
            try await context.sdk.httpClient.fetchPlayerProfile(uid: uid)
        }
    }

    func lookupPlayerProfile(nickname: String) async {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let numericUID = Int64(trimmed) {
            await lookupPlayerProfile(uid: numericUID)
            return
        }
        await lookupPlayerProfile(errorText: "未找到棋手「\(trimmed)」") {
            try await context.sdk.httpClient.fetchPlayerProfile(nickname: trimmed)
        }
    }

    private func lookupPlayerProfile(errorText: String?, fetch: @MainActor () async throws -> PlayerProfile) async {
        let generation = sessionGeneration
        isLoadingProfile = true
        inspectedHistoryMatches = []
        inspectedIsBlacklisted = false
        context.notify(.community)
        defer {
            if generation == sessionGeneration {
                isLoadingProfile = false
                context.notify(.community)
            }
        }
        do {
            let profile = try await fetch()
            guard generation == sessionGeneration else { return }
            inspectedProfile = profile
            if context.isConnectedFGW, context.myUID > 0, profile.uid > 0, profile.uid != context.myUID {
                async let hist = try? context.sdk.social.fetchHistoryGameRecords(whiteUID: context.myUID, blackUID: profile.uid)
                async let blk = try? context.sdk.social.checkBlacklist(uid: context.myUID, targetUID: profile.uid)
                let (history, blacklist) = await (hist, blk)
                guard generation == sessionGeneration, inspectedProfile?.uid == profile.uid else { return }
                if let history { inspectedHistoryMatches = history.matches }
                if let blacklist { inspectedIsBlacklisted = blacklist.isBlacklisted }
            }
        } catch {
            guard generation == sessionGeneration else { return }
            context.showToast(errorText ?? "查询棋手资料失败：\(error.localizedDescription)", isError: true)
        }
    }

    func loadNews() async {
        isLoadingNews = true
        context.notify(.community)
        defer {
            isLoadingNews = false
            context.notify(.community)
        }
        do {
            newsItems = try await context.sdk.httpClient.fetchNews(page: 1, count: 25)
        } catch {
            context.showToast("加载围棋资讯失败：\(error.localizedDescription)", isError: true)
        }
    }

    func refreshFollowList() async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        let uid = context.myUID
        async let followTask = try? context.sdk.social.fetchFollowList(uid: uid)
        async let chatUsersTask = try? context.sdk.social.fetchPrivateChatUsers(maxCount: 30)
        async let unreadsTask = try? context.sdk.social.fetchPrivateChatUnreadCounts()

        let (resp, peers, unreads) = await (followTask, chatUsersTask, unreadsTask)
        guard generation == sessionGeneration, uid == context.myUID, context.isConnectedFGW else { return }
        if let resp {
            followList = resp.players
        }
        if let peers {
            recentChatPeers = peers
            for peer in peers where peer.unreadCount > 0 {
                privateUnreadCounts[peer.uid] = peer.unreadCount
            }
        }
        if let unreads {
            var map = privateUnreadCounts
            for u in unreads { map[u.uid] = u.unreadCount }
            privateUnreadCounts = map
        }
        lastFollowListLoadedAt = Date()
        context.notify(.community)
    }

    func refreshFollowListIfNeeded() async {
        guard context.isConnectedFGW, isFollowListStale else { return }
        await refreshFollowList()
    }

    func subscribeLobbyOnlineUsers(lobbyID: Int32 = 1) async {
        let generation = sessionGeneration
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        isLoadingLobbyUsers = true
        context.notify(.community)
        defer {
            if generation == sessionGeneration {
                isLoadingLobbyUsers = false
                context.notify(.community)
            }
        }
        do {
            let resp = try await context.sdk.social.subscribeLobbyUsers(lobbyID: lobbyID)
            guard generation == sessionGeneration else { return }
            lobbyOnlineUsers = resp.users
            lobbyOnlineTotalCount = resp.totalUserCount > 0 ? resp.totalUserCount : Int32(resp.users.count)
            lobbyUserListSubscribed = true
            startLobbyUserListHeartbeat(lobbyID: lobbyID)
            context.appendLog("大厅在线人员已订阅：显示 \(resp.users.count) 人 / 总在线 \(lobbyOnlineTotalCount) 人")
        } catch {
            context.showToast("加载大厅在线人员失败：\(error.localizedDescription)", isError: true)
            context.appendLog("大厅在线人员订阅失败：\(error.localizedDescription)")
        }
    }

    func unsubscribeLobbyOnlineUsers(lobbyID: Int32 = 1) async {
        lobbyUserHeartbeatTask?.cancel()
        lobbyUserHeartbeatTask = nil
        lobbyUserListSubscribed = false
        guard context.isConnectedFGW else { return }
        _ = try? await context.sdk.social.unsubscribeLobbyUsers(lobbyID: lobbyID)
    }

    private func startLobbyUserListHeartbeat(lobbyID: Int32) {
        lobbyUserHeartbeatTask?.cancel()
        lobbyUserHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard let self, !Task.isCancelled, self.context.isConnectedFGW, self.lobbyUserListSubscribed else { break }
                _ = try? await self.context.sdk.social.sendLobbyUserListHeartbeat(lobbyID: lobbyID)
            }
        }
    }

    func startPrivateChat(withLobbyUser user: LobbyPlayerEntry) async {
        guard context.isConnectedFGW else { return }
        let peer = FollowPlayerInfo(
            uid: user.uid,
            nickname: user.displayName,
            grade: user.grade,
            state: .online
        )
        if !recentChatPeers.contains(where: { $0.uid == user.uid }) && !followList.contains(where: { $0.uid == user.uid }) {
            recentChatPeers.insert(
                PrivateChatPeerInfo(uid: user.uid, nickname: user.displayName, country: user.country, grade: user.grade, unreadCount: 0),
                at: 0
            )
        }
        await openPrivateChat(with: peer)
    }

    func toggleBlacklist(targetUID: Int64) async {
        let generation = sessionGeneration
        guard context.isConnectedFGW, context.myUID > 0, targetUID > 0 else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            if inspectedIsBlacklisted {
                let code = try await context.sdk.social.removeBlacklist(uid: context.myUID, targetUID: targetUID)
                guard generation == sessionGeneration else { return }
                if code == 0 {
                    inspectedIsBlacklisted = false
                    var list = blockedUsers
                    list.removeAll { $0.uid == targetUID }
                    blockedUsers = list
                    context.showToast("已将 UID \(targetUID) 移出黑名单")
                } else {
                    context.showToast("移出黑名单失败：\(FoxRoomErrorFormatter.describe(code, domain: .friendsAndClub))", isError: true)
                }
            } else {
                let code = try await context.sdk.social.addBlacklist(uid: context.myUID, targetUID: targetUID)
                guard generation == sessionGeneration else { return }
                if code == 0 {
                    inspectedIsBlacklisted = true
                    var list = blockedUsers
                    if !list.contains(where: { $0.uid == targetUID }) {
                        let nick = inspectedProfile?.uid == targetUID ? (inspectedProfile?.nickname ?? "") : (lobbyOnlineUsers.first(where: { $0.uid == targetUID })?.displayName ?? "")
                        list.insert(BlockedUserRecord(uid: targetUID, nickname: nick), at: 0)
                        blockedUsers = list
                    }
                    context.showToast("已将 UID \(targetUID) 加入黑名单")
                } else {
                    context.showToast("拉黑失败：\(FoxRoomErrorFormatter.describe(code, domain: .friendsAndClub))", isError: true)
                }
            }
        } catch {
            context.showToast("黑名单操作失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.community)
    }

    func blockUser(uid targetUID: Int64, nickname: String = "") async {
        let generation = sessionGeneration
        guard context.isConnectedFGW, context.myUID > 0, targetUID > 0 else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let code = try await context.sdk.social.addBlacklist(uid: context.myUID, targetUID: targetUID)
            guard generation == sessionGeneration else { return }
            if code == 0 {
                if inspectedProfile?.uid == targetUID { inspectedIsBlacklisted = true }
                var list = blockedUsers
                list.removeAll { $0.uid == targetUID }
                let resolvedNick = nickname.isEmpty
                    ? (lobbyOnlineUsers.first(where: { $0.uid == targetUID })?.displayName ?? "")
                    : nickname
                list.insert(BlockedUserRecord(uid: targetUID, nickname: resolvedNick), at: 0)
                blockedUsers = list
                context.showToast("已将 \(resolvedNick.isEmpty ? "UID \(targetUID)" : resolvedNick) 加入黑名单")
            } else {
                context.showToast("拉黑失败：\(FoxRoomErrorFormatter.describe(code, domain: .friendsAndClub))", isError: true)
            }
        } catch {
            context.showToast("黑名单操作失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.community)
    }

    func unblockUser(uid targetUID: Int64) async {
        let generation = sessionGeneration
        guard context.isConnectedFGW, context.myUID > 0, targetUID > 0 else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let code = try await context.sdk.social.removeBlacklist(uid: context.myUID, targetUID: targetUID)
            guard generation == sessionGeneration else { return }
            if code == 0 {
                if inspectedProfile?.uid == targetUID { inspectedIsBlacklisted = false }
                var list = blockedUsers
                list.removeAll { $0.uid == targetUID }
                blockedUsers = list
                context.showToast("已将 UID \(targetUID) 移出黑名单")
            } else {
                context.showToast("移出黑名单失败：\(FoxRoomErrorFormatter.describe(code, domain: .friendsAndClub))", isError: true)
            }
        } catch {
            context.showToast("移出黑名单失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.community)
    }

    func deletePrivateConversation(targetUID: Int64) async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        do {
            let code = try await context.sdk.social.deletePrivateChat(targetUID: targetUID)
            guard generation == sessionGeneration else { return }
            if code == 0 {
                privateMessages.removeValue(forKey: targetUID)
                privateUnreadCounts.removeValue(forKey: targetUID)
                recentChatPeers.removeAll { $0.uid == targetUID }
                if selectedChatPeer?.uid == targetUID {
                    selectedChatPeer = nil
                }
                context.showToast("已删除与 UID \(targetUID) 的私聊会话")
            } else {
                context.showToast("删除会话失败：\(FoxRoomErrorFormatter.describe(code, domain: .privateChat))", isError: true)
            }
        } catch {
            context.showToast("删除会话失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.community)
    }

    func followPlayer(targetUID: Int64) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let code = try await context.sdk.social.addFollow(uid: context.myUID, targetUID: targetUID)
            context.showToast(code == 0 ? "已关注棋友 \(targetUID)" : "关注失败：\(FoxRoomErrorFormatter.describe(code, domain: .friendsAndClub))", isError: code != 0)
            await refreshFollowList()
        } catch {
            context.showToast("关注失败：\(error.localizedDescription)", isError: true)
        }
    }

    func openPrivateChat(with peer: FollowPlayerInfo) async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        selectedChatPeer = peer
        privateUnreadCounts[peer.uid] = 0
        context.onRefreshDockBadge?()
        context.notify(.community)
        let history = try? await context.sdk.social.fetchPrivateChatHistory(targetUID: peer.uid, limit: 40)
        guard generation == sessionGeneration, selectedChatPeer?.uid == peer.uid, context.isConnectedFGW else { return }
        if let history {
            privateMessages[peer.uid] = history
        }
        let maxChatID = history?.map(\.chatID).max() ?? 0
        try? await context.sdk.social.markPrivateChatRead(targetUID: peer.uid, maxChatID: maxChatID)
        context.notify(.community)
    }

    func sendPrivateMessage(to targetUID: Int64, content: String) async {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard context.isConnectedFGW, !trimmed.isEmpty else { return }
        let generation = sessionGeneration
        do {
            let resp = try await context.sdk.social.sendPrivateChat(targetUID: targetUID, content: trimmed)
            guard generation == sessionGeneration else { return }
            if resp.errCode == 0 {
                let msg = resp.chatInfo ?? PrivateChatMessage(
                    chatID: resp.chatID,
                    senderUID: context.myUID,
                    receiverUID: targetUID,
                    content: trimmed,
                    timestamp: Int64(Date().timeIntervalSince1970)
                )
                privateMessages[targetUID, default: []].append(msg)
                context.notify(.community)
            } else {
                context.showToast(resp.errDesc.isEmpty ? "私信发送失败：\(FoxRoomErrorFormatter.describe(resp.errCode, domain: .privateChat))" : resp.errDesc, isError: true)
            }
        } catch {
            context.showToast("私信发送失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Home Page Live Previews & Filtered Banners (`HomePageSvr = 20083`)

    static func visibleBanners(_ banners: [HomePageBannerItem]) -> [HomePageBannerItem] {
        banners.filter { item in
            switch item.bannerType {
            case .aiVs, .exerChallenge, .aiCoachShop: false
            default: true
            }
        }
    }

    func loadLivePreviewsAndBanners() async {
        let generation = sessionGeneration
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号以查看直播预告", isError: true)
            return
        }
        isLoadingLivePreviews = true
        context.notify(.community)
        defer {
            if generation == sessionGeneration {
                isLoadingLivePreviews = false
                context.notify(.community)
            }
        }
        async let previewTask = try? context.sdk.homePage.fetchLivePreviews()
        async let bannersTask = try? context.sdk.homePage.fetchBanners()

        let (prev, ban) = await (previewTask, bannersTask)
        guard generation == sessionGeneration else { return }
        if let prev, prev.result == 0 {
            livePreviewItems = prev.flattenedItems
            context.appendLog("直播预告加载完成：\(livePreviewItems.count) 场")
        }
        if let ban, ban.result == 0 {
            homeBanners = Self.visibleBanners(ban.banners)
        }
    }

    func toggleLivePreviewSubscription(_ item: LivePreviewItem) async {
        let generation = sessionGeneration
        guard context.isConnectedFGW, !item.liveKey.isEmpty else { return }
        let targetSubscribe = !item.isSubscribed
        do {
            let resp = targetSubscribe
                ? try await context.sdk.homePage.subscribeLivePreview(liveKey: item.liveKey)
                : try await context.sdk.homePage.unsubscribeLivePreview(liveKey: item.liveKey)
            guard generation == sessionGeneration else { return }
            if resp.result == 0 {
                if let idx = livePreviewItems.firstIndex(where: { $0.liveKey == item.liveKey }) {
                    livePreviewItems[idx].isSubscribed = resp.isSubscribed
                }
                context.showToast(resp.isSubscribed ? "已预约开播提醒：\(item.title)" : "已取消开播提醒：\(item.title)")
            } else {
                context.showToast("预约操作失败：\(FoxRoomErrorFormatter.describe(resp.result))", isError: true)
            }
        } catch {
            context.showToast("预约直播失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.community)
    }

    struct PlayerProfileBundle {
        let uid: Int64
        let fallbackName: String
        let fallbackRank: String
        let isBlackSeat: Bool
        let panel: UserInfoPanelResponse?
        let headToHead: [HistoryMatchSummary]
        let recentGames: [ChessBookSummary]
        let panelError: String?
    }

    func isFollowing(uid: Int64) -> Bool {
        guard uid > 0 else { return false }
        return followList.contains(where: { $0.uid == uid })
    }

    func toggleFollowPlayer(uid: Int64) async -> Bool {
        let generation = sessionGeneration
        guard uid > 0, context.myUID > 0 else { return isFollowing(uid: uid) }
        let currentlyFollowing = isFollowing(uid: uid)
        do {
            if currentlyFollowing {
                _ = try await context.sdk.social.deleteFollow(uid: context.myUID, targetUID: uid)
                guard generation == sessionGeneration else { return false }
                followList.removeAll(where: { $0.uid == uid })
                context.showToast("已取消关注")
            } else {
                _ = try await context.sdk.social.addFollow(uid: context.myUID, targetUID: uid)
                guard generation == sessionGeneration else { return false }
                let resp = try? await context.sdk.social.fetchFollowList(uid: context.myUID)
                guard generation == sessionGeneration else { return false }
                if let resp {
                    followList = resp.players
                }
                context.showToast("已关注该棋手")
            }
            context.notify(.community)
            return !currentlyFollowing
        } catch {
            context.showToast("操作失败：\(error.localizedDescription)", isError: true)
            return currentlyFollowing
        }
    }

    func fetchPlayerProfile(
        uid: Int64,
        fallbackName: String,
        fallbackRank: String,
        opponentUID: Int64,
        isBlackSeat: Bool
    ) async -> PlayerProfileBundle {
        let generation = sessionGeneration
        guard context.myUID > 0, uid > 0 else {
            return PlayerProfileBundle(
                uid: uid,
                fallbackName: fallbackName,
                fallbackRank: fallbackRank,
                isBlackSeat: isBlackSeat,
                panel: nil,
                headToHead: [],
                recentGames: [],
                panelError: "未登录或无有效棋手 UID"
            )
        }

        async let panelResult: (UserInfoPanelResponse?, String?) = {
            do {
                let p = try await context.sdk.social.fetchUserInfoPanel(targetUID: uid, targetName: fallbackName)
                return (p, nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        }()

        let whiteUID = isBlackSeat ? opponentUID : uid
        let blackUID = isBlackSeat ? uid : opponentUID
        async let h2hResult: [HistoryMatchSummary] = {
            guard opponentUID > 0, whiteUID > 0, blackUID > 0 else { return [] }
            return (try? await context.sdk.social.fetchHistoryGameRecords(whiteUID: whiteUID, blackUID: blackUID).matches) ?? []
        }()

        async let gamesResult: [ChessBookSummary] = {
            (try? await context.sdk.httpClient.fetchChessBookList(
                category: .playerGames,
                count: 20,
                srcUID: context.myUID,
                dstUID: uid,
                token: context.myToken
            )) ?? []
        }()

        let (panel, panelErr) = await panelResult
        let h2h = await h2hResult
        let games = await gamesResult
        guard generation == sessionGeneration else {
            return PlayerProfileBundle(uid: 0, fallbackName: "", fallbackRank: "", isBlackSeat: isBlackSeat,
                                       panel: nil, headToHead: [], recentGames: [], panelError: "账号已切换")
        }
        return PlayerProfileBundle(
            uid: uid,
            fallbackName: fallbackName,
            fallbackRank: fallbackRank,
            isBlackSeat: isBlackSeat,
            panel: panel,
            headToHead: h2h,
            recentGames: games,
            panelError: panelErr
        )
    }
}
