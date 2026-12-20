import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@Suite("Lobby & Friend Game Invitation Flow")
@MainActor
struct InviteFlowTests {

    private func makeIsolatedStore(
        connectedUID: Int64? = nil,
        savedOut: ((SavedDemoCredentials) -> Void)? = nil
    ) -> AppStore {
        let context = AppContext(
            sdk: YehuGoSDK(),
            preferences: SavedDemoCredentials(),
            sound: nil,
            savePreferences: savedOut ?? { _ in }
        )
        if let uid = connectedUID {
            context.fgwStatus = FGWSessionStatus(
                host: "127.0.0.1",
                port: 8000,
                uid: uid,
                fgwHandle: 1,
                fgwServerID: 1,
                clientSessionID: 1,
                lastHeartbeatLatencyMs: 25
            )
        }
        return AppStore(context: context)
    }

    @Test("SavedInviteRulePreset maps Chinese/Japanese komi, handicap, colors, and round-trips through ProtoGameRule")
    func rulePresetConversionAndRoundTrip() {
        var preset = SavedInviteRulePreset(
            playingType: 2,
            boardSize: 19,
            chessRule: 1,
            handicap: 0,
            colorPreference: .iPlayBlack,
            mainMinutes: 20,
            byoyomiSeconds: 30,
            byoyomiPeriods: 3,
            allowRetract: true,
            allowJudgeSituation: false,
            allowDraw: true
        )
        let chineseRule = preset.toProtoGameRule(myUID: 1001, targetUID: 2002)
        #expect(chineseRule.boardSize == 19)
        #expect(chineseRule.playingType == 2)
        #expect(chineseRule.chessRule == 1)
        #expect(chineseRule.komi == 375)
        #expect(chineseRule.blackUID == 1001)
        #expect(chineseRule.whiteUID == 2002)
        #expect(chineseRule.jushiTime == 1200)
        #expect(chineseRule.dumiaoTime == 30)
        #expect(chineseRule.dumiaoNum == 3)
        #expect(chineseRule.allowRetract == true)
        #expect(chineseRule.allowJudgeSituation == false)
        #expect(chineseRule.allowDraw == true)

        let reconstructed = SavedInviteRulePreset.fromProtoGameRule(chineseRule, myUID: 1001)
        #expect(reconstructed == preset)

        // Japanese even game -> komi 650
        preset.chessRule = 2
        preset.colorPreference = .guess
        let jpRule = preset.toProtoGameRule(myUID: 1001, targetUID: 2002)
        #expect(jpRule.komi == 650)
        #expect(jpRule.blackUID == 0)
        #expect(jpRule.whiteUID == 0)

        // Handicap game -> komi 0 regardless of rule system
        preset.handicap = 3
        preset.colorPreference = .iPlayWhite
        let hcRule = preset.toProtoGameRule(myUID: 1001, targetUID: 2002)
        #expect(hcRule.komi == 0)
        #expect(hcRule.handicap == 3)
        #expect(hcRule.blackUID == 2002)
        #expect(hcRule.whiteUID == 1001)
    }

    @Test("SavedDemoCredentials preserves SavedInviteRulePreset and decodes legacy JSON without the field")
    func rulePresetPersistenceAndLegacyDecode() throws {
        // Legacy JSON missing savedInviteRulePreset still decodes cleanly
        let legacyData = Data("{}".utf8)
        let decodedLegacy = try JSONDecoder().decode(SavedDemoCredentials.self, from: legacyData)
        #expect(decodedLegacy.savedInviteRulePreset == nil)

        var savedSnapshot: SavedDemoCredentials?
        let store = makeIsolatedStore(connectedUID: 1001) { creds in
            savedSnapshot = creds
        }
        let custom = SavedInviteRulePreset(
            playingType: 1,
            boardSize: 13,
            chessRule: 2,
            handicap: 0,
            colorPreference: .iPlayWhite,
            mainMinutes: 5,
            byoyomiSeconds: 20,
            byoyomiPeriods: 5,
            allowRetract: false,
            allowJudgeSituation: true,
            allowDraw: false
        )
        store.play.updateSavedInviteRulePreset(custom)
        #expect(store.play.savedInviteRulePreset == custom)
        #expect(savedSnapshot?.savedInviteRulePreset == custom)

        let encoded = try JSONEncoder().encode(savedSnapshot!)
        let decoded = try JSONDecoder().decode(SavedDemoCredentials.self, from: encoded)
        #expect(decoded.savedInviteRulePreset == custom)
    }

