import YehuGoKit

@MainActor
struct RoomSupportClient {
    var fetch: (BetGameKey, Int32) async throws -> SupportBetInfoResponse
    var place: (BetGameKey, Int32, Int64, Int64) async throws -> SupportBetResponse
    var share: (GameRoomKey, BroadcastServerNode) async throws -> GetShareRoomInfoResponse

    init(sdk: YehuGoSDK) {
        fetch = { key, stage in
            try await sdk.interaction.fetchSupportBetInfo(roomKey: key.roomKey, gameNo: key.gameNo, stage: stage)
        }
        place = { key, stage, uid, money in
            try await sdk.interaction.placeSupportBet(
                roomKey: key.roomKey, gameNo: key.gameNo, stage: stage, targetUID: uid, money: money
            )
        }
        share = { key, server in
            try await sdk.broadcast.fetchShareRoomInfo(roomKey: key, broadcastServer: server)
        }
    }
}

extension BetGameKey {
    func accepts(_ reply: BetGameKey?) -> Bool {
        guard let reply else { return true }
        return (!reply.roomKey.isValid || roomKey.matches(reply.roomKey))
            && (gameNo == 0 || reply.gameNo == 0 || gameNo == reply.gameNo)
    }

    func merging(_ other: BetGameKey?) -> BetGameKey {
        guard let other, accepts(other) else { return self }
        var merged = self
        if other.roomKey.isValid {
            if merged.serverID == 0 { merged.serverID = other.serverID }
            if merged.serverType == 0 { merged.serverType = other.serverType }
            if merged.roomCreateTime == 0 { merged.roomCreateTime = other.roomCreateTime }
        }
        if merged.gameNo == 0 { merged.gameNo = other.gameNo }
        return merged
    }
}

extension SupportBetInfoResponse {
    var currentStage: Int32? {
        if let state = stageSupportState, state.stage > 0 { return state.stage }
        let stages = stageBetSides.compactMap { $0.stageSummary?.stage } + playerStageSides.map(\.stage)
        let unique = Set(stages.filter { $0 > 0 })
        return unique.count == 1 ? unique.first : nil
    }
}

extension SupportBetResponse {
    func matches(stage: Int32, targetUID: Int64) -> Bool {
        // Some replies only carry a result code. Check every detail the server did echo.
        if let side = playerStageSideInfo,
           (side.stage != 0 && side.stage != stage) || (side.betUID != 0 && side.betUID != targetUID) {
            return false
        }
        if let user = currentBetUser,
           (user.stage != 0 && user.stage != stage) || (user.betUID != 0 && user.betUID != targetUID) {
            return false
        }
        return true
    }
}
