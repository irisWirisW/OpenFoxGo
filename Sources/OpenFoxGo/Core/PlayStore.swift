import AppKit
import YehuGoKit

struct PositionSummary: Equatable {
    let blackWinRate: Double
    let blackLead: Double

    init?(blackWinRate: Double, blackLead: Double) {
        guard (0...100).contains(blackWinRate), blackLead.isFinite else { return nil }
        self.blackWinRate = blackWinRate
        self.blackLead = blackLead
    }
}

/// Target player descriptor used when launching an invitation sheet from Lobby, Profile Popover, or Challenge Sheet.
struct InviteTargetPlayer: Equatable, Sendable {
    var uid: Int64
    var displayName: String
    var rankDisplay: String
    var grade: Int32
    var status: LobbyPlayerStatus?

    init(
        uid: Int64,
        displayName: String,
        rankDisplay: String = "",
        grade: Int32 = 0,
        status: LobbyPlayerStatus? = nil
    ) {
        self.uid = uid
        self.displayName = displayName.isEmpty ? "棋友 \(uid)" : displayName
        self.rankDisplay = rankDisplay
        self.grade = grade
        self.status = status
    }

    init(lobbyUser: LobbyPlayerEntry) {
        self.uid = lobbyUser.uid
        self.displayName = lobbyUser.displayName
        self.rankDisplay = lobbyUser.rankDisplay
        self.grade = lobbyUser.grade
        self.status = lobbyUser.status
    }
}

/// Active outgoing invitation awaiting the invitee's response or room entry.
struct OutgoingGameInvite: Equatable, Sendable {
    var sessionID: Int64
    var targetUID: Int64
    var targetName: String
    var targetRank: String
    var targetGrade: Int32
    var rule: ProtoGameRule
    var roomCode: String
    var sentAt: Date
    var expireSeconds: Int32
    var remainingSeconds: Int32
}

/// Pre-send eligibility status for inviting a specific lobby/profile player.
enum InviteEligibility: Equatable, Sendable {
    case eligible
    case disabled(reason: String)

    var isEligible: Bool {
        if case .eligible = self { return true }
        return false
    }

    var disabledReason: String? {
        if case .disabled(let reason) = self { return reason }
        return nil
    }
}

/// Formatted summary of an incoming `GameRuleConfirmNotify` (`100143`) for prompt banners.
struct RuleConfirmDisplayInfo: Equatable, Sendable {
    var opponentUID: Int64
    var opponentName: String
    var opponentRank: String
    var title: String
    var detail: String
    var canChangeRule: Bool
}

private extension LiveGameSnapshot {
    var acceptsLiveActions: Bool {
        phase == .playing && !isSpectatingSession && roomKey?.isValid == true &&
            myColor.goColor != nil && !isPaused && judgingState?.isJudging != true
    }

    func isEmptyIntersection(x: Int, y: Int) -> Bool {
        grid.indices.contains(y) && grid[y].indices.contains(x) && grid[y][x] == nil
    }
}

private enum LiveAction: Sendable, Equatable {
    case place(Int, Int)
    case pass
    case resign

    var title: String {
        switch self {
        case .place: "落子"
        case .pass: "停一手"
        case .resign: "认输"
        }
    }

    // Check the current room on the session actor, immediately before dispatch.
    func send(to session: isolated YehuLiveGameSession, expecting expected: LiveGameSnapshot) async throws -> Int32? {
        let current = session.currentSnapshot()
        guard current.acceptsLiveActions, current.roomKey == expected.roomKey,
              current.myColor == expected.myColor else { return nil }
        if self == .resign { return try await session.resign() }
        guard current.isMyTurn, current.synSeqID == expected.synSeqID,
              current.moves.count == expected.moves.count else { return nil }
        if case let .place(x, y) = self {
            guard current.isEmptyIntersection(x: x, y: y) else { return nil }
            return try await session.playMove(x: Int32(x), y: Int32(y)).result
        }
        return try await session.pass()
    }
}

@MainActor
final class PlayStore {
    let context: AppContext
    // MARK: - Play & Watch Stage
    var playMode: PlayStageMode = .sandbox
    var activeAutoAnalyzeScene: AutoAnalyzeScenes {
        playMode == .spectating ? .spectate : .play
    }
    var isAutoAnalyzeEnabledForCurrentMode: Bool {
        context.isAutoAnalyzeEnabled(forPlayMode: playMode)
    }
    var sandboxEngine = GoBoardEngine(boardSize: 19)
    var sandboxSetupBlack: [GoBoardPoint] = []
    var sandboxMoves: [GoMove] = []
    var sandboxNextColor: GoStoneColor = .black
    var sandboxLastMove: (x: Int, y: Int)?
    var sandboxJudgment: PositionalJudgementResponse?
    var sandboxLocalAnalysis: LocalKataGoAnalysisResult?
    var isRunningSandboxLocalAnalysis: Bool = false
    var localGTPMode: LocalGTPOpponentMode = .off
    var isLocalGTPThinking: Bool = false
    var lastOpponentStrategySummary: String = ""
    private var localOpponentLowWinrateStreak: Int = 0
    private var inFlightLiveAction: LiveAction?
    var isSubmittingLiveMove: Bool { inFlightLiveAction != nil }
    var canResignLiveGame: Bool {
        playMode == .livePlaying && context.isConnectedFGW && liveSession != nil &&
            liveSnapshot?.acceptsLiveActions == true && !isSubmittingLiveMove
    }
    var canPlayLiveMove: Bool { canResignLiveGame && liveSnapshot?.isMyTurn == true }
    var submittingLiveMove: BoardStonePreview?
    private var liveMoveSubmissionID: UInt64 = 0
    var playOverlayLayers: PlayOverlayLayers = .defaultLayers
    var playMoveAnalyses: [Int: MoveStepAnalysis] = [:]
    var inspectedPlayTurn: Int?
    var isEvaluatingPlayRemote: Bool = false
    var isEvaluatingPlayLocal: Bool = false
    var isPonderingPlay: Bool = false
    var playAnalysisRegion: AnalysisRegionRect?
    var isSelectingPlayRegion: Bool = false
    var sandboxFinalScore: KataGoFinalScoreResult?
    var isComputingSandboxFinalScore: Bool = false
    var pendingConfirmCoord: (x: Int, y: Int)?
    var pendingActiveGameLock: GameRoomKey?
    /// Last automatically saved finished online game SGF file URL (for one-click review/Finder reveal).
    var lastAutoSavedGameURL: URL?
    private var lastAutoSavedRoomID: Int32?
    /// Most recent successfully queried 6-digit invite room code details for one-click join.
    var lastLookedUpRoomCode: String = ""
    var lastLookedUpRoomSessionID: Int64 = 0
    var lastLookedUpRoomRule: ProtoGameRule?
    var liveSnapshot: LiveGameSnapshot?
    var liveStatusText: String = "本地摆棋中 · 登录野狐即可实时对弈或观战"
    var isAutoMatching: Bool = false
    var selectedMatchField: FoxFieldConst = .board19_5m30s3
    var onlyAdjoinGrade: Bool = false
    var pendingMatchConfirm: AutoInviteConfirmNotify?
    var pendingRuleConfirm: GameRuleConfirmNotify?
    var pendingAutoInviteMakeRule: AutoInviteMakeRuleNotify?
    var fieldOnlineCounts: [GameFieldInfo] = []
    var fieldConfigs: [GameFieldConfig] = []
    var playAgainstAICount: AgainstAICountResponse?
    var lastFieldOnlineCountsLoadedAt: Date?
    var isFieldOnlineCountsStale: Bool {
        if fieldOnlineCounts.isEmpty { return true }
        guard let last = lastFieldOnlineCountsLoadedAt else { return true }
        return Date().timeIntervalSince(last) >= 90
    }
    var outgoingInvite: OutgoingGameInvite?
    var activeInviteSessionID: Int64? { outgoingInvite?.sessionID }
    var savedInviteRulePreset: SavedInviteRulePreset
    var inviteLookupSummary: String = ""
    private var outgoingInviteCountdownTask: Task<Void, Never>?

    // MARK: - Challenge Manager (`CHALLENGE_MGR = 30070`)
    var challengeRoomInfo: ChallengeRoomInfoResponse?
    var challengeUserState: ChallengeUserState = .unregistered
    var challengeRegisterCount: Int32 = 0
    var challengeRegisterList: [ChallengeRegisterUserInfo] = []
    var challengeRemainSeconds: Int64 = 0
    var challengeSelectedProbability: Int32 = 0
    var challengeAllowNotify: Bool = true
    var challengeSubscribedRoomKey: GameRoomKey?
    var isLoadingChallenge: Bool = false

    private(set) var liveSession: YehuLiveGameSession?
    private var snapshotTask: Task<Void, Never>?
    private var localGTPTask: Task<Void, Never>?
    private var playRemoteAnalysisTask: Task<Void, Never>?
    private var playLocalAnalysisTask: Task<Void, Never>?
    private var playPonderTask: Task<Void, Never>?
    private struct CachedRoomAnalysisSnapshot {
        var roomKey: GameRoomKey
        var gameNo: Int64
        var position: GoAnalysisPosition
        var moveAnalyses: [Int: MoveStepAnalysis]
        var lastAccessedAt: Date
    }

    private static let maxCachedRooms = 16
    private var playAnalysisGeneration: Int = 0
    private var lastAnalyzedLiveRoomKey: GameRoomKey?
    private var lastAnalyzedLiveGameNo: Int64 = 0
    private var lastAnalyzedLivePosition: GoAnalysisPosition?
    private var roomAnalysisCache: [CachedRoomAnalysisSnapshot] = []
    private var sandboxSavedMoveAnalyses: [Int: MoveStepAnalysis] = [:]
    private var lastObservedLiveRoomKey: GameRoomKey?
    private var lastObservedLivePhase: LiveGamePhase = .idle
    private var lastGameStartSoundRoomKey: GameRoomKey?
    private var lastObservedLiveMoveCount: Int = 0
    private var lastObservedLiveCaptures: Int = 0
    private var lastObservedByoyomiTickSec: Int = -1
    private var lastObservedWasMyTurn: Bool = false
    var fieldSelectionBottomType: SelectionPageBottomType = .none

    weak var spectate: SpectateStore?

    init(context: AppContext) {
        self.context = context
        let loaded = context.savedCredentials
        self.playOverlayLayers = loaded.playOverlayLayers
        self.savedInviteRulePreset = loaded.savedInviteRulePreset ?? SavedInviteRulePreset()
        let initialBoardSize = [9, 13, 19].contains(loaded.defaultSandboxBoardSize) ? loaded.defaultSandboxBoardSize : 19
        let initialKataGo = context.localKataGoConfig
        var eng = GoBoardEngine(boardSize: initialBoardSize)
        if initialKataGo.gtpHandicapStones >= 2 {
            let hPts = GoBoardEngine.standardHandicapPoints(boardSize: initialBoardSize, count: initialKataGo.gtpHandicapStones)
            self.sandboxSetupBlack = hPts
            for pt in hPts { eng.setSetupStone(.black, x: pt.x, y: pt.y) }
            self.sandboxNextColor = hPts.isEmpty ? .black : .white
        }
        self.sandboxEngine = eng
    }

    deinit {
        snapshotTask?.cancel()
        inspectAnalysisDebounceTask?.cancel()
        localGTPTask?.cancel()
        playLocalAnalysisTask?.cancel()
        playRemoteAnalysisTask?.cancel()
        playPonderTask?.cancel()
        outgoingInviteCountdownTask?.cancel()
    }

    func endOnlineSession() {
        saveActivePlayAnalysisToCache()
        clearPendingLiveMoveSubmission()
        clearOutgoingInvite()
        isAutoMatching = false
        pendingMatchConfirm = nil
        pendingRuleConfirm = nil
        pendingAutoInviteMakeRule = nil
        lastFieldOnlineCountsLoadedAt = nil
        fieldOnlineCounts = []
        fieldConfigs = []
        playAgainstAICount = nil
        challengeRoomInfo = nil
        challengeUserState = .unregistered
        challengeRegisterCount = 0
        challengeRegisterList = []
        challengeRemainSeconds = 0
        challengeSelectedProbability = 0
        challengeSubscribedRoomKey = nil
        fieldSelectionBottomType = .none
        roomAnalysisCache.removeAll()
        lastAnalyzedLiveRoomKey = nil
        lastAnalyzedLiveGameNo = 0
        lastAnalyzedLivePosition = nil
        playMode = .sandbox
        resetPlayAnalysisSession()
        restoreSandboxAnalysisFromCache()
        liveStatusText = "已断开在线连接 · 可继续本地摆棋"
    }

    func stopLocalTasks() {
        cancelLocalAnalysis()
        playPonderTask?.cancel()
        playPonderTask = nil
        localGTPTask?.cancel()
        localGTPTask = nil
        isPonderingPlay = false
        isLocalGTPThinking = false
    }

    func cancelLocalAnalysis() {
        playLocalAnalysisTask?.cancel()
        playLocalAnalysisTask = nil
        isEvaluatingPlayLocal = false
    }

    func cancelRemoteAnalysis() {
        playRemoteAnalysisTask?.cancel()
        playRemoteAnalysisTask = nil
        isEvaluatingPlayRemote = false
    }

    func invalidateLocalResults() {
        for k in Array(playMoveAnalyses.keys) {
            playMoveAnalyses[k]?.local = nil
            playMoveAnalyses[k]?.localErrorNote = nil
        }
        for idx in roomAnalysisCache.indices {
            for k in Array(roomAnalysisCache[idx].moveAnalyses.keys) {
                roomAnalysisCache[idx].moveAnalyses[k]?.local = nil
                roomAnalysisCache[idx].moveAnalyses[k]?.localErrorNote = nil
            }
        }
        for k in Array(sandboxSavedMoveAnalyses.keys) {
            sandboxSavedMoveAnalyses[k]?.local = nil
            sandboxSavedMoveAnalyses[k]?.localErrorNote = nil
        }
        sandboxLocalAnalysis = nil
    }

