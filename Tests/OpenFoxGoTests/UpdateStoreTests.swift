import CryptoKit
import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

private final class MockUpdateNetworkClient: UpdateNetworkClient, @unchecked Sendable {
    private let lock = NSLock()
    var responses: [String: (Data, Int)] = [:]
    var failingFetchURLs: Set<String> = []
    var failingDownloadURLs: Set<String> = []
    var downloadPayload: Data = Data()
    private(set) var fetchedURLs: [URL] = []
    private(set) var downloadedURLs: [URL] = []

    func fetchData(from url: URL) async throws -> (Data, Int) {
        let (shouldFail, response): (Bool, (Data, Int)?) = lock.withLock {
            fetchedURLs.append(url)
            return (failingFetchURLs.contains(url.absoluteString), responses[url.absoluteString])
        }
        if shouldFail {
            throw URLError(.timedOut)
        }
        if let response {
            return response
        }
        return (Data(), 404)
    }

    func downloadFile(
        from url: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        let (shouldFail, data): (Bool, Data) = lock.withLock {
            downloadedURLs.append(url)
            return (failingDownloadURLs.contains(url.absoluteString), downloadPayload)
        }
        if shouldFail {
            throw URLError(.timedOut)
        }

        let total = Int64(data.count)
        progress(total / 2, total)
        progress(total, total)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenFoxGo-Download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("OpenFoxGo-Update.zip")
        try data.write(to: file)
        return file
    }
}

private final class MockUpdateInstallExecutor: UpdateInstallExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var installedTargets: [(zip: URL, target: URL, bundleID: String)] = []

    func installZipAndScheduleRelaunch(
        zipFileURL: URL,
        targetAppURL: URL,
        expectedBundleIdentifier: String
    ) async throws {
        lock.withLock {
            installedTargets.append((zipFileURL, targetAppURL, expectedBundleIdentifier))
        }
    }
}

@MainActor
private func makeTestContext(preferences: SavedDemoCredentials = SavedDemoCredentials()) -> AppContext {
    let sdk = YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test-device-id"))
    return AppContext(sdk: sdk, preferences: preferences, sound: nil, savePreferences: { _ in })
}

struct UpdateStoreTests {
    @Test("SemanticVersion parses and compares according to SemVer 2.0 precedence")
    func semanticVersionOrdering() throws {
        let v010 = try #require(SemanticVersion(string: "v0.1.0"))
        let v010NoPrefix = try #require(SemanticVersion(string: "0.1.0+build.42"))
        let v020Beta1 = try #require(SemanticVersion(string: "v0.2.0-beta.1"))
        let v020Beta2 = try #require(SemanticVersion(string: "v0.2.0-beta.2"))
        let v020Beta10 = try #require(SemanticVersion(string: "v0.2.0-beta.10"))
        let v020 = try #require(SemanticVersion(string: "v0.2.0"))
        let v100 = try #require(SemanticVersion(string: "1.0"))

        #expect(v010 == v010NoPrefix)
        #expect(v010 < v020Beta1)
        #expect(v020Beta1 < v020Beta2)
        #expect(v020Beta2 < v020Beta10)
        #expect(v020Beta10 < v020)
        #expect(v020 < v100)

        #expect(SemanticVersion(string: "") == nil)
        #expect(SemanticVersion(string: "not-a-version") == nil)
        #expect(SemanticVersion(string: "v1.2.3-") == nil)
    }

    @Test("SHA256SUMS.txt parser handles standard and binary formats and verifies file digest")
    func sha256ParsingAndHashing() throws {
        let payload = Data("openfoxgo-test-archive-payload".utf8)
        let expectedHex = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let otherHex = String(repeating: "a", count: 64)

        let sumsText = """
        # Release checksums
        \(expectedHex.uppercased())  OpenFoxGo-0.2.0-macOS-arm64.zip
        \(otherHex) *./OpenFoxGo-0.2.0-macOS-arm64.dmg
        malformed line ignored
        """
        let parsed = UpdateStore.parseSHA256Sums(sumsText)
        #expect(parsed["OpenFoxGo-0.2.0-macOS-arm64.zip"] == expectedHex)
        #expect(parsed["OpenFoxGo-0.2.0-macOS-arm64.dmg"] == otherHex)
        #expect(parsed.count == 2)

        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("sha-test-\(UUID().uuidString).bin")
        try payload.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let computed = try UpdateStore.sha256Hex(ofFile: tempFile)
        #expect(computed == expectedHex)
    }

