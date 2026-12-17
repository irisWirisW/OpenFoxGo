import AppKit
import YehuGoKit

@MainActor
final class ArchiveStore {
    let context: AppContext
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
    var archiveRemotePoints: [JueyiWinRatePoint] = []
    var isAnalyzingPosition: Bool = false
    var isEvaluatingArchiveRemote: Bool = false
    var isEvaluatingArchiveLocal: Bool = false
    var isScanningFullGameLocalKataGo: Bool = false
    var localKataGoScanProgress: (done: Int, total: Int) = (0, 0)
    var jueyiPoints: [JueyiWinRatePoint] = []
    var jueyiReport: HttpJueyiReportResultResponse?
    var jueyiHistoryItems: [JueyiHistoryItem] = []
    var isLoadingJueyi: Bool = false
    private var jueyiPollTask: Task<Void, Never>?
    var aiStudyNote: String = ""

    // Archive Try-Variation (试下分支) & Auto-Play
    var variationBaseMoveIndex: Int?
    var variationEngine: GoBoardEngine?
    var variationMoves: [GoMove] = []
    var isInArchiveVariation: Bool { variationBaseMoveIndex != nil && !variationMoves.isEmpty }
    var isAutoPlayingArchive: Bool = false
    var autoPlayIntervalSeconds: Double = 1.0

    private var autoPlayTask: Task<Void, Never>?
    private var localScanTask: Task<Void, Never>?
    private var archiveStepAnalysisTask: Task<Void, Never>?
    private var archivePonderTask: Task<Void, Never>?
    private var archiveAnalysisGeneration: Int = 0
    private var sessionGeneration: UInt64 = 0

    init(context: AppContext) {
        self.context = context
        let loaded = context.savedCredentials
        self.autoPlayIntervalSeconds = max(0.25, min(5.0, loaded.autoPlayIntervalSeconds))
    }

    deinit {
        autoPlayTask?.cancel()
        localScanTask?.cancel()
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
        variationEngine = nil
        variationMoves = []
        jueyiPoints = []
        archiveRemotePoints = []
        jueyiReport = nil
        aiStudyNote = ""
    }

