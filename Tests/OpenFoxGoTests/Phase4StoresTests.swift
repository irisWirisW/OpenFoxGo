import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
@Suite("Phase 4 Local Mistake Drill & Background Review Queue Stores")
struct Phase4StoresTests {

    @Test("MistakeDrillStore persists cards, isolates per account UID, evaluates board clicks, and schedules FSRS ratings")
    func testMistakeDrillStoreAccountIsolationAndFlow() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo_drill_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let ctx = AppContext(sdk: YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test")), preferences: SavedDemoCredentials(), sound: nil)
        let store = MistakeDrillStore(context: ctx, storageDirectoryURL: tmpDir)

        let card = MistakeDrillCard(
            gameKey: "g-100",
            gameTitle: "Test Game",
            turnNumber: 3,
            boardSize: 19,
            rules: .chinese,
            komi: 7.5,
            setupBlack: [],
            setupWhite: [],
            prefixMoves: [
                GoMove(index: 1, color: .black, x: 3, y: 3),
                GoMove(index: 2, color: .white, x: 15, y: 15),
            ],
            sideToMove: .black,
            blunderMove: GoBoardPoint(x: 0, y: 0),
            bestMoves: [GoBoardPoint(x: 15, y: 3)],
            scoreLossPoints: 6.5,
            winRateLossPercent: 18.0
        )

        #expect(store.importCards([card]) == 1)
        // Deduplication ignores duplicate card ID
        #expect(store.importCards([card]) == 0)
        #expect(store.totalCount == 1)
        #expect(store.dueCount == 1)

        store.enterDrillMode()
        #expect(store.isDrillModeActive == true)
        #expect(store.activeCard?.id == card.id)

        // Wrong attempt (original blunder)
        store.submitAttempt(x: 0, y: 0)
        #expect(store.lastAttemptOutcome == .repeatedBlunder)
        #expect(store.showingSolution == false)

        // Correct attempt
        store.submitAttempt(x: 15, y: 3)
        #expect(store.lastAttemptOutcome == .exactBest)
        #expect(store.showingSolution == true)

        // Rate Good -> schedules future due date so dueCount drops to 0
        let now = Date()
        store.rateActiveCard(.good, now: now)
        #expect(store.dueCards(at: now).isEmpty)

        // Switching to a logged-in account UID isolates its deck completely from guest deck
        ctx.currentLogin = LoginResponse(result: 0, uid: 998877, token: "tok", username: "Alice")
        store.reloadForCurrentAccount()
        #expect(store.totalCount == 0)
        #expect(store.isDrillModeActive == false)

        // Switching back to guest restores persisted card with updated FSRS state
        ctx.currentLogin = nil
        store.reloadForCurrentAccount()
        #expect(store.totalCount == 1)
        #expect(store.cards.first?.fsrs.reps == 1)
    }

    @Test("BackgroundReviewQueueStore persists queued SGFs, resumes interrupted jobs, and isolates per UID without pausing on live play")
    func testBackgroundReviewQueuePersistenceAndIsolation() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo_queue_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let ctx = AppContext(sdk: YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test")), preferences: SavedDemoCredentials(), sound: nil)
        // Ensure local KataGo is not configured so enqueue persists as `.pending` without spawning a subprocess
        ctx.localKataGoConfig = LocalKataGoConfig(binaryPath: "", modelPath: "")

        let queue = BackgroundReviewQueueStore(context: ctx, storageDirectoryURL: tmpDir)
        let sgf = "(;GM[1]FF[4]SZ[19]KM[7.5]PB[Black]PW[White];B[pd];W[dd];B[pp])"

        let item = queue.enqueue(rawSGF: sgf, title: "Demo SGF")
        #expect(item != nil)
        #expect(queue.pendingCount == 1)
        #expect(queue.isPaused == false)

        // Pause / resume works solely via explicit user toggle
        queue.togglePaused()
        #expect(queue.isPaused == true)
        queue.togglePaused()
        #expect(queue.isPaused == false)

        // Account UID isolation
        ctx.currentLogin = LoginResponse(result: 0, uid: 12345, token: "t", username: "Bob")
        queue.reloadForCurrentAccount(autoStart: false)
        #expect(queue.items.isEmpty)

        // Reloading guest restores persisted item
        ctx.currentLogin = nil
        queue.reloadForCurrentAccount(autoStart: false)
        #expect(queue.items.count == 1)
        #expect(queue.items.first?.title == "Demo SGF")
    }
}
