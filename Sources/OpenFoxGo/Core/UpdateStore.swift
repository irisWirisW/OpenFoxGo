import AppKit
import CryptoKit
import Foundation

// MARK: - Semantic Version

/// SemVer 2.0.0 version representation supporting `v` prefixes, pre-release identifiers, and build metadata.
struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: [String]
    let buildMetadata: String?

    var description: String {
        let core = "\(major).\(minor).\(patch)"
        if prerelease.isEmpty {
            return core
        }
        return "\(core)-\(prerelease.joined(separator: "."))"
    }

    var displayTag: String { "v\(description)" }

    init(major: Int, minor: Int, patch: Int, prerelease: [String] = [], buildMetadata: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
        self.buildMetadata = buildMetadata
    }

    init?(string raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V")) ? String(trimmed.dropFirst()) : trimmed
        guard !stripped.isEmpty else { return nil }

        // Split optional build metadata (`+...`)
        let buildParts = stripped.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        let beforeBuild = String(buildParts[0])
        let buildMeta: String? = buildParts.count > 1 ? String(buildParts[1]) : nil
        if let buildMeta, buildMeta.isEmpty { return nil }

        // Split optional pre-release (`-...`)
        let preParts = beforeBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreString = String(preParts[0])
        let preList: [String]
        if preParts.count > 1 {
            let preRaw = String(preParts[1])
            guard !preRaw.isEmpty else { return nil }
            let ids = preRaw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard ids.allSatisfy({ !$0.isEmpty }) else { return nil }
            preList = ids
        } else {
            preList = []
        }

        let numbers = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 2 || numbers.count == 3 else { return nil }
        guard let maj = Int(numbers[0]), maj >= 0,
              let min = Int(numbers[1]), min >= 0 else { return nil }
        let pat: Int
        if numbers.count == 3 {
            guard let parsed = Int(numbers[2]), parsed >= 0 else { return nil }
            pat = parsed
        } else {
            pat = 0
        }

        self.major = maj
        self.minor = min
        self.patch = pat
        self.prerelease = preList
        self.buildMetadata = buildMeta
    }

    static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        lhs.major == rhs.major &&
            lhs.minor == rhs.minor &&
            lhs.patch == rhs.patch &&
            lhs.prerelease == rhs.prerelease
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
        hasher.combine(prerelease)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // Stable release has higher precedence than any pre-release of the same core version.
        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        let count = min(lhs.prerelease.count, rhs.prerelease.count)
        for idx in 0..<count {
            let a = lhs.prerelease[idx]
            let b = rhs.prerelease[idx]
            if a == b { continue }
            let aNum = Int(a)
            let bNum = Int(b)
            switch (aNum, bNum) {
            case let (la?, lb?):
                return la < lb
            case (.some, .none):
                // SemVer 2.0: numeric identifiers always have lower precedence than non-numeric.
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return a < b
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

// MARK: - Release Metadata & State Models

struct ReleaseAsset: Equatable, Sendable {
    let name: String
    let downloadURL: URL
    let size: Int64
}

struct AppReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: SemanticVersion
    let name: String
    let releaseNotes: String
    let htmlURL: URL
    let publishedAt: Date?
    let isPrerelease: Bool
    let zipAsset: ReleaseAsset?
    let dmgAsset: ReleaseAsset?
    let checksumsAsset: ReleaseAsset?
}

enum UpdateInstallMode: Equatable, Sendable {
    case inPlaceBundle(appURL: URL)
    case unwritableBundle(appURL: URL)
    case developmentBuild

    var supportsInPlaceInstall: Bool {
        if case .inPlaceBundle = self { return true }
        return false
    }
}

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(AppReleaseInfo)
    case downloading(AppReleaseInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(AppReleaseInfo)
    case installing(AppReleaseInfo)
    case readyToRelaunch(AppReleaseInfo)
    case failed(String)

    var activeRelease: AppReleaseInfo? {
        switch self {
        case .available(let r),
             .downloading(let r, _, _, _),
             .verifying(let r),
             .installing(let r),
             .readyToRelaunch(let r):
            return r
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing, .readyToRelaunch:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }
}

enum UpdateError: LocalizedError, Sendable {
    case invalidRepository
    case httpStatus(Int, String)
    case invalidReleasePayload(String)
    case untrustedDownloadURL(URL)
    case missingArchiveAsset(arch: String)
    case checksumEntryMissing(String)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case invalidExtractedBundle(String)
    case codeSignatureVerificationFailed(String)
    case installNotSupported(String)
    case allSourcesUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidRepository:
            return "更新仓库配置无效。"
        case .httpStatus(let code, let detail):
            if code == 403 {
                return "GitHub API 访问受限（HTTP 403，可能触发速率限制），请稍后再试。"
            }
            if code == 404 {
                return "尚未在 GitHub 发现已发布的正式版本（HTTP 404）。"
            }
            return "请求更新服务器失败（HTTP \(code)\(detail.isEmpty ? "" : "：\(detail)")）。"
        case .invalidReleasePayload(let detail):
            return "解析版本发布信息失败：\(detail)"
        case .untrustedDownloadURL(let url):
            return "已拦截不受信任的下载地址：\(url.absoluteString)"
        case .missingArchiveAsset(let arch):
            return "该版本未包含适用于 \(arch) 架构的 .zip 自动更新包，请前往 GitHub 发布页手动下载。"
        case .checksumEntryMissing(let name):
            return "SHA256SUMS.txt 中未找到 \(name) 的校验值，已取消安装以保证安全。"
        case .checksumMismatch(let expected, let actual):
            return "下载包 SHA-256 完整性校验失败（预期 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已终止安装。"
        case .extractionFailed(let detail):
            return "解压更新包失败：\(detail)"
        case .invalidExtractedBundle(let detail):
            return "更新包结构校验未通过：\(detail)"
        case .codeSignatureVerificationFailed(let detail):
            return "新版应用代码签名完整性检查未通过：\(detail)"
        case .installNotSupported(let reason):
            return reason
        case .allSourcesUnavailable(let stage):
            return "无法连接 GitHub 及国内加速节点\(stage)，请检查网络连接或稍后重试。"
        }
    }
}

