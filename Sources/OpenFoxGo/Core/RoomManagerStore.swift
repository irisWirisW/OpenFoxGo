import AppKit
import Combine
import Foundation
import YehuGoKit

/// Top-level navigation target for OpenFoxGo's unified Go Hall + Room tab architecture.
enum ActiveNavigationTarget: Equatable, Hashable {
    case lobby
    case room(UUID)
}

/// Visual accent category for a room tab.
enum RoomAccentStyle: Equatable {
    case liveMatch
    case spectate
    case localPlay
    case review
}

/// Unified Room abstraction ("万物皆房间"):
/// - `.liveMatch`: Online active player game room
/// - `.spectate`: Online broadcast spectate room
/// - `.localPlay`: Human-vs-KataGo (`人机对弈`) or local sandbox (`自由摆棋`) room
/// - `.review`: SGF replay & AI review room (`查看棋谱`)
enum RoomKind: Equatable {
    case liveMatch(GameRoomKey)
    case spectate(LiveRoomBrief)
    case localPlay
    case review

    var isOnlineRoom: Bool {
        switch self {
        case .liveMatch, .spectate:
            return true
        case .localPlay, .review:
            return false
        }
    }

    var accentStyle: RoomAccentStyle {
        switch self {
        case .liveMatch: return .liveMatch
        case .spectate: return .spectate
        case .localPlay: return .localPlay
        case .review: return .review
        }
    }

    var symbolName: String {
        switch self {
        case .liveMatch: return "bolt.shield.fill"
        case .spectate: return "eye.fill"
        case .localPlay: return "cpu"
        case .review: return "book.pages.fill"
        }
    }
}

/// Tab descriptor rendered in the top `RoomTabBarView`.
struct RoomTabItem: Identifiable, Equatable {
    let id: UUID
    var kind: RoomKind
    var title: String
    var subtitle: String
    var badgeText: String?
    var isClosable: Bool
}

/// Per-tab snapshot for SGF Review Rooms so multiple `.review` tabs can coexist independently.
struct ReviewRoomSnapshot {
    var rawSGF: String
    var sourceTitle: String
    var selectedChessBook: ChessBookSummary?
    var currentMoveIndex: Int
    var variationBaseMoveIndex: Int?
    var variationMoves: [GoMove]
    var moveAnalyses: [String: MoveStepAnalysis]
    var jueyiPoints: [JueyiWinRatePoint]
    var archiveRemotePoints: [JueyiWinRatePoint]
    var jueyiReport: HttpJueyiReportResultResponse?
    var rankEstimate: HumanSLGameRankEstimate?
    var tsumegoFrame: TsumegoFrameResult?
    var tsumegoKoBias: TsumegoKoThreatBias
    var excludedAlternativeMoves: [GoBoardPoint]
    var analysisRegion: AnalysisRegionRect?
    var importedAnalysisSourceFormat: SGFAnalysisCodec.EmbeddedSourceFormat?
    var aiStudyNote: String
}

@MainActor
final class RoomManagerStore {
    unowned let context: AppContext
    private weak var play: PlayStore?
    private weak var spectate: SpectateStore?
    private weak var archive: ArchiveStore?

    private(set) var activeTarget: ActiveNavigationTarget = .lobby
    private(set) var openRooms: [RoomTabItem] = []
    private(set) var activeReviewRoomID: UUID?
    private var reviewSnapshots: [UUID: ReviewRoomSnapshot] = [:]
    private var isRestoringReviewSnapshot: Bool = false
    private var cancellable: AnyCancellable?

    var activeRoom: RoomTabItem? {
        guard case .room(let id) = activeTarget else { return nil }
        return openRooms.first(where: { $0.id == id })
    }

    init(
        context: AppContext,
        play: PlayStore,
        spectate: SpectateStore,
        archive: ArchiveStore
    ) {
        self.context = context
        self.play = play
        self.spectate = spectate
        self.archive = archive

        self.cancellable = context.didChange
            .filter { $0 == .liveGame || $0 == .archive || $0 == .chat }
            .sink { [weak self] domain in
                guard let self else { return }
                if domain == .liveGame || domain == .chat {
                    self.syncPlayAndSpectateTabs()
                } else if domain == .archive {
                    self.syncActiveReviewTabMetadata()
                }
            }
    }

