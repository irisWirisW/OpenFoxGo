import Foundation
import YehuGoKit

/// Lifecycle status of one SGF job in `BackgroundReviewQueueStore`.
enum BackgroundReviewItemStatus: String, Codable, Equatable, Sendable {
    case pending
    case running
    case completed
    case failed
}

/// Persistent resumable background full-game KataGo review job.
struct BackgroundReviewQueueItem: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var rawSGF: String
    var annotatedSGF: String?
    var status: BackgroundReviewItemStatus
    var doneTurns: Int
    var totalTurns: Int
    var stageLabel: String
    var blunderCount: Int
    var blackAccuracyPercent: Double?
    var whiteAccuracyPercent: Double?
    var errorMessage: String?
    let addedAt: Date
    var completedAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        rawSGF: String,
        annotatedSGF: String? = nil,
        status: BackgroundReviewItemStatus = .pending,
        doneTurns: Int = 0,
        totalTurns: Int = 0,
        stageLabel: String = "排队中",
        blunderCount: Int = 0,
        blackAccuracyPercent: Double? = nil,
        whiteAccuracyPercent: Double? = nil,
        errorMessage: String? = nil,
        addedAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.rawSGF = rawSGF
        self.annotatedSGF = annotatedSGF
        self.status = status
        self.doneTurns = doneTurns
        self.totalTurns = totalTurns
        self.stageLabel = stageLabel
        self.blunderCount = blunderCount
        self.blackAccuracyPercent = blackAccuracyPercent
        self.whiteAccuracyPercent = whiteAccuracyPercent
        self.errorMessage = errorMessage
        self.addedAt = addedAt
        self.completedAt = completedAt
    }

    var progressSummary: String {
        switch status {
        case .pending:
            return "排队待扫"
        case .running:
            return totalTurns > 0 ? "\(stageLabel) \(doneTurns)/\(totalTurns)" : stageLabel
        case .completed:
            if let b = blackAccuracyPercent, let w = whiteAccuracyPercent {
                return String(format: "完成 · 精准度 黑%.0f%%/白%.0f%% · 恶手%d", b, w, blunderCount)
            }
            return "完成 · 恶手\(blunderCount)"
        case .failed:
            return "失败：\(errorMessage ?? "未知错误")"
        }
    }
}

/// Persistent, resumable background SGF review queue backed by `KataGoEngineHub`'s two-stage scanner.
///
/// - Yields GPU automatically when the user performs interactive board clicks or pondering
///   (`KataGoEngineHub.waitUntilGPUAvailableForBackground()`).
/// - Does NOT force-pause during live online gameplay; only pauses when the user explicitly toggles pause.
/// - Isolated per logged-in account UID on disk.
@MainActor
final class BackgroundReviewQueueStore {
    private let context: AppContext
    private let storageDirectoryURL: URL

    private(set) var items: [BackgroundReviewQueueItem] = []
    private(set) var isPaused: Bool = false
    private(set) var isProcessing: Bool = false
    private var workerTask: Task<Void, Never>?

    /// Invoked whenever a queued game completes full-game analysis (used by `AppStore` to auto-extract FSRS mistake cards).
    var onGameReviewed: ((_ sgf: SGFGame, _ gameKey: String, _ title: String, _ position: GoAnalysisPosition, _ analyses: [Int: MoveStepAnalysis]) -> Void)?

    init(context: AppContext, storageDirectoryURL: URL? = nil) {
        self.context = context
        if let storageDirectoryURL {
            self.storageDirectoryURL = storageDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectoryURL = appSupport
                .appendingPathComponent("OpenFoxGo", isDirectory: true)
                .appendingPathComponent("ReviewQueues", isDirectory: true)
        }
        reloadForCurrentAccount(autoStart: false)
    }

    deinit {
        workerTask?.cancel()
    }

    // MARK: - Account-Scoped Persistence

    private var storageFileURL: URL {
        let uid = context.myUID
        let scope = uid > 0 ? "uid_\(uid)" : "guest"
        return storageDirectoryURL.appendingPathComponent("\(scope).json")
    }

