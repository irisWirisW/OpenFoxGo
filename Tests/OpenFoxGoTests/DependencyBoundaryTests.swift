import Foundation
import OpenFoxGoDesktop
import Testing

struct DependencyBoundaryTests {
    private func checkSources(_ target: String, forbidden pattern: String, excludingCore: Bool = false) throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let root = sources.appendingPathComponent(target)
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let forbidden = try Regex(pattern)
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            if excludingCore && file.pathComponents.contains("Core") { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            checked += 1
            for (offset, line) in source.components(separatedBy: .newlines).enumerated() {
                guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { continue }
                if let match = line.firstMatch(of: forbidden) {
                    Issue.record("Unexpected dependency in \(file.lastPathComponent):\(offset + 1) \(match.0)")
                }
            }
        }
        #expect(checked > 0)
    }

    @Test("Desktop views go through stores for the SDK and local engines")
    func desktopAccess() throws {
        try checkSources("OpenFoxGo", forbidden: #"\bcontext\s*\.\s*(sdk|localKataGoAnalysis|localKataGoGTP)\b"#,
                         excludingCore: true)
    }

    @Test("Desktop play and review use the shared analysis input")
    func sharedInput() throws {
        try checkSources("OpenFoxGo", forbidden: #"\b(PositionalJudgementRequest|LocalKataGoAnalysisCache\.makeKey)\s*\("#)
    }

    @Test("Packaged app sources never call SwiftPM Bundle.module directly")
    func noDirectBundleModule() throws {
        try checkSources("OpenFoxGo", forbidden: #"\bBundle\s*\.\s*module\b"#)
    }

    @Test("AppResources resolves icons from a standalone .app/Contents/Resources bundle without a build directory")
    func packagedAppResourceResolution() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo-bundle-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let appURL = tempRoot.appendingPathComponent("OpenFoxGo.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        let resourceBundleURL = resourcesURL.appendingPathComponent(AppResources.resourceBundleName, isDirectory: true)
        try FileManager.default.createDirectory(at: resourceBundleURL, withIntermediateDirectories: true)

        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key>
            <string>com.openfoxgo.testapp</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
        </dict>
        </plist>
        """
        try infoPlist.write(to: contentsURL.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: resourceBundleURL.appendingPathComponent("AppIcon-Default.png"))

        let fakeMainBundle = try #require(Bundle(url: appURL))
        let missingExecutableURL = tempRoot.appendingPathComponent("nonexistent/OpenFoxGo")
        let resolvedURL = AppResources.url(
            forResource: "AppIcon-Default",
            withExtension: "png",
            mainBundle: fakeMainBundle,
            executableURL: missingExecutableURL,
            moduleAnchorBundle: fakeMainBundle
        )
        #expect(resolvedURL?.standardizedFileURL == resourceBundleURL.appendingPathComponent("AppIcon-Default.png").standardizedFileURL)

        // Missing resources degrade cleanly to nil instead of trapping.
        let missingURL = AppResources.url(
            forResource: "DoesNotExist",
            withExtension: "png",
            mainBundle: fakeMainBundle,
            executableURL: missingExecutableURL,
            moduleAnchorBundle: fakeMainBundle
        )
        #expect(missingURL == nil)
    }

    @Test("AppResources resolves bundled app icons in swift test builds")
    func testBuildResourceResolution() {
        #expect(AppResources.url(forResource: "AppIcon-Default", withExtension: "png") != nil)
        #expect(AppResources.url(forResource: "AppIcon-Dark", withExtension: "png") != nil)
        #expect(AppResources.url(forResource: "AppIcon", withExtension: "icns") != nil)
    }
}