// MARK: - Network & Install Abstractions (Injectable for Unit Testing)

protocol UpdateNetworkClient: Sendable {
    func fetchData(from url: URL) async throws -> (Data, Int)
    func downloadFile(
        from url: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL
}

protocol UpdateInstallExecutor: Sendable {
    func installZipAndScheduleRelaunch(
        zipFileURL: URL,
        targetAppURL: URL,
        expectedBundleIdentifier: String
    ) async throws
}

final class URLSessionUpdateNetworkClient: UpdateNetworkClient, @unchecked Sendable {
    private let userAgent: String

    init(userAgent: String) {
        self.userAgent = userAgent
    }

    func fetchData(from url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        } else {
            request.setValue("*/*", forHTTPHeaderField: "Accept")
        }
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, statusCode)
    }

    func downloadFile(
        from url: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        let delegate = DownloadSessionDelegate(progress: progress)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.install(continuation: continuation, session: session)
                task.resume()
            }
        } onCancel: {
            task.cancel()
            session.invalidateAndCancel()
        }
    }

    private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let progress: @Sendable (Int64, Int64) -> Void
        private var continuation: CheckedContinuation<URL, Error>?
        private var session: URLSession?
        private var finished = false

        init(progress: @escaping @Sendable (Int64, Int64) -> Void) {
            self.progress = progress
        }

        func install(continuation: CheckedContinuation<URL, Error>, session: URLSession) {
            lock.lock()
            self.continuation = continuation
            self.session = session
            lock.unlock()
        }

        private func finish(with result: Result<URL, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            let sess = session
            continuation = nil
            session = nil
            lock.unlock()

            sess?.finishTasksAndInvalidate()
            cont?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            progress(totalBytesWritten, totalBytesExpectedToWrite)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(with: .failure(UpdateError.httpStatus(http.statusCode, "下载更新包失败")))
                return
            }

            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenFoxGo-Download-\(UUID().uuidString)", isDirectory: true)
            let dest = tempRoot.appendingPathComponent(downloadTask.response?.suggestedFilename ?? "OpenFoxGo-Update.zip")
            do {
                try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: location, to: dest)
                finish(with: .success(dest))
            } catch {
                finish(with: .failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(with: .failure(error))
            }
        }
    }
}

