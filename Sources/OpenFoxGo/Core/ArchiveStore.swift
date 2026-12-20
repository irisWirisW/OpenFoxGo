import AppKit
import YehuGoKit

/// Interactive board annotation tool for the SGF Review Room editor.
enum SGFBoardMarkupTool: Int, CaseIterable, Equatable, Sendable {
    case none = 0
    case triangle = 1
    case square = 2
    case circle = 3
    case letter = 4
    case erase = 5

    var displayName: String {
        switch self {
        case .none: return "落子"
        case .triangle: return "△"
        case .square: return "□"
        case .circle: return "○"
        case .letter: return "A-Z"
        case .erase: return "擦除"
        }
    }
}

@MainActor
final class ArchiveStore {
    let context: AppContext
    var isAutoAnalyzeEnabled: Bool {
        context.isAutoAnalyzeEnabled(for: .archive)
    }
    var isPonderingArchive: Bool = false
    var archiveAnalysisRegion: AnalysisRegionRect?
    var isSelectingArchiveRegion: Bool = false
    // MARK: - Archive (SGF & AI Study)
    var chessCategory: ChessBookCategory = .highDanLive
    var chessBooks: [ChessBookSummary] = []
    var selectedChessBook: ChessBookSummary?
    var isLoadingChessBooks: Bool = false

    var activeSGF: SGFGame?
    var activeRawSGF: String = ""
    var currentMoveIndex: Int = 0
    var replayBoard: [[GoStoneColor?]] = Array(repeating: Array<GoStoneColor?>(repeating: nil, count: 19), count: 19)
    var replayCaptures: (black: Int, white: Int) = (0, 0)
    var replayLastMove: (x: Int, y: Int)?

    var archiveJudgment: PositionalJudgementResponse?
    var archiveLocalAnalysis: LocalKataGoAnalysisResult?
    var archiveMoveAnalyses: [String: MoveStepAnalysis] = [:]
    /// Moves currently excluded via "Find Alternatives" (`avoidMoves`) on the displayed position.
    var archiveExcludedAlternativeMoves: [GoBoardPoint] = []
    /// Active non-destructive Tsumego frame overlay (does not mutate `activeSGF` or `replayBoard`).
    var activeTsumegoFrame: TsumegoFrameResult?
    var tsumegoKoBias: TsumegoKoThreatBias = .neutral
    /// Callback invoked when a full-game local KataGo scan completes (used to auto-populate local FSRS mistake cards).
    var onFullGameScanCompleted: ((_ sgf: SGFGame, _ gameKey: String, _ title: String, _ position: GoAnalysisPosition, _ analyses: [Int: MoveStepAnalysis]) -> Void)?
    /// Callback invoked before an external SGF/ChessBook import replaces the active board so `RoomManagerStore` snapshots the prior tab.
    var onReviewBoardWillReplace: (() -> Void)?
    /// Callback invoked when a user-facing file/game import completes so `RoomManagerStore` opens or focuses a Review Room tab.
    var onReviewGameOpened: ((_ preferredTitle: String, _ forceNewTab: Bool) -> Void)?
    /// Tracks whether the open SGF was imported with embedded OFGA or KaTrain KT analysis data.
    var importedAnalysisSourceFormat: SGFAnalysisCodec.EmbeddedSourceFormat?
    var archiveRemotePoints: [JueyiWinRatePoint] = []
    var isAnalyzingPosition: Bool = false
    var isEvaluatingArchiveRemote: Bool = false
    var isEvaluatingArchiveLocal: Bool = false
    var isScanningFullGameLocalKataGo: Bool = false
    var localKataGoScanProgress: (done: Int, total: Int) = (0, 0)
    var localKataGoScanStage: KataGoTwoStageScanStage = .coarseSweep
    var isEstimatingHumanSLRank: Bool = false
    var humanSLRankProgress: HumanSLRankEstimationProgress?
    var currentHumanSLRankEstimate: HumanSLGameRankEstimate?
    var humanSLRankTrend: HumanSLRankTrendSummary?
    var jueyiPoints: [JueyiWinRatePoint] = []
    var jueyiReport: HttpJueyiReportResultResponse?
    var jueyiHistoryItems: [JueyiHistoryItem] = []
    var isLoadingJueyi: Bool = false
    private var jueyiPollTask: Task<Void, Never>?
    var aiStudyNote: String = ""

    // Archive Try-Variation (试下分支) & Auto-Play & SGF Variation Tree Editor
    var variationBaseMoveIndex: Int?
    var variationBaseTreePath: [Int]?
    var variationEngine: GoBoardEngine?
    var variationMoves: [GoMove] = []
    var isInArchiveVariation: Bool { variationBaseMoveIndex != nil && !variationMoves.isEmpty }
    var currentTreePath: [Int] = []
    var activeMarkupTool: SGFBoardMarkupTool = .none
    var isAutoPlayingArchive: Bool = false
    var autoPlayIntervalSeconds: Double = 1.0

    private var autoPlayTask: Task<Void, Never>?
    private var localScanTask: Task<Void, Never>?
    private var humanSLRankTask: Task<Void, Never>?
    private var archiveStepAnalysisTask: Task<Void, Never>?
    private var archivePonderTask: Task<Void, Never>?
    private var archiveAnalysisGeneration: Int = 0
    private var sessionGeneration: UInt64 = 0

    init(context: AppContext) {
        self.context = context
        let loaded = context.savedCredentials
        self.autoPlayIntervalSeconds = max(0.25, min(5.0, loaded.autoPlayIntervalSeconds))
        refreshHumanSLRankTrend()
    }

    deinit {
        autoPlayTask?.cancel()
        localScanTask?.cancel()
        humanSLRankTask?.cancel()
        archiveStepAnalysisTask?.cancel()
        archivePonderTask?.cancel()
        jueyiPollTask?.cancel()
    }

    func endOnlineSession() {
        sessionGeneration &+= 1
        jueyiPollTask?.cancel()
        jueyiPollTask = nil
        jueyiHistoryItems = []
        isLoadingJueyi = false
        isLoadingChessBooks = false
        chessBooks = []
        chessCategory = .highDanLive
        // Keep local SGF files open. Downloaded games and their analyses belong to this session.
        guard selectedChessBook != nil else { return }
        stopArchiveAutoPlay()
        stopLocalTasks()
        resetArchiveAnalysisCache()
        selectedChessBook = nil
        activeSGF = nil
        activeRawSGF = ""
        currentMoveIndex = 0
        replayBoard = GoBoardEngine().grid
        replayCaptures = (0, 0)
        replayLastMove = nil
        archiveJudgment = nil
        archiveLocalAnalysis = nil
        isAnalyzingPosition = false
        localKataGoScanProgress = (0, 0)
        variationBaseMoveIndex = nil
        variationBaseTreePath = nil
        variationEngine = nil
        variationMoves = []
        currentTreePath = []
        jueyiPoints = []
        archiveRemotePoints = []
        jueyiReport = nil
        currentHumanSLRankEstimate = nil
        humanSLRankProgress = nil
        refreshHumanSLRankTrend()
        aiStudyNote = ""
    }

    func stopLocalTasks() {
        archivePonderTask?.cancel()
        archivePonderTask = nil
        localScanTask?.cancel()
        localScanTask = nil
        humanSLRankTask?.cancel()
        humanSLRankTask = nil
        isEvaluatingArchiveLocal = false
        isPonderingArchive = false
        isScanningFullGameLocalKataGo = false
        isEstimatingHumanSLRank = false
        humanSLRankProgress = nil
    }

    func cancelStepAnalysis() {
        archiveStepAnalysisTask?.cancel()
        archiveStepAnalysisTask = nil
        isEvaluatingArchiveLocal = false
        isEvaluatingArchiveRemote = false
    }

    func invalidateLocalResults() {
        for k in Array(archiveMoveAnalyses.keys) {
            archiveMoveAnalyses[k]?.local = nil
            archiveMoveAnalyses[k]?.localErrorNote = nil
        }
        archiveLocalAnalysis = nil
    }

    func toggleSelectingArchiveRegion() {
        isSelectingArchiveRegion.toggle()
        if isSelectingArchiveRegion {
            stopArchiveAutoPlay()
            context.showToast("请在复盘棋盘上拖动框选局部区域进行限定分析")
        }
        context.notify(.archive)
    }

    func setArchiveAnalysisRegion(_ rect: AnalysisRegionRect?) {
        archiveAnalysisRegion = rect
        isSelectingArchiveRegion = false
        stopArchivePonder()
        if let rect, let sgf = activeSGF {
            context.showToast("复盘已限定局部区域：\(rect.displayLabel(boardSize: sgf.boardSize))")
            if let key = currentArchiveStepKeyIfAvailable() {
                archiveMoveAnalyses[key]?.local = nil
            }
            if isAutoAnalyzeEnabled {
                scheduleArchiveDualStepAnalysis()
            }
        } else {
            context.showToast("复盘已恢复全盘分析")
            if let key = currentArchiveStepKeyIfAvailable() {
                archiveMoveAnalyses[key]?.local = nil
            }
            if isAutoAnalyzeEnabled {
                scheduleArchiveDualStepAnalysis()
            }
        }
        context.notify(.archive)
    }

    private func currentArchiveStepKeyIfAvailable() -> String? {
        guard let sgf = activeSGF else { return nil }
        return currentArchiveStepKeyAndMove(sgf: sgf).key
    }

