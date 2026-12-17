import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
struct DesktopPolicyTests {
    @Test("Desktop banner selection hides unsupported categories and preserves server order")
    func visibleBanners() {
        let types: [HomePageBannerType] = [.generalWeb, .aiVs, .exerChallenge, .news, .aiCoachShop, .unknown]
        let banners = types.map { HomePageBannerItem(bannerType: $0) }
        let visible = CommunityStore.visibleBanners(banners)
        #expect(visible.map(\.bannerType) == [.generalWeb, .news, .unknown])
    }

    @Test("KataGo diagnostics use the configured step visit count within existing limits")
    func selfTestVisitLimits() {
        var config = LocalKataGoConfig()
        config.autoStepMaxVisits = 10
        #expect(DiagnosticsStore.selfTestVisits(for: config) == 40)
        config.autoStepMaxVisits = 220
        #expect(DiagnosticsStore.selfTestVisits(for: config) == 220)
        config.autoStepMaxVisits = 900
        #expect(DiagnosticsStore.selfTestVisits(for: config) == 400)
    }

    @Test("Diagnostic log filtering only considers the last 400 nonempty lines")
    func logTail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = await DiagnosticsStore.readLogTail(at: url, matching: nil)
        #expect(missing == nil)
        let content = "test old\n" + String(repeating: "line\n", count: 398) + "test 1\n\ntest 2\n"
        try content.write(to: url, atomically: true, encoding: .utf8)
        let hits = await DiagnosticsStore.readLogTail(at: url, matching: "test")
        #expect(hits == "test 1\ntest 2")
        let noHits = await DiagnosticsStore.readLogTail(at: url, matching: "absent")
        #expect(noHits == "")
    }
}