struct DefaultUpdateInstallExecutor: UpdateInstallExecutor {
    func installZipAndScheduleRelaunch(
        zipFileURL: URL,
        targetAppURL: URL,
        expectedBundleIdentifier: String
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let stagingRoot = fm.temporaryDirectory
                .appendingPathComponent("OpenFoxGo-Stage-\(UUID().uuidString)", isDirectory: true)
            let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

            var shouldCleanupOnError = true
            defer {
                if shouldCleanupOnError {
                    try? fm.removeItem(at: stagingRoot)
                }
            }

            // 1. Extract zip with ditto (preserves macOS bundle permissions, symlinks, and extended metadata).
            let dittoResult = try runProcess(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", zipFileURL.path, extractDir.path]
            )
            guard dittoResult.status == 0 else {
                throw UpdateError.extractionFailed(dittoResult.stderr.isEmpty ? "ditto exit \(dittoResult.status)" : dittoResult.stderr)
            }

            // 2. Locate extracted OpenFoxGo.app bundle.
            let contents = try fm.contentsOfDirectory(
                at: extractDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            let appBundles = contents.filter { $0.pathExtension.lowercased() == "app" }
            guard let stagedAppURL = appBundles.first(where: { $0.lastPathComponent == "OpenFoxGo.app" }) ?? appBundles.first,
                  appBundles.count == 1 else {
                throw UpdateError.invalidExtractedBundle("更新压缩包内未找到唯一的 .app 应用包。")
            }

            // 3. Clear any stray quarantine attributes on the staged bundle.
            _ = try? runProcess(executable: "/usr/bin/xattr", arguments: ["-cr", stagedAppURL.path])

            // 4. Verify Info.plist bundle identifier matches OpenFoxGo.
            let infoPlistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist")
            guard let plistData = try? Data(contentsOf: infoPlistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                  let bundleID = plist["CFBundleIdentifier"] as? String,
                  bundleID == expectedBundleIdentifier else {
                throw UpdateError.invalidExtractedBundle("新版应用 Bundle ID 与 \(expectedBundleIdentifier) 不一致。")
            }

            // 5. Verify code signature integrity (works for both Ad-hoc and Developer ID signatures).
            let codesignResult = try runProcess(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
            )
            guard codesignResult.status == 0 else {
                throw UpdateError.codeSignatureVerificationFailed(
                    codesignResult.stderr.isEmpty ? "codesign exit \(codesignResult.status)" : codesignResult.stderr
                )
            }

            // 6. Write detached swap-and-relaunch script (all paths passed as positional parameters — no shell interpolation).
            let scriptURL = stagingRoot.appendingPathComponent("apply_update.sh")
            let scriptBody = """
            #!/bin/sh
            trap '' HUP INT TERM
            PID="$1"
            NEW_APP="$2"
            TARGET_APP="$3"
            STAGE_ROOT="$4"
            BACKUP_APP="${STAGE_ROOT}/Previous.app"

            # Wait up to 15 seconds for the running app process to terminate cleanly.
            ATTEMPTS=0
            while kill -0 "$PID" 2>/dev/null; do
                ATTEMPTS=$((ATTEMPTS + 1))
                if [ "$ATTEMPTS" -ge 75 ]; then
                    exit 1
                fi
                sleep 0.2
            done

            if [ -e "$TARGET_APP" ]; then
                mv "$TARGET_APP" "$BACKUP_APP" || exit 1
            fi

            if ! mv "$NEW_APP" "$TARGET_APP"; then
                if [ -e "$BACKUP_APP" ]; then
                    mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
                fi
                exit 1
            fi

            /usr/bin/xattr -cr "$TARGET_APP" >/dev/null 2>&1 || true
            /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || true
            rm -rf "$STAGE_ROOT" >/dev/null 2>&1 || true
            """
            try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

            // Spawn detached updater helper; it waits until our PID exits, swaps the bundle, and relaunches.
            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
            launcher.arguments = [
                scriptURL.path,
                "\(ProcessInfo.processInfo.processIdentifier)",
                stagedAppURL.path,
                targetAppURL.path,
                stagingRoot.path,
            ]
            launcher.standardInput = FileHandle.nullDevice
            launcher.standardOutput = FileHandle.nullDevice
            launcher.standardError = FileHandle.nullDevice
            try launcher.run()

            // Helper owns cleanup of `stagingRoot` after swap succeeds.
            shouldCleanupOnError = false
        }.value
    }

    private func runProcess(executable: String, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
    }
}

// MARK: - UpdateStore

/// Native GitHub Releases self-updater tailored for OpenFoxGo.
///
/// Works seamlessly with both Ad-hoc and Developer ID signed `.app` bundles:
/// 1. Queries `api.github.com/repos/<owner>/<repo>/releases/latest`
/// 2. Matches the architecture-specific `.zip` asset (`arm64` / `x86_64`) and `SHA256SUMS.txt`
/// 3. Downloads with live progress and strictly verifies SHA-256 via CryptoKit
/// 4. Extracts via `ditto`, validates `CFBundleIdentifier` + `codesign --verify`, swaps atomically, and relaunches.
@MainActor
final class UpdateStore {
    static let defaultGitHubRepository = "irisWirisW/OpenFoxGo"
    static let expectedBundleIdentifier = "com.openfoxgo.macos"
    static let launchCheckThrottleSeconds: TimeInterval = 12 * 60 * 60
    /// Domestic GitHub acceleration proxy prefixes used automatically as fallback when direct GitHub access fails.
    static let defaultProxyPrefixes: [String] = [
        "https://ghfast.top/",
        "https://gh-proxy.com/",
        "https://ghproxy.net/",
    ]

