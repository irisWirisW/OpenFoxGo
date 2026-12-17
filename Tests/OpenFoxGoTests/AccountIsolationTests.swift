import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
private final class SwitchingTransport: HTTPTransport {
    var beforeReply: (() -> Void)?
    private(set) var requestCount = 0

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        beforeReply?()
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let body = #"{"result":0,"chessid":"old","chess":"(;SZ[9];B[aa])","chesslist":[{"chessid":"old"}]}"#
        return (Data(body.utf8), response)
    }
}

@MainActor
struct AccountIsolationTests {
    private func makeApp(transport: SwitchingTransport = SwitchingTransport()) -> AppStore {
        let sdk = YehuGoSDK(httpClient: YehuGoClient(transport: transport))
        let app = AppStore(sdk: sdk, preferences: SavedDemoCredentials())
        app.context.autoAnalyzeEveryMove = false
        return app
    }

    @Test("Ending an account session clears private conversations, badges and account details")
    func resetAccountData() {
        let app = makeApp()
        let peer = FollowPlayerInfo(uid: 8, nickname: "friend")
        let message = PrivateChatMessage(senderUID: 8, receiverUID: 1, content: "old")
        app.community.followList = [peer]
        app.community.selectedChatPeer = peer
        app.community.privateMessages = [8: [message]]
        app.community.privateUnreadCounts = [8: 1]
        app.community.inspectedIsBlacklisted = true
        app.account.lobbyAnnouncement = "old"
        app.account.unreadTaskCount = 3
        app.account.endOnlineSession()
        app.community.endOnlineSession()
        app.community.handlePush(.privateChatMessage(message))
        #expect(app.community.mergedChatPeers.isEmpty)
        #expect(app.community.selectedChatPeer == nil)
        #expect(app.community.privateMessages.isEmpty)
        #expect(app.community.privateUnreadCounts.isEmpty)
        #expect(!app.community.inspectedIsBlacklisted)
        #expect(app.account.lobbyAnnouncement.isEmpty)
        #expect(app.account.unreadTaskCount == 0)
    }

    @Test("A previous session's favorites response cannot overwrite an imported SGF")
    func delayedFavorites() async {
        let transport = SwitchingTransport()
        let app = makeApp(transport: transport)
        let local = "(;SZ[9];B[cc])"
        app.archive.loadCustomSGF(local, sourceTitle: "Local")
        transport.beforeReply = { [weak app] in app?.archive.endOnlineSession() }
        await app.archive.loadChessBooks(category: .myFavorites)
        #expect(transport.requestCount == 1)
        #expect(app.archive.chessCategory == .highDanLive)
        #expect(app.archive.chessBooks.isEmpty)
        #expect(app.archive.activeRawSGF == local)
        #expect(app.archive.replayBoard[2][2] == .black)
        #expect(!app.archive.isLoadingChessBooks)
    }

    @Test("Archived games and late downloads do not survive a session switch")
    func delayedArchiveDetail() async throws {
        let transport = SwitchingTransport()
        let app = makeApp(transport: transport)
        let book = try JSONDecoder().decode(ChessBookSummary.self, from: Data(#"{"chessid":"old"}"#.utf8))
        await app.archive.openChessBook(book)
        try #require(app.archive.activeSGF?.moves.count == 1)
        transport.beforeReply = { [weak app] in app?.archive.endOnlineSession() }
        await app.archive.openChessBook(book)
        #expect(app.archive.selectedChessBook == nil)
        #expect(app.archive.activeSGF == nil)
        #expect(app.archive.activeRawSGF.isEmpty)
        #expect(app.archive.currentMoveIndex == 0)
        #expect(app.archive.replayBoard[0][0] == nil)
        #expect(app.archive.aiStudyNote.isEmpty)
    }
}