    @Test("Trusted download URL policy enforces HTTPS on GitHub domains only")
    func trustedDownloadURLPolicy() {
        #expect(UpdateStore.isTrustedDownloadURL(URL(string: "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/OpenFoxGo-0.2.0-macOS-arm64.zip")!))
        #expect(UpdateStore.isTrustedDownloadURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/foo.zip")!))
        #expect(UpdateStore.isTrustedDownloadURL(URL(string: "https://release-assets.githubusercontent.com/bar.zip")!))

        #expect(!UpdateStore.isTrustedDownloadURL(URL(string: "http://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/foo.zip")!))
        #expect(!UpdateStore.isTrustedDownloadURL(URL(string: "https://evil-github.com/foo.zip")!))
        #expect(!UpdateStore.isTrustedDownloadURL(URL(string: "https://example.com/OpenFoxGo.zip")!))
    }

    @Test("GitHub release JSON matches architecture-specific zip asset and SHA256SUMS.txt")
    func parseGitHubReleaseJSON() throws {
        let json = """
        {
          "tag_name": "v0.2.0",
          "name": "OpenFoxGo v0.2.0",
          "body": "- 新增自动更新\\n- 修复若干界面问题",
          "html_url": "https://github.com/irisWirisW/OpenFoxGo/releases/tag/v0.2.0",
          "published_at": "2026-12-17T10:00:00Z",
          "prerelease": false,
          "assets": [
            {
              "name": "OpenFoxGo-0.2.0-macOS-arm64.dmg",
              "browser_download_url": "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/OpenFoxGo-0.2.0-macOS-arm64.dmg",
              "size": 12000000
            },
            {
              "name": "OpenFoxGo-0.2.0-macOS-arm64.zip",
              "browser_download_url": "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/OpenFoxGo-0.2.0-macOS-arm64.zip",
              "size": 11000000
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/SHA256SUMS.txt",
              "size": 256
            }
          ]
        }
        """

        let armRelease = try UpdateStore.parseGitHubReleaseJSON(Data(json.utf8), targetArch: "arm64")
        #expect(armRelease.version == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(armRelease.zipAsset?.name == "OpenFoxGo-0.2.0-macOS-arm64.zip")
        #expect(armRelease.dmgAsset?.name == "OpenFoxGo-0.2.0-macOS-arm64.dmg")
        #expect(armRelease.checksumsAsset?.name == "SHA256SUMS.txt")
        #expect(armRelease.releaseNotes.contains("新增自动更新"))

        let intelRelease = try UpdateStore.parseGitHubReleaseJSON(Data(json.utf8), targetArch: "x86_64")
        #expect(intelRelease.zipAsset == nil)
    }

    @Test("Install mode detects writable bundle, unwritable/translocated bundle, and dev build")
    func resolveInstallMode() {
        let appURL = URL(fileURLWithPath: "/Applications/OpenFoxGo.app")
        #expect(UpdateStore.resolveInstallMode(bundleURL: appURL, isWritable: { _ in true }) == .inPlaceBundle(appURL: appURL))
        #expect(UpdateStore.resolveInstallMode(bundleURL: appURL, isWritable: { _ in false }) == .unwritableBundle(appURL: appURL))

        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/ABC/d/OpenFoxGo.app")
        #expect(UpdateStore.resolveInstallMode(bundleURL: translocated, isWritable: { _ in true }) == .unwritableBundle(appURL: translocated))

        let devURL = URL(fileURLWithPath: "/tmp/project/.build/debug")
        #expect(UpdateStore.resolveInstallMode(bundleURL: devURL, isWritable: { _ in true }) == .developmentBuild)
    }

