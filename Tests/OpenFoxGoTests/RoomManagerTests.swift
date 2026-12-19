import AppKit
import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
@Suite("Unified Lobby & Room Manager")
struct RoomManagerTests {
    private static let sampleSGF1 = "(;FF[4]GM[1]SZ[19]PB[Alpha]PW[Beta];B[pd];W[dd];B[pq];W[dp])"
    private static let sampleSGF2 = "(;FF[4]GM[1]SZ[19]PB[Shin]PW[Ke];B[qd];W[dc];B[cp];W[pp];B[eq])"

    private func makeTestStore() -> AppStore {
        let sdk = YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test-room-mgr"))
        var prefs = SavedDemoCredentials()
        prefs.localAnalysisEnabled = false
        prefs.remoteAnalysisEnabled = false
        return AppStore(sdk: sdk, preferences: prefs)
    }

    @Test("App launches in unified Lobby with zero open room tabs")
    func defaultStateStartsInLobby() {
        let store = makeTestStore()
        #expect(store.rooms.activeTarget == .lobby)
        #expect(store.rooms.openRooms.isEmpty)
        #expect(store.rooms.activeRoom == nil)
    }

    @Test("Entering local Human-vs-AI and Free Sandbox reuses single localPlay room and updates title/badge")
    func localPlayRoomLifecycle() {
        let store = makeTestStore()
        // Without a configured KataGo binary, requesting AI falls back gracefully to Free Sandbox
        let id = store.rooms.enterLocalPlayRoom(opponentMode: .aiWhite)
        #expect(id != nil)
        #expect(store.rooms.openRooms.count == 1)
        #expect(store.rooms.activeTarget == .room(id!))
        #expect(store.rooms.activeRoom?.kind == .localPlay)
        #expect(store.rooms.activeRoom?.title == "自由摆棋")
        #expect(store.play.localGTPMode == .off)

        // Switching to Free Sandbox reuses the same tab without duplicating
        let id2 = store.rooms.enterLocalPlayRoom(opponentMode: .off)
        #expect(id2 == id)
        #expect(store.rooms.openRooms.count == 1)
        #expect(store.rooms.activeRoom?.title == "自由摆棋")

        // Playing moves updates the move badge on the localPlay tab
        store.play.playSandboxIntersection(x: 3, y: 3)
        store.play.playSandboxIntersection(x: 15, y: 15)
        #expect(store.rooms.activeRoom?.badgeText == "2手")

        // Returning to lobby keeps the room tab open
        store.rooms.selectLobby()
        #expect(store.rooms.activeTarget == .lobby)
        #expect(store.rooms.openRooms.count == 1)

        // Closing the room removes it and stays in lobby
        let closed = store.rooms.closeRoom(id: id!)
        #expect(closed)
        #expect(store.rooms.openRooms.isEmpty)
        #expect(store.rooms.activeTarget == .lobby)
    }

    @Test("Multiple SGF Review rooms preserve independent SGF content, move cursor, and variations")
    func multipleReviewRoomsSnapshotAndRestore() {
        let store = makeTestStore()

        let r1 = store.rooms.openReviewRoom(rawSGF: Self.sampleSGF1, sourceTitle: "Alpha vs Beta")
        store.archive.seekArchiveMove(2)
        store.archive.playArchiveVariationIntersection(x: 9, y: 9)
        #expect(store.archive.activeSGF?.blackPlayer == "Alpha")
        #expect(store.archive.currentMoveIndex == 2)
        #expect(store.archive.variationMoves.count == 1)

        let r2 = store.rooms.openReviewRoom(rawSGF: Self.sampleSGF2, sourceTitle: "Shin vs Ke")
        #expect(r1 != r2)
        #expect(store.rooms.openRooms.count == 2)
        #expect(store.rooms.activeTarget == .room(r2))
        #expect(store.archive.activeSGF?.blackPlayer == "Shin")
        store.archive.seekArchiveMove(4)
        #expect(store.archive.currentMoveIndex == 4)
        #expect(store.archive.variationMoves.isEmpty)

        // Switch back to first review room — restores SGF 1, cursor=2, and 1 variation move
        store.rooms.selectRoom(id: r1)
        #expect(store.rooms.activeTarget == .room(r1))
        #expect(store.archive.activeSGF?.blackPlayer == "Alpha")
        #expect(store.archive.currentMoveIndex == 2)
        #expect(store.archive.variationMoves.count == 1)

        // Switch back to second review room — restores SGF 2, cursor=4, no variation
        store.rooms.selectRoom(id: r2)
        #expect(store.archive.activeSGF?.blackPlayer == "Shin")
        #expect(store.archive.currentMoveIndex == 4)
        #expect(store.archive.variationMoves.isEmpty)

        // Closing active tab r2 activates r1 automatically
        #expect(store.rooms.closeRoom(id: r2))
        #expect(store.rooms.openRooms.count == 1)
        #expect(store.rooms.activeTarget == .room(r1))
        #expect(store.archive.activeSGF?.blackPlayer == "Alpha")
        #expect(store.archive.currentMoveIndex == 2)

        // Closing last review tab returns to lobby and clears archive
        #expect(store.rooms.closeRoom(id: r1))
        #expect(store.rooms.openRooms.isEmpty)
        #expect(store.rooms.activeTarget == .lobby)
        #expect(store.archive.activeSGF == nil)
    }

