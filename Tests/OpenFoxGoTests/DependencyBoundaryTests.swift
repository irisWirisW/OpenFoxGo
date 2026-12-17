import Foundation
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
}
