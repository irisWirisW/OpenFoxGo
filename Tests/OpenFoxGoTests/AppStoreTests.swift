import Combine
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct AppStoreTests {
    private func makeStore() -> AppStore {
        let store = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        store.context.autoAnalyzeEveryMove = false
        return store
    }

    @Test("Sandbox moves and undo publish through the root without accepting occupied points")
    func sandboxUpdates() {
        let store = makeStore()
        #expect(store.didChange === store.context.didChange)
        var changes: [StoreDomain] = []
        let subscription = store.didChange.sink { changes.append($0) }
        defer { subscription.cancel() }

        store.play.playSandboxIntersection(x: 2, y: 3)
        #expect(store.play.sandboxEngine.grid[3][2] == .black)
        #expect(changes.contains(.liveGame))
        changes.removeAll()

        store.play.playSandboxIntersection(x: 2, y: 3)
        #expect(store.play.sandboxMoves.count == 1)
        #expect(store.play.sandboxNextColor == .white)
        #expect(changes.contains(.toast))

        store.play.playSandboxIntersection(x: 4, y: 1)
        #expect(store.play.sandboxEngine.grid[1][4] == .white)
        changes.removeAll()
        store.play.undoSandboxMove()
        #expect(store.play.sandboxEngine.grid[1][4] == nil)
        #expect(store.play.sandboxEngine.grid[3][2] == .black)
        #expect(store.play.sandboxMoves.count == 1)
        #expect(store.play.sandboxNextColor == .white)
        #expect(changes.contains(.liveGame))
    }

    @Test("Sending a game to review switches workspaces and creates an independent replay")
    func transferToArchive() {
        let store = makeStore()
        store.play.playSandboxIntersection(x: 2, y: 1)
        store.play.playSandboxIntersection(x: 5, y: 6)
        var requested: [AppWorkspace] = []
        store.context.onRequestSwitchWorkspace = { requested.append($0) }
        var changes: [StoreDomain] = []
        let subscription = store.didChange.sink { changes.append($0) }
        defer { subscription.cancel() }

        store.sendCurrentPlayBoardToArchive()
        #expect(requested == [.archive])
        #expect(changes.contains(.archive))
        #expect(store.archive.activeSGF?.moves == store.play.sandboxMoves)
        #expect(store.archive.currentMoveIndex == 2)
        #expect(store.archive.replayBoard == store.play.sandboxEngine.grid)

        store.archive.seekArchiveMove(1)
        #expect(store.archive.replayBoard[6][5] == nil)
        #expect(store.play.sandboxEngine.grid[6][5] == .white)
        store.play.undoSandboxMove()
        store.archive.seekArchiveMove(2)
        #expect(store.archive.replayBoard[6][5] == .white)
        #expect(store.play.sandboxEngine.grid[6][5] == nil)
    }

    @Test("Separate app stores share neither feature state nor notifications")
    func rootsAreIndependent() {
        let first = makeStore()
        let second = makeStore()
        #expect(first.account !== second.account)
        #expect(first.community !== second.community)
        #expect(first.spectate !== second.spectate)
        #expect(first.settings !== second.settings)
        var changes: [StoreDomain] = []
        let subscription = second.didChange.sink { changes.append($0) }
        defer { subscription.cancel() }

        first.play.playSandboxIntersection(x: 3, y: 3)
        first.archive.loadCustomSGF("(;SZ[9]AB[aa];W[bc];B[dd])", sourceTitle: "Local")
        first.archive.seekArchiveMove(0)
        #expect(first.archive.replayBoard.count == 9)
        #expect(first.archive.replayBoard[0][0] == .black)
        #expect(first.archive.replayBoard[2][1] == nil)
        #expect(second.play.sandboxMoves.isEmpty)
        #expect(second.archive.activeSGF == nil)
        #expect(changes.isEmpty)
    }

    @Test("Room, lobby, account and play pushes update their own stores through one publisher")
    func pushRouting() {
        let store = makeStore()
        var changes: [StoreDomain] = []
        let subscription = store.didChange.sink { changes.append($0) }
        defer { subscription.cancel() }

        let message = RoomChatMessage(senderUID: 10, senderName: "Player", content: "hello")
        store.handleGlobalPushEvent(.roomChatMessage(message))
        #expect(store.spectate.roomChatMessages == [message])
        #expect(store.community.privateMessages.isEmpty)
        #expect(changes == [.chat])

        changes.removeAll()
        store.handleGlobalPushEvent(.lobbyUserCount(.init(totalUserCount: 42)))
        #expect(store.community.lobbyOnlineTotalCount == 42)
        #expect(store.spectate.activeRoomUsersTotalCount == 0)
        #expect(changes == [.community])

        changes.removeAll()
        store.handleGlobalPushEvent(.gameMoneyChange(.init(totalMoney: 1, changeMoney: 1)))
        #expect(changes == [.diagnostics, .accountInbox])

        changes.removeAll()
        store.play.isAutoMatching = true
        store.handleGlobalPushEvent(.autoInviteCancelled(.init()))
        #expect(!store.play.isAutoMatching)
        #expect(changes == [.toast, .liveGame])
        #expect(store.archive.activeSGF == nil)
    }

    @Test("Active observers do not retain the root or feature stores")
    func observersReleaseStores() async {
        var store: AppStore? = makeStore()
        weak var root: AppStore?
        weak var context: AppContext?
        weak var play: PlayStore?
        weak var archive: ArchiveStore?
        root = store
        context = store?.context
        play = store?.play
        archive = store?.archive
        store?.startObservers()
        await Task.yield()
        store = nil
        await Task.yield()
        #expect(root == nil)
        #expect(context == nil)
        #expect(play == nil)
        #expect(archive == nil)
    }
}
