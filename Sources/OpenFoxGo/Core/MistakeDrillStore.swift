import Foundation
import YehuGoKit

/// Local-only FSRS-5 personal mistake drill store.
///
/// Strictly offline: extracts blunder positions solely from the user's own reviewed SGF records
/// and isolates persisted decks per logged-in account UID.
@MainActor
final class MistakeDrillStore {
    private let context: AppContext
    private let storageDirectoryURL: URL

    private(set) var cards: [MistakeDrillCard] = []
    private(set) var isDrillModeActive: Bool = false
    private(set) var activeCard: MistakeDrillCard?
    private(set) var activeBoard: [[GoStoneColor?]] = Array(repeating: Array<GoStoneColor?>(repeating: nil, count: 19), count: 19)
    private(set) var activeLastMove: (x: Int, y: Int)?
    private(set) var lastAttemptPoint: GoBoardPoint?
    private(set) var lastAttemptOutcome: MistakeDrillAttemptOutcome?
    private(set) var showingSolution: Bool = false

    init(context: AppContext, storageDirectoryURL: URL? = nil) {
        self.context = context
        if let storageDirectoryURL {
            self.storageDirectoryURL = storageDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.storageDirectoryURL = appSupport
                .appendingPathComponent("OpenFoxGo", isDirectory: true)
                .appendingPathComponent("MistakeDrills", isDirectory: true)
        }
        reloadForCurrentAccount()
    }

    // MARK: - Account-Scoped Persistence

    private var storageFileURL: URL {
        let uid = context.myUID
        let scope = uid > 0 ? "uid_\(uid)" : "guest"
        return storageDirectoryURL.appendingPathComponent("\(scope).json")
    }

