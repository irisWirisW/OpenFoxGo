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

    @Test("Zero-based stage 0 and snapshot gameNo are used without requiring a prior support push")
    func zeroBasedStageAndSnapshotGameNo() async {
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
        snapshot.gameNo = 2026041899
        snapshot.supportConfig = GameSupportConfig(
            allowSupport: true,
            sections: [
                GameSupportSection(stage: 0, startHand: 1, endHand: 60),
                GameSupportSection(stage: 1, startHand: 61, endHand: 140),
            ]
        )
        app.play.applyLiveSnapshot(snapshot)

        var fetchedStage: Int32?
        var placedStage: Int32?
        var placedKey: BetGameKey?
        var client = RoomSupportClient(sdk: app.context.sdk)
        client.fetch = { requested, stage in
            fetchedStage = stage
            #expect(requested == BetGameKey(roomKey: key, gameNo: 2026041899))
            let side = SupportStageSummary(stage: 0, betUID: 11, betTotalCount: 3, betTotalMoney: 9000)
            return SupportBetInfoResponse(
                stageBetSides: [.init(stageSummary: side)],
                stageSupportState: .init(stage: 0, isEnded: false),
                betGameKey: requested
            )
        }
        client.place = { sent, stage, uid, money in
            placedKey = sent
            placedStage = stage
            #expect(uid == 11)
            #expect(money == 1000)
            return SupportBetResponse(
                playerStageSideInfo: .init(stage: 0, betUID: 11),
                betGameKey: sent
            )
        }
        client.share = { _, _ in
            Issue.record("Unexpected room summary")
            throw CancellationError()
        }

        let store = SpectateStore(context: app.context, play: app.play, support: client)
        store.activeSpectatingRoom = LiveRoomBrief(
            order: 1, roomKey: key, broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 5),
            users: [BroadcastUserInfo(uid: 22, stoneColor: .white), BroadcastUserInfo(uid: 11, stoneColor: .black)],
            state: 2, obCount: 0, moveNum: 12, blackWinrate: 0, title: "", chessID: 0,
            betState: 1, allowBet: true, gameNo: 2026041800
        )

        await store.placeRoomSupportBet(blackSide: true)
        #expect(fetchedStage == 0)
        #expect(placedStage == 0)
        #expect(placedKey == BetGameKey(roomKey: key, gameNo: 2026041899))
        #expect(!store.context.toastIsError)
    }

    @Test("Rooms with support disabled block betting locally and surface clear messaging")
    func supportDisabledGating() async {
        let store = await makeStore { client in
            client.share = { _, _ in GetShareRoomInfoResponse(obCount: 15) }
        }
        store.activeSpectatingRoom?.allowBet = false

        await store.placeRoomSupportBet(blackSide: true)
        #expect(store.context.toastIsError)
        #expect(store.context.toastMessage.contains("未开启押分"))

        await store.fetchRoomSupportBetInfo()
        #expect(store.context.toastIsError)
        #expect(store.context.toastMessage.contains("未开启押分"))
    }

    @Test("Support error 160000 formats human-readable reason while preserving numeric code")
    func supportError160000Toast() async {
        let store = await makeStore { client in
            client.fetch = { _, stage in
                #expect(stage == 0)
                return SupportBetInfoResponse(result: 160000)
            }
            client.share = { _, _ in GetShareRoomInfoResponse(obCount: 5) }
        }
        await store.fetchRoomSupportBetInfo()
        #expect(store.context.toastIsError)
        #expect(store.context.toastMessage.contains("160000"))
        #expect(store.context.toastMessage.contains("NEC_INVALID_BET_GAME_KEY"))
    }

    @Test("Legacy 20010 pro broadcast room advances stages 0 -> 1 -> 2 by move count and blocks post-150 bets")
    func legacy20010StageProgressionAndClosing() async {
        let legacyKey = GameRoomKey(serverType: 20010, serverID: 1, roomID: 46055, createTime: 1776470000)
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
        snapshot.roomKey = legacyKey
        snapshot.gameNo = 2
        snapshot.moves = (0..<20).map { GoMove(index: $0 + 1, color: $0.isMultiple(of: 2) ? .black : .white, x: 3, y: 3) }
        app.play.applyLiveSnapshot(snapshot)

        var queriedStages: [Int32] = []
        var placedStages: [Int32] = []
        var client = RoomSupportClient(sdk: app.context.sdk)
        client.fetch = { requested, stage in
            queriedStages.append(stage)
            #expect(requested == BetGameKey(roomKey: legacyKey, gameNo: 2))
            let blackSide = SupportStageSummary(
                stage: stage, betUID: 11, betTotalCount: 8, betTotalMoney: 24000, betOdds: 1.72
            )
            let ended = (app.play.liveSnapshot?.moves.count ?? 0) > 150
            return SupportBetInfoResponse(
                stageBetSides: [.init(stageSummary: blackSide)],
                stageSupportState: .init(stage: stage, isEnded: ended),
                betGameKey: requested
            )
        }
        client.place = { sent, stage, uid, money in
            placedStages.append(stage)
            #expect(sent == BetGameKey(roomKey: legacyKey, gameNo: 2))
            #expect(uid == 11)
            #expect(money == 1000)
            return SupportBetResponse(
                playerStageSideInfo: .init(stage: stage, betUID: 11),
                betGameKey: sent
            )
        }

        let store = SpectateStore(context: app.context, play: app.play, support: client)
        store.activeSpectatingRoom = LiveRoomBrief(
            order: 1, roomKey: legacyKey, broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 6),
            users: [
                BroadcastUserInfo(uid: 11, grade: 109, identity: 1, stoneColor: .black),
                BroadcastUserInfo(uid: 22, grade: 109, identity: 1, stoneColor: .white),
            ],
            state: 2, obCount: 300, moveNum: 20, blackWinrate: 0, title: "", chessID: 0,
            betState: 1, allowBet: true, gameNo: 2
        )

        // Move 20 -> Stage 0 query & bet
        await store.fetchRoomSupportBetInfo()
        #expect(queriedStages == [0])
        #expect(store.context.toastMessage.contains("黑方 8人 / 24000币 (1.72倍)"))

        // Advance to Move 68 -> automatically advances to Stage 1 despite cached Stage 0
        snapshot.moves = (0..<68).map { GoMove(index: $0 + 1, color: $0.isMultiple(of: 2) ? .black : .white, x: 4, y: 4) }
        app.play.applyLiveSnapshot(snapshot)
        await store.placeRoomSupportBet(blackSide: true)
        #expect(queriedStages == [0, 1])
        #expect(placedStages == [1])
        #expect(!store.context.toastIsError)

        // Advance to Move 160 (> 150) -> queries Stage 2 summary, blocks new bets
        snapshot.moves = (0..<160).map { GoMove(index: $0 + 1, color: $0.isMultiple(of: 2) ? .black : .white, x: 5, y: 5) }
        app.play.applyLiveSnapshot(snapshot)
        await store.placeRoomSupportBet(blackSide: true)
        #expect(queriedStages == [0, 1, 2])
        #expect(placedStages == [1])
        #expect(store.context.toastIsError)
    }

    @Test("Legacy 20010 handicap room uses single-range Stage 0 and closes betting after move 50")
    func legacy20010SingleRangeHandicapRoom() async {
        let legacyKey = GameRoomKey(serverType: 20010, serverID: 1, roomID: 46235)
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
        snapshot.roomKey = legacyKey
        snapshot.rule = ProtoGameRule(playingType: 2, handicap: 4, komi: 50, blackUID: 11, whiteUID: 22)
        snapshot.moves = (0..<60).map { GoMove(index: $0 + 1, color: $0.isMultiple(of: 2) ? .white : .black, x: 3, y: 3) }
        app.play.applyLiveSnapshot(snapshot)

        var queriedStages: [Int32] = []
        var placedCount = 0
        var client = RoomSupportClient(sdk: app.context.sdk)
        client.fetch = { requested, stage in
            queriedStages.append(stage)
            return SupportBetInfoResponse(
                stageBetSides: [.init(stageSummary: .init(stage: stage, betUID: 11, betTotalCount: 3, betTotalMoney: 5000))],
                stageSupportState: .init(stage: stage, isEnded: true),
                betGameKey: requested
            )
        }
        client.place = { _, _, _, _ in
            placedCount += 1
            return SupportBetResponse()
        }

        let store = SpectateStore(context: app.context, play: app.play, support: client)
        store.activeSpectatingRoom = LiveRoomBrief(
            order: 1, roomKey: legacyKey, broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 8),
            users: [
                BroadcastUserInfo(uid: 11, grade: 26, identity: 0, stoneColor: .black),
                BroadcastUserInfo(uid: 22, grade: 109, identity: 1, stoneColor: .white),
            ],
            state: 2, obCount: 100, moveNum: 60, blackWinrate: 0, title: "", chessID: 0,
            betState: 1, allowBet: true, gameNo: 1
        )

        await store.placeRoomSupportBet(blackSide: true)
        #expect(queriedStages == [0])
        #expect(placedCount == 0)
        #expect(store.context.toastIsError)
    }
}