    func prepareForExternalReviewImport() {
        snapshotActiveReviewRoomIfNeeded()
        // Detach activeReviewRoomID unless the current tab is an empty placeholder
        if let currentID = activeReviewRoomID,
           let snap = reviewSnapshots[currentID],
           !snap.rawSGF.isEmpty {
            activeReviewRoomID = nil
        }
    }

    // MARK: - Lobby Navigation

    func selectLobby() {
        guard activeTarget != .lobby else { return }
        snapshotActiveReviewRoomIfNeeded()
        activeTarget = .lobby
        context.notify(.rooms)
    }

    // MARK: - Room Entry ("万物皆房间")

    /// Enters or focuses a Broadcast Spectate Room (`进入观战对局`).
    @discardableResult
    func enterSpectateRoom(_ room: LiveRoomBrief, createNewTab: Bool = false) -> UUID? {
        guard let play, let spectate else { return nil }
        guard context.isConnectedFGW else {
            context.showToast("请先登录野狐账号后再进入观战房间", isError: true)
            return nil
        }
        guard room.roomKey.isValid else {
            context.showToast("该对局房间信息无效，请刷新列表后重试", isError: true)
            return nil
        }
        if play.playMode == .livePlaying, play.liveSnapshot?.isGameOver != true {
            context.showToast("当前正在在线对局中，请先完成对局后再进入观战", isError: true)
            if let liveTab = openRooms.first(where: {
                if case .liveMatch = $0.kind { return true }
                return false
            }) {
                activeTarget = .room(liveTab.id)
                context.notify(.rooms)
            }
            return nil
        }

        snapshotActiveReviewRoomIfNeeded()

        let bName = room.blackPlayer?.nick.isEmpty == false ? (room.blackPlayer?.nick ?? "黑方") : "黑方"
        let wName = room.whitePlayer?.nick.isEmpty == false ? (room.whitePlayer?.nick ?? "白方") : "白方"
        let title = "观战: \(bName) vs \(wName)"
        let badge = room.moveNum > 0 ? "\(room.moveNum)手" : "直播"

        let targetID: UUID
        if let sameIdx = openRooms.firstIndex(where: {
            if case .spectate(let existing) = $0.kind { return existing.id == room.id }
            return false
        }) {
            openRooms[sameIdx].kind = .spectate(room)
            openRooms[sameIdx].title = title
            openRooms[sameIdx].badgeText = badge
            targetID = openRooms[sameIdx].id
        } else if !createNewTab, let existingIdx = openRooms.firstIndex(where: {
            if case .spectate = $0.kind { return true }
            return false
        }) {
            openRooms[existingIdx].kind = .spectate(room)
            openRooms[existingIdx].title = title
            openRooms[existingIdx].badgeText = badge
            targetID = openRooms[existingIdx].id
        } else {
            let tab = RoomTabItem(
                id: UUID(),
                kind: .spectate(room),
                title: title,
                subtitle: "实时观战",
                badgeText: badge,
                isClosable: true
            )
            openRooms.append(tab)
            targetID = tab.id
        }

        activeTarget = .room(targetID)
        context.notify(.rooms)
        Task { [weak self, weak spectate] in
            await spectate?.spectateRoom(room)
            guard let self, let spectate else { return }
            if spectate.activeSpectatingRoom?.id != room.id,
               let idx = self.openRooms.firstIndex(where: { $0.id == targetID }),
               case .spectate(let tabRoom) = self.openRooms[idx].kind,
               tabRoom.id == room.id {
                self.closeRoom(id: targetID)
            }
        }
        return targetID
    }

