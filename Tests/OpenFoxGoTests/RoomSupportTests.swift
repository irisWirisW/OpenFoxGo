import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct RoomSupportTests {
    private let key = GameRoomKey(serverID: 7, roomID: 0, createTime: 123)

    private func makeStore(_ configure: (inout RoomSupportClient) -> Void) async -> SpectateStore {
        let app = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        app.context.autoAnalyzeEveryMove = false
        app.context.fgwStatus = FGWSessionStatus(
            host: "offline", port: 0, uid: 9, fgwHandle: 0, fgwServerID: 0,
            clientSessionID: 0, lastHeartbeatLatencyMs: nil
        )
        let session = app.context.sdk.makeLiveGameSession(localUID: 9)
        var snapshot = await session.currentSnapshot()
        snapshot.phase = .spectating
        snapshot.isSpectatingSession = true
        snapshot.roomKey = GameRoomKey(serverID: 7, roomID: 0)
        app.play.applyLiveSnapshot(snapshot)
        var client = RoomSupportClient(sdk: app.context.sdk)
        client.fetch = { _, _ in
            Issue.record("Unexpected query")
            throw CancellationError()
        }
        client.place = { _, _, _, _ in
            Issue.record("Unexpected bet")
            throw CancellationError()
        }
        client.share = { _, _ in
            Issue.record("Unexpected room summary")
            throw CancellationError()
        }
        configure(&client)
        let store = SpectateStore(context: app.context, play: app.play, support: client)
        store.activeSpectatingRoom = LiveRoomBrief(
            order: 1, roomKey: key, broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 5),
            users: [BroadcastUserInfo(uid: 22, stoneColor: .white), BroadcastUserInfo(uid: 11, stoneColor: .black)],
            state: 2, obCount: 0, moveNum: 0, blackWinrate: 0, title: "", chessID: 0
        )
        return store
    }

    @Test("Both sides use the active room, game and stage even with a partial snapshot", arguments: [true, false])
    func activeStage(black: Bool) async {
        let game = BetGameKey(roomKey: key, gameNo: 42)
        var sends = 0
        let store = await makeStore { client in
            client.fetch = { requested, stage in
                #expect(requested == game)
                #expect(stage == 3)
                let side = SupportStageSummary(stage: 3, betUID: 11, betTotalCount: 2, betTotalMoney: 4000)
                return SupportBetInfoResponse(stageBetSides: [.init(stageSummary: side)], betGameKey: game)
            }
            client.place = { sent, stage, uid, money in
                sends += 1
                #expect(sent == game)
                #expect(stage == 3)
                #expect(uid == (black ? 11 : 22))
                #expect(money == 1000)
                return SupportBetResponse(betGameKey: game)
            }
        }
        store.handlePush(.supportPush(.init(betGameKey: game, stageSupportState: .init(stage: 3))))
        store.handlePush(.supportPush(.init(betGameKey: .init(serverID: 5, roomID: 1), stageSupportState: .init(stage: 6))))
        await store.fetchRoomSupportBetInfo()
        #expect(store.context.toastMessage.contains("黑方 2人 / 4000币"))
        await store.placeRoomSupportBet(blackSide: black)
        #expect(sends == 1)
        #expect(!store.context.toastIsError)
    }

    @Test("Summary fallback is read-only when detailed queries fail")
    func fallback() async {
        var reads = 0
        let store = await makeStore { client in
            client.fetch = { _, _ in throw YehuGoError.decodingFailed("unavailable") }
            client.share = { room, server in
                #expect(room == key)
                #expect(server.serverID == 5)
                reads += 1
                return GetShareRoomInfoResponse(supportBlack: 110, supportWhite: 220)
            }
        }
        await store.fetchRoomSupportBetInfo()
        #expect(store.context.toastMessage.contains("房间汇总"))
        #expect(store.context.toastMessage.contains("押黑 110 / 押白 220"))
        await store.placeRoomSupportBet(blackSide: true)
        #expect(store.context.toastIsError)
        #expect(reads == 1)
    }

    @Test("An unavailable summary preserves the rejection code instead of showing zero totals")
    func missingSummary() async {
        let store = await makeStore { client in
            client.fetch = { _, _ in SupportBetInfoResponse(result: 73) }
            client.share = { _, _ in GetShareRoomInfoResponse(obCount: 9) }
        }
        await store.fetchRoomSupportBetInfo()
        #expect(store.context.toastIsError)
        #expect(store.context.toastMessage.contains("73"))
        #expect(!store.context.toastMessage.contains("押黑 0"))
    }

    @Test("An ending push wins over an earlier query even on the next click")
    func closingStage() async {
        let game = BetGameKey(roomKey: key, gameNo: 10)
        weak var target: SpectateStore?
        var calls = 0
        let store = await makeStore { client in
            client.fetch = { _, _ in
                calls += 1
                if calls == 1 {
                    target?.handlePush(.supportPush(.init(betGameKey: game, stageSupportState: .init(stage: 2, isEnded: true))))
                }
                return SupportBetInfoResponse(stageSupportState: .init(stage: 2), betGameKey: game)
            }
        }
        target = store
        await store.placeRoomSupportBet(blackSide: true)
        store.handlePush(.supportPush(.init(betGameKey: game, stageSupportState: .init(stage: 2))))
        await store.placeRoomSupportBet(blackSide: true)
        #expect(store.latestSupportBetInfo?.stageSupportState?.isEnded == true)
        #expect(store.context.toastIsError)
    }

    @Test("A rematch invalidates the old room summary even with the same room key")
    func staleSummary() async {
        weak var target: SpectateStore?
        let store = await makeStore { client in
            client.fetch = { _, _ in SupportBetInfoResponse(result: 4) }
            client.share = { room, _ in
                target?.handlePush(.broadcastReset(.init(roomKey: room)))
                return GetShareRoomInfoResponse(supportBlack: 101, supportWhite: 202)
            }
        }
        target = store
        await store.fetchRoomSupportBetInfo()
        #expect(store.latestShareRoomInfo == nil)
        #expect(!store.context.toastMessage.contains("房间汇总"))
        #expect(!store.isRequestingSupport)
    }

    @Test("Mismatched target or stage cannot confirm a bet", arguments: [
        SupportBetResponse(playerStageSideInfo: .init(stage: 2, betUID: 22)),
        SupportBetResponse(currentBetUser: .init(stage: 1, betUID: 11)),
    ])
    func wrongConfirmation(response: SupportBetResponse) async {
        let store = await makeStore { client in
            client.fetch = { _, _ in SupportBetInfoResponse(stageSupportState: .init(stage: 2)) }
            client.place = { _, _, _, _ in response }
        }
        await store.placeRoomSupportBet(blackSide: true)
        #expect(store.context.toastIsError)
        #expect(store.context.toastMessage.contains("结果未确认"))
    }

    @Test("Leaving or closing the room while checking the stage prevents submission", arguments: [true, false])
    func roomChange(close: Bool) async {
        weak var target: SpectateStore?
        let store = await makeStore { client in
            client.fetch = { _, _ in
                if close { target?.handlePush(.broadcastRoomClosed(.init(roomKey: key))) }
                else { target?.invalidateRoomRequests() }
                return SupportBetInfoResponse(stageSupportState: .init(stage: 1))
            }
        }
        target = store
        await store.placeRoomSupportBet(blackSide: false)
        #expect(store.latestSupportBetInfo == nil)
        #expect(!store.isRequestingSupport)
    }

    @Test("An unconfirmed submission uses the game from the query once and never retries")
    func ambiguousReply() async {
        let game = BetGameKey(roomKey: key, gameNo: 14)
        weak var target: SpectateStore?
        var sends = 0
        let store = await makeStore { client in
            client.fetch = { _, _ in
                SupportBetInfoResponse(stageSupportState: .init(stage: 4), betGameKey: game)
            }
            client.place = { actual, stage, _, _ in
                #expect(actual == game)
                #expect(stage == 4)
                sends += 1
                if sends == 1 { await target?.placeRoomSupportBet(blackSide: true) }
                throw YehuGoError.decodingFailed("invalid")
            }
        }
        target = store
        await store.placeRoomSupportBet(blackSide: true)
        #expect(sends == 1)
        #expect(store.context.toastMessage.contains("结果未确认"))
        #expect(!store.isRequestingSupport)
    }
}
