import AppKit
import YehuGoKit

@MainActor
final class SpectateStore {
    let context: AppContext
    var latestShareRoomInfo: GetShareRoomInfoResponse?
    var latestSupportBetInfo: SupportBetInfoResponse?
    private var supportKey: BetGameKey?
    private var supportRequest: UUID?
    private var summaryRequest: UUID?
    var isRequestingSupport: Bool { supportRequest != nil }
    private var support: RoomSupportClient
    var latestVoteInfo: VoteInfoResponse?
    var availableMagicEmojis: [MagicEmojiItem] = []
    var availableBoardSkins: [GoSkinInfo] = []
    var championGifts: [ChampionGiftItem] = []
    var championTopList: ChampionGameTopListResponse?
    var broadcastFilter: BroadcastRoomFilterType = .homeAll
    var broadcastRooms: [LiveRoomBrief] = []
    var lastBroadcastRoomsLoadedAt: Date?
    var isBroadcastRoomsStale: Bool {
        if broadcastRooms.isEmpty { return true }
        guard let last = lastBroadcastRoomsLoadedAt else { return true }
        return Date().timeIntervalSince(last) >= 60
    }
    var isLoadingRooms: Bool = false
    var activeSpectatingRoom: LiveRoomBrief?
    var roomSpectators: [RoomSpectatorInfo] = []
    var activeRoomUsersTotalCount: Int32 = 0
    var activeRoomUsersHistoryCount: Int32 = 0
    var totalUserListRoomCount: Int = 0

    var activeChatNode: ChatServerNode?
    var activePCChatRoomKey: GameRoomKey?
    var isRoomChatConnected: Bool { activeChatNode != nil || activePCChatRoomKey != nil }
    var roomChatMessages: [RoomChatMessage] = []
    var unreadRoomChatByRoomID: [Int32: Int] = [:]
    var isRoomChatFocused: Bool = false

    func clearUnreadRoomChat(roomID: Int32) {
        if unreadRoomChatByRoomID.removeValue(forKey: roomID) != nil {
            context.notify(.chat, .rooms)
        }
    }

