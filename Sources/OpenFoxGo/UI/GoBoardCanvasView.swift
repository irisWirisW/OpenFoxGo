import AppKit
import Foundation
import YehuGoKit

/// Visual surface theme for `GoBoardCanvasView`.
enum BoardAppearanceTheme: String, CaseIterable {
    case classicKaya = "kaya"
    case darkSlate = "slate"
    case minimalVector = "minimal"

    var displayName: String {
        switch self {
        case .classicKaya: return "经典新榧木"
        case .darkSlate: return "护眼深岩"
        case .minimalVector: return "极简矢量"
        }
    }
}

/// Coordinate label style along board edges.
enum BoardCoordinateStyle: String, CaseIterable {
    case standardAT = "standard"
    case numeric = "numeric"
    case none = "none"

    var displayName: String {
        switch self {
        case .standardAT: return "标准坐标 (A-T / 19-1)"
        case .numeric: return "纯数字坐标 (1-19)"
        case .none: return "隐藏坐标"
        }
    }
}

/// Inclusive intersection rectangle used to zoom into a Tsumego problem corner/side.
struct BoardRegionCrop: Equatable {
    let minX: Int
    let maxX: Int
    let minY: Int
    let maxY: Int

    var cols: Int { max(1, maxX - minX + 1) }
    var rows: Int { max(1, maxY - minY + 1) }
}

/// Controls when hovering over an AI candidate intersection expands its Principal Variation (PV) ghost sequence.
enum BoardHoverPVMode: String, CaseIterable, Equatable, Sendable {
    /// Only preview PV while holding Option (⌥), preventing AI continuations from obstructing active stone placement.
    case optionKey = "optionKey"
    /// Automatically preview PV on hover (ideal for spectating, opponent turn, and passive SGF review).
    case automatic = "automatic"
    /// Never show hover PV ghost sequences.
    case disabled = "disabled"

    var displayName: String {
        switch self {
        case .optionKey: return "按住 Option (⌥) 预览（推荐）"
        case .automatic: return "悬停自动预览"
        case .disabled: return "始终关闭变化图预览"
        }
    }
}

/// Optimistic / in-flight stone preview shown immediately on click while awaiting server confirmation.
struct BoardStonePreview: Equatable, Sendable {
    let x: Int
    let y: Int
    let color: GoStoneColor
}

/// High-DPI native AppKit / CoreGraphics interactive Go Board.
/// Supports 9×9 / 13×13 / 19×19 grids, switchable visual themes & coordinate styles,
/// Tsumego region crop-zoom, glossy stones with shadows, move numbers & try-variation
/// numbering, territory ownership overlay, KataGo AI candidate badges, hover ghost preview,
/// click-to-play, and drag-and-drop `.sgf` import.
final class GoBoardCanvasView: NSView {
    var boardSize: Int = 19 {
        didSet {
            if boardSize != oldValue { pressedIntersection = nil }
            needsDisplay = true
        }
    }
    var board: [[GoStoneColor?]] = Array(repeating: Array<GoStoneColor?>(repeating: nil, count: 19), count: 19) {
        didSet {
            // Clock ticks and analysis updates also reconfigure the view with an unchanged board.
            if pressedIntersection != nil, board != oldValue { pressedIntersection = nil }
            needsDisplay = true
        }
    }
    var lastMoveCoord: (x: Int, y: Int)? { didSet { needsDisplay = true } }
    /// SGF board annotations (`TR`/`SQ`/`CR`/`LB`) rendered on top of the current node.
    var nodeMarkup: SGFNodeMarkup = SGFNodeMarkup() { didSet { needsDisplay = true } }
    var nextStoneColor: GoStoneColor? {
        didSet {
            if nextStoneColor != oldValue { pressedIntersection = nil }
            needsDisplay = true
        }
    }
    var territoryOverlay: [[GoStoneColor?]]? { didSet { needsDisplay = true } }
    /// Optional KataGo neural-network policy probability heatmap (`0.0...1.0`, row-major `[y][x]`).
    var policyGrid: [[Double]]? { didSet { needsDisplay = true } }
    /// Optional KataGo ownership standard deviation grid (`0.0...1.0`, row-major `[y][x]`) highlighting unsettled/life-or-death zones.
    var ownershipStdevGrid: [[Double]]? { didSet { needsDisplay = true } }
    /// Stones classified as dead by KataGo ownership or offline GTP final scoring.
    var deadStonePoints: Set<GoBoardPoint> = [] { didSet { needsDisplay = true } }
    /// Active regional focus rectangle for localized KataGo search (`allowMoves`).
    var analysisRegionRect: BoardRegionCrop? { didSet { needsDisplay = true } }
    /// When `true`, dragging on the board rubber-bands a regional analysis box instead of placing a stone.
    var isSelectingAnalysisRegion: Bool = false {
        didSet {
            if isSelectingAnalysisRegion {
                pressedIntersection = nil
            } else {
                dragRegionStart = nil
                dragRegionCurrent = nil
            }
            needsDisplay = true
        }
    }
    var aiCandidates: [AICandidateMove] = [] { didSet { needsDisplay = true } }
    /// Deterministic Policy-vs-Search & relative-loss insights aligned with `aiCandidates`.
    var aiCandidateInsights: [CandidateInsight] = [] { didSet { needsDisplay = true } }
    /// The side-to-move that `aiCandidates` (and their hover PV sequences) belong to.
    /// Kept separate from `nextStoneColor` so spectating / opponent-turn PV stones still render with the true side-to-move.
    var aiCandidatesColor: GoStoneColor? { didSet { needsDisplay = true } }
    var pvMaxLength: Int = 10 { didSet { needsDisplay = true } }
    var hoverPVMode: BoardHoverPVMode = .automatic { didSet { needsDisplay = true } }
    var moveNumbers: [[Int?]]? { didSet { needsDisplay = true } }
    /// Optional try-variation move numbering (rendered with distinct indigo/amber highlight).
    var variationMoveNumbers: [[Int?]]? { didSet { needsDisplay = true } }
    var pendingConfirmCoord: (x: Int, y: Int)? {
        didSet {
            if pendingConfirmCoord?.x != oldValue?.x || pendingConfirmCoord?.y != oldValue?.y {
                pressedIntersection = nil
            }
            needsDisplay = true
        }
    }
    /// Immediate optimistic stone shown at a clicked intersection while a live move RPC is in flight.
    var submittingMovePreview: BoardStonePreview? {
        didSet {
            if submittingMovePreview != nil { pressedIntersection = nil }
            needsDisplay = true
        }
    }

    var appearanceTheme: BoardAppearanceTheme = .classicKaya { didSet { needsDisplay = true } }
    var coordinateStyle: BoardCoordinateStyle = .standardAT { didSet { needsDisplay = true } }
    /// When set, crops and zooms the board to the inclusive sub-region (ideal for corner Tsumego).
    var regionCrop: BoardRegionCrop? {
        didSet {
            if regionCrop != oldValue { pressedIntersection = nil }
            needsDisplay = true
        }
    }

    var onSelectIntersection: ((Int, Int) -> Void)? {
        didSet {
            if onSelectIntersection == nil {
                pressedIntersection = nil
                if aiCandidates.isEmpty { hoverCoord = nil }
            }
        }
    }
    var onSelectAnalysisRegion: ((BoardRegionCrop) -> Void)?
    var onDropSGFURL: ((URL) -> Void)?

    private var pressedIntersection: GoBoardPoint?
    private var dragRegionStart: (x: Int, y: Int)?
    private var dragRegionCurrent: (x: Int, y: Int)?