    @Test("Full update flow verifies SHA-256, invokes installer, and triggers relaunch")
    @MainActor
    func endToEndVerifiedInstallFlow() async throws {
        let zipPayload = Data("valid-zip-binary-content".utf8)
        let validHash = SHA256.hash(data: zipPayload).map { String(format: "%02x", $0) }.joined()

        let apiURL = "https://api.github.com/repos/irisWirisW/OpenFoxGo/releases/latest"
        let zipURL = "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/OpenFoxGo-0.2.0-macOS-arm64.zip"
        let sumsURL = "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/SHA256SUMS.txt"

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "OpenFoxGo v0.2.0",
          "body": "Release notes",
          "html_url": "https://github.com/irisWirisW/OpenFoxGo/releases/tag/v0.2.0",
          "assets": [
            { "name": "OpenFoxGo-0.2.0-macOS-arm64.zip", "browser_download_url": "\(zipURL)", "size": \(zipPayload.count) },
            { "name": "SHA256SUMS.txt", "browser_download_url": "\(sumsURL)", "size": 128 }
          ]
        }
        """

        let network = MockUpdateNetworkClient()
        network.responses[apiURL] = (Data(releaseJSON.utf8), 200)
        network.responses[sumsURL] = (Data("\(validHash)  OpenFoxGo-0.2.0-macOS-arm64.zip\n".utf8), 200)
        network.downloadPayload = zipPayload

        let installer = MockUpdateInstallExecutor()
        var terminated = false
        let appURL = URL(fileURLWithPath: "/Applications/OpenFoxGo.app")

        let store = UpdateStore(
            context: makeTestContext(),
            repository: "irisWirisW/OpenFoxGo",
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            currentArchitecture: "arm64",
            installMode: .inPlaceBundle(appURL: appURL),
            network: network,
            installExecutor: installer,
            terminateApp: { terminated = true }
        )

        await store.checkForUpdates(userInitiated: true)
        guard case .available(let release) = store.state else {
            Issue.record("Expected .available state, got \(store.state)")
            return
        }
        #expect(release.version == SemanticVersion(major: 0, minor: 2, patch: 0))

        await store.performDownloadAndInstall(release)
        #expect(store.state == .readyToRelaunch(release))
        #expect(terminated)
        #expect(installer.installedTargets.count == 1)
        #expect(installer.installedTargets.first?.target == appURL)
        #expect(installer.installedTargets.first?.bundleID == UpdateStore.expectedBundleIdentifier)
    }

    @Test("Tampered download fails SHA-256 verification and never executes installer")
    @MainActor
    func tamperedArchiveRejected() async {
        let zipPayload = Data("corrupted-or-tampered-bytes".utf8)
        let wrongHash = String(repeating: "0", count: 64)

        let apiURL = "https://api.github.com/repos/irisWirisW/OpenFoxGo/releases/latest"
        let zipURL = "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/OpenFoxGo-0.2.0-macOS-arm64.zip"
        let sumsURL = "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/SHA256SUMS.txt"

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "OpenFoxGo v0.2.0",
          "html_url": "https://github.com/irisWirisW/OpenFoxGo/releases/tag/v0.2.0",
          "assets": [
            { "name": "OpenFoxGo-0.2.0-macOS-arm64.zip", "browser_download_url": "\(zipURL)", "size": \(zipPayload.count) },
            { "name": "SHA256SUMS.txt", "browser_download_url": "\(sumsURL)", "size": 128 }
          ]
        }
        """

        let network = MockUpdateNetworkClient()
        network.responses[apiURL] = (Data(releaseJSON.utf8), 200)
        network.responses[sumsURL] = (Data("\(wrongHash)  OpenFoxGo-0.2.0-macOS-arm64.zip\n".utf8), 200)
        network.downloadPayload = zipPayload

        let installer = MockUpdateInstallExecutor()
        var terminated = false

        let store = UpdateStore(
            context: makeTestContext(),
            repository: "irisWirisW/OpenFoxGo",
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            currentArchitecture: "arm64",
            installMode: .inPlaceBundle(appURL: URL(fileURLWithPath: "/Applications/OpenFoxGo.app")),
            network: network,
            installExecutor: installer,
            terminateApp: { terminated = true }
        )