    /// Enters or focuses the Local Human-vs-AI / Free Sandbox Room (`进入人机对弈 / 自由摆棋`).
    @discardableResult
    func enterLocalPlayRoom(opponentMode: LocalGTPOpponentMode? = nil) -> UUID? {
        guard let play else { return nil }
        if play.playMode == .livePlaying, play.liveSnapshot?.isGameOver != true {
            context.showToast("当前正在在线对局中，对局结束后可切换至人机对弈房间", isError: true)
            if let liveTab = openRooms.first(where: {
                if case .liveMatch = $0.kind { return true }
                return false
            }) {
                activeTarget = .room(liveTab.id)
                context.notify(.rooms)
            }
            return nil
        }

        snapshotActiveReviewRoomIfNeeded()

        let isAsyncReturnToSandbox = (play.playMode == .spectating || (play.playMode == .livePlaying && play.liveSnapshot?.isGameOver == true))
        if isAsyncReturnToSandbox {
            Task { [weak play] in
                await play?.leaveActiveRoomBackToSandbox()
                if let opponentMode, play?.localGTPMode != opponentMode {
                    play?.setLocalGTPMode(opponentMode)
                }
            }
        } else if let opponentMode, play.localGTPMode != opponentMode {
            play.setLocalGTPMode(opponentMode)
        }

        let effectiveMode = isAsyncReturnToSandbox ? (opponentMode ?? play.localGTPMode) : play.localGTPMode
        let title = Self.localPlayRoomTitle(for: effectiveMode)
        let badge = play.sandboxMoves.isEmpty ? nil : "\(play.sandboxMoves.count)手"

        let targetID: UUID
        if let idx = openRooms.firstIndex(where: { $0.kind == .localPlay }) {
            openRooms[idx].title = title
            openRooms[idx].badgeText = badge
            targetID = openRooms[idx].id
        } else {
            let tab = RoomTabItem(
                id: UUID(),
                kind: .localPlay,
                title: title,
                subtitle: effectiveMode == .off ? "自由打谱与试下" : "本地 KataGo 对弈",
                badgeText: badge,
                isClosable: true
            )
            openRooms.append(tab)
            targetID = tab.id
        }

        activeTarget = .room(targetID)
        context.notify(.rooms)
        return targetID
    }

    /// Opens or focuses a Review Room (`查看棋谱`) from the current `ArchiveStore` state.
    @discardableResult
    func openReviewRoomForCurrentArchive(preferredTitle: String? = nil, forceNewTab: Bool = false) -> UUID {
        guard let archive else { return UUID() }

        let resolvedTitle = Self.makeReviewTitle(archive: archive, fallback: preferredTitle)
        let badge = Self.makeReviewBadge(archive: archive)

        // Reuse the currently active review room if it is empty or when updating in place without forceNewTab
        if !forceNewTab, let currentID = activeReviewRoomID,
           let idx = openRooms.firstIndex(where: { $0.id == currentID }) {
            let previousSnap = reviewSnapshots[currentID]
            if previousSnap == nil || previousSnap?.rawSGF.isEmpty == true {
                openRooms[idx].title = resolvedTitle
                openRooms[idx].badgeText = badge
                reviewSnapshots[currentID] = archive.captureReviewRoomSnapshot(sourceTitle: resolvedTitle)
                activeTarget = .room(currentID)
                context.notify(.rooms)
                return currentID
            }
        }

        // Save previous review tab's snapshot before allocating a new review room tab
        snapshotActiveReviewRoomIfNeeded()

        let id = UUID()
        let tab = RoomTabItem(
            id: id,
            kind: .review,
            title: resolvedTitle,
            subtitle: "棋谱复盘",
            badgeText: badge,
            isClosable: true
        )
        openRooms.append(tab)
        activeReviewRoomID = id
        reviewSnapshots[id] = archive.captureReviewRoomSnapshot(sourceTitle: resolvedTitle)
        activeTarget = .room(id)
        context.notify(.rooms)
        return id
    }