    let context: AppContext
    let repository: String
    let currentVersion: SemanticVersion
    let currentArchitecture: String
    let installMode: UpdateInstallMode
    let proxyPrefixes: [String]

    private let network: any UpdateNetworkClient
    private let installExecutor: any UpdateInstallExecutor
    private let now: @Sendable () -> Date
    private let terminateApp: @MainActor () -> Void

    private(set) var state: UpdateState = .idle
    private(set) var activeSourceLabel: String?
    private var preferredProxyPrefix: String?
    private var activeTask: Task<Void, Never>?
    private var launchCheckTask: Task<Void, Never>?

    var autoCheckUpdatesOnLaunch: Bool {
        context.savedCredentials.autoCheckUpdatesOnLaunch
    }

    var skippedUpdateVersion: String {
        context.savedCredentials.skippedUpdateVersion
    }

    var availableRelease: AppReleaseInfo? {
        state.activeRelease
    }

    var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    var homebrewUpgradeCommand: String {
        "brew upgrade --cask openfoxgo"
    }

    init(
        context: AppContext,
        repository: String? = nil,
        currentVersion: SemanticVersion? = nil,
        currentArchitecture: String = UpdateStore.detectCurrentArchitecture(),
        bundleURL: URL = Bundle.main.bundleURL,
        installMode: UpdateInstallMode? = nil,
        proxyPrefixes: [String] = UpdateStore.defaultProxyPrefixes,
        network: (any UpdateNetworkClient)? = nil,
        installExecutor: any UpdateInstallExecutor = DefaultUpdateInstallExecutor(),
        now: @escaping @Sendable () -> Date = Date.init,
        terminateApp: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.context = context
        let resolvedRepo = repository
            ?? (Bundle.main.object(forInfoDictionaryKey: "OpenFoxGoGitHubRepository") as? String)
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? Self.defaultGitHubRepository
        self.repository = resolvedRepo

        let resolvedVersion = currentVersion
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                .flatMap(SemanticVersion.init(string:))
            ?? SemanticVersion(major: 0, minor: 1, patch: 0)
        self.currentVersion = resolvedVersion
        self.currentArchitecture = currentArchitecture
        self.installMode = installMode ?? Self.resolveInstallMode(bundleURL: bundleURL)
        self.proxyPrefixes = proxyPrefixes
        self.network = network ?? URLSessionUpdateNetworkClient(userAgent: "OpenFoxGo/\(resolvedVersion.description)")
        self.installExecutor = installExecutor
        self.now = now
        self.terminateApp = terminateApp
    }