    @Test("Sending sandbox board to review opens a new Review room tab while keeping workspace callback")
    func sendToArchiveOpensReviewRoom() {
        let store = makeTestStore()
        var switchedWorkspaces: [AppWorkspace] = []
        store.context.onRequestSwitchWorkspace = { switchedWorkspaces.append($0) }

        _ = store.rooms.enterLocalPlayRoom(opponentMode: .off)
        store.play.playSandboxIntersection(x: 3, y: 3)
        store.play.playSandboxIntersection(x: 15, y: 3)

        store.sendCurrentPlayBoardToArchive()
        #expect(switchedWorkspaces == [.archive])
        #expect(store.rooms.openRooms.count == 2)
        #expect(store.rooms.activeRoom?.kind == .review)
        #expect(store.archive.activeSGF?.moves.count == 2)
    }

    @Test("Active live match auto-opens tab at index 0 and blocks accidental close until game ends")
    func liveMatchTabAutoOpenAndCloseGuard() async {
        let store = makeTestStore()
        _ = store.rooms.enterLocalPlayRoom(opponentMode: .off)

        let key = GameRoomKey(serverType: 31000, serverID: 2, roomID: 888, createTime: 1_700_000_000)
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1001)
        await session.attachLiveRoom(roomKey: key)
        var playingSnap = await session.currentSnapshot()
        playingSnap.phase = .playing
        playingSnap.roomKey = key
        store.play.applyLiveSnapshot(playingSnap)
        store.context.notify(.liveGame)

        #expect(store.rooms.openRooms.count == 2)
        guard let liveTab = store.rooms.openRooms.first else {
            Issue.record("Expected live match tab at index 0")
            return
        }
        #expect(liveTab.kind == .liveMatch(key))
        #expect(store.rooms.activeTarget == .room(liveTab.id))

        // Attempting to close while game is still playing must be blocked
        #expect(store.rooms.closeRoom(id: liveTab.id) == false)
        #expect(store.rooms.openRooms.contains(where: { $0.id == liveTab.id }))

        // Once game ends, closing the live match tab succeeds
        var endedSnap = playingSnap
        endedSnap.phase = .ended(summary: "黑中盘胜")
        store.play.applyLiveSnapshot(endedSnap)
        store.context.notify(.liveGame)
        #expect(store.rooms.openRooms.first?.badgeText == "已结束")