    /// Opens a fresh Review Room loaded with `rawSGF`.
    @discardableResult
    func openReviewRoom(rawSGF: String, sourceTitle: String, forceNewTab: Bool = true) -> UUID {
        guard let archive else { return UUID() }
        snapshotActiveReviewRoomIfNeeded()

        let reuseEmptyID: UUID? = {
            if let currentID = activeReviewRoomID,
               let snap = reviewSnapshots[currentID],
               snap.rawSGF.isEmpty {
                return currentID
            }
            return openRooms.first(where: {
                $0.kind == .review && (reviewSnapshots[$0.id]?.rawSGF.isEmpty ?? true)
            })?.id
        }()

        isRestoringReviewSnapshot = true
        archive.loadCustomSGF(rawSGF, sourceTitle: sourceTitle)
        isRestoringReviewSnapshot = false

        let resolvedTitle = Self.makeReviewTitle(archive: archive, fallback: sourceTitle)
        let badge = Self.makeReviewBadge(archive: archive)

        if let reuseID = reuseEmptyID,
           let idx = openRooms.firstIndex(where: { $0.id == reuseID }) {
            openRooms[idx].title = resolvedTitle
            openRooms[idx].badgeText = badge
            activeReviewRoomID = reuseID
            reviewSnapshots[reuseID] = archive.captureReviewRoomSnapshot(sourceTitle: resolvedTitle)
            activeTarget = .room(reuseID)
            context.notify(.rooms)
            return reuseID
        }

        if !forceNewTab, let currentID = activeReviewRoomID,
           let idx = openRooms.firstIndex(where: { $0.id == currentID }) {
            openRooms[idx].title = resolvedTitle
            openRooms[idx].badgeText = badge
            reviewSnapshots[currentID] = archive.captureReviewRoomSnapshot(sourceTitle: resolvedTitle)
            activeTarget = .room(currentID)
            context.notify(.rooms)
            return currentID
        }

        let id = UUID()
        let tab = RoomTabItem(
            id: id,
            kind: .review,
            title: resolvedTitle,
            subtitle: "棋谱复盘",
            badgeText: badge,
            isClosable: true
        )
        openRooms.append(tab)
        activeReviewRoomID = id
        reviewSnapshots[id] = archive.captureReviewRoomSnapshot(sourceTitle: resolvedTitle)
        activeTarget = .room(id)
        context.notify(.rooms)
        return id
    }

    /// Focuses an existing Review Room (if any) or opens an empty Review Room ready for SGF / photo OCR import.
    @discardableResult
    func focusOrCreateReviewRoom() -> UUID {
        if let activeID = activeReviewRoomID,
           openRooms.contains(where: { $0.id == activeID }) {
            selectRoom(id: activeID)
            return activeID
        }
        if let firstReview = openRooms.first(where: { $0.kind == .review }) {
            selectRoom(id: firstReview.id)
            return firstReview.id
        }
        return openReviewRoomForCurrentArchive(preferredTitle: "棋谱复盘", forceNewTab: true)
    }

    // MARK: - Tab Switching & Closing

    func selectRoom(id: UUID) {
        guard let targetTab = openRooms.first(where: { $0.id == id }) else { return }
        if activeTarget == .room(id) {
            return
        }

        // Guard switching between `.localPlay` and `.spectate` while an active unended live game is running
        if let play, play.playMode == .livePlaying, play.liveSnapshot?.isGameOver != true {
            switch targetTab.kind {
            case .localPlay, .spectate:
                context.showToast("当前正在在线对局中，可查看棋谱或返回大厅，对局结束后可切换其他对局房间", isError: true)
                return
            case .liveMatch, .review:
                break
            }
        }

        snapshotActiveReviewRoomIfNeeded()
        activeTarget = .room(id)

        switch targetTab.kind {
        case .liveMatch:
            context.notify(.rooms, .liveGame)

        case .spectate(let room):
            spectate?.clearUnreadRoomChat(roomID: room.roomKey.roomID)
            context.notify(.rooms)
            if let play, let spectate {
                if play.playMode != .spectating || spectate.activeSpectatingRoom?.id != room.id {
                    Task { [weak spectate] in
                        await spectate?.spectateRoom(room)
                    }
                }
            }

        case .localPlay:
            if let play, play.playMode == .spectating || (play.playMode == .livePlaying && play.liveSnapshot?.isGameOver == true) {
                Task { [weak play] in
                    await play?.leaveActiveRoomBackToSandbox()
                }
            }
            context.notify(.rooms, .liveGame)

        case .review:
            restoreReviewRoomIfNeeded(id: id)
            context.notify(.rooms, .archive)
        }
    }

