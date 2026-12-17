import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct ArchiveInteractionTests {
    private func makeArchive(_ sgf: String = "(;SZ[9];B[aa];W[bb];B[cc])") -> ArchiveStore {
        let store = AppStore(sdk: YehuGoSDK(), preferences: SavedDemoCredentials())
        store.context.autoAnalyzeEveryMove = false
        store.archive.loadCustomSGF(sgf, sourceTitle: "Local")
        return store.archive
    }

    @Test("No playback or movement for a setup-only record")
    func emptyRecord() {
        let archive = makeArchive("(;SZ[9]AB[dd])")
        #expect(!archive.canStepBackward)
        #expect(!archive.canStepForward)
        #expect(!archive.navigateArchive(.togglePlayback))
        #expect(!archive.navigateArchive(.end))
        #expect(archive.replayBoard[3][3] == .black)
    }

    @Test("Button and keyboard stepping respect both ends of the record")
    func stepBoundaries() {
        let archive = makeArchive()
        #expect(!archive.canStepForward)
        #expect(!archive.navigateArchive(.step(1)))
        #expect(archive.navigateArchive(.step(-10)))
        #expect(archive.currentMoveIndex == 0)
        #expect(!archive.canStepBackward)
        #expect(archive.canStepForward)
        #expect(!archive.navigateArchive(.start))
        #expect(archive.navigateArchive(.step(1)))
        #expect(archive.currentMoveIndex == 1)
        #expect(archive.navigateArchive(.step(10)))
        #expect(archive.currentMoveIndex == 3)
    }

    @Test("Manual seeks cancel autoplay and a canceled tick cannot change the new position")
    func pauseOnSeek() {
        let archive = makeArchive()
        #expect(archive.navigateArchive(.togglePlayback))
        #expect(archive.isAutoPlayingArchive)
        #expect(archive.currentMoveIndex == 0)
        archive.seekArchiveMove(1)
        #expect(!archive.isAutoPlayingArchive)
        archive.advanceArchivePlayback()
        #expect(archive.currentMoveIndex == 1)
        archive.navigateArchive(.togglePlayback)
        archive.navigateArchive(.step(1))
        #expect(!archive.isAutoPlayingArchive)
        #expect(archive.currentMoveIndex == 2)
    }

    @Test("Playback stops on the final move and restarts from the opening")
    func autoPlayToEnd() {
        let archive = makeArchive()
        archive.seekArchiveMove(2)
        archive.navigateArchive(.togglePlayback)
        archive.advanceArchivePlayback()
        #expect(!archive.isAutoPlayingArchive)
        #expect(archive.currentMoveIndex == 3)
        archive.navigateArchive(.togglePlayback)
        #expect(archive.currentMoveIndex == 0)
        #expect(archive.navigateArchive(.escape))
        #expect(!archive.isAutoPlayingArchive)
        #expect(!archive.navigateArchive(.escape))
    }

    @Test("Escape cancels region selection before restoring the main line")
    func escapeVariation() {
        let archive = makeArchive()
        archive.seekArchiveMove(1)
        archive.playArchiveVariationIntersection(x: 5, y: 5)
        archive.toggleSelectingArchiveRegion()
        #expect(archive.navigateArchive(.escape))
        #expect(!archive.isSelectingArchiveRegion)
        #expect(archive.isInArchiveVariation)
        #expect(archive.navigateArchive(.escape))
        #expect(!archive.isInArchiveVariation)
        #expect(archive.currentMoveIndex == 1)
        #expect(archive.replayBoard[5][5] == nil)
        #expect(archive.replayBoard[0][0] == .black)
    }
}
