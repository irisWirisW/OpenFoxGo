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
}
