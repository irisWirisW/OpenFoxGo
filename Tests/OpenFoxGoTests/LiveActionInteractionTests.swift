import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct LiveActionInteractionTests {
    private func fixture() async throws -> (PlayStore, LiveGameSnapshot) {
        let app = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        app.context.autoAnalyzeEveryMove = false
        app.context.requireMoveConfirm = true
        app.context.fgwStatus = FGWSessionStatus(
            host: "offline.invalid", port: 0, uid: 1, fgwHandle: 0,
            fgwServerID: 0, clientSessionID: 0, lastHeartbeatLatencyMs: nil
        )
        await app.play.attachLiveGameSession()
        let session = try #require(app.play.liveSession)
        // Only the desktop snapshot is in play. The session actor remains idle.
        var snapshot = await session.currentSnapshot()
        snapshot.phase = .playing
        snapshot.roomKey = GameRoomKey(serverID: 2, roomID: 0, createTime: 1)
        snapshot.myColor = .black
        snapshot.currentTurn = .black
        return (app.play, snapshot)
    }

    @Test("Online turns, pauses, judging and connection state gate the appropriate controls")
    func availability() async throws {
        let (play, initial) = try await fixture()
        var snapshot = initial
        snapshot.opponentOffline = OpponentOfflineNotify(offlineUID: 2)
        play.applyLiveSnapshot(snapshot)
        #expect(play.canPlayLiveMove && play.canResignLiveGame)
        snapshot.currentTurn = .white
        play.applyLiveSnapshot(snapshot)
        #expect(!play.canPlayLiveMove && play.canResignLiveGame)
        let previousStatus = play.liveStatusText
        await play.sendLivePass()
        #expect(play.liveStatusText == previousStatus && !play.isSubmittingLiveMove)
        snapshot.currentTurn = .black
        snapshot.isPaused = true
        play.applyLiveSnapshot(snapshot)
        #expect(!play.canPlayLiveMove && !play.canResignLiveGame)
        snapshot.isPaused = false
        snapshot.judgingState = GameJudgingStateNotify(isJudging: true)
        play.applyLiveSnapshot(snapshot)
        #expect(!play.canPlayLiveMove && !play.canResignLiveGame)
        snapshot.judgingState = nil
        snapshot.phase = .ended(summary: "finished")
        play.applyLiveSnapshot(snapshot)
        #expect(!play.canPlayLiveMove && !play.canResignLiveGame)
        snapshot.phase = .playing
        play.applyLiveSnapshot(snapshot)
        play.context.fgwStatus = nil
        #expect(!play.canPlayLiveMove && !play.canResignLiveGame)
        await play.tearDownLiveSession()
    }

    @Test("Confirmation tolerates clock ticks but is invalidated by position changes")
    func confirmation() async throws {
        let (play, initial) = try await fixture()
        var snapshot = initial
        play.applyLiveSnapshot(snapshot)
        play.handlePlayBoardClick(x: -1, y: 0)
        play.handlePlayBoardClick(x: 19, y: 1)
        #expect(play.pendingConfirmCoord == nil)
        play.handlePlayBoardClick(x: 2, y: 3)
        play.applyLiveSnapshot(snapshot)
        #expect(play.pendingConfirmCoord?.x == 2 && play.canPlayLiveMove)
        snapshot.synSeqID += 1
        play.applyLiveSnapshot(snapshot)
        #expect(play.pendingConfirmCoord == nil)
        play.confirmPendingLiveMove()
        #expect(!play.isSubmittingLiveMove)
        await play.tearDownLiveSession()
    }

    @Test("Submission blocks repeated clicks and cannot target a replacement game")
    func changingRooms() async throws {
        let (play, initial) = try await fixture()
        var snapshot = initial
        let original = try #require(snapshot.roomKey)
        play.applyLiveSnapshot(snapshot)
        play.handlePlayBoardClick(x: 3, y: 3)
        play.confirmPendingLiveMove()
        #expect(play.isSubmittingLiveMove && !play.canPlayLiveMove && !play.canResignLiveGame)
        play.handlePlayBoardClick(x: 4, y: 4)
        #expect(play.pendingConfirmCoord == nil)
        snapshot.roomKey?.createTime = 2
        play.applyLiveSnapshot(snapshot)
        #expect(!play.isSubmittingLiveMove && play.submittingLiveMove == nil)
        play.handlePlayBoardClick(x: 5, y: 5)
        await play.sendLiveResign(in: original)
        #expect(play.pendingConfirmCoord?.x == 5)
        await play.tearDownLiveSession()
    }
}