    deinit {
        activeTask?.cancel()
        launchCheckTask?.cancel()
    }

    // MARK: - Preferences

    func setAutoCheckUpdatesOnLaunch(_ enabled: Bool) {
        context.savedCredentials.autoCheckUpdatesOnLaunch = enabled
        context.savePreferences(context.savedCredentials)
        context.notify(.settings, .updates)
    }

    func skipVersion(_ version: SemanticVersion) {
        context.savedCredentials.skippedUpdateVersion = version.description
        context.savePreferences(context.savedCredentials)
        if case .available(let release) = state, release.version == version {
            state = .idle
        }
        context.showToast("已跳过版本 \(version.displayTag)，下次新版本发布时再提醒")
        context.notify(.updates, .settings)
    }

    // MARK: - Launch & Manual Checking

    func scheduleLaunchCheckIfNeeded() {
        // Never fire live network checks during automated test runs.
        if NSClassFromString("XCTestCase") != nil ||
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        guard autoCheckUpdatesOnLaunch else { return }
        let elapsed = now().timeIntervalSince1970 - context.savedCredentials.lastUpdateCheckTimestamp
        guard elapsed >= Self.launchCheckThrottleSeconds else { return }

        launchCheckTask?.cancel()
        launchCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.checkForUpdates(userInitiated: false)
        }
    }

    func checkForUpdates(userInitiated: Bool) async {
        if case .downloading = state { return }
        if case .verifying = state { return }
        if case .installing = state { return }
        if case .readyToRelaunch = state { return }

        if !userInitiated {
            guard autoCheckUpdatesOnLaunch else { return }
            let elapsed = now().timeIntervalSince1970 - context.savedCredentials.lastUpdateCheckTimestamp
            if elapsed < Self.launchCheckThrottleSeconds {
                return
            }
        }

        let candidates = Self.candidateMetadataURLs(repository: repository, proxyPrefixes: proxyPrefixes)
        guard !candidates.isEmpty else {
            if userInitiated {
                state = .failed(UpdateError.invalidRepository.localizedDescription)
                context.notify(.updates)
            }
            return
        }

        if userInitiated {
            activeSourceLabel = Self.displayLabel(forProxyPrefix: nil)
            state = .checking
            context.notify(.updates)
        }

        do {
            var resolvedRelease: AppReleaseInfo?
            var winningProxy: String?

            for candidate in candidates {
                try Task.checkCancellation()
                if userInitiated {
                    activeSourceLabel = Self.displayLabel(forProxyPrefix: candidate.proxyPrefix)
                    context.notify(.updates)
                }
                do {
                    let (data, statusCode) = try await network.fetchData(from: candidate.url)
                    guard (200...299).contains(statusCode) else {
                        continue
                    }
                    resolvedRelease = try Self.parseGitHubReleaseJSON(data, targetArch: currentArchitecture)
                    winningProxy = candidate.proxyPrefix
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    continue
                }
            }

            guard let release = resolvedRelease else {
                throw UpdateError.allSourcesUnavailable("获取版本信息")
            }

            preferredProxyPrefix = winningProxy
            activeSourceLabel = Self.displayLabel(forProxyPrefix: winningProxy)
            let checkedAt = now()
            context.savedCredentials.lastUpdateCheckTimestamp = checkedAt.timeIntervalSince1970
            context.savePreferences(context.savedCredentials)

            if release.version > currentVersion {
                let isSkipped = !userInitiated &&
                    !skippedUpdateVersion.isEmpty &&
                    SemanticVersion(string: skippedUpdateVersion) == release.version
                if isSkipped {
                    state = .idle
                } else {
                    state = .available(release)
                    if !userInitiated {
                        context.showToast("发现新版本 OpenFoxGo \(release.version.displayTag)，点击左下角或菜单「检查更新…」即可一键升级")
                    }
                }
            } else {
                state = .upToDate(checkedAt: checkedAt)
            }
            context.notify(.updates, .settings)
        } catch is CancellationError {
            if userInitiated {
                activeSourceLabel = nil
                state = .idle
                context.notify(.updates)
            }
        } catch {
            if userInitiated {
                activeSourceLabel = nil
                state = .failed(error.localizedDescription)
                context.notify(.updates)
            }
        }
    }