    func handlePush(_ event: FGWPushEvent) {
        switch event {
        case .autoInviteConfirm(let confirm):
            pendingMatchConfirm = confirm
            liveStatusText = "已匹配到对手 \(confirm.nickname)（\(FoxRankFormatter.formatGrade(Int(confirm.grade)))）"
            context.appendLog("收到匹配确认：\(confirm.nickname)")
            context.sound?.playTurnChime()
            context.showToast("匹配成功！请确认进入对局")
            context.notifications.deliver(
                kind: .matchFound,
                title: "匹配成功",
                body: "已匹配到 \(confirm.nickname)（\(FoxRankFormatter.formatGrade(Int(confirm.grade)))），请尽快确认进入对局",
                identifier: "match.\(confirm.sessionID)",
                userInfo: ["sessionID": "\(confirm.sessionID)"]
            )
            context.onRefreshDockBadge?()
            context.notify(.liveGame)

        case .autoInviteTimeout(let timeout):
            isAutoMatching = false
            pendingMatchConfirm = nil
            let detail = FoxRoomErrorFormatter.describe(timeout.result, domain: .roomAndInvite)
            liveStatusText = "自动匹配结束：\(detail)"
            context.appendLog("自动匹配超时：inviter=\(timeout.inviterUID) invitee=\(timeout.inviteeUID) result=\(timeout.result) (\(detail))")
            context.showToast("匹配未成功：\(detail)", isError: true)
            context.notify(.liveGame)

        case .autoInviteCancelled:
            isAutoMatching = false
            pendingMatchConfirm = nil
            liveStatusText = "对手已取消匹配"
            context.showToast("匹配已取消")
            context.notify(.liveGame)

        case .invitePlayerCancelled(let cancel):
            let wasMine = (outgoingInvite?.sessionID == cancel.sessionID)
            if wasMine {
                let targetName = outgoingInvite?.targetName ?? "对手"
                clearOutgoingInvite()
                inviteLookupSummary = "\(targetName) 已取消或拒绝约战邀请（会话 #\(cancel.sessionID)）"
                context.showToast("\(targetName) 已拒绝或取消约战邀请")
            } else {
                inviteLookupSummary = "对手已取消约战邀请（会话 #\(cancel.sessionID)）"
                context.showToast("对手取消了约战邀请")
            }
            if pendingRuleConfirm?.sessionID == cancel.sessionID {
                pendingRuleConfirm = nil
            }
            context.notify(.liveGame)

        case .invitePlayerResult(let notifyRes):
            if notifyRes.result != 0 {
                clearOutgoingInvite()
                let msg = "约战反馈：\(FoxRoomErrorFormatter.describe(notifyRes.result))"
                inviteLookupSummary = msg
                context.showToast(msg, isError: true)
            }
            context.notify(.liveGame)

        case .gameRuleConfirm(let ruleConfirm):
            if outgoingInvite?.sessionID == ruleConfirm.sessionID {
                clearOutgoingInvite()
            }
            pendingRuleConfirm = ruleConfirm
            let info = formatRuleConfirmSummary(ruleConfirm)
            liveStatusText = info.title
            context.sound?.playTurnChime()
            context.showToast(info.title)
            context.notifications.deliver(
                kind: .gameInvite,
                title: info.title,
                body: info.detail,
                identifier: "invite.\(ruleConfirm.sessionID)",
                userInfo: ["sessionID": "\(ruleConfirm.sessionID)"]
            )
            context.onRefreshDockBadge?()
            context.notify(.liveGame)

        case .autoInviteMakeRule(let makeRule):
            pendingAutoInviteMakeRule = makeRule
            liveStatusText = "匹配成功，请协商对局规则（会话 #\(makeRule.sessionID)）"
            context.sound?.playTurnChime()
            context.showToast("已匹配对手，请确认规则")
            context.notify(.liveGame)

        case .clientTypeChanged(let notifyClient):
            context.appendLog("玩家 UID \(notifyClient.uid) 切换客户端类型：\(notifyClient.clientType)")

        case .undoExecuted(let undo):
            liveStatusText = "已悔棋回退 \(max(1, undo.step)) 手"
            context.showToast("悔棋成功（回退 \(max(1, undo.step)) 手）")
            context.notify(.liveGame)

        case .opponentOffline(let off):
            if off.offlineUID != context.myUID {
                liveStatusText = "对手掉线，断线保留倒计时 \(off.countdownTime) 秒"
                context.showToast("对手掉线（剩余 \(off.countdownTime) 秒）")
                context.notify(.liveGame)
            }

        case .opponentReconnect(let rec):
            if rec.reconnectUID != context.myUID {
                liveStatusText = "对手已重连回到棋盘"
                context.showToast("对手已重连")
                context.notify(.liveGame)
            }

        case .calculateAnswer(let ans):
            liveStatusText = ans.accept ? "对手已同意点目" : "对手拒绝了点目请求"
            context.showToast(ans.accept ? "对手已同意点目" : "对手拒绝了点目请求", isError: !ans.accept)
            context.notify(.liveGame)

        case .drawAnswer(let ans):
            liveStatusText = ans.isAccepted ? "对手已同意和棋" : "对手拒绝了和棋请求"
            context.showToast(ans.isAccepted ? "对手已同意和棋" : "对手拒绝了和棋请求", isError: !ans.isAccepted)
            context.notify(.liveGame)

        case .admitWinAnswer(let ans):
            liveStatusText = ans.isAccepted ? "对手已同意申请胜负" : "对手拒绝了申请胜负"
            context.showToast(ans.isAccepted ? "对手已同意申请胜负" : "对手拒绝了申请胜负", isError: !ans.isAccepted)
            context.notify(.liveGame)

        case .continueGameResult(let res):
            liveStatusText = res.accept ? "对手已同意再来一局，准备开局…" : "对手拒绝了再来一局"
            context.showToast(res.accept ? "对手同意再来一局" : "对手拒绝再来一局", isError: !res.accept)
            context.notify(.liveGame)

        case .roomDestroyed:
            context.showToast("对局房间已关闭")
            context.notify(.liveGame)

        case .roomReadyTimeout:
            context.showToast("对局准备超时，房间已关闭", isError: true)
            context.notify(.liveGame)

        case .challengeEvent(let ce):
            handleChallengePush(ce)

        case .enterRoom(let notifyMsg):
            isAutoMatching = false
            pendingMatchConfirm = nil
            pendingRuleConfirm = nil
            pendingAutoInviteMakeRule = nil
            clearOutgoingInvite()
            context.appendLog("进入对局房间 roomID=\(notifyMsg.roomKey.roomID)")
            Task {
                await enterLivePlayingRoom(
                    roomKey: notifyMsg.roomKey,
                    users: notifyMsg.gameUsers,
                    rule: nil
                )
            }

        case .gameRoomOpError(let code):
            let desc = code.descriptionText
            liveStatusText = desc
            context.showToast(desc, isError: true)
            context.appendLog("房间操作提示：\(desc)")
            context.notify(.liveGame)
        default:
            break
        }
    }

    // MARK: - Live Game Session & Play / Spectate

