import AppKit
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct PlayInteractionTests {
    private func makeStore() -> AppStore {
        let store = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        store.context.autoAnalyzeEveryMove = false
        return store
    }

    @Test("Board keys preserve system shortcuts and repeat only directional steps")
    func keys() {
        #expect(BoardNavigation.command(keyCode: 123, modifiers: [.function, .numericPad], isRepeat: true) == .step(-1))
        #expect(BoardNavigation.command(keyCode: 124, modifiers: [.shift], isRepeat: true) == .step(10))
        for modifier: NSEvent.ModifierFlags in [.control, .command, .option] {
            #expect(BoardNavigation.command(keyCode: 124, modifiers: modifier, isRepeat: false) == nil)
        }
        for key: UInt16 in [49, 53, 115, 119] {
            #expect(BoardNavigation.command(keyCode: key, modifiers: [], isRepeat: true) == nil)
        }
        #expect(BoardNavigation.command(keyCode: 49, modifiers: [], isRepeat: false) == .togglePlayback)
        #expect(BoardNavigation.command(keyCode: 53, modifiers: [], isRepeat: false) == .escape)
    }

    @Test("Undo cannot cancel the opening engine move or leave the engine without a turn")
    func engineOpening() {
        let play = makeStore().play
        play.localGTPMode = .aiBlack
        play.isLocalGTPThinking = true
        #expect(!play.canUndoSandboxMove)
        play.undoSandboxMove()
        #expect(play.isLocalGTPThinking)
        play.isLocalGTPThinking = false
        #expect(!play.canPlaySandboxMove)
        play.passSandbox()
        #expect(play.sandboxMoves.isEmpty)
        play.localGTPMode = .off
        play.playSandboxIntersection(x: 3, y: 3)
        play.localGTPMode = .aiBlack
        #expect(!play.canUndoSandboxMove)
        play.undoSandboxMove()
        #expect(play.canPlaySandboxMove)
        #expect(play.sandboxMoves.count == 1)
    }

    @Test("Undo during an engine reply cancels thinking and restores the human turn")
    func undoDuringReply() {
        let play = makeStore().play
        play.playSandboxIntersection(x: 4, y: 3)
        play.localGTPMode = .aiWhite
        play.isLocalGTPThinking = true
        #expect(play.canUndoSandboxMove)
        play.passSandbox()
        #expect(play.sandboxMoves.count == 1)
        play.undoSandboxMove()
        #expect(play.sandboxMoves.isEmpty)
        #expect(play.sandboxEngine.grid[3][4] == nil)
        #expect(!play.isLocalGTPThinking)
        #expect(play.canPlaySandboxMove)
    }

    @Test("A completed reply and the preceding human move undo as a pair")
    func undoPair() {
        let play = makeStore().play
        play.passSandbox()
        play.playSandboxIntersection(x: 3, y: 3)
        play.localGTPMode = .aiWhite
        play.undoSandboxMove()
        #expect(play.sandboxMoves.isEmpty)
        #expect(play.sandboxNextColor == .black)
        #expect(play.canPlaySandboxMove)
    }

    @Test("Escape cancels region selection before pending placement or history")
    func escapePriority() {
        let play = makeStore().play
        play.playMode = .livePlaying
        play.isSelectingPlayRegion = true
        play.pendingConfirmCoord = (2, 3)
        play.inspectedPlayTurn = 0
        #expect(play.navigatePlay(.escape))
        #expect(!play.isSelectingPlayRegion)
        #expect(play.pendingConfirmCoord != nil)
        #expect(play.navigatePlay(.escape))
        #expect(play.pendingConfirmCoord == nil)
        #expect(play.inspectedPlayTurn == 0)
        #expect(play.navigatePlay(.escape))
        #expect(play.inspectedPlayTurn == nil)
        #expect(!play.navigatePlay(.escape))
        #expect(!play.navigatePlay(.step(1)))
    }

    @Test("Spectating clamps steps and Escape returns to the live edge")
    func spectateNavigation() async {
        let store = makeStore()
        let session = store.context.sdk.makeLiveGameSession(localUID: 1)
        var snapshot = await session.currentSnapshot()
        snapshot.phase = .spectating
        snapshot.moves = [GoMove(index: 1, color: .black, x: 3, y: 3), GoMove(index: 2, color: .white, x: 4, y: 4)]
        let play = store.play
        play.applyLiveSnapshot(snapshot)
        play.navigatePlay(.step(-10))
        #expect(play.inspectedPlayTurn == 0)
        play.navigatePlay(.step(1))
        #expect(play.inspectedPlayTurn == 1)
        play.navigatePlay(.step(10))
        #expect(play.inspectedPlayTurn == nil)
        play.navigatePlay(.start)
        #expect(play.isSpectatingHistory)
        #expect(play.navigatePlay(.escape))
        #expect(!play.isSpectatingHistory)
        #expect(!play.navigatePlay(.escape))
    }
}