    func reloadForCurrentAccount(autoStart: Bool = true) {
        stopTasks()
        guard let data = try? Data(contentsOf: storageFileURL),
              var decoded = try? JSONDecoder().decode([BackgroundReviewQueueItem].self, from: data) else {
            items = []
            context.notify(.archive)
            return
        }
        // Any previously running job interrupted by app quit returns to `.pending` for seamless resume.
        for idx in decoded.indices where decoded[idx].status == .running {
            decoded[idx].status = .pending
            decoded[idx].stageLabel = "待续扫"
        }
        items = decoded
        context.notify(.archive)
        if autoStart && !isPaused && pendingCount > 0 && context.localKataGoConfig.isReadyForAnalysis {
            startWorkerIfNeeded()
        }
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: storageFileURL, options: .atomic)
        } catch {
            context.appendLog("保存后台复盘队列失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Metrics

    var pendingCount: Int { items.filter { $0.status == .pending }.count }
    var runningItem: BackgroundReviewQueueItem? { items.first(where: { $0.status == .running }) }
    var completedCount: Int { items.filter { $0.status == .completed }.count }
    var activeCount: Int { items.filter { $0.status == .pending || $0.status == .running }.count }

    var toolbarButtonTitle: String {
        if let running = runningItem {
            let pct = running.totalTurns > 0 ? "\(running.doneTurns)/\(running.totalTurns)" : "…"
            return isPaused ? "队列暂停(\(activeCount))" : "后台复盘 \(pct)"
        }
        if activeCount > 0 {
            return isPaused ? "队列暂停(\(activeCount))" : "后台队列(\(activeCount))"
        }
        return completedCount > 0 ? "后台队列(\(completedCount)完)" : "后台队列"
    }

    // MARK: - Queue Operations

    @discardableResult
    func enqueue(rawSGF: String, title: String) -> BackgroundReviewQueueItem? {
        let trimmed = rawSGF.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedSGF = trimmed.isEmpty ? nil : SGFGame.parse(trimmed)
        guard let sgf = parsedSGF, !sgf.moves.isEmpty else {
            context.showToast("无法加入队列：SGF 无有效着法", isError: true)
            return nil
        }
        let resolvedTitle: String = {
            if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            let pb = sgf.blackPlayer.isEmpty ? "黑方" : sgf.blackPlayer
            let pw = sgf.whitePlayer.isEmpty ? "白方" : sgf.whitePlayer
            return "\(pb) vs \(pw) (\(sgf.moves.count)手)"
        }()
        let item = BackgroundReviewQueueItem(
            title: resolvedTitle,
            rawSGF: trimmed,
            totalTurns: sgf.moves.count
        )
        items.append(item)
        if items.count > 60 {
            // Trim oldest completed items first to keep disk storage bounded
            if let oldIdx = items.firstIndex(where: { $0.status == .completed || $0.status == .failed }) {
                items.remove(at: oldIdx)
            }
        }
        persist()
        context.showToast("已加入后台复盘队列：\(resolvedTitle)")
        context.notify(.archive)
        if !isPaused {
            startWorkerIfNeeded()
        }
        return item
    }

    /// Recursively discovers all `.sgf` files from a mix of individual file URLs and directories.
    static func discoverSGFFiles(in urls: [URL]) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in enumerator {
                        guard fileURL.pathExtension.lowercased() == "sgf" else { continue }
                        let key = fileURL.standardizedFileURL.path
                        if seen.insert(key).inserted {
                            found.append(fileURL)
                        }
                    }
                }
            } else {
                let key = url.standardizedFileURL.path
                if seen.insert(key).inserted {
                    found.append(url)
                }
            }
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Reads an SGF file with UTF-8 → GB18030 → ISO-Latin-1 encoding fallback.
    static func decodeSGFText(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: gb18030)
            ?? String(data: data, encoding: .isoLatin1)
    }

    @discardableResult
    func enqueueFiles(_ urls: [URL]) -> Int {
        let sgfURLs = Self.discoverSGFFiles(in: urls)
        var added = 0
        for url in sgfURLs {
            guard let text = Self.decodeSGFText(from: url) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            if enqueue(rawSGF: text, title: name) != nil {
                added += 1
            }
        }
        if added > 1 {
            context.showToast("已批量加入 \(added) 局 SGF 至后台复盘队列")
        } else if added == 0 && !urls.isEmpty {
            context.showToast("所选路径中未找到有效 SGF 棋谱", isError: true)
        }
        return added
    }

    func togglePaused() {
        isPaused.toggle()
        if isPaused {
            workerTask?.cancel()
            workerTask = nil
            isProcessing = false
            for idx in items.indices where items[idx].status == .running {
                items[idx].status = .pending
                items[idx].stageLabel = "已暂停"
            }
            persist()
            context.showToast("后台复盘队列已暂停")
        } else {
            context.showToast("后台复盘队列已恢复")
            startWorkerIfNeeded()
        }
        context.notify(.archive)
    }

    func retryFailed() {
        var changed = false
        for idx in items.indices where items[idx].status == .failed {
            items[idx].status = .pending
            items[idx].errorMessage = nil
            items[idx].stageLabel = "重试排队"
            changed = true
        }
        if changed {
            persist()
            context.notify(.archive)
            if !isPaused { startWorkerIfNeeded() }
        }
    }

    func removeItem(id: UUID) {
        if runningItem?.id == id {
            workerTask?.cancel()
            workerTask = nil
            isProcessing = false
        }
        items.removeAll { $0.id == id }
        persist()
        context.notify(.archive)
        if !isPaused && pendingCount > 0 {
            startWorkerIfNeeded()
        }
    }

    func clearCompleted() {
        items.removeAll { $0.status == .completed || $0.status == .failed }
        persist()
        context.notify(.archive)
    }

    func stopTasks() {
        workerTask?.cancel()
        workerTask = nil
        isProcessing = false
    }

    // MARK: - Sequential Background Worker

    func startWorkerIfNeeded() {
        guard !isPaused, !isProcessing, pendingCount > 0 else { return }
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("未配置本地 KataGo 引擎，队列暂待机")
            return
        }

        isProcessing = true
        workerTask?.cancel()
        workerTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !self.isPaused {
                guard let nextIdx = self.items.firstIndex(where: { $0.status == .pending }) else {
                    break
                }
                let itemID = self.items[nextIdx].id
                await self.processItem(id: itemID)
            }
            self.isProcessing = false
            self.context.notify(.archive)
        }
    }

    private func processItem(id: UUID) async {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let rawSGF = items[idx].rawSGF
        let title = items[idx].title

        let sgf = SGFGame.parse(rawSGF)
        guard !sgf.moves.isEmpty else {
            items[idx].status = .failed
            items[idx].errorMessage = "SGF 解析失败"
            persist()
            context.notify(.archive)
            return
        }

        let cfg = context.localKataGoConfig
        let position = GoAnalysisPosition(sgf: sgf, fallbackRules: cfg.ruleSet)
        let turns = cfg.fullScanStrideMode.sampleTurns(totalMoves: sgf.moves.count)
        let enableTwoStage = cfg.enableTwoStageFullScan
        let coarseVisits = enableTwoStage
            ? min(cfg.quickScanCoarseVisits, cfg.fullScanMaxVisits)
            : cfg.fullScanMaxVisits
        let deepVisits = enableTwoStage
            ? max(cfg.fullScanMaxVisits, cfg.maxVisits / 2)
            : cfg.fullScanMaxVisits

        items[idx].status = .running
        items[idx].doneTurns = 0
        items[idx].totalTurns = turns.count
        items[idx].stageLabel = "粗扫"
        persist()
        context.notify(.archive)

        do {
            let scanResult = try await context.kataGoEngineHub.runTwoStageFullScan(
                line: position,
                turns: turns,
                coarseVisits: coarseVisits,
                deepVisits: deepVisits,
                enableTwoStage: enableTwoStage,
                blunderScoreThreshold: cfg.twoStageBlunderThresholdPoints,
                maxDeepRevisitTurns: cfg.twoStageDeepRevisitMaxCount,
                useDiskCache: context.diskAnalysisCacheEnabled,
                onTurn: { [weak self] _, progress in
                    Task { @MainActor [weak self] in
                        guard let self, let curIdx = self.items.firstIndex(where: { $0.id == id }) else { return }
                        self.items[curIdx].doneTurns = progress.stageCompleted
                        self.items[curIdx].totalTurns = progress.stageTotal
                        switch progress.stage {
                        case .coarseSweep:
                            self.items[curIdx].stageLabel = "粗扫"
                        case .deepRevisit:
                            self.items[curIdx].stageLabel = "精算"
                        @unknown default:
                            self.items[curIdx].stageLabel = "分析"
                        }
                        self.context.notify(.archive)
                    }
                }
            )
            guard !Task.isCancelled else { return }

            var mainlineAnalyses: [Int: MoveStepAnalysis] = [:]
            for (turn, res) in scanResult.resultsByTurn {
                let move = (turn > 0 && turn <= sgf.moves.count) ? sgf.moves[turn - 1] : nil
                mainlineAnalyses[turn] = MoveStepAnalysis(
                    turnNumber: turn,
                    boardSize: sgf.boardSize,
                    move: move,
                    local: res
                )
            }

            let summary = GameReviewSummary.build(from: mainlineAnalyses, boardSize: sgf.boardSize, preferLocal: true)
            let annotated = sgf.serializeAnnotated(
                analyses: mainlineAnalyses,
                summary: summary.evaluatedTurnCount > 0 ? summary : nil,
                includeVariations: true,
                preferLocal: true,
                embedAnalysisData: true
            )

            if let curIdx = items.firstIndex(where: { $0.id == id }) {
                items[curIdx].status = .completed
                items[curIdx].annotatedSGF = annotated
                items[curIdx].doneTurns = turns.count
                items[curIdx].totalTurns = turns.count
                items[curIdx].stageLabel = "完成"
                items[curIdx].blunderCount = summary.blackStats.blunderCount + summary.whiteStats.blunderCount
                items[curIdx].blackAccuracyPercent = summary.blackStats.complexityWeightedAccuracyPercent
                items[curIdx].whiteAccuracyPercent = summary.whiteStats.complexityWeightedAccuracyPercent
                items[curIdx].completedAt = Date()
                persist()
            }

            onGameReviewed?(sgf, "queue-\(id.uuidString)", title, position, mainlineAnalyses)
            context.showToast("后台复盘完成：\(title)")
            context.notify(.archive)
        } catch is CancellationError {
            if let curIdx = items.firstIndex(where: { $0.id == id }), items[curIdx].status == .running {
                items[curIdx].status = .pending
                items[curIdx].stageLabel = "已暂停"
                persist()
            }
        } catch {
            if let curIdx = items.firstIndex(where: { $0.id == id }) {
                items[curIdx].status = .failed
                items[curIdx].errorMessage = error.localizedDescription
                persist()
            }
            context.notify(.archive)
        }
    }
}