    func toggleArchivePonder() {
        if isPonderingArchive {
            stopArchivePonder()
            context.showToast("已停止复盘后台持续思考")
            return
        }
        guard let sgf = activeSGF else {
            context.showToast("请先打开一局棋谱", isError: true)
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，无法开启后台持续思考", isError: true)
            return
        }
        stopArchivePonder()
        let position = archiveLine(sgf).withMoves(archiveActiveMovesForAnalysis())
        let (currKey, currTurn, currMove) = currentArchiveStepKeyAndMove(sgf: sgf)
        let nextColor = position.nextPlayer
        let filters = context.makeRegionFilters(rect: archiveAnalysisRegion, player: nextColor, boardSize: sgf.boardSize)
        let generation = archiveAnalysisGeneration
        let targetVisits = max(context.localKataGoConfig.ponderMaxVisits, context.localKataGoConfig.maxVisits)
        let reportInterval = max(0.15, context.localKataGoConfig.streamingReportIntervalSeconds)
        let includeStdev = context.showOwnershipStdev
        let regionSig = archiveAnalysisRegion?.signature ?? ""
        let cacheKey = position.cacheKey(config: context.localKataGoConfig, region: regionSig)

        isPonderingArchive = true
        aiStudyNote = "KataGo 后台持续思考中（目标 \(targetVisits) visits）…"
        context.notify(.archive)

        archivePonderTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.archiveAnalysisGeneration == generation {
                    self.isPonderingArchive = false
                    self.context.notify(.archive)
                }
            }
            do {
                let finalRes = try await self.context.localKataGoAnalysis.analyzePosition(
                    position, maxVisits: targetVisits, maxTimeSeconds: 0,
                    includeOwnershipStdev: includeStdev,
                    reportDuringSearchEvery: reportInterval,
                    priority: 5,
                    allowMoves: filters,
                    onUpdate: { [weak self] partial in
                        Task { @MainActor [weak self] in
                            guard let self, self.isPonderingArchive, self.archiveAnalysisGeneration == generation else { return }
                            var entry = self.archiveMoveAnalyses[currKey] ?? MoveStepAnalysis(
                                turnNumber: currTurn,
                                boardSize: sgf.boardSize,
                                move: currMove
                            )
                            entry.local = partial
                            entry.localErrorNote = nil
                            self.archiveMoveAnalyses[currKey] = entry
                            if self.currentArchiveStepKeyIfAvailable() == currKey {
                                self.archiveLocalAnalysis = partial
                                self.aiStudyNote = "持续思考中 (\(partial.visits)/\(targetVisits) visits) · \(partial.summaryText)"
                            }
                            self.context.notify(.archive)
                        }
                    }
                )
                guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }
                var entry = self.archiveMoveAnalyses[currKey] ?? MoveStepAnalysis(
                    turnNumber: currTurn,
                    boardSize: sgf.boardSize,
                    move: currMove
                )
                entry.local = finalRes
                entry.localErrorNote = nil
                self.archiveMoveAnalyses[currKey] = entry
                if self.currentArchiveStepKeyIfAvailable() == currKey {
                    self.archiveLocalAnalysis = finalRes
                    self.aiStudyNote = "深度思考完成：\(finalRes.summaryText)"
                }
                if self.context.diskAnalysisCacheEnabled {
                    await LocalKataGoAnalysisCache.shared.store(key: cacheKey, result: finalRes)
                }
                self.context.notify(.archive)
            } catch is CancellationError {
                // Stopped cleanly
            } catch {
                guard !Task.isCancelled else { return }
                self.context.showToast("复盘持续思考中断：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func stopArchivePonder() {
        archivePonderTask?.cancel()
        archivePonderTask = nil
        if isPonderingArchive {
            isPonderingArchive = false
            context.notify(.archive)
        }
    }

    // MARK: - Archive: SGF ChessBooks + KataGo & JueYi AI Study

    func loadChessBooks(category: ChessBookCategory) async {
        let generation = sessionGeneration
        chessCategory = category
        isLoadingChessBooks = true
        context.notify(.archive)
        defer {
            if generation == sessionGeneration, chessCategory == category {
                isLoadingChessBooks = false
                context.notify(.archive)
            }
        }
        do {
            let list = try await context.sdk.httpClient.fetchChessBookList(
                category: category,
                count: 30,
                srcUID: context.myUID,
                token: context.myToken
            )
            guard generation == sessionGeneration, chessCategory == category else { return }
            chessBooks = list
            if selectedChessBook == nil, let first = list.first {
                await openChessBook(first)
            }
        } catch {
            guard generation == sessionGeneration, chessCategory == category else { return }
            context.showToast("加载棋谱列表失败：\(error.localizedDescription)", isError: true)
        }
    }

    func openChessBook(_ summary: ChessBookSummary) async {
        onReviewBoardWillReplace?()
        stopArchiveAutoPlay()
        cancelLocalKataGoFullScan()
        selectedChessBook = summary
        let generation = sessionGeneration
        archiveJudgment = nil
        archiveLocalAnalysis = nil
        resetArchiveAnalysisCache()
        variationBaseMoveIndex = nil
        variationBaseTreePath = nil
        variationEngine = nil
        variationMoves = []
        currentTreePath = []
        jueyiPoints = []
        archiveRemotePoints = []
        jueyiReport = nil
        aiStudyNote = "正在下载棋谱 \(summary.blackNick) vs \(summary.whiteNick)…"
        context.notify(.archive)
        do {
            let detail = try await context.sdk.httpClient.fetchChessBookDetail(
                chessID: summary.chessID,
                srcUID: context.myUID,
                token: context.myToken
            )
            guard generation == sessionGeneration, selectedChessBook?.chessID == summary.chessID else { return }
            let sgf = SGFGame.parse(detail.sgf)
            activeSGF = sgf
            activeRawSGF = detail.sgf
            aiStudyNote = "\(summary.blackNick) (\(summary.blackRankDisplay)) vs \(summary.whiteNick) (\(summary.whiteRankDisplay)) · \(summary.resultSummary)"
            seekArchiveMove(sgf.moves.count)
            onReviewGameOpened?("\(summary.blackNick) vs \(summary.whiteNick)", false)
        } catch {
            guard generation == sessionGeneration, selectedChessBook?.chessID == summary.chessID else { return }
            aiStudyNote = "加载棋谱失败：\(error.localizedDescription)"
            context.showToast(aiStudyNote, isError: true)
            context.notify(.archive)
        }
    }

    func loadCustomSGF(_ rawSGF: String, sourceTitle: String) {
        stopArchiveAutoPlay()
        cancelLocalKataGoFullScan()
        let sgf = SGFGame.parse(rawSGF)
        selectedChessBook = nil
        activeSGF = sgf
        activeRawSGF = rawSGF
        archiveJudgment = nil
        archiveLocalAnalysis = nil
        resetArchiveAnalysisCache()
        variationBaseMoveIndex = nil
        variationBaseTreePath = nil
        variationEngine = nil
        variationMoves = []
        currentTreePath = []
        jueyiPoints = []
        archiveRemotePoints = []
        jueyiReport = nil

        let extracted = SGFAnalysisCodec.extractEmbeddedAnalyses(from: rawSGF, game: sgf)
        importedAnalysisSourceFormat = extracted.sourceFormat
        if !extracted.analysesByTurn.isEmpty {
            var importedPoints: [JueyiWinRatePoint] = []
            for (turn, res) in extracted.analysesByTurn where turn >= 0 && turn <= sgf.moves.count {
                let stepKey = "main-\(turn)"
                let move = turn > 0 ? sgf.moves[turn - 1] : nil
                archiveMoveAnalyses[stepKey] = MoveStepAnalysis(
                    turnNumber: turn,
                    boardSize: sgf.boardSize,
                    move: move,
                    local: res
                )
                importedPoints.append(JueyiWinRatePoint(
                    moveNumber: turn,
                    blackWinRate: res.blackWinRatePercent,
                    scoreLead: res.blackScoreLead
                ))
            }
            importedPoints.sort { $0.moveNumber < $1.moveNumber }
            jueyiPoints = importedPoints
        }

        let pb = sgf.blackPlayer.isEmpty ? "黑方" : sgf.blackPlayer
        let pw = sgf.whitePlayer.isEmpty ? "白方" : sgf.whitePlayer
        let re = sgf.result.isEmpty ? "" : " · \(sgf.result)"
        if !extracted.analysesByTurn.isEmpty, let fmt = extracted.sourceFormat {
            let tag = fmt == .kaTrainKT ? "KaTrain KT" : "OpenFoxGo OFGA"
            aiStudyNote = "\(sourceTitle) · \(pb) vs \(pw)\(re)（已直接导入 \(extracted.analysesByTurn.count) 手 \(tag) 分析数据）"
        } else {
            aiStudyNote = "\(sourceTitle) · \(pb) vs \(pw)\(re)（共 \(sgf.moves.count) 手）"
        }
        seekArchiveMove(sgf.moves.count)
    }

    func importLocalSGFFile(url: URL) {
        do {
            let data = try Data(contentsOf: url)
            // Support UTF-8 first, falling back to GB18030 / ISO-Latin-1 for legacy Chinese SGF archives
            let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            let raw = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: gb18030)
                ?? String(data: data, encoding: .isoLatin1)
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                context.showToast("无法读取 SGF 文件编码：\(url.lastPathComponent)", isError: true)
                return
            }
            onReviewBoardWillReplace?()
            loadCustomSGF(raw, sourceTitle: "本地棋谱 \(url.lastPathComponent)")
            onReviewGameOpened?("本地棋谱 \(url.lastPathComponent)", false)
            context.onRequestSwitchWorkspace?(.archive)
            context.showToast("已打开本地棋谱：\(url.lastPathComponent)")
        } catch {
            context.showToast("打开 SGF 文件失败：\(error.localizedDescription)", isError: true)
        }
    }

    var archiveReviewSummary: GameReviewSummary? {
        guard let sgf = activeSGF else { return nil }
        var mainlineMap: [Int: MoveStepAnalysis] = [:]
        for (k, v) in archiveMoveAnalyses where k.hasPrefix("main-") {
            mainlineMap[v.turnNumber] = v
        }
        let summary = GameReviewSummary.build(from: mainlineMap, boardSize: sgf.boardSize, preferLocal: true)
        return summary.evaluatedTurnCount > 0 ? summary : nil
    }

    var isOnMainlineBranch: Bool {
        currentTreePath.allSatisfy { $0 == 0 }
    }

    var currentVariationNode: SGFVariationNode? {
        activeSGF?.node(atPath: currentTreePath)
    }

    var currentNodeComment: String {
        currentVariationNode?.comment ?? ""
    }

    var currentNodeMarkup: SGFNodeMarkup {
        isInArchiveVariation ? SGFNodeMarkup() : (currentVariationNode?.markup ?? SGFNodeMarkup())
    }

    var variationBranchCount: Int {
        activeSGF?.variationBranchCount ?? 0
    }

    /// Child continuations available from the current SGF tree node.
    var availableChildBranches: [(index: Int, title: String)] {
        guard let sgf = activeSGF, let node = currentVariationNode else { return [] }
        return node.children.enumerated().map { idx, child in
            let moveText: String = {
                guard let m = child.move else { return "空节点" }
                if let x = m.x, let y = m.y {
                    let pt = GoBoardPoint(x: x, y: y).displayLabel(boardSize: sgf.boardSize)
                    return "\(m.color == .black ? "黑" : "白") \(pt)"
                }
                return "\(m.color == .black ? "黑" : "白") 虚手"
            }()
            let prefix = idx == 0 ? (isOnMainlineBranch ? "主线" : "续着") : "变化 \(idx)"
            return (idx, "\(prefix) · \(moveText)")
        }
    }

    var canStepBackward: Bool {
        activeSGF != nil && (isOnMainlineBranch ? currentMoveIndex > 0 : !currentTreePath.isEmpty)
    }
    var canStepForward: Bool {
        if isOnMainlineBranch {
            return currentMoveIndex < (activeSGF?.moves.count ?? 0)
        }
        return !(currentVariationNode?.children.isEmpty ?? true)
    }

    @discardableResult
    func navigateArchive(_ command: BoardNavigation) -> Bool {
        switch command {
        case .escape:
            if isSelectingArchiveRegion {
                toggleSelectingArchiveRegion()
            } else if isInArchiveVariation {
                resetArchiveVariation()
            } else if !isOnMainlineBranch {
                switchToMainlineBranch()
            } else if isAutoPlayingArchive {
                stopArchiveAutoPlay()
            } else {
                return false
            }
        case .step(let offset):
            guard offset != 0, offset < 0 ? canStepBackward : canStepForward else { return false }
            if !isOnMainlineBranch {
                if offset < 0 {
                    let steps = min(abs(offset), currentTreePath.count)
                    replayTreePath(Array(currentTreePath.dropLast(steps)), playSound: false)
                } else {
                    var path = currentTreePath
                    for _ in 0..<offset {
                        guard let node = activeSGF?.node(atPath: path), !node.children.isEmpty else { break }
                        path.append(0)
                    }
                    replayTreePath(path, playSound: offset == 1)
                }
            } else {
                seekArchiveMove(currentMoveIndex + offset, playSound: offset == 1)
            }
        case .start:
            guard canStepBackward else { return false }
            seekArchiveMove(0)
        case .end:
            guard canStepForward, let sgf = activeSGF else { return false }
            if !isOnMainlineBranch {
                var path = currentTreePath
                while let node = sgf.node(atPath: path), !node.children.isEmpty {
                    path.append(0)
                }
                replayTreePath(path, playSound: false)
            } else {
                seekArchiveMove(sgf.moves.count)
            }
        case .togglePlayback:
            guard activeSGF?.moves.isEmpty == false else { return false }
            toggleArchiveAutoPlay()
        }
        return true
    }

    func replayTreePath(_ path: [Int], playSound: Bool = false) {
        guard let sgf = activeSGF else { return }
        stopArchiveAutoPlay()
        stopArchivePonder()
        let movesAlongPath = sgf.moves(alongPath: path)
        if path.allSatisfy({ $0 == 0 }) {
            replayArchiveMove(movesAlongPath.count, playSound: playSound)
            return
        }
        currentTreePath = path
        currentMoveIndex = movesAlongPath.count
        variationBaseMoveIndex = nil
        variationBaseTreePath = nil
        variationEngine = nil
        variationMoves = []
        let engine = GoBoardEngine.replay(
            boardSize: sgf.boardSize,
            setupBlack: sgf.setupBlack,
            setupWhite: sgf.setupWhite,
            moves: movesAlongPath,
            upTo: movesAlongPath.count
        )
        let prevCaptures = replayCaptures.black + replayCaptures.white
        replayBoard = engine.grid
        replayCaptures = (engine.blackCaptures, engine.whiteCaptures)
        if let last = movesAlongPath.last, let mx = last.x, let my = last.y {
            replayLastMove = (mx, my)
            if playSound {
                if (engine.blackCaptures + engine.whiteCaptures) > prevCaptures {
                    context.sound?.playCapture()
                } else {
                    context.sound?.playStonePlace()
                }
            }
        } else {
            replayLastMove = nil
        }
        archiveJudgment = nil
        archiveExcludedAlternativeMoves = []
        activeTsumegoFrame = nil
        archiveLocalAnalysis = nil
        aiStudyNote = "变化分支（第 \(movesAlongPath.count) 手）— 点击「回到主线」或按 Esc 返回主线"
        if isAutoAnalyzeEnabled {
            scheduleArchiveDualStepAnalysis()
        }
        context.notify(.archive)
    }

    func stepIntoChildBranch(_ childIndex: Int) {
        guard let node = currentVariationNode, node.children.indices.contains(childIndex) else { return }
        replayTreePath(currentTreePath + [childIndex], playSound: true)
    }

    func switchToMainlineBranch() {
        guard let sgf = activeSGF else { return }
        let targetIdx = min(currentMoveIndex, sgf.moves.count)
        seekArchiveMove(targetIdx)
    }

    @discardableResult
    func saveTrialMovesAsVariation(comment: String = "") -> Bool {
        guard let sgf = activeSGF, isInArchiveVariation, !variationMoves.isEmpty else {
            context.showToast("请先在棋盘上试下至少一手再保存分支", isError: true)
            return false
        }
        let basePath = variationBaseTreePath ?? sgf.mainlinePath(upTo: variationBaseMoveIndex ?? currentMoveIndex)
        let (updated, newLeafPath) = sgf.appendingVariation(atPath: basePath, moves: variationMoves, comment: comment)
        activeSGF = updated
        activeRawSGF = updated.serialize()
        variationBaseMoveIndex = nil
        variationBaseTreePath = nil
        variationEngine = nil
        variationMoves = []
        replayTreePath(newLeafPath, playSound: false)
        context.showToast("已保存为 SGF 变化分支（共 \(updated.variationBranchCount) 个分支）")
        return true
    }

    @discardableResult
    func deleteCurrentVariationBranch() -> Bool {
        guard let sgf = activeSGF, !isOnMainlineBranch else {
            context.showToast("当前位于主线，无法删除主线分支", isError: true)
            return false
        }
        guard let divergeIdx = currentTreePath.lastIndex(where: { $0 != 0 }) else {
            return false
        }
        let branchRootPath = Array(currentTreePath.prefix(divergeIdx + 1))
        let parentPath = Array(currentTreePath.prefix(divergeIdx))
        let updated = sgf.deletingBranch(atPath: branchRootPath)
        activeSGF = updated
        activeRawSGF = updated.serialize()
        replayTreePath(parentPath, playSound: false)
        context.showToast("已删除当前变化分支")
        return true
    }

    func updateCurrentNodeComment(_ comment: String) {
        guard let sgf = activeSGF else { return }
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = sgf.updatingNode(atPath: currentTreePath, comment: trimmed)
        activeSGF = updated
        activeRawSGF = updated.serialize()
        context.showToast(trimmed.isEmpty ? "已清空当前节点批注" : "已保存当前手 SGF 批注")
        context.notify(.archive)
    }

    func setMarkupTool(_ tool: SGFBoardMarkupTool) {
        activeMarkupTool = tool
        context.notify(.archive)
    }

    func handleBoardClick(x: Int, y: Int) {
        if activeMarkupTool != .none {
            applyBoardMarkupTool(x: x, y: y)
        } else {
            playArchiveVariationIntersection(x: x, y: y)
        }
    }

    func applyBoardMarkupTool(x: Int, y: Int) {
        guard let sgf = activeSGF else { return }
        if isInArchiveVariation {
            context.showToast("请先「存为分支」或「回到主线」后再添加棋盘标记", isError: true)
            return
        }
        let pt = GoBoardPoint(x: x, y: y)
        var markup = currentNodeMarkup
        switch activeMarkupTool {
        case .none:
            return
        case .triangle:
            markup.toggleTriangle(at: pt)
        case .square:
            markup.toggleSquare(at: pt)
        case .circle:
            markup.toggleCircle(at: pt)
        case .letter:
            if markup.labels.contains(where: { $0.point == pt }) {
                markup.setLabel(nil, at: pt)
            } else {
                let used = Set(markup.labels.map(\.text))
                let alphabet = (0..<26).map { String(UnicodeScalar(65 + $0)!) }
                let nextLetter = alphabet.first(where: { !used.contains($0) }) ?? "A"
                markup.setLabel(nextLetter, at: pt)
            }
        case .erase:
            markup.clear(at: pt)
        }
        let updated = sgf.updatingNode(atPath: currentTreePath, markup: markup)
        activeSGF = updated
        activeRawSGF = updated.serialize()
        context.notify(.archive)
    }

    func clearCurrentNodeMarkup() {
        guard let sgf = activeSGF else { return }
        let updated = sgf.updatingNode(atPath: currentTreePath, markup: SGFNodeMarkup())
        activeSGF = updated
        activeRawSGF = updated.serialize()
        context.showToast("已清除当前手所有棋盘标记")
        context.notify(.archive)
    }

    // MARK: - Blunder / Mistake Quick Jump

    /// Sorted mainline turn numbers flagged as blunders (or mistakes if no blunders exist) in current review analyses.
    var blunderTurnIndices: [Int] {
        var blunders: [Int] = []
        var mistakes: [Int] = []
        for (key, step) in archiveMoveAnalyses where key.hasPrefix("main-") && step.turnNumber > 0 {
            let prevStep = archiveMoveAnalyses["main-\(step.turnNumber - 1)"]
            guard let delta = step.localDelta(from: prevStep) ?? step.remoteDelta(from: prevStep) else { continue }
            switch delta.grade {
            case .blunder: blunders.append(step.turnNumber)
            case .mistake: mistakes.append(step.turnNumber)
            default: break
            }
        }
        let combined = Set(blunders + mistakes)
        return combined.sorted()
    }

    @discardableResult
    func jumpToNextBlunder() -> Int? {
        let turns = blunderTurnIndices
        guard !turns.isEmpty else {
            context.showToast("暂无已检出的恶手/失着，请先运行「本地全盘扫描」", isError: true)
            return nil
        }
        let target = turns.first(where: { $0 > currentMoveIndex }) ?? turns.first!
        seekArchiveMove(target)
        context.showToast("已跳转至失着第 \(target) 手")
        return target
    }

    @discardableResult
    func jumpToPreviousBlunder() -> Int? {
        let turns = blunderTurnIndices
        guard !turns.isEmpty else {
            context.showToast("暂无已检出的恶手/失着，请先运行「本地全盘扫描」", isError: true)
            return nil
        }
        let target = turns.last(where: { $0 < currentMoveIndex }) ?? turns.last!
        seekArchiveMove(target)
        context.showToast("已跳转至失着第 \(target) 手")
        return target
    }

    func seekArchiveMove(_ index: Int, playSound: Bool = false) {
        stopArchiveAutoPlay()
        replayArchiveMove(index, playSound: playSound)
    }

    private func replayArchiveMove(_ index: Int, playSound: Bool) {
        guard let sgf = activeSGF else { return }
        stopArchivePonder()
        let clamped = max(0, min(sgf.moves.count, index))
        let prevIndex = currentMoveIndex
        if isInArchiveVariation {
            aiStudyNote = "已回到原谱主线第 \(clamped) 手"
        }
        currentMoveIndex = clamped
        currentTreePath = sgf.mainlinePath(upTo: clamped)
        variationBaseMoveIndex = nil
        variationBaseTreePath = nil
        variationEngine = nil
        variationMoves = []
        let engine = GoBoardEngine.replay(
            boardSize: sgf.boardSize,
            setupBlack: sgf.setupBlack,
            setupWhite: sgf.setupWhite,
            moves: sgf.moves,
            upTo: clamped
        )
        let prevCaptures = replayCaptures.black + replayCaptures.white
        replayBoard = engine.grid
        replayCaptures = (engine.blackCaptures, engine.whiteCaptures)
        if clamped > 0 {
            let m = sgf.moves[clamped - 1]
            if let mx = m.x, let my = m.y {
                replayLastMove = (mx, my)
            } else {
                replayLastMove = nil
            }
            if playSound && clamped == prevIndex + 1 {
                if (engine.blackCaptures + engine.whiteCaptures) > prevCaptures {
                    context.sound?.playCapture()
                } else {
                    context.sound?.playStonePlace()
                }
            }
        } else {
            replayLastMove = nil
        }
        archiveJudgment = nil
        archiveExcludedAlternativeMoves = []
        activeTsumegoFrame = nil
        archiveLocalAnalysis = archiveMoveAnalyses["main-\(clamped)"]?.local
        if isAutoAnalyzeEnabled {
            scheduleArchiveDualStepAnalysis()
        }
        context.notify(.archive)
    }

    // MARK: - Archive Try-Variation (试下变化) & Auto-Play

    var archiveNextColor: GoStoneColor? {
        if let lastVar = variationMoves.last {
            return lastVar.color.opposite
        }
        if !isOnMainlineBranch, let sgf = activeSGF {
            let pathMoves = sgf.moves(alongPath: currentTreePath)
            if let last = pathMoves.last {
                return last.color.opposite
            }
            return sgf.nextColor(after: 0)
        }
        return activeSGF?.nextColor(after: currentMoveIndex)
    }

    func playArchiveVariationIntersection(x: Int, y: Int) {
        guard let sgf = activeSGF, let nextColor = archiveNextColor else { return }
        let basePath = variationBaseTreePath ?? currentTreePath
        let baseMoves = isOnMainlineBranch && variationBaseTreePath == nil
            ? Array(sgf.moves.prefix(max(0, min(sgf.moves.count, variationBaseMoveIndex ?? currentMoveIndex))))
            : sgf.moves(alongPath: basePath)
        let baseIdx = variationBaseMoveIndex ?? baseMoves.count
        var eng = variationEngine ?? GoBoardEngine.replay(
            boardSize: sgf.boardSize,
            setupBlack: sgf.setupBlack,
            setupWhite: sgf.setupWhite,
            moves: baseMoves,
            upTo: baseMoves.count
        )
        let move = GoMove(index: variationMoves.count + 1, color: nextColor, x: x, y: y)
        let captured: Int
        do {
            captured = try eng.play(move, allowsMultiStoneSuicide: archiveLine(sgf).rules.allowsMultiStoneSuicide)
        } catch {
            context.showToast(error.localizedDescription, isError: true)
            return
        }
        stopArchiveAutoPlay()
        stopArchivePonder()
        variationBaseMoveIndex = baseIdx
        variationBaseTreePath = basePath
        variationEngine = eng
        variationMoves.append(move)
        replayBoard = eng.grid
        replayCaptures = (eng.blackCaptures, eng.whiteCaptures)
        replayLastMove = (x, y)
        archiveJudgment = nil
        archiveLocalAnalysis = nil
        if captured > 0 {
            context.sound?.playCapture()
        } else {
            context.sound?.playStonePlace()
        }
        aiStudyNote = "试下分支（自第 \(baseIdx) 手起 · 变化第 \(variationMoves.count) 手）— 点击「存为分支」或「回到主线」"
        if isAutoAnalyzeEnabled {
            scheduleArchiveDualStepAnalysis()
        }
        context.notify(.archive)
    }

    func undoArchiveVariationMove() {
        guard let sgf = activeSGF, let baseIdx = variationBaseMoveIndex else { return }
        if variationMoves.count <= 1 {
            resetArchiveVariation()
            return
        }
        variationMoves.removeLast()
        var eng = GoBoardEngine.replay(
            boardSize: sgf.boardSize,
            setupBlack: sgf.setupBlack,
            setupWhite: sgf.setupWhite,
            moves: sgf.moves,
            upTo: baseIdx
        )
        for m in variationMoves {
            _ = eng.apply(m)
        }
        variationEngine = eng
        replayBoard = eng.grid
        replayCaptures = (eng.blackCaptures, eng.whiteCaptures)
        if let last = variationMoves.last, let lx = last.x, let ly = last.y {
            replayLastMove = (lx, ly)
        } else if baseIdx > 0, let mx = sgf.moves[baseIdx - 1].x, let my = sgf.moves[baseIdx - 1].y {
            replayLastMove = (mx, my)
        } else {
            replayLastMove = nil
        }
        archiveLocalAnalysis = nil
        aiStudyNote = "试下分支（自第 \(baseIdx) 手起 · 变化第 \(variationMoves.count) 手）"
        if isAutoAnalyzeEnabled {
            scheduleArchiveDualStepAnalysis()
        }
        context.notify(.archive)
    }

    func resetArchiveVariation() {
        seekArchiveMove(variationBaseMoveIndex ?? currentMoveIndex)
    }

    func archiveVariationMoveNumberMap() -> [GoBoardPoint: Int] {
        guard isInArchiveVariation, let eng = variationEngine else { return [:] }
        var map: [GoBoardPoint: Int] = [:]
        for (i, m) in variationMoves.enumerated() {
            if let mx = m.x, let my = m.y,
               my < eng.grid.count, mx < eng.grid[my].count,
               eng.grid[my][mx] != nil {
                map[GoBoardPoint(x: mx, y: my)] = i + 1
            }
        }
        return map
    }

    func toggleArchiveAutoPlay() {
        if isAutoPlayingArchive {
            stopArchiveAutoPlay()
            return
        }
        guard let sgf = activeSGF, !sgf.moves.isEmpty else {
            context.showToast("请先打开一局棋谱", isError: true)
            return
        }
        if isInArchiveVariation {
            resetArchiveVariation()
        }
        if currentMoveIndex >= sgf.moves.count {
            seekArchiveMove(0)
        }
        isSelectingArchiveRegion = false
        isAutoPlayingArchive = true
        context.notify(.archive)
        autoPlayTask?.cancel()
        autoPlayTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.autoPlayIntervalSeconds else { break }
                let delayNs = UInt64(max(0.2, interval) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self, self.isAutoPlayingArchive else { break }
                self.advanceArchivePlayback()
            }
        }
    }

    func advanceArchivePlayback() {
        guard isAutoPlayingArchive else { return }
        if canStepForward {
            replayArchiveMove(currentMoveIndex + 1, playSound: true)
        }
        if !canStepForward {
            stopArchiveAutoPlay()
            context.sound?.playTurnChime()
        }
    }

    func stopArchiveAutoPlay() {
        autoPlayTask?.cancel()
        autoPlayTask = nil
        if isAutoPlayingArchive {
            isAutoPlayingArchive = false
            context.notify(.archive)
        }
    }

    func setArchiveAutoPlaySpeed(_ seconds: Double) {
        autoPlayIntervalSeconds = max(0.25, min(5.0, seconds))
        context.savedCredentials.autoPlayIntervalSeconds = autoPlayIntervalSeconds
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.archive, .settings)
    }

    // MARK: - Local KataGo Position Analysis & Full-Game Winrate Scan

    private func archiveActiveMovesForAnalysis() -> [GoMove] {
        guard let sgf = activeSGF else { return [] }
        if isInArchiveVariation {
            let basePath = variationBaseTreePath ?? sgf.mainlinePath(upTo: variationBaseMoveIndex ?? currentMoveIndex)
            let prefix = sgf.moves(alongPath: basePath)
            return prefix + variationMoves
        }
        if !isOnMainlineBranch {
            return sgf.moves(alongPath: currentTreePath)
        }
        return Array(sgf.moves.prefix(max(0, min(sgf.moves.count, currentMoveIndex))))
    }

    private func archiveLine(_ sgf: SGFGame) -> GoAnalysisPosition {
        GoAnalysisPosition(sgf: sgf, bookKomi: selectedChessBook?.komi, fallbackRules: context.localKataGoConfig.ruleSet)
    }

    var archivePosition: GoAnalysisPosition? {
        activeSGF.map { archiveLine($0).withMoves(archiveActiveMovesForAnalysis()) }
    }

    func runArchiveLocalKataGoAnalysis() async {
        guard let sgf = activeSGF else {
            context.showToast("请先打开一局棋谱", isError: true)
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，请在引擎配置窗口指定可执行文件与权重", isError: true)
            return
        }
        stopArchivePonder()
        let position = archiveLine(sgf).withMoves(archiveActiveMovesForAnalysis())
        let (currKey, currTurn, currMove) = currentArchiveStepKeyAndMove(sgf: sgf)
        let nextColor = position.nextPlayer
        let filters = context.makeRegionFilters(rect: archiveAnalysisRegion, player: nextColor, boardSize: sgf.boardSize)
        let targetVisits = context.localKataGoConfig.maxVisits
        let reportInterval = context.localKataGoConfig.streamingReportIntervalSeconds
        let includeStdev = context.showOwnershipStdev
        let regionSig = archiveAnalysisRegion?.signature ?? ""
        let generation = archiveAnalysisGeneration
        let cacheKey = position.cacheKey(config: context.localKataGoConfig, region: regionSig)

        isAnalyzingPosition = true
        aiStudyNote = "本地 KataGo 正在深度计算当前盘面 (\(targetVisits) visits · \(position.rules.rawValue) 贴\(String(format: "%.1f", position.komi)))…"
        context.notify(.archive)
        let interactiveToken = await context.kataGoEngineHub.beginInteractiveWork()
        defer {
            Task { await self.context.kataGoEngineHub.endInteractiveWork(interactiveToken) }
            isAnalyzingPosition = false
            context.notify(.archive)
        }
        do {
            let res = try await context.localKataGoAnalysis.analyzePosition(
                position, maxVisits: targetVisits, includeOwnershipStdev: includeStdev,
                reportDuringSearchEvery: reportInterval > 0 ? reportInterval : nil,
                priority: KataGoAnalysisPriorityLane.interactiveDeep.rawValue,
                allowMoves: filters,
                deduplicationKey: "archive-deep-\(cacheKey)-\(targetVisits)",
                supersedeGroup: "archive.interactive",
                onUpdate: { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, self.archiveAnalysisGeneration == generation else { return }
                        var entry = self.archiveMoveAnalyses[currKey] ?? MoveStepAnalysis(
                            turnNumber: currTurn,
                            boardSize: sgf.boardSize,
                            move: currMove
                        )
                        entry.local = partial
                        entry.localErrorNote = nil
                        self.archiveMoveAnalyses[currKey] = entry
                        if self.currentArchiveStepKeyIfAvailable() == currKey {
                            self.archiveLocalAnalysis = partial
                            self.aiStudyNote = "深度分析中 (\(partial.visits)/\(targetVisits)) · \(partial.summaryText)"
                        }
                        self.context.notify(.archive)
                    }
                }
            )
            guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
            var entry = archiveMoveAnalyses[currKey] ?? MoveStepAnalysis(
                turnNumber: currTurn,
                boardSize: sgf.boardSize,
                move: currMove
            )
            entry.local = res
            entry.localErrorNote = nil
            archiveMoveAnalyses[currKey] = entry
            if currentArchiveStepKeyIfAvailable() == currKey {
                archiveLocalAnalysis = res
                aiStudyNote = res.summaryText
            }
            if context.diskAnalysisCacheEnabled {
                await LocalKataGoAnalysisCache.shared.store(key: cacheKey, result: res)
            }
            if isAutoAnalyzeEnabled && context.localAnalysisEnabled {
                scheduleArchiveDualStepAnalysis()
            }
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            context.showToast("本地 KataGo 分析失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// KaTrain-style "Find Alternatives" (`avoidMoves`): excludes the current top candidate(s) and searches
    /// for fresh alternative continuations at `untilDepth = 1`, merging them with existing candidates.
    func findArchiveAlternativeMoves() async {
        guard let sgf = activeSGF else {
            context.showToast("请先打开一局棋谱", isError: true)
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，无法探索替代选点", isError: true)
            return
        }
        stopArchivePonder()
        let position = archiveLine(sgf).withMoves(archiveActiveMovesForAnalysis())
        let (currKey, currTurn, currMove) = currentArchiveStepKeyAndMove(sgf: sgf)
        let currentResult = archiveLocalAnalysis ?? archiveMoveAnalyses[currKey]?.local

        // Exclude top non-pass candidates currently visible so KataGo explores genuinely different moves.
        let topNonPass = (currentResult?.candidates ?? [])
            .filter { !$0.isPass }
            .prefix(3)
            .map { GoBoardPoint(x: $0.x, y: $0.y) }

        if topNonPass.isEmpty {
            await runArchiveLocalKataGoAnalysis()
            return
        }

        for pt in topNonPass where !archiveExcludedAlternativeMoves.contains(pt) {
            archiveExcludedAlternativeMoves.append(pt)
        }

        let nextColor = position.nextPlayer
        let allowFilters = context.makeRegionFilters(rect: archiveAnalysisRegion, player: nextColor, boardSize: sgf.boardSize)
        let avoidFilters = [KataGoMoveFilter(player: nextColor, moves: archiveExcludedAlternativeMoves, untilDepth: 1)]
        let targetVisits = max(80, context.localKataGoConfig.autoStepMaxVisits)
        let generation = archiveAnalysisGeneration
        let excludedLabels = archiveExcludedAlternativeMoves.map { $0.displayLabel(boardSize: sgf.boardSize) }.joined(separator: ", ")

        isAnalyzingPosition = true
        aiStudyNote = "正在探索替代选点（已排除 \(excludedLabels) · \(targetVisits) visits）…"
        context.notify(.archive)
        let interactiveToken = await context.kataGoEngineHub.beginInteractiveWork()
        defer {
            Task { await self.context.kataGoEngineHub.endInteractiveWork(interactiveToken) }
            isAnalyzingPosition = false
            context.notify(.archive)
        }

        do {
            let altRes = try await context.localKataGoAnalysis.analyzePosition(
                position,
                maxVisits: targetVisits,
                includeOwnershipStdev: context.showOwnershipStdev,
                priority: KataGoAnalysisPriorityLane.interactiveDeep.rawValue,
                allowMoves: allowFilters,
                avoidMoves: avoidFilters,
                supersedeGroup: "archive.interactive"
            )
            guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }

            // Merge newly discovered alternatives with prior candidates (preserving existing higher-visit candidates first).
            var mergedCandidates: [AICandidateMove] = currentResult?.candidates ?? []
            for cand in altRes.candidates {
                let alreadyPresent = mergedCandidates.contains { existing in
                    existing.isPass == cand.isPass && existing.x == cand.x && existing.y == cand.y
                }
                if !alreadyPresent {
                    mergedCandidates.append(cand)
                }
            }
            let maxCount = max(context.localKataGoConfig.maxCandidateCount, 8)
            let reranked = mergedCandidates.prefix(maxCount).enumerated().map { idx, c in
                AICandidateMove(
                    x: c.x,
                    y: c.y,
                    winRatePercent: c.winRatePercent,
                    scoreLead: c.scoreLead,
                    visits: c.visits,
                    rank: idx + 1,
                    pv: c.pv,
                    isPass: c.isPass,
                    prior: c.prior,
                    humanPrior: c.humanPrior,
                    lcb: c.lcb,
                    pvVisits: c.pvVisits,
                    scoreStdev: c.scoreStdev,
                    ownershipGrid: c.ownershipGrid
                )
            }

            let mergedResult = LocalKataGoAnalysisResult(
                queryID: altRes.queryID,
                turnNumber: currentResult?.turnNumber ?? altRes.turnNumber,
                boardSize: altRes.boardSize,
                currentPlayer: altRes.currentPlayer,
                blackWinRatePercent: currentResult?.blackWinRatePercent ?? altRes.blackWinRatePercent,
                blackScoreLead: currentResult?.blackScoreLead ?? altRes.blackScoreLead,
                visits: (currentResult?.visits ?? 0) + altRes.visits,
                candidates: reranked,
                ownershipGrid: currentResult?.ownershipGrid ?? altRes.ownershipGrid,
                isDuringSearch: false,
                scoreStdev: currentResult?.scoreStdev ?? altRes.scoreStdev,
                utility: currentResult?.utility ?? altRes.utility,
                humanWinRatePercent: currentResult?.humanWinRatePercent ?? altRes.humanWinRatePercent,
                humanScoreLead: currentResult?.humanScoreLead ?? altRes.humanScoreLead,
                humanScoreStdev: currentResult?.humanScoreStdev ?? altRes.humanScoreStdev,
                policyGrid: currentResult?.policyGrid ?? altRes.policyGrid,
                passPolicy: currentResult?.passPolicy ?? altRes.passPolicy,
                humanPolicyGrid: currentResult?.humanPolicyGrid ?? altRes.humanPolicyGrid,
                ownershipStdevGrid: currentResult?.ownershipStdevGrid ?? altRes.ownershipStdevGrid
            )

            var entry = archiveMoveAnalyses[currKey] ?? MoveStepAnalysis(
                turnNumber: currTurn,
                boardSize: sgf.boardSize,
                move: currMove
            )
            entry.local = mergedResult
            entry.localErrorNote = nil
            archiveMoveAnalyses[currKey] = entry
            if currentArchiveStepKeyIfAvailable() == currKey {
                archiveLocalAnalysis = mergedResult
                let newMoves = altRes.candidates.prefix(3).map { $0.coordLabel(boardSize: sgf.boardSize) }.joined(separator: " / ")
                aiStudyNote = "已发现替代选点：\(newMoves.isEmpty ? "无新选点" : newMoves)（已排除 \(archiveExcludedAlternativeMoves.count) 点）"
            }
            context.notify(.archive)
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            context.showToast("探索替代选点失败：\(error.localizedDescription)", isError: true)
        }
    }

    func scanArchiveFullGameWithLocalKataGo() {
        if isScanningFullGameLocalKataGo {
            cancelLocalKataGoFullScan()
            context.showToast("已停止全盘胜率扫描")
            return
        }
        guard let sgf = activeSGF, !sgf.moves.isEmpty else {
            context.showToast("请先打开一局包含着手的棋谱", isError: true)
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，请在引擎配置中指定可执行文件与权重", isError: true)
            return
        }

        let totalMoves = sgf.moves.count
        let turns = context.localKataGoConfig.fullScanStrideMode.sampleTurns(totalMoves: totalMoves)
        let line = archiveLine(sgf)
        let config = context.localKataGoConfig
        let enableTwoStage = config.enableTwoStageFullScan
        let coarseVisits = enableTwoStage
            ? min(config.quickScanCoarseVisits, config.fullScanMaxVisits)
            : config.fullScanMaxVisits
        let deepVisits = enableTwoStage
            ? max(config.fullScanMaxVisits, config.maxVisits / 2)
            : config.fullScanMaxVisits
        let generation = archiveAnalysisGeneration
        let useDiskCache = context.diskAnalysisCacheEnabled

        isScanningFullGameLocalKataGo = true
        localKataGoScanStage = .coarseSweep
        localKataGoScanProgress = (0, turns.count)
        jueyiPoints = []
        let quickTag = config.isQuickScanModelAvailable ? " · 快扫副引擎" : ""
        let stageDesc = enableTwoStage
            ? "二阶段全盘扫描中（阶段1粗扫 \(coarseVisits)v → 阶段2错着深算 \(deepVisits)v\(quickTag)）…"
            : "本地 KataGo 全盘扫描中 (0/\(turns.count) · 每点 \(coarseVisits) visits · \(line.rules.rawValue))…"
        aiStudyNote = stageDesc
        context.notify(.archive)

        localScanTask?.cancel()
        localScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let scanResult = try await self.context.kataGoEngineHub.runTwoStageFullScan(
                    line: line,
                    turns: turns,
                    coarseVisits: coarseVisits,
                    deepVisits: deepVisits,
                    enableTwoStage: enableTwoStage,
                    blunderScoreThreshold: config.twoStageBlunderThresholdPoints,
                    maxDeepRevisitTurns: config.twoStageDeepRevisitMaxCount,
                    useDiskCache: useDiskCache,
                    onTurn: { [weak self] turnRes, progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.isScanningFullGameLocalKataGo, self.archiveAnalysisGeneration == generation else { return }
                            let t = turnRes.turnNumber
                            let stepKey = "main-\(t)"
                            var entry = self.archiveMoveAnalyses[stepKey] ?? MoveStepAnalysis(
                                turnNumber: t,
                                boardSize: sgf.boardSize,
                                move: (t > 0 && t <= sgf.moves.count) ? sgf.moves[t - 1] : nil
                            )
                            if progress.stage == .deepRevisit || (entry.local?.visits ?? 0) <= turnRes.visits {
                                entry.local = turnRes
                                entry.localErrorNote = nil
                                self.archiveMoveAnalyses[stepKey] = entry
                            }
                            if !self.isInArchiveVariation && self.currentMoveIndex == t {
                                self.archiveLocalAnalysis = entry.local
                            }

                            var pts = self.jueyiPoints.filter { $0.moveNumber != t }
                            pts.append(JueyiWinRatePoint(
                                moveNumber: t,
                                blackWinRate: turnRes.blackWinRatePercent,
                                scoreLead: turnRes.blackScoreLead
                            ))
                            pts.sort { $0.moveNumber < $1.moveNumber }
                            self.jueyiPoints = pts
                            self.localKataGoScanStage = progress.stage
                            self.localKataGoScanProgress = (progress.stageCompleted, progress.stageTotal)
                            let stageLabel: String
                            switch progress.stage {
                            case .coarseSweep:
                                stageLabel = progress.usedQuickScanEngine ? "阶段1 快扫引擎粗扫" : "阶段1 全盘粗扫"
                            case .deepRevisit:
                                stageLabel = "阶段2 恶手主引擎深算"
                            @unknown default:
                                stageLabel = "全盘扫描"
                            }
                            self.aiStudyNote = String(
                                format: "%@ (%d/%d) · 第 %d 手黑胜率 %.1f%% (%d v)",
                                stageLabel,
                                progress.stageCompleted,
                                progress.stageTotal,
                                t,
                                turnRes.blackWinRatePercent,
                                turnRes.visits
                            )
                            self.context.notify(.archive)
                        }
                    }
                )
                guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }
                for (t, turnRes) in scanResult.resultsByTurn {
                    let stepKey = "main-\(t)"
                    var entry = self.archiveMoveAnalyses[stepKey] ?? MoveStepAnalysis(
                        turnNumber: t,
                        boardSize: sgf.boardSize,
                        move: (t > 0 && t <= sgf.moves.count) ? sgf.moves[t - 1] : nil
                    )
                    if (entry.local?.visits ?? 0) <= turnRes.visits || scanResult.deepRevisitedTurns.contains(t) {
                        entry.local = turnRes
                        entry.localErrorNote = nil
                        self.archiveMoveAnalyses[stepKey] = entry
                    }
                }
                if !self.isInArchiveVariation, let cur = self.archiveMoveAnalyses["main-\(self.currentMoveIndex)"]?.local {
                    self.archiveLocalAnalysis = cur
                }

                self.isScanningFullGameLocalKataGo = false
                if let summary = self.archiveReviewSummary {
                    let deepNote = scanResult.deepRevisitedTurns.isEmpty
                        ? ""
                        : " · 错着深算 \(scanResult.deepRevisitedTurns.count) 处"
                    self.aiStudyNote = String(
                        format: "全盘复盘完成（%d 节点%@）· 黑 %.1f%%（加权 %.1f%%）/ 白 %.1f%%（加权 %.1f%%）· %d 处问题手",
                        self.jueyiPoints.count,
                        deepNote,
                        summary.blackStats.accuracyPercent,
                        summary.blackStats.complexityWeightedAccuracyPercent,
                        summary.whiteStats.accuracyPercent,
                        summary.whiteStats.complexityWeightedAccuracyPercent,
                        summary.topBlunders.count
                    )
                } else {
                    self.aiStudyNote = "本地 KataGo 全盘胜率曲线生成完毕（共采样 \(self.jueyiPoints.count) 个节点，拖动曲线可跳转手数）"
                }
                var mainlineMap: [Int: MoveStepAnalysis] = [:]
                for (k, v) in self.archiveMoveAnalyses where k.hasPrefix("main-") {
                    mainlineMap[v.turnNumber] = v
                }
                let gKey = self.selectedChessBook?.chessID ?? "archive-\(sgf.moves.count)-\(sgf.blackPlayer)-\(sgf.whitePlayer)"
                let gTitle = self.selectedChessBook?.title.isEmpty == false
                    ? (self.selectedChessBook?.title ?? "本地棋谱")
                    : "\(sgf.blackPlayer.isEmpty ? "黑" : sgf.blackPlayer) vs \(sgf.whitePlayer.isEmpty ? "白" : sgf.whitePlayer)"
                self.onFullGameScanCompleted?(sgf, gKey, gTitle, self.archiveLine(sgf), mainlineMap)

                context.sound?.playTurnChime()
                self.context.notify(.archive)
            } catch is CancellationError {
                self.isScanningFullGameLocalKataGo = false
                self.context.notify(.archive)
            } catch {
                guard !Task.isCancelled else { return }
                self.isScanningFullGameLocalKataGo = false
                self.context.showToast("全盘扫描中断：\(error.localizedDescription)", isError: true)
                self.context.notify(.archive)
            }
        }
    }

    func cancelLocalKataGoFullScan() {
        localScanTask?.cancel()
        localScanTask = nil
        if isScanningFullGameLocalKataGo {
            isScanningFullGameLocalKataGo = false
            Task {
                await context.localKataGoAnalysis.terminateAllQueries()
                await context.kataGoEngineHub.stopQuickScan()
            }
            context.notify(.archive)
        }
    }

    // MARK: - HumanSL 7-Anchor Rank Estimation (Phase 3)

    private var rankHistoryStorageKey: String {
        let uid = context.myUID
        return "openfoxgo.humansl.rankHistory.\(uid > 0 ? String(uid) : "guest")"
    }

    func refreshHumanSLRankTrend() {
        let records = loadHumanSLRankHistory()
        humanSLRankTrend = HumanSLRankEstimator.computeTrend(from: records, window: 12)
    }

    private func loadHumanSLRankHistory() -> [HumanSLRankHistoryRecord] {
        guard let data = UserDefaults.standard.data(forKey: rankHistoryStorageKey),
              let decoded = try? JSONDecoder().decode([HumanSLRankHistoryRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func appendHumanSLRankHistory(_ newRecords: [HumanSLRankHistoryRecord]) {
        guard !newRecords.isEmpty else { return }
        var existing = loadHumanSLRankHistory()
        for record in newRecords {
            existing.removeAll { $0.gameKey == record.gameKey && $0.color == record.color }
            existing.append(record)
        }
        if existing.count > 100 {
            existing = Array(existing.suffix(100))
        }
        if let encoded = try? JSONEncoder().encode(existing) {
            UserDefaults.standard.set(encoded, forKey: rankHistoryStorageKey)
        }
        humanSLRankTrend = HumanSLRankEstimator.computeTrend(from: existing, window: 12)
    }

    /// Runs a fast 7-anchor (`20k..9d`) 1-visit HumanSL policy batch over the open SGF to estimate
    /// continuous playing strength overall and per phase (opening / middle / endgame).
    func runHumanSLRankEstimation() {
        guard let sgf = activeSGF, sgf.moves.count >= 6 else {
            context.showToast("棋谱手数不足（至少需要 6 手）", isError: true)
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，请先配置路径", isError: true)
            return
        }
        guard context.localKataGoConfig.isHumanModelAvailable else {
            context.showToast("尚未配置 HumanSL 拟人权重（如 b18c384nbt-humanv0），请先在权重管理器下载并设为拟人模型", isError: true)
            return
        }

        if isEstimatingHumanSLRank {
            cancelHumanSLRankEstimation()
            return
        }

        stopArchivePonder()
        humanSLRankTask?.cancel()

        let position = archiveLine(sgf)
        let generation = archiveAnalysisGeneration
        let gameKey = selectedChessBook?.chessID ?? "local-\(sgf.moves.count)-\(sgf.blackPlayer)-\(sgf.whitePlayer)"
        let myNick = context.myNickname
        isEstimatingHumanSLRank = true
        humanSLRankProgress = HumanSLRankEstimationProgress(
            completedAnchors: 0,
            totalAnchors: HumanSLRankAnchor.standardAnchors.count,
            currentAnchorLabel: HumanSLRankAnchor.standardAnchors.first?.displayLabel ?? "20k"
        )
        aiStudyNote = "正在通过 HumanSL 7 锚点（20k–9d）批量估算双方棋力…"
        context.notify(.archive)

        humanSLRankTask = Task { [weak self] in
            guard let self else { return }
            let token = await self.context.kataGoEngineHub.beginInteractiveWork()
            defer {
                let hub = self.context.kataGoEngineHub
                Task { await hub.endInteractiveWork(token) }
            }
            do {
                let estimate = try await HumanSLRankEstimator.estimateGame(
                    engine: self.context.localKataGoAnalysis,
                    position: position,
                    priority: KataGoAnalysisPriorityLane.interactiveStep.rawValue,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.isEstimatingHumanSLRank, self.archiveAnalysisGeneration == generation else { return }
                            self.humanSLRankProgress = progress
                            self.aiStudyNote = "HumanSL 棋力估算中 (\(progress.completedAnchors)/\(progress.totalAnchors) · \(progress.currentAnchorLabel))…"
                            self.context.notify(.archive)
                        }
                    }
                )
                guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }
                self.isEstimatingHumanSLRank = false
                self.humanSLRankProgress = nil
                self.currentHumanSLRankEstimate = estimate

                // Record personal history when user's nickname matches Black/White, or fallback to Black for local self-review
                var newRecords: [HumanSLRankHistoryRecord] = []
                if let b = estimate.black, (!myNick.isEmpty && sgf.blackPlayer.contains(myNick)) || (sgf.whitePlayer != myNick && estimate.white == nil) {
                    newRecords.append(HumanSLRankHistoryRecord(
                        gameKey: gameKey, color: .black,
                        estimatedRank: b.overall.estimatedRank,
                        confidenceHalfWidth: b.overall.confidenceHalfWidth,
                        openingRank: b.opening?.estimatedRank,
                        middleGameRank: b.middleGame?.estimatedRank,
                        endgameRank: b.endgame?.estimatedRank,
                        moveCount: b.overall.moveCount
                    ))
                }
                if let w = estimate.white, !myNick.isEmpty && sgf.whitePlayer.contains(myNick) {
                    newRecords.append(HumanSLRankHistoryRecord(
                        gameKey: gameKey, color: .white,
                        estimatedRank: w.overall.estimatedRank,
                        confidenceHalfWidth: w.overall.confidenceHalfWidth,
                        openingRank: w.opening?.estimatedRank,
                        middleGameRank: w.middleGame?.estimatedRank,
                        endgameRank: w.endgame?.estimatedRank,
                        moveCount: w.overall.moveCount
                    ))
                }
                if newRecords.isEmpty, let b = estimate.black {
                    newRecords.append(HumanSLRankHistoryRecord(
                        gameKey: gameKey, color: .black,
                        estimatedRank: b.overall.estimatedRank,
                        confidenceHalfWidth: b.overall.confidenceHalfWidth,
                        openingRank: b.opening?.estimatedRank,
                        middleGameRank: b.middleGame?.estimatedRank,
                        endgameRank: b.endgame?.estimatedRank,
                        moveCount: b.overall.moveCount
                    ))
                }
                self.appendHumanSLRankHistory(newRecords)

                let trendSuffix = self.humanSLRankTrend.map { " · \($0.formattedSummary)" } ?? ""
                self.aiStudyNote = estimate.summaryBannerText + trendSuffix
                self.context.showToast("HumanSL 棋力估算完成")
                self.context.notify(.archive)
            } catch is CancellationError {
                self.isEstimatingHumanSLRank = false
                self.humanSLRankProgress = nil
                self.context.notify(.archive)
            } catch {
                guard !Task.isCancelled else { return }
                self.isEstimatingHumanSLRank = false
                self.humanSLRankProgress = nil
                self.context.showToast("HumanSL 棋力估算失败：\(error.localizedDescription)", isError: true)
                self.context.notify(.archive)
            }
        }
    }

    func cancelHumanSLRankEstimation() {
        humanSLRankTask?.cancel()
        humanSLRankTask = nil
        if isEstimatingHumanSLRank {
            isEstimatingHumanSLRank = false
            humanSLRankProgress = nil
            context.notify(.archive)
        }
    }

    // MARK: - Local Tsumego Frame Analysis (Phase 4, 100% Offline)

    func clearTsumegoFrame() {
        guard activeTsumegoFrame != nil else { return }
        activeTsumegoFrame = nil
        aiStudyNote = "已退出死活框定分析模式"
        context.notify(.archive)
    }

    /// Generates a non-destructive Tsumego exterior frame around the selected region (or auto-detected local stones)
    /// and runs KataGo analysis with `allowMoves` + `ignorePreRootHistory: true`.
    func runTsumegoFramedAnalysis(koBias: TsumegoKoThreatBias? = nil) async {
        guard let sgf = activeSGF else {
            context.showToast("请先打开一局棋谱或局部死活 SGF", isError: true)
            return
        }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未检测到本地 KataGo 引擎，无法执行死活框定分析", isError: true)
            return
        }

        if let koBias { tsumegoKoBias = koBias }
        stopArchivePonder()
        let basePos = archiveLine(sgf).withMoves(archiveActiveMovesForAnalysis())
        let explicitRect = archiveAnalysisRegion.map {
            TsumegoBoardRect(minX: $0.minX, maxX: $0.maxX, minY: $0.minY, maxY: $0.maxY)
        }
        let frame = TsumegoFrameGenerator.generate(
            from: basePos,
            explicitRegion: explicitRect,
            koThreatBias: tsumegoKoBias
        )
        activeTsumegoFrame = frame
        let generation = archiveAnalysisGeneration
        let targetVisits = max(200, context.localKataGoConfig.maxVisits)

        isAnalyzingPosition = true
        aiStudyNote = "\(frame.summaryText) · 局部深算中 (\(targetVisits) visits)…"
        context.notify(.archive)

        let token = await context.kataGoEngineHub.beginInteractiveWork()
        defer {
            Task { await self.context.kataGoEngineHub.endInteractiveWork(token) }
            isAnalyzingPosition = false
            context.notify(.archive)
        }

        do {
            let res = try await context.localKataGoAnalysis.analyzePosition(
                frame.framedPosition,
                maxVisits: targetVisits,
                includeOwnershipStdev: context.showOwnershipStdev,
                priority: KataGoAnalysisPriorityLane.interactiveDeep.rawValue,
                allowMoves: [frame.localAllowFilter],
                ignorePreRootHistory: true,
                supersedeGroup: "archive.tsumego"
            )
            guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
            archiveLocalAnalysis = res
            let topHint = res.candidates.first.map {
                $0.isPass ? "首推 PASS" : "首推 \(GoBoardPoint(x: $0.x, y: $0.y).displayLabel(boardSize: sgf.boardSize))"
            } ?? ""
            aiStudyNote = "\(frame.summaryText) · \(topHint) · \(res.summaryText)"
            context.showToast("死活框定局部计算完成（\(res.visits) visits）")
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            context.showToast("死活框定分析失败：\(error.localizedDescription)", isError: true)
        }
    }

    func runArchiveKataGoJudgment() async {
        guard context.remoteAnalysisEnabled else {
            context.showToast("远端 AI 分析已关闭，请先开启「远端云分析」", isError: true)
            return
        }
        guard let sgf = activeSGF else { return }
        isAnalyzingPosition = true
        context.notify(.archive)
        defer {
            isAnalyzingPosition = false
            context.notify(.archive)
        }
        let generation = archiveAnalysisGeneration
        let (currKey, currTurn, currMove) = currentArchiveStepKeyAndMove(sgf: sgf)
        let position = archiveLine(sgf).withMoves(archiveActiveMovesForAnalysis())
        let req = position.judgementRequest(uid: context.myUID)
        do {
            let resp = try await context.sdk.ai.requestPositionalJudgement(req)
            guard !Task.isCancelled, archiveAnalysisGeneration == generation,
                  currentArchiveStepKeyIfAvailable() == currKey, archivePosition == position else { return }
            archiveJudgment = resp
            if resp.isSuccess {
                var entry = archiveMoveAnalyses[currKey] ?? MoveStepAnalysis(
                    turnNumber: currTurn,
                    boardSize: sgf.boardSize,
                    move: currMove
                )
                entry.remote = RemoteStepEvaluation(turnNumber: currTurn, response: resp)
                entry.remoteErrorNote = nil
                archiveMoveAnalyses[currKey] = entry
            }
            aiStudyNote = resp.summaryText
            if isAutoAnalyzeEnabled {
                scheduleArchiveDualStepAnalysis()
            }
        } catch {
            guard !Task.isCancelled, archiveAnalysisGeneration == generation,
                  currentArchiveStepKeyIfAvailable() == currKey else { return }
            context.showToast("KataGo 形势判断失败：\(error.localizedDescription)", isError: true)
        }
    }

    func loadJueyiWinRateCurve() async {
        guard let book = selectedChessBook else { return }
        let generation = sessionGeneration
        jueyiPollTask?.cancel()
        jueyiPollTask = nil
        isLoadingJueyi = true
        context.notify(.archive)
        defer {
            if generation == sessionGeneration {
                isLoadingJueyi = false
                context.notify(.archive)
            }
        }
        do {
            let report = try await context.sdk.ai.fetchJueyiReportResult(
                chessID: book.chessID,
                uid: context.myUID,
                token: context.myToken
            )
            guard generation == sessionGeneration, selectedChessBook?.chessID == book.chessID else { return }
            jueyiReport = report
            jueyiPoints = report.points
            if report.points.isEmpty {
                aiStudyNote = "该对局尚未生成绝艺复盘曲线"
                if context.isConnectedFGW {
                    _ = try? await context.sdk.ai.requestNewJueyiReplay(uid: context.myUID, qipuID: book.chessID)
                    guard generation == sessionGeneration, selectedChessBook?.chessID == book.chessID else { return }
                    aiStudyNote = "已提交绝艺复盘任务，正在自动轮询生成进度…"
                    startJueyiReportStatusPolling(chessID: book.chessID)
                }
            } else {
                aiStudyNote = "已加载绝艺全盘胜率曲线（共 \(report.points.count) 手）"
            }
            if jueyiHistoryItems.isEmpty {
                Task { await self.loadJueyiHistory() }
            }
        } catch {
            guard generation == sessionGeneration else { return }
            context.showToast("获取绝艺曲线失败：\(error.localizedDescription)", isError: true)
        }
    }

    func loadJueyiHistory() async {
        guard context.myUID > 0, !context.myToken.isEmpty else { return }
        let generation = sessionGeneration
        do {
            let history = try await context.sdk.ai.fetchJueyiHistory(uid: context.myUID, token: context.myToken, isReport: false, lastIndex: 0, count: 20)
            guard generation == sessionGeneration else { return }
            jueyiHistoryItems = history
            context.notify(.archive)
        } catch {
            context.appendLog("拉取绝艺历史记录失败：\(error.localizedDescription)")
        }
    }

    private func startJueyiReportStatusPolling(chessID: String) {
        jueyiPollTask?.cancel()
        jueyiPollTask = Task { [weak self] in
            for attempt in 1...12 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled, self.context.isConnectedFGW, self.selectedChessBook?.chessID == chessID else { break }
                if let st = try? await self.context.sdk.ai.fetchJueyiReportStatus(uid: self.context.myUID, chessID: chessID) {
                    guard !Task.isCancelled, self.selectedChessBook?.chessID == chessID else { break }
                    if st.status == 2 || st.status == 3 {
                        if let report = try? await self.context.sdk.ai.fetchJueyiReportResult(chessID: chessID, uid: self.context.myUID, token: self.context.myToken),
                           !Task.isCancelled, self.selectedChessBook?.chessID == chessID, !report.points.isEmpty {
                            self.jueyiReport = report
                            self.jueyiPoints = report.points
                            self.aiStudyNote = "绝艺复盘生成完成（共 \(report.points.count) 手）"
                            self.context.showToast("绝艺全盘胜率曲线已就绪")
                            self.context.notify(.archive)
                            break
                        }
                    } else if st.waitingTimeMinutes > 0 {
                        self.aiStudyNote = "绝艺复盘排队中（预计 \(st.waitingTimeMinutes) 分钟 · 第 \(attempt)/12 次轮询）"
                        self.context.notify(.archive)
                    }
                }
            }
        }
    }

    func recognizeBoardPhoto(fileURL: URL) async {
        let generation = sessionGeneration
        do {
            let data = try Data(contentsOf: fileURL)
            let resp = try await context.sdk.ai.recognizeBoardImage(
                imageData: data,
                filename: fileURL.lastPathComponent,
                uid: context.myUID,
                token: context.myToken
            )
            guard generation == sessionGeneration else { return }
            let raw = resp.qichuan ?? resp.recognition ?? ""
            if resp.isSuccess, !raw.isEmpty {
                let sgf = SGFGame.parse(raw)
                activeSGF = sgf
                activeRawSGF = raw
                selectedChessBook = nil
                seekArchiveMove(sgf.moves.count)
                aiStudyNote = "拍照识谱完成（\(fileURL.lastPathComponent)）"
                context.showToast("拍照识谱成功")
            } else {
                let code = Int32(resp.retcode ?? -1)
                context.showToast(resp.resultstr ?? "识谱失败：\(FoxRoomErrorFormatter.describe(code, domain: .posJudge))", isError: true)
            }
        } catch {
            context.showToast("拍照识谱失败：\(error.localizedDescription)", isError: true)
        }
        context.notify(.archive)
    }

    func uploadCurrentSGFToCloud() async {
        guard context.isConnectedFGW, let sgf = activeSGF else {
            context.showToast("请先登录野狐账号并打开一局棋谱", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.social.uploadRecordChessbook(
                uid: context.myUID,
                blackNick: sgf.blackPlayer.isEmpty ? "黑方" : sgf.blackPlayer,
                whiteNick: sgf.whitePlayer.isEmpty ? "白方" : sgf.whitePlayer,
                title: selectedChessBook?.title.isEmpty == false ? (selectedChessBook?.title ?? "自战棋谱") : "本地保存棋谱",
                sgfMoves: activeRawSGF
            )
            context.showToast(resp.result == 0 ? "已保存至云端棋谱" : "上传失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .chessbook))", isError: resp.result != 0)
        } catch {
            context.showToast("上传云棋谱失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Archive Per-Step Dual-Engine Analysis Helpers

    func resetArchiveAnalysisCache() {
        archiveAnalysisGeneration &+= 1
        archiveStepAnalysisTask?.cancel()
        archivePonderTask?.cancel()
        archiveStepAnalysisTask = nil
        archivePonderTask = nil
        isEvaluatingArchiveRemote = false
        isEvaluatingArchiveLocal = false
        isPonderingArchive = false
        archiveAnalysisRegion = nil
        isSelectingArchiveRegion = false
        archiveExcludedAlternativeMoves = []
        activeTsumegoFrame = nil
        importedAnalysisSourceFormat = nil
        humanSLRankTask?.cancel()
        humanSLRankTask = nil
        isEstimatingHumanSLRank = false
        humanSLRankProgress = nil
        currentHumanSLRankEstimate = nil
        archiveMoveAnalyses.removeAll()
    }

    func currentArchiveStepKeyAndMove(sgf: SGFGame) -> (key: String, turnNumber: Int, move: GoMove?) {
        if isInArchiveVariation, let baseIdx = variationBaseMoveIndex {
            let coords = variationMoves.map(\.sgfCoordinate).joined(separator: ",")
            let turn = baseIdx + variationMoves.count
            return ("var-\(baseIdx)-\(coords)", turn, variationMoves.last)
        }
        let idx = max(0, min(sgf.moves.count, currentMoveIndex))
        let move = idx > 0 ? sgf.moves[idx - 1] : nil
        return ("main-\(idx)", idx, move)
    }

    private func previousArchiveStepContext(sgf: SGFGame) -> (key: String, turnNumber: Int, move: GoMove?, moves: [GoMove])? {
        if isInArchiveVariation, let baseIdx = variationBaseMoveIndex {
            let clampedBase = max(0, min(sgf.moves.count, baseIdx))
            let basePrefix = Array(sgf.moves.prefix(clampedBase))
            if variationMoves.count <= 1 {
                let prevMove = clampedBase > 0 ? sgf.moves[clampedBase - 1] : nil
                return ("main-\(clampedBase)", clampedBase, prevMove, basePrefix)
            } else {
                let priorVar = Array(variationMoves.dropLast())
                let coords = priorVar.map(\.sgfCoordinate).joined(separator: ",")
                return ("var-\(clampedBase)-\(coords)", clampedBase + priorVar.count, priorVar.last, basePrefix + priorVar)
            }
        }
        let idx = max(0, min(sgf.moves.count, currentMoveIndex))
        guard idx > 0 else { return nil }
        let prevIdx = idx - 1
        let prevMove = prevIdx > 0 ? sgf.moves[prevIdx - 1] : nil
        return ("main-\(prevIdx)", prevIdx, prevMove, Array(sgf.moves.prefix(prevIdx)))
    }

    var displayedArchiveStepAnalysis: MoveStepAnalysis? {
        guard let sgf = activeSGF else { return nil }
        let (key, _, _) = currentArchiveStepKeyAndMove(sgf: sgf)
        return archiveMoveAnalyses[key]
    }

    var displayedPreviousArchiveStepAnalysis: MoveStepAnalysis? {
        guard let sgf = activeSGF, let prev = previousArchiveStepContext(sgf: sgf) else { return nil }
        return archiveMoveAnalyses[prev.key]
    }

    private struct ArchiveStepTarget: Sendable {
        let key: String
        let turnNumber: Int
        let move: GoMove?
        let moves: [GoMove]
        let isCurrent: Bool
        let isMainline: Bool
    }

    func scheduleArchiveDualStepAnalysis(force: Bool = false) {
        guard let sgf = activeSGF else { return }
        let (currKey, currTurn, currMove) = currentArchiveStepKeyAndMove(sgf: sgf)
        let currMoves = archiveActiveMovesForAnalysis()
        let prevCtx = previousArchiveStepContext(sgf: sgf)

        var targets: [ArchiveStepTarget] = []
        // Prioritize the currently displayed turn FIRST so candidates update immediately on step change.
        targets.append(ArchiveStepTarget(
            key: currKey,
            turnNumber: currTurn,
            move: currMove,
            moves: currMoves,
            isCurrent: true,
            isMainline: !isInArchiveVariation
        ))
        if let prev = prevCtx {
            targets.append(ArchiveStepTarget(
                key: prev.key,
                turnNumber: prev.turnNumber,
                move: prev.move,
                moves: prev.moves,
                isCurrent: false,
                isMainline: prev.key.hasPrefix("main-")
            ))
        }

        for t in targets where archiveMoveAnalyses[t.key] == nil {
            archiveMoveAnalyses[t.key] = MoveStepAnalysis(
                turnNumber: t.turnNumber,
                boardSize: sgf.boardSize,
                move: t.move
            )
        }

        archiveLocalAnalysis = archiveMoveAnalyses[currKey]?.local

        guard isAutoAnalyzeEnabled || force else {
            cancelStepAnalysis()
            return
        }

        let needAny = targets.contains { t in
            let existing = archiveMoveAnalyses[t.key]
            let missLocal = context.localAnalysisEnabled && context.localKataGoConfig.isReadyForAnalysis &&
                (existing?.local == nil || existing?.local?.isDuringSearch == true)
            let missRemote = context.remoteAnalysisEnabled && sgf.boardSize == 19 && existing?.remote == nil && existing?.remoteErrorNote == nil
            return missLocal || missRemote
        }
        guard needAny else { return }

        let generation = archiveAnalysisGeneration
        let line = archiveLine(sgf)
        let effectiveUID: Int64 = context.myUID > 0 ? context.myUID : 10001
        let frozenTargets = targets

        archiveStepAnalysisTask?.cancel()
        archiveStepAnalysisTask = Task { [weak self] in
            guard let self else { return }
            // Tiny 90ms debounce so dragging the slider smoothly coalesces intermediate frames
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }

            let localSubtask = Task { @MainActor [weak self] in
                await self?.executeArchiveLocalStepTargets(
                    frozenTargets,
                    line: line,
                    generation: generation
                )
            }
            let remoteSubtask = Task { @MainActor [weak self] in
                await self?.executeArchiveRemoteStepTargets(
                    frozenTargets,
                    line: line,
                    effectiveUID: effectiveUID,
                    generation: generation
                )
            }

            await withTaskCancellationHandler {
                await localSubtask.value
                await remoteSubtask.value
            } onCancel: {
                localSubtask.cancel()
                remoteSubtask.cancel()
            }
        }
    }

    private func executeArchiveLocalStepTargets(
        _ targets: [ArchiveStepTarget],
        line: GoAnalysisPosition,
        generation: Int
    ) async {
        guard context.localAnalysisEnabled, context.localKataGoConfig.isReadyForAnalysis else { return }
        let stepVisits = context.localKataGoConfig.autoStepMaxVisits
        let activeRegion = archiveAnalysisRegion
        let useDiskCache = context.diskAnalysisCacheEnabled
        let includeStdev = context.showOwnershipStdev
        let reportInterval = context.localKataGoConfig.streamingReportIntervalSeconds
        let config = context.localKataGoConfig

        isEvaluatingArchiveLocal = true
        context.notify(.archive)
        let interactiveToken = await context.kataGoEngineHub.beginInteractiveWork()
        defer {
            Task { await self.context.kataGoEngineHub.endInteractiveWork(interactiveToken) }
            if archiveAnalysisGeneration == generation {
                isEvaluatingArchiveLocal = false
                context.notify(.archive)
            }
        }

        for target in targets {
            guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
            if let existing = archiveMoveAnalyses[target.key]?.local, !existing.isDuringSearch { continue }

            let targetRegion: AnalysisRegionRect? = target.isCurrent ? activeRegion : nil
            let targetRegionSig = targetRegion?.signature ?? ""
            let position = line.withMoves(target.moves)
            let filters = context.makeRegionFilters(rect: targetRegion, player: position.nextPlayer, boardSize: position.boardSize)
            let cacheKey = position.cacheKey(config: config, region: targetRegionSig)

            if useDiskCache,
               let cached = await LocalKataGoAnalysisCache.shared.lookup(key: cacheKey, minVisits: stepVisits) {
                guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
                archiveMoveAnalyses[target.key]?.local = cached
                if target.isMainline {
                    var pts = jueyiPoints.filter { $0.moveNumber != target.turnNumber }
                    pts.append(JueyiWinRatePoint(
                        moveNumber: target.turnNumber,
                        blackWinRate: cached.blackWinRatePercent,
                        scoreLead: cached.blackScoreLead
                    ))
                    pts.sort { $0.moveNumber < $1.moveNumber }
                    jueyiPoints = pts
                }
                if let active = activeSGF,
                   currentArchiveStepKeyAndMove(sgf: active).key == target.key {
                    archiveLocalAnalysis = cached
                }
                context.notify(.archive)
                continue
            }

            let targetKey = target.key
            var updateHandler: (@Sendable (LocalKataGoAnalysisResult) -> Void)? = nil
            if target.isCurrent {
                updateHandler = { [weak self] partial in
                    Task { @MainActor [weak self] in
                        guard let self, self.archiveAnalysisGeneration == generation else { return }
                        if let existing = self.archiveMoveAnalyses[targetKey]?.local, !existing.isDuringSearch {
                            return
                        }
                        self.archiveMoveAnalyses[targetKey]?.local = partial
                        if let active = self.activeSGF,
                           self.currentArchiveStepKeyAndMove(sgf: active).key == targetKey {
                            self.archiveLocalAnalysis = partial
                        }
                        self.context.notify(.archive)
                    }
                }
            }

            if let res = try? await context.localKataGoAnalysis.analyzePosition(
                position, maxVisits: stepVisits,
                includeOwnershipStdev: target.isCurrent && includeStdev, detailed: target.isCurrent,
                reportDuringSearchEvery: (target.isCurrent && reportInterval > 0) ? reportInterval : nil,
                priority: target.isCurrent ? 10 : 1,
                allowMoves: filters,
                deduplicationKey: target.isCurrent ? "archive-step-\(cacheKey)-\(stepVisits)" : nil,
                supersedeGroup: target.isCurrent ? "archive.interactive" : nil,
                onUpdate: updateHandler
            ) {
                guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
                archiveMoveAnalyses[target.key]?.local = res
                if target.isMainline {
                    var pts = jueyiPoints.filter { $0.moveNumber != target.turnNumber }
                    pts.append(JueyiWinRatePoint(
                        moveNumber: target.turnNumber,
                        blackWinRate: res.blackWinRatePercent,
                        scoreLead: res.blackScoreLead
                    ))
                    pts.sort { $0.moveNumber < $1.moveNumber }
                    jueyiPoints = pts
                }
                if let active = activeSGF,
                   currentArchiveStepKeyAndMove(sgf: active).key == target.key {
                    archiveLocalAnalysis = res
                }
                if context.diskAnalysisCacheEnabled {
                    await LocalKataGoAnalysisCache.shared.store(key: cacheKey, result: res)
                }
                context.notify(.archive)
            }
        }
    }

    private func executeArchiveRemoteStepTargets(
        _ targets: [ArchiveStepTarget],
        line: GoAnalysisPosition,
        effectiveUID: Int64,
        generation: Int
    ) async {
        guard context.remoteAnalysisEnabled, line.boardSize == 19 else { return }
        isEvaluatingArchiveRemote = true
        context.notify(.archive)
        defer {
            if archiveAnalysisGeneration == generation {
                isEvaluatingArchiveRemote = false
                context.notify(.archive)
            }
        }
        for target in targets {
            guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
            if archiveMoveAnalyses[target.key]?.remote != nil { continue }
            let req = line.withMoves(target.moves).judgementRequest(uid: effectiveUID)
            if let resp = try? await context.sdk.ai.requestPositionalJudgement(req) {
                guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
                if resp.isSuccess {
                    let eval = RemoteStepEvaluation(turnNumber: target.turnNumber, response: resp)
                    archiveMoveAnalyses[target.key]?.remote = eval
                    if target.isMainline {
                        var rpts = archiveRemotePoints.filter { $0.moveNumber != target.turnNumber }
                        rpts.append(JueyiWinRatePoint(
                            moveNumber: target.turnNumber,
                            blackWinRate: eval.blackWinRatePercent,
                            scoreLead: eval.blackScoreLead
                        ))
                        rpts.sort { $0.moveNumber < $1.moveNumber }
                        archiveRemotePoints = rpts
                    }
                    if target.isCurrent, currentArchiveStepKeyIfAvailable() == target.key {
                        archiveJudgment = resp
                    }
                } else {
                    archiveMoveAnalyses[target.key]?.remoteErrorNote = "ret=\(resp.ret)"
                }
                context.notify(.archive)
            }
        }
    }
}