    // MARK: - Download, Verify & Install

    func startDownloadAndInstall() {
        guard case .available(let release) = state else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.performDownloadAndInstall(release)
        }
    }

    func performDownloadAndInstall(_ release: AppReleaseInfo) async {
        guard case .inPlaceBundle(let targetAppURL) = installMode else {
            let msg: String
            switch installMode {
            case .developmentBuild:
                msg = "当前为源码开发运行模式，不支持原地覆盖安装，请前往 GitHub 发布页下载正式安装包。"
            case .unwritableBundle(let appURL):
                msg = "当前应用目录（\(appURL.deletingLastPathComponent().path)）不可写或处于系统隔离路径，请前往 GitHub 发布页下载或使用 Homebrew 更新。"
            case .inPlaceBundle:
                msg = ""
            }
            state = .failed(msg)
            context.notify(.updates)
            return
        }

        guard let zipAsset = release.zipAsset else {
            state = .failed(UpdateError.missingArchiveAsset(arch: currentArchitecture).localizedDescription)
            context.notify(.updates)
            return
        }

        guard Self.isTrustedDownloadURL(zipAsset.downloadURL) else {
            state = .failed(UpdateError.untrustedDownloadURL(zipAsset.downloadURL).localizedDescription)
            context.notify(.updates)
            return
        }

        state = .downloading(release, progress: 0, receivedBytes: 0, totalBytes: zipAsset.size)
        context.notify(.updates)

        var downloadedZipURL: URL?
        defer {
            if let downloadedZipURL {
                let parent = downloadedZipURL.deletingLastPathComponent()
                if parent.lastPathComponent.hasPrefix("OpenFoxGo-Download-") {
                    try? FileManager.default.removeItem(at: parent)
                } else {
                    try? FileManager.default.removeItem(at: downloadedZipURL)
                }
            }
        }

        do {
            // 1. Download archive with live progress (direct GitHub first, falling back to domestic proxies).
            let zipCandidates = Self.candidateDownloadURLs(
                for: zipAsset.downloadURL,
                preferredProxyPrefix: preferredProxyPrefix,
                proxyPrefixes: proxyPrefixes
            )
            var downloadedResult: URL?
            var winningDownloadProxy: String?

            for candidate in zipCandidates {
                try Task.checkCancellation()
                activeSourceLabel = Self.displayLabel(forProxyPrefix: candidate.proxyPrefix)
                state = .downloading(release, progress: 0, receivedBytes: 0, totalBytes: zipAsset.size)
                context.notify(.updates)
                do {
                    let localURL = try await network.downloadFile(from: candidate.url) { [weak self] received, expected in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let total = expected > 0 ? expected : zipAsset.size
                            let fraction = total > 0 ? min(1.0, max(0.0, Double(received) / Double(total))) : 0
                            if case .downloading = self.state {
                                self.state = .downloading(release, progress: fraction, receivedBytes: received, totalBytes: total)
                                self.context.notify(.updates)
                            }
                        }
                    }
                    downloadedResult = localURL
                    winningDownloadProxy = candidate.proxyPrefix
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    continue
                }
            }

            guard let localZipURL = downloadedResult else {
                throw UpdateError.allSourcesUnavailable("下载更新包")
            }
            downloadedZipURL = localZipURL
            preferredProxyPrefix = winningDownloadProxy
            try Task.checkCancellation()

            // 2. Verify SHA-256 against SHA256SUMS.txt whenever present on the release.
            state = .verifying(release)
            context.notify(.updates)

            if let checksumsAsset = release.checksumsAsset {
                guard Self.isTrustedDownloadURL(checksumsAsset.downloadURL) else {
                    throw UpdateError.untrustedDownloadURL(checksumsAsset.downloadURL)
                }
                let checksumCandidates = Self.candidateDownloadURLs(
                    for: checksumsAsset.downloadURL,
                    preferredProxyPrefix: preferredProxyPrefix,
                    proxyPrefixes: proxyPrefixes
                )
                var checksumText: String?
                for candidate in checksumCandidates {
                    try Task.checkCancellation()
                    do {
                        let (data, status) = try await network.fetchData(from: candidate.url)
                        if (200...299).contains(status),
                           let text = String(data: data, encoding: .utf8),
                           !Self.parseSHA256Sums(text).isEmpty {
                            checksumText = text
                            break
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        continue
                    }
                }
                guard let checksumText else {
                    throw UpdateError.allSourcesUnavailable("拉取 SHA256SUMS.txt 校验文件")
                }
                let sums = Self.parseSHA256Sums(checksumText)
                guard let expectedHash = sums[zipAsset.name] else {
                    throw UpdateError.checksumEntryMissing(zipAsset.name)
                }
                let actualHash = try Self.sha256Hex(ofFile: localZipURL)
                guard actualHash == expectedHash else {
                    throw UpdateError.checksumMismatch(expected: expectedHash, actual: actualHash)
                }
            }

            try Task.checkCancellation()

            // 3. Extract, verify signature & bundle ID, and spawn detached swap-and-relaunch script.
            state = .installing(release)
            context.notify(.updates)

            try await installExecutor.installZipAndScheduleRelaunch(
                zipFileURL: localZipURL,
                targetAppURL: targetAppURL,
                expectedBundleIdentifier: Self.expectedBundleIdentifier
            )

            // 4. Ready to terminate and let helper relaunch the new version.
            state = .readyToRelaunch(release)
            context.notify(.updates)
            terminateApp()
        } catch is CancellationError {
            state = .available(release)
            context.notify(.updates)
        } catch {
            state = .failed(error.localizedDescription)
            context.notify(.updates)
        }
    }

    func cancelActiveTask() {
        let previousRelease = state.activeRelease
        activeTask?.cancel()
        activeTask = nil
        if let previousRelease {
            state = .available(previousRelease)
        } else {
            state = .idle
        }
        context.notify(.updates)
    }

    // MARK: - Pure Helpers (Tested Directly)

    nonisolated static func detectCurrentArchitecture() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    nonisolated static func resolveInstallMode(
        bundleURL: URL,
        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }
    ) -> UpdateInstallMode {
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return .developmentBuild
        }
        if bundleURL.path.contains("/AppTranslocation/") {
            return .unwritableBundle(appURL: bundleURL)
        }
        let parentPath = bundleURL.deletingLastPathComponent().path
        if isWritable(parentPath) && isWritable(bundleURL.path) {
            return .inPlaceBundle(appURL: bundleURL)
        }
        return .unwritableBundle(appURL: bundleURL)
    }

    nonisolated static func isTrustedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        return host == "github.com" ||
            host == "api.github.com" ||
            host.hasSuffix(".github.com") ||
            host.hasSuffix(".githubusercontent.com")
    }

    nonisolated static func proxiedURL(_ canonicalURL: URL, proxyPrefix: String) -> URL? {
        guard isTrustedDownloadURL(canonicalURL) else { return nil }
        let trimmed = proxyPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("https://") else { return nil }
        let normalized = trimmed.hasSuffix("/") ? trimmed : "\(trimmed)/"
        return URL(string: normalized + canonicalURL.absoluteString)
    }

    nonisolated static func displayLabel(forProxyPrefix prefix: String?) -> String {
        guard let prefix,
              let host = URL(string: prefix)?.host,
              !host.isEmpty else {
            return "GitHub 官方直连"
        }
        return "加速节点（\(host)）"
    }

    nonisolated static func candidateMetadataURLs(
        repository: String,
        proxyPrefixes: [String]
    ) -> [(url: URL, proxyPrefix: String?)] {
        let trimmedRepo = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRepo.isEmpty, trimmedRepo.contains("/") else { return [] }

        var list: [(URL, String?)] = []
        if let apiURL = URL(string: "https://api.github.com/repos/\(trimmedRepo)/releases/latest") {
            list.append((apiURL, nil))
        }
        if let manifestURL = URL(string: "https://github.com/\(trimmedRepo)/releases/latest/download/latest.json") {
            list.append((manifestURL, nil))
            for prefix in proxyPrefixes {
                if let wrapped = proxiedURL(manifestURL, proxyPrefix: prefix) {
                    list.append((wrapped, prefix))
                }
            }
        }
        return list
    }

    nonisolated static func candidateDownloadURLs(
        for canonicalURL: URL,
        preferredProxyPrefix: String?,
        proxyPrefixes: [String]
    ) -> [(url: URL, proxyPrefix: String?)] {
        guard isTrustedDownloadURL(canonicalURL) else { return [] }

        var list: [(URL, String?)] = []
        if let preferred = preferredProxyPrefix {
            if let wrapped = proxiedURL(canonicalURL, proxyPrefix: preferred) {
                list.append((wrapped, preferred))
            }
            for prefix in proxyPrefixes where prefix != preferred {
                if let wrapped = proxiedURL(canonicalURL, proxyPrefix: prefix) {
                    list.append((wrapped, prefix))
                }
            }
            list.append((canonicalURL, nil))
        } else {
            list.append((canonicalURL, nil))
            for prefix in proxyPrefixes {
                if let wrapped = proxiedURL(canonicalURL, proxyPrefix: prefix) {
                    list.append((wrapped, prefix))
                }
            }
        }
        return list
    }

    nonisolated static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { continue }
            var filename = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if filename.hasPrefix("*") {
                filename.removeFirst()
            }
            if filename.hasPrefix("./") {
                filename = String(filename.dropFirst(2))
            }
            let baseName = URL(fileURLWithPath: filename).lastPathComponent
            if !baseName.isEmpty {
                result[baseName] = hash
            }
        }
        return result
    }

    nonisolated static func sha256Hex(ofFile url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private struct GitHubReleaseDTO: Decodable {
        struct AssetDTO: Decodable {
            let name: String
            let browserDownloadURL: String
            let size: Int64

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case size
            }
        }

        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: String
        let publishedAt: String?
        let prerelease: Bool?
        let assets: [AssetDTO]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case prerelease
            case assets
        }
    }

    nonisolated static func parseGitHubReleaseJSON(_ data: Data, targetArch: String) throws -> AppReleaseInfo {
        let dto: GitHubReleaseDTO
        do {
            dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        } catch {
            throw UpdateError.invalidReleasePayload(error.localizedDescription)
        }

        guard let version = SemanticVersion(string: dto.tagName) else {
            throw UpdateError.invalidReleasePayload("无法识别的版本标签：\(dto.tagName)")
        }
        guard let htmlURL = URL(string: dto.htmlURL) else {
            throw UpdateError.invalidReleasePayload("无效的发布页链接。")
        }

        let assets: [ReleaseAsset] = dto.assets.compactMap { item in
            guard let url = URL(string: item.browserDownloadURL) else { return nil }
            return ReleaseAsset(name: item.name, downloadURL: url, size: item.size)
        }

        let archToken = targetArch.lowercased()
        let zipAsset = assets.first(where: {
            let n = $0.name.lowercased()
            return n.hasSuffix(".zip") && n.contains(archToken)
        }) ?? assets.first(where: {
            let n = $0.name.lowercased()
            return n.hasSuffix(".zip") && n.contains("universal")
        })

        let dmgAsset = assets.first(where: {
            let n = $0.name.lowercased()
            return n.hasSuffix(".dmg") && n.contains(archToken)
        }) ?? assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })

        let checksumsAsset = assets.first(where: { $0.name == "SHA256SUMS.txt" })

        let iso = ISO8601DateFormatter()
        let publishedAt = dto.publishedAt.flatMap { iso.date(from: $0) }

        return AppReleaseInfo(
            tagName: dto.tagName,
            version: version,
            name: (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? dto.name! : "OpenFoxGo \(dto.tagName)",
            releaseNotes: dto.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            isPrerelease: dto.prerelease ?? false,
            zipAsset: zipAsset,
            dmgAsset: dmgAsset,
            checksumsAsset: checksumsAsset
        )
    }
}