    func reloadForCurrentAccount() {
        exitDrillMode(notify: false)
        guard let data = try? Data(contentsOf: storageFileURL),
              let decoded = try? JSONDecoder().decode([MistakeDrillCard].self, from: data) else {
            cards = []
            context.notify(.archive)
            return
        }
        cards = decoded
        context.notify(.archive)
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cards)
            try data.write(to: storageFileURL, options: .atomic)
        } catch {
            context.appendLog("保存错题库失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Metrics

    func dueCards(at date: Date = Date()) -> [MistakeDrillCard] {
        cards
            .filter { $0.fsrs.isDue(at: date) }
            .sorted { lhs, rhs in
                if lhs.fsrs.dueDate != rhs.fsrs.dueDate {
                    return lhs.fsrs.dueDate < rhs.fsrs.dueDate
                }
                return lhs.scoreLossPoints > rhs.scoreLossPoints
            }
    }

    var dueCount: Int { dueCards().count }
    var totalCount: Int { cards.count }
    var masteredCount: Int { cards.filter(\.fsrs.isMastered).count }

    var summaryBadgeText: String {
        guard !cards.isEmpty else { return "错题训练" }
        let due = dueCount
        return due > 0 ? "错题训练(\(due)待练)" : "错题训练(\(cards.count)题)"
    }

    // MARK: - Card Import

    @discardableResult
    func importCards(_ newCards: [MistakeDrillCard], notify: Bool = true) -> Int {
        guard !newCards.isEmpty else { return 0 }
        var existingByID = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        var added = 0
        for card in newCards {
            if existingByID[card.id] == nil {
                existingByID[card.id] = card
                added += 1
            }
        }
        if added > 0 {
            cards = Array(existingByID.values).sorted { $0.createdAt > $1.createdAt }
            if cards.count > 500 {
                cards = Array(cards.prefix(500))
            }
            persist()
            if notify {
                context.notify(.archive)
            }
        }
        return added
    }

    @discardableResult
    func importFromReview(
        sgf: SGFGame,
        gameKey: String,
        gameTitle: String,
        position: GoAnalysisPosition,
        mainlineAnalyses: [Int: MoveStepAnalysis],
        targetColor: GoStoneColor? = nil
    ) -> Int {
        let extracted = MistakeDrillCard.extractFromReview(
            sgf: sgf,
            gameKey: gameKey,
            gameTitle: gameTitle,
            position: position,
            mainlineAnalyses: mainlineAnalyses,
            targetColor: targetColor
        )
        return importCards(extracted)
    }

    func deleteCard(id: String) {
        cards.removeAll { $0.id == id }
        persist()
        if activeCard?.id == id {
            loadNextDueCard()
        } else {
            context.notify(.archive)
        }
    }

    // MARK: - Interactive Drill Session

    func toggleDrillMode() {
        if isDrillModeActive {
            exitDrillMode()
        } else {
            enterDrillMode()
        }
    }

    func enterDrillMode() {
        guard !cards.isEmpty else {
            context.showToast("错题库为空：完成本地全盘复盘扫描或后台队列分析后会自动收录错题")
            return
        }
        isDrillModeActive = true
        loadNextDueCard()
    }

    func exitDrillMode(notify: Bool = true) {
        isDrillModeActive = false
        activeCard = nil
        lastAttemptPoint = nil
        lastAttemptOutcome = nil
        showingSolution = false
        if notify {
            context.notify(.archive)
        }
    }

    func loadNextDueCard(now: Date = Date()) {
        let next = dueCards(at: now).first ?? cards.sorted { $0.fsrs.dueDate < $1.fsrs.dueDate }.first
        guard let next else {
            activeCard = nil
            isDrillModeActive = false
            context.notify(.archive)
            return
        }
        activeCard = next
        let eng = next.replayBoardEngine()
        activeBoard = eng.grid
        if let last = next.prefixMoves.last, let lx = last.x, let ly = last.y {
            activeLastMove = (lx, ly)
        } else {
            activeLastMove = nil
        }
        lastAttemptPoint = nil
        lastAttemptOutcome = nil
        showingSolution = false
        context.notify(.archive)
    }

    func submitAttempt(x: Int, y: Int) {
        guard isDrillModeActive, let card = activeCard else { return }
        guard y >= 0, y < card.boardSize, x >= 0, x < card.boardSize else { return }
        guard activeBoard[y][x] == nil else { return }

        let pt = GoBoardPoint(x: x, y: y)
        let outcome = card.evaluateAttempt(at: pt)
        lastAttemptPoint = pt
        lastAttemptOutcome = outcome
        if outcome.isSolved {
            showingSolution = true
            context.sound?.playStonePlace()
        } else {
            context.sound?.playTurnChime()
        }
        context.notify(.archive)
    }

    func revealSolution() {
        guard isDrillModeActive, activeCard != nil else { return }
        showingSolution = true
        context.notify(.archive)
    }

    func rateActiveCard(_ rating: FSRSRating, now: Date = Date()) {
        guard let card = activeCard else { return }
        let scheduled = FSRSScheduler.review(card: card.fsrs, rating: rating, now: now)
        if let idx = cards.firstIndex(where: { $0.id == card.id }) {
            cards[idx].fsrs = scheduled.nextState
            persist()
        }
        context.showToast("已记录「\(rating.shortName)」· 下次复习：\(scheduled.formattedIntervalText)")
        loadNextDueCard(now: now)
    }

    /// Synthesizes candidate badges for `GoBoardCanvasView` when showing the solution to the active mistake card.
    var solutionOverlayCandidates: [AICandidateMove] {
        guard isDrillModeActive, showingSolution, let card = activeCard else { return [] }
        return card.bestMoves.enumerated().map { idx, pt in
            AICandidateMove(
                x: pt.x,
                y: pt.y,
                winRatePercent: idx == 0 ? 55.0 : 52.0,
                scoreLead: 0.0,
                visits: idx == 0 ? 200 : 80,
                rank: idx,
                pv: idx == 0 ? card.bestMovePV : []
            )
        }
    }
}
