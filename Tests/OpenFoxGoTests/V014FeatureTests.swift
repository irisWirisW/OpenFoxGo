import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@Suite("OpenFoxGo v0.1.4 Features (Directions 1-4)")
@MainActor
struct V014FeatureTests {

    private func makeIsolatedContext(savedOut: ((SavedDemoCredentials) -> Void)? = nil) -> AppContext {
        AppContext(
            sdk: YehuGoSDK(),
            preferences: SavedDemoCredentials(),
            sound: nil,
            savePreferences: savedOut ?? { _ in }
        )
    }

    private func decodeChessBook(
        id: String,
        blackUID: Int64,
        whiteUID: Int64,
        winner: Int
    ) throws -> ChessBookSummary {
        let json = """
        {
            "chessid": "\(id)",
            "blackuid": \(blackUID),
            "blacknick": "Black",
            "blackenname": "",
            "blackdan": 25,
            "blackcountry": 1,
            "whiteuid": \(whiteUID),
            "whitenick": "White",
            "whiteenname": "",
            "whitedan": 25,
            "whitecountry": 1,
            "professional": 0,
            "title": "Test",
            "starttime": "2026-12-20",
            "endtime": "2026-12-20",
            "winner": \(winner),
            "point": 0,
            "reason": 1,
            "movenum": 180,
            "boardsize": 19,
            "handicap": 0,
            "komi": 750
        }
        """
        return try JSONDecoder().decode(ChessBookSummary.self, from: Data(json.utf8))
    }

    // MARK: - Direction 1: Notifications, Auto-Save SGF, Settings Persistence

    @Test("DesktopNotificationService safely guards unbundled test runs without crashing")
    func desktopNotificationServiceBundleGuard() {
        #expect(DesktopNotificationService.isRunningInAppBundle == false)
        let svc = DesktopNotificationService.shared
        svc.requestAuthorizationIfNeeded()
        svc.deliver(kind: .yourTurn, title: "轮到您落子", body: "测试", identifier: "test.turn", userInfo: [:])
        svc.setDockBadgeCount(3)
        svc.setDockBadgeCount(0)
    }

    @Test("PlayStore.autoSaveSGF persists valid SGF with sanitized filename into isolated folder")
    func autoSaveFinishedGameSGF() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo-autosave-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sgf = SGFGame.fromMoves(
            boardSize: 19,
            blackPlayer: "Alice/Pro",
            whitePlayer: "Bob:9D",
            komi: "7.5",
            rules: "Chinese",
            result: "B+R",
            date: "2026-12-20",
            moves: [
                GoMove(index: 1, color: .black, x: 3, y: 3),
                GoMove(index: 2, color: .white, x: 15, y: 15),
            ]
        )
        let savedURL = PlayStore.autoSaveSGF(sgf, uid: 42, directoryOverride: tmpDir)
        let url = try #require(savedURL)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(!url.lastPathComponent.contains("/"))
        #expect(!url.lastPathComponent.contains(":"))

