import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@Suite("End-to-end Push Routing & Message Audit Fixes")
@MainActor
struct MessageRoutingTests {

    @Test("AppStore forwards all 6 previously omitted AccountStore push events")
    func accountStoreRoutingCompleteness() {
        let store = AppStore()

        store.handleGlobalPushEvent(.taskAwardNotify(TaskAwardNotify(taskID: 101, notifyType: 1, finishCount: 1, message: "每日首胜任务达成")))
        #expect(store.context.toastMessage.contains("每日首胜任务达成"))

        store.handleGlobalPushEvent(.registerAwardMoney(RegisterAwardMoneyNotify(money: 5000, desc: "新人登录奖励 5000 狐币")))
        #expect(store.context.toastMessage.contains("新人登录奖励"))

        store.handleGlobalPushEvent(.roomVoteRebate(RoomVoteRebateNotify(seasonKey: "2026S4", isTriggerRebate: true, vipRebateMoney: 2000)))
        #expect(store.context.toastMessage.contains("2000"))

        let beforeLogCount = store.context.recentPushLog.count
        store.handleGlobalPushEvent(.flyCutterRoomScore(FlyCutterRoomScoreNotify(winnerUID: 10, score: 3, gameLimit: 5)))
        store.handleGlobalPushEvent(.enterFlyCutterRoomSfx(EnterFlyCutterRoomSfxNotify(supportRankOrder: 1)))
        store.handleGlobalPushEvent(.roomChampionScore(RoomChampionScoreNotify(winnerUID: 11, winnerScore: 100, loserUID: 22, loserScore: 80)))
        #expect(store.context.recentPushLog.count >= beforeLogCount + 3)
    }

    @Test("CommunityStore merges multi-packet 20046:201 chunks and preserves nickname/grade on sparse 20046:404 deltas")
    func lobbyChunkAndSparseDeltaMerge() throws {
        let store = AppStore()

        // Chunk 1 (uid 1240402 matches real captured 20046:404 hex `0a0608d2da4b38001098441801`)
        let p1 = LobbyPlayerEntry(uid: 1240402, username: "fox_master", nickname: "野狐棋圣", grade: 27, canInvite: true, status: .playing)
        store.handleGlobalPushEvent(.lobbyUserListChunk(SubscribeLobbyResponse(result: 0, users: [p1], currentPage: 1, totalPages: 2, totalUserCount: 4500, lobbyID: 1)))
        #expect(store.community.lobbyOnlineUsers.count == 1)
        #expect(store.community.lobbyOnlineTotalCount == 4500)

        // Chunk 2 adds a new player without dropping chunk 1
        let p2 = LobbyPlayerEntry(uid: 998877, username: "alpha_go", nickname: "清风手谈", grade: 25, canInvite: true, status: .idle)
        store.handleGlobalPushEvent(.lobbyUserListChunk(SubscribeLobbyResponse(result: 0, users: [p2], currentPage: 2, totalPages: 2, totalUserCount: 4500, lobbyID: 1)))
        #expect(store.community.lobbyOnlineUsers.count == 2)

        // Sparse wire delta for uid=1240402 (captured real 13B hex `0a0608d2da4b38001098441801`)
        let capturedHex = "0a0608d2da4b38001098441801"
        let capturedBytes = Data(stride(from: 0, to: capturedHex.count, by: 2).compactMap { idx in
            let s = capturedHex.index(capturedHex.startIndex, offsetBy: idx)
            let e = capturedHex.index(s, offsetBy: 2)
            return UInt8(capturedHex[s..<e], radix: 16)
        })
        let deltaNotify = try LobbyUserInfoChangeNotify.decodeProtobuf(capturedBytes)
        store.handleGlobalPushEvent(.lobbyUserInfoChange(deltaNotify))

        let updated = try #require(store.community.lobbyOnlineUsers.first { $0.uid == 1240402 })
        #expect(updated.nickname == "野狐棋圣")
        #expect(updated.grade == 27)
        #expect(updated.canInvite == false)
    }

    @Test("AppStore routes calculateAnswer, drawAnswer, and admitWinAnswer to PlayStore with clear user feedback")
    func gameplayAnswerNotifications() throws {
        let store = AppStore()

        let rejectedCalc = try CalculateAnswerNotify.decodeProtobuf(Data([0x08, 0x00]))
        store.handleGlobalPushEvent(.calculateAnswer(rejectedCalc))
        #expect(store.play.liveStatusText.contains("拒绝"))
        #expect(store.context.toastIsError == true)

        store.handleGlobalPushEvent(.drawAnswer(DrawAnswerNotify(result: 1, countdown: nil, roomKey: nil)))
        #expect(store.play.liveStatusText.contains("和棋"))
        #expect(store.context.toastIsError == true)

        store.handleGlobalPushEvent(.admitWinAnswer(AdmitWinAnswerNotify(result: 0, roomKey: nil)))
        #expect(store.play.liveStatusText.contains("同意申请胜负"))
        #expect(store.context.toastIsError == false)
    }
}
