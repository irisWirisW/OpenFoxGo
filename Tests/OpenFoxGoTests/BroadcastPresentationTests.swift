import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct BroadcastPresentationTests {
    private func makeStore() -> AppStore {
        let store = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        store.context.autoAnalyzeEveryMove = false
        return store
    }

    @Test("Failed spectating preserves the local board and restores click handling")
    func failedBroadcast() async throws {
        let store = makeStore()
        let play = store.play
        play.playSandboxIntersection(x: 1, y: 2)
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)
        let room = LiveRoomBrief(
            order: 1, roomKey: GameRoomKey(serverType: 31000, serverID: 1, roomID: 1),
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [], state: 2, obCount: 0, moveNum: 0, blackWinrate: 0, title: "", chessID: 0
        )
        let success = EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: room.roomKey)
        await session.attachBroadcastRoom(room, response: success)
        play.applyLiveSnapshot(await session.currentSnapshot())
        #expect(play.playMode == .spectating)
        let retry = await session.prepareForBroadcastRoom(room)
        play.applyLiveSnapshot(await session.currentSnapshot())
        #expect(play.playMode == .sandbox)
        let result = await session.completeBroadcastEntry(room, requestID: retry, response: nil)
        play.applyLiveSnapshot(try #require(result))
        #expect(play.playMode == .sandbox)
        #expect(play.liveSnapshot?.roomKey == nil)
        play.handlePlayBoardClick(x: 2, y: 2)
        #expect(play.sandboxEngine.grid[2][1] == .black)
        #expect(play.sandboxEngine.grid[2][2] == .white)
    }

    @Test("Only messages for the current room reach the chat after switching rooms")
    func staleChat() async {
        let store = makeStore()
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)
        let a = GameRoomKey(serverType: 31000, serverID: 1, roomID: 1)
        let b = GameRoomKey(serverType: 31000, serverID: 1, roomID: 2)
        await session.attachLiveRoom(roomKey: b)
        store.play.applyLiveSnapshot(await session.currentSnapshot())
        let old = RoomChatMessage(senderUID: 1, senderName: "Player", content: "previous", roomKey: a)
        let current = RoomChatMessage(senderUID: 1, senderName: "Player", content: "current", roomKey: b)
        store.spectate.handlePush(.roomChatMessage(old))
        store.spectate.handlePush(.roomChatMessage(current))
        #expect(store.spectate.roomChatMessages == [current])
    }

    @Test("Switching between spectated rooms caches and restores per-room analysis history and sandbox state")
    func roomSwitchPreservesAndRestoresAnalysisCache() async {
        let store = makeStore()
        let play = store.play
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)

        // 0. Seed sandbox with a move and evaluated result
        play.playSandboxIntersection(x: 3, y: 3)
        let sandboxMove1 = play.sandboxMoves[0]
        play.playMoveAnalyses[1] = MoveStepAnalysis(
            turnNumber: 1,
            boardSize: 19,
            move: sandboxMove1,
            remote: RemoteStepEvaluation(
                turnNumber: 1,
                blackWinRatePercent: 52.0,
                blackScoreLead: 0.4,
                blackPoints: 40,
                whitePoints: 39.6,
                territoryGrid: nil
            )
        )

        let roomA = LiveRoomBrief(
            order: 1,
            roomKey: GameRoomKey(serverType: 31000, serverID: 1, roomID: 101),
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [], state: 2, obCount: 0, moveNum: 0, blackWinrate: 0, title: "", chessID: 0
        )
        let roomB = LiveRoomBrief(
            order: 2,
            roomKey: GameRoomKey(serverType: 31000, serverID: 1, roomID: 202),
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [], state: 2, obCount: 0, moveNum: 0, blackWinrate: 0, title: "", chessID: 0
        )

        // 1. Enter Room A (2 moves played) and populate settled analysis for turns 0, 1, 2
        await session.attachBroadcastRoom(
            roomA,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomA.roomKey)
        )
        var snapA = await session.currentSnapshot()
        let moveA1 = GoMove(index: 1, color: .black, x: 15, y: 3)
        let moveA2 = GoMove(index: 2, color: .white, x: 3, y: 15)
        snapA.gameNo = 9001
        snapA.moves = [moveA1, moveA2]
        play.applyLiveSnapshot(snapA)
        #expect(play.playMode == .spectating)
        #expect(play.playMoveAnalyses.isEmpty)

        play.playMoveAnalyses[0] = MoveStepAnalysis(
            turnNumber: 0,
            boardSize: 19,
            move: nil,
            remote: RemoteStepEvaluation(turnNumber: 0, blackWinRatePercent: 50.0, blackScoreLead: 0, blackPoints: 0, whitePoints: 0, territoryGrid: nil)
        )
        play.playMoveAnalyses[1] = MoveStepAnalysis(
            turnNumber: 1,
            boardSize: 19,
            move: moveA1,
            remote: RemoteStepEvaluation(turnNumber: 1, blackWinRatePercent: 51.5, blackScoreLead: 0.3, blackPoints: 30, whitePoints: 29.7, territoryGrid: nil)
        )
        play.playMoveAnalyses[2] = MoveStepAnalysis(
            turnNumber: 2,
            boardSize: 19,
            move: moveA2,
            remote: RemoteStepEvaluation(turnNumber: 2, blackWinRatePercent: 49.2, blackScoreLead: -0.2, blackPoints: 30, whitePoints: 30.2, territoryGrid: nil)
        )

        // 2. Switch to Room B (transient prepareForBroadcastRoom -> attachBroadcastRoom)
        _ = await session.prepareForBroadcastRoom(roomB)
        play.applyLiveSnapshot(await session.currentSnapshot())
        await session.attachBroadcastRoom(
            roomB,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomB.roomKey)
        )
        var snapB = await session.currentSnapshot()
        let moveB1 = GoMove(index: 1, color: .black, x: 16, y: 16)
        snapB.gameNo = 9002
        snapB.moves = [moveB1]
        play.applyLiveSnapshot(snapB)
        #expect(play.playMoveAnalyses.isEmpty)

        play.playMoveAnalyses[1] = MoveStepAnalysis(
            turnNumber: 1,
            boardSize: 19,
            move: moveB1,
            remote: RemoteStepEvaluation(turnNumber: 1, blackWinRatePercent: 54.0, blackScoreLead: 0.9, blackPoints: 35, whitePoints: 34.1, territoryGrid: nil)
        )

        // 3. Switch back to Room A (now advanced to move 3 while we were away): turns 0, 1, 2 restore instantly, only turn 3 needs analysis
        _ = await session.prepareForBroadcastRoom(roomA)
        play.applyLiveSnapshot(await session.currentSnapshot())
        await session.attachBroadcastRoom(
            roomA,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomA.roomKey)
        )
        var snapAReturn = await session.currentSnapshot()
        let moveA3 = GoMove(index: 3, color: .black, x: 15, y: 15)
        snapAReturn.gameNo = 9001
        snapAReturn.moves = [moveA1, moveA2, moveA3]
        play.applyLiveSnapshot(snapAReturn)

        #expect(play.playMoveAnalyses[0]?.remote?.blackWinRatePercent == 50.0)
        #expect(play.playMoveAnalyses[1]?.remote?.blackWinRatePercent == 51.5)
        #expect(play.playMoveAnalyses[2]?.remote?.blackWinRatePercent == 49.2)
        #expect(play.playMoveAnalyses[3] == nil)

        let remainingQueue = PlayStore.prioritizedAnalysisTurnQueue(
            totalTurns: 3,
            focusTurn: 3,
            backfillWindow: nil,
            existing: play.playMoveAnalyses
        ) { $0?.remote == nil }
        #expect(remainingQueue == [3])

        // 4. If Room B starts a new game (`gameNo` changed from 9002 -> 9003), stale cache is rejected
        await session.attachBroadcastRoom(
            roomB,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomB.roomKey)
        )
        var snapBNewGame = await session.currentSnapshot()
        snapBNewGame.gameNo = 9003
        snapBNewGame.moves = [moveB1]
        play.applyLiveSnapshot(snapBNewGame)
        #expect(play.playMoveAnalyses.isEmpty)

        // 5. Leaving back to idle sandbox restores the saved sandbox evaluation
        await session.reset()
        play.applyLiveSnapshot(await session.currentSnapshot())
        #expect(play.playMode == .sandbox)
        #expect(play.playMoveAnalyses[1]?.remote?.blackWinRatePercent == 52.0)
    }

    @Test("Room analysis cache validates contiguous move prefix and rules even when gameNo is omitted")
    func roomAnalysisCacheValidatesContiguousPrefixAndRules() async {
        let store = makeStore()
        let play = store.play
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)

        let roomA = LiveRoomBrief(
            order: 1,
            roomKey: GameRoomKey(serverType: 31000, serverID: 2, roomID: 301),
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [], state: 2, obCount: 0, moveNum: 0, blackWinrate: 0, title: "", chessID: 0
        )
        let roomB = LiveRoomBrief(
            order: 2,
            roomKey: GameRoomKey(serverType: 31000, serverID: 2, roomID: 302),
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [], state: 2, obCount: 0, moveNum: 0, blackWinrate: 0, title: "", chessID: 0
        )

        let m1 = GoMove(index: 1, color: .black, x: 15, y: 3)
        let m2 = GoMove(index: 2, color: .white, x: 3, y: 15)
        let m3 = GoMove(index: 3, color: .black, x: 15, y: 15)

        await session.attachBroadcastRoom(
            roomA,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomA.roomKey)
        )
        var snapA = await session.currentSnapshot()
        snapA.gameNo = 0
        snapA.moves = [m1, m2, m3]
        play.applyLiveSnapshot(snapA)

        for (turn, move, wr) in [(0, nil as GoMove?, 50.0), (1, m1, 51.0), (2, m2, 48.5), (3, m3, 53.0)] {
            play.playMoveAnalyses[turn] = MoveStepAnalysis(
                turnNumber: turn,
                boardSize: 19,
                move: move,
                remote: RemoteStepEvaluation(turnNumber: turn, blackWinRatePercent: wr, blackScoreLead: 0, blackPoints: 0, whitePoints: 0, territoryGrid: nil)
            )
        }

        // Switch away to Room B to flush Room A into cache
        await session.attachBroadcastRoom(
            roomB,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomB.roomKey)
        )
        play.applyLiveSnapshot(await session.currentSnapshot())

        // Return to Room A with turn 2 diverged (`m2Alt`), even though turn 3 happens to share coordinate `m3`:
        // ONLY turns 0 and 1 (contiguous prefix) may be restored; turns 2 and 3 MUST be dropped.
        await session.attachBroadcastRoom(
            roomA,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomA.roomKey)
        )
        var snapADiverged = await session.currentSnapshot()
        let m2Alt = GoMove(index: 2, color: .white, x: 3, y: 3)
        snapADiverged.gameNo = 0
        snapADiverged.moves = [m1, m2Alt, m3]
        play.applyLiveSnapshot(snapADiverged)

        #expect(play.playMoveAnalyses[0]?.remote?.blackWinRatePercent == 50.0)
        #expect(play.playMoveAnalyses[1]?.remote?.blackWinRatePercent == 51.0)
        #expect(play.playMoveAnalyses[2] == nil)
        #expect(play.playMoveAnalyses[3] == nil)

        // Switch to Room B, then return to Room A with a different komi rule -> entire cache rejected
        await session.attachBroadcastRoom(
            roomB,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomB.roomKey)
        )
        play.applyLiveSnapshot(await session.currentSnapshot())

        await session.attachBroadcastRoom(
            roomA,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomA.roomKey)
        )
        var snapADiffKomi = await session.currentSnapshot()
        var jpRule = ProtoGameRule()
        jpRule.boardSize = 19
        jpRule.playingType = 1
        jpRule.komi = 650
        snapADiffKomi.gameNo = 0
        snapADiffKomi.rule = jpRule
        snapADiffKomi.moves = [m1]
        play.applyLiveSnapshot(snapADiffKomi)
        #expect(play.playMoveAnalyses.isEmpty)
    }

    @Test("Switching between spectated rooms caches and restores room chat history")
    func roomChatCacheRestoresMessagesAcrossRoomSwitches() async {
        let store = makeStore()
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)
        let roomA = GameRoomKey(serverType: 31000, serverID: 1, roomID: 501)
        let roomB = GameRoomKey(serverType: 31000, serverID: 1, roomID: 502)

        await session.attachLiveRoom(roomKey: roomA)
        store.play.applyLiveSnapshot(await session.currentSnapshot())
        let msgA = RoomChatMessage(senderUID: 10, senderName: "Alice", content: "好手！", roomKey: roomA)
        store.spectate.handlePush(.roomChatMessage(msgA))
        #expect(store.spectate.roomChatMessages == [msgA])

        // Save Room A chat and switch to Room B
        store.spectate.saveRoomChatToCache(for: roomA)
        store.spectate.roomChatMessages = []
        await session.attachLiveRoom(roomKey: roomB)
        store.play.applyLiveSnapshot(await session.currentSnapshot())
        store.spectate.restoreRoomChatFromCache(for: roomB)
        #expect(store.spectate.roomChatMessages.isEmpty)

        let msgB = RoomChatMessage(senderUID: 20, senderName: "Bob", content: "这步妙", roomKey: roomB)
        store.spectate.handlePush(.roomChatMessage(msgB))
        store.spectate.saveRoomChatToCache(for: roomB)
        store.spectate.roomChatMessages = []

        // Return to Room A -> msgA restores immediately
        await session.attachLiveRoom(roomKey: roomA)
        store.play.applyLiveSnapshot(await session.currentSnapshot())
        store.spectate.restoreRoomChatFromCache(for: roomA)
        #expect(store.spectate.roomChatMessages == [msgA])
    }
}