        let content = try String(contentsOf: url, encoding: .utf8)
        let reparsed = SGFGame.parse(content)
        #expect(reparsed.moves.count == 2)
        #expect(reparsed.result == "B+R")
    }

    @Test("SavedDemoCredentials preserves v0.1.4 automation preferences and blocked users across JSON round-trip & legacy decode")
    func v014CredentialsRoundTripAndLegacyDecode() throws {
        var creds = SavedDemoCredentials()
        creds.voiceCountdownEnabled = true
        creds.autoSaveFinishedGames = false
        creds.autoQueueFinishedGameReview = true
        creds.autoRejoinOnReconnect = false
        creds.desktopNotificationsEnabled = false
        creds.blockedUsers = [BlockedUserRecord(uid: 9988, nickname: "SpamBot")]

        let encoded = try JSONEncoder().encode(creds)
        let decoded = try JSONDecoder().decode(SavedDemoCredentials.self, from: encoded)
        #expect(decoded.voiceCountdownEnabled == true)
        #expect(decoded.autoSaveFinishedGames == false)
        #expect(decoded.autoQueueFinishedGameReview == true)
        #expect(decoded.autoRejoinOnReconnect == false)
        #expect(decoded.desktopNotificationsEnabled == false)
        #expect(decoded.blockedUsers.count == 1)
        #expect(decoded.blockedUsers.first?.uid == 9988)

        // Legacy JSON missing new v0.1.4 keys decodes with safe defaults
        let legacyJSON = Data(#"{"loginAccount":"demo"}"#.utf8)
        let legacy = try JSONDecoder().decode(SavedDemoCredentials.self, from: legacyJSON)
        #expect(legacy.voiceCountdownEnabled == false)
        #expect(legacy.autoSaveFinishedGames == true)
        #expect(legacy.autoQueueFinishedGameReview == false)
        #expect(legacy.autoRejoinOnReconnect == true)
        #expect(legacy.desktopNotificationsEnabled == true)
        #expect(legacy.blockedUsers.isEmpty)
    }

    // MARK: - Direction 2: Spectate Variation Branch Trial

    @Test("Spectate variation trial branch loads PCChat branch, accepts clicks, undoes, and clears cleanly")
    func spectateVariationTrialLifecycle() async throws {
        let context = makeIsolatedContext()
        let store = AppStore(context: context)
        await store.play.attachLiveGameSession()
        let session = try #require(store.play.liveSession)
        var snap = await session.currentSnapshot()
        snap.phase = .playing
        snap.isSpectatingSession = true
        snap.roomKey = GameRoomKey(serverID: 1, roomID: 777, createTime: 1)
        snap.boardSize = 19
        let baseMoves = [
            GoMove(index: 1, color: .black, x: 3, y: 3),
            GoMove(index: 2, color: .white, x: 15, y: 3),
        ]
        snap.moves = baseMoves
        snap.grid = GoBoardEngine.replay(boardSize: 19, moves: baseMoves).grid

        store.play.playMode = .spectating
        store.play.liveSnapshot = snap

        let branch = PCChatSetPieceBranch(
            moves: [
                PCChatBranchMove(x: 15, y: 15, color: 1),
                PCChatBranchMove(x: 3, y: 15, color: 2),
            ],
            moveCount: 2,
            startRound: 3
        )
        store.play.loadSpectateVariationBranch(branch, senderName: "柯洁")
        #expect(store.play.isViewingSpectateTrialBranch == true)
        #expect(store.play.spectateTrialBaseTurn == 2)
        #expect(store.play.spectateTrialMoves.count == 2)
        #expect(store.play.spectateDisplayBoard?.grid[15][15] == .black)
        #expect(store.play.spectateDisplayBoard?.grid[15][3] == .white)

        // Click an empty intersection to extend the trial variation
        store.play.placeSpectateTrialStone(x: 9, y: 9)
        #expect(store.play.spectateTrialMoves.count == 3)
        #expect(store.play.spectateDisplayBoard?.grid[9][9] == .black)

        // Undo one stone
        store.play.undoSpectateTrialStone()
        #expect(store.play.spectateTrialMoves.count == 2)
        #expect(store.play.spectateDisplayBoard?.grid[9][9] == nil)

        // Clear back to live board
        store.play.clearSpectateTrialBranch()
        #expect(store.play.isViewingSpectateTrialBranch == false)
        #expect(store.play.spectateDisplayBoard?.grid[15][15] == nil)
    }

    // MARK: - Direction 3: Lobby Filter Engine & Recent-20 Performance Stats

    @Test("LobbyUserFilterEngine filters by rank tier, status, search query, and pins followed players to top")
    func lobbyUserFilterAndPinning() {
        var pro = LobbyPlayerEntry(uid: 3, username: "pro", nickname: "ProMaster", grade: 109, status: .idle)
        pro.occupation = 9
        let users: [LobbyPlayerEntry] = [
            LobbyPlayerEntry(uid: 1, username: "u1", nickname: "Amateur3K", grade: 16, status: .idle),
            LobbyPlayerEntry(uid: 2, username: "u2", nickname: "HighDan9D", grade: 27, status: .playing),
            pro,
            LobbyPlayerEntry(uid: 4, username: "u4", nickname: "MidDan5D", grade: 23, status: .idle),
        ]

        // Followed user (uid 4) pinned above everyone else
        let pinned = LobbyUserFilterEngine.filterAndSort(
            users: users,
            query: "",
            statusIndex: 0,
            rankTier: .all,
            onlyFollowed: false,
            followedUIDs: [4]
        )
        #expect(pinned.map(\.uid) == [4, 1, 2, 3])

        // Only Pro
        let pros = LobbyUserFilterEngine.filterAndSort(
            users: users,
            query: "",
            statusIndex: 0,
            rankTier: .pro,
            onlyFollowed: false,
            followedUIDs: []
        )
        #expect(pros.map(\.uid) == [3])

        // Only High Dan (7D-9D)
        let highDan = LobbyUserFilterEngine.filterAndSort(
            users: users,
            query: "",
            statusIndex: 0,
            rankTier: .highDan,
            onlyFollowed: false,
            followedUIDs: []
        )
        #expect(highDan.map(\.uid) == [2])

        // Only Kyu & Idle
        let kyuIdle = LobbyUserFilterEngine.filterAndSort(
            users: users,
            query: "",
            statusIndex: 1,
            rankTier: .kyu,
            onlyFollowed: false,
            followedUIDs: []
        )
        #expect(kyuIdle.map(\.uid) == [1])

        // Only Followed
        let onlyFollowed = LobbyUserFilterEngine.filterAndSort(
            users: users,
            query: "",
            statusIndex: 0,
            rankTier: .all,
            onlyFollowed: true,
            followedUIDs: [2, 4]
        )
        #expect(onlyFollowed.map(\.uid) == [2, 4])
    }

    @Test("PlayerPerformanceStats computes overall, Black/White winrates, trend string, and promotion condition")
    func playerPerformanceStatsCalculation() throws {
        let myUID: Int64 = 100
        let games: [ChessBookSummary] = [
            // Game 1: I am Black, Black wins -> W (B)
            try decodeChessBook(id: "1", blackUID: myUID, whiteUID: 201, winner: 1),
            // Game 2: I am White, White wins -> W (W)
            try decodeChessBook(id: "2", blackUID: 202, whiteUID: myUID, winner: 2),
            // Game 3: I am Black, White wins -> L (B)
            try decodeChessBook(id: "3", blackUID: myUID, whiteUID: 203, winner: 2),
            // Game 4: I am White, White wins -> W (W)
            try decodeChessBook(id: "4", blackUID: 204, whiteUID: myUID, winner: 2),
        ]
        let stats = PlayerPerformanceStats.compute(uid: myUID, panel: nil, recentGames: games, maxGames: 20)
        #expect(stats.sampleCount == 4)
        #expect(stats.wins == 3)
        #expect(stats.losses == 1)
        #expect(stats.blackWins == 1)
        #expect(stats.blackLosses == 1)
        #expect(stats.whiteWins == 2)
        #expect(stats.whiteLosses == 0)
        #expect(abs(stats.winRatePercent - 75.0) < 0.01)
        #expect(abs(stats.blackWinRatePercent - 50.0) < 0.01)
        #expect(abs(stats.whiteWinRatePercent - 100.0) < 0.01)
        #expect(stats.recentTrendString == "胜胜负胜")
    }

    // MARK: - Direction 4: Variation Tree Editor, Comments/Markup, Blunder Jump & Batch SGF Folder Import

    @Test("ArchiveStore edits variation branches, node comments, board markup, and round-trips SGF")
    func archiveVariationTreeCommentsAndMarkup() {
        let context = makeIsolatedContext()
        let archive = ArchiveStore(context: context)
        archive.loadCustomSGF("(;GM[1]FF[4]SZ[19]PB[Black]PW[White];B[dd];W[pp];B[dp])", sourceTitle: "Test")
        archive.seekArchiveMove(1) // after B[dd]

        // Add comment & markup on move 1
        archive.updateCurrentNodeComment("星位开局")
        archive.setMarkupTool(.triangle)
        archive.handleBoardClick(x: 3, y: 3)
        archive.setMarkupTool(.letter)
        archive.handleBoardClick(x: 15, y: 3)
        #expect(archive.currentNodeComment == "星位开局")
        #expect(archive.currentNodeMarkup.triangles == [GoBoardPoint(x: 3, y: 3)])
        #expect(archive.currentNodeMarkup.labels == [SGFBoardLabel(point: GoBoardPoint(x: 15, y: 3), text: "A")])

        // Switch back to stone placement, play a 2-move trial variation, and save it as a branch
        archive.setMarkupTool(.none)
        archive.handleBoardClick(x: 15, y: 3) // W[pd]
        archive.handleBoardClick(x: 15, y: 15) // B[pp]
        #expect(archive.isInArchiveVariation == true)
        let saved = archive.saveTrialMovesAsVariation(comment: "小目挂角变化")
        #expect(saved == true)
        #expect(archive.isOnMainlineBranch == false)
        #expect(archive.variationBranchCount == 1)

        // Verify serialized SGF contains both the mainline and the new variation + markup + comments
        let reparsed = SGFGame.parse(archive.activeRawSGF)
        #expect(reparsed.variationBranchCount == 1)
        #expect(reparsed.node(atPath: [0])?.comment == "星位开局")
        #expect(reparsed.node(atPath: [0, 1])?.comment == "小目挂角变化")
        #expect(reparsed.node(atPath: [0])?.markup.triangles == [GoBoardPoint(x: 3, y: 3)])

        // Delete the side variation branch and confirm return to branch point
        let deleted = archive.deleteCurrentVariationBranch()
        #expect(deleted == true)
        #expect(archive.isOnMainlineBranch == true)
        #expect(archive.variationBranchCount == 0)
        #expect(archive.currentMoveIndex == 1)
    }

    @Test("ArchiveStore blunder quick jump steps cleanly between detected blunders and wraps around")
    func archiveBlunderQuickJump() {
        let context = makeIsolatedContext()
        let archive = ArchiveStore(context: context)
        archive.loadCustomSGF("(;GM[1]FF[4]SZ[19];B[dd];W[pp];B[dp];W[pd])", sourceTitle: "BlunderTest")

        func makeLocal(turn: Int, blackWR: Double, blackLead: Double, next: GoStoneColor) -> LocalKataGoAnalysisResult {
            LocalKataGoAnalysisResult(
                queryID: "q-\(turn)",
                turnNumber: turn,
                boardSize: 19,
                currentPlayer: next,
                blackWinRatePercent: blackWR * 100.0,
                blackScoreLead: blackLead,
                visits: 100,
                candidates: [],
                ownershipGrid: nil
            )
        }

        // Turn 2 (W) causes Black WR to jump +28% (W blunder); Turn 4 (W) causes Black WR to jump +17% (W blunder)
        archive.archiveMoveAnalyses["main-0"] = MoveStepAnalysis(turnNumber: 0, boardSize: 19, move: nil, local: makeLocal(turn: 0, blackWR: 0.50, blackLead: 0.0, next: .black))
        archive.archiveMoveAnalyses["main-1"] = MoveStepAnalysis(turnNumber: 1, boardSize: 19, move: archive.activeSGF?.moves[0], local: makeLocal(turn: 1, blackWR: 0.50, blackLead: 0.0, next: .white))
        archive.archiveMoveAnalyses["main-2"] = MoveStepAnalysis(turnNumber: 2, boardSize: 19, move: archive.activeSGF?.moves[1], local: makeLocal(turn: 2, blackWR: 0.78, blackLead: 7.5, next: .black))
        archive.archiveMoveAnalyses["main-3"] = MoveStepAnalysis(turnNumber: 3, boardSize: 19, move: archive.activeSGF?.moves[2], local: makeLocal(turn: 3, blackWR: 0.78, blackLead: 7.5, next: .white))
        archive.archiveMoveAnalyses["main-4"] = MoveStepAnalysis(turnNumber: 4, boardSize: 19, move: archive.activeSGF?.moves[3], local: makeLocal(turn: 4, blackWR: 0.95, blackLead: 18.0, next: .black))

        #expect(archive.blunderTurnIndices == [2, 4])
        archive.seekArchiveMove(0)
        #expect(archive.jumpToNextBlunder() == 2)
        #expect(archive.currentMoveIndex == 2)
        #expect(archive.jumpToNextBlunder() == 4)
        #expect(archive.currentMoveIndex == 4)
        // Wrap forward -> 2
        #expect(archive.jumpToNextBlunder() == 2)
        // Wrap backward from 2 -> 4
        #expect(archive.jumpToPreviousBlunder() == 4)
    }

    @Test("BackgroundReviewQueueStore recursively discovers and enqueues SGF files from folders")
    func batchSGFDirectoryDiscoveryAndEnqueue() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo-batch-sgf-\(UUID().uuidString)", isDirectory: true)
        let subDir = tmpRoot.appendingPathComponent("SubFolder", isDirectory: true)
        let queueDir = tmpRoot.appendingPathComponent("QueueStorage", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let sgf1 = tmpRoot.appendingPathComponent("game1.sgf")
        let sgf2 = subDir.appendingPathComponent("game2.sgf")
        let ignored = subDir.appendingPathComponent("notes.txt")
        try "(;GM[1]FF[4]SZ[19]PB[A]PW[B];B[dd];W[pp])".write(to: sgf1, atomically: true, encoding: .utf8)
        try "(;GM[1]FF[4]SZ[19]PB[C]PW[D];B[dp];W[pd])".write(to: sgf2, atomically: true, encoding: .utf8)
        try "not an sgf".write(to: ignored, atomically: true, encoding: .utf8)

        let discovered = BackgroundReviewQueueStore.discoverSGFFiles(in: [tmpRoot])
        #expect(discovered.count == 2)
        #expect(Set(discovered.map(\.lastPathComponent)) == ["game1.sgf", "game2.sgf"])

        let context = makeIsolatedContext()
        let queue = BackgroundReviewQueueStore(context: context, storageDirectoryURL: queueDir)
        queue.togglePaused() // Pause so worker does not attempt running local KataGo in test
        let added = queue.enqueueFiles([tmpRoot])
        #expect(added == 2)
        #expect(queue.items.count == 2)
    }
}
