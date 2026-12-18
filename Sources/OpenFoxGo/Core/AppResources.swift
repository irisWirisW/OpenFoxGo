import Foundation

/// Safe runtime resource lookup that works across both packaged `OpenFoxGo.app` bundles
/// (where SwiftPM resource bundles live inside `Contents/Resources/`) and `swift run` / `swift test`
/// builds (where the resource bundle sits next to the executable or `.xctest` bundle).
///
/// SwiftPM's synthesized `Bundle.module` only checks `Bundle.main.bundleURL` (the `.app` root,
/// not `Contents/Resources/`) and the compile-time build directory before calling `fatalError`,
/// which crashes `.app` bundles built on CI or another machine. Always use `AppResources` instead.
package enum AppResources {
    package static let resourceBundleName = "OpenFoxGo_OpenFoxGoDesktop.bundle"

    private final class BundleToken {}

    package static func resourceBundle(
        mainBundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        moduleAnchorBundle: Bundle = Bundle(for: BundleToken.self)
    ) -> Bundle? {
        let candidateURLs: [URL] = [
            // 1. Standard macOS .app bundle: OpenFoxGo.app/Contents/Resources/OpenFoxGo_OpenFoxGoDesktop.bundle
            mainBundle.resourceURL?.appendingPathComponent(resourceBundleName),
            // 2. Top-level bundle root (flat layout)
            mainBundle.bundleURL.appendingPathComponent(resourceBundleName),
            // 3. Sibling of the running executable (swift run)
            executableURL?.deletingLastPathComponent().appendingPathComponent(resourceBundleName),
            // 4. Inside or adjacent to the module's anchor bundle (swift test .xctest)
            moduleAnchorBundle.resourceURL?.appendingPathComponent(resourceBundleName),
            moduleAnchorBundle.bundleURL.deletingLastPathComponent().appendingPathComponent(resourceBundleName),
        ].compactMap { $0 }

        var seen = Set<String>()
        for url in candidateURLs {
            let standardized = url.standardizedFileURL.path
            guard seen.insert(standardized).inserted else { continue }
            if let bundle = Bundle(url: url) {
                return bundle
            }
        }
        return nil
    }

    package static func url(
        forResource name: String,
        withExtension ext: String?,
        mainBundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        moduleAnchorBundle: Bundle = Bundle(for: BundleToken.self)
    ) -> URL? {
        if let bundle = resourceBundle(
            mainBundle: mainBundle,
            executableURL: executableURL,
            moduleAnchorBundle: moduleAnchorBundle
        ), let url = bundle.url(forResource: name, withExtension: ext) {
            return url
        }
        return mainBundle.url(forResource: name, withExtension: ext)
    }
}