        await store.checkForUpdates(userInitiated: true)
        guard case .available(let release) = store.state else {
            Issue.record("Expected .available")
            return
        }

        await store.performDownloadAndInstall(release)
        if case .failed(let msg) = store.state {
            #expect(msg.contains("SHA-256"))
        } else {
            Issue.record("Expected .failed state on SHA-256 mismatch, got \(store.state)")
        }
        #expect(installer.installedTargets.isEmpty)
        #expect(!terminated)
    }

    @Test("Skipped version is suppressed on silent launch check but shown on manual check")
    @MainActor
    func skippedVersionAndLaunchThrottle() async {
        let apiURL = "https://api.github.com/repos/irisWirisW/OpenFoxGo/releases/latest"
        let releaseJSON = """
        {
          "tag_name": "v0.3.0",
          "name": "OpenFoxGo v0.3.0",
          "html_url": "https://github.com/irisWirisW/OpenFoxGo/releases/tag/v0.3.0",
          "assets": []
        }
        """

        let network = MockUpdateNetworkClient()
        network.responses[apiURL] = (Data(releaseJSON.utf8), 200)

        var prefs = SavedDemoCredentials()
        prefs.autoCheckUpdatesOnLaunch = true
        prefs.skippedUpdateVersion = "0.3.0"
        prefs.lastUpdateCheckTimestamp = 0

        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let store = UpdateStore(
            context: makeTestContext(preferences: prefs),
            repository: "irisWirisW/OpenFoxGo",
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            currentArchitecture: "arm64",
            installMode: .developmentBuild,
            network: network,
            now: { fixedNow }
        )

        // 1. Silent check suppresses skipped version 0.3.0
        await store.checkForUpdates(userInitiated: false)
        #expect(store.state == .idle)
        #expect(network.fetchedURLs.count == 1)

        // 2. Second silent check within 12 hours is throttled (no extra network call)
        await store.checkForUpdates(userInitiated: false)
        #expect(network.fetchedURLs.count == 1)

        // 3. Manual check always shows the release even if previously skipped
        await store.checkForUpdates(userInitiated: true)
        if case .available(let release) = store.state {
            #expect(release.version == SemanticVersion(major: 0, minor: 3, patch: 0))
        } else {
            Issue.record("Expected manual check to show skipped release, got \(store.state)")
        }
        #expect(network.fetchedURLs.count == 2)
    }

    @Test("Up-to-date check reports .upToDate when remote version is not newer")
    @MainActor
    func upToDateCheck() async {
        let apiURL = "https://api.github.com/repos/irisWirisW/OpenFoxGo/releases/latest"
        let releaseJSON = """
        {
          "tag_name": "v0.1.0",
          "name": "OpenFoxGo v0.1.0",
          "html_url": "https://github.com/irisWirisW/OpenFoxGo/releases/tag/v0.1.0",
          "assets": []
        }
        """

        let network = MockUpdateNetworkClient()
        network.responses[apiURL] = (Data(releaseJSON.utf8), 200)

        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let store = UpdateStore(
            context: makeTestContext(),
            repository: "irisWirisW/OpenFoxGo",
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            currentArchitecture: "arm64",
            installMode: .developmentBuild,
            network: network,
            now: { fixedNow }
        )

        await store.checkForUpdates(userInitiated: true)
        #expect(store.state == .upToDate(checkedAt: fixedNow))
    }

    @Test("Metadata and download automatically fall back to domestic GitHub proxies when direct GitHub fails")
    @MainActor
    func proxyFallbackEndToEnd() async {
        let zipPayload = Data("proxied-zip-content".utf8)
        let validHash = SHA256.hash(data: zipPayload).map { String(format: "%02x", $0) }.joined()

        let apiURL = "https://api.github.com/repos/irisWirisW/OpenFoxGo/releases/latest"
        let manifestURL = "https://github.com/irisWirisW/OpenFoxGo/releases/latest/download/latest.json"
        let zipURL = "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/OpenFoxGo-0.2.0-macOS-arm64.zip"
        let sumsURL = "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/SHA256SUMS.txt"

        let proxy1 = "https://ghfast.top/"
        let proxy2 = "https://gh-proxy.com/"

        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "OpenFoxGo v0.2.0",
          "html_url": "https://github.com/irisWirisW/OpenFoxGo/releases/tag/v0.2.0",
          "assets": [
            { "name": "OpenFoxGo-0.2.0-macOS-arm64.zip", "browser_download_url": "\(zipURL)", "size": \(zipPayload.count) },
            { "name": "SHA256SUMS.txt", "browser_download_url": "\(sumsURL)", "size": 128 }
          ]
        }
        """

        let network = MockUpdateNetworkClient()
        // Direct GitHub + first proxy time out; second proxy succeeds.
        network.failingFetchURLs = [apiURL, manifestURL, "\(proxy1)\(manifestURL)"]
        network.responses["\(proxy2)\(manifestURL)"] = (Data(releaseJSON.utf8), 200)
        network.responses["\(proxy2)\(sumsURL)"] = (Data("\(validHash)  OpenFoxGo-0.2.0-macOS-arm64.zip\n".utf8), 200)
        network.downloadPayload = zipPayload

        let installer = MockUpdateInstallExecutor()
        var terminated = false
        let store = UpdateStore(
            context: makeTestContext(),
            repository: "irisWirisW/OpenFoxGo",
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            currentArchitecture: "arm64",
            installMode: .inPlaceBundle(appURL: URL(fileURLWithPath: "/Applications/OpenFoxGo.app")),
            proxyPrefixes: [proxy1, proxy2],
            network: network,
            installExecutor: installer,
            terminateApp: { terminated = true }
        )

        await store.checkForUpdates(userInitiated: true)
        guard case .available(let release) = store.state else {
            Issue.record("Expected proxy fallback to find v0.2.0, got \(store.state)")
            return
        }
        #expect(store.activeSourceLabel == "加速节点（gh-proxy.com）")

        await store.performDownloadAndInstall(release)
        #expect(store.state == .readyToRelaunch(release))
        #expect(terminated)
        // Winning proxy should be tried first for the zip download without wasting time on direct first.
        #expect(network.downloadedURLs.first?.absoluteString == "\(proxy2)\(zipURL)")
    }

    @Test("All direct and proxy sources failing reports clear unavailable error")
    @MainActor
    func allSourcesUnavailableReportsClearError() async {
        let apiURL = "https://api.github.com/repos/irisWirisW/OpenFoxGo/releases/latest"
        let manifestURL = "https://github.com/irisWirisW/OpenFoxGo/releases/latest/download/latest.json"
        let proxy1 = "https://ghfast.top/"

        let network = MockUpdateNetworkClient()
        network.failingFetchURLs = [apiURL, manifestURL, "\(proxy1)\(manifestURL)"]

        let store = UpdateStore(
            context: makeTestContext(),
            repository: "irisWirisW/OpenFoxGo",
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            currentArchitecture: "arm64",
            installMode: .developmentBuild,
            proxyPrefixes: [proxy1],
            network: network
        )

        await store.checkForUpdates(userInitiated: true)
        if case .failed(let message) = store.state {
            #expect(message.contains("无法连接 GitHub 及国内加速节点"))
        } else {
            Issue.record("Expected .failed state when all sources fail, got \(store.state)")
        }
    }

    @Test("proxiedURL only wraps trusted GitHub URLs with HTTPS proxy prefixes")
    func proxiedURLSafety() {
        let validGitHub = URL(string: "https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/app.zip")!
        #expect(UpdateStore.proxiedURL(validGitHub, proxyPrefix: "https://ghfast.top")?.absoluteString
                == "https://ghfast.top/https://github.com/irisWirisW/OpenFoxGo/releases/download/v0.2.0/app.zip")
        #expect(UpdateStore.proxiedURL(validGitHub, proxyPrefix: "http://ghfast.top/") == nil)

        let untrusted = URL(string: "https://example.com/app.zip")!
        #expect(UpdateStore.proxiedURL(untrusted, proxyPrefix: "https://ghfast.top/") == nil)
    }
}
