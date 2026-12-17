import AppKit
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct PlayerClockBarTests {
    @Test("The summary tracks the selected turn and keeps both values from the same analysis")
    func followsPosition() async {
        let app = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        app.context.autoAnalyzeEveryMove = false
        let session = app.context.sdk.makeLiveGameSession(localUID: 9)
        var snapshot = await session.currentSnapshot()
        snapshot.phase = .spectating
        snapshot.isSpectatingSession = true
        snapshot.moves = [
            GoMove(index: 1, color: .black, x: 3, y: 3),
            GoMove(index: 2, color: .white, x: 15, y: 15),
        ]
        let live = FineArtWinRateNotify(round: 2, blackWinRateRaw: 6240, score: 1.8)
        snapshot.latestWinRate = live
        snapshot.winRateHistory = [live]
        app.play.applyLiveSnapshot(snapshot)
        #expect(app.play.displayedPositionSummary == PositionSummary(blackWinRate: 62.4, blackLead: 1.8))

        app.play.inspectPlayTurn(1)
        #expect(app.play.displayedPositionSummary == nil)
        let remote = RemoteStepEvaluation(
            turnNumber: 1, blackWinRatePercent: 35, blackScoreLead: -3.5,
            blackPoints: 0, whitePoints: 0, territoryGrid: nil
        )
        app.play.playMoveAnalyses[1] = MoveStepAnalysis(
            turnNumber: 1, boardSize: 19, move: snapshot.moves[0], remote: remote
        )
        #expect(app.play.displayedPositionSummary == PositionSummary(blackWinRate: 35, blackLead: -3.5))
        app.play.playMoveAnalyses[1]?.local = LocalKataGoAnalysisResult(
            queryID: "test", turnNumber: 1, boardSize: 19, currentPlayer: .white,
            blackWinRatePercent: 55, blackScoreLead: 0.8, visits: 100, candidates: [], ownershipGrid: nil
        )
        #expect(app.play.displayedPositionSummary == PositionSummary(blackWinRate: 55, blackLead: 0.8))
        app.play.inspectPlayTurn(nil)
        #expect(app.play.displayedPositionSummary == PositionSummary(blackWinRate: 62.4, blackLead: 1.8))
    }

    @Test("Win rates are complementary and the lead is shown from the correct side")
    func summaryText() {
        let view = PositionSummaryView()
        func labels() -> Set<String> {
            Set(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue })
        }
        view.update(PositionSummary(blackWinRate: 42.25, blackLead: -1.5))
        #expect(labels() == ["黑胜率 42.3%", "白胜率 57.7%", "白领先 1.5 目"])
        view.update(PositionSummary(blackWinRate: 100, blackLead: 12))
        #expect(labels() == ["黑胜率 100.0%", "白胜率 0.0%", "黑领先 12.0 目"])
        view.update(PositionSummary(blackWinRate: 50, blackLead: -0.01))
        #expect(labels().contains("双方持平"))
        view.update(nil)
        #expect(labels() == ["黑胜率 —", "白胜率 —", "目差 —"])
    }

    @Test("Long names and byo-yomi fit side by side at the inspector width")
    func equalClocks() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 332, height: 145))
        let bar = PlayerClockBarView()
        host.addAutoLayoutSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            bar.topAnchor.constraint(equalTo: host.topAnchor),
        ])
        let clock = GoPlayerClock(uid: 1, jushiSeconds: 0, dumiaoNum: 2, dumiaoTime: 9, dumiaoPerPeriod: 30)
        bar.blackSeat.update(name: "测试非常长的棋手名称", rank: "九段", isMe: true,
                             captures: 23, isActive: true, clock: clock)
        bar.whiteSeat.update(name: "白方", rank: "", isMe: false, captures: 0, isActive: false, clock: nil)
        host.layoutSubtreeIfNeeded()
        let black = bar.blackSeat.convert(bar.blackSeat.bounds, to: bar)
        let white = bar.whiteSeat.convert(bar.whiteSeat.bounds, to: bar)
        #expect(black.width > 0 && black.width == white.width)
        #expect(black.maxX < white.minX && black.minY == white.minY)
        #expect(white.maxX == host.bounds.width)
        #expect(bar.summary.frame.maxY < black.minY)
        #expect(bar.summary.frame.width == host.bounds.width)
    }
}