    @discardableResult
    func closeRoom(id: UUID, force: Bool = false) -> Bool {
        guard let idx = openRooms.firstIndex(where: { $0.id == id }) else { return false }
        let closing = openRooms[idx]

        switch closing.kind {
        case .liveMatch:
            if !force, let play, play.playMode == .livePlaying, play.liveSnapshot?.isGameOver != true {
                context.showToast("对局仍在进行中，请先在房内完成对局或认输后再关闭房间", isError: true)
                activeTarget = .room(id)
                context.notify(.rooms)
                return false
            }
            if let play, play.playMode == .livePlaying {
                Task { [weak play] in
                    await play?.leaveActiveRoomBackToSandbox()
                }
            }

        case .spectate(let room):
            if let play, let spectate,
               play.playMode == .spectating,
               spectate.activeSpectatingRoom?.id == room.id || play.liveSnapshot?.roomKey?.matches(room.roomKey) == true {
                Task { [weak play] in
                    await play?.leaveActiveRoomBackToSandbox()
                }
            }

        case .localPlay:
            play?.stopPlayPonder()

        case .review:
            reviewSnapshots.removeValue(forKey: id)
            if activeReviewRoomID == id {
                archive?.stopArchiveAutoPlay()
                archive?.stopLocalTasks()
                archive?.cancelStepAnalysis()
                activeReviewRoomID = nil
            }
        }

        let wasActive = (activeTarget == .room(id))
        openRooms.remove(at: idx)

        // If no review rooms remain, clear archive activeSGF only when it wasn't replaced by another tab
        if closing.kind == .review {
            if let nextReview = openRooms.first(where: { $0.kind == .review }) {
                if activeReviewRoomID == nil {
                    restoreReviewRoomIfNeeded(id: nextReview.id)
                }
            } else {
                archive?.clearActiveReviewGame()
            }
        }

        if wasActive {
            if openRooms.isEmpty {
                activeTarget = .lobby
                context.notify(.rooms)
            } else {
                let fallbackIdx = min(idx, openRooms.count - 1)
                let nextID = openRooms[fallbackIdx].id
                // Temporarily reset activeTarget so selectRoom executes activation logic
                activeTarget = .lobby
                selectRoom(id: nextID)
            }
        } else {
            context.notify(.rooms)
        }
        return true
    }

    @discardableResult
    func closeActiveRoomOrReturnLobby() -> Bool {
        guard case .room(let id) = activeTarget else { return false }
        return closeRoom(id: id)
    }

    func endOnlineSession() {
        let removedIDs = Set(openRooms.compactMap { item -> UUID? in
            if item.kind.isOnlineRoom { return item.id }
            if item.kind == .review, reviewSnapshots[item.id]?.selectedChessBook != nil {
                return item.id
            }
            return nil
        })
        guard !removedIDs.isEmpty else { return }

        for id in removedIDs {
            reviewSnapshots.removeValue(forKey: id)
            if activeReviewRoomID == id {
                activeReviewRoomID = nil
            }
        }
        openRooms.removeAll { removedIDs.contains($0.id) }

        if case .room(let activeID) = activeTarget, removedIDs.contains(activeID) {
            activeTarget = .lobby
        }
        if let remainingReview = openRooms.first(where: { $0.kind == .review }), activeReviewRoomID == nil {
            restoreReviewRoomIfNeeded(id: remainingReview.id)
        }
        context.notify(.rooms)
    }

    // MARK: - Store State Synchronization

