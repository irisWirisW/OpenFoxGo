import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct DesktopPolicyTests {
    @Test("Desktop banner selection hides unsupported categories and preserves server order")
    func visibleBanners() {
        let types: [HomePageBannerType] = [.generalWeb, .aiVs, .exerChallenge, .news, .aiCoachShop, .unknown]
        let banners = types.map { HomePageBannerItem(bannerType: $0) }
        let visible = CommunityStore.visibleBanners(banners)
        #expect(visible.map(\.bannerType) == [.generalWeb, .news, .unknown])
    }

    @Test("KataGo diagnostics use the configured step visit count within existing limits")
    func selfTestVisitLimits() {
        var config = LocalKataGoConfig()
        config.autoStepMaxVisits = 10
        #expect(DiagnosticsStore.selfTestVisits(for: config) == 40)
        config.autoStepMaxVisits = 220
        #expect(DiagnosticsStore.selfTestVisits(for: config) == 220)
        config.autoStepMaxVisits = 900
        #expect(DiagnosticsStore.selfTestVisits(for: config) == 400)
    }

    @Test("Standard KataGo performance presets default to Metal GPU to avoid cold-start CoreML/ANE compilation")
    func presetsDefaultToMetalGPU() {
        let base = LocalKataGoConfig()
        for preset in [KataGoPerformancePreset.eco, .balanced, .deep, .ultra] {
            #expect(base.applyingPreset(preset).computeBackend == .metalGPU)
        }
    }

    @Test("KataGo configuration routes to the dedicated engine config window instead of diagnostics")
    func kataGoConfigWindowRoutingAndSummary() {
        let sdk = YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test-routing-device"))
        let context = AppContext(sdk: sdk, preferences: SavedDemoCredentials(), sound: nil, savePreferences: { _ in })
        let play = PlayStore(context: context)
        let archive = ArchiveStore(context: context)
        let settings = SettingsStore(context: context, play: play, archive: archive)

        var openedConfigCount = 0
        var openedModelManagerCount = 0
        var openedDiagnosticsTabs: [Int] = []
        context.onOpenKataGoConfig = { openedConfigCount += 1 }
        context.onOpenModelManager = { openedModelManagerCount += 1 }
        context.onOpenDiagnosticsTab = { openedDiagnosticsTabs.append($0) }

        settings.openKataGoConfig()
        settings.openKataGoAdvancedSettings()
        settings.openKataGoModelManager()

        #expect(openedConfigCount == 2)
        #expect(openedModelManagerCount == 1)
        #expect(openedDiagnosticsTabs.isEmpty)

        var cfg = LocalKataGoConfig().applyingPreset(.balanced)
        cfg.autoStepMaxVisits = 120
        cfg.maxVisits = 400
        cfg.rules = KataGoRuleSet.chinese.rawValue
        cfg.defaultKomi = 7.5
        cfg.useSingleEngineForPlay = true
        let summary = KataGoConfigWindowController.formatConfigSummary(cfg)
        #expect(summary.contains("Metal GPU"))
        #expect(summary.contains("120V"))
        #expect(summary.contains("400V"))
        #expect(summary.contains("7.5"))
        #expect(summary.contains("单进程对弈"))
    }

    @Test("Diagnostic log filtering only considers the last 400 nonempty lines")
    func logTail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = await DiagnosticsStore.readLogTail(at: url, matching: nil)
        #expect(missing == nil)
        let content = "test old\n" + String(repeating: "line\n", count: 398) + "test 1\n\ntest 2\n"
        try content.write(to: url, atomically: true, encoding: .utf8)
        let hits = await DiagnosticsStore.readLogTail(at: url, matching: "test")
        #expect(hits == "test 1\ntest 2")
        let noHits = await DiagnosticsStore.readLogTail(at: url, matching: "absent")
        #expect(noHits == "")
    }

    @Test("AutoAnalyzeScenes persists multi-select scenes and migrates legacy autoAnalyzeEveryMove JSON")
    func autoAnalyzeScenesCodableAndMigration() throws {
        let legacyOffJSON = Data(#"{"autoAnalyzeEveryMove": false}"#.utf8)
        let decodedLegacyOff = try JSONDecoder().decode(SavedDemoCredentials.self, from: legacyOffJSON)
        #expect(decodedLegacyOff.autoAnalyzeScenes == .none)
        #expect(decodedLegacyOff.autoAnalyzeEveryMove == false)
        #expect(decodedLegacyOff.autoAnalyzeScenes.summaryTitle == "已全部关闭")

        let legacyOnJSON = Data(#"{"autoAnalyzeEveryMove": true}"#.utf8)
        let decodedLegacyOn = try JSONDecoder().decode(SavedDemoCredentials.self, from: legacyOnJSON)
        #expect(decodedLegacyOn.autoAnalyzeScenes == .all)
        #expect(decodedLegacyOn.autoAnalyzeEveryMove == true)
        #expect(decodedLegacyOn.autoAnalyzeScenes.summaryTitle == "对弈、观战、打谱")

        var custom = SavedDemoCredentials()
        custom.autoAnalyzeScenes = [.spectate, .archive]
        let encoded = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(SavedDemoCredentials.self, from: encoded)
        #expect(roundTrip.autoAnalyzeScenes == [.spectate, .archive])
        #expect(roundTrip.autoAnalyzeEveryMove == true)
        #expect(roundTrip.autoAnalyzeScenes.summaryTitle == "观战、打谱")
    }

    @Test("Multi-select auto-analyze scenes gate play, spectate, and archive independently")
    func multiSelectAutoAnalyzeScenesRouting() async {
        let sdk = YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test-auto-scenes-device"))
        var savedSnapshot: SavedDemoCredentials?
        var initialPrefs = SavedDemoCredentials()
        initialPrefs.localAnalysisEnabled = false
        initialPrefs.remoteAnalysisEnabled = false
        let context = AppContext(
            sdk: sdk,
            preferences: initialPrefs,
            sound: nil,
            savePreferences: { savedSnapshot = $0 }
        )
        let play = PlayStore(context: context)
        let archive = ArchiveStore(context: context)
        let settings = SettingsStore(context: context, play: play, archive: archive)

        // Default has all 3 scenes selected
        #expect(context.autoAnalyzeScenes == .all)
        #expect(play.activeAutoAnalyzeScene == .play)
        #expect(play.isAutoAnalyzeEnabledForCurrentMode == true)
        #expect(archive.isAutoAnalyzeEnabled == true)

        // Select only Spectate + Archive (Play unchecked)
        settings.setAutoAnalyzeScenes([.spectate, .archive])
        #expect(savedSnapshot?.autoAnalyzeScenes == [.spectate, .archive])
        #expect(context.isAutoAnalyzeEnabled(for: .play) == false)
        #expect(context.isAutoAnalyzeEnabled(for: .spectate) == true)
        #expect(context.isAutoAnalyzeEnabled(for: .archive) == true)

        // Sandbox & livePlaying map to .play (disabled), while spectating maps to .spectate (enabled)
        play.playMode = .sandbox
        #expect(play.activeAutoAnalyzeScene == .play)
        #expect(play.isAutoAnalyzeEnabledForCurrentMode == false)

        play.playMode = .livePlaying
        #expect(play.activeAutoAnalyzeScene == .play)
        #expect(play.isAutoAnalyzeEnabledForCurrentMode == false)

        play.playMode = .spectating
        #expect(play.activeAutoAnalyzeScene == .spectate)
        #expect(play.isAutoAnalyzeEnabledForCurrentMode == true)

        // Toggle .spectate off and .play on; entering a broadcast room cancels play auto-analysis flags
        settings.toggleAutoAnalyzeScene(.spectate)
        settings.toggleAutoAnalyzeScene(.play)
        #expect(context.autoAnalyzeScenes == [.play, .archive])

        play.playMode = .sandbox
        play.isEvaluatingPlayLocal = true
        play.isEvaluatingPlayRemote = true
        let session = YehuLiveGameSession(sessionClient: FGWSessionClient(), localUID: 1)
        let roomKey = GameRoomKey(serverType: 31000, serverID: 1, roomID: 88)
        let room = LiveRoomBrief(
            order: 1,
            roomKey: roomKey,
            broadcastServer: BroadcastServerNode(serverType: 30017, serverID: 1),
            users: [],
            state: 2,
            obCount: 0,
            moveNum: 0,
            blackWinrate: 0,
            title: "",
            chessID: 0
        )
        await session.attachBroadcastRoom(
            room,
            response: EnterBroadcastRoomResponse(result: 0, roomDetail: nil, roomKey: roomKey)
        )
        play.applyLiveSnapshot(await session.currentSnapshot())
        #expect(play.playMode == .spectating)
        #expect(play.isAutoAnalyzeEnabledForCurrentMode == false)
        #expect(play.isEvaluatingPlayLocal == false)
        #expect(play.isEvaluatingPlayRemote == false)

        // Resetting preferences restores all three scenes
        settings.setAutoAnalyzeScenes(.none)
        #expect(context.autoAnalyzeScenes == .none)
        #expect(archive.isAutoAnalyzeEnabled == false)
        settings.resetPreferencesToDefaults()
        #expect(context.autoAnalyzeScenes == .all)
        #expect(savedSnapshot?.autoAnalyzeScenes == .all)
    }

    @Test("PlayOverlayLayers persists multi-select board overlays and migrates legacy playOverlaySourceRaw JSON")
    func playOverlayLayersCodableAndMultiSelect() throws {
        let legacy0 = try JSONDecoder().decode(SavedDemoCredentials.self, from: Data(#"{"playOverlaySourceRaw": 0}"#.utf8))
        #expect(legacy0.playOverlayLayers == [.localCandidates, .localTerritory])

        let legacy1 = try JSONDecoder().decode(SavedDemoCredentials.self, from: Data(#"{"playOverlaySourceRaw": 1}"#.utf8))
        #expect(legacy1.playOverlayLayers == [.localTerritory])

        let legacy2 = try JSONDecoder().decode(SavedDemoCredentials.self, from: Data(#"{"playOverlaySourceRaw": 2}"#.utf8))
        #expect(legacy2.playOverlayLayers == [.remoteTerritory])

        let legacy3 = try JSONDecoder().decode(SavedDemoCredentials.self, from: Data(#"{"playOverlaySourceRaw": 3}"#.utf8))
        #expect(legacy3.playOverlayLayers == .none)

        let sdk = YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test-overlay-layers-device"))
        var savedSnapshot: SavedDemoCredentials?
        var prefs = SavedDemoCredentials()
        prefs.localAnalysisEnabled = false
        prefs.remoteAnalysisEnabled = true
        let context = AppContext(sdk: sdk, preferences: prefs, sound: nil, savePreferences: { savedSnapshot = $0 })
        let play = PlayStore(context: context)
        let archive = ArchiveStore(context: context)
        let settings = SettingsStore(context: context, play: play, archive: archive)

        #expect(play.playOverlayLayers == .defaultLayers)
        play.togglePlayOverlayLayer(.remoteTerritory)
        #expect(play.playOverlayLayers == .all)
        #expect(savedSnapshot?.playOverlayLayers == .all)

        let encoded = try JSONEncoder().encode(savedSnapshot!)
        let roundTrip = try JSONDecoder().decode(SavedDemoCredentials.self, from: encoded)
        #expect(roundTrip.playOverlayLayers == .all)

        // Disabling remote cloud analysis removes .remoteTerritory while preserving local overlay selections
        settings.setRemoteAnalysisEnabled(false)
        #expect(play.playOverlayLayers == [.localCandidates, .localTerritory])
        #expect(savedSnapshot?.playOverlayLayers == [.localCandidates, .localTerritory])

        play.togglePlayOverlayLayer(.localTerritory)
        #expect(play.playOverlayLayers == [.localCandidates])
        settings.resetPreferencesToDefaults()
        #expect(play.playOverlayLayers == .defaultLayers)
    }

    @Test("Spectate and live analysis queue evaluates current turn immediately, then backfills forward from move 0")
    func forwardHistoricalAnalysisTurnQueue() {
        // Entering a broadcast room at move 8: moves 8 and 7 run first so the live board & delta appear right away,
        // followed by 0 -> 1 -> 2 -> 3 -> 4 -> 5 -> 6 in forward chronological order.
        let initialQueue = PlayStore.prioritizedAnalysisTurnQueue(
            totalTurns: 8,
            focusTurn: 8,
            backfillWindow: nil,
            existing: [:]
        ) { $0?.local == nil }
        #expect(initialQueue == [8, 7, 0, 1, 2, 3, 4, 5, 6])

        // Inspecting move 4 while live edge is at 8 prioritizes 4, 3, 8, 7, then forward from 0 skipping already-queued turns.
        let inspectedQueue = PlayStore.prioritizedAnalysisTurnQueue(
            totalTurns: 8,
            focusTurn: 4,
            backfillWindow: nil,
            existing: [:]
        ) { $0?.local == nil }
        #expect(inspectedQueue == [4, 3, 8, 7, 0, 1, 2, 5, 6])

        // Windowed remote cloud backfill (e.g. window = 3 at move 8 -> earliest = 5) also runs forward 5 -> 6.
        let remoteQueue = PlayStore.prioritizedAnalysisTurnQueue(
            totalTurns: 8,
            focusTurn: 8,
            backfillWindow: 3,
            existing: [:]
        ) { $0?.remote == nil }
        #expect(remoteQueue == [8, 7, 5, 6])

        // Manual refresh when auto-analyze is off (`backfillWindow: 0`) evaluates only the focused turn & predecessor.
        let manualOnlyQueue = PlayStore.prioritizedAnalysisTurnQueue(
            totalTurns: 8,
            focusTurn: 4,
            backfillWindow: 0,
            existing: [:]
        ) { $0?.local == nil }
        #expect(manualOnlyQueue == [4, 3, 8, 7])
    }
}
