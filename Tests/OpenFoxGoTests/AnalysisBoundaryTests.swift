import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct AnalysisBoundaryTests {
    private func store() -> AppStore {
        let store = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        store.context.autoAnalyzeEveryMove = false
        return store
    }

    @Test("Transferring a live handicap game preserves its position, rules and komi")
    func liveToArchive() async throws {
        let app = store()
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)
        let key = GameRoomKey(serverType: 31000, serverID: 1, roomID: 7)
        await session.attachLiveRoom(roomKey: key, rule: ProtoGameRule(playingType: 2, handicap: 2, komi: 325))
        app.play.applyLiveSnapshot(await session.currentSnapshot())
        app.sendCurrentPlayBoardToArchive()
        let position = try #require(app.archive.archivePosition)
        #expect(position == app.play.playPosition)
        #expect(position.rules == .japanese && position.komi == 0.5)
        #expect(position.setupBlack.count == 2 && position.nextPlayer == .white)
        #expect(app.archive.replayBoard == position.replay().grid)
        #expect(app.archive.replayBoard == app.play.liveSnapshot?.grid)
    }

    @Test("Reviewing a variation analyses just the displayed line, with the SGF komi")
    func variation() throws {
        let app = store()
        let archive = app.archive
        archive.loadCustomSGF("(;SZ[19]KM[6.5];B[aa];W[bb];B[cc];W[dd])", sourceTitle: "Local")
        archive.seekArchiveMove(2)
        archive.playArchiveVariationIntersection(x: 7, y: 7)
        let position = try #require(archive.archivePosition)
        let request = position.judgementRequest(uid: 0)
        #expect(request.komi == 650 && request.curStoneColor == 2)
        #expect(position.nextPlayer == archive.archiveNextColor)
        #expect(SGFGame.parse(request.sgf).moves.map(\.sgfCoordinate) == ["aa", "bb", "hh"])
        #expect(position.replay().grid == archive.replayBoard)
        archive.resetArchiveVariation()
        #expect(archive.archivePosition?.nextPlayer == .black)
        #expect(archive.archivePosition?.moves.count == 2)
    }
}