    private func syncPlayAndSpectateTabs() {
        guard let play else { return }
        var changed = false

        switch play.playMode {
        case .livePlaying:
            let snap = play.liveSnapshot
            let key = snap?.roomKey ?? GameRoomKey(serverType: 31000, serverID: 1, roomID: 0, createTime: 0)
            let bName = snap?.blackPlayer?.nickname.isEmpty == false ? (snap?.blackPlayer?.nickname ?? "黑方") : "黑方"
            let wName = snap?.whitePlayer?.nickname.isEmpty == false ? (snap?.whitePlayer?.nickname ?? "白方") : "白方"
            let title = "对局: \(bName) vs \(wName)"
            let badge: String = {
                guard let snap else { return "准备中" }
                if snap.isGameOver { return "已结束" }
                return snap.moves.isEmpty ? "开局" : "第\(snap.moves.count)手"
            }()

            if let idx = openRooms.firstIndex(where: {
                if case .liveMatch = $0.kind { return true }
                return false
            }) {
                if openRooms[idx].title != title || openRooms[idx].badgeText != badge || openRooms[idx].kind != .liveMatch(key) {
                    openRooms[idx].kind = .liveMatch(key)
                    openRooms[idx].title = title
                    openRooms[idx].badgeText = badge
                    changed = true
                }
            } else {
                snapshotActiveReviewRoomIfNeeded()
                let tab = RoomTabItem(
                    id: UUID(),
                    kind: .liveMatch(key),
                    title: title,
                    subtitle: "在线实时对弈",
                    badgeText: badge,
                    isClosable: true
                )
                openRooms.insert(tab, at: 0)
                activeTarget = .room(tab.id)
                changed = true
            }

        case .spectating:
            if let snap = play.liveSnapshot,
               let activeBrief = spectate?.activeSpectatingRoom {
                let bName = snap.blackPlayer?.nickname.isEmpty == false
                    ? (snap.blackPlayer?.nickname ?? "黑方")
                    : (activeBrief.blackPlayer?.nick ?? "黑方")
                let wName = snap.whitePlayer?.nickname.isEmpty == false
                    ? (snap.whitePlayer?.nickname ?? "白方")
                    : (activeBrief.whitePlayer?.nick ?? "白方")
                let title = "观战: \(bName) vs \(wName)"
                let baseBadge = snap.isGameOver ? "终局" : (snap.moves.isEmpty ? "直播" : "\(snap.moves.count)手")
                let roomID = snap.roomKey?.roomID ?? activeBrief.roomKey.roomID
                let unread = spectate?.unreadRoomChatByRoomID[roomID] ?? 0
                let isCurrentlyActiveSpectateTab: Bool = {
                    guard case .room(let activeID) = activeTarget,
                          let activeTab = openRooms.first(where: { $0.id == activeID }),
                          case .spectate(let r) = activeTab.kind else { return false }
                    return r.roomKey.roomID == roomID
                }()
                let badge = (!isCurrentlyActiveSpectateTab && unread > 0) ? "\(baseBadge)·💬\(unread)" : baseBadge

                if let idx = openRooms.firstIndex(where: {
                    if case .spectate(let existing) = $0.kind {
                        return existing.id == activeBrief.id || (snap.roomKey.map { existing.roomKey.matches($0) } ?? false)
                    }
                    return false
                }) {
                    if openRooms[idx].title != title || openRooms[idx].badgeText != badge {
                        openRooms[idx].title = title
                        openRooms[idx].badgeText = badge
                        changed = true
                    }
                }
            }

        case .sandbox:
            if let idx = openRooms.firstIndex(where: { $0.kind == .localPlay }) {
                let title = Self.localPlayRoomTitle(for: play.localGTPMode)
                let badge = play.sandboxMoves.isEmpty ? nil : "\(play.sandboxMoves.count)手"
                if openRooms[idx].title != title || openRooms[idx].badgeText != badge {
                    openRooms[idx].title = title
                    openRooms[idx].badgeText = badge
                    changed = true
                }
            }
        }

        if changed {
            context.notify(.rooms)
        }
    }

    private func syncActiveReviewTabMetadata() {
        guard !isRestoringReviewSnapshot,
              let archive,
              let activeID = activeReviewRoomID,
              let idx = openRooms.firstIndex(where: { $0.id == activeID }) else { return }

        let prevTitle = reviewSnapshots[activeID]?.sourceTitle
        let newTitle = Self.makeReviewTitle(archive: archive, fallback: prevTitle)
        let newBadge = Self.makeReviewBadge(archive: archive)
        reviewSnapshots[activeID] = archive.captureReviewRoomSnapshot(sourceTitle: newTitle)

        if openRooms[idx].title != newTitle || openRooms[idx].badgeText != newBadge {
            openRooms[idx].title = newTitle
            openRooms[idx].badgeText = newBadge
            context.notify(.rooms)
        }
    }