    func attachLiveGameSession() async {
        await tearDownLiveSession()
        let session = context.sdk.makeLiveGameSession(localUID: context.myUID)
        self.liveSession = session
        await session.startListening(enableClockTicker: true)
        let stream = await session.subscribeSnapshots()
        lastObservedLiveRoomKey = nil
        lastObservedLivePhase = .idle
        lastGameStartSoundRoomKey = nil
        lastObservedLiveMoveCount = 0
        lastObservedLiveCaptures = 0
        lastObservedByoyomiTickSec = -1
        lastObservedWasMyTurn = false
        snapshotTask = Task { [weak self] in
            for await snap in stream {
                guard let self, !Task.isCancelled else { break }
                let totalCaps = snap.blackCaptures + snap.whiteCaptures
                let didSwitchRoom: Bool = {
                    switch (self.lastObservedLiveRoomKey, snap.roomKey) {
                    case (nil, nil): return false
                    case (let prev?, let cur?): return !prev.matches(cur)
                    default: return true
                    }
                }()
                if didSwitchRoom {
                    self.lastObservedLiveRoomKey = snap.roomKey
                    self.lastObservedLiveMoveCount = snap.moves.count
                    self.lastObservedLiveCaptures = totalCaps
                    self.lastObservedByoyomiTickSec = -1
                    self.lastObservedWasMyTurn = false
                }
                let prevMoveCount = self.lastObservedLiveMoveCount
                let isOpeningFirstMove = (prevMoveCount == 0 && snap.moves.count == 1)
                if !didSwitchRoom && snap.moves.count > prevMoveCount && (prevMoveCount > 0 || isOpeningFirstMove) {
                    if totalCaps > self.lastObservedLiveCaptures {
                        context.sound?.playCapture()
                    } else {
                        context.sound?.playStonePlace()
                    }
                }
                self.lastObservedLiveMoveCount = snap.moves.count
                self.lastObservedLiveCaptures = totalCaps

                let prevPhase = self.lastObservedLivePhase
                self.lastObservedLivePhase = snap.phase
                let prevMode = self.playMode

                self.applyLiveSnapshot(snap)
                let didEnterLiveRoom = didSwitchRoom || (prevMode == .sandbox && self.playMode != .sandbox)
                if snap.phase == .playing {
                    if didSwitchRoom || prevPhase != .playing {
                        let alreadyPlayed = snap.roomKey.map { rk in
                            self.lastGameStartSoundRoomKey?.matches(rk) == true
                        } ?? false
                        if !alreadyPlayed {
                            self.lastGameStartSoundRoomKey = snap.roomKey
                            context.sound?.playGameStart()
                        }
                    }
                    if snap.isMyTurn && !self.lastObservedWasMyTurn && snap.moves.count > 0 {
                        self.lastObservedByoyomiTickSec = -1
                        if NSApp?.isActive == false {
                            let opponentName = (snap.myColor == .black)
                                ? (snap.whitePlayer?.nickname ?? "")
                                : (snap.blackPlayer?.nickname ?? "")
                            context.notifications.deliver(
                                kind: .yourTurn,
                                title: "轮到您落子",
                                body: "与 \(opponentName.isEmpty ? "对手" : opponentName) 的对局已进行至第 \(snap.moves.count) 手",
                                identifier: "turn.\(snap.roomKey?.roomID ?? 0)",
                                userInfo: [:]
                            )
                        }
                    }
                    self.lastObservedWasMyTurn = snap.isMyTurn
                    let myClock: GoPlayerClock? = (snap.myColor == .black) ? snap.clocks.black : snap.clocks.white
                    if snap.isMyTurn, let myClock, myClock.isInByoYomi {
                        let secLeft = Int(myClock.dumiaoTime)
                        if secLeft <= 10, secLeft > 0, secLeft != self.lastObservedByoyomiTickSec {
                            self.lastObservedByoyomiTickSec = secLeft
                            context.sound?.playByoyomiTick(
                                secondsLeft: secLeft,
                                remainingPeriods: Int(myClock.dumiaoNum),
                                roomID: snap.roomKey?.roomID
                            )
                        }
                    }
                } else {
                    self.lastGameStartSoundRoomKey = nil
                }
                if snap.isGameOver {
                    self.liveStatusText = "对局结束：\(snap.gameEndDisplay)"
                    if prevPhase != snap.phase {
                        context.sound?.playTurnChime()
                        self.handleFinishedOnlineGameAutomation(snapshot: snap)
                    }
                }
                if self.playMode != .sandbox {
                    self.transitionLiveRoomAnalysisSessionIfNeeded(snapshot: snap)
                }
                guard self.playMode != .sandbox else {
                    self.context.notify(.liveGame)
                    continue
                }
                if snap.moves.count != prevMoveCount, let rk = snap.roomKey {
                    self.spectate?.syncBroadcastRoomMoveCount(roomKey: rk, moveCount: snap.moves.count)
                }

                if self.context.remoteAnalysisEnabled, let roomJudge = snap.lastJudgment {
                    let turn = snap.moves.count
                    var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                        turnNumber: turn,
                        boardSize: snap.boardSize,
                        move: turn > 0 ? snap.moves[turn - 1] : nil
                    )
                    if entry.remote == nil {
                        entry.remote = RemoteStepEvaluation(turnNumber: turn, roomNotify: roomJudge)
                        self.playMoveAnalyses[turn] = entry
                    }
                }
                if !didEnterLiveRoom && snap.moves.count < prevMoveCount {
                    if snap.moves.isEmpty {
                        // Rematch / new game started in the same room — evict cached prior game and clear curve.
                        if let rk = snap.roomKey {
                            self.evictCachedRoomAnalysis(for: rk)
                        }
                        self.resetPlayAnalysisSession()
                        self.lastAnalyzedLiveRoomKey = snap.roomKey
                        self.lastAnalyzedLiveGameNo = snap.gameNo
                        self.lastAnalyzedLivePosition = self.makeLiveAnalysisPosition(for: snap)
                    } else {
                        // Takeback (`悔棋`) or shorter branch: preserve matching contiguous prefix evaluations.
                        self.prunePlayAnalysisAfterUndo(
                            currentTurnCount: snap.moves.count,
                            boardSize: snap.boardSize,
                            moves: snap.moves
                        )
                        self.sandboxLocalAnalysis = self.playMoveAnalyses[snap.moves.count]?.local
                        self.lastAnalyzedLivePosition = self.makeLiveAnalysisPosition(for: snap)
                    }
                    self.cachedSpectateBoardKey = nil
                    self.cachedSpectateBoard = nil
                }
                if didEnterLiveRoom || snap.moves.count != prevMoveCount || self.playMoveAnalyses[snap.moves.count] == nil {
                    if snap.moves.count != prevMoveCount || didEnterLiveRoom {
                        // Invalidate previous-turn fallback overlays immediately so stale candidates
                        // for the opposite side never linger on the board after a new move arrives.
                        self.sandboxLocalAnalysis = self.playMoveAnalyses[snap.moves.count]?.local
                        self.sandboxJudgment = nil
                    }
                    if snap.moves.count > prevMoveCount, self.playMode != .spectating {
                        self.inspectedPlayTurn = nil
                    }
                    if self.isAutoAnalyzeEnabledForCurrentMode {
                        self.schedulePlayDualMoveAnalysis()
                    }
                }
                self.context.notify(.liveGame)
            }
        }
    }

    func applyLiveSnapshot(_ snapshot: LiveGameSnapshot) {
        let prevMode = playMode
        if isSubmittingLiveMove || pendingConfirmCoord != nil {
            let changedGame = liveSnapshot?.roomKey != snapshot.roomKey || liveSnapshot?.myColor != snapshot.myColor
            let changedTurn = !snapshot.isMyTurn || liveSnapshot?.moves.count != snapshot.moves.count ||
                liveSnapshot?.synSeqID != snapshot.synSeqID
            if changedGame || !snapshot.acceptsLiveActions || (inFlightLiveAction != .resign && changedTurn) {
                clearPendingLiveMoveSubmission()
            }
        }

        let targetMode: PlayStageMode = {
            switch snapshot.phase {
            case .idle, .enteringBroadcast:
                return .sandbox
            case .playing:
                return .livePlaying
            case .spectating:
                return .spectating
            case .ended:
                return snapshot.isSpectatingSession ? .spectating : .livePlaying
            @unknown default:
                return playMode
            }
        }()

        // Persist the outgoing room or sandbox analysis before switching mode/room.
        if prevMode == .sandbox && targetMode != .sandbox {
            if case .enteringBroadcast = liveSnapshot?.phase {
                // Already transitioned through an intermediate `.enteringBroadcast` snapshot;
                // keep the previously captured `sandboxSavedMoveAnalyses` intact.
            } else {
                saveSandboxAnalysisToCache()
            }
        } else if prevMode == .sandbox && targetMode == .sandbox {
            if case .enteringBroadcast = snapshot.phase {
                if case .enteringBroadcast = liveSnapshot?.phase {
                    // Already captured sandbox state before entering broadcast.
                } else {
                    saveSandboxAnalysisToCache()
                    resetPlayAnalysisSession()
                }
            } else if case .idle = snapshot.phase {
                if case .enteringBroadcast = liveSnapshot?.phase {
                    // Broadcast entry failed/cancelled before leaving `.enteringBroadcast` — restore sandbox.
                    restoreSandboxAnalysisFromCache()
                }
            }
        } else if prevMode != .sandbox && targetMode == .sandbox {
            saveActiveRoomAnalysisToCache()
        }

        liveSnapshot = snapshot
        playMode = targetMode

        if targetMode == .sandbox {
            if prevMode != .sandbox {
                lastAnalyzedLiveRoomKey = nil
                lastAnalyzedLiveGameNo = 0
                lastAnalyzedLivePosition = nil
                resetPlayAnalysisSession()
                if case .idle = snapshot.phase {
                    restoreSandboxAnalysisFromCache()
                }
            }
        } else {
            transitionLiveRoomAnalysisSessionIfNeeded(snapshot: snapshot)
        }

        if playMode != prevMode && !isAutoAnalyzeEnabledForCurrentMode {
            cancelLocalAnalysis()
            cancelRemoteAnalysis()
        }
    }

    private func clearPendingLiveMoveSubmission() {
        liveMoveSubmissionID &+= 1
        inFlightLiveAction = nil
        submittingLiveMove = nil
        pendingConfirmCoord = nil
    }

    func tearDownLiveSession() async {
        snapshotTask?.cancel()
        snapshotTask = nil
        if let session = liveSession {
            await session.stop()
        }
        liveSession = nil
        liveSnapshot = nil
        clearPendingLiveMoveSubmission()
    }

    func enterLivePlayingRoom(
        roomKey: GameRoomKey,
        users: [ProtoGameUserInfo] = [],
        rule: ProtoGameRule? = nil
    ) async {
        clearPendingLiveMoveSubmission()
        await spectate?.leaveActiveRoom()
        if liveSession == nil {
            await attachLiveGameSession()
        }
        guard let session = liveSession else { return }
        context.sound?.warmUp()
        await session.attachLiveRoom(roomKey: roomKey, users: users, rule: rule)
        let snapshot = await session.currentSnapshot()
        guard liveSession === session, snapshot.roomKey?.matches(roomKey) == true, snapshot.phase == .playing else { return }
        applyLiveSnapshot(snapshot)
        liveStatusText = "已进入房间 #\(roomKey.roomID)，同步棋局中…"
        context.notify(.liveGame)

        do {
            _ = try await session.syncEnvironment()
            liveStatusText = "对局进行中 · 房间 #\(roomKey.roomID)"
            _ = try? await context.sdk.social.reportOnlineState(.inGame)
            await spectate?.joinRoomChatAndSpectators(roomKey: roomKey, gamerUIDs: users.map(\.uid))
        } catch {
            liveStatusText = "同步棋局失败：\(error.localizedDescription)"
        }
        context.notify(.liveGame)
    }

    func toggleSelectingPlayRegion() {
        isSelectingPlayRegion.toggle()
        if isSelectingPlayRegion {
            context.showToast("请在棋盘上拖动框选局部区域进行限定分析")
        }
        context.notify(.liveGame)
    }

    func setPlayAnalysisRegion(_ rect: AnalysisRegionRect?) {
        playAnalysisRegion = rect
        isSelectingPlayRegion = false
        stopPlayPonder()
        if let rect {
            let sz = currentPlayBoardAndMoves().boardSize
            context.showToast("已限定局部研究区域：\(rect.displayLabel(boardSize: sz))")
            schedulePlayDualMoveAnalysis(forceCurrent: true)
        } else {
            context.showToast("已恢复全盘分析")
            schedulePlayDualMoveAnalysis(forceCurrent: true)
        }
        context.notify(.liveGame)
    }

    func togglePlayPonder() {
        if isPonderingPlay {
            stopPlayPonder()
            context.showToast("已停止后台持续思考")
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，无法开启后台持续思考", isError: true)
            return
        }
        stopPlayPonder()
        let turn = effectiveDisplayedPlayTurn
        let position = playPosition.prefix(turn)
        let boardSize = position.boardSize
        let prefixMoves = position.moves
        let filters = context.makeRegionFilters(rect: playAnalysisRegion, player: position.nextPlayer, boardSize: boardSize)
        let generation = playAnalysisGeneration
        let targetVisits = max(context.localKataGoConfig.ponderMaxVisits, context.localKataGoConfig.maxVisits)
        let reportInterval = max(0.15, context.localKataGoConfig.streamingReportIntervalSeconds)
        let includeStdev = context.showOwnershipStdev
        let regionSig = playAnalysisRegion?.signature ?? ""
        let cacheKey = position.cacheKey(config: context.localKataGoConfig, region: regionSig)

        isPonderingPlay = true
        liveStatusText = "KataGo 后台持续思考中（目标 \(targetVisits) visits）…"
        context.notify(.liveGame)

        playPonderTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.playAnalysisGeneration == generation {
                    self.isPonderingPlay = false
                    self.context.notify(.liveGame)
                }
            }
            do {
                let finalRes = try await self.context.localKataGoAnalysis.analyzePosition(
                    position, maxVisits: targetVisits, maxTimeSeconds: 0,
                    includeOwnershipStdev: includeStdev,
                    reportDuringSearchEvery: reportInterval,
                    priority: 5,
                    allowMoves: filters,
                    onUpdate: { [weak self] partial in
                        Task { @MainActor [weak self] in
                            guard let self, self.isPonderingPlay, self.playAnalysisGeneration == generation else { return }
                            if let existing = self.playMoveAnalyses[turn]?.local,
                               !existing.isDuringSearch,
                               existing.visits >= partial.visits {
                                return
                            }
                            var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                                turnNumber: turn,
                                boardSize: boardSize,
                                move: turn > 0 ? prefixMoves[turn - 1] : nil
                            )
                            entry.local = partial
                            entry.localErrorNote = nil
                            self.playMoveAnalyses[turn] = entry
                            if turn == self.activePlayTurnCount {
                                self.sandboxLocalAnalysis = partial
                            }
                            self.context.notify(.liveGame)
                        }
                    }
                )
                guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                    turnNumber: turn,
                    boardSize: boardSize,
                    move: turn > 0 ? prefixMoves[turn - 1] : nil
                )
                entry.local = finalRes
                entry.localErrorNote = nil
                self.playMoveAnalyses[turn] = entry
                if turn == self.activePlayTurnCount {
                    self.sandboxLocalAnalysis = finalRes
                }
                self.liveStatusText = "深度思考完成：\(finalRes.summaryText)"
                if self.context.diskAnalysisCacheEnabled {
                    await LocalKataGoAnalysisCache.shared.store(key: cacheKey, result: finalRes)
                }
                self.context.notify(.liveGame)
            } catch is CancellationError {
                // Stopped cleanly
            } catch {
                guard !Task.isCancelled else { return }
                self.context.showToast("持续思考中断：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func stopPlayPonder() {
        playPonderTask?.cancel()
        playPonderTask = nil
        if isPonderingPlay {
            isPonderingPlay = false
            context.notify(.liveGame)
        }
    }

    func computeSandboxFinalScore() async {
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，无法执行离线数子", isError: true)
            return
        }
        guard !isComputingSandboxFinalScore else { return }
        let position = playPosition
        let boardSize = position.boardSize
        let moves = position.moves
        let grid: [[GoStoneColor?]] = {
            if (playMode == .livePlaying || playMode == .spectating), let snap = liveSnapshot {
                return snap.grid
            }
            return sandboxEngine.grid
        }()

        isComputingSandboxFinalScore = true
        liveStatusText = "KataGo 正在精确判定死子与终局数子…"
        context.notify(.liveGame)
        defer {
            isComputingSandboxFinalScore = false
            context.notify(.liveGame)
        }

        do {
            // Single-process fast path using Analysis ownership + dead-stone classification;
            // or GTP final_score when GTP engine is explicitly active in sandbox mode.
            if playMode == .sandbox && !context.localKataGoConfig.useSingleEngineForPlay && localGTPMode != .off {
                let gtpScore = try await context.localKataGoGTP.finalScore(
                    boardSize: boardSize,
                    komi: position.komi,
                    setupBlack: position.setupBlack,
                    moves: moves
                )
                sandboxFinalScore = gtpScore
                liveStatusText = "终局数子：\(gtpScore.displaySummary)"
                context.showToast("终局数子完成：\(gtpScore.displaySummary)")
            } else {
                let res = try await context.localKataGoAnalysis.analyzePosition(
                    position, maxVisits: max(context.localKataGoConfig.maxVisits, 320),
                    includeOwnershipStdev: true, detailed: false,
                    priority: 10
                )
                let turn = moves.count
                var entry = playMoveAnalyses[turn] ?? MoveStepAnalysis(
                    turnNumber: turn,
                    boardSize: boardSize,
                    move: turn > 0 ? moves[turn - 1] : nil
                )
                entry.local = res
                playMoveAnalyses[turn] = entry
                if turn == activePlayTurnCount {
                    sandboxLocalAnalysis = res
                }
                let finalScore = res.estimatedFinalScore(on: grid)
                sandboxFinalScore = finalScore
                liveStatusText = "终局数子：\(finalScore.displaySummary)"
                context.showToast("终局数子完成：\(finalScore.displaySummary)")
            }
            context.notify(.liveGame)
        } catch {
            context.showToast("离线数子失败：\(error.localizedDescription)", isError: true)
        }
    }

    func clearSandboxFinalScore() {
        guard sandboxFinalScore != nil else { return }
        sandboxFinalScore = nil
        context.notify(.liveGame)
    }

    // MARK: - Sandbox Local Play & Local KataGo GTP / Analysis

    var canPlaySandboxMove: Bool {
        playMode == .sandbox && !isLocalGTPThinking && sandboxNextColor != localGTPMode.aiColor
    }

    var canUndoSandboxMove: Bool {
        // Undo returns the turn to the human. An engine opening alone has no human move to undo.
        playMode == .sandbox && !sandboxMoves.isEmpty &&
            (sandboxMoves.count > 1 || sandboxMoves.first?.color != localGTPMode.aiColor)
    }

    func playSandboxIntersection(x: Int, y: Int) {
        playHumanMove(at: GoBoardPoint(x: x, y: y))
    }

    func passSandbox() {
        playHumanMove(at: nil)
    }

    private func playHumanMove(at point: GoBoardPoint?) {
        guard canPlaySandboxMove else { return }
        do {
            let move = try commitSandboxMove(at: point)
            if move.isPass {
                liveStatusText = "本地摆棋 · 停一手，轮到\(sandboxNextColor == .black ? "黑" : "白")方"
            } else {
                liveStatusText = "本地摆棋 · 第 \(move.index) 手 \(move.color == .black ? "黑" : "白") (\(move.sgfCoordinate))"
            }
        } catch {
            context.showToast(error.localizedDescription, isError: true)
            return
        }
        if isAutoAnalyzeEnabledForCurrentMode {
            schedulePlayDualMoveAnalysis()
        }
        context.notify(.liveGame)
        triggerLocalGTPMoveIfNeeded()
    }

    @discardableResult
    private func commitSandboxMove(at point: GoBoardPoint?) throws(GoMoveError) -> GoMove {
        let move = GoMove(index: sandboxMoves.count + 1, color: sandboxNextColor, x: point?.x, y: point?.y)
        let captured = try sandboxEngine.play(move, allowsMultiStoneSuicide: context.localKataGoConfig.ruleSet.allowsMultiStoneSuicide)
        sandboxMoves.append(move)
        sandboxLastMove = point.map { ($0.x, $0.y) }
        sandboxNextColor = move.color.opposite
        sandboxFinalScore = nil
        sandboxLocalAnalysis = nil
        sandboxJudgment = nil
        inspectedPlayTurn = nil
        stopPlayPonder()
        if captured > 0 {
            context.sound?.playCapture()
        } else if !move.isPass {
            context.sound?.playStonePlace()
        }
        return move
    }

    func undoSandboxMove() {
        guard canUndoSandboxMove else { return }
        stopPlayPonder()
        sandboxFinalScore = nil
        localGTPTask?.cancel()
        localGTPTask = nil
        isLocalGTPThinking = false
        localOpponentLowWinrateStreak = 0
        // In human-vs-AI mode, if it is currently the human's turn and >= 2 moves exist, undo AI reply + human move together
        let undoCount: Int
        if let aiColor = localGTPMode.aiColor, sandboxNextColor != aiColor, sandboxMoves.count >= 2 {
            undoCount = 2
        } else {
            undoCount = 1
        }
        sandboxMoves.removeLast(min(undoCount, sandboxMoves.count))
        let size = sandboxEngine.boardSize
        sandboxEngine = GoBoardEngine.replay(
            boardSize: size,
            setupBlack: sandboxSetupBlack,
            setupWhite: [],
            moves: sandboxMoves,
            upTo: sandboxMoves.count
        )
        let firstMover: GoStoneColor = sandboxSetupBlack.isEmpty ? .black : .white
        sandboxNextColor = (sandboxMoves.count % 2 == 0) ? firstMover : firstMover.opposite
        if let last = sandboxMoves.last, let lx = last.x, let ly = last.y {
            sandboxLastMove = (lx, ly)
        } else {
            sandboxLastMove = nil
        }
        inspectedPlayTurn = nil
        prunePlayAnalysisAfterUndo(currentTurnCount: sandboxMoves.count, boardSize: size, moves: sandboxMoves)
        liveStatusText = sandboxMoves.isEmpty
            ? "已悔棋至开局"
            : "已悔棋至第 \(sandboxMoves.count) 手"
        if isAutoAnalyzeEnabledForCurrentMode {
            schedulePlayDualMoveAnalysis()
        }
        context.notify(.liveGame)
    }

    func clearSandbox(boardSize: Int? = nil) {
        localGTPTask?.cancel()
        localGTPTask = nil
        isLocalGTPThinking = false
        localOpponentLowWinrateStreak = 0
        lastOpponentStrategySummary = ""
        let size = boardSize ?? sandboxEngine.boardSize
        let handicapPts = GoBoardEngine.standardHandicapPoints(
            boardSize: size,
            count: context.localKataGoConfig.gtpHandicapStones
        )
        var eng = GoBoardEngine(boardSize: size)
        for pt in handicapPts {
            eng.setSetupStone(.black, x: pt.x, y: pt.y)
        }
        sandboxEngine = eng
        sandboxSetupBlack = handicapPts
        sandboxMoves = []
        sandboxNextColor = handicapPts.isEmpty ? .black : .white
        sandboxLastMove = nil
        sandboxJudgment = nil
        sandboxLocalAnalysis = nil
        sandboxSavedMoveAnalyses.removeAll()
        pendingConfirmCoord = nil
        resetPlayAnalysisSession()
        let hNote = handicapPts.isEmpty ? "" : "（让 \(handicapPts.count) 子 · 白先）"
        liveStatusText = "本地 \(size)×\(size) 棋盘已清空\(hNote)"
        if isAutoAnalyzeEnabledForCurrentMode {
            schedulePlayDualMoveAnalysis()
        }
        context.notify(.liveGame)
        triggerLocalGTPMoveIfNeeded()
    }

    func setLocalGTPMode(_ mode: LocalGTPOpponentMode) {
        localGTPTask?.cancel()
        localGTPTask = nil
        isLocalGTPThinking = false
        localOpponentLowWinrateStreak = 0
        lastOpponentStrategySummary = ""
        localGTPMode = mode
        if mode != .off && !context.localKataGoConfig.isReadyForAnalysis {
            context.showToast("未检测到本地 KataGo，请在工具栏/诊断台配置路径", isError: true)
            localGTPMode = .off
            context.notify(.liveGame)
            return
        }
        let personality = context.localKataGoConfig.opponentConfig.mode.shortBadgeName
        liveStatusText = mode == .off
            ? "已切换为双人自由摆棋"
            : "已开启 \(mode.displayName)（\(personality)陪练 · 离线无需登录）"
        if mode != .off {
            context.sound?.playGameStart()
        }
        context.notify(.liveGame)
        triggerLocalGTPMoveIfNeeded()
    }

    func setLocalOpponentMode(_ mode: KataGoOpponentMode) {
        var cfg = context.localKataGoConfig
        guard cfg.opponentConfig.mode != mode else { return }
        cfg.opponentConfig.mode = mode
        context.localKataGoConfig = cfg
        var creds = context.savedCredentials
        creds.localKataGoConfig = cfg
        context.savedCredentials = creds
        context.savePreferences(creds)
        lastOpponentStrategySummary = mode.displayName
        context.showToast("AI 陪练性格已切换为：\(mode.displayName)")
        context.notify(.settings)
        context.notify(.liveGame)
    }

    private func applyAutoRankAdjustIfNeeded(humanWon: Bool) {
        var cfg = context.localKataGoConfig
        guard cfg.opponentConfig.enableAutoRankAdjust,
              cfg.opponentConfig.mode == .calibratedRank else { return }
        let oldLabel = cfg.opponentConfig.calibratedRankLabel
        cfg.opponentConfig.calibratedRankNumeric = KataGoOpponentStrategy.adjustedRankAfterGame(
            currentRankNumeric: cfg.opponentConfig.calibratedRankNumeric,
            humanWon: humanWon
        )
        let newLabel = cfg.opponentConfig.calibratedRankLabel
        context.localKataGoConfig = cfg
        var creds = context.savedCredentials
        creds.localKataGoConfig = cfg
        context.savedCredentials = creds
        context.savePreferences(creds)
        if oldLabel != newLabel {
            context.showToast("自适应棋力：陪练段位已从 \(oldLabel) 调整为 \(newLabel)")
        }
        context.notify(.settings)
    }

    func triggerLocalGTPMoveIfNeeded() {
        guard playMode == .sandbox,
              let aiColor = localGTPMode.aiColor,
              sandboxNextColor == aiColor,
              !isLocalGTPThinking else { return }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("本地 KataGo 未就绪，无法自动应手", isError: true)
            return
        }

        let size = sandboxEngine.boardSize
        let setupSnapshot = sandboxSetupBlack
        let movesSnapshot = sandboxMoves
        let configSnapshot = context.localKataGoConfig
        let ruleSet = configSnapshot.ruleSet
        let komi = configSnapshot.effectiveKomi(forHandicap: setupSnapshot.count)
        let useSingleProcess = configSnapshot.useSingleEngineForPlay
        let streakSnapshot = localOpponentLowWinrateStreak
        let positionSnapshot = GoAnalysisPosition(
            boardSize: size,
            rules: ruleSet,
            komi: komi,
            setupBlack: setupSnapshot,
            moves: movesSnapshot
        )

        isLocalGTPThinking = true
        let modeBadge = useSingleProcess ? configSnapshot.opponentConfig.mode.shortBadgeName : "GTP"
        liveStatusText = "本地 KataGo (\(aiColor == .black ? "黑" : "白") · \(modeBadge)) 思考中…"
        context.notify(.liveGame)

        localGTPTask?.cancel()
        localGTPTask = Task { [weak self] in
            guard let self else { return }
            let interactiveToken = await self.context.kataGoEngineHub.beginInteractiveWork()
            defer {
                let hub = self.context.kataGoEngineHub
                Task { await hub.endInteractiveWork(interactiveToken) }
            }
            do {
                let point: GoBoardPoint?
                let rawVertex: String
                let preMoveAnalysis: LocalKataGoAnalysisResult?
                var strategySummary = ""
                var updatedStreak = streakSnapshot
                let startedAt = Date()

                if useSingleProcess {
                    let decision = try await KataGoOpponentStrategy.selectOpponentMove(
                        using: self.context.localKataGoAnalysis,
                        position: positionSnapshot,
                        for: aiColor,
                        config: configSnapshot,
                        opponentConfig: configSnapshot.opponentConfig,
                        lowWinrateStreak: streakSnapshot
                    )
                    // Honor entropy-modulated natural think delay (subtracting elapsed compute time)
                    let elapsed = Date().timeIntervalSince(startedAt)
                    let remainingDelay = decision.recommendedDelaySeconds - elapsed
                    if remainingDelay > 0.04 {
                        try await Task.sleep(nanoseconds: UInt64(remainingDelay * 1_000_000_000))
                    }
                    point = decision.point
                    rawVertex = decision.rawVertex
                    preMoveAnalysis = decision.analysis
                    strategySummary = decision.strategySummary
                    updatedStreak = decision.updatedLowWinrateStreak
                } else {
                    let reply = try await self.context.localKataGoGTP.generateMove(
                        boardSize: size,
                        komi: komi,
                        setupBlack: setupSnapshot,
                        moves: movesSnapshot,
                        for: aiColor
                    )
                    point = reply.point
                    rawVertex = reply.rawVertex
                    preMoveAnalysis = nil
                }

                guard !Task.isCancelled else { return }
                self.isLocalGTPThinking = false
                guard self.playMode == .sandbox, self.localGTPMode.aiColor == aiColor,
                      self.sandboxNextColor == aiColor, self.sandboxMoves == movesSnapshot,
                      self.sandboxSetupBlack == setupSnapshot, self.sandboxEngine.boardSize == size else { return }

                self.localOpponentLowWinrateStreak = updatedStreak
                if !strategySummary.isEmpty {
                    self.lastOpponentStrategySummary = strategySummary
                }

                // Store the pre-move analysis we already computed for single-process mode so Δ胜率 is instant
                if let preMoveAnalysis {
                    let preTurn = movesSnapshot.count
                    var preEntry = self.playMoveAnalyses[preTurn] ?? MoveStepAnalysis(
                        turnNumber: preTurn,
                        boardSize: size,
                        move: preTurn > 0 ? movesSnapshot[preTurn - 1] : nil
                    )
                    if (preEntry.local?.visits ?? 0) < preMoveAnalysis.visits {
                        preEntry.local = preMoveAnalysis
                        preEntry.localErrorNote = nil
                        self.playMoveAnalyses[preTurn] = preEntry
                    }
                }

                if rawVertex.lowercased() == "resign" {
                    self.liveStatusText = strategySummary.isEmpty
                        ? "本地 KataGo 投子认输！"
                        : "本地 KataGo 投子认输（\(strategySummary)）"
                    context.sound?.playTurnChime()
                    self.context.showToast("本地 KataGo 认输，恭喜获胜！")
                    self.applyAutoRankAdjustIfNeeded(humanWon: true)
                    self.context.notify(.liveGame)
                    return
                }

                guard point != nil || rawVertex.lowercased() == "pass" else {
                    throw YehuGoError.invalidState("KataGo 返回无效落点 \(rawVertex)")
                }
                let move = try self.commitSandboxMove(at: point)
                let noteSuffix = strategySummary.isEmpty ? "" : " · \(strategySummary)"
                if !move.isPass {
                    self.liveStatusText = "KataGo 落子 \(rawVertex)（第 \(move.index) 手）\(noteSuffix)"
                } else {
                    self.liveStatusText = "KataGo 选择停一手 (PASS)\(noteSuffix)"
                    context.sound?.playTurnChime()
                    // Two consecutive passes -> automatically offer final score counting!
                    if self.sandboxMoves.count >= 2 && self.sandboxMoves[self.sandboxMoves.count - 2].isPass {
                        Task { await self.computeSandboxFinalScore() }
                    }
                }
                if self.isAutoAnalyzeEnabledForCurrentMode {
                    self.schedulePlayDualMoveAnalysis()
                }
                self.context.notify(.liveGame)
            } catch {
                guard !Task.isCancelled else { return }
                self.isLocalGTPThinking = false
                self.liveStatusText = "本地 KataGo 落子失败：\(error.localizedDescription)"
                self.context.showToast(self.liveStatusText, isError: true)
                self.context.notify(.liveGame)
            }
        }
    }

    var playPosition: GoAnalysisPosition {
        let config = context.localKataGoConfig
        if playMode != .sandbox, let snapshot = liveSnapshot {
            return GoAnalysisPosition(snapshot: snapshot, fallbackRules: config.ruleSet, fallbackKomi: config.defaultKomi)
        }
        return GoAnalysisPosition(boardSize: sandboxEngine.boardSize, rules: config.ruleSet,
                                  komi: config.effectiveKomi(forHandicap: sandboxSetupBlack.count),
                                  setupBlack: sandboxSetupBlack, moves: sandboxMoves)
    }

    func runSandboxLocalKataGoAnalysis() async {
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，请在引擎配置中指定可执行文件与权重", isError: true)
            return
        }
        stopPlayPonder()
        let turn = effectiveDisplayedPlayTurn
        let position = playPosition.prefix(turn)
        let boardSize = position.boardSize
        let prefixMoves = position.moves
        let filters = context.makeRegionFilters(rect: playAnalysisRegion, player: position.nextPlayer, boardSize: boardSize)
        let generation = playAnalysisGeneration
        let targetVisits = context.localKataGoConfig.maxVisits
        let reportInterval = context.localKataGoConfig.streamingReportIntervalSeconds
        let includeStdev = context.showOwnershipStdev
        let regionSig = playAnalysisRegion?.signature ?? ""
        let cacheKey = position.cacheKey(config: context.localKataGoConfig, region: regionSig)

        isRunningSandboxLocalAnalysis = true
        liveStatusText = "本地 KataGo 正在深度分析第 \(turn) 手 (\(targetVisits) visits · \(position.rules.rawValue) 贴\(String(format: "%.1f", position.komi)))…"
        context.notify(.liveGame)
        defer {
            isRunningSandboxLocalAnalysis = false
            context.notify(.liveGame)
        }
        do {
            let res = try await context.localKataGoAnalysis.analyzePosition(
                position, maxVisits: targetVisits, includeOwnershipStdev: includeStdev,
                reportDuringSearchEvery: reportInterval > 0 ? reportInterval : nil,
                priority: 10,
                allowMoves: filters,
                deduplicationKey: "play-deep-\(cacheKey)-\(targetVisits)",
                supersedeGroup: "play.interactive",
                onUpdate: { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRunningSandboxLocalAnalysis, self.playAnalysisGeneration == generation else { return }
                        if let existing = self.playMoveAnalyses[turn]?.local,
                           !existing.isDuringSearch,
                           existing.visits >= partial.visits {
                            return
                        }
                        var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                            turnNumber: turn,
                            boardSize: boardSize,
                            move: turn > 0 ? prefixMoves[turn - 1] : nil
                        )
                        entry.local = partial
                        entry.localErrorNote = nil
                        self.playMoveAnalyses[turn] = entry
                        if turn == self.activePlayTurnCount {
                            self.sandboxLocalAnalysis = partial
                        }
                        self.liveStatusText = "深度分析中 (\(partial.visits)/\(targetVisits)) · \(partial.summaryText)"
                        self.context.notify(.liveGame)
                    }
                }
            )
            guard self.playAnalysisGeneration == generation else { return }
            var entry = playMoveAnalyses[turn] ?? MoveStepAnalysis(
                turnNumber: turn,
                boardSize: boardSize,
                move: turn > 0 ? prefixMoves[turn - 1] : nil
            )
            entry.local = res
            entry.localErrorNote = nil
            playMoveAnalyses[turn] = entry
            if turn == activePlayTurnCount {
                sandboxLocalAnalysis = res
            }
            liveStatusText = res.summaryText
            if context.diskAnalysisCacheEnabled {
                await LocalKataGoAnalysisCache.shared.store(key: cacheKey, result: res)
            }
            if isAutoAnalyzeEnabledForCurrentMode && context.localAnalysisEnabled {
                schedulePlayDualMoveAnalysis()
            }
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            context.showToast("本地 KataGo 分析失败：\(error.localizedDescription)", isError: true)
        }
    }

    func currentPlayStageSGF() -> SGFGame {
        if playMode != .sandbox, let snapshot = liveSnapshot {
            let config = context.localKataGoConfig
            return snapshot.sgfGame(fallbackRules: config.ruleSet, fallbackKomi: config.defaultKomi)
        }
        return playPosition.sgf(
            blackPlayer: localGTPMode == .aiBlack ? "KataGo (Local)" : "黑方",
            whitePlayer: localGTPMode == .aiWhite ? "KataGo (Local)" : "白方"
        )
    }

    func exportPlayBoardSGF(to url: URL) throws {
        let raw = currentPlayStageSGF().serialize()
        try raw.write(to: url, atomically: true, encoding: .utf8)
        context.showToast("已导出 SGF：\(url.lastPathComponent)")
    }

    func runSandboxKataGoJudgment() async {
        guard context.remoteAnalysisEnabled else {
            context.showToast("远端 AI 分析已关闭，请先勾选「远端云分析」开启", isError: true)
            return
        }
        let turn = effectiveDisplayedPlayTurn
        let generation = playAnalysisGeneration
        let position = playPosition.prefix(turn)
        let req = position.judgementRequest(uid: context.myUID > 0 ? context.myUID : 10001)
        do {
            let resp = try await context.sdk.ai.requestPositionalJudgement(req)
            guard !Task.isCancelled, generation == playAnalysisGeneration,
                  turn == effectiveDisplayedPlayTurn, position == playPosition.prefix(turn) else { return }
            if turn == activePlayTurnCount {
                sandboxJudgment = resp
            }
            if resp.isSuccess {
                var entry = playMoveAnalyses[turn] ?? MoveStepAnalysis(
                    turnNumber: turn,
                    boardSize: position.boardSize,
                    move: position.moves.last
                )
                entry.remote = RemoteStepEvaluation(turnNumber: turn, response: resp)
                entry.remoteErrorNote = nil
                playMoveAnalyses[turn] = entry
            }
            liveStatusText = resp.summaryText
            if isAutoAnalyzeEnabledForCurrentMode {
                schedulePlayDualMoveAnalysis()
            }
            context.notify(.liveGame)
        } catch {
            context.showToast("远端局势分析失败：\(error.localizedDescription)", isError: true)
        }
    }

    func cancelPendingLiveMove() {
        pendingConfirmCoord = nil
        context.notify(.liveGame)
    }

    func confirmPendingLiveMove() {
        guard let coord = pendingConfirmCoord else { return }
        guard canPlayLiveMove, liveSnapshot?.isEmptyIntersection(x: coord.x, y: coord.y) == true else {
            cancelPendingLiveMove()
            return
        }
        submitLiveAction(.place(coord.x, coord.y))
    }

    func reconnectPendingGameLock() async {
        guard let roomKey = pendingActiveGameLock else { return }
        pendingActiveGameLock = nil
        await enterLivePlayingRoom(roomKey: roomKey)
        if let session = liveSession {
            _ = try? await session.reconnectGame()
        }
        context.notify(.liveGame)
    }

    func dismissPendingGameLock() {
        pendingActiveGameLock = nil
        context.notify(.liveGame)
    }

    func handlePlayBoardClick(x: Int, y: Int) {
        switch playMode {
        case .sandbox:
            playSandboxIntersection(x: x, y: y)
        case .livePlaying:
            guard canPlayLiveMove, liveSnapshot?.isEmptyIntersection(x: x, y: y) == true else { return }
            if context.requireMoveConfirm {
                if let prev = pendingConfirmCoord, prev.x == x, prev.y == y {
                    confirmPendingLiveMove()
                } else {
                    pendingConfirmCoord = (x, y)
                    context.notify(.liveGame)
                }
                return
            }
            submitLiveAction(.place(x, y))
        case .spectating:
            break
        }
    }

    @discardableResult
    private func submitLiveAction(_ action: LiveAction) -> Task<Void, Never>? {
        guard action == .resign ? canResignLiveGame : canPlayLiveMove,
              let session = liveSession, let snapshot = liveSnapshot else { return nil }
        liveMoveSubmissionID &+= 1
        let submissionID = liveMoveSubmissionID
        inFlightLiveAction = action
        pendingConfirmCoord = nil
        if case let .place(x, y) = action, let color = snapshot.myColor.goColor {
            submittingLiveMove = BoardStonePreview(x: x, y: y, color: color)
        }
        context.notify(.liveGame)
        return Task {
            defer {
                if liveMoveSubmissionID == submissionID {
                    clearPendingLiveMoveSubmission()
                    context.notify(.liveGame)
                }
            }
            guard liveMoveSubmissionID == submissionID, liveSession === session,
                  context.isConnectedFGW else { return }
            do {
                guard let result = try await action.send(to: session, expecting: snapshot),
                      liveMoveSubmissionID == submissionID, liveSession === session,
                      context.isConnectedFGW else { return }
                if result != 0 {
                    let message = FoxRoomErrorFormatter.describe(result)
                    liveStatusText = message
                    context.showToast("\(action.title)失败：\(message)", isError: true)
                    return
                }
                switch action {
                case .pass: liveStatusText = "已停一手"
                case .resign: context.showToast("已认输")
                case .place: break
                }
                context.notify(.liveGame)
                // A successful reply can precede the move or game-end push.
                try await Task.sleep(for: .seconds(3))
                guard liveMoveSubmissionID == submissionID, liveSession === session,
                      context.isConnectedFGW else { return }
                _ = try? await session.syncEnvironment()
            } catch {
                guard liveMoveSubmissionID == submissionID, liveSession === session,
                      context.isConnectedFGW, !Task.isCancelled else { return }
                liveStatusText = error.localizedDescription
                context.showToast("\(action.title)失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func sendLiveRematch() async {
        guard let session = liveSession else { return }
        do {
            let code = try await session.requestRematch()
            if code == 0 {
                liveStatusText = "已向对手发起再来一局邀请"
                context.showToast("已发起再来一局邀请")
            } else {
                let msg = FoxRoomErrorFormatter.describe(code)
                liveStatusText = msg
                context.showToast(msg, isError: true)
            }
        } catch {
            context.showToast("再来一局失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func answerLiveRematch(accept: Bool) async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.answerRematch(accept: accept)
            context.showToast(accept ? "已同意再来一局" : "已拒绝再来一局")
        } catch {
            context.showToast("应答再来一局失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func sendLivePass() async {
        await submitLiveAction(.pass)?.value
    }

    func sendLiveUndo() async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.requestUndo()
            liveStatusText = "已向对手发起悔棋申请"
            context.showToast("已发起悔棋申请")
        } catch {
            context.showToast("悔棋失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func answerLiveUndo(accept: Bool) async {
        guard let session = liveSession else { return }
        _ = try? await session.answerUndo(accept: accept)
        context.notify(.liveGame)
    }

    func sendLiveScoring() async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.requestScoring()
            context.showToast("已发起点目申请")
        } catch {
            context.showToast("申请点目失败：\(error.localizedDescription)", isError: true)
        }
    }

    func answerLiveScoring(accept: Bool) async {
        guard let session = liveSession else { return }
        _ = try? await session.answerScoring(accept: accept)
        context.notify(.liveGame)
    }

    func sendLiveDraw() async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.requestDraw()
            context.showToast("已发起和棋申请")
        } catch {
            context.showToast("和棋申请失败：\(error.localizedDescription)", isError: true)
        }
    }

    func answerLiveDraw(accept: Bool) async {
        guard let session = liveSession else { return }
        _ = try? await session.answerDraw(accept: accept)
        context.notify(.liveGame)
    }

    func sendLiveJudgment() async {
        guard let session = liveSession else { return }
        do {
            let code = try await session.requestJudgmentForms()
            if code == 0 {
                context.showToast("已请求盘面形势判断")
            } else {
                context.showToast("形势判断返回：\(FoxRoomErrorFormatter.describe(code))", isError: true)
            }
        } catch {
            context.showToast("形势判断失败：\(error.localizedDescription)", isError: true)
        }
    }

    func sendLiveAIJudge() async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.requestAIJudge()
            context.showToast("已申请 AI 裁判介入")
        } catch {
            context.showToast("AI 裁判请求失败：\(error.localizedDescription)", isError: true)
        }
    }

    func sendLiveResign(in room: GameRoomKey) async {
        guard liveSnapshot?.roomKey == room else { return }
        await submitLiveAction(.resign)?.value
    }

    func syncLiveCountdown() async {
        guard let session = liveSession else { return }
        do {
            let resp = try await session.syncCountdown()
            if resp.result == 0 {
                context.showToast("已同步双方权威计时")
            } else {
                context.showToast("同步计时返回：\(FoxRoomErrorFormatter.describe(resp.result))", isError: true)
            }
        } catch {
            context.showToast("同步计时失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func sendLiveForceCalculate() async {
        guard let session = liveSession else { return }
        do {
            let code = try await session.forceCalculate()
            if code == 0 {
                context.showToast("已发起强制点目")
            } else {
                context.showToast("强制点目：\(FoxRoomErrorFormatter.describe(code))", isError: true)
            }
        } catch {
            context.showToast("强制点目失败：\(error.localizedDescription)", isError: true)
        }
    }

    func sendLiveAdmitWin() async {
        guard let session = liveSession else { return }
        do {
            let resp = try await session.requestAdmitWin()
            if resp.result == 0 {
                liveStatusText = "已向对手发起劝降请求（剩余 \(resp.remainCount) 次）"
                context.showToast("已发起劝降请求")
            } else {
                let msg = resp.reasonDesc.isEmpty ? FoxRoomErrorFormatter.describe(resp.result) : resp.reasonDesc
                context.showToast("劝降失败：\(msg)", isError: true)
            }
        } catch {
            context.showToast("发起劝降失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func answerLiveAdmitWin(accept: Bool) async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.answerAdmitWin(accept: accept)
            context.showToast(accept ? "已同意认输结局" : "已拒绝劝降，继续对局")
        } catch {
            context.showToast("应答劝降失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func cancelLiveRematch() async {
        guard let session = liveSession else { return }
        do {
            _ = try await session.cancelRematch()
            liveStatusText = "已取消再来一局请求"
            context.showToast("已取消再来一局")
        } catch {
            context.showToast("取消再来一局失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func selectLiveCapitalMulti(_ multiTimes: Int32) async {
        guard let session = liveSession else { return }
        do {
            let resp = try await session.selectCapitalMulti(multiTimes: multiTimes)
            if resp.result == 0 {
                context.showToast("已选择 \(multiTimes) 倍押注")
            } else {
                context.showToast("选择倍率失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .gameplay))", isError: true)
            }
        } catch {
            context.showToast("倍率请求失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func leaveActiveRoomBackToSandbox() async {
        saveActiveRoomAnalysisToCache()
        clearPendingLiveMoveSubmission()
        await spectate?.leaveActiveRoom()
        lastAnalyzedLiveRoomKey = nil
        lastAnalyzedLiveGameNo = 0
        lastAnalyzedLivePosition = nil
        await liveSession?.reset()
        playMode = .sandbox
        resetPlayAnalysisSession()
        restoreSandboxAnalysisFromCache()
        if isAutoAnalyzeEnabledForCurrentMode {
            schedulePlayDualMoveAnalysis()
        }
        liveStatusText = "已返回本地棋盘"
        _ = try? await context.sdk.social.reportOnlineState(.online)
        context.notify(.liveGame, .chat)
    }

    // MARK: - Matchmaking, AI Sparring & Friend Invites

    func refreshFieldOnlineCounts() async {
        guard context.isConnectedFGW else { return }
        if let resp = try? await context.sdk.matchmaking.fetchFieldOnlineCounts() {
            fieldOnlineCounts = resp.fields
            lastFieldOnlineCountsLoadedAt = Date()
            context.notify(.liveGame)
        }
        if fieldConfigs.isEmpty, let cfgResp = try? await context.sdk.matchmaking.fetchFieldConfigs() {
            fieldConfigs = cfgResp.fields
            context.notify(.liveGame)
        }
        if let selCfg = try? await context.sdk.homePage.fetchFieldSelectionPageConfig(), selCfg.result == 0 {
            fieldSelectionBottomType = selCfg.bottomShowType
        }
        if let aiQuota = try? await context.sdk.ai.fetchAgainstAICount(uid: context.myUID) {
            playAgainstAICount = aiQuota
            lastFieldOnlineCountsLoadedAt = Date()
            context.notify(.liveGame)
        }
    }

    func refreshFieldOnlineCountsIfNeeded() async {
        guard context.isConnectedFGW, isFieldOnlineCountsStale else { return }
        await refreshFieldOnlineCounts()
    }

    func toggleAutoMatch() async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号后再开始匹配", isError: true)
            return
        }
        if isAutoMatching {
            try? await context.sdk.matchmaking.cancelAutoMatch()
            isAutoMatching = false
            pendingMatchConfirm = nil
            liveStatusText = "已取消自动匹配"
            context.notify(.liveGame)
            return
        }
        do {
            // In FoxWQ `CheckFieldPermissionResponse`, `permission == 1` means allowed, `permission == 0` means denied.
            if let permResp = try? await context.sdk.matchmaking.checkFieldPermission(fieldIDs: [selectedMatchField.rawValue]),
               let fieldPerm = permResp.permissions.first(where: { $0.fieldID == selectedMatchField.rawValue }),
               fieldPerm.permission == 0 {
                let reason = fieldPerm.reasonDesc.isEmpty
                    ? "当前账号暂不满足【\(selectedMatchField.displayName)】准入条件 (perm=\(fieldPerm.permission))"
                    : fieldPerm.reasonDesc
                liveStatusText = reason
                context.showToast(reason, isError: true)
                context.notify(.liveGame)
                return
            }
            let resp = try await context.sdk.matchmaking.startAutoMatch(
                fieldID: selectedMatchField.rawValue,
                onlyAdjoinGrade: onlyAdjoinGrade
            )
            if resp.result == 0 {
                isAutoMatching = true
                liveStatusText = "正在匹配【\(selectedMatchField.displayName)】对手…"
                context.showToast("已加入匹配队列")
                if let key = resp.roomKey, key.roomID > 0 {
                    isAutoMatching = false
                    await enterLivePlayingRoom(roomKey: key)
                }
            } else {
                liveStatusText = resp.resultDescription
                context.showToast(resp.resultDescription, isError: true)
            }
        } catch {
            context.showToast("匹配请求失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func answerAutoMatchConfirm(accept: Bool) async {
        guard let confirm = pendingMatchConfirm else { return }
        pendingMatchConfirm = nil
        do {
            try await context.sdk.matchmaking.answerAutoMatchConfirm(
                inviterID: confirm.inviterID,
                sessionID: confirm.sessionID,
                accept: accept
            )
            if !accept {
                isAutoMatching = false
                liveStatusText = "已拒绝对局确认"
            } else {
                liveStatusText = "已接受匹配，等待双方进入棋室…"
            }
        } catch {
            context.showToast("应答匹配失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func startAISparring(aiGrade: Int32, boardSize: Int32, color: ProtoStoneColor, mainMinutes: Int32) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        // Leave any active spectating room first so the live session is clean for the AI game.
        if spectate?.activeSpectatingRoom != nil {
            await leaveActiveRoomBackToSandbox()
        }
        let req = PlayAgainstAIRequest(
            uid: context.myUID,
            grade: aiGrade,
            boardSize: boardSize,
            color: color.rawValue
        )
        do {
            let resp = try await context.sdk.ai.startGameAgainstAI(req)
            if resp.result == 0 {
                context.showToast("已开启 AI 切磋（\(FoxRankFormatter.formatGrade(Int(aiGrade)))），正在进入棋室…")
                liveStatusText = "正在进入 AI 对局…"
                if let key = resp.roomKey, key.isValid {
                    await enterLivePlayingRoom(roomKey: key)
                }
            } else if resp.result == 108002 {
                // NEC_PLAYER_ALREADY_IN_GAME: auto-query game lock and reconnect into the active game.
                if let lockResp = try? await context.sdk.matchmaking.queryActiveGameLock(),
                   let lockedKey = lockResp.activeRoomKey, lockedKey.isValid {
                    pendingActiveGameLock = lockedKey
                    context.showToast("检测到您已有进行中的对局，正在自动返回棋室…")
                    liveStatusText = "正在恢复进行中的对局…"
                    await enterLivePlayingRoom(roomKey: lockedKey)
                } else {
                    let msg = FoxRoomErrorFormatter.describe(resp.result)
                    liveStatusText = msg
                    context.showToast("AI 对局启动失败：\(msg)", isError: true)
                }
            } else {
                let msg = FoxRoomErrorFormatter.describe(resp.result)
                liveStatusText = msg
                context.showToast("AI 对局启动失败：\(msg) (code=\(resp.result))", isError: true)
            }
        } catch {
            context.showToast("AI 对局失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    // MARK: - Friend / Lobby Player Invitations (`RM_INVITE_PLAYER_REQUEST = 100133`)

    func inviteEligibility(for targetUID: Int64, status: LobbyPlayerStatus?) -> InviteEligibility {
        guard context.isConnectedFGW else {
            return .disabled(reason: "请先登录野狐账号")
        }
        guard targetUID > 0, targetUID != context.myUID else {
            return .disabled(reason: "不能向自己发送对弈邀请")
        }
        if playMode == .livePlaying && liveSnapshot?.isGameOver != true {
            return .disabled(reason: "你正在在线对局中，无法发起约战")
        }
        if isAutoMatching {
            return .disabled(reason: "正在自动匹配中，请先取消匹配")
        }
        switch status {
        case .playing:
            return .disabled(reason: "对方正在对局中")
        case .matchOfflining:
            return .disabled(reason: "对方当前离线或暂不接受邀请")
        case .idle, .watching, .none:
            return .eligible
        @unknown default:
            return .eligible
        }
    }

    func updateSavedInviteRulePreset(_ preset: SavedInviteRulePreset) {
        savedInviteRulePreset = preset
        context.savedCredentials.savedInviteRulePreset = preset
        context.savePreferences(context.savedCredentials)
    }

    func clearOutgoingInvite() {
        outgoingInviteCountdownTask?.cancel()
        outgoingInviteCountdownTask = nil
        outgoingInvite = nil
    }

    private func startOutgoingInviteCountdown(_ invite: OutgoingGameInvite) {
        clearOutgoingInvite()
        outgoingInvite = invite
        let sessionID = invite.sessionID
        let targetName = invite.targetName
        outgoingInviteCountdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard var current = self.outgoingInvite, current.sessionID == sessionID else { return }
                if current.remainingSeconds <= 1 {
                    self.clearOutgoingInvite()
                    self.inviteLookupSummary = "向 \(targetName) 的约战邀请已超时"
                    self.context.showToast("向 \(targetName) 的约战邀请已超时", isError: true)
                    self.context.notify(.liveGame)
                    return
                }
                current.remainingSeconds -= 1
                self.outgoingInvite = current
                self.context.notify(.liveGame)
            }
        }
    }

    @discardableResult
    func invitePlayer(target: InviteTargetPlayer, preset: SavedInviteRulePreset) async -> Bool {
        if case .disabled(let reason) = inviteEligibility(for: target.uid, status: target.status) {
            context.showToast(reason, isError: true)
            return false
        }

        // Cancel any previous pending invite cleanly before issuing a new one.
        if let previous = outgoingInvite {
            try? await context.sdk.matchmaking.cancelInvite(sessionID: previous.sessionID)
            clearOutgoingInvite()
        }

        updateSavedInviteRulePreset(preset)
        let rule = preset.toProtoGameRule(myUID: context.myUID, targetUID: target.uid)
        let negotiation = ClientNegotiationInfo(
            inviterName: context.myNickname,
            inviterUID: context.myUID,
            inviteeName: target.displayName,
            inviteeUID: target.uid,
            currentNegotiationCount: 1,
            inviterGrade: context.myGrade,
            inviteeGrade: target.grade,
            isInviterSupportModifyRule: true,
            isInviterSupportMoreTimeOptions: true,
            isInviterSupportJudgeSituation: true,
            isInviterSupportResearch: true
        )

        do {
            let resp = try await context.sdk.matchmaking.invitePlayer(
                targetUID: target.uid,
                rule: rule,
                negotiationInfo: negotiation,
                fieldID: nil
            )
            if resp.result == 0 {
                let expire: Int32 = resp.expireSeconds > 0 ? Int32(min(resp.expireSeconds, Int64(Int32.max))) : 60
                let invite = OutgoingGameInvite(
                    sessionID: resp.sessionID,
                    targetUID: target.uid,
                    targetName: target.displayName,
                    targetRank: target.rankDisplay,
                    targetGrade: target.grade,
                    rule: rule,
                    roomCode: resp.roomCode,
                    sentAt: Date(),
                    expireSeconds: expire,
                    remainingSeconds: expire
                )
                startOutgoingInviteCountdown(invite)
                let codeSuffix = resp.roomCode.isEmpty ? "" : " · 邀请码 \(resp.roomCode)"
                inviteLookupSummary = "已向 \(target.displayName) 发送约战（\(rule.summaryText)\(codeSuffix)）"
                liveStatusText = "等待 \(target.displayName) 应答约战…"
                context.appendLog("发送约战邀请 target=\(target.displayName)(\(target.uid)) session=\(resp.sessionID) rule=\(rule.summaryText)")
                context.showToast("已向 \(target.displayName) 发送约战邀请")
                context.notify(.liveGame)
                return true
            } else {
                let reason = FoxRoomErrorFormatter.describe(resp.result)
                inviteLookupSummary = "向 \(target.displayName) 约战失败：\(reason)"
                context.showToast("约战邀请失败：\(reason)", isError: true)
                context.notify(.liveGame)
                return false
            }
        } catch {
            inviteLookupSummary = "发送约战失败：\(error.localizedDescription)"
            context.showToast("发送约战失败：\(error.localizedDescription)", isError: true)
            context.notify(.liveGame)
            return false
        }
    }

    func inviteFriend(targetUID: Int64, boardSize: Int32, mainMinutes: Int32) async {
        var preset = savedInviteRulePreset
        preset.boardSize = boardSize
        preset.mainMinutes = mainMinutes
        let target = InviteTargetPlayer(uid: targetUID, displayName: "棋友 \(targetUID)")
        _ = await invitePlayer(target: target, preset: preset)
    }

    func cancelActiveInvite() async {
        guard context.isConnectedFGW, let current = outgoingInvite else { return }
        let sessionID = current.sessionID
        let targetName = current.targetName
        do {
            try await context.sdk.matchmaking.cancelInvite(sessionID: sessionID)
            clearOutgoingInvite()
            inviteLookupSummary = "已取消对 \(targetName) 的约战邀请（会话 #\(sessionID)）"
            context.showToast("已取消对 \(targetName) 的约战邀请")
        } catch {
            context.showToast("取消约战失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func formatRuleConfirmSummary(_ confirm: GameRuleConfirmNotify) -> RuleConfirmDisplayInfo {
        let neg = confirm.negotiationInfo
        let oppUser = confirm.inviteUsers.first(where: { $0.uid != context.myUID })
        let oppUID: Int64 = {
            if confirm.requesterUID > 0 && confirm.requesterUID != context.myUID {
                return confirm.requesterUID
            }
            if let opp = oppUser, opp.uid > 0 { return opp.uid }
            if let neg {
                return neg.inviterUID == context.myUID ? neg.inviteeUID : neg.inviterUID
            }
            return confirm.requesterUID
        }()
        let oppName: String = {
            if let opp = oppUser, !opp.nickname.isEmpty { return opp.nickname }
            if let neg {
                if neg.inviterUID == oppUID, !neg.inviterName.isEmpty { return neg.inviterName }
                if neg.inviteeUID == oppUID, !neg.inviteeName.isEmpty { return neg.inviteeName }
            }
            return oppUID > 0 ? "棋友 \(oppUID)" : "对手"
        }()
        let oppGrade: Int32 = {
            if let opp = oppUser, opp.grade != 0 { return opp.grade }
            if let neg {
                if neg.inviterUID == oppUID, neg.inviterGrade != 0 { return neg.inviterGrade }
                if neg.inviteeUID == oppUID, neg.inviteeGrade != 0 { return neg.inviteeGrade }
            }
            return 0
        }()
        let oppRank = oppGrade != 0 ? FoxRankFormatter.formatGrade(Int(oppGrade)) : ""
        let rankTag = oppRank.isEmpty ? "" : "（\(oppRank)）"
        let roundNum = max(1, Int(neg?.currentNegotiationCount ?? 1))
        let roundTag = roundNum > 1 ? " · 第\(roundNum)轮协商" : ""
        let title = "收到 \(oppName)\(rankTag) 的约战邀请\(roundTag)"

        var detailParts: [String] = []
        if let rule = confirm.rule {
            detailParts.append(rule.summaryText)
            if rule.blackUID == context.myUID && context.myUID > 0 {
                detailParts.append("你执黑")
            } else if rule.whiteUID == context.myUID && context.myUID > 0 {
                detailParts.append("你执白")
            } else if rule.blackUID == 0 && rule.whiteUID == 0 {
                detailParts.append("猜先")
            }
        }
        if confirm.timeoutSeconds > 0 {
            detailParts.append("限时 \(confirm.timeoutSeconds)s")
        }
        let detail = detailParts.isEmpty
            ? "确认规则后将自动进入在线对局房间。"
            : detailParts.joined(separator: " · ")

        return RuleConfirmDisplayInfo(
            opponentUID: oppUID,
            opponentName: oppName,
            opponentRank: oppRank,
            title: title,
            detail: detail,
            canChangeRule: confirm.canChangeRule
        )
    }

    @discardableResult
    func proposeChangedGameRule(for confirm: GameRuleConfirmNotify, preset: SavedInviteRulePreset) async -> Bool {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return false
        }
        updateSavedInviteRulePreset(preset)
        let info = formatRuleConfirmSummary(confirm)
        let newRule = preset.toProtoGameRule(myUID: context.myUID, targetUID: info.opponentUID)

        var updatedNeg = confirm.negotiationInfo ?? ClientNegotiationInfo(
            inviterName: info.opponentName,
            inviterUID: info.opponentUID,
            inviteeName: context.myNickname,
            inviteeUID: context.myUID
        )
        updatedNeg.currentNegotiationCount = max(1, updatedNeg.currentNegotiationCount) + 1
        updatedNeg.rawData = Data()

        do {
            let code = try await context.sdk.matchmaking.changeGameRule(
                sessionID: confirm.sessionID,
                rule: newRule,
                negotiationInfo: updatedNeg
            )
            if code == 0 {
                if pendingRuleConfirm?.sessionID == confirm.sessionID {
                    pendingRuleConfirm = nil
                }
                let waitSec = confirm.timeoutSeconds > 0 ? confirm.timeoutSeconds : 60
                startOutgoingInviteCountdown(
                    OutgoingGameInvite(
                        sessionID: confirm.sessionID,
                        targetUID: info.opponentUID,
                        targetName: info.opponentName,
                        targetRank: info.opponentRank,
                        targetGrade: 0,
                        rule: newRule,
                        roomCode: "",
                        sentAt: Date(),
                        expireSeconds: waitSec,
                        remainingSeconds: waitSec
                    )
                )
                inviteLookupSummary = "已向 \(info.opponentName) 回发修改规则（\(newRule.summaryText)）"
                context.showToast("已发送修改后的规则提议，等待对手确认")
                context.notify(.liveGame)
                return true
            } else {
                let reason = FoxRoomErrorFormatter.describe(code)
                context.showToast("提交修改规则失败：\(reason)", isError: true)
                context.notify(.liveGame)
                return false
            }
        } catch {
            context.showToast("提交修改规则失败：\(error.localizedDescription)", isError: true)
            context.notify(.liveGame)
            return false
        }
    }

    func answerGameRuleConfirm(accept: Bool) async {
        guard context.isConnectedFGW, let confirm = pendingRuleConfirm else { return }
        pendingRuleConfirm = nil
        do {
            let code = try await context.sdk.matchmaking.answerGameRule(
                sessionID: confirm.sessionID,
                accept: accept,
                rule: confirm.rule,
                negotiationInfo: confirm.negotiationInfo
            )
            if code == 0 {
                context.showToast(accept ? "已同意对局规则，等待开局…" : "已拒绝该规则提议")
            } else {
                context.showToast("规则应答返回：\(FoxRoomErrorFormatter.describe(code))", isError: true)
            }
        } catch {
            context.showToast("应答规则失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func answerAutoInviteMakeRule(accept: Bool, rule: ProtoGameRule = ProtoGameRule()) async {
        guard context.isConnectedFGW, let pending = pendingAutoInviteMakeRule else { return }
        pendingAutoInviteMakeRule = nil
        do {
            if accept {
                let opponentUID = pending.inviteUsers.first(where: { $0.uid != context.myUID })?.uid ?? 0
                let resp = try await context.sdk.matchmaking.submitAutoInviteMakeRule(
                    sessionID: pending.sessionID,
                    inviteeUID: opponentUID,
                    rule: rule
                )
                if resp.result == 0 {
                    context.showToast("已提交对局规则，等待对手确认")
                } else {
                    context.showToast("提交规则失败：\(FoxRoomErrorFormatter.describe(resp.result))", isError: true)
                }
            } else {
                _ = try await context.sdk.matchmaking.cancelAutoInviteMakeRule(sessionID: pending.sessionID)
                context.showToast("已取消匹配规则协商")
            }
        } catch {
            context.showToast("规则协商失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    // MARK: - Challenge Manager (`CHALLENGE_MGR = 30070`)

    func loadActiveChallengeRoom(clientHandleType: Int32 = 0) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        isLoadingChallenge = true
        context.notify(.liveGame)
        defer {
            isLoadingChallenge = false
            context.notify(.liveGame)
        }
        do {
            let info = try await context.sdk.matchmaking.fetchChallengeRoomInfo(clientHandleType: clientHandleType)
            challengeRoomInfo = info
            challengeRemainSeconds = info.remainTimeSeconds
            if let rk = info.roomKey, rk.isValid {
                if let st = try? await context.sdk.matchmaking.fetchChallengeUserState(roomKey: rk) {
                    challengeUserState = st.state
                }
                if let cnt = try? await context.sdk.matchmaking.fetchChallengeRegisterCount(roomKey: rk) {
                    challengeRegisterCount = cnt.count
                }
                if let list = try? await context.sdk.matchmaking.fetchChallengeRegisterList(roomKey: rk) {
                    challengeRegisterList = list.users
                    challengeSubscribedRoomKey = rk
                }
                if let rem = try? await context.sdk.matchmaking.fetchChallengeNextGameRemainTime(roomKey: rk) {
                    challengeRemainSeconds = rem.remainTimeSeconds
                }
                if let prob = try? await context.sdk.matchmaking.fetchChallengeSelectedProbability(roomKey: rk) {
                    challengeSelectedProbability = prob.probability
                }
                inviteLookupSummary = "挑战赛房间 #\(rk.roomID) · 围观 \(info.obMemberCount) 人 · 已报名 \(challengeRegisterCount) 人"
            } else {
                inviteLookupSummary = info.result == 0 ? "当前暂无进行中的擂台挑战赛" : "查询挑战赛失败：\(FoxRoomErrorFormatter.describe(info.result, domain: .roomAndInvite))"
            }
        } catch {
            context.showToast("查询挑战赛失败：\(error.localizedDescription)", isError: true)
        }
    }

    func registerActiveChallenge() async {
        guard context.isConnectedFGW, let rk = challengeRoomInfo?.roomKey, rk.isValid else {
            context.showToast("当前无可报名的挑战赛房间", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.matchmaking.registerChallenge(roomKey: rk)
            if resp.result == 0 {
                challengeUserState = .registered
                context.showToast("已成功报名挑战赛队列")
                await loadActiveChallengeRoom()
            } else {
                let msg = resp.resultDesc.isEmpty ? "报名失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .roomAndInvite))" : resp.resultDesc
                context.showToast(msg, isError: true)
            }
        } catch {
            context.showToast("报名挑战赛失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func unregisterActiveChallenge() async {
        guard context.isConnectedFGW, let rk = challengeRoomInfo?.roomKey, rk.isValid else { return }
        do {
            let resp = try await context.sdk.matchmaking.unregisterChallenge(roomKey: rk)
            if resp.result == 0 {
                challengeUserState = .unregistered
                context.showToast("已退出挑战赛报名队列")
                await loadActiveChallengeRoom()
            } else {
                context.showToast("取消报名失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .roomAndInvite))", isError: true)
            }
        } catch {
            context.showToast("取消报名失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func setChallengeNoDisturb(allowNotify: Bool) async {
        guard context.isConnectedFGW else { return }
        do {
            let code = try await context.sdk.matchmaking.setChallengeNoDisturb(allowNotify: allowNotify)
            if code == 0 {
                challengeAllowNotify = allowNotify
                context.showToast(allowNotify ? "已开启挑战赛开赛提醒" : "已开启挑战赛免打扰")
            } else {
                context.showToast("设置免打扰失败：\(FoxRoomErrorFormatter.describe(code, domain: .roomAndInvite))", isError: true)
            }
        } catch {
            context.showToast("设置挑战赛提醒失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func unsubscribeChallengeList() async {
        guard let rk = challengeSubscribedRoomKey else { return }
        challengeSubscribedRoomKey = nil
        guard context.isConnectedFGW else { return }
        _ = try? await context.sdk.matchmaking.unsubscribeChallengeRegisterList(roomKey: rk)
    }

    private func handleChallengePush(_ event: ChallengePushNotify) {
        switch event.kind {
        case .started:
            context.showToast("擂台挑战赛已开启！")
        case .ended:
            challengeUserState = .challengeOver
            context.showToast("当前擂台挑战赛已结束")
        case .userState(let uid, let state):
            if uid == context.myUID || uid == 0 {
                challengeUserState = state
            }
        case .registerCount(let cnt):
            challengeRegisterCount = cnt
        case .registerListDelta(let cnt, let op, let user):
            challengeRegisterCount = cnt
            if let user, user.uid > 0 {
                switch op {
                case .add:
                    if let idx = challengeRegisterList.firstIndex(where: { $0.uid == user.uid }) {
                        challengeRegisterList[idx] = user
                    } else {
                        challengeRegisterList.append(user)
                    }
                case .remove:
                    challengeRegisterList.removeAll { $0.uid == user.uid }
                case .userInfoChange:
                    if let idx = challengeRegisterList.firstIndex(where: { $0.uid == user.uid }) {
                        challengeRegisterList[idx] = user
                    }
                @unknown default:
                    break
                }
            }
        case .nextGameRemainTime(let rem, _):
            challengeRemainSeconds = rem
        case .selectedProbability(let prob):
            challengeSelectedProbability = prob
        @unknown default:
            break
        }
        context.notify(.liveGame)
    }

    func fetchChallengeRoomInfo(roomID: Int64) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.matchmaking.fetchChallengeRoomInfo(roomID: roomID)
            if resp.result == 0 {
                let roomSummary = resp.roomKey.map { "\($0.serverType)/\($0.serverID)/\($0.roomID)" } ?? "无房间键"
                inviteLookupSummary = "挑战房 #\(roomID) · \(roomSummary) · 围观 \(resp.obMemberCount) 人 · 剩余 \(resp.remainTimeSeconds)s"
                context.showToast(inviteLookupSummary)
            } else {
                inviteLookupSummary = "查询挑战房 #\(roomID) 失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .roomAndInvite))"
                context.showToast(inviteLookupSummary, isError: true)
            }
        } catch {
            context.showToast("查询挑战房失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    func lookupInviteRoomCode(_ code: String) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        do {
            let resp = try await context.sdk.matchmaking.lookupInviteRoomCode(cleaned)
            if resp.result == 0 {
                lastLookedUpRoomCode = cleaned
                lastLookedUpRoomSessionID = resp.sessionID
                lastLookedUpRoomRule = resp.rule
                inviteLookupSummary = "邀请码有效 · 会话 #\(resp.sessionID) · 棋盘 \(resp.rule?.boardSize ?? 19) 路（可点击「一键加入约战」）"
            } else {
                lastLookedUpRoomCode = ""
                lastLookedUpRoomSessionID = 0
                lastLookedUpRoomRule = nil
                inviteLookupSummary = "邀请码无效：\(FoxRoomErrorFormatter.describe(resp.result, domain: .roomAndInvite))"
            }
            context.showToast(inviteLookupSummary, isError: resp.result != 0)
        } catch {
            context.showToast("查询邀请码失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    /// Looks up a 6-digit invite room code and immediately accepts the invitation rule to enter the match room.
    func joinInviteRoomCode(_ code: String) async {
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            context.showToast("请输入 6 位邀请码", isError: true)
            return
        }
        do {
            let lookupResp = try await context.sdk.matchmaking.lookupInviteRoomCode(cleaned)
            guard lookupResp.result == 0, lookupResp.sessionID > 0 else {
                let errText = FoxRoomErrorFormatter.describe(lookupResp.result, domain: .roomAndInvite)
                inviteLookupSummary = "加入邀请码失败：\(errText)"
                context.showToast(inviteLookupSummary, isError: true)
                context.notify(.liveGame)
                return
            }
            lastLookedUpRoomCode = cleaned
            lastLookedUpRoomSessionID = lookupResp.sessionID
            lastLookedUpRoomRule = lookupResp.rule
            let answerCode = try await context.sdk.matchmaking.answerGameRule(
                sessionID: lookupResp.sessionID,
                accept: true,
                rule: lookupResp.rule
            )
            if answerCode == 0 {
                inviteLookupSummary = "已接受邀请码 \(cleaned)（会话 #\(lookupResp.sessionID)），正在进入对局室…"
                context.showToast(inviteLookupSummary)
            } else {
                let errText = FoxRoomErrorFormatter.describe(answerCode, domain: .roomAndInvite)
                inviteLookupSummary = "应战失败：\(errText)"
                context.showToast(inviteLookupSummary, isError: true)
            }
        } catch {
            context.showToast("邀请码加入失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.liveGame)
    }

    /// Automatically archives finished online games to Application Support SGF storage
    /// and optionally enqueues them for background KataGo full-game review.
    func handleFinishedOnlineGameAutomation(snapshot: LiveGameSnapshot) {
        guard playMode == .livePlaying, !snapshot.moves.isEmpty else { return }
        if let rk = snapshot.roomKey, lastAutoSavedRoomID == rk.roomID { return }
        lastAutoSavedRoomID = snapshot.roomKey?.roomID

        let config = context.localKataGoConfig
        let sgf = snapshot.sgfGame(fallbackRules: config.ruleSet, fallbackKomi: config.defaultKomi)
        let blackName = sgf.blackPlayer.isEmpty ? "黑方" : sgf.blackPlayer
        let whiteName = sgf.whitePlayer.isEmpty ? "白方" : sgf.whitePlayer
        let outcome = sgf.result.isEmpty ? "已终局" : sgf.result
        let title = "\(blackName) vs \(whiteName) · \(outcome)"

        if context.autoSaveFinishedGames {
            if let savedURL = Self.autoSaveSGF(sgf, uid: context.myUID) {
                lastAutoSavedGameURL = savedURL
                context.appendLog("终局棋谱已自动存档：\(savedURL.path)")
                context.showToast("终局棋谱已自动存档：\(savedURL.lastPathComponent)")
            }
        }

        if context.autoQueueFinishedGameReview {
            context.onAutoQueueFinishedGame?(sgf, title)
            context.appendLog("终局棋谱已自动加入后台 KataGo 复盘队列：\(title)")
        }

        if NSApp?.isActive == false {
            context.notifications.deliver(
                kind: .gameFinished,
                title: "对局结束",
                body: "\(blackName) vs \(whiteName)：\(outcome)",
                identifier: "finished.\(snapshot.roomKey?.roomID ?? 0)",
                userInfo: [:]
            )
        }
    }

    static func autoSavedGamesDirectory(uid: Int64) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let scope = uid > 0 ? "uid_\(uid)" : "guest"
        return base
            .appendingPathComponent("OpenFoxGo", isDirectory: true)
            .appendingPathComponent("Games", isDirectory: true)
            .appendingPathComponent(scope, isDirectory: true)
    }

    @discardableResult
    static func autoSaveSGF(_ sgf: SGFGame, uid: Int64, directoryOverride: URL? = nil) -> URL? {
        let dir = directoryOverride ?? autoSavedGamesDirectory(uid: uid)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let tsFormatter = DateFormatter()
            tsFormatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = tsFormatter.string(from: Date())
            func sanitize(_ s: String) -> String {
                let bad = CharacterSet(charactersIn: "/:\\?%*|\"<> ")
                let cleaned = s.components(separatedBy: bad).joined(separator: "_")
                return cleaned.isEmpty ? "Player" : String(cleaned.prefix(20))
            }
            let fileName = "\(stamp)-\(sanitize(sgf.blackPlayer))-vs-\(sanitize(sgf.whitePlayer)).sgf"
            let fileURL = dir.appendingPathComponent(fileName)
            try sgf.serialize().write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }

    var playReviewSummary: GameReviewSummary? {
        let (boardSize, _) = currentPlayBoardAndMoves()
        let summary = GameReviewSummary.build(from: playMoveAnalyses, boardSize: boardSize, preferLocal: true)
        return summary.evaluatedTurnCount > 0 ? summary : nil
    }

    func setPlayOverlayLayers(_ layers: PlayOverlayLayers) {
        let normalized = layers.intersection(.all)
        guard playOverlayLayers != normalized else { return }
        playOverlayLayers = normalized
        context.savedCredentials.playOverlayLayers = normalized
        context.savePreferences(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func setPlayOverlayLayer(_ layer: PlayOverlayLayers, enabled: Bool) {
        var updated = playOverlayLayers
        if enabled {
            updated.insert(layer)
        } else {
            updated.remove(layer)
        }
        setPlayOverlayLayers(updated)
    }

    func togglePlayOverlayLayer(_ layer: PlayOverlayLayers) {
        setPlayOverlayLayer(layer, enabled: !playOverlayLayers.contains(layer))
    }

    struct SpectateDisplayBoard {
        let boardSize: Int
        let grid: [[GoStoneColor?]]
        let moves: [GoMove]
        let lastMove: (x: Int, y: Int)?
        let blackCaptures: Int
        let whiteCaptures: Int
        let displayedTurn: Int
        let totalTurns: Int

        var isReviewingHistory: Bool {
            displayedTurn < totalTurns
        }
    }

    private struct SpectateBoardCacheKey: Equatable {
        let roomID: Int32
        let boardSize: Int
        let totalMoves: Int
        let displayedTurn: Int
        let lastDisplayedMoveX: Int?
        let lastDisplayedMoveY: Int?
    }

    private var cachedSpectateBoardKey: SpectateBoardCacheKey?
    private var cachedSpectateBoard: SpectateDisplayBoard?
    private var inspectAnalysisDebounceTask: Task<Void, Never>?

    // Spectate Trial Variation / Room Shared Branch Replay (`PCChat 26009` / `26007`)
    var spectateTrialBaseTurn: Int?
    var spectateTrialMoves: [GoMove] = []
    var spectateTrialTitle: String = ""

    var isViewingSpectateTrialBranch: Bool {
        spectateTrialBaseTurn != nil && !spectateTrialMoves.isEmpty
    }

    func loadSpectateVariationBranch(_ branch: PCChatSetPieceBranch, senderName: String) {
        guard playMode == .spectating, let snap = liveSnapshot else { return }
        guard !branch.moves.isEmpty else {
            context.showToast("该变化图未包含落子坐标数据", isError: true)
            return
        }
        let baseTurn: Int
        if branch.startRound > 0 {
            baseTurn = max(0, min(snap.moves.count, Int(branch.startRound) - 1))
        } else {
            baseTurn = effectiveDisplayedPlayTurn
        }
        var mapped: [GoMove] = []
        for (idx, mv) in branch.moves.enumerated() {
            let x = Int(mv.x)
            let y = Int(mv.y)
            guard x >= 0, x < snap.boardSize, y >= 0, y < snap.boardSize else { continue }
            mapped.append(GoMove(index: idx + 1, color: mv.stoneColor, x: x, y: y))
        }
        guard !mapped.isEmpty else {
            context.showToast("变化图坐标无效", isError: true)
            return
        }
        spectateTrialBaseTurn = baseTurn
        spectateTrialMoves = mapped
        let note = branch.comment.isEmpty ? branch.desc : branch.comment
        let author = senderName.isEmpty ? "棋友" : senderName
        spectateTrialTitle = note.isEmpty ? "\(author) 分享的变化图" : "\(author)：\(note)"
        cachedSpectateBoardKey = nil
        cachedSpectateBoard = nil
        context.showToast("已在棋盘加载变化图（第 \(baseTurn) 手起，共 \(mapped.count) 手）")
        context.notify(.liveGame)
    }

    func placeSpectateTrialStone(x: Int, y: Int) {
        guard playMode == .spectating, let snap = liveSnapshot else { return }
        let baseTurn = spectateTrialBaseTurn ?? effectiveDisplayedPlayTurn
        let prefix = Array(snap.moves.prefix(max(0, min(snap.moves.count, baseTurn))))
        let combined = prefix + spectateTrialMoves
        let nextColor: GoStoneColor
        if let last = combined.last {
            nextColor = last.color.opposite
        } else {
            nextColor = .black
        }
        var engine = GoBoardEngine.replay(boardSize: snap.boardSize, moves: combined)
        let trialMove = GoMove(index: spectateTrialMoves.count + 1, color: nextColor, x: x, y: y)
        do {
            _ = try engine.play(trialMove)
        } catch {
            return
        }
        if spectateTrialBaseTurn == nil {
            spectateTrialBaseTurn = baseTurn
            spectateTrialTitle = "观战试下变化（第 \(baseTurn) 手起）"
        }
        spectateTrialMoves.append(trialMove)
        cachedSpectateBoardKey = nil
        cachedSpectateBoard = nil
        context.sound?.playStonePlace()
        context.notify(.liveGame)
    }

    func undoSpectateTrialStone() {
        guard !spectateTrialMoves.isEmpty else { return }
        spectateTrialMoves.removeLast()
        if spectateTrialMoves.isEmpty {
            spectateTrialBaseTurn = nil
            spectateTrialTitle = ""
        }
        cachedSpectateBoardKey = nil
        cachedSpectateBoard = nil
        context.notify(.liveGame)
    }

    func clearSpectateTrialBranch() {
        guard spectateTrialBaseTurn != nil || !spectateTrialMoves.isEmpty else { return }
        spectateTrialBaseTurn = nil
        spectateTrialMoves = []
        spectateTrialTitle = ""
        cachedSpectateBoardKey = nil
        cachedSpectateBoard = nil
        context.notify(.liveGame)
    }

    func inspectPlayTurn(_ turn: Int?) {
        let maxTurn = activePlayTurnCount
        let clamped = max(0, min(maxTurn, turn ?? maxTurn))
        let inspected = clamped == maxTurn ? nil : clamped
        guard inspected != inspectedPlayTurn else { return }
        inspectedPlayTurn = inspected
        context.notify(.liveGame)

        // If the inspected historical turn (or its predecessor for Δ) is missing analysis,
        // schedule a short-debounced dual analysis prioritizing the inspected turn.
        let target = effectiveDisplayedPlayTurn
        let needsLocal = context.localAnalysisEnabled && context.localKataGoConfig.isReadyForAnalysis && (
            playMoveAnalyses[target]?.local == nil
            || playMoveAnalyses[target]?.local?.isDuringSearch == true
            || (target > 0 && (playMoveAnalyses[target - 1]?.local == nil || playMoveAnalyses[target - 1]?.local?.isDuringSearch == true))
        )
        let needsRemote = context.remoteAnalysisEnabled && (
            (playMoveAnalyses[target]?.remote == nil && playMoveAnalyses[target]?.remoteErrorNote == nil)
            || (target > 0 && playMoveAnalyses[target - 1]?.remote == nil && playMoveAnalyses[target - 1]?.remoteErrorNote == nil)
        )
        if isAutoAnalyzeEnabledForCurrentMode && (needsLocal || needsRemote) {
            inspectAnalysisDebounceTask?.cancel()
            inspectAnalysisDebounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled, let self else { return }
                self.schedulePlayDualMoveAnalysis()
            }
        }
    }

    @discardableResult
    func navigatePlay(_ command: BoardNavigation) -> Bool {
        switch command {
        case .escape:
            if isSelectingPlayRegion {
                toggleSelectingPlayRegion()
            } else if playMode == .livePlaying, pendingConfirmCoord != nil {
                cancelPendingLiveMove()
            } else if inspectedPlayTurn != nil {
                inspectPlayTurn(nil)
            } else {
                return false
            }
        case .step(let delta) where playMode == .spectating:
            stepSpectateTurn(by: delta)
        case .start where playMode == .spectating:
            inspectPlayTurn(0)
        case .end where playMode == .spectating:
            seekSpectateToLive()
        default:
            return false
        }
        return true
    }

    func stepSpectateTurn(by delta: Int) {
        guard playMode == .spectating else { return }
        let target = effectiveDisplayedPlayTurn + delta
        inspectPlayTurn(target)
    }

    func seekSpectateToLive() {
        guard playMode == .spectating else { return }
        clearSpectateTrialBranch()
        inspectPlayTurn(nil)
    }

    var isSpectatingHistory: Bool {
        guard playMode == .spectating, let snap = liveSnapshot else { return false }
        return isViewingSpectateTrialBranch || effectiveDisplayedPlayTurn < snap.moves.count
    }

    /// Replays and caches the board state at `effectiveDisplayedPlayTurn` while spectating.
    /// Returns the live snapshot directly with zero replay cost when following the latest move.
    var spectateDisplayBoard: SpectateDisplayBoard? {
        guard playMode == .spectating, let snap = liveSnapshot else { return nil }
        let total = snap.moves.count
        if let trialBase = spectateTrialBaseTurn, !spectateTrialMoves.isEmpty {
            let clampedBase = max(0, min(total, trialBase))
            let combined = Array(snap.moves.prefix(clampedBase)) + spectateTrialMoves
            let engine = GoBoardEngine.replay(boardSize: snap.boardSize, moves: combined)
            let lastMove: (x: Int, y: Int)? = combined.last.flatMap { m in
                guard let mx = m.x, let my = m.y else { return nil }
                return (x: mx, y: my)
            }
            return SpectateDisplayBoard(
                boardSize: snap.boardSize,
                grid: engine.grid,
                moves: combined,
                lastMove: lastMove,
                blackCaptures: engine.blackCaptures,
                whiteCaptures: engine.whiteCaptures,
                displayedTurn: clampedBase,
                totalTurns: total
            )
        }
        let targetTurn = max(0, min(total, effectiveDisplayedPlayTurn))
        if targetTurn == total {
            let lastMove: (x: Int, y: Int)? = snap.moves.last.flatMap { m in
                guard let mx = m.x, let my = m.y else { return nil }
                return (x: mx, y: my)
            }
            return SpectateDisplayBoard(
                boardSize: snap.boardSize,
                grid: snap.grid,
                moves: snap.moves,
                lastMove: lastMove,
                blackCaptures: snap.blackCaptures,
                whiteCaptures: snap.whiteCaptures,
                displayedTurn: total,
                totalTurns: total
            )
        }

        let slicedMoves = Array(snap.moves.prefix(targetTurn))
        let lastMoveObj = slicedMoves.last
        let cacheKey = SpectateBoardCacheKey(
            roomID: snap.roomKey?.roomID ?? 0,
            boardSize: snap.boardSize,
            totalMoves: total,
            displayedTurn: targetTurn,
            lastDisplayedMoveX: lastMoveObj?.x,
            lastDisplayedMoveY: lastMoveObj?.y
        )
        if cachedSpectateBoardKey == cacheKey, let cached = cachedSpectateBoard {
            return cached
        }

        let engine = GoAnalysisPosition(snapshot: snap).prefix(targetTurn).replay()
        let lastMove: (x: Int, y: Int)? = lastMoveObj.flatMap { m in
            guard let mx = m.x, let my = m.y else { return nil }
            return (x: mx, y: my)
        }
        let board = SpectateDisplayBoard(
            boardSize: snap.boardSize,
            grid: engine.grid,
            moves: slicedMoves,
            lastMove: lastMove,
            blackCaptures: engine.blackCaptures,
            whiteCaptures: engine.whiteCaptures,
            displayedTurn: targetTurn,
            totalTurns: total
        )
        cachedSpectateBoardKey = cacheKey
        cachedSpectateBoard = board
        return board
    }

    func currentPlayBoardAndMoves() -> (boardSize: Int, moves: [GoMove]) {
        if (playMode == .livePlaying || playMode == .spectating), let snap = liveSnapshot {
            return (snap.boardSize, snap.moves)
        }
        return (sandboxEngine.boardSize, sandboxMoves)
    }

    var activePlayTurnCount: Int {
        currentPlayBoardAndMoves().moves.count
    }

    /// True side-to-move for the latest board state in the active Play / Spectate / Sandbox stage.
    var currentPlayNextColor: GoStoneColor {
        if (playMode == .livePlaying || playMode == .spectating), let snap = liveSnapshot {
            return snap.currentTurn
        }
        return sandboxNextColor
    }

    var effectiveDisplayedPlayTurn: Int {
        let maxTurn = activePlayTurnCount
        if let inspected = inspectedPlayTurn {
            return max(0, min(maxTurn, inspected))
        }
        return maxTurn
    }

    var displayedPlayStepAnalysis: MoveStepAnalysis? {
        playMoveAnalyses[effectiveDisplayedPlayTurn]
    }

    /// Keep both numbers from one evaluation of the selected turn, including during replay.
    var displayedPositionSummary: PositionSummary? {
        let turn = effectiveDisplayedPlayTurn
        let step = playMoveAnalyses[turn]
        if let local = step?.local {
            return PositionSummary(blackWinRate: local.blackWinRatePercent, blackLead: local.blackScoreLead)
        }
        if let remote = step?.remote {
            return PositionSummary(blackWinRate: remote.blackWinRatePercent, blackLead: remote.blackScoreLead)
        }
        guard playMode == .spectating, turn > 0,
              let live = liveSnapshot?.winRateHistory.last(where: { Int($0.round) == turn }) else { return nil }
        return PositionSummary(blackWinRate: live.blackWinRatePercent, blackLead: live.score)
    }

    var displayedPreviousPlayStepAnalysis: MoveStepAnalysis? {
        let t = effectiveDisplayedPlayTurn
        guard t > 0 else { return nil }
        return playMoveAnalyses[t - 1]
    }

    /// Chronologically reversed move steps (`N, N-1, ..., 1`) for the per-move change breakdown table.
    var orderedPlayStepAnalyses: [MoveStepAnalysis] {
        let (boardSize, moves) = currentPlayBoardAndMoves()
        guard !moves.isEmpty else { return [] }
        return stride(from: moves.count, through: 1, by: -1).map { turn in
            playMoveAnalyses[turn] ?? MoveStepAnalysis(
                turnNumber: turn,
                boardSize: boardSize,
                move: moves[turn - 1]
            )
        }
    }

    var playLocalWinRatePoints: [JueyiWinRatePoint] {
        let maxTurn = activePlayTurnCount
        return playMoveAnalyses.values
            .filter { $0.turnNumber <= maxTurn && $0.local != nil }
            .sorted { $0.turnNumber < $1.turnNumber }
            .compactMap { step in
                guard let loc = step.local else { return nil }
                return JueyiWinRatePoint(
                    moveNumber: step.turnNumber,
                    blackWinRate: loc.blackWinRatePercent,
                    scoreLead: loc.blackScoreLead
                )
            }
    }

    var playRemoteWinRatePoints: [JueyiWinRatePoint] {
        let maxTurn = activePlayTurnCount
        return playMoveAnalyses.values
            .filter { $0.turnNumber <= maxTurn && $0.remote != nil }
            .sorted { $0.turnNumber < $1.turnNumber }
            .compactMap { step in
                guard let rem = step.remote else { return nil }
                return JueyiWinRatePoint(
                    moveNumber: step.turnNumber,
                    blackWinRate: rem.blackWinRatePercent,
                    scoreLead: rem.blackScoreLead
                )
            }
    }

    func clearAllCachedRoomAnalyses() {
        roomAnalysisCache.removeAll()
        sandboxSavedMoveAnalyses.removeAll()
    }

    /// Saves whichever analysis map is currently active (either a live/spectated room or the local sandbox).
    private func saveActivePlayAnalysisToCache() {
        if playMode == .sandbox {
            saveSandboxAnalysisToCache()
        } else {
            saveActiveRoomAnalysisToCache()
        }
    }

    private func saveSandboxAnalysisToCache() {
        let evaluated = playMoveAnalyses.filter { _, step in
            (step.local != nil && step.local?.isDuringSearch != true) || step.remote != nil
        }
        sandboxSavedMoveAnalyses = evaluated
    }

    private func restoreSandboxAnalysisFromCache() {
        guard !sandboxSavedMoveAnalyses.isEmpty else { return }
        playMoveAnalyses = sandboxSavedMoveAnalyses
        prunePlayAnalysisAfterUndo(
            currentTurnCount: sandboxMoves.count,
            boardSize: sandboxEngine.boardSize,
            moves: sandboxMoves
        )
        sandboxLocalAnalysis = playMoveAnalyses[sandboxMoves.count]?.local
    }

    private func mergedRoomKey(_ a: GameRoomKey, _ b: GameRoomKey) -> GameRoomKey {
        GameRoomKey(
            serverType: a.serverType != 0 ? a.serverType : b.serverType,
            serverID: a.serverID != 0 ? a.serverID : b.serverID,
            roomID: a.roomID != 0 ? a.roomID : b.roomID,
            createTime: a.createTime != 0 ? a.createTime : b.createTime
        )
    }

    private func makeLiveAnalysisPosition(for snapshot: LiveGameSnapshot) -> GoAnalysisPosition {
        let config = context.localKataGoConfig
        return GoAnalysisPosition(snapshot: snapshot, fallbackRules: config.ruleSet, fallbackKomi: config.defaultKomi)
    }

    private static func hasMatchingRulesAndSetup(_ lhs: GoAnalysisPosition, _ rhs: GoAnalysisPosition) -> Bool {
        lhs.boardSize == rhs.boardSize
            && lhs.rules == rhs.rules
            && abs(lhs.komi - rhs.komi) < 0.01
            && lhs.setupBlack == rhs.setupBlack
            && lhs.setupWhite == rhs.setupWhite
            && lhs.initialPlayer == rhs.initialPlayer
    }

    private static func commonMovePrefixCount(_ lhs: [GoMove], _ rhs: [GoMove]) -> Int {
        let limit = min(lhs.count, rhs.count)
        var prefix = 0
        while prefix < limit && lhs[prefix] == rhs[prefix] {
            prefix += 1
        }
        return prefix
    }

    func evictCachedRoomAnalysis(for roomKey: GameRoomKey) {
        roomAnalysisCache.removeAll { $0.roomKey.matches(roomKey) }
    }

    private func saveActiveRoomAnalysisToCache() {
        guard let rk = lastAnalyzedLiveRoomKey, rk.isValid,
              let position = lastAnalyzedLivePosition else { return }
        // Only persist settled evaluations (drop empty stubs and interrupted partial searches so returning
        // to the room cleanly finishes any partial turn while keeping all completed local + remote results).
        var settled: [Int: MoveStepAnalysis] = [:]
        for (turn, var step) in playMoveAnalyses {
            guard turn >= 0, turn <= position.moves.count else { continue }
            if step.local?.isDuringSearch == true {
                step.local = nil
            }
            if step.local != nil || step.remote != nil {
                settled[turn] = step
            }
        }
        guard !settled.isEmpty else { return }

        if let idx = roomAnalysisCache.firstIndex(where: { $0.roomKey.matches(rk) }) {
            let existing = roomAnalysisCache[idx]
            let sameGameNo = (existing.gameNo == 0 || lastAnalyzedLiveGameNo == 0 || existing.gameNo == lastAnalyzedLiveGameNo)
            let sameSetup = Self.hasMatchingRulesAndSetup(existing.position, position)
            let commonPrefix = Self.commonMovePrefixCount(existing.position.moves, position.moves)
            let firstMoveDiverged = !existing.position.moves.isEmpty && !position.moves.isEmpty && commonPrefix == 0
            if sameGameNo && sameSetup && !firstMoveDiverged {
                // Keep only existing turns within the verified contiguous prefix, then merge the newly settled turns.
                var merged = existing.moveAnalyses.filter { $0.key <= commonPrefix }
                for (turn, step) in settled {
                    if var prev = merged[turn], prev.move == step.move, prev.boardSize == step.boardSize {
                        if let loc = step.local { prev.local = loc; prev.localErrorNote = nil }
                        if let rem = step.remote { prev.remote = rem; prev.remoteErrorNote = nil }
                        merged[turn] = prev
                    } else {
                        merged[turn] = step
                    }
                }
                roomAnalysisCache[idx].roomKey = mergedRoomKey(existing.roomKey, rk)
                if lastAnalyzedLiveGameNo != 0 {
                    roomAnalysisCache[idx].gameNo = lastAnalyzedLiveGameNo
                }
                roomAnalysisCache[idx].position = position
                roomAnalysisCache[idx].moveAnalyses = merged
                roomAnalysisCache[idx].lastAccessedAt = Date()
                return
            } else {
                roomAnalysisCache.remove(at: idx)
            }
        }

        if roomAnalysisCache.count >= Self.maxCachedRooms,
           let oldestIdx = roomAnalysisCache.enumerated().min(by: { $0.element.lastAccessedAt < $1.element.lastAccessedAt })?.offset {
            roomAnalysisCache.remove(at: oldestIdx)
        }
        roomAnalysisCache.append(
            CachedRoomAnalysisSnapshot(
                roomKey: rk,
                gameNo: lastAnalyzedLiveGameNo,
                position: position,
                moveAnalyses: settled,
                lastAccessedAt: Date()
            )
        )
    }

    private func restoreCachedRoomAnalysisIfMatching(for snapshot: LiveGameSnapshot, position incoming: GoAnalysisPosition) {
        guard let rk = snapshot.roomKey, rk.isValid,
              let idx = roomAnalysisCache.firstIndex(where: { $0.roomKey.matches(rk) }) else {
            return
        }
        let cached = roomAnalysisCache[idx]
        // Reject stale cache if a new game (`gameNo`) started in the same room slot or board/rules/komi/handicap changed.
        if cached.gameNo != 0 && snapshot.gameNo != 0 && cached.gameNo != snapshot.gameNo {
            roomAnalysisCache.remove(at: idx)
            return
        }
        if !Self.hasMatchingRulesAndSetup(cached.position, incoming) {
            roomAnalysisCache.remove(at: idx)
            return
        }

        let commonPrefix = Self.commonMovePrefixCount(cached.position.moves, incoming.moves)
        if !cached.position.moves.isEmpty && !incoming.moves.isEmpty && commonPrefix == 0 {
            // Move 1 diverged even though `gameNo` was omitted (`0`) — treat as a new game and discard stale cache.
            roomAnalysisCache.remove(at: idx)
            return
        }

        roomAnalysisCache[idx].lastAccessedAt = Date()
        roomAnalysisCache[idx].roomKey = mergedRoomKey(cached.roomKey, rk)
        if snapshot.gameNo != 0 {
            roomAnalysisCache[idx].gameNo = snapshot.gameNo
        }

        var restored: [Int: MoveStepAnalysis] = [:]
        let moves = incoming.moves
        for (turn, step) in cached.moveAnalyses {
            guard turn >= 0, turn <= commonPrefix else { continue }
            if turn == 0 {
                if step.boardSize == incoming.boardSize {
                    restored[0] = step
                }
            } else if step.boardSize == incoming.boardSize && step.move == moves[turn - 1] {
                restored[turn] = step
            }
        }
        playMoveAnalyses = restored
        sandboxLocalAnalysis = restored[moves.count]?.local
    }

    /// Detects room or game transitions, persists the outgoing room's completed analyses into the LRU cache,
    /// resets transient tasks, and restores any verified cached history for the incoming room.
    private func transitionLiveRoomAnalysisSessionIfNeeded(snapshot: LiveGameSnapshot) {
        guard let rk = snapshot.roomKey, rk.isValid else { return }
        let incomingPosition = makeLiveAnalysisPosition(for: snapshot)
        let sameRoom = lastAnalyzedLiveRoomKey?.matches(rk) == true
        var sameGame = !sameRoom
            || lastAnalyzedLiveGameNo == 0
            || snapshot.gameNo == 0
            || lastAnalyzedLiveGameNo == snapshot.gameNo
        if sameRoom && sameGame, let prevPos = lastAnalyzedLivePosition {
            if !Self.hasMatchingRulesAndSetup(prevPos, incomingPosition) {
                sameGame = false
            } else if !prevPos.moves.isEmpty && !incomingPosition.moves.isEmpty
                        && Self.commonMovePrefixCount(prevPos.moves, incomingPosition.moves) == 0 {
                sameGame = false
            }
        }
        if sameRoom && sameGame {
            lastAnalyzedLiveRoomKey = mergedRoomKey(lastAnalyzedLiveRoomKey ?? rk, rk)
            if snapshot.gameNo != 0 {
                lastAnalyzedLiveGameNo = snapshot.gameNo
            }
            lastAnalyzedLivePosition = incomingPosition
            return
        }

        // Save outgoing room before resetting
        if sameRoom && !sameGame {
            evictCachedRoomAnalysis(for: rk)
        } else {
            saveActiveRoomAnalysisToCache()
        }

        resetPlayAnalysisSession()
        cachedSpectateBoardKey = nil
        cachedSpectateBoard = nil
        lastAnalyzedLiveRoomKey = rk
        lastAnalyzedLiveGameNo = snapshot.gameNo
        lastAnalyzedLivePosition = incomingPosition
        restoreCachedRoomAnalysisIfMatching(for: snapshot, position: incomingPosition)
    }

    func resetPlayAnalysisSession() {
        playAnalysisGeneration &+= 1
        playRemoteAnalysisTask?.cancel()
        playLocalAnalysisTask?.cancel()
        playPonderTask?.cancel()
        inspectAnalysisDebounceTask?.cancel()
        playRemoteAnalysisTask = nil
        playLocalAnalysisTask = nil
        playPonderTask = nil
        inspectAnalysisDebounceTask = nil
        isEvaluatingPlayRemote = false
        isEvaluatingPlayLocal = false
        isPonderingPlay = false
        playAnalysisRegion = nil
        isSelectingPlayRegion = false
        sandboxFinalScore = nil
        playMoveAnalyses.removeAll()
        inspectedPlayTurn = nil
        sandboxJudgment = nil
        sandboxLocalAnalysis = nil
    }

    func prunePlayAnalysisAfterUndo(currentTurnCount: Int, boardSize: Int, moves: [GoMove]) {
        if let zero = playMoveAnalyses[0], zero.boardSize != boardSize {
            playMoveAnalyses.removeAll()
            return
        }
        var firstDivergingTurn: Int?
        if currentTurnCount > 0 {
            for t in 1...currentTurnCount {
                if let existing = playMoveAnalyses[t],
                   (existing.boardSize != boardSize || existing.move != moves[t - 1]) {
                    firstDivergingTurn = t
                    break
                }
            }
        }
        let keepThrough = firstDivergingTurn.map { $0 - 1 } ?? currentTurnCount
        for key in Array(playMoveAnalyses.keys) where key > keepThrough {
            playMoveAnalyses.removeValue(forKey: key)
        }
    }

    /// Evaluates missing turns in the active Play/Spectate/Sandbox game using BOTH
    /// Builds the prioritized turn queue for live / spectate analysis:
    /// 1. Currently displayed turn (`focusTurn`) and `focusTurn - 1` so board overlays & move Δ appear immediately,
    /// 2. Latest live turn (`totalTurns`) and `totalTurns - 1`,
    /// 3. Remaining unanalyzed historical turns in **forward chronological order** (`earliest ... totalTurns`)
    ///    so KataGo reuses forward MCTS subtree / NN eval cache, move deltas (`t - 1` -> `t`) resolve on the first pass,
    ///    and the winrate curve grows naturally from opening to live edge.
    static func prioritizedAnalysisTurnQueue(
        totalTurns: Int,
        focusTurn: Int,
        backfillWindow: Int?,
        existing: [Int: MoveStepAnalysis],
        needsAnalysis: (MoveStepAnalysis?) -> Bool
    ) -> [Int] {
        guard totalTurns >= 0 else { return [] }
        let clampedFocus = max(0, min(totalTurns, focusTurn))
        var queue: [Int] = []
        var seen = Set<Int>()

        func enqueueIfNeeded(_ t: Int) {
            guard t >= 0, t <= totalTurns, seen.insert(t).inserted, needsAnalysis(existing[t]) else { return }
            queue.append(t)
        }

        enqueueIfNeeded(clampedFocus)
        if clampedFocus > 0 { enqueueIfNeeded(clampedFocus - 1) }
        enqueueIfNeeded(totalTurns)
        if totalTurns > 0 { enqueueIfNeeded(totalTurns - 1) }

        if let window = backfillWindow {
            guard window > 0 else { return queue }
            let earliest = max(0, totalTurns - window)
            if earliest <= totalTurns {
                for t in earliest...totalTurns {
                    enqueueIfNeeded(t)
                }
            }
        } else {
            for t in 0...totalTurns {
                enqueueIfNeeded(t)
            }
        }
        return queue
    }

    /// Evaluates the current game moves using BOTH
    /// Remote Cloud (`PositionalJudgement`) and Local KataGo (`analyzePosition`),
    /// guaranteeing every played move has an actual before/after change (`Δ胜率` & `Δ目差`).
    func schedulePlayDualMoveAnalysis(forceCurrent: Bool = false) {
        let (boardSize, moves) = currentPlayBoardAndMoves()
        let totalTurns = moves.count
        prunePlayAnalysisAfterUndo(currentTurnCount: totalTurns, boardSize: boardSize, moves: moves)

        // Ensure stub entries exist for active turns so UI immediately shows incoming rows
        let minStubTurn = max(0, totalTurns - 24)
        for t in minStubTurn...totalTurns {
            if playMoveAnalyses[t] == nil {
                playMoveAnalyses[t] = MoveStepAnalysis(
                    turnNumber: t,
                    boardSize: boardSize,
                    move: t > 0 ? moves[t - 1] : nil
                )
            }
        }
        if forceCurrent {
            let focus = max(0, min(totalTurns, effectiveDisplayedPlayTurn))
            playMoveAnalyses[focus]?.local = nil
            playMoveAnalyses[focus]?.remote = nil
            playMoveAnalyses[totalTurns]?.local = nil
            playMoveAnalyses[totalTurns]?.remote = nil
        }

        let autoEnabled = isAutoAnalyzeEnabledForCurrentMode
        guard autoEnabled || forceCurrent else {
            cancelLocalAnalysis()
            cancelRemoteAnalysis()
            return
        }

        let focusTurn = max(0, min(totalTurns, effectiveDisplayedPlayTurn))
        let generation = playAnalysisGeneration
        let line = playPosition
        // Local KataGo prioritizes the currently displayed/live turn first, then backfills ALL historical turns
        // forward from move 0 (`0 -> 1 -> 2 ...`) when auto-analyze is enabled (including any turn interrupted
        // mid-search); manual single refresh when auto-analyze is off evaluates only the focused turn & predecessor.
        // Remote cloud prioritizes the inspected turn + recent window forward to avoid flooding the server.
        let localBackfill: Int? = autoEnabled ? nil : 0
        let remoteBackfill: Int? = autoEnabled ? 16 : 0
        let localTurns = Self.prioritizedAnalysisTurnQueue(
            totalTurns: totalTurns,
            focusTurn: focusTurn,
            backfillWindow: localBackfill,
            existing: playMoveAnalyses
        ) { $0?.local == nil || $0?.local?.isDuringSearch == true }
        let remoteTurns = Self.prioritizedAnalysisTurnQueue(
            totalTurns: totalTurns,
            focusTurn: focusTurn,
            backfillWindow: remoteBackfill,
            existing: playMoveAnalyses
        ) { $0?.remote == nil && $0?.remoteErrorNote == nil }

        // 1. Local KataGo Worker (persistent Metal/ANE/CPU engine, pipelined per turn with disk cache + streaming)
        playLocalAnalysisTask?.cancel()
        if (context.localAnalysisEnabled || forceCurrent), !localTurns.isEmpty, context.localKataGoConfig.isReadyForAnalysis {
            let liveVisits = forceCurrent
                ? context.localKataGoConfig.maxVisits
                : context.localKataGoConfig.autoStepMaxVisits
            let activeRegion = playAnalysisRegion
            let useDiskCache = context.diskAnalysisCacheEnabled && !forceCurrent
            let includeStdev = context.showOwnershipStdev
            let reportInterval = context.localKataGoConfig.streamingReportIntervalSeconds
            let config = context.localKataGoConfig

            isEvaluatingPlayLocal = true
            playLocalAnalysisTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.playAnalysisGeneration == generation {
                        self.isEvaluatingPlayLocal = false
                        self.context.notify(.liveGame)
                    }
                }
                for turn in localTurns {
                    guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                    let position = line.prefix(turn)
                    let isCurrentTurn = (turn == focusTurn)
                    let turnRegion: AnalysisRegionRect? = isCurrentTurn ? activeRegion : nil
                    let turnRegionSig = turnRegion?.signature ?? ""
                    let filters = self.context.makeRegionFilters(rect: turnRegion, player: position.nextPlayer, boardSize: boardSize)
                    let cacheKey = position.cacheKey(config: config, region: turnRegionSig)

                    if useDiskCache,
                       let cached = await LocalKataGoAnalysisCache.shared.lookup(key: cacheKey, minVisits: liveVisits) {
                        guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                        var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                            turnNumber: turn,
                            boardSize: boardSize,
                            move: turn > 0 ? moves[turn - 1] : nil
                        )
                        entry.local = cached
                        entry.localErrorNote = nil
                        self.playMoveAnalyses[turn] = entry
                        if turn == self.activePlayTurnCount {
                            self.sandboxLocalAnalysis = cached
                        }
                        self.context.notify(.liveGame)
                        continue
                    }

                    var updateHandler: (@Sendable (LocalKataGoAnalysisResult) -> Void)? = nil
                    if isCurrentTurn {
                        updateHandler = { [weak self] partial in
                            Task { @MainActor [weak self] in
                                guard let self, self.playAnalysisGeneration == generation else { return }
                                if let existing = self.playMoveAnalyses[turn]?.local,
                                   !existing.isDuringSearch,
                                   existing.visits >= partial.visits {
                                    return
                                }
                                var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                                    turnNumber: turn,
                                    boardSize: boardSize,
                                    move: turn > 0 ? moves[turn - 1] : nil
                                )
                                entry.local = partial
                                entry.localErrorNote = nil
                                self.playMoveAnalyses[turn] = entry
                                if turn == self.activePlayTurnCount {
                                    self.sandboxLocalAnalysis = partial
                                }
                                self.context.notify(.liveGame)
                            }
                        }
                    }

                    do {
                        let res = try await self.context.localKataGoAnalysis.analyzePosition(
                            position, maxVisits: liveVisits,
                            includeOwnershipStdev: isCurrentTurn && includeStdev, detailed: isCurrentTurn,
                            reportDuringSearchEvery: (isCurrentTurn && reportInterval > 0) ? reportInterval : nil,
                            priority: isCurrentTurn ? 10 : 1,
                            allowMoves: filters,
                            deduplicationKey: isCurrentTurn ? "play-step-\(cacheKey)-\(liveVisits)" : nil,
                            supersedeGroup: isCurrentTurn ? "play.interactive" : nil,
                            onUpdate: updateHandler
                        )
                        guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                        var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                            turnNumber: turn,
                            boardSize: boardSize,
                            move: turn > 0 ? moves[turn - 1] : nil
                        )
                        entry.local = res
                        entry.localErrorNote = nil
                        self.playMoveAnalyses[turn] = entry
                        if turn == self.activePlayTurnCount {
                            self.sandboxLocalAnalysis = res
                        }
                        if self.context.diskAnalysisCacheEnabled {
                            await LocalKataGoAnalysisCache.shared.store(key: cacheKey, result: res)
                        }
                        self.context.notify(.liveGame)
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                        let msg = error.localizedDescription
                        self.playMoveAnalyses[turn]?.localErrorNote = msg.contains("Illegal move") ? "棋谱着法冲突" : "本地引擎未响应"
                        YehuGoLogger.shared.warn("AI", "Play local KataGo turn \(turn) failed: \(msg)")
                        if msg.contains("Illegal move") {
                            break
                        }
                    }
                }
            }
        } else {
            isEvaluatingPlayLocal = false
        }

        // 2. Remote FoxWQ Cloud Positional Judgement Worker (skipped completely when remoteAnalysisEnabled == false)
        playRemoteAnalysisTask?.cancel()
        if context.remoteAnalysisEnabled, !remoteTurns.isEmpty {
            let effectiveUID: Int64 = context.myUID > 0 ? context.myUID : 10001
            isEvaluatingPlayRemote = true
            playRemoteAnalysisTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.playAnalysisGeneration == generation {
                        self.isEvaluatingPlayRemote = false
                        self.context.notify(.liveGame)
                    }
                }
                for turn in remoteTurns {
                    guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                    if boardSize != 19 {
                        self.playMoveAnalyses[turn]?.remoteErrorNote = "远端云形势仅支持19路"
                        self.context.notify(.liveGame)
                        continue
                    }
                    let req = line.prefix(turn).judgementRequest(uid: effectiveUID)
                    do {
                        let resp = try await self.context.sdk.ai.requestPositionalJudgement(req)
                        guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                        var entry = self.playMoveAnalyses[turn] ?? MoveStepAnalysis(
                            turnNumber: turn,
                            boardSize: boardSize,
                            move: turn > 0 ? moves[turn - 1] : nil
                        )
                        if resp.isSuccess {
                            entry.remote = RemoteStepEvaluation(turnNumber: turn, response: resp)
                            entry.remoteErrorNote = nil
                            if turn == self.activePlayTurnCount {
                                self.sandboxJudgment = resp
                            }
                        } else {
                            entry.remoteErrorNote = "远端返回码 \(resp.ret)"
                        }
                        self.playMoveAnalyses[turn] = entry
                        self.context.notify(.liveGame)
                    } catch {
                        guard !Task.isCancelled, self.playAnalysisGeneration == generation else { return }
                        self.playMoveAnalyses[turn]?.remoteErrorNote = "远端网络暂不可达"
                        YehuGoLogger.shared.warn("AI", "Play remote judgement turn \(turn) failed: \(error.localizedDescription)")
                        self.context.notify(.liveGame)
                    }
                }
            }
        } else {
            isEvaluatingPlayRemote = false
        }
    }
}