        #expect(store.rooms.closeRoom(id: liveTab.id) == true)
        #expect(!store.rooms.openRooms.contains(where: { $0.id == liveTab.id }))
    }

    @Test("Ending online session closes online rooms while preserving local play and local review rooms")
    func endOnlineSessionKeepsLocalRooms() async {
        let store = makeTestStore()
        let localID = store.rooms.enterLocalPlayRoom(opponentMode: .off)!
        let reviewID = store.rooms.openReviewRoom(rawSGF: Self.sampleSGF1, sourceTitle: "Local SGF")

        let key = GameRoomKey(serverType: 31000, serverID: 1, roomID: 99, createTime: 100)
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 10)
        await session.attachLiveRoom(roomKey: key)
        var playingSnap = await session.currentSnapshot()
        playingSnap.phase = .playing
        playingSnap.roomKey = key
        store.play.applyLiveSnapshot(playingSnap)
        store.context.notify(.liveGame)
        #expect(store.rooms.openRooms.count == 3)

        store.rooms.endOnlineSession()
        #expect(store.rooms.openRooms.count == 2)
        #expect(store.rooms.openRooms.map(\.id) == [localID, reviewID])
        #expect(store.rooms.activeTarget == .lobby)
    }

    @Test("Spectate room entry requires FGW connection")
    func spectateRequiresConnection() {
        let store = makeTestStore()
        let room = LiveRoomBrief(
            order: 1,
            roomKey: GameRoomKey(serverType: 31000, serverID: 1, roomID: 42, createTime: 100),
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [],
            state: 2,
            obCount: 10,
            moveNum: 25,
            blackWinrate: 0,
            title: "",
            chessID: 0
        )
        let entered = store.rooms.enterSpectateRoom(room)
        #expect(entered == nil)
        #expect(store.rooms.openRooms.isEmpty)
        #expect(store.rooms.activeTarget == .lobby)
    }

    @Test("RoomManagerStore and AppStore do not leak when rooms are opened and closed")
    func roomManagerReleasesCleanly() {
        weak var weakStore: AppStore?
        weak var weakRooms: RoomManagerStore?
        do {
            let store = makeTestStore()
            weakStore = store
            weakRooms = store.rooms
            _ = store.rooms.enterLocalPlayRoom(opponentMode: .aiWhite)
            _ = store.rooms.openReviewRoom(rawSGF: Self.sampleSGF1, sourceTitle: "LeakCheck")
            store.rooms.selectLobby()
        }
        #expect(weakStore == nil)
        #expect(weakRooms == nil)
    }

    @Test("ChatTableScrollController keeps scroll position anchored when user scrolls up and new messages arrive")
    func chatScrollRespectsUserReadingHistory() {
        final class StubDataSource: NSObject, NSTableViewDataSource {
            var count: Int = 0
            func numberOfRows(in tableView: NSTableView) -> Int { count }
        }

        let ds = StubDataSource()
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
        let tableView = NSTableView(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
        tableView.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Msg")))
        tableView.headerView = nil
        tableView.rowHeight = 40
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.dataSource = ds
        scrollView.documentView = tableView
        scrollView.layoutSubtreeIfNeeded()

        let controller = ChatTableScrollController(scrollView: scrollView, tableView: tableView)

        // Load 20 messages -> should auto-scroll to bottom
        var ids = (0..<20).map { "m-\($0)" }
        ds.count = ids.count
        controller.update(messageIDs: ids)
        #expect(controller.isPinnedToBottom)
        #expect(controller.unreadCountWhileScrolledUp == 0)
        let initialBottom = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        #expect(initialBottom > 400)
        #expect(abs(scrollView.contentView.bounds.origin.y - initialBottom) <= 2)

        // User scrolls upward to read earlier messages (y = 200)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(!controller.isPinnedToBottom)

        // 3 new messages arrive -> viewport must NOT be pulled to bottom
        ids.append(contentsOf: ["m-20", "m-21", "m-22"])
        ds.count = ids.count
        controller.update(messageIDs: ids)
        #expect(!controller.isPinnedToBottom)
        #expect(controller.unreadCountWhileScrolledUp == 3)
        #expect(abs(scrollView.contentView.bounds.origin.y - 200) <= 2)

        // Capped buffer trims 2 oldest rows from front and adds 2 at back -> viewport compensates by -80pt
        ids.removeFirst(2)
        ids.append(contentsOf: ["m-23", "m-24"])
        ds.count = ids.count
        controller.update(messageIDs: ids)
        #expect(!controller.isPinnedToBottom)
        #expect(controller.unreadCountWhileScrolledUp == 5)
        #expect(abs(scrollView.contentView.bounds.origin.y - 120) <= 2)

        // Explicit jump to bottom re-pins and clears unread counter
        controller.scrollToBottom()
        #expect(controller.isPinnedToBottom)
        #expect(controller.unreadCountWhileScrolledUp == 0)
        let expectedBottom = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        #expect(abs(scrollView.contentView.bounds.origin.y - expectedBottom) <= 2)

        // Next incoming message auto-scrolls again because user is back at the bottom
        ids.append("m-25")
        ds.count = ids.count
        controller.update(messageIDs: ids)
        #expect(controller.isPinnedToBottom)
        let newBottom = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        #expect(abs(scrollView.contentView.bounds.origin.y - newBottom) <= 2)
    }
}