    private func snapshotActiveReviewRoomIfNeeded() {
        guard !isRestoringReviewSnapshot,
              let archive,
              let activeID = activeReviewRoomID,
              openRooms.contains(where: { $0.id == activeID }) else { return }
        let fallback = openRooms.first(where: { $0.id == activeID })?.title
        reviewSnapshots[activeID] = archive.captureReviewRoomSnapshot(sourceTitle: fallback ?? "棋谱复盘")
    }

    private func restoreReviewRoomIfNeeded(id: UUID) {
        guard let archive else { return }
        if activeReviewRoomID == id {
            return
        }
        snapshotActiveReviewRoomIfNeeded()
        activeReviewRoomID = id
        guard let snap = reviewSnapshots[id] else { return }
        isRestoringReviewSnapshot = true
        archive.applyReviewRoomSnapshot(snap)
        isRestoringReviewSnapshot = false
    }

    // MARK: - Formatting Helpers

    private static func localPlayRoomTitle(for mode: LocalGTPOpponentMode) -> String {
        switch mode {
        case .off:
            return "自由摆棋"
        case .aiWhite:
            return "人机对弈 (AI执白)"
        case .aiBlack:
            return "人机对弈 (AI执黑)"
        }
    }

    private static func makeReviewTitle(archive: ArchiveStore, fallback: String?) -> String {
        if let book = archive.selectedChessBook {
            let b = book.blackNick.isEmpty ? "黑方" : book.blackNick
            let w = book.whiteNick.isEmpty ? "白方" : book.whiteNick
            return "棋谱: \(b) vs \(w)"
        }
        if let sgf = archive.activeSGF {
            let b = sgf.blackPlayer.trimmingCharacters(in: .whitespacesAndNewlines)
            let w = sgf.whitePlayer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty || !w.isEmpty {
                return "棋谱: \(b.isEmpty ? "黑方" : b) vs \(w.isEmpty ? "白方" : w)"
            }
            if let fallback, !fallback.isEmpty {
                return fallback.hasPrefix("棋谱") ? fallback : "棋谱: \(fallback)"
            }
            return "棋谱复盘 (\(sgf.boardSize)路)"
        }
        if let fallback, !fallback.isEmpty {
            return fallback
        }
        return "棋谱复盘"
    }

    private static func makeReviewBadge(archive: ArchiveStore) -> String? {
        guard let sgf = archive.activeSGF else { return nil }
        if archive.isScanningFullGameLocalKataGo {
            let p = archive.localKataGoScanProgress
            return p.total > 0 ? "扫描 \(p.done)/\(p.total)" : "扫描中"
        }
        return "\(archive.currentMoveIndex)/\(sgf.moves.count)手"
    }
}

// MARK: - ArchiveStore Review Room Snapshot Support

extension ArchiveStore {
    func captureReviewRoomSnapshot(sourceTitle: String) -> ReviewRoomSnapshot {
        ReviewRoomSnapshot(
            rawSGF: activeRawSGF.isEmpty ? (activeSGF?.serialize() ?? "") : activeRawSGF,
            sourceTitle: sourceTitle,
            selectedChessBook: selectedChessBook,
            currentMoveIndex: currentMoveIndex,
            variationBaseMoveIndex: variationBaseMoveIndex,
            variationMoves: variationMoves,
            moveAnalyses: archiveMoveAnalyses,
            jueyiPoints: jueyiPoints,
            archiveRemotePoints: archiveRemotePoints,
            jueyiReport: jueyiReport,
            rankEstimate: currentHumanSLRankEstimate,
            tsumegoFrame: activeTsumegoFrame,
            tsumegoKoBias: tsumegoKoBias,
            excludedAlternativeMoves: archiveExcludedAlternativeMoves,
            analysisRegion: archiveAnalysisRegion,
            importedAnalysisSourceFormat: importedAnalysisSourceFormat,
            aiStudyNote: aiStudyNote
        )
    }

