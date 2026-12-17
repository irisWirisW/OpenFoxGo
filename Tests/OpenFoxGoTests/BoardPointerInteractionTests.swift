import AppKit
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct BoardPointerInteractionTests {
    private let center = CGPoint(x: 200, y: 200)
    private let outside = CGPoint(x: -10, y: -10)

    private func makeBoard() -> GoBoardCanvasView {
        let view = GoBoardCanvasView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        view.nextStoneColor = .black
        return view
    }

    private func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
    }

    @Test("Release on the same intersection commits once, even through a clock refresh")
    func releaseToPlay() throws {
        let view = makeBoard()
        var points: [GoBoardPoint] = []
        view.onSelectIntersection = { points.append(GoBoardPoint(x: $0, y: $1)) }
        view.mouseDown(with: try event(.leftMouseDown, at: center))
        #expect(points.isEmpty)
        view.configure(board: view.board, nextStoneColor: .black)
        view.mouseUp(with: try event(.leftMouseUp, at: CGPoint(x: 201, y: 202)))
        view.mouseUp(with: try event(.leftMouseUp, at: center))
        #expect(points == [GoBoardPoint(x: 9, y: 9)])
    }

    @Test("Moving away cancels even if the cursor returns to the original point")
    func dragToCancel() throws {
        let view = makeBoard()
        view.onSelectIntersection = { _, _ in Issue.record("Cancelled gesture placed a stone") }
        view.mouseDown(with: try event(.leftMouseDown, at: outside))
        view.mouseUp(with: try event(.leftMouseUp, at: center))
        view.mouseDown(with: try event(.leftMouseDown, at: center))
        view.mouseUp(with: try event(.leftMouseUp, at: CGPoint(x: 218, y: 200)))
        view.mouseDown(with: try event(.leftMouseDown, at: center))
        view.mouseDragged(with: try event(.leftMouseDragged, at: outside))
        view.mouseUp(with: try event(.leftMouseUp, at: center))
    }

    @Test("Position, turn, mode or input changes invalidate an in-progress click")
    func invalidatedClick() throws {
        let view = makeBoard()
        let reject: (Int, Int) -> Void = { _, _ in Issue.record("Stale click placed a stone") }
        view.onSelectIntersection = reject
        let down = try event(.leftMouseDown, at: center)
        let up = try event(.leftMouseUp, at: center)
        view.mouseDown(with: down)
        view.board[0][0] = .white
        view.mouseUp(with: up)
        view.mouseDown(with: down)
        view.nextStoneColor = .white
        view.mouseUp(with: up)
        view.mouseDown(with: down)
        view.onSelectIntersection = nil
        view.onSelectIntersection = reject
        view.mouseUp(with: up)
        view.mouseDown(with: down)
        view.isSelectingAnalysisRegion = true
        view.isSelectingAnalysisRegion = false
        view.mouseUp(with: up)
    }

    @Test("Pending confirmation remains clickable, occupied and submitted points do not")
    func confirmation() throws {
        let view = makeBoard()
        var count = 0
        view.onSelectIntersection = { _, _ in count += 1 }
        let down = try event(.leftMouseDown, at: center)
        let up = try event(.leftMouseUp, at: center)
        view.pendingConfirmCoord = (9, 9)
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        #expect(count == 1)
        view.pendingConfirmCoord = nil
        view.submittingMovePreview = BoardStonePreview(x: 9, y: 9, color: .black)
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        view.submittingMovePreview = nil
        view.board[9][9] = .black
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        #expect(count == 1)
    }

    @Test("Analysis region dragging never places a stone")
    func regionSelection() throws {
        let view = makeBoard()
        view.onSelectIntersection = { _, _ in Issue.record("Region selection placed a stone") }
        var region: BoardRegionCrop?
        view.onSelectAnalysisRegion = { region = $0 }
        view.isSelectingAnalysisRegion = true
        view.mouseDown(with: try event(.leftMouseDown, at: center))
        let end = CGPoint(x: 236, y: 200)
        view.mouseDragged(with: try event(.leftMouseDragged, at: end))
        view.mouseUp(with: try event(.leftMouseUp, at: end))
        #expect(region == BoardRegionCrop(minX: 9, maxX: 11, minY: 9, maxY: 9))
    }
}