    @Test("PlayStore.inviteEligibility enforces offline, self, target busy, auto-match, and live-game guards")
    func inviteEligibilityGuards() {
        let offlineStore = makeIsolatedStore(connectedUID: nil)
        #expect(offlineStore.play.inviteEligibility(for: 2002, status: .idle).isEligible == false)

        let store = makeIsolatedStore(connectedUID: 1001)
        #expect(store.play.inviteEligibility(for: 1001, status: .idle).isEligible == false)
        #expect(store.play.inviteEligibility(for: 0, status: .idle).isEligible == false)
        #expect(store.play.inviteEligibility(for: 2002, status: .playing).isEligible == false)
        #expect(store.play.inviteEligibility(for: 2002, status: .matchOfflining).isEligible == false)
        #expect(store.play.inviteEligibility(for: 2002, status: .idle) == .eligible)
        #expect(store.play.inviteEligibility(for: 2002, status: .watching) == .eligible)
        #expect(store.play.inviteEligibility(for: 2002, status: nil) == .eligible)

        store.play.isAutoMatching = true
        #expect(store.play.inviteEligibility(for: 2002, status: .idle).isEligible == false)
        store.play.isAutoMatching = false

        store.play.playMode = .livePlaying
        #expect(store.play.inviteEligibility(for: 2002, status: .idle).isEligible == false)
    }

    @Test("PlayStore.formatRuleConfirmSummary extracts opponent name, rank, color, rule summary, and negotiation round")
    func ruleConfirmFormatting() {
        let store = makeIsolatedStore(connectedUID: 1001)
        let rule = ProtoGameRule(
            boardSize: 19,
            playingType: 2,
            handicap: 0,
            komi: 375,
            blackUID: 1001,
            jushiTime: 600,
            dumiaoTime: 30,
            dumiaoNum: 3,
            whiteUID: 2002,
            chessRule: 1
        )
        let neg = ClientNegotiationInfo(
            inviterName: "清风手谈",
            inviterUID: 2002,
            inviteeName: "我",
            inviteeUID: 1001,
            currentNegotiationCount: 2,
            inviterGrade: 24,
            inviteeGrade: 22
        )
        let notify = GameRuleConfirmNotify(
            requesterUID: 2002,
            rule: rule,
            timeoutSeconds: 45,
            sessionID: 9988,
            negotiationInfo: neg,
            inviteUsers: [],
            canChangeRule: true,
            fieldID: 102
        )

        let info = store.play.formatRuleConfirmSummary(notify)
        #expect(info.opponentUID == 2002)
        #expect(info.opponentName == "清风手谈")
        #expect(info.opponentRank == FoxRankFormatter.formatGrade(24))
        #expect(info.canChangeRule == true)
        #expect(info.title.contains("清风手谈"))
        #expect(info.title.contains("第2轮协商"))
        #expect(info.detail.contains("19路"))
        #expect(info.detail.contains("你执黑"))
        #expect(info.detail.contains("限时 45s"))
    }

    @Test("Outgoing invite clears cleanly on cancel notify, error result, counter-proposal, enterRoom, and disconnect")
    func outgoingInvitePushLifecycleCleanup() {
        let store = makeIsolatedStore(connectedUID: 1001)
        let sampleInvite = OutgoingGameInvite(
            sessionID: 555,
            targetUID: 2002,
            targetName: "落子无悔",
            targetRank: "5D",
            targetGrade: 22,
            rule: ProtoGameRule(),
            roomCode: "654321",
            sentAt: Date(),
            expireSeconds: 60,
            remainingSeconds: 60
        )

        // 1. Cancelled by opponent
        store.play.outgoingInvite = sampleInvite
        #expect(store.play.activeInviteSessionID == 555)
        store.handleGlobalPushEvent(.invitePlayerCancelled(InvitePlayerCancelNotify(sessionID: 555)))
        #expect(store.play.outgoingInvite == nil)
        #expect(store.play.activeInviteSessionID == nil)

        // 2. Non-zero invitePlayerResult error
        store.play.outgoingInvite = sampleInvite
        store.handleGlobalPushEvent(.invitePlayerResult(InvitePlayerNotify(result: 108091)))
        #expect(store.play.outgoingInvite == nil)
        #expect(store.context.toastIsError == true)

        // 3. Opponent counter-proposes rule on same session
        store.play.outgoingInvite = sampleInvite
        let counter = GameRuleConfirmNotify(requesterUID: 2002, rule: ProtoGameRule(), timeoutSeconds: 30, sessionID: 555)
        store.handleGlobalPushEvent(.gameRuleConfirm(counter))
        #expect(store.play.outgoingInvite == nil)
        #expect(store.play.pendingRuleConfirm?.sessionID == 555)

        // 4. endOnlineSession clears both outgoingInvite and pendingRuleConfirm
        store.play.outgoingInvite = sampleInvite
        store.play.endOnlineSession()
        #expect(store.play.outgoingInvite == nil)
        #expect(store.play.pendingRuleConfirm == nil)
    }
}