    /// Shares the current spectate trial variation (`play.spectateTrialMoves`) to the active room chat via PCChat `26007`.
    func shareSpectateTrialBranch(comment: String = "") async {
        guard play.playMode == .spectating,
              let baseTurn = play.spectateTrialBaseTurn,
              !play.spectateTrialMoves.isEmpty else {
            context.showToast("当前没有可分享的试下变化图", isError: true)
            return
        }
        guard let pcKey = activePCChatRoomKey ?? play.liveSnapshot?.roomKey else {
            context.showToast("房间聊天通道未连接，暂无法分享变化图", isError: true)
            return
        }
        let branchMoves: [PCChatBranchMove] = play.spectateTrialMoves.compactMap { mv in
            guard let x = mv.x, let y = mv.y else { return nil }
            return PCChatBranchMove(x: x, y: y, color: mv.color)
        }
        guard !branchMoves.isEmpty else { return }
        let nextColor: Int32 = (play.spectateTrialMoves.last?.color == .black) ? 2 : 1
        let branch = PCChatSetPieceBranch(
            moves: branchMoves,
            moveCount: Int32(branchMoves.count),
            nextStone: nextColor,
            startRound: Int32(baseTurn + 1),
            desc: "变化图",
            comment: comment.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            try await context.sdk.pcChat.sendBranch(
                branch,
                in: pcKey,
                senderName: context.myNickname,
                grade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0)
            )
            // Optimistically append locally so the sender sees their shared branch right away
            let localMsg = RoomChatMessage(
                senderUID: context.myUID,
                senderName: context.myNickname,
                grade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0),
                content: "[分享变化图] 第\(baseTurn + 1)手起 共\(branchMoves.count)手" + (comment.isEmpty ? "" : " \(comment)"),
                roomKey: pcKey,
                variationBranch: branch
            )
            roomChatMessages.append(localMsg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            context.showToast("已将变化图（\(branchMoves.count)手）分享至房间聊天")
            context.notify(.chat)
        } catch {
            context.showToast("分享变化图失败：\(error.localizedDescription)", isError: true)
        }
    }
    var roomChatPlayerCount: Int32 = 0

    // Lobby Public Chat (`OLD_CHAT_IP:8010`, `roomID == 0`)
    var isLobbyChatConnected: Bool = false
    var lobbyChatMessages: [RoomChatMessage] = []

    private var spectateRequestGeneration: UInt64 = 0
    private var inFlightSpectateRoomID: String?
    private var roomChatHeartbeatTask: Task<Void, Never>?
    private var pcChatObserverTask: Task<Void, Never>?
    private var cachedOldChatNodes: [DynamicServerNode] = []
    private struct CachedRoomChatSnapshot {
        var roomKey: GameRoomKey
        var messages: [RoomChatMessage]
        var lastAccessedAt: Date
    }

    private static let maxCachedChatRooms = 16
    private var roomChatCache: [CachedRoomChatSnapshot] = []
    private var roomChatJoinGeneration: UInt64 = 0
    private var roomUsersHeartbeatTask: Task<Void, Never>?
    private var broadcastHeartbeatTask: Task<Void, Never>?
    private var broadcastHeartbeatSeq: Int32 = 0
    private var subscribedRoomUsersKey: GameRoomKey?
    private var roomChatHeartbeatSeq: Int32 = 0

    private let play: PlayStore

    init(context: AppContext, play: PlayStore, support: RoomSupportClient? = nil) {
        self.context = context
        self.play = play
        self.support = support ?? RoomSupportClient(sdk: context.sdk)
        if support == nil {
            self.support = RoomSupportClient(sdk: context.sdk) { [weak self] in
                self?.makeSupportContext() ?? RoomSupportContext()
            }
        }
    }

    deinit {
        pcChatObserverTask?.cancel()
        roomChatHeartbeatTask?.cancel()
        roomUsersHeartbeatTask?.cancel()
        broadcastHeartbeatTask?.cancel()
    }

    func invalidateRoomRequests() {
        spectateRequestGeneration &+= 1
        inFlightSpectateRoomID = nil
        broadcastHeartbeatTask?.cancel()
        broadcastHeartbeatTask = nil
        roomChatJoinGeneration &+= 1
        resetSupport()
        latestVoteInfo = nil
        championTopList = nil
    }

    func endOnlineSession() {
        activeSpectatingRoom = nil
        inFlightSpectateRoomID = nil
        lastBroadcastRoomsLoadedAt = nil
        roomChatHeartbeatTask?.cancel()
        roomChatHeartbeatTask = nil
        roomUsersHeartbeatTask?.cancel()
        roomUsersHeartbeatTask = nil
        broadcastHeartbeatTask?.cancel()
        broadcastHeartbeatTask = nil
        subscribedRoomUsersKey = nil
        activeRoomUsersTotalCount = 0
        activeRoomUsersHistoryCount = 0
        totalUserListRoomCount = 0
        roomChatPlayerCount = 0
        activeChatNode = nil
        activePCChatRoomKey = nil
        isLobbyChatConnected = false
        roomChatMessages = []
        lobbyChatMessages = []
        roomChatCache.removeAll()
        roomSpectators = []
    }

    func leaveActiveRoom() async {
        invalidateRoomRequests()
        let previous = activeSpectatingRoom
        activeSpectatingRoom = nil
        await leaveRoomChatAndUsers(roomKey: play.liveSnapshot?.roomKey ?? previous?.roomKey)
        if let previous { try? await context.sdk.broadcast.leaveRoom(previous) }
    }

    func routePCChatBroadcastMessage(_ pcMsg: PCChatBroadcastMessage) {
        if pcMsg.roomID == 0 {
            if let msg = pcMsg.toRoomChatMessage() {
                lobbyChatMessages.append(msg)
                if lobbyChatMessages.count > 200 {
                    lobbyChatMessages.removeFirst()
                }
                context.notify(.chat)
            }
            return
        }
        guard let curKey = activePCChatRoomKey,
              pcMsg.roomID == curKey.roomID else { return }
        if let msg = pcMsg.toRoomChatMessage(activeRoomKey: curKey) {
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 {
                roomChatMessages.removeFirst()
            }
            if !isRoomChatFocused && pcMsg.reqUID != context.myUID {
                unreadRoomChatByRoomID[curKey.roomID, default: 0] += 1
            }
            context.notify(.chat)
        }
    }

    func startPCChatObserver() {
        pcChatObserverTask?.cancel()
        let chat = context.sdk.pcChat
        pcChatObserverTask = Task { [weak self] in
            let stream = await chat.eventStream()
            for await event in stream {
                guard let self, !Task.isCancelled else { break }
                switch event {
                case .connected(let host, let port):
                    self.context.appendLog("PC 聊天服 TCP 已连接 \(host):\(port)")
                case .loggedIn(let resp):
                    self.isLobbyChatConnected = resp.isSuccess
                    self.context.appendLog("PC 聊天服登录成功 uid=\(resp.userID) ret=\(resp.verifyResult)")
                    self.context.notify(.chat)
                case .message(let pcMsg):
                    self.routePCChatBroadcastMessage(pcMsg)
                case .branchMessage(let branch):
                    let chatMsg = branch.toRoomChatMessage(activeRoomKey: branch.roomID == 0 ? nil : self.activePCChatRoomKey)
                    if branch.roomID == 0 {
                        self.lobbyChatMessages.append(chatMsg)
                        if self.lobbyChatMessages.count > 200 { self.lobbyChatMessages.removeFirst() }
                        self.context.notify(.chat)
                    } else if let curKey = self.activePCChatRoomKey, branch.roomID == curKey.roomID {
                        self.roomChatMessages.append(chatMsg)
                        if self.roomChatMessages.count > 200 { self.roomChatMessages.removeFirst() }
                        if !self.isRoomChatFocused && branch.reqUID != self.context.myUID {
                            self.unreadRoomChatByRoomID[curKey.roomID, default: 0] += 1
                        }
                        self.context.notify(.chat)
                    }
                case .gmPunish(let punish):
                    self.context.appendLog("PC 聊天室管理通知：\(punish.summaryText)")
                    if punish.punishUID == self.context.myUID && self.context.myUID > 0 {
                        self.context.showToast(punish.summaryText, isError: true)
                    }
                    let notice = RoomChatMessage(
                        senderUID: 0,
                        senderName: "系统",
                        grade: 0,
                        content: punish.summaryText,
                        roomKey: punish.roomNo == 0 ? nil : self.activePCChatRoomKey
                    )
                    if punish.roomNo == 0 {
                        self.lobbyChatMessages.append(notice)
                        if self.lobbyChatMessages.count > 200 { self.lobbyChatMessages.removeFirst() }
                        self.context.notify(.chat)
                    } else if let curKey = self.activePCChatRoomKey, punish.roomNo == curKey.roomID {
                        self.roomChatMessages.append(notice)
                        if self.roomChatMessages.count > 200 { self.roomChatMessages.removeFirst() }
                        self.context.notify(.chat)
                    }
                case .allPeopleCount(let counts):
                    self.context.appendLog("PC/移动端聊天服总在线：\(counts.totalCount)（PC \(counts.pcPeopleCount) / 移动 \(counts.mobilePeopleCount)）")
                case .sendResult(let resp):
                    if !resp.isSuccess {
                        self.context.appendLog("PC 聊天发送返回 ret=\(resp.retCode) muteRemain=\(resp.jinYanRemainTime)s")
                    }
                case .disconnected(let reason):
                    let hadState = self.activePCChatRoomKey != nil || self.isLobbyChatConnected
                    self.activePCChatRoomKey = nil
                    self.isLobbyChatConnected = false
                    if hadState {
                        self.context.appendLog("PC 聊天服连接断开：\(reason)")
                        self.context.notify(.chat)
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    private func acceptsMessage(in key: GameRoomKey?) -> Bool {
        guard let key, key.isValid else { return true }
        guard let snapshot = play.liveSnapshot else { return false }
        if case .enteringBroadcast = snapshot.phase { return false }
        return snapshot.roomKey?.matches(key) == true
    }

    func handlePush(_ event: FGWPushEvent) {
        switch event {
        case .broadcastRoomClosed(let notice):
            guard acceptsMessage(in: notice.roomKey) else { return }
            resetSupport()
            context.showToast("当前观战房间已关闭")
            context.notify(.liveGame)

        case .broadcastReset(let reset):
            guard acceptsMessage(in: reset.roomKey) else { return }
            if let rk = reset.roomKey, rk.isValid {
                play.evictCachedRoomAnalysis(for: rk)
            }
            resetSupport()
            context.appendLog("收到观战房间盘面同步重置通知")
            context.notify(.liveGame)
        case .broadcastClearCache(let reset):
            guard acceptsMessage(in: reset.roomKey) else { return }
            if let rk = reset.roomKey, rk.isValid {
                play.evictCachedRoomAnalysis(for: rk)
            }
            resetSupport()
            context.appendLog("收到观战房间盘面同步重置通知")
            context.notify(.liveGame)

        case .liveComment(let comment):
            guard activeSpectatingRoom != nil else { return }
            if !comment.displayText.isEmpty {
                let author = comment.authorName.isEmpty ? "解说" : comment.authorName
                let msg = RoomChatMessage(
                    senderUID: comment.authorUID,
                    senderName: "[\(author) 第\(comment.round)手]",
                    grade: 0,
                    content: comment.displayText,
                    roomKey: play.liveSnapshot?.roomKey
                )
                roomChatMessages.append(msg)
                if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
                context.notify(.chat, .liveGame)
            }

        case .liveWinRate(let wr):
            guard activeSpectatingRoom != nil else { return }
            context.appendLog(wr.summaryDisplay)
            context.notify(.liveGame)

        case .supportPush(let sp):
            if let key = sp.betGameKey, key.roomKey.isValid {
                guard let current = currentSupportKey, current.accepts(key) else { return }
                supportKey = current.merging(key)
                if sp.stageSupportState != nil || !sp.stageBetSides.isEmpty {
                    var info = latestSupportBetInfo ?? SupportBetInfoResponse()
                    info.betGameKey = supportKey
                    if let state = sp.stageSupportState {
                        if let previous = info.stageSupportState,
                           previous.stage > state.stage || (previous.stage == state.stage && previous.isEnded && !state.isEnded) {
                            return
                        }
                        if state.stage != info.stageSupportState?.stage {
                            info.stageBetSides = []
                            info.playerStageSides = []
                        }
                        info.stageSupportState = state
                    }
                    if !sp.stageBetSides.isEmpty { info.stageBetSides = sp.stageBetSides }
                    latestSupportBetInfo = info
                }
            }
            if sp.innerMessageID == SupportBetClientMessageID.betResultNotify.rawValue, sp.myBetMoney > 0 {
                context.showToast("押分结算：投入 \(sp.myBetMoney)，赢得 \(sp.myGrossWinMoney)")
            } else if let state = sp.stageSupportState, !state.timeLeftPrompt.isEmpty {
                context.appendLog("押分阶段状态：\(state.timeLeftPrompt)")
            }
            context.notify(.liveGame)

        case .votePush(let vp):
            if let isWin = vp.isWin {
                context.showToast(isWin ? "竞猜命中！赢得 \(vp.winTicket) 票" : "本轮竞猜未命中")
            } else if vp.boxOpenedMoney > 0 {
                context.showToast("竞猜宝箱开启：获得 \(vp.boxOpenedMoney) 野狐币")
            }
            context.notify(.liveGame)

        case .magicEmoji(let emoji):
            guard acceptsMessage(in: emoji.roomKey) else { return }
            let name = emoji.emojiType?.displayName ?? "#\(emoji.emojiID)"
            let msg = RoomChatMessage(
                senderUID: emoji.senderUID,
                senderName: "魔法表情",
                grade: 0,
                content: "用户 \(emoji.senderUID) 发送了【\(name)】",
                roomKey: emoji.roomKey
            )
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            context.notify(.chat)

        case .championPresent(let p):
            guard acceptsMessage(in: p.roomKey) else { return }
            let sender = p.sender?.nickname ?? "棋友"
            let receiver = p.receiver?.nickname ?? "棋手"
            let giftName = p.gift?.name ?? "礼物"
            let text = p.broadcastText.isEmpty ? "\(sender) 向 \(receiver) 赠送了 \(giftName) x\(max(1, p.presentCount))" : p.broadcastText
            let msg = RoomChatMessage(senderUID: p.sender?.uid ?? 0, senderName: "冠军打赏", grade: 0, content: text, roomKey: p.roomKey)
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            context.notify(.chat)

        case .championScoreChange(let sc):
            context.appendLog("打赏人气更新：\(sc.scores.map { "\($0.uid)=\($0.score)" }.joined(separator: ", "))")
            context.notify(.liveGame)

        case .redPacket(let rp):
            guard acceptsMessage(in: rp.roomKey) else { return }
            let sender = rp.senderNickname.isEmpty ? "用户 \(rp.uid)" : rp.senderNickname
            let text = "\(sender) 发出了红包（共 \(rp.totalMoney) / \(rp.totalCount) 份）：\(rp.tips)"
            let msg = RoomChatMessage(senderUID: rp.uid, senderName: "房间红包", grade: 0, content: text, roomKey: rp.roomKey)
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            context.showToast(text)
            context.notify(.chat)

        case .roomChatMessage(let msg):
            guard acceptsMessage(in: msg.roomKey) else { return }
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            context.notify(.chat)

        case .chatRoomSystemNotify(let sys):
            guard acceptsMessage(in: sys.roomKey) else { return }
            if !sys.content.isEmpty {
                let msg = RoomChatMessage(senderUID: 0, senderName: "系统", grade: 0, content: sys.content, roomKey: sys.roomKey)
                roomChatMessages.append(msg)
                if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
                context.notify(.chat)
            }

        case .chatRoomClosed(let closed):
            guard acceptsMessage(in: closed.roomKey) else { return }
            let msg = RoomChatMessage(senderUID: 0, senderName: "系统", grade: 0, content: "当前房间聊天室已关闭", roomKey: closed.roomKey)
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            context.notify(.chat)

        case .chatRoomAnnouncement(let ann):
            guard acceptsMessage(in: ann.roomKey) else { return }
            let text = ann.displayText
            let msg = RoomChatMessage(senderUID: 0, senderName: "房间公告", grade: 0, content: text, roomKey: ann.roomKey)
            roomChatMessages.append(msg)
            if roomChatMessages.count > 200 { roomChatMessages.removeFirst() }
            if let gm = ann.gmPunish, gm.punishUID == context.myUID, context.myUID > 0 {
                context.showToast(text, isError: true)
            }
            context.notify(.chat)

        case .roomUserListChunk(let chunk):
            guard chunk.result == 0,
                  let subKey = subscribedRoomUsersKey,
                  chunk.roomKey == nil || chunk.roomKey?.matches(subKey) == true else { return }
            if chunk.totalUserCount > 0 {
                activeRoomUsersTotalCount = chunk.totalUserCount
            }
            for u in chunk.users where u.uid > 0 {
                let spec = u.toRoomSpectatorInfo()
                if let idx = roomSpectators.firstIndex(where: { $0.uid == spec.uid }) {
                    roomSpectators[idx] = roomSpectators[idx].merged(with: spec)
                } else if roomSpectators.count < 200 {
                    roomSpectators.append(spec)
                }
            }
            context.notify(.chat)

        case .roomUserCount(let info):
            if let subKey = subscribedRoomUsersKey, info.roomKey?.matches(subKey) == true {
                activeRoomUsersTotalCount = info.totalUserCount
                context.notify(.chat)
            }

        case .userEnterRoom(let info):
            if let subKey = subscribedRoomUsersKey, info.roomKey?.matches(subKey) == true {
                activeRoomUsersTotalCount = info.totalUserCount
                if let u = info.user, u.uid > 0 {
                    let spec = u.toRoomSpectatorInfo()
                    if let idx = roomSpectators.firstIndex(where: { $0.uid == spec.uid }) {
                        roomSpectators[idx] = roomSpectators[idx].merged(with: spec)
                    } else {
                        roomSpectators.insert(spec, at: 0)
                        if roomSpectators.count > 200 { roomSpectators.removeLast() }
                    }
                }
                context.notify(.chat)
            }

        case .userExitRoom(let info):
            if let subKey = subscribedRoomUsersKey, info.roomKey?.matches(subKey) == true {
                activeRoomUsersTotalCount = info.totalUserCount
                if info.uid > 0 {
                    roomSpectators.removeAll { $0.uid == info.uid }
                }
                context.notify(.chat)
            }

        case .roomUserInfoChange(let info):
            if let subKey = subscribedRoomUsersKey, info.roomKey?.matches(subKey) == true {
                activeRoomUsersTotalCount = info.totalUserCount
                for u in info.users where u.uid > 0 {
                    let delta = u.toRoomSpectatorInfo()
                    if let idx = roomSpectators.firstIndex(where: { $0.uid == delta.uid }) {
                        roomSpectators[idx] = roomSpectators[idx].merged(with: delta)
                    }
                }
                context.notify(.chat)
            }
        default:
            break
        }
    }

    // MARK: - Live Broadcast Rooms, Spectators & Room Chat

    func loadBroadcastRooms(filter: BroadcastRoomFilterType) async {
        broadcastFilter = filter
        guard context.isConnectedFGW else {
            context.notify(.rooms)
            return
        }
        isLoadingRooms = true
        context.notify(.rooms)
        defer {
            isLoadingRooms = false
            context.notify(.rooms)
        }
        do {
            let resp = try await context.sdk.broadcast.fetchRooms(filter: filter, startIndex: 0, count: 30)
            // Preserve exact move counts already learned from entering a room when `RoomBriefInfo.move_num` is omitted (`0`).
            var knownMoveNums: [String: Int32] = [:]
            for existing in broadcastRooms where existing.moveNum > 0 {
                knownMoveNums[existing.id] = existing.moveNum
            }
            if let active = activeSpectatingRoom, let snapCount = play.liveSnapshot?.moves.count, snapCount > 0 {
                knownMoveNums[active.id] = max(knownMoveNums[active.id] ?? 0, Int32(snapCount))
            }
            // Merge hotRooms (pinned/featured) ahead of regular rooms, deduplicate by room id,
            // and filter out invalid placeholder entries (`0/0/0`). Note: `roomID == 0` is a valid
            // slot on `GAME_SVR` (`31000`) when `serverID > 0` or `createTime > 0`, which `isValid` allows.
            var seen = Set<String>()
            var merged: [LiveRoomBrief] = []
            for var room in (resp.hotRooms + resp.rooms) {
                guard room.roomKey.isValid else { continue }
                if room.moveNum == 0, let known = knownMoveNums[room.id], known > 0 {
                    room.moveNum = known
                }
                if seen.insert(room.id).inserted {
                    merged.append(room)
                }
            }
            broadcastRooms = merged
            lastBroadcastRoomsLoadedAt = Date()
        } catch {
            context.showToast("刷新观战列表失败：\(error.localizedDescription)", isError: true)
        }
    }

    func syncBroadcastRoomMoveCount(roomKey: GameRoomKey, moveCount: Int) {
        guard moveCount > 0 else { return }
        let count32 = Int32(moveCount)
        var changed = false
        for idx in broadcastRooms.indices where broadcastRooms[idx].roomKey.matches(roomKey) {
            if broadcastRooms[idx].moveNum != count32 {
                broadcastRooms[idx].moveNum = count32
                changed = true
            }
        }
        if var active = activeSpectatingRoom, active.roomKey.matches(roomKey), active.moveNum != count32 {
            active.moveNum = count32
            activeSpectatingRoom = active
        }
        if changed {
            context.notify(.rooms)
        }
    }

    func spectateRoom(_ room: LiveRoomBrief, forceReenter: Bool = false) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号后再进入实时观战", isError: true)
            return
        }
        guard room.roomKey.isValid else {
            context.showToast("该对局房间信息无效，请刷新列表后重试", isError: true)
            return
        }
        // Single-room invariant: do not enter a broadcast room while actively playing a live game.
        if play.playMode == .livePlaying, let snap = play.liveSnapshot {
            if case .ended = snap.phase {
                // Allowed once the game has ended.
            } else {
                context.showToast("当前正在对局中，请先完成或退出当前对局后再进入观战", isError: true)
                return
            }
        }
        // Deduplicate concurrent clicks or redundant click on a confirmed active room.
        if !forceReenter && room.id == inFlightSpectateRoomID {
            return
        }
        if !forceReenter,
           play.playMode == .spectating,
           activeSpectatingRoom?.id == room.id,
           play.liveSnapshot?.roomKey?.matches(room.roomKey) == true {
            return
        }

        invalidateRoomRequests()
        let generation = spectateRequestGeneration
        inFlightSpectateRoomID = room.id
        let previousEnteredRoom = activeSpectatingRoom
        activeSpectatingRoom = nil
        defer {
            if self.spectateRequestGeneration == generation {
                self.inFlightSpectateRoomID = nil
            }
        }

        await leaveRoomChatAndUsers(roomKey: play.liveSnapshot?.roomKey ?? previousEnteredRoom?.roomKey)
        if let prev = previousEnteredRoom, prev.id != room.id {
            try? await context.sdk.broadcast.leaveRoom(prev)
        }
        guard generation == spectateRequestGeneration else { return }

        if play.liveSession == nil {
            await play.attachLiveGameSession()
        }
        guard generation == spectateRequestGeneration, let session = play.liveSession else { return }

        // Immediately clear prior room board/clocks and show the target room's seats while entering.
        let bName = room.blackPlayer?.nick.isEmpty == false ? (room.blackPlayer?.nick ?? "黑方") : "黑方"
        let wName = room.whitePlayer?.nick.isEmpty == false ? (room.whitePlayer?.nick ?? "白方") : "白方"
        play.liveStatusText = "正在进入观战：\(bName) vs \(wName)…"
        context.appendLog("请求进入观战：\(bName) vs \(wName) (room=\(room.roomKey.serverType)/\(room.roomKey.serverID)/\(room.roomKey.roomID), bcast=\(room.broadcastServer.serverType)/\(room.broadcastServer.serverID))")
        let requestID = await session.prepareForBroadcastRoom(room)
        guard generation == spectateRequestGeneration, play.liveSession === session else { return }
        context.notify(.liveGame)

        do {
            let resp = try await context.sdk.broadcast.enterRoom(room)
            guard generation == spectateRequestGeneration, play.liveSession === session,
                  let snap = await session.completeBroadcastEntry(room, requestID: requestID, response: resp),
                  generation == spectateRequestGeneration, play.liveSession === session else {
                if resp.result == 0, activeSpectatingRoom?.id != room.id, inFlightSpectateRoomID != room.id {
                    try? await context.sdk.broadcast.leaveRoom(room)
                }
                return
            }
            play.applyLiveSnapshot(snap)
            if resp.result != 0 {
                let errText = FoxRoomErrorFormatter.describe(resp.result)
                play.liveStatusText = "进入观战失败：\(errText)"
                context.appendLog("进入观战失败（\(bName) vs \(wName)）：\(errText) (code=\(resp.result))")
                context.showToast("进入观战失败：\(errText)", isError: true)
                context.notify(.liveGame)
                Task { [weak self] in
                    guard let self else { return }
                    await self.loadBroadcastRooms(filter: self.broadcastFilter)
                }
                return
            }

            activeSpectatingRoom = room
            if !snap.moves.isEmpty {
                syncBroadcastRoomMoveCount(
                    roomKey: snap.roomKey ?? room.roomKey,
                    moveCount: snap.moves.count
                )
            }
            let finalBName = snap.blackPlayer?.nickname.isEmpty == false ? (snap.blackPlayer?.nickname ?? bName) : bName
            let finalWName = snap.whitePlayer?.nickname.isEmpty == false ? (snap.whitePlayer?.nickname ?? wName) : wName
            if snap.isGameOver {
                play.liveStatusText = "观战（已结束）：\(finalBName) vs \(finalWName) · \(snap.gameEndDisplay)"
            } else {
                play.liveStatusText = "正在观战：\(finalBName) vs \(finalWName)"
            }
            _ = try? await context.sdk.social.reportOnlineState(.watching)
            guard generation == spectateRequestGeneration, play.liveSession === session else { return }
            let effectiveRoomKey = snap.roomKey ?? room.roomKey
            startBroadcastHeartbeat(broadcastServer: room.broadcastServer, roomKey: effectiveRoomKey, roomID: room.id)
            await joinRoomChatAndSpectators(
                roomKey: effectiveRoomKey,
                gamerUIDs: room.users.map(\.uid)
            )
            context.notify(.liveGame)
        } catch {
            guard generation == spectateRequestGeneration, play.liveSession === session,
                  let snapshot = await session.completeBroadcastEntry(room, requestID: requestID, response: nil),
                  generation == spectateRequestGeneration, play.liveSession === session else { return }
            play.applyLiveSnapshot(snapshot)
            play.liveStatusText = "进入观战失败：\(error.localizedDescription)"
            context.appendLog("进入观战异常（\(bName) vs \(wName)）：\(error.localizedDescription)")
            context.showToast("进入观战失败：\(error.localizedDescription)", isError: true)
            context.notify(.liveGame)
        }
    }

    private func startBroadcastHeartbeat(broadcastServer: BroadcastServerNode, roomKey: GameRoomKey, roomID: String) {
        broadcastHeartbeatTask?.cancel()
        broadcastHeartbeatSeq = 0
        broadcastHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, !Task.isCancelled, self.context.isConnectedFGW, self.activeSpectatingRoom?.id == roomID else { break }
                self.broadcastHeartbeatSeq &+= 1
                _ = try? await self.context.sdk.broadcast.sendBroadcastHeartbeat(
                    broadcastServer: broadcastServer,
                    seq: self.broadcastHeartbeatSeq,
                    enteredRoomKeys: [roomKey]
                )
            }
        }
    }

    func saveRoomChatToCache(for roomKey: GameRoomKey?) {
        guard let roomKey, roomKey.isValid, !roomChatMessages.isEmpty else { return }
        let capped = Array(roomChatMessages.suffix(200))
        if let idx = roomChatCache.firstIndex(where: { $0.roomKey.matches(roomKey) }) {
            roomChatCache[idx].messages = capped
            roomChatCache[idx].lastAccessedAt = Date()
            return
        }
        if roomChatCache.count >= Self.maxCachedChatRooms,
           let oldestIdx = roomChatCache.enumerated().min(by: { $0.element.lastAccessedAt < $1.element.lastAccessedAt })?.offset {
            roomChatCache.remove(at: oldestIdx)
        }
        roomChatCache.append(CachedRoomChatSnapshot(roomKey: roomKey, messages: capped, lastAccessedAt: Date()))
    }

    func restoreRoomChatFromCache(for roomKey: GameRoomKey) {
        guard roomKey.isValid,
              let idx = roomChatCache.firstIndex(where: { $0.roomKey.matches(roomKey) }) else {
            return
        }
        roomChatCache[idx].lastAccessedAt = Date()
        if roomChatMessages.isEmpty {
            roomChatMessages = roomChatCache[idx].messages
        } else {
            roomChatMessages = Array((roomChatCache[idx].messages + roomChatMessages).suffix(200))
        }
    }

    private func leaveRoomChatAndUsers(roomKey: GameRoomKey?) async {
        roomChatJoinGeneration &+= 1
        saveRoomChatToCache(for: roomKey)
        // Detach before suspending so a delayed leave cannot clear the next room.
        let node = activeChatNode
        let pcRoom = activePCChatRoomKey
        let subscription = subscribedRoomUsersKey
        roomChatHeartbeatTask?.cancel()
        roomChatHeartbeatTask = nil
        roomUsersHeartbeatTask?.cancel()
        roomUsersHeartbeatTask = nil
        activeChatNode = nil
        activePCChatRoomKey = nil
        subscribedRoomUsersKey = nil
        roomChatPlayerCount = 0
        roomChatMessages = []
        roomSpectators = []
        activeRoomUsersTotalCount = 0
        activeRoomUsersHistoryCount = 0
        if pcRoom != nil { try? await context.sdk.pcChat.leaveCurrentRoom() }
        if let node, let roomKey {
            try? await context.sdk.social.leaveRoomChat(roomKey: roomKey, chatNode: node)
        }
        if let subscription, subscribedRoomUsersKey?.matches(subscription) != true {
            _ = try? await context.sdk.broadcast.unsubscribeRoomUsers(roomKey: subscription)
        }
    }

    private func resolveOldChatNodes() async -> [DynamicServerNode] {
        if !cachedOldChatNodes.isEmpty {
            return cachedOldChatNodes
        }
        if let cfg = try? await context.sdk.httpClient.fetchDynamicServerConfig(), !cfg.oldChatNodes.isEmpty {
            cachedOldChatNodes = cfg.oldChatNodes
            return cachedOldChatNodes
        }
        return [YehuGoConfiguration.defaultMainlandOldChatNode]
    }

    func joinRoomChatAndSpectators(roomKey: GameRoomKey, gamerUIDs: [Int64]) async {
        guard play.liveSnapshot?.roomKey?.matches(roomKey) == true else { return }
        restoreRoomChatFromCache(for: roomKey)
        context.notify(.chat)
        roomChatJoinGeneration &+= 1
        let joinGen = roomChatJoinGeneration
        func isCurrentJoin() -> Bool {
            joinGen == roomChatJoinGeneration && play.liveSnapshot?.roomKey?.matches(roomKey) == true
        }

        // 1. Fetch spectators via OB_MEMBER_SVR (30042) AND Room User List (20045) in parallel
        async let obTask = try? context.sdk.broadcast.fetchSpectators(roomKey: roomKey, gamerUIDs: gamerUIDs)
        async let subRoomUsersTask = try? context.sdk.broadcast.subscribeRoomUsers(roomKey: roomKey)
        async let roomUsersTask = try? context.sdk.broadcast.fetchRoomUsers(roomKey: roomKey, startIndex: 0, count: 60)
        async let roomUserCountTask = try? context.sdk.broadcast.fetchRoomUserCount(roomKey: roomKey)

        var mergedByUID: [Int64: RoomSpectatorInfo] = [:]
        var orderedUIDs: [Int64] = []
        func upsert(_ incoming: RoomSpectatorInfo) {
            guard incoming.uid > 0 else { return }
            if let existing = mergedByUID[incoming.uid] {
                mergedByUID[incoming.uid] = existing.merged(with: incoming)
            } else {
                orderedUIDs.append(incoming.uid)
                mergedByUID[incoming.uid] = incoming
            }
        }
        let (ob, sub, fetched, cnt) = await (obTask, subRoomUsersTask, roomUsersTask, roomUserCountTask)
        guard isCurrentJoin() else {
            if sub?.result == 0, play.liveSnapshot?.roomKey?.matches(roomKey) != true {
                _ = try? await context.sdk.broadcast.unsubscribeRoomUsers(roomKey: roomKey)
            }
            return
        }
        if let ob {
            for spec in ob.spectators { upsert(spec) }
        }
        if let sub, sub.result == 0 {
            subscribedRoomUsersKey = roomKey
            if sub.totalUserCount > 0 { activeRoomUsersTotalCount = sub.totalUserCount }
            for u in sub.users { upsert(u.toRoomSpectatorInfo()) }
        }
        if let fetched, fetched.result == 0 {
            if fetched.totalUserCount > 0 { activeRoomUsersTotalCount = max(activeRoomUsersTotalCount, fetched.totalUserCount) }
            for u in fetched.users { upsert(u.toRoomSpectatorInfo()) }
        }
        if let cnt, cnt.result == 0 {
            if cnt.totalUserCount > 0 { activeRoomUsersTotalCount = max(activeRoomUsersTotalCount, cnt.totalUserCount) }
            activeRoomUsersHistoryCount = cnt.historyOBUserCount
        }
        roomSpectators = orderedUIDs.compactMap { mergedByUID[$0] }
        if activeRoomUsersTotalCount == 0 {
            activeRoomUsersTotalCount = Int32(roomSpectators.count)
        }

        if let subKey = subscribedRoomUsersKey {
            roomUsersHeartbeatTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 25_000_000_000)
                    guard let self, !Task.isCancelled, self.context.isConnectedFGW, self.subscribedRoomUsersKey?.matches(subKey) == true else { break }
                    _ = try? await self.context.sdk.broadcast.sendRoomUserListHeartbeat(roomKeys: [subKey])
                }
            }
        }

        // 2. Join room chat:
        //    - New-frame rooms (`serverType == 31000` / `GAME_SVR`): FGW `CHAT_SVR_MGR (30021)` / `CHAT_SVR (30022)`
        //    - Legacy PC Lobby rooms (`serverType != 31000`, e.g. `20010`): dedicated TCP `OLD_CHAT_IP:8010` (`PCChatClient`)
        let isNewFrameRoom = roomKey.serverType == Int32(ConstCfgServerType.gameSvr.rawValue)
        if isNewFrameRoom {
            if let node = try? await context.sdk.social.discoverRoomChatServer(roomKey: roomKey) {
                guard isCurrentJoin() else { return }
                activeChatNode = node
                try? await context.sdk.social.enterRoomChat(roomKey: roomKey, chatNode: node)
                guard isCurrentJoin() else { return }
                roomChatHeartbeatSeq = 0
                roomChatHeartbeatTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 25_000_000_000)
                        guard let self, !Task.isCancelled, self.context.isConnectedFGW, let curNode = self.activeChatNode else { break }
                        self.roomChatHeartbeatSeq &+= 1
                        _ = try? await self.context.sdk.social.sendRoomChatHeartbeat(
                            chatNode: curNode,
                            localSeq: self.roomChatHeartbeatSeq,
                            enteredRoomKeys: [roomKey]
                        )
                    }
                }
            }
        } else if context.myUID > 0, !context.myToken.isEmpty {
            let nodes = await resolveOldChatNodes()
            guard isCurrentJoin() else { return }
            let userProp = PCChatUserProperty(
                userVipFlag: (context.myVipInfo?.platinumTimestamp ?? 0) > 0 ? 2 : ((context.myVipInfo?.goldTimestamp ?? 0) > 0 ? 1 : 0),
                userGrade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0),
                userOcc: 0
            )
            do {
                _ = try await context.sdk.pcChat.connectAndLogin(
                    nodes: nodes,
                    uid: context.myUID,
                    sessionToken: context.myToken,
                    clientType: PCChatClientType.iosGuest.rawValue,
                    serverID: roomKey.serverID > 0 ? roomKey.serverID : 1,
                    userProperty: userProp
                )
                guard isCurrentJoin() else { return }
                try await context.sdk.pcChat.enterRoom(roomKey)
                guard isCurrentJoin() else { return }
                activePCChatRoomKey = roomKey
                context.appendLog("已接入 PC 聊天服房间 \(roomKey.serverType)/\(roomKey.serverID)/\(roomKey.roomID)")
            } catch {
                context.appendLog("连接 PC 聊天服失败：\(error.localizedDescription)")
            }
        }
        context.notify(.chat, .liveGame)
    }

    func refreshRoomChatPlayerCount() async {
        guard context.isConnectedFGW, let key = play.liveSnapshot?.roomKey, let node = activeChatNode else { return }
        let generation = roomChatJoinGeneration
        if let cntResp = try? await context.sdk.social.fetchChatRoomPlayerCount(roomKey: key, chatNode: node), cntResp.result == 0 {
            guard generation == roomChatJoinGeneration, play.liveSnapshot?.roomKey?.matches(key) == true else { return }
            roomChatPlayerCount = cntResp.count
            context.notify(.chat)
        }
    }

    func sendRoomChat(text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let pcKey = activePCChatRoomKey {
            do {
                let resp = try await context.sdk.pcChat.sendMessage(
                    content: trimmed,
                    in: pcKey,
                    senderName: context.myNickname,
                    grade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0)
                )
                if !resp.isSuccess {
                    if resp.jinYanRemainTime > 0 {
                        context.showToast("发言受限，禁言剩余 \(resp.jinYanRemainTime) 秒", isError: true)
                    } else {
                        context.showToast("发送房间消息失败：\(FoxRoomErrorFormatter.describe(resp.retCode, domain: .chat))", isError: true)
                    }
                }
            } catch {
                context.showToast("发送房间消息失败：\(error.localizedDescription)", isError: true)
            }
            return
        }

        guard let key = play.liveSnapshot?.roomKey,
              let node = activeChatNode else { return }
        do {
            try await context.sdk.social.sendRoomChatMessage(
                roomKey: key,
                chatNode: node,
                senderUID: context.myUID,
                senderName: context.myNickname,
                grade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0),
                content: trimmed
            )
        } catch {
            context.showToast("发送房间消息失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Lobby Public Chat (`roomID == 0`)

    func connectLobbyChatIfNeeded() async {
        guard context.isConnectedFGW, context.myUID > 0, !context.myToken.isEmpty else { return }
        let uid = context.myUID
        let token = context.myToken
        let nodes = await resolveOldChatNodes()
        guard context.isConnectedFGW, context.myUID == uid else { return }
        let userProp = PCChatUserProperty(
            userVipFlag: (context.myVipInfo?.platinumTimestamp ?? 0) > 0 ? 2 : ((context.myVipInfo?.goldTimestamp ?? 0) > 0 ? 1 : 0),
            userGrade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0),
            userOcc: 0
        )
        do {
            let resp = try await context.sdk.pcChat.connectAndLogin(
                nodes: nodes,
                uid: uid,
                sessionToken: token,
                clientType: PCChatClientType.iosGuest.rawValue,
                serverID: 1,
                userProperty: userProp
            )
            if resp.isSuccess {
                isLobbyChatConnected = true
                context.notify(.chat)
            }
        } catch {
            context.appendLog("连接大厅聊天服失败：\(error.localizedDescription)")
        }
    }

    func sendLobbyChat(text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard context.isConnectedFGW, context.myUID > 0 else {
            context.showToast("请先登录野狐账号后再在大厅发言", isError: true)
            return
        }
        if !isLobbyChatConnected {
            await connectLobbyChatIfNeeded()
        }
        let lobbyKey = GameRoomKey(
            serverType: 20010,
            serverID: 1,
            roomID: 0,
            createTime: 0
        )
        do {
            let resp = try await context.sdk.pcChat.sendMessage(
                content: trimmed,
                in: lobbyKey,
                senderName: context.myNickname,
                grade: context.myUserPanel?.grade ?? Int32(context.currentLogin?.grade ?? 0)
            )
            if !resp.isSuccess {
                if resp.jinYanRemainTime > 0 {
                    context.showToast("发言受限，禁言剩余 \(resp.jinYanRemainTime) 秒", isError: true)
                } else {
                    context.showToast("发送大厅消息失败：\(FoxRoomErrorFormatter.describe(resp.retCode, domain: .chat))", isError: true)
                }
            }
        } catch {
            context.showToast("发送大厅消息失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Phase 3: Spectator Interaction Actions

    func refreshSpectateRoomInfo() async {
        guard context.isConnectedFGW, let room = activeSpectatingRoom, let session = play.liveSession else { return }
        let generation = spectateRequestGeneration
        do {
            let resp = try await context.sdk.broadcast.fetchRoomInfo(roomKey: room.roomKey, broadcastServer: room.broadcastServer)
            guard generation == spectateRequestGeneration, play.liveSession === session else { return }
            if resp.result == 0 {
                await session.attachBroadcastRoom(room, response: resp)
                guard generation == spectateRequestGeneration, play.liveSession === session else { return }
                context.showToast("已重新同步观战房间盘面")
            } else {
                context.showToast("刷新房间失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .roomAndInvite))", isError: true)
            }
        } catch {
            guard generation == spectateRequestGeneration else { return }
            context.showToast("刷新房间失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func resetSupport() {
        supportKey = nil
        supportRequest = nil
        summaryRequest = nil
        latestShareRoomInfo = nil
        latestSupportBetInfo = nil
    }

    private var currentSupportKey: BetGameKey? {
        guard context.isConnectedFGW, play.playMode == .spectating,
              let room = activeSpectatingRoom, let snap = play.liveSnapshot else { return nil }
        let key = snap.roomKey ?? room.roomKey
        guard key.isValid, key.matches(room.roomKey) else { return nil }
        let mergedRoomKey = BetGameKey(roomKey: key).merging(BetGameKey(roomKey: room.roomKey))
        let resolvedGameNo = snap.gameNo != 0 ? snap.gameNo : room.gameNo
        return BetGameKey(roomKey: mergedRoomKey.roomKey, gameNo: resolvedGameNo).merging(supportKey)
    }

    private var isLegacySupportRoom: Bool {
        (currentSupportKey?.roomKey ?? play.liveSnapshot?.roomKey ?? activeSpectatingRoom?.roomKey)?.isLegacyPCLobbyRoom == true
    }

    private func playerIsProfessional(black: Bool) -> Bool? {
        let color: ProtoStoneColor = black ? .black : .white
        if let player = play.liveSnapshot?.users.first(where: { $0.stoneColor == color && $0.uid > 0 }),
           player.grade > 0 || player.occupation > 0 {
            return player.isProfessional
        }
        if let listed = activeSpectatingRoom?.users.first(where: { $0.stoneColor == color && $0.uid > 0 }),
           listed.grade > 0 || listed.identity > 0 {
            return listed.isProfessional
        }
        return nil
    }

    private var isLegacySingleRangeSupportRoom: Bool {
        if play.liveSnapshot?.rule?.isHandicapGame == true {
            return true
        }
        if let blackPro = playerIsProfessional(black: true),
           let whitePro = playerIsProfessional(black: false) {
            return !(blackPro && whitePro)
        }
        return false
    }

    private func makeSupportContext() -> RoomSupportContext {
        let moveCount = play.liveSnapshot?.moves.count ?? 0
        let singleRange = isLegacySingleRangeSupportRoom
        let legacyEnded = isLegacySupportRoom
            && LegacySupportStageRule.activeStage(forMoveCount: moveCount, isSingleRange: singleRange) == nil
        return RoomSupportContext(
            blackUID: supportUID(black: true) ?? 0,
            whiteUID: supportUID(black: false) ?? 0,
            localNickname: context.myNickname,
            isStageEnded: legacyEnded,
            uidOverride: context.myUID,
            sessionTokenOverride: context.myToken
        )
    }

    private var isSupportDisabledForCurrentRoom: Bool {
        if let cfg = play.liveSnapshot?.supportConfig {
            return !cfg.allowSupport
        }
        return activeSpectatingRoom?.allowBet == false
    }

    private func resolveSupportQueryStage() -> Int32 {
        let moveCount = play.liveSnapshot?.moves.count ?? 0
        if isLegacySupportRoom {
            let derived = LegacySupportStageRule.preferredQueryStage(
                forMoveCount: moveCount,
                isSingleRange: isLegacySingleRangeSupportRoom
            )
            return max(derived, latestSupportBetInfo?.currentStage ?? 0)
        }
        if let stage = latestSupportBetInfo?.currentStage { return stage }
        if let cfg = play.liveSnapshot?.supportConfig,
           let derived = cfg.preferredQueryStage(forMoveCount: moveCount) {
            return derived
        }
        return 0
    }

    private func formatSupportError(_ prefix: String, code: Int32) -> String {
        let detail = FoxRoomErrorFormatter.describe(code)
        if detail.contains("\(code)") {
            return "\(prefix)（\(code)）"
        }
        return "\(prefix)：\(detail)（\(code)）"
    }

    private func supportUID(black: Bool) -> Int64? {
        guard let snap = play.liveSnapshot else { return nil }
        let color: ProtoStoneColor = black ? .black : .white
        let ruleUID = black ? snap.rule?.blackUID : snap.rule?.whiteUID
        let player = snap.users.first { $0.stoneColor == color && $0.uid > 0 }
        let listed = activeSpectatingRoom?.users.first { $0.stoneColor == color && $0.uid > 0 }
        if let ruleUID, ruleUID > 0 {
            guard player == nil || player?.uid == ruleUID else { return nil }
            return ruleUID
        }
        return player?.uid ?? listed?.uid
    }

    private func showRoomSummary(fallback: String? = nil) async {
        guard let key = currentSupportKey, let room = activeSpectatingRoom else { return }
        let id = UUID()
        summaryRequest = id
        defer {
            if summaryRequest == id { summaryRequest = nil }
        }
        do {
            let info = try await support.share(key.roomKey, room.broadcastServer)
            guard summaryRequest == id, currentSupportKey?.accepts(key) == true else { return }
            guard info.result == 0, info.roomDetail?.roomKey?.matches(key.roomKey) != false else {
                context.showToast(fallback ?? "获取房间详情失败（\(info.result)）", isError: true)
                return
            }
            latestShareRoomInfo = info
            let audience = "观战 \(info.obCount) 人（职业 \(info.obCountProfessional)）"
            if info.hasSupportTotals {
                let prefix = fallback == nil ? audience : "明细不可用，房间汇总"
                context.showToast("\(prefix) · 押黑 \(info.supportBlack) / 押白 \(info.supportWhite)")
            } else if let fallback {
                context.showToast(fallback, isError: true)
            } else {
                context.showToast("\(audience) · 暂无押分数据")
            }
            context.notify(.liveGame)
        } catch {
            guard summaryRequest == id, currentSupportKey?.accepts(key) == true else { return }
            context.showToast(fallback ?? "获取房间详情失败：\(error.localizedDescription)", isError: true)
        }
    }

    func fetchSpectateShareInfo() async {
        await showRoomSummary()
    }

    func fetchRoomSupportBetInfo() async {
        await requestSupport(bet: nil)
    }

    func placeRoomSupportBet(blackSide: Bool, money: Int64 = 1000) async {
        guard money > 0, play.liveSnapshot?.phase == .spectating,
              let uid = supportUID(black: blackSide), uid != supportUID(black: !blackSide) else {
            context.showToast("当前无法确认对局或棋手，未提交押分", isError: true)
            return
        }
        await requestSupport(bet: (blackSide, uid, money))
    }

    private func requestSupport(bet: (black: Bool, uid: Int64, money: Int64)?) async {
        guard !isRequestingSupport else { return }
        guard let key = currentSupportKey else {
            context.showToast("观战房间未就绪", isError: true)
            return
        }
        if isSupportDisabledForCurrentRoom {
            if bet == nil {
                await showRoomSummary(fallback: "当前对局未开启押分")
            } else {
                context.showToast("当前对局未开启押分", isError: true)
            }
            return
        }
        let id = UUID()
        supportRequest = id
        defer {
            if supportRequest == id { supportRequest = nil }
        }
        let stage = resolveSupportQueryStage()
        let info: SupportBetInfoResponse
        do {
            info = try await support.fetch(key, stage)
        } catch {
            guard supportRequest == id, currentSupportKey?.accepts(key) == true else { return }
            let message = "查询押分失败：\(error.localizedDescription)"
            if bet == nil {
                await showRoomSummary(fallback: message)
            } else {
                context.showToast("未提交押分，\(message)", isError: true)
            }
            return
        }
        guard supportRequest == id, let current = currentSupportKey, current.accepts(key) else { return }
        guard current.accepts(info.betGameKey) else {
            context.showToast("押分信息与当前棋局不符", isError: true)
            return
        }
        if info.result != 0 {
            let message = formatSupportError("本局押分不可用", code: info.result)
            if bet == nil {
                await showRoomSummary(fallback: message)
            } else {
                context.showToast(message, isError: true)
            }
            return
        }
        let resolved = current.merging(info.betGameKey)
        let newerState = latestSupportBetInfo?.stageSupportState
        let incomingStage = info.currentStage ?? stage
        if let newerState, newerState.stage > incomingStage {
            context.showToast("押分阶段已更新，请重新查询", isError: true)
            return
        }
        supportKey = resolved
        latestSupportBetInfo = info
        if let newerState, newerState.stage == incomingStage, newerState.isEnded || info.stageSupportState == nil {
            latestSupportBetInfo?.stageSupportState = newerState
        }
        context.notify(.liveGame)
        guard let bet else {
            let black = supportUID(black: true)
            let white = supportUID(black: false)
            let sides = info.stageBetSides.compactMap { side -> String? in
                guard let s = side.stageSummary else { return nil }
                let name = s.betUID == black ? "黑方" : (s.betUID == white ? "白方" : "UID \(s.betUID)")
                if s.betOdds > 0 {
                    return String(format: "%@ %d人 / %lld币 (%.2f倍)", name, s.betTotalCount, s.betTotalMoney, s.betOdds)
                }
                return "\(name) \(s.betTotalCount)人 / \(s.betTotalMoney)币"
            }
            if sides.isEmpty {
                await showRoomSummary(fallback: "本局暂无押分明细")
            } else {
                context.showToast(sides.joined(separator: " · "))
            }
            return
        }
        let moveCount = play.liveSnapshot?.moves.count ?? 0
        let activeStage: Int32?
        if isLegacySupportRoom {
            activeStage = LegacySupportStageRule.activeStage(
                forMoveCount: moveCount,
                isSingleRange: isLegacySingleRangeSupportRoom
            )
        } else {
            activeStage = info.currentStage
                ?? play.liveSnapshot?.supportConfig?.stage(forMoveCount: moveCount)
        }
        let stageStillMatches = !isLegacySupportRoom || activeStage == incomingStage
        guard let activeStage, stageStillMatches,
              latestSupportBetInfo?.stageSupportState?.isEnded != true,
              play.liveSnapshot?.phase == .spectating, supportUID(black: bet.black) == bet.uid,
              supportUID(black: !bet.black) != bet.uid,
              !Task.isCancelled else {
            context.showToast("押分阶段已结束或棋局已变化，未提交", isError: true)
            return
        }
        do {
            let response = try await support.place(resolved, activeStage, bet.uid, bet.money)
            guard supportRequest == id, let current = currentSupportKey, current.accepts(resolved) else { return }
            guard current.accepts(response.betGameKey), response.matches(stage: activeStage, targetUID: bet.uid) else {
                context.showToast("押分结果未确认，请核对押分记录", isError: true)
                return
            }
            if response.result == 0 {
                context.showToast("已押\(bet.black ? "黑" : "白") \(bet.money) 野狐币")
            } else {
                context.showToast(formatSupportError("押分未通过", code: response.result), isError: true)
            }
        } catch {
            guard supportRequest == id, currentSupportKey?.accepts(resolved) == true else { return }
            if case YehuGoError.serverError(let code, let message) = error {
                let formatted = formatSupportError("押分未通过", code: Int32(clamping: code))
                context.showToast(message.isEmpty ? formatted : "\(formatted) \(message)", isError: true)
            } else {
                context.showToast("押分结果未确认，请核对押分记录后再操作", isError: true)
            }
        }
    }

    func fetchRoomVoteInfo() async {
        guard context.isConnectedFGW, let roomKey = play.liveSnapshot?.roomKey else { return }
        let generation = spectateRequestGeneration
        do {
            let resp = try await context.sdk.interaction.fetchVoteInfo(voteRoundKey: VoteRoundKey(roomKey: roomKey))
            guard generation == spectateRequestGeneration, play.liveSnapshot?.roomKey?.matches(roomKey) == true else { return }
            latestVoteInfo = resp
            if resp.result == 0 {
                let text = resp.choices.map { "\($0.choice.label):\($0.totalCount)人" }.joined(separator: " · ")
                context.showToast(text.isEmpty ? "当前房间暂无竞猜轮次" : "竞猜投票：\(text)")
            } else {
                context.showToast(resp.resultDesc.isEmpty ? "获取竞猜失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .betting))" : resp.resultDesc, isError: true)
            }
            context.notify(.liveGame)
        } catch {
            context.showToast("获取竞猜信息失败：\(error.localizedDescription)", isError: true)
        }
    }

    func submitRoomVote(choice: VoteChoiceType) async {
        guard context.isConnectedFGW, let roomKey = play.liveSnapshot?.roomKey else { return }
        do {
            let resp = try await context.sdk.interaction.submitVote(voteRoundKey: VoteRoundKey(roomKey: roomKey), choice: choice, ticket: 1, freeVote: true)
            if resp.result == 0 {
                context.showToast("已投票选项 \(choice.label)")
            } else {
                context.showToast(resp.resultDesc.isEmpty ? "投票未成功：\(FoxRoomErrorFormatter.describe(resp.result, domain: .betting))" : resp.resultDesc, isError: true)
            }
        } catch {
            context.showToast("提交投票失败：\(error.localizedDescription)", isError: true)
        }
    }

    func sendRoomMagicEmoji(_ emoji: MagicEmojiType) async {
        guard context.isConnectedFGW, let roomKey = play.liveSnapshot?.roomKey else { return }
        do {
            let resp = try await context.sdk.interaction.sendMagicEmoji(roomKey: roomKey, emoji: emoji)
            if resp.result == 0 {
                context.showToast("已发送魔法表情【\(emoji.displayName)】")
            } else {
                context.showToast(resp.errorDesc.isEmpty ? "发送魔法表情失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .payAndItem))" : resp.errorDesc, isError: true)
            }
        } catch {
            context.showToast("发送魔法表情失败：\(error.localizedDescription)", isError: true)
        }
    }

    func fetchBoardSkinsAndSelectNext() async {
        guard context.isConnectedFGW else { return }
        do {
            let resp = try await context.sdk.interaction.fetchSkins(type: .chessboard)
            availableBoardSkins = resp.skins
            guard resp.result == 0, !resp.skins.isEmpty else {
                context.showToast(resp.result == 0 ? "当前暂无可用棋盘皮肤" : "获取棋盘皮肤失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .payAndItem))", isError: true)
                return
            }
            let curIdx = resp.skins.firstIndex(where: { $0.isCurrentSelected }) ?? -1
            let nextSkin = resp.skins[(curIdx + 1) % resp.skins.count]
            let sel = try await context.sdk.interaction.selectSkin(type: .chessboard, skinID: nextSkin.skinID)
            if sel.result == 0 {
                context.showToast("已切换云端棋盘皮肤：\(nextSkin.skinName.isEmpty ? "#\(nextSkin.skinID)" : nextSkin.skinName)")
            } else {
                context.showToast("切换皮肤失败：\(FoxRoomErrorFormatter.describe(sel.result, domain: .payAndItem))", isError: true)
            }
        } catch {
            context.showToast("同步皮肤失败：\(error.localizedDescription)", isError: true)
        }
    }

    func loadChampionGiftsAndTopList() async {
        guard context.isConnectedFGW, let roomKey = play.liveSnapshot?.roomKey else { return }
        let generation = spectateRequestGeneration
        do {
            async let giftsTask = context.sdk.interaction.fetchChampionGiftList()
            async let topTask = context.sdk.interaction.fetchChampionTopList(roomKey: roomKey)
            let (giftsResp, topResp) = try await (giftsTask, topTask)
            guard generation == spectateRequestGeneration, play.liveSnapshot?.roomKey?.matches(roomKey) == true else { return }
            if giftsResp.result == 0 { championGifts = giftsResp.gifts }
            if topResp.result == 0 { championTopList = topResp }
            context.showToast("冠军礼物 \(championGifts.count) 种 · 本局打赏榜 \(championTopList?.topSupporters.count ?? 0) 人")
            context.notify(.liveGame)
        } catch {
            context.showToast("获取打赏信息失败：\(error.localizedDescription)", isError: true)
        }
    }

    func sendRoomRedPacket(amount: Int64 = 1000, count: Int32 = 5) async {
        guard context.isConnectedFGW, context.myUID > 0, let roomKey = play.liveSnapshot?.roomKey else { return }
        do {
            let resp = try await context.sdk.interaction.sendRedPacket(uid: context.myUID, roomKey: roomKey, amount: amount, count: count)
            if resp.result == 0 {
                context.showToast("已发送房间红包（\(amount) 野狐币 / \(count) 份）")
            } else {
                context.showToast("发红包失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .redPacket))", isError: true)
            }
        } catch {
            context.showToast("发红包失败：\(error.localizedDescription)", isError: true)
        }
    }
}