    func stopLocalTasks() {
        archivePonderTask?.cancel()
        archivePonderTask = nil
        localScanTask?.cancel()
        localScanTask = nil
        isEvaluatingArchiveLocal = false
        isPonderingArchive = false
        isScanningFullGameLocalKataGo = false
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
            scheduleArchiveDualStepAnalysis()
        } else {
            context.showToast("复盘已恢复全盘分析")
            if let key = currentArchiveStepKeyIfAvailable() {
                archiveMoveAnalyses[key]?.local = nil
            }
            scheduleArchiveDualStepAnalysis()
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
        stopArchiveAutoPlay()
        cancelLocalKataGoFullScan()
        selectedChessBook = summary
        let generation = sessionGeneration
        archiveJudgment = nil
        archiveLocalAnalysis = nil
        resetArchiveAnalysisCache()
        variationBaseMoveIndex = nil
        variationEngine = nil
        variationMoves = []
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
        variationEngine = nil
        variationMoves = []
        jueyiPoints = []
        archiveRemotePoints = []
        jueyiReport = nil
        let pb = sgf.blackPlayer.isEmpty ? "黑方" : sgf.blackPlayer
        let pw = sgf.whitePlayer.isEmpty ? "白方" : sgf.whitePlayer
        let re = sgf.result.isEmpty ? "" : " · \(sgf.result)"
        aiStudyNote = "\(sourceTitle) · \(pb) vs \(pw)\(re)（共 \(sgf.moves.count) 手）"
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
            loadCustomSGF(raw, sourceTitle: "本地棋谱 \(url.lastPathComponent)")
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

    var canStepBackward: Bool { activeSGF != nil && currentMoveIndex > 0 }
    var canStepForward: Bool { currentMoveIndex < (activeSGF?.moves.count ?? 0) }

    @discardableResult
    func navigateArchive(_ command: BoardNavigation) -> Bool {
        switch command {
        case .escape:
            if isSelectingArchiveRegion {
                toggleSelectingArchiveRegion()
            } else if isInArchiveVariation {
                resetArchiveVariation()
            } else if isAutoPlayingArchive {
                stopArchiveAutoPlay()
            } else {
                return false
            }
        case .step(let offset):
            guard offset != 0, offset < 0 ? canStepBackward : canStepForward else { return false }
            seekArchiveMove(currentMoveIndex + offset, playSound: offset == 1)
        case .start:
            guard canStepBackward else { return false }
            seekArchiveMove(0)
        case .end:
            guard canStepForward, let sgf = activeSGF else { return false }
            seekArchiveMove(sgf.moves.count)
        case .togglePlayback:
            guard activeSGF?.moves.isEmpty == false else { return false }
            toggleArchiveAutoPlay()
        }
        return true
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
        variationBaseMoveIndex = nil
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
        archiveLocalAnalysis = archiveMoveAnalyses["main-\(clamped)"]?.local
        if context.autoAnalyzeEveryMove {
            scheduleArchiveDualStepAnalysis()
        }
        context.notify(.archive)
    }

    // MARK: - Archive Try-Variation (试下变化) & Auto-Play

    var archiveNextColor: GoStoneColor? {
        variationMoves.last?.color.opposite ?? activeSGF?.nextColor(after: currentMoveIndex)
    }

    func playArchiveVariationIntersection(x: Int, y: Int) {
        guard let sgf = activeSGF, let nextColor = archiveNextColor else { return }
        let baseIdx = variationBaseMoveIndex ?? currentMoveIndex
        var eng = variationEngine ?? GoBoardEngine.replay(
            boardSize: sgf.boardSize,
            setupBlack: sgf.setupBlack,
            setupWhite: sgf.setupWhite,
            moves: sgf.moves,
            upTo: baseIdx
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
        aiStudyNote = "试下分支（自第 \(baseIdx) 手起 · 变化第 \(variationMoves.count) 手）— 点击「回到主线」恢复原谱"
        if context.autoAnalyzeEveryMove {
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
        if context.autoAnalyzeEveryMove {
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
        if isInArchiveVariation, let baseIdx = variationBaseMoveIndex {
            let prefix = Array(sgf.moves.prefix(max(0, min(sgf.moves.count, baseIdx))))
            return prefix + variationMoves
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
            context.showToast("未检测到本地 KataGo 引擎，请在诊断台配置可执行文件与权重", isError: true)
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
        defer {
            isAnalyzingPosition = false
            context.notify(.archive)
        }
        do {
            let res = try await context.localKataGoAnalysis.analyzePosition(
                position, maxVisits: targetVisits, includeOwnershipStdev: includeStdev,
                reportDuringSearchEvery: reportInterval > 0 ? reportInterval : nil,
                priority: 10,
                allowMoves: filters,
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
            if context.autoAnalyzeEveryMove && context.localAnalysisEnabled {
                scheduleArchiveDualStepAnalysis()
            }
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            context.showToast("本地 KataGo 分析失败：\(error.localizedDescription)", isError: true)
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
        let scanVisits = context.localKataGoConfig.fullScanMaxVisits
        let generation = archiveAnalysisGeneration
        let useDiskCache = context.diskAnalysisCacheEnabled
        let config = context.localKataGoConfig

        isScanningFullGameLocalKataGo = true
        localKataGoScanProgress = (0, turns.count)
        jueyiPoints = []
        aiStudyNote = "本地 KataGo 全盘扫描中 (0/\(turns.count) · 每点 \(scanVisits) visits · \(line.rules.rawValue))…"
        context.notify(.archive)

        localScanTask?.cancel()
        localScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                // First reuse any disk-cached turns so re-scanning a previously reviewed SGF is instant
                var missingTurns: [Int] = []
                if useDiskCache {
                    for t in turns {
                        let key = line.prefix(t).cacheKey(config: config)
                        if let cached = await LocalKataGoAnalysisCache.shared.lookup(key: key, minVisits: scanVisits) {
                            guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }
                            let stepKey = "main-\(t)"
                            var entry = self.archiveMoveAnalyses[stepKey] ?? MoveStepAnalysis(
                                turnNumber: t,
                                boardSize: sgf.boardSize,
                                move: t > 0 ? sgf.moves[t - 1] : nil
                            )
                            if (entry.local?.visits ?? 0) < cached.visits {
                                entry.local = cached
                                entry.localErrorNote = nil
                                self.archiveMoveAnalyses[stepKey] = entry
                            }
                            self.jueyiPoints.append(JueyiWinRatePoint(
                                moveNumber: t,
                                blackWinRate: cached.blackWinRatePercent,
                                scoreLead: cached.blackScoreLead
                            ))
                        } else {
                            missingTurns.append(t)
                        }
                    }
                    if !self.jueyiPoints.isEmpty {
                        self.jueyiPoints.sort { $0.moveNumber < $1.moveNumber }
                        self.localKataGoScanProgress = (self.jueyiPoints.count, turns.count)
                        if let cur = self.archiveMoveAnalyses["main-\(self.currentMoveIndex)"]?.local {
                            self.archiveLocalAnalysis = cur
                        }
                        self.context.notify(.archive)
                    }
                } else {
                    missingTurns = turns
                }

                if !missingTurns.isEmpty {
                    let results = try await self.context.localKataGoAnalysis.analyzeGameTurns(
                        boardSize: sgf.boardSize,
                        setupBlack: sgf.setupBlack,
                        setupWhite: sgf.setupWhite,
                        moves: sgf.moves,
                        initialPlayer: line.initialPlayer,
                        turns: missingTurns,
                        komi: line.komi,
                        maxVisits: scanVisits,
                        rules: line.rules.rawValue,
                        priority: -5,
                        onTurn: { [weak self] turnRes in
                            Task { @MainActor [weak self] in
                                guard let self, self.isScanningFullGameLocalKataGo, self.archiveAnalysisGeneration == generation else { return }
                                let t = turnRes.turnNumber
                                let stepKey = "main-\(t)"
                                var entry = self.archiveMoveAnalyses[stepKey] ?? MoveStepAnalysis(
                                    turnNumber: t,
                                    boardSize: sgf.boardSize,
                                    move: (t > 0 && t <= sgf.moves.count) ? sgf.moves[t - 1] : nil
                                )
                                if (entry.local?.visits ?? 0) <= turnRes.visits {
                                    entry.local = turnRes
                                    entry.localErrorNote = nil
                                    self.archiveMoveAnalyses[stepKey] = entry
                                }
                                if !self.isInArchiveVariation && self.currentMoveIndex == t {
                                    self.archiveLocalAnalysis = turnRes
                                }

                                var pts = self.jueyiPoints.filter { $0.moveNumber != t }
                                pts.append(JueyiWinRatePoint(
                                    moveNumber: t,
                                    blackWinRate: turnRes.blackWinRatePercent,
                                    scoreLead: turnRes.blackScoreLead
                                ))
                                pts.sort { $0.moveNumber < $1.moveNumber }
                                self.jueyiPoints = pts
                                let done = pts.count
                                let total = self.localKataGoScanProgress.total
                                self.localKataGoScanProgress = (done, total)
                                self.aiStudyNote = String(
                                    format: "本地 KataGo 全盘扫描中 (%d/%d) · 第 %d 手黑胜率 %.1f%%",
                                    done, total, t, turnRes.blackWinRatePercent
                                )
                                self.context.notify(.archive)
                            }
                            if useDiskCache {
                                let t = turnRes.turnNumber
                                let key = line.prefix(t).cacheKey(config: config)
                                Task { await LocalKataGoAnalysisCache.shared.store(key: key, result: turnRes) }
                            }
                        }
                    )
                    guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }
                    for turnRes in results {
                        let t = turnRes.turnNumber
                        let stepKey = "main-\(t)"
                        var entry = self.archiveMoveAnalyses[stepKey] ?? MoveStepAnalysis(
                            turnNumber: t,
                            boardSize: sgf.boardSize,
                            move: (t > 0 && t <= sgf.moves.count) ? sgf.moves[t - 1] : nil
                        )
                        if (entry.local?.visits ?? 0) <= turnRes.visits {
                            entry.local = turnRes
                            entry.localErrorNote = nil
                            self.archiveMoveAnalyses[stepKey] = entry
                        }
                    }
                }

                guard !Task.isCancelled, self.archiveAnalysisGeneration == generation else { return }
                self.isScanningFullGameLocalKataGo = false
                if let summary = self.archiveReviewSummary {
                    self.aiStudyNote = String(
                        format: "全盘复盘完成（共 %d 节点）· 黑吻合度 %.1f%% / 白吻合度 %.1f%% · 发现 %d 处问题手",
                        self.jueyiPoints.count,
                        summary.blackStats.accuracyPercent,
                        summary.whiteStats.accuracyPercent,
                        summary.topBlunders.count
                    )
                } else {
                    self.aiStudyNote = "本地 KataGo 全盘胜率曲线生成完毕（共采样 \(self.jueyiPoints.count) 个节点，拖动曲线可跳转手数）"
                }
                context.sound?.playTurnChime()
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
            Task { await context.localKataGoAnalysis.terminateAllQueries() }
            context.notify(.archive)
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
            scheduleArchiveDualStepAnalysis()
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
                context.showToast(resp.resultstr ?? "识谱返回结果为空 (code=\(resp.retcode ?? -1))", isError: true)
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
            context.showToast(resp.result == 0 ? "已保存至云端棋谱" : "上传失败 (code=\(resp.result))", isError: resp.result != 0)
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

    func scheduleArchiveDualStepAnalysis() {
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

        let needAny = targets.contains { t in
            let existing = archiveMoveAnalyses[t.key]
            let missLocal = context.localAnalysisEnabled && context.localKataGoConfig.isReadyForAnalysis && existing?.local == nil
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
        defer {
            if archiveAnalysisGeneration == generation {
                isEvaluatingArchiveLocal = false
                context.notify(.archive)
            }
        }

        for target in targets {
            guard !Task.isCancelled, archiveAnalysisGeneration == generation else { return }
            if archiveMoveAnalyses[target.key]?.local != nil { continue }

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