    private var hoverCoord: (x: Int, y: Int)? {
        didSet {
            if oldValue?.x != hoverCoord?.x || oldValue?.y != hoverCoord?.y {
                needsDisplay = true
            }
        }
    }
    private var isOptionKeyPressed: Bool = false {
        didSet {
            if oldValue != isOptionKeyPressed, hoverCoord != nil, !aiCandidates.isEmpty {
                needsDisplay = true
            }
        }
    }
    nonisolated(unsafe) private var flagsMonitor: Any?
    private var trackingAreaRef: NSTrackingArea?
    private var isDragHighlighted = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        pressedIntersection = nil
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            removeFlagsMonitor()
            hoverCoord = nil
            isOptionKeyPressed = false
        } else {
            installFlagsMonitorIfNeeded()
        }
    }

    private func installFlagsMonitorIfNeeded() {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self else { return event }
            let pressed = event.modifierFlags.contains(.option)
            if self.isOptionKeyPressed != pressed {
                self.isOptionKeyPressed = pressed
            }
            return event
        }
    }

    private func removeFlagsMonitor() {
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
    }

    func configure(
        boardSize: Int = 19,
        board: [[GoStoneColor?]],
        lastMoveCoord: (x: Int, y: Int)? = nil,
        nextStoneColor: GoStoneColor? = nil,
        territoryOverlay: [[GoStoneColor?]]? = nil,
        policyGrid: [[Double]]? = nil,
        ownershipStdevGrid: [[Double]]? = nil,
        deadStonePoints: Set<GoBoardPoint> = [],
        analysisRegionRect: BoardRegionCrop? = nil,
        isSelectingAnalysisRegion: Bool = false,
        aiCandidates: [AICandidateMove] = [],
        aiCandidateInsights: [CandidateInsight] = [],
        aiCandidatesColor: GoStoneColor? = nil,
        pvMaxLength: Int = 10,
        hoverPVMode: BoardHoverPVMode = .automatic,
        moveNumbers: [[Int?]]? = nil,
        variationMoveNumbers: [[Int?]]? = nil,
        pendingConfirmCoord: (x: Int, y: Int)? = nil,
        submittingMovePreview: BoardStonePreview? = nil,
        nodeMarkup: SGFNodeMarkup = SGFNodeMarkup(),
        appearanceTheme: BoardAppearanceTheme? = nil,
        coordinateStyle: BoardCoordinateStyle? = nil,
        regionCrop: BoardRegionCrop? = nil
    ) {
        self.boardSize = max(5, min(19, boardSize))
        self.board = board
        self.lastMoveCoord = lastMoveCoord
        self.nextStoneColor = nextStoneColor
        self.territoryOverlay = territoryOverlay
        self.policyGrid = policyGrid
        self.ownershipStdevGrid = ownershipStdevGrid
        self.deadStonePoints = deadStonePoints
        self.analysisRegionRect = analysisRegionRect
        self.isSelectingAnalysisRegion = isSelectingAnalysisRegion
        self.aiCandidates = aiCandidates
        self.aiCandidateInsights = aiCandidateInsights
        self.aiCandidatesColor = aiCandidatesColor
        self.pvMaxLength = max(1, min(25, pvMaxLength))
        self.hoverPVMode = hoverPVMode
        self.moveNumbers = moveNumbers
        self.variationMoveNumbers = variationMoveNumbers
        self.pendingConfirmCoord = pendingConfirmCoord
        self.submittingMovePreview = submittingMovePreview
        self.nodeMarkup = nodeMarkup
        if let appearanceTheme { self.appearanceTheme = appearanceTheme }
        if let coordinateStyle { self.coordinateStyle = coordinateStyle }
        self.regionCrop = regionCrop
        needsDisplay = true
    }

    /// Builds a `boardSize × boardSize` matrix of the latest move number at each currently occupied stone.
    static func buildMoveNumberGrid(boardSize: Int, board: [[GoStoneColor?]], moves: [GoMove]) -> [[Int?]] {
        var grid = Array(repeating: Array<Int?>(repeating: nil, count: boardSize), count: boardSize)
        for (idx, m) in moves.enumerated() {
            guard let x = m.x, let y = m.y,
                  y >= 0, y < boardSize, x >= 0, x < boardSize,
                  y < board.count, x < board[y].count,
                  board[y][x] != nil else { continue }
            grid[y][x] = idx + 1
        }
        return grid
    }

    /// Computes a smart square crop window around all stones on the board (for corner/side Tsumego).
    /// Returns `nil` when stones are empty or already span most of the board.
    static func computeProblemCrop(
        boardSize: Int,
        grid: [[GoStoneColor?]],
        padding: Int = 2,
        minSpan: Int = 9
    ) -> BoardRegionCrop? {
        var loX = boardSize, hiX = -1, loY = boardSize, hiY = -1
        for y in 0..<min(boardSize, grid.count) {
            for x in 0..<min(boardSize, grid[y].count) where grid[y][x] != nil {
                loX = min(loX, x)
                hiX = max(hiX, x)
                loY = min(loY, y)
                hiY = max(hiY, y)
            }
        }
        guard hiX >= loX, hiY >= loY else { return nil }

        var minX = max(0, loX - padding)
        var maxX = min(boardSize - 1, hiX + padding)
        var minY = max(0, loY - padding)
        var maxY = min(boardSize - 1, hiY + padding)

        // Snap to actual board edges if close (within 2 lines) so corner walls stay visible
        if minX <= 2 { minX = 0 }
        if maxX >= boardSize - 3 { maxX = boardSize - 1 }
        if minY <= 2 { minY = 0 }
        if maxY >= boardSize - 3 { maxY = boardSize - 1 }

        // Expand into a clean square of at least `minSpan` intersections
        let span = max(minSpan, max(maxX - minX + 1, maxY - minY + 1))
        if span >= boardSize - 2 {
            return nil
        }

        if maxX - minX + 1 < span {
            let need = span - (maxX - minX + 1)
            if minX == 0 {
                maxX = min(boardSize - 1, maxX + need)
            } else if maxX == boardSize - 1 {
                minX = max(0, minX - need)
            } else {
                let left = need / 2
                minX = max(0, minX - left)
                maxX = min(boardSize - 1, minX + span - 1)
                minX = max(0, maxX - span + 1)
            }
        }
        if maxY - minY + 1 < span {
            let need = span - (maxY - minY + 1)
            if minY == 0 {
                maxY = min(boardSize - 1, maxY + need)
            } else if maxY == boardSize - 1 {
                minY = max(0, minY - need)
            } else {
                let top = need / 2
                minY = max(0, minY - top)
                maxY = min(boardSize - 1, minY + span - 1)
                minY = max(0, maxY - span + 1)
            }
        }

        return BoardRegionCrop(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
    }

    // MARK: - Drag & Drop (.sgf)

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onDropSGFURL != nil, firstSGFURL(from: sender) != nil else { return [] }
        pressedIntersection = nil
        isDragHighlighted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        guard let handler = onDropSGFURL, let url = firstSGFURL(from: sender) else { return false }
        handler(url)
        return true
    }

    private func firstSGFURL(from info: NSDraggingInfo) -> URL? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL]
        return urls?.first { $0.pathExtension.lowercased() == "sgf" }
    }

    // MARK: - Tracking & Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard onSelectIntersection != nil || !aiCandidates.isEmpty else {
            hoverCoord = nil
            return
        }
        isOptionKeyPressed = event.modifierFlags.contains(.option)
        let pt = convert(event.locationInWindow, from: nil)
        hoverCoord = mapPointToIntersection(pt)
    }

    override func mouseMoved(with event: NSEvent) {
        guard onSelectIntersection != nil || !aiCandidates.isEmpty else {
            hoverCoord = nil
            return
        }
        isOptionKeyPressed = event.modifierFlags.contains(.option)
        let pt = convert(event.locationInWindow, from: nil)
        hoverCoord = mapPointToIntersection(pt)
    }

    override func mouseExited(with event: NSEvent) {
        pressedIntersection = nil
        hoverCoord = nil
        isOptionKeyPressed = false
    }

    private func playableIntersection(at point: CGPoint) -> GoBoardPoint? {
        // A pending confirmation is still clickable, unlike a submitted or occupied point.
        guard onSelectIntersection != nil, nextStoneColor != nil, submittingMovePreview == nil,
              let coord = mapPointToIntersection(point),
              board.indices.contains(coord.y), board[coord.y].indices.contains(coord.x),
              board[coord.y][coord.x] == nil else { return nil }
        return GoBoardPoint(x: coord.x, y: coord.y)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        pressedIntersection = nil
        let pt = convert(event.locationInWindow, from: nil)
        if isSelectingAnalysisRegion {
            if let coord = mapPointToIntersectionClamped(pt) {
                dragRegionStart = coord
                dragRegionCurrent = coord
                needsDisplay = true
            }
            return
        }
        pressedIntersection = playableIntersection(at: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard isSelectingAnalysisRegion else {
            if pressedIntersection != nil, playableIntersection(at: pt) != pressedIntersection {
                pressedIntersection = nil
                hoverCoord = nil
            }
            return
        }
        guard dragRegionStart != nil else { return }
        if let coord = mapPointToIntersectionClamped(pt) {
            dragRegionCurrent = coord
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard isSelectingAnalysisRegion else {
            let pressed = pressedIntersection
            pressedIntersection = nil
            guard let pressed, playableIntersection(at: pt) == pressed else { return }
            onSelectIntersection?(pressed.x, pressed.y)
            return
        }
        guard let start = dragRegionStart else { return }
        let end = mapPointToIntersectionClamped(pt) ?? dragRegionCurrent ?? start
        dragRegionStart = nil
        dragRegionCurrent = nil
        let minX = max(0, min(start.x, end.x))
        let maxX = min(boardSize - 1, max(start.x, end.x))
        let minY = max(0, min(start.y, end.y))
        let maxY = min(boardSize - 1, max(start.y, end.y))
        // If the user clicked a single point without dragging, expand to a clean 5x5 local window around it
        let finalRect: BoardRegionCrop
        if maxX - minX < 1 && maxY - minY < 1 {
            finalRect = BoardRegionCrop(
                minX: max(0, minX - 2),
                maxX: min(boardSize - 1, maxX + 2),
                minY: max(0, minY - 2),
                maxY: min(boardSize - 1, maxY + 2)
            )
        } else {
            finalRect = BoardRegionCrop(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        }
        needsDisplay = true
        onSelectAnalysisRegion?(finalRect)
    }

    private func mapPointToIntersectionClamped(_ pt: CGPoint) -> (x: Int, y: Int)? {
        let geo = computeGeometry()
        guard geo.step > 2 else { return nil }
        let gx = max(geo.minX, min(geo.maxX, geo.minX + Int(round((pt.x - geo.gridOriginX) / geo.step))))
        let gy = max(geo.minY, min(geo.maxY, geo.minY + Int(round((pt.y - geo.gridOriginY) / geo.step))))
        guard gx >= 0, gx < boardSize, gy >= 0, gy < boardSize else { return nil }
        return (gx, gy)
    }

    // MARK: - Board Geometry (Full Board & Cropped Sub-Region)

    private struct BoardGeometry {
        let boardRect: CGRect
        let margin: CGFloat
        let step: CGFloat
        let minX: Int
        let maxX: Int
        let minY: Int
        let maxY: Int

        var cols: Int { max(1, maxX - minX + 1) }
        var rows: Int { max(1, maxY - minY + 1) }
        var gridWidth: CGFloat { CGFloat(max(1, cols - 1)) * step }
        var gridHeight: CGFloat { CGFloat(max(1, rows - 1)) * step }
        var gridOriginX: CGFloat { boardRect.minX + (boardRect.width - gridWidth) / 2 }
        var gridOriginY: CGFloat { boardRect.minY + (boardRect.height - gridHeight) / 2 }

        func point(x: Int, y: Int) -> CGPoint {
            CGPoint(
                x: gridOriginX + CGFloat(x - minX) * step,
                y: gridOriginY + CGFloat(y - minY) * step
            )
        }

        func contains(x: Int, y: Int) -> Bool {
            x >= minX && x <= maxX && y >= minY && y <= maxY
        }
    }

    private func effectiveCrop() -> BoardRegionCrop {
        if let c = regionCrop {
            let minX = max(0, min(boardSize - 1, c.minX))
            let maxX = max(minX, min(boardSize - 1, c.maxX))
            let minY = max(0, min(boardSize - 1, c.minY))
            let maxY = max(minY, min(boardSize - 1, c.maxY))
            return BoardRegionCrop(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
        }
        return BoardRegionCrop(minX: 0, maxX: boardSize - 1, minY: 0, maxY: boardSize - 1)
    }

    private func computeGeometry() -> BoardGeometry {
        let crop = effectiveCrop()
        let padding: CGFloat = 10
        let rawW = bounds.width.isFinite ? bounds.width : 0
        let rawH = bounds.height.isFinite ? bounds.height : 0
        let availW = max(20, rawW - padding * 2)
        let availH = max(20, rawH - padding * 2)
        let side = min(availW, availH)
        let originX = (bounds.width - side) / 2
        let originY = (bounds.height - side) / 2
        let boardRect = CGRect(x: originX, y: originY, width: side, height: side)
        let marginRatio: CGFloat = (coordinateStyle == .none) ? 0.052 : 0.070
        let margin = side * marginRatio
        let maxSpan = CGFloat(max(1, max(crop.cols, crop.rows) - 1))
        let step = (side - margin * 2) / maxSpan
        return BoardGeometry(
            boardRect: boardRect,
            margin: margin,
            step: step,
            minX: crop.minX,
            maxX: crop.maxX,
            minY: crop.minY,
            maxY: crop.maxY
        )
    }

    private func mapPointToIntersection(_ pt: CGPoint) -> (x: Int, y: Int)? {
        let geo = computeGeometry()
        guard geo.step > 2 else { return nil }
        let gx = geo.minX + Int(round((pt.x - geo.gridOriginX) / geo.step))
        let gy = geo.minY + Int(round((pt.y - geo.gridOriginY) / geo.step))
        guard geo.contains(x: gx, y: gy), gx >= 0, gx < boardSize, gy >= 0, gy < boardSize else { return nil }
        let target = geo.point(x: gx, y: gy)
        let dist = hypot(pt.x - target.x, pt.y - target.y)
        guard dist <= geo.step * 0.56 else { return nil }
        return (gx, gy)
    }

    private func isOccupiedIntersection(x: Int, y: Int) -> Bool {
        guard y >= 0, y < board.count, x >= 0, x < board[y].count else { return false }
        if board[y][x] != nil { return true }
        if pendingConfirmCoord?.x == x && pendingConfirmCoord?.y == y { return true }
        if submittingMovePreview?.x == x && submittingMovePreview?.y == y { return true }
        return false
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let geo = computeGeometry()
        let rect = geo.boardRect

        // 1. Board slab styled by active appearanceTheme
        let boardPath = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 14, color: NSColor.black.withAlphaComponent(0.22).cgColor)
        ctx.addPath(boardPath)
        ctx.setFillColor(boardBaseFillColor().cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(boardPath)
        ctx.clip()
        drawBoardSurface(in: ctx, rect: rect)
        ctx.restoreGState()

        // Border (highlighted in jade during .sgf file drag)
        ctx.setStrokeColor(isDragHighlighted ? StudioTheme.jade.cgColor : boardBorderColor().cgColor)
        ctx.setLineWidth(isDragHighlighted ? 3.0 : 1.5)
        ctx.addPath(boardPath)
        ctx.strokePath()

        // 2. Grid lines (support cropped sub-region with stub extensions on interior cut edges)
        let stub = geo.step * 0.34
        let extLeft: CGFloat = geo.minX > 0 ? stub : 0
        let extRight: CGFloat = geo.maxX < boardSize - 1 ? stub : 0
        let extTop: CGFloat = geo.minY > 0 ? stub : 0
        let extBottom: CGFloat = geo.maxY < boardSize - 1 ? stub : 0

        ctx.setStrokeColor(gridLineColor().cgColor)
        ctx.setLineWidth(0.95)
        for y in geo.minY...geo.maxY {
            let pStart = geo.point(x: geo.minX, y: y)
            let pEnd = geo.point(x: geo.maxX, y: y)
            ctx.move(to: CGPoint(x: pStart.x - extLeft, y: pStart.y))
            ctx.addLine(to: CGPoint(x: pEnd.x + extRight, y: pEnd.y))
        }
        for x in geo.minX...geo.maxX {
            let pStart = geo.point(x: x, y: geo.minY)
            let pEnd = geo.point(x: x, y: geo.maxY)
            ctx.move(to: CGPoint(x: pStart.x, y: pStart.y - extTop))
            ctx.addLine(to: CGPoint(x: pEnd.x, y: pEnd.y + extBottom))
        }
        ctx.strokePath()

        // Thicker outer border only on true board edges
        ctx.setStrokeColor(gridOuterEdgeColor().cgColor)
        ctx.setLineWidth(1.6)
        let tl = geo.point(x: geo.minX, y: geo.minY)
        let br = geo.point(x: geo.maxX, y: geo.maxY)
        if geo.minY == 0 {
            ctx.move(to: CGPoint(x: tl.x - extLeft, y: tl.y))
            ctx.addLine(to: CGPoint(x: br.x + extRight, y: tl.y))
        }
        if geo.maxY == boardSize - 1 {
            ctx.move(to: CGPoint(x: tl.x - extLeft, y: br.y))
            ctx.addLine(to: CGPoint(x: br.x + extRight, y: br.y))
        }
        if geo.minX == 0 {
            ctx.move(to: CGPoint(x: tl.x, y: tl.y - extTop))
            ctx.addLine(to: CGPoint(x: tl.x, y: br.y + extBottom))
        }
        if geo.maxX == boardSize - 1 {
            ctx.move(to: CGPoint(x: br.x, y: tl.y - extTop))
            ctx.addLine(to: CGPoint(x: br.x, y: br.y + extBottom))
        }
        ctx.strokePath()

        // 3. Coordinate labels
        if coordinateStyle != .none {
            let colLetters = Array("ABCDEFGHJKLMNOPQRST")
            let labelSize = max(8, min(12, geo.step * 0.30))
            let attrs = CanvasText.attributes(
                size: labelSize,
                weight: .semibold,
                kind: .monospaced,
                color: coordinateLabelColor()
            )
            for x in geo.minX...geo.maxX {
                let text: String
                if coordinateStyle == .numeric {
                    text = "\(x + 1)"
                } else {
                    text = x < colLetters.count ? String(colLetters[x]) : "\(x + 1)"
                }
                let s = text as NSString
                let sz = s.size(withAttributes: attrs)
                let p = geo.point(x: x, y: geo.minY)
                s.draw(at: CGPoint(x: p.x - sz.width / 2, y: rect.minY + geo.margin * 0.40 - sz.height / 2), withAttributes: attrs)
            }
            for y in geo.minY...geo.maxY {
                let text = coordinateStyle == .numeric ? "\(y + 1)" : "\(boardSize - y)"
                let r = text as NSString
                let rsz = r.size(withAttributes: attrs)
                let p = geo.point(x: geo.minX, y: y)
                r.draw(at: CGPoint(x: rect.minX + geo.margin * 0.40 - rsz.width / 2, y: p.y - rsz.height / 2), withAttributes: attrs)
            }
        }

        // 4. Star points (Hoshi)
        let starCoords: [Int] = (boardSize == 19) ? [3, 9, 15] : (boardSize == 13 ? [3, 6, 9] : [2, 4, 6])
        let starRadius = max(2.4, min(4.2, geo.step * 0.12))
        ctx.setFillColor(gridOuterEdgeColor().cgColor)
        for sx in starCoords where sx >= geo.minX && sx <= geo.maxX {
            for sy in starCoords where sy >= geo.minY && sy <= geo.maxY {
                let c = geo.point(x: sx, y: sy)
                ctx.fillEllipse(in: CGRect(x: c.x - starRadius, y: c.y - starRadius, width: starRadius * 2, height: starRadius * 2))
            }
        }

        // 5a. Precompute hover candidate so per-candidate ownership preview can dynamically override territory overlay
        let isPlacementMode = (onSelectIntersection != nil && nextStoneColor != nil && !isSelectingAnalysisRegion)
        let visibleCandidates: [AICandidateMove] = (pendingConfirmCoord != nil || submittingMovePreview != nil)
            ? []
            : aiCandidates.filter { !$0.isPass && !isOccupiedIntersection(x: $0.x, y: $0.y) }

        let hoveredCandidate: AICandidateMove? = {
            guard let hover = hoverCoord else { return nil }
            return visibleCandidates.first { $0.x == hover.x && $0.y == hover.y }
        }()

        let shouldShowHoverPV: Bool = {
            guard let hoveredCandidate, !hoveredCandidate.pv.isEmpty else { return false }
            switch hoverPVMode {
            case .automatic: return true
            case .optionKey: return isOptionKeyPressed
            case .disabled: return false
            }
        }()

        // When hovering a candidate with per-move ownership (includeMovesOwnership), preview its post-move territory
        let effectiveTerritoryOverlay: [[GoStoneColor?]]? = {
            if shouldShowHoverPV, let moveOwn = hoveredCandidate?.ownershipGrid {
                return moveOwn.map { row in
                    row.map { val -> GoStoneColor? in
                        if val >= 0.55 { return .black }
                        if val <= -0.55 { return .white }
                        return nil
                    }
                }
            }
            return territoryOverlay
        }()

        // 5b. Optional ownership uncertainty (stdev) heatmap — marks unsettled / life-and-death hot zones
        if let stdevGrid = ownershipStdevGrid {
            let cell = geo.step * 0.78
            for y in geo.minY...min(geo.maxY, stdevGrid.count - 1) {
                for x in geo.minX...min(geo.maxX, stdevGrid[y].count - 1) {
                    let s = stdevGrid[y][x]
                    guard s >= 0.32 else { continue }
                    let intensity = CGFloat(min(1.0, max(0.0, (s - 0.32) / 0.55)))
                    let c = geo.point(x: x, y: y)
                    let r = CGRect(x: c.x - cell / 2, y: c.y - cell / 2, width: cell, height: cell)
                    let path = CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)
                    ctx.setFillColor(NSColor.systemPurple.withAlphaComponent(0.10 + intensity * 0.28).cgColor)
                    ctx.addPath(path)
                    ctx.fillPath()
                }
            }
        }

        // 5c. Optional neural network policy prior heatmap (on empty intersections)
        if let policy = policyGrid {
            let maxProb = policy.flatMap { $0 }.max() ?? 0.0
            if maxProb > 0.005 {
                for y in geo.minY...min(geo.maxY, policy.count - 1) {
                    for x in geo.minX...min(geo.maxX, policy[y].count - 1) {
                        if isOccupiedIntersection(x: x, y: y) { continue }
                        let p = policy[y][x]
                        guard p >= 0.006 else { continue }
                        let norm = sqrt(min(1.0, p / max(0.12, maxProb)))
                        let c = geo.point(x: x, y: y)
                        let r = geo.step * CGFloat(0.18 + norm * 0.28)
                        let circle = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                        let color = (p >= maxProb * 0.6)
                            ? StudioTheme.vermilion
                            : (p >= 0.05 ? StudioTheme.amber : StudioTheme.indigo)
                        ctx.setFillColor(color.withAlphaComponent(CGFloat(0.16 + norm * 0.42)).cgColor)
                        ctx.fillEllipse(in: circle)
                        if p >= 0.04, !visibleCandidates.contains(where: { $0.x == x && $0.y == y }) {
                            let label = String(format: "%.0f", p * 100.0) as NSString
                            let attrs = CanvasText.attributes(
                                size: max(7, r * 0.72),
                                weight: .semibold,
                                kind: .monospacedDigits,
                                color: NSColor.white.withAlphaComponent(0.92)
                            )
                            let sz = label.size(withAttributes: attrs)
                            label.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: attrs)
                        }
                    }
                }
            }
        }

        // 5d. Optional territory ownership markers (skip occupied or pending-confirm intersections)
        if let territory = effectiveTerritoryOverlay {
            let sq = geo.step * 0.34
            for y in geo.minY...min(geo.maxY, territory.count - 1) {
                for x in geo.minX...min(geo.maxX, territory[y].count - 1) {
                    guard let owner = territory[y][x] else { continue }
                    if isOccupiedIntersection(x: x, y: y) { continue }
                    let c = geo.point(x: x, y: y)
                    let sqRect = CGRect(x: c.x - sq / 2, y: c.y - sq / 2, width: sq, height: sq)
                    let sqPath = CGPath(roundedRect: sqRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
                    if owner == .black {
                        ctx.setFillColor(NSColor.black.withAlphaComponent(0.62).cgColor)
                        ctx.addPath(sqPath)
                        ctx.fillPath()
                    } else {
                        ctx.setFillColor(NSColor.white.withAlphaComponent(0.88).cgColor)
                        ctx.addPath(sqPath)
                        ctx.fillPath()
                        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
                        ctx.setLineWidth(0.75)
                        ctx.addPath(sqPath)
                        ctx.strokePath()
                    }
                }
            }
        }

        let stoneRadius = geo.step * 0.468

        // 6. Stones (committed board state)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let blackColors: [CGColor] = (appearanceTheme == .minimalVector)
            ? [NSColor(white: 0.14, alpha: 1).cgColor, NSColor(white: 0.08, alpha: 1).cgColor]
            : [NSColor(white: 0.34, alpha: 1).cgColor, NSColor(white: 0.11, alpha: 1).cgColor, NSColor(white: 0.03, alpha: 1).cgColor]
        let whiteColors: [CGColor] = (appearanceTheme == .minimalVector)
            ? [NSColor(white: 0.98, alpha: 1).cgColor, NSColor(white: 0.93, alpha: 1).cgColor]
            : [NSColor(white: 1.0, alpha: 1).cgColor, NSColor(white: 0.92, alpha: 1).cgColor, NSColor(white: 0.78, alpha: 1).cgColor]
        let locs: [CGFloat] = (appearanceTheme == .minimalVector) ? [0, 1] : [0, 0.55, 1]
        let blackGrad = CGGradient(colorsSpace: colorSpace, colors: blackColors as CFArray, locations: locs)
        let whiteGrad = CGGradient(colorsSpace: colorSpace, colors: whiteColors as CFArray, locations: locs)

        for y in geo.minY...min(geo.maxY, board.count - 1) {
            for x in geo.minX...min(geo.maxX, board[y].count - 1) {
                guard let stone = board[y][x] else { continue }
                let c = geo.point(x: x, y: y)
                let stoneRect = CGRect(x: c.x - stoneRadius, y: c.y - stoneRadius, width: stoneRadius * 2, height: stoneRadius * 2)

                // Soft grounded shadow
                if appearanceTheme != .minimalVector {
                    ctx.setFillColor(NSColor.black.withAlphaComponent(appearanceTheme == .darkSlate ? 0.38 : 0.28).cgColor)
                    ctx.fillEllipse(in: stoneRect.offsetBy(dx: 1.4, dy: 1.8))
                }

                // Stone fill
                ctx.saveGState()
                ctx.addEllipse(in: stoneRect)
                ctx.clip()
                let highlight = CGPoint(x: c.x - stoneRadius * 0.32, y: c.y - stoneRadius * 0.32)
                if let grad = (stone == .black ? blackGrad : whiteGrad) {
                    ctx.drawRadialGradient(
                        grad,
                        startCenter: highlight,
                        startRadius: 1,
                        endCenter: c,
                        endRadius: stoneRadius * 1.42,
                        options: [.drawsAfterEndLocation]
                    )
                }
                ctx.restoreGState()

                if stone == .white {
                    ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.28).cgColor)
                    ctx.setLineWidth(0.8)
                    ctx.strokeEllipse(in: stoneRect)
                } else if appearanceTheme == .darkSlate {
                    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
                    ctx.setLineWidth(0.75)
                    ctx.strokeEllipse(in: stoneRect)
                }

                let isLastMove = (lastMoveCoord?.x == x && lastMoveCoord?.y == y)
                let varNum: Int? = {
                    guard let vg = variationMoveNumbers, y < vg.count, x < vg[y].count else { return nil }
                    return vg[y][x]
                }()
                let mainNum: Int? = {
                    guard let mg = moveNumbers, y < mg.count, x < mg[y].count else { return nil }
                    return mg[y][x]
                }()

                if let vNum = varNum {
                    // Distinct variation move badge (always shown while trying variations)
                    let numStr = "\(vNum)" as NSString
                    let fontSize = max(7.5, stoneRadius * (vNum >= 100 ? 0.72 : 0.90))
                    let textColor: NSColor = isLastMove
                        ? StudioTheme.vermilion
                        : (stone == .black ? NSColor(srgbRed: 0.56, green: 0.85, blue: 1.0, alpha: 1) : StudioTheme.indigo)
                    let numAttrs = CanvasText.attributes(
                        size: fontSize,
                        weight: .heavy,
                        kind: .monospacedDigits,
                        color: textColor
                    )
                    let sz = numStr.size(withAttributes: numAttrs)
                    numStr.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: numAttrs)
                } else if let num = mainNum {
                    let numStr = "\(num)" as NSString
                    let fontSize = max(7.5, stoneRadius * (num >= 100 ? 0.74 : 0.92))
                    let textColor: NSColor = isLastMove
                        ? StudioTheme.vermilion
                        : (stone == .black ? NSColor.white.withAlphaComponent(0.94) : NSColor.black.withAlphaComponent(0.88))
                    let numAttrs = CanvasText.attributes(
                        size: fontSize,
                        weight: .bold,
                        kind: .monospacedDigits,
                        color: textColor
                    )
                    let sz = numStr.size(withAttributes: numAttrs)
                    numStr.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: numAttrs)
                } else if isLastMove {
                    let markerR = stoneRadius * 0.36
                    let markerRect = CGRect(x: c.x - markerR, y: c.y - markerR, width: markerR * 2, height: markerR * 2)
                    ctx.setStrokeColor(StudioTheme.vermilion.cgColor)
                    ctx.setLineWidth(2.2)
                    ctx.strokeEllipse(in: markerRect)
                }

                // Dead-stone X marker (KataGo ownership / offline final_status_list dead)
                if !deadStonePoints.isEmpty && deadStonePoints.contains(GoBoardPoint(x: x, y: y)) {
                    let cross = stoneRadius * 0.44
                    ctx.saveGState()
                    ctx.setStrokeColor(StudioTheme.vermilion.withAlphaComponent(0.92).cgColor)
                    ctx.setLineWidth(2.2)
                    ctx.setLineCap(.round)
                    ctx.move(to: CGPoint(x: c.x - cross, y: c.y - cross))
                    ctx.addLine(to: CGPoint(x: c.x + cross, y: c.y + cross))
                    ctx.move(to: CGPoint(x: c.x + cross, y: c.y - cross))
                    ctx.addLine(to: CGPoint(x: c.x - cross, y: c.y + cross))
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }
        }

        // 7b. Pending move confirmation indicator (two-click confirm mode) & optimistic submitting stone
        if let submitting = submittingMovePreview,
           geo.contains(x: submitting.x, y: submitting.y),
           submitting.y >= 0, submitting.y < board.count,
           submitting.x >= 0, submitting.x < board[submitting.y].count,
           board[submitting.y][submitting.x] == nil {
            let c = geo.point(x: submitting.x, y: submitting.y)
            let stoneRect = CGRect(x: c.x - stoneRadius, y: c.y - stoneRadius, width: stoneRadius * 2, height: stoneRadius * 2)
            let fill = (submitting.color == .black)
                ? NSColor(white: 0.10, alpha: 0.86)
                : NSColor(white: 0.97, alpha: 0.94)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: stoneRect)
            ctx.setStrokeColor(StudioTheme.jade.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: stoneRect)
        } else if let pending = pendingConfirmCoord,
                  geo.contains(x: pending.x, y: pending.y),
                  let nextColor = nextStoneColor {
            let c = geo.point(x: pending.x, y: pending.y)
            let stoneRect = CGRect(x: c.x - stoneRadius, y: c.y - stoneRadius, width: stoneRadius * 2, height: stoneRadius * 2)
            let fill = (nextColor == .black) ? NSColor.black.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.78)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: stoneRect)
            ctx.setStrokeColor(StudioTheme.vermilion.cgColor)
            ctx.setLineWidth(2.2)
            ctx.strokeEllipse(in: stoneRect)
        }

        // 7c. Optional SGF node markup (`TR`, `SQ`, `CR`, `LB`)
        if !nodeMarkup.isEmpty {
            func markupStrokeColor(x: Int, y: Int) -> NSColor {
                if y >= 0, y < board.count, x >= 0, x < board[y].count, let stone = board[y][x] {
                    return stone == .black
                        ? NSColor.white.withAlphaComponent(0.94)
                        : NSColor(white: 0.10, alpha: 0.92)
                }
                return appearanceTheme == .darkSlate
                    ? NSColor(white: 0.92, alpha: 0.92)
                    : StudioTheme.indigo
            }

            func clearEmptyBackground(at c: CGPoint, radius: CGFloat, x: Int, y: Int) {
                let hasStone = (y >= 0 && y < board.count && x >= 0 && x < board[y].count && board[y][x] != nil)
                if !hasStone {
                    let bgRect = CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)
                    ctx.setFillColor(boardBaseFillColor().withAlphaComponent(0.92).cgColor)
                    ctx.fillEllipse(in: bgRect)
                }
            }

            let markR = stoneRadius * 0.56
            let lineW = max(1.6, geo.step * 0.068)

            // Triangles (TR)
            for pt in nodeMarkup.triangles where geo.contains(x: pt.x, y: pt.y) {
                let c = geo.point(x: pt.x, y: pt.y)
                clearEmptyBackground(at: c, radius: markR * 1.15, x: pt.x, y: pt.y)
                ctx.saveGState()
                ctx.setStrokeColor(markupStrokeColor(x: pt.x, y: pt.y).cgColor)
                ctx.setLineWidth(lineW)
                ctx.setLineJoin(.round)
                let top = CGPoint(x: c.x, y: c.y - markR)
                let bl = CGPoint(x: c.x - markR * 0.88, y: c.y + markR * 0.72)
                let br = CGPoint(x: c.x + markR * 0.88, y: c.y + markR * 0.72)
                ctx.move(to: top)
                ctx.addLine(to: br)
                ctx.addLine(to: bl)
                ctx.closePath()
                ctx.strokePath()
                ctx.restoreGState()
            }

            // Squares (SQ)
            for pt in nodeMarkup.squares where geo.contains(x: pt.x, y: pt.y) {
                let c = geo.point(x: pt.x, y: pt.y)
                clearEmptyBackground(at: c, radius: markR * 1.1, x: pt.x, y: pt.y)
                let side = markR * 1.52
                let sq = CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side)
                ctx.saveGState()
                ctx.setStrokeColor(markupStrokeColor(x: pt.x, y: pt.y).cgColor)
                ctx.setLineWidth(lineW)
                ctx.stroke(sq)
                ctx.restoreGState()
            }

            // Circles (CR)
            for pt in nodeMarkup.circles where geo.contains(x: pt.x, y: pt.y) {
                let c = geo.point(x: pt.x, y: pt.y)
                clearEmptyBackground(at: c, radius: markR * 1.1, x: pt.x, y: pt.y)
                let cr = CGRect(x: c.x - markR, y: c.y - markR, width: markR * 2, height: markR * 2)
                ctx.saveGState()
                ctx.setStrokeColor(markupStrokeColor(x: pt.x, y: pt.y).cgColor)
                ctx.setLineWidth(lineW)
                ctx.strokeEllipse(in: cr)
                ctx.restoreGState()
            }

            // Text Labels (LB)
            for lb in nodeMarkup.labels where geo.contains(x: lb.point.x, y: lb.point.y) {
                let c = geo.point(x: lb.point.x, y: lb.point.y)
                clearEmptyBackground(at: c, radius: stoneRadius * 0.78, x: lb.point.x, y: lb.point.y)
                let text = String(lb.text.prefix(3)) as NSString
                let fontSize = text.length > 1 ? max(8, stoneRadius * 0.78) : max(9, stoneRadius * 1.05)
                let attrs = CanvasText.attributes(
                    size: fontSize,
                    weight: .bold,
                    kind: .monospacedDigits,
                    color: markupStrokeColor(x: lb.point.x, y: lb.point.y)
                )
                let sz = text.size(withAttributes: attrs)
                text.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: attrs)
            }
        }

        // 8. Optional AI candidate markers (KataGo / JueYi)
        // Encodes relative score loss (emerald/indigo/amber/vermilion), visit-share confidence opacity & arc,
        // and deterministic Policy-vs-Search diagnostic badges (tesuji ★ / trap warning !).
        let resolvedCandidateColor = aiCandidatesColor ?? nextStoneColor
        let badgeRingColor: NSColor = (resolvedCandidateColor == .black)
            ? NSColor(white: 0.08, alpha: 0.88)
            : NSColor.white.withAlphaComponent(0.94)

        let effectiveInsights: [CandidateInsight] = {
            if !aiCandidateInsights.isEmpty {
                return aiCandidateInsights
            }
            guard !visibleCandidates.isEmpty else { return [] }
            let sumVisits = max(1, visibleCandidates.reduce(0) { $0 + max(0, $1.visits) })
            return CandidateInsightAnalyzer.analyze(
                candidates: visibleCandidates,
                currentPlayer: resolvedCandidateColor ?? .black,
                rootVisits: sumVisits,
                policyGrid: policyGrid
            )
        }()
        let insightByID: [String: CandidateInsight] = Dictionary(
            uniqueKeysWithValues: effectiveInsights.map { ($0.candidate.id, $0) }
        )

        func candidateFillColor(for cand: AICandidateMove, insight: CandidateInsight?) -> NSColor {
            guard let insight else {
                return cand.rank == 1 ? StudioTheme.jade : (cand.rank == 2 ? StudioTheme.indigo : StudioTheme.amber)
            }
            switch insight.lossTier {
            case .best: return StudioTheme.jade
            case .good: return StudioTheme.indigo
            case .slightLoss: return StudioTheme.amber
            case .mistake: return StudioTheme.vermilion
            @unknown default:
                return cand.rank == 1 ? StudioTheme.jade : StudioTheme.amber
            }
        }

        for cand in visibleCandidates {
            guard geo.contains(x: cand.x, y: cand.y) else { continue }
            let isHovered = (hoveredCandidate?.x == cand.x && hoveredCandidate?.y == cand.y)
            // During active placement (without Option-held PV preview), yield the hovered intersection
            // so the user's own placement ghost stone renders cleanly on top without obstruction.
            if isHovered && isPlacementMode && !shouldShowHoverPV { continue }

            let insight = insightByID[cand.id]
            let c = geo.point(x: cand.x, y: cand.y)
            let r: CGFloat = isPlacementMode
                ? stoneRadius * 0.68
                : stoneRadius * (isHovered ? 0.86 : 0.76)
            let badgeRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            let fill = candidateFillColor(for: cand, insight: insight)
            let visitShare = CGFloat(insight?.visitShare ?? (cand.rank == 1 ? 1.0 : 0.5))
            let confidenceScale = 0.44 + 0.56 * sqrt(max(0.0, min(1.0, visitShare)))
            let baseAlpha: CGFloat = isPlacementMode ? 0.72 : 0.88
            let fillAlpha: CGFloat = isHovered ? 0.94 : max(0.38, min(0.92, baseAlpha * confidenceScale))

            ctx.setFillColor(fill.withAlphaComponent(fillAlpha).cgColor)
            ctx.fillEllipse(in: badgeRect)
            ctx.setStrokeColor(badgeRingColor.withAlphaComponent(isHovered ? 0.96 : max(0.45, confidenceScale)).cgColor)
            ctx.setLineWidth(isPlacementMode ? 1.4 : (isHovered ? 2.2 : 1.5))
            ctx.strokeEllipse(in: badgeRect)

            // Subtle outer visit-share confidence arc for non-saturated candidates during inspection
            if !isPlacementMode && visitShare > 0.05 && visitShare < 0.98 {
                let startAngle = -CGFloat.pi / 2
                let endAngle = startAngle + CGFloat.pi * 2 * visitShare
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.88).cgColor)
                ctx.setLineWidth(1.8)
                ctx.addArc(center: c, radius: r + 1.2, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                ctx.strokePath()
                ctx.restoreGState()
            }

            let pct = String(format: "%.0f", cand.winRatePercent) as NSString
            let pctAttrs = CanvasText.attributes(
                size: max(7.5, r * 0.78),
                weight: .bold,
                kind: .monospacedDigits,
                color: NSColor.white.withAlphaComponent(isHovered ? 1.0 : max(0.76, confidenceScale))
            )
            let sz = pct.size(withAttributes: pctAttrs)
            pct.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: pctAttrs)

            // Policy-vs-Search diagnostic corner pip (tesuji ★ / trap warning !)
            if let tag = insight?.tag, (tag == .tesuji || tag == .trapWarning) {
                let pipR = max(3.8, r * 0.34)
                let pipCenter = CGPoint(x: c.x + r * 0.68, y: c.y - r * 0.68)
                let pipRect = CGRect(x: pipCenter.x - pipR, y: pipCenter.y - pipR, width: pipR * 2, height: pipR * 2)
                let pipColor: NSColor = (tag == .tesuji)
                    ? NSColor(srgbRed: 0.96, green: 0.74, blue: 0.12, alpha: 0.98)
                    : StudioTheme.vermilion
                ctx.saveGState()
                ctx.setFillColor(pipColor.cgColor)
                ctx.fillEllipse(in: pipRect)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: pipRect)
                let glyph = (tag == .tesuji ? "★" : "!") as NSString
                let glyphAttrs = CanvasText.attributes(
                    size: max(6.5, pipR * 1.4),
                    weight: .heavy,
                    kind: .system,
                    color: NSColor.white
                )
                let gsz = glyph.size(withAttributes: glyphAttrs)
                glyph.draw(at: CGPoint(x: pipCenter.x - gsz.width / 2, y: pipCenter.y - gsz.height / 2), withAttributes: glyphAttrs)
                ctx.restoreGState()
            }
        }

        // 8b. Hover placement ghost stone (always above candidate markers when not expanding PV)
        if isPlacementMode,
           !shouldShowHoverPV,
           let hover = hoverCoord,
           geo.contains(x: hover.x, y: hover.y),
           !isOccupiedIntersection(x: hover.x, y: hover.y),
           let nextColor = nextStoneColor {
            let c = geo.point(x: hover.x, y: hover.y)
            let ghostRect = CGRect(x: c.x - stoneRadius, y: c.y - stoneRadius, width: stoneRadius * 2, height: stoneRadius * 2)
            let fill = (nextColor == .black)
                ? NSColor.black.withAlphaComponent(0.42)
                : NSColor.white.withAlphaComponent(0.66)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: ghostRect)

            if let hc = hoveredCandidate {
                let rankColor = candidateFillColor(for: hc, insight: insightByID[hc.id])
                ctx.setStrokeColor(rankColor.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(2.1)
                ctx.strokeEllipse(in: ghostRect)

                let pct = String(format: "%.0f", hc.winRatePercent) as NSString
                let pctAttrs = CanvasText.attributes(
                    size: max(7.5, stoneRadius * 0.64),
                    weight: .bold,
                    kind: .monospacedDigits,
                    color: nextColor == .black ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.84)
                )
                let sz = pct.size(withAttributes: pctAttrs)
                pct.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: pctAttrs)
            } else {
                ctx.setStrokeColor(StudioTheme.jade.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(1.3)
                ctx.strokeEllipse(in: ghostRect)
            }
        }

        // 9. Hover PV (Principal Variation) ghost sequence with pvVisits confidence encoding
        // In active placement mode (`hoverPVMode == .optionKey`), only expands when holding Option (⌥).
        if shouldShowHoverPV, let hovered = hoveredCandidate, !hovered.pv.isEmpty {
            let hoveredInsight = insightByID[hovered.id]
            let stepConfs = hoveredInsight?.pvStepConfidences ?? []
            var pvColor = resolvedCandidateColor ?? .black
            var usedCoords = Set<Int>()
            for (idx, gtp) in hovered.pv.prefix(max(1, pvMaxLength)).enumerated() {
                defer { pvColor = pvColor.opposite }
                guard let pt = GoBoardPoint.fromGTP(gtp, boardSize: boardSize),
                      geo.contains(x: pt.x, y: pt.y),
                      !isOccupiedIntersection(x: pt.x, y: pt.y) else { continue }
                let key = pt.y * 32 + pt.x
                guard !usedCoords.contains(key) else { continue }
                usedCoords.insert(key)

                let conf = CGFloat(idx < stepConfs.count ? stepConfs[idx] : (idx == 0 ? 1.0 : 0.72))
                let c = geo.point(x: pt.x, y: pt.y)
                let pvRect = CGRect(x: c.x - stoneRadius, y: c.y - stoneRadius, width: stoneRadius * 2, height: stoneRadius * 2)
                let alpha: CGFloat = idx == 0 ? 0.88 : max(0.36, min(0.84, 0.30 + 0.54 * conf))
                let fillColor = (pvColor == .black)
                    ? NSColor(white: 0.12, alpha: alpha)
                    : NSColor(white: 0.97, alpha: alpha)
                ctx.setFillColor(fillColor.cgColor)
                ctx.fillEllipse(in: pvRect)
                ctx.saveGState()
                let strokeColor = (idx == 0)
                    ? candidateFillColor(for: hovered, insight: hoveredInsight).withAlphaComponent(0.94)
                    : StudioTheme.jade.withAlphaComponent(max(0.40, 0.30 + 0.62 * conf))
                ctx.setStrokeColor(strokeColor.cgColor)
                ctx.setLineWidth(idx == 0 ? 2.1 : (conf >= 0.72 ? 1.5 : 1.1))
                if idx > 0 {
                    if conf < 0.48 {
                        ctx.setLineDash(phase: 0, lengths: [2.0, 3.0])
                    } else if conf < 0.72 {
                        ctx.setLineDash(phase: 0, lengths: [4.0, 2.2])
                    }
                }
                ctx.strokeEllipse(in: pvRect)
                ctx.restoreGState()

                let stepStr = "\(idx + 1)" as NSString
                let textAlpha = idx == 0 ? 1.0 : max(0.55, conf)
                let stepAttrs = CanvasText.attributes(
                    size: max(8, stoneRadius * 0.84),
                    weight: .bold,
                    kind: .monospacedDigits,
                    color: (pvColor == .black ? NSColor.white : NSColor.black).withAlphaComponent(textAlpha)
                )
                let sz = stepStr.size(withAttributes: stepAttrs)
                stepStr.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), withAttributes: stepAttrs)
            }
        }

        // 10. Active regional analysis bounding box (`allowMoves`) or live drag marquee
        let activeBox: BoardRegionCrop? = {
            if isSelectingAnalysisRegion, let start = dragRegionStart, let cur = dragRegionCurrent {
                return BoardRegionCrop(
                    minX: min(start.x, cur.x),
                    maxX: max(start.x, cur.x),
                    minY: min(start.y, cur.y),
                    maxY: max(start.y, cur.y)
                )
            }
            return analysisRegionRect
        }()
        if let box = activeBox {
            let pTL = geo.point(x: max(geo.minX, box.minX), y: max(geo.minY, box.minY))
            let pBR = geo.point(x: min(geo.maxX, box.maxX), y: min(geo.maxY, box.maxY))
            let pad = geo.step * 0.48
            let boxRect = CGRect(
                x: pTL.x - pad,
                y: pTL.y - pad,
                width: max(geo.step, pBR.x - pTL.x + pad * 2),
                height: max(geo.step, pBR.y - pTL.y + pad * 2)
            )
            let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.saveGState()
            ctx.setFillColor(StudioTheme.jade.withAlphaComponent(isSelectingAnalysisRegion ? 0.14 : 0.06).cgColor)
            ctx.addPath(boxPath)
            ctx.fillPath()
            ctx.setStrokeColor(StudioTheme.jade.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(isSelectingAnalysisRegion ? 2.2 : 1.8)
            ctx.setLineDash(phase: 0, lengths: [6, 3.5])
            ctx.addPath(boxPath)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 11. Selecting-region hint pill, hovered Policy-vs-Search diagnostic pill, or PASS AI recommendation pill
        if isSelectingAnalysisRegion {
            drawTopPillBanner(
                in: ctx,
                boardRect: rect,
                text: "拖拽框选局部计算区域（单击自动选 5×5 局部）",
                fillColor: StudioTheme.jade
            )
        } else if let hovered = hoveredCandidate,
                  let insight = insightByID[hovered.id],
                  (insight.tag == .tesuji || insight.tag == .trapWarning) {
            let coord = hovered.coordLabel(boardSize: boardSize)
            let badge = insight.tag.displayBadge ?? ""
            let banner = "\(coord) · \(badge)：\(insight.shortExplanation)"
            let fill = (insight.tag == .tesuji) ? StudioTheme.jade : StudioTheme.vermilion
            drawTopPillBanner(in: ctx, boardRect: rect, text: banner, fillColor: fill)
        } else if let passCand = aiCandidates.first(where: { $0.isPass }) {
            let rankTag = passCand.rank == 1 ? "AI 首选停着 (PASS)" : "AI 候选 #\(passCand.rank) 停着 (PASS)"
            let label = String(format: "%@ · 胜率 %.1f%%", rankTag, passCand.winRatePercent)
            drawTopPillBanner(
                in: ctx,
                boardRect: rect,
                text: label,
                fillColor: passCand.rank == 1 ? StudioTheme.jade : StudioTheme.amber
            )
        }
    }

    private func drawTopPillBanner(in ctx: CGContext, boardRect: CGRect, text: String, fillColor: NSColor) {
        let ns = text as NSString
        let attrs = CanvasText.attributes(size: 10.5, weight: .semibold, kind: .system, color: .white)
        let sz = ns.size(withAttributes: attrs)
        let pillW = sz.width + 18
        let pillH = sz.height + 8
        let pillRect = CGRect(
            x: boardRect.midX - pillW / 2,
            y: boardRect.minY + 6,
            width: pillW,
            height: pillH
        )
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(fillColor.withAlphaComponent(0.92).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ns.draw(at: CGPoint(x: pillRect.minX + 9, y: pillRect.minY + 4), withAttributes: attrs)
        ctx.restoreGState()
    }

    // MARK: - Theme Palette Helpers

    private func boardBaseFillColor() -> NSColor {
        switch appearanceTheme {
        case .classicKaya: return StudioTheme.kayaMid
        case .darkSlate: return NSColor(srgbRed: 0.16, green: 0.18, blue: 0.21, alpha: 1)
        case .minimalVector: return NSColor(srgbRed: 0.94, green: 0.93, blue: 0.89, alpha: 1)
        }
    }

    private func boardBorderColor() -> NSColor {
        switch appearanceTheme {
        case .classicKaya: return StudioTheme.kayaStroke
        case .darkSlate: return NSColor.white.withAlphaComponent(0.16)
        case .minimalVector: return NSColor.black.withAlphaComponent(0.22)
        }
    }

    private func gridLineColor() -> NSColor {
        switch appearanceTheme {
        case .classicKaya: return NSColor.black.withAlphaComponent(0.76)
        case .darkSlate: return NSColor.white.withAlphaComponent(0.32)
        case .minimalVector: return NSColor.black.withAlphaComponent(0.68)
        }
    }

    private func gridOuterEdgeColor() -> NSColor {
        switch appearanceTheme {
        case .classicKaya: return NSColor.black.withAlphaComponent(0.88)
        case .darkSlate: return NSColor.white.withAlphaComponent(0.55)
        case .minimalVector: return NSColor.black.withAlphaComponent(0.86)
        }
    }

    private func coordinateLabelColor() -> NSColor {
        switch appearanceTheme {
        case .classicKaya: return NSColor(srgbRed: 0.27, green: 0.18, blue: 0.08, alpha: 0.72)
        case .darkSlate: return NSColor.white.withAlphaComponent(0.52)
        case .minimalVector: return NSColor.black.withAlphaComponent(0.55)
        }
    }

    private func drawBoardSurface(in ctx: CGContext, rect: CGRect) {
        switch appearanceTheme {
        case .classicKaya:
            let woodColors = [
                NSColor(srgbRed: 0.93, green: 0.78, blue: 0.50, alpha: 1).cgColor,
                NSColor(srgbRed: 0.86, green: 0.68, blue: 0.39, alpha: 1).cgColor,
                NSColor(srgbRed: 0.80, green: 0.60, blue: 0.30, alpha: 1).cgColor,
            ]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: woodColors as CFArray, locations: [0, 0.55, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
            }
            ctx.setStrokeColor(NSColor(srgbRed: 0.54, green: 0.35, blue: 0.13, alpha: 0.065).cgColor)
            ctx.setLineWidth(1.1)
            for i in 1..<28 {
                let y = rect.minY + rect.height * (CGFloat(i) / 28.0)
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            ctx.strokePath()

        case .darkSlate:
            let slateColors = [
                NSColor(srgbRed: 0.18, green: 0.20, blue: 0.24, alpha: 1).cgColor,
                NSColor(srgbRed: 0.13, green: 0.15, blue: 0.18, alpha: 1).cgColor,
            ]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: slateColors as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
            }

        case .minimalVector:
            ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.94, blue: 0.90, alpha: 1).cgColor)
            ctx.fill(rect)
        }
    }
}