    func applyReviewRoomSnapshot(_ snapshot: ReviewRoomSnapshot) {
        stopArchiveAutoPlay()
        stopLocalTasks()
        cancelStepAnalysis()

        guard !snapshot.rawSGF.isEmpty else {
            clearActiveReviewGame()
            aiStudyNote = snapshot.aiStudyNote
            context.notify(.archive)
            return
        }

        let sgf = SGFGame.parse(snapshot.rawSGF)
        selectedChessBook = snapshot.selectedChessBook
        activeSGF = sgf
        activeRawSGF = snapshot.rawSGF
        archiveMoveAnalyses = snapshot.moveAnalyses
        jueyiPoints = snapshot.jueyiPoints
        archiveRemotePoints = snapshot.archiveRemotePoints
        jueyiReport = snapshot.jueyiReport
        currentHumanSLRankEstimate = snapshot.rankEstimate
        tsumegoKoBias = snapshot.tsumegoKoBias
        archiveAnalysisRegion = snapshot.analysisRegion
        importedAnalysisSourceFormat = snapshot.importedAnalysisSourceFormat

        let clamped = max(0, min(sgf.moves.count, snapshot.currentMoveIndex))
        currentMoveIndex = clamped
        let baseEngine = GoBoardEngine.replay(
            boardSize: sgf.boardSize,
            setupBlack: sgf.setupBlack,
            setupWhite: sgf.setupWhite,
            moves: sgf.moves,
            upTo: clamped
        )

        if let varBase = snapshot.variationBaseMoveIndex, !snapshot.variationMoves.isEmpty {
            var varEng = GoBoardEngine.replay(
                boardSize: sgf.boardSize,
                setupBlack: sgf.setupBlack,
                setupWhite: sgf.setupWhite,
                moves: sgf.moves,
                upTo: max(0, min(sgf.moves.count, varBase))
            )
            for m in snapshot.variationMoves {
                _ = try? varEng.play(m)
            }
            variationBaseMoveIndex = varBase
            variationEngine = varEng
            variationMoves = snapshot.variationMoves
            replayBoard = varEng.grid
            replayCaptures = (varEng.blackCaptures, varEng.whiteCaptures)
            if let last = snapshot.variationMoves.last, let lx = last.x, let ly = last.y {
                replayLastMove = (lx, ly)
            } else {
                replayLastMove = nil
            }
            let varKey = "var-\(varBase)-\(snapshot.variationMoves.map(\.sgfCoordinate).joined(separator: ","))"
            archiveLocalAnalysis = archiveMoveAnalyses[varKey]?.local
        } else {
            variationBaseMoveIndex = nil
            variationEngine = nil
            variationMoves = []
            replayBoard = baseEngine.grid
            replayCaptures = (baseEngine.blackCaptures, baseEngine.whiteCaptures)
            if clamped > 0 {
                let m = sgf.moves[clamped - 1]
                if let mx = m.x, let my = m.y {
                    replayLastMove = (mx, my)
                } else {
                    replayLastMove = nil
                }
            } else {
                replayLastMove = nil
            }
            archiveLocalAnalysis = archiveMoveAnalyses["main-\(clamped)"]?.local
        }

        archiveJudgment = nil
        activeTsumegoFrame = snapshot.tsumegoFrame
        archiveExcludedAlternativeMoves = snapshot.excludedAlternativeMoves
        aiStudyNote = snapshot.aiStudyNote
        context.notify(.archive)
    }

    func clearActiveReviewGame() {
        stopArchiveAutoPlay()
        stopLocalTasks()
        cancelStepAnalysis()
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
        archiveExcludedAlternativeMoves = []
        activeTsumegoFrame = nil
        variationBaseMoveIndex = nil
        variationEngine = nil
        variationMoves = []
        jueyiPoints = []
        archiveRemotePoints = []
        jueyiReport = nil
        currentHumanSLRankEstimate = nil
        aiStudyNote = ""
        context.notify(.archive)
    }
}
