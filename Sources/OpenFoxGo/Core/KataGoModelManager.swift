import CryptoKit
import Foundation
import YehuGoKit

/// Thread-safe throttle helper for progress callbacks emitted from URLSession delegate queues.
final class ProgressEmitThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let intervalSeconds: CFAbsoluteTime
    private var lastEmitTime: CFAbsoluteTime = 0

    init(intervalSeconds: CFAbsoluteTime = 0.08) {
        self.intervalSeconds = intervalSeconds
    }

    func shouldEmit(force: Bool = false) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        defer { lock.unlock() }
        if force || (now - lastEmitTime) >= intervalSeconds {
            lastEmitTime = now
            return true
        }
        return false
    }
}

// MARK: - Model Inventory & Catalog Types

/// Identifies where a KataGo neural network weight file resides on disk.
enum KataGoModelSource: String, Equatable, Hashable, Sendable {
    /// Stored and managed inside `~/Library/Application Support/OpenFoxGo/Models/`.
    case appSupport
    /// Bundled inside a Homebrew installation (`/opt/homebrew/share/katago` or `/usr/local/share/katago`).
    case homebrew
    /// Located in another user directory (`~/.katago`, `~/Downloads`, or custom path).
    case external

    var displayName: String {
        switch self {
        case .appSupport: return "应用目录"
        case .homebrew: return "Homebrew"
        case .external: return "外部目录"
        }
    }
}

/// Functional role of a KataGo weight file.
enum KataGoModelRole: String, Equatable, Hashable, Sendable {
    case main
    case quickScan
    case humanSL

    var displayName: String {
        switch self {
        case .main: return "主分析权重"
        case .quickScan: return "快速粗扫权重"
        case .humanSL: return "Human SL 拟人权重"
        }
    }
}

/// Rich descriptor for a KataGo weight file discovered on disk (either managed in Application Support or external).
struct ManagedKataGoModel: Equatable, Hashable, Sendable {
    let url: URL
    let fileName: String
    let fileSizeBytes: Int64
    let modifiedAt: Date?
    let source: KataGoModelSource
    let role: KataGoModelRole
    let architectureSummary: String

    var path: String { url.path }
    var fileSizeMB: Double { Double(fileSizeBytes) / (1024.0 * 1024.0) }
    var isManaged: Bool { source == .appSupport }
    var isHumanSLModel: Bool { role == .humanSL }
    var isQuickScanRecommended: Bool {
        if role == .quickScan { return true }
        let lower = fileName.lowercased()
        return !isHumanSLModel && (lower.contains("b15c192") || lower.contains("b10c128") || lower.contains("b6c96") || lower.contains("tf2-b10c384") || (fileSizeBytes > 0 && fileSizeMB <= 45.0))
    }

    var discoveredModel: DiscoveredKataGoModel {
        DiscoveredKataGoModel(
            path: path,
            fileName: fileName,
            fileSizeMB: fileSizeMB,
            isHumanSLModel: isHumanSLModel
        )
    }

    var formattedSize: String {
        if fileSizeMB >= 1024.0 {
            return String(format: "%.2f GB", fileSizeMB / 1024.0)
        } else if fileSizeMB >= 10.0 {
            return String(format: "%.1f MB", fileSizeMB)
        } else if fileSizeMB >= 0.1 {
            return String(format: "%.2f MB", fileSizeMB)
        }
        return "\(fileSizeBytes) B"
    }

    var displayTitle: String {
        let roleTag: String
        switch role {
        case .humanSL: roleTag = " [HumanSL]"
        case .quickScan: roleTag = " [快扫]"
        case .main: roleTag = ""
        }
        let sourceTag = isManaged ? " [应用目录]" : (source == .homebrew ? " [Homebrew]" : "")
        if fileSizeMB > 0.1 {
            return String(format: "%@%@%@ (%.0f MB)", fileName, roleTag, sourceTag, fileSizeMB)
        }
        return "\(fileName)\(roleTag)\(sourceTag)"
    }
}

/// Official downloadable KataGo model entry shown in the Model Manager catalog.
struct KataGoModelCatalogEntry: Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let badge: String
    let summary: String
    let fileName: String
    let downloadURL: URL
    let expectedBytes: Int64
    let expectedSHA256: String?
    let role: KataGoModelRole
    let publishedAt: String?

    var expectedSizeMB: Double {
        Double(expectedBytes) / (1024.0 * 1024.0)
    }

    var formattedSize: String {
        expectedBytes > 0 ? String(format: "%.1f MB", expectedSizeMB) : "未知大小"
    }
}

/// Aggregate disk usage summary for managed and discovered KataGo weights.
struct KataGoModelStorageStats: Equatable, Sendable {
    let managedCount: Int
    let managedBytes: Int64
    let externalCount: Int
    let directoryURL: URL

    var managedSizeMB: Double {
        Double(managedBytes) / (1024.0 * 1024.0)
    }
}

/// Live state for an official model download into Application Support.
enum KataGoModelDownloadState: Equatable, Sendable {
    case idle
    case downloading(entry: KataGoModelCatalogEntry, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(entry: KataGoModelCatalogEntry)
    case failed(fileName: String, message: String)

    var isBusy: Bool {
        switch self {
        case .downloading, .verifying:
            return true
        case .idle, .failed:
            return false
        }
    }

    var activeEntryID: String? {
        switch self {
        case .downloading(let entry, _, _, _), .verifying(let entry):
            return entry.id
        case .idle, .failed:
            return nil
        }
    }
}

/// Typed errors produced by `KataGoModelStorage` operations.
enum KataGoModelManagerError: LocalizedError, Equatable, Sendable {
    case invalidFileName(String)
    case invalidFileExtension(String)
    case invalidGzipFile(String)
    case sourceNotFound(String)
    case fileAlreadyExists(String)
    case untrustedDownloadURL(URL)
    case httpStatus(Int)
    case invalidCatalogPayload(String)
    case checksumMismatch(expected: String, actual: String)
    case cannotDeleteExternalModel(String)
    case downloadCancelled

    var errorDescription: String? {
        switch self {
        case .invalidFileName(let name):
            return "无效的模型文件名：\(name)"
        case .invalidFileExtension(let name):
            return "仅支持 .bin.gz 或 .txt.gz 格式的 KataGo 权重文件（当前：\(name)）。"
        case .invalidGzipFile(let name):
            return "文件「\(name)」不是有效的 Gzip 压缩权重文件（可能下载不完整或文件已损坏）。"
        case .sourceNotFound(let path):
            return "找不到源模型文件：\(path)"
        case .fileAlreadyExists(let name):
            return "应用模型目录中已存在同名文件「\(name)」。"
        case .untrustedDownloadURL(let url):
            return "已拦截不受信任的模型下载地址：\(url.absoluteString)"
        case .httpStatus(let code):
            return "模型服务器返回异常状态码（HTTP \(code)）。"
        case .invalidCatalogPayload(let detail):
            return "解析官方模型列表失败：\(detail)"
        case .checksumMismatch(let expected, let actual):
            return "模型文件 SHA-256 校验不匹配（预期 \(expected.prefix(12))…，实际 \(actual.prefix(12))…），已自动丢弃。"
        case .cannotDeleteExternalModel(let path):
            return "安全保护：仅允许删除应用托管目录内的模型，不能删除外部文件（\(path)）。"
        case .downloadCancelled:
            return "模型下载已取消。"
        }
    }
}

// MARK: - Network Abstraction (Testable)

protocol KataGoModelNetworkClient: Sendable {
    func fetchData(from url: URL) async throws -> (Data, Int)
    func downloadFile(
        from url: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL
}

final class URLSessionKataGoModelNetworkClient: KataGoModelNetworkClient, @unchecked Sendable {
    private let userAgent: String

    init(userAgent: String = "OpenFoxGo-ModelManager") {
        self.userAgent = userAgent
    }

    func fetchData(from url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json, */*", forHTTPHeaderField: "Accept")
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
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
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
                finish(with: .failure(KataGoModelManagerError.httpStatus(http.statusCode)))
                return
            }

            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenFoxGo-ModelDownload-\(UUID().uuidString)", isDirectory: true)
            let suggested = downloadTask.response?.suggestedFilename ?? "katago-model.bin.gz"
            let dest = tempRoot.appendingPathComponent(suggested)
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
                if let urlErr = error as? URLError, urlErr.code == .cancelled {
                    finish(with: .failure(KataGoModelManagerError.downloadCancelled))
                } else {
                    finish(with: .failure(error))
                }
            }
        }
    }
}

// MARK: - Application Support Model Storage & Catalog Worker

/// Manages KataGo `.bin.gz` / `.txt.gz` neural network models inside
/// `~/Library/Application Support/OpenFoxGo/Models/`.
final class KataGoModelStorage: Sendable {
    static let officialNetworksAPIURL = URL(string: "https://katagotraining.org/api/networks/?limit=40")!

    /// Canonical Application Support storage directory: `~/Library/Application Support/OpenFoxGo/Models/`.
    static var defaultModelsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("OpenFoxGo", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .standardizedFileURL
    }

    static var defaultExternalSearchDirectories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/opt/homebrew/share/katago", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/share/katago", isDirectory: true),
            home.appendingPathComponent(".katago", isDirectory: true),
            home.appendingPathComponent("Library/Application Support/katago", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true),
        ]
    }

    /// Curated official models (verified against katagotraining.org & lightvector/KataGo releases).
    static let defaultCatalog: [KataGoModelCatalogEntry] = [
        KataGoModelCatalogEntry(
            id: "tf3-b10c512",
            title: "TF3 Transformer 均衡推荐 (b10c512)",
            badge: "推荐",
            summary: "新一代中等规模 Transformer 主力网络，Metal GPU FP16 推理迅速，棋力大幅领先旧 b18/g170（需 KataGo v1.18+）。",
            fileName: "kata1-tf3-b10c512-s3203M-d5937M.bin.gz",
            downloadURL: URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-tf3-b10c512-s3203M-d5937M.bin.gz")!,
            expectedBytes: 94_281_753,
            expectedSHA256: "c04db4a503721d948bb720324f3cbdac6088cc9eb243632f020e4b6846f58995",
            role: .main,
            publishedAt: "2026"
        ),
        KataGoModelCatalogEntry(
            id: "tf3-b11c768",
            title: "TF3 Transformer 最新旗舰 (b11c768)",
            badge: "旗舰",
            summary: "官方最新最强主力 Transformer 权重，适合深度复盘与复杂死活计算，推荐配合 KataGo v1.19+ Metal GPU。",
            fileName: "kata1-tf3-b11c768-s12802M-d6703M.bin.gz",
            downloadURL: URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-tf3-b11c768-s12802M-d6703M.bin.gz")!,
            expectedBytes: 262_049_145,
            expectedSHA256: "66e647ecf7d62e3c87bc24e4519f04d77199298eb87970b08ee15485b6ceacba",
            role: .main,
            publishedAt: "2026-12-16"
        ),
        KataGoModelCatalogEntry(
            id: "tf2-b10c384",
            title: "TF2 Transformer 极速轻量 (b10c384)",
            badge: "轻量",
            summary: "仅约 36.5 MB 的轻量级 Transformer，显存占用极低、响应快，适合日常实时逐手跟算与笔记本省电。",
            fileName: "kata1-tf2-b10c384-s2941M-d5872M.bin.gz",
            downloadURL: URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-tf2-b10c384-s2941M-d5872M.bin.gz")!,
            expectedBytes: 38_245_507,
            expectedSHA256: "8015d49bdf45854c94e5f9e22b2b70e8738d3e56a6edca730e5b82509998a5b5",
            role: .main,
            publishedAt: "2026"
        ),
        KataGoModelCatalogEntry(
            id: "b28c512nbt",
            title: "经典强卷积网 (b28c512nbt)",
            badge: "经典强网",
            summary: "经典的 28 块残差卷积主力网络，棋力强劲且兼容全版本 KataGo 与 Metal GPU/ANE。",
            fileName: "kata1-b28c512nbt-s13255194368-d5935380940.bin.gz",
            downloadURL: URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-b28c512nbt-s13255194368-d5935380940.bin.gz")!,
            expectedBytes: 271_440_852,
            expectedSHA256: "c5bca453d7b08ea8df6546439325d4dd681e77d975e1da3f7593d771147b73bc",
            role: .main,
            publishedAt: "2026"
        ),
        KataGoModelCatalogEntry(
            id: "b18c384nbt",
            title: "经典轻量卷积网 (b18c384nbt)",
            badge: "兼容",
            summary: "约 93 MB 的经典 18 块卷积网（与 Homebrew 默认附带网络一致），兼顾速度与通用兼容性。",
            fileName: "kata1-b18c384nbt-s9996604416-d4316597426.bin.gz",
            downloadURL: URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-b18c384nbt-s9996604416-d4316597426.bin.gz")!,
            expectedBytes: 97_898_094,
            expectedSHA256: "9d7a6afed8ff5b74894727e156f04f0cd36060a24824892008fbb6e0cba51f1d",
            role: .main,
            publishedAt: "2025"
        ),
        KataGoModelCatalogEntry(
            id: "humanv0",
            title: "Human SL 人类棋风拟人模型 (humanv0)",
            badge: "拟人棋风",
            summary: "官方人类对局监督学习权重（-human-model），配置后可模拟 20k–9d 各段位及古今职业棋风陪练与分析。",
            fileName: "b18c384nbt-humanv0.bin.gz",
            downloadURL: URL(string: "https://github.com/lightvector/KataGo/releases/download/v1.15.0/b18c384nbt-humanv0.bin.gz")!,
            expectedBytes: 99_066_230,
            expectedSHA256: nil,
            role: .humanSL,
            publishedAt: "2024-07"
        ),
    ]

    let modelsDirectoryURL: URL
    let externalSearchDirectories: [URL]
    private let network: any KataGoModelNetworkClient

    init(
        modelsDirectoryURL: URL = KataGoModelStorage.defaultModelsDirectoryURL,
        externalSearchDirectories: [URL] = KataGoModelStorage.defaultExternalSearchDirectories,
        network: any KataGoModelNetworkClient = URLSessionKataGoModelNetworkClient()
    ) {
        self.modelsDirectoryURL = modelsDirectoryURL.standardizedFileURL
        self.externalSearchDirectories = externalSearchDirectories.map(\.standardizedFileURL)
        self.network = network
    }

    // MARK: - Path & File Validation Helpers

    @discardableResult
    func ensureModelsDirectoryExists() throws -> URL {
        try FileManager.default.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
        return modelsDirectoryURL
    }

    func isManagedURL(_ url: URL) -> Bool {
        let rootPath = modelsDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let candidatePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : (rootPath + "/")
        return candidatePath.hasPrefix(prefix) && candidatePath != rootPath
    }

    func isManagedPath(_ path: String) -> Bool {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return isManagedURL(URL(fileURLWithPath: path))
    }

    static func isSupportedModelFileName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.hasPrefix("."),
              trimmed != "..",
              !trimmed.contains("..") else {
            return false
        }
        let lower = trimmed.lowercased()
        return lower.hasSuffix(".bin.gz") || lower.hasSuffix(".txt.gz")
    }

    static func inferRole(fileName: String) -> KataGoModelRole {
        let lower = fileName.lowercased()
        if lower.contains("humanv") || lower.contains("human-model") || lower.contains("humansl") {
            return .humanSL
        }
        if lower.contains("b15c192") || lower.contains("b10c128") || lower.contains("b6c96") {
            return .quickScan
        }
        return .main
    }

    static func inferArchitectureSummary(fileName: String) -> String {
        let lower = fileName.lowercased()
        if inferRole(fileName: fileName) == .humanSL {
            return "Human SL 人类棋风"
        }
        if lower.contains("tf3-b11c768") { return "TF3 Transformer · 11b×768c" }
        if lower.contains("tf3-b10c512") { return "TF3 Transformer · 10b×512c" }
        if lower.contains("tf3") { return "TF3 Transformer" }
        if lower.contains("tf2-b10c384") { return "TF2 轻量 Transformer" }
        if lower.contains("tf2") { return "TF2 Transformer" }
        if lower.contains("b40c768") { return "超大卷积网 · b40c768" }
        if lower.contains("b28c512") { return "主力卷积网 · b28c512nbt" }
        if lower.contains("b18c384") { return "轻量卷积网 · b18c384nbt" }
        if lower.contains("b15c192") { return "超轻卷积网 · b15c192" }
        if lower.contains("g170-b40") { return "旧代卷积网 · g170-b40" }
        if lower.contains("g170e-b20") || lower.contains("g170-b20") { return "旧代卷积网 · g170-b20" }
        if lower.contains("g170") { return "旧代卷积网 · g170" }
        if lower.contains("kata1") { return "KataGo 官方网络" }
        return "自定义 KataGo 权重"
    }

    static func validateGzipHeader(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 2), header.count == 2 else { return false }
        return header[0] == 0x1F && header[1] == 0x8B
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isTrustedCatalogDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        let trustedHosts: Set<String> = [
            "katagotraining.org",
            "media.katagotraining.org",
            "github.com",
            "objects.githubusercontent.com",
            "release-assets.githubusercontent.com",
            "github-releases.githubusercontent.com",
        ]
        if trustedHosts.contains(host) {
            return true
        }
        return host.hasSuffix(".katagotraining.org")
    }

    // MARK: - Discovery & Inventory

    /// Scans `~/Library/Application Support/OpenFoxGo/Models/` and external directories.
    func scanModels(extraPaths: [String] = []) -> (managed: [ManagedKataGoModel], external: [ManagedKataGoModel]) {
        let fm = FileManager.default
        var seenResolvedPaths = Set<String>()
        var managed: [ManagedKataGoModel] = []
        var external: [ManagedKataGoModel] = []

        // 1. Scan Application Support managed models directory first.
        if let items = try? fm.contentsOfDirectory(atPath: modelsDirectoryURL.path) {
            for item in items where Self.isSupportedModelFileName(item) {
                let fileURL = modelsDirectoryURL.appendingPathComponent(item).standardizedFileURL
                let canonical = fileURL.resolvingSymlinksInPath().path
                guard seenResolvedPaths.insert(canonical).inserted else { continue }
                if let model = makeModelDescriptor(at: fileURL, source: .appSupport) {
                    managed.append(model)
                }
            }
        }

        // 2. Scan standard external directories (Homebrew, ~/.katago, Downloads, etc.).
        for dirURL in externalSearchDirectories {
            guard !isSameDirectory(dirURL, modelsDirectoryURL) else { continue }
            guard let items = try? fm.contentsOfDirectory(atPath: dirURL.path) else { continue }
            let isDownloads = dirURL.lastPathComponent == "Downloads"
            let source = classifyExternalSource(for: dirURL)
            for item in items where Self.isSupportedModelFileName(item) {
                let lower = item.lowercased()
                if isDownloads && !lower.contains("kata") && !lower.contains("g170") && !lower.contains("humanv") {
                    continue
                }
                let fileURL = dirURL.appendingPathComponent(item).standardizedFileURL
                let canonical = fileURL.resolvingSymlinksInPath().path
                guard seenResolvedPaths.insert(canonical).inserted else { continue }
                if let model = makeModelDescriptor(at: fileURL, source: source) {
                    external.append(model)
                }
            }
        }

        // 3. Include explicitly configured extra paths (file or directory).
        for rawExtra in extraPaths where !rawExtra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rawExtra, isDirectory: &isDir) else { continue }
            let extraURL = URL(fileURLWithPath: rawExtra).standardizedFileURL
            if isDir.boolValue {
                guard !isSameDirectory(extraURL, modelsDirectoryURL) else { continue }
                guard let items = try? fm.contentsOfDirectory(atPath: extraURL.path) else { continue }
                let source = classifyExternalSource(for: extraURL)
                for item in items where Self.isSupportedModelFileName(item) {
                    let fileURL = extraURL.appendingPathComponent(item).standardizedFileURL
                    let canonical = fileURL.resolvingSymlinksInPath().path
                    guard seenResolvedPaths.insert(canonical).inserted else { continue }
                    if let model = makeModelDescriptor(at: fileURL, source: source) {
                        external.append(model)
                    }
                }
            } else if Self.isSupportedModelFileName(extraURL.lastPathComponent) {
                let canonical = extraURL.resolvingSymlinksInPath().path
                guard seenResolvedPaths.insert(canonical).inserted else { continue }
                let source: KataGoModelSource = isManagedURL(extraURL)
                    ? .appSupport
                    : classifyExternalSource(for: extraURL.deletingLastPathComponent())
                if let model = makeModelDescriptor(at: extraURL, source: source) {
                    if source == .appSupport {
                        managed.append(model)
                    } else {
                        external.append(model)
                    }
                }
            }
        }

        return (Self.sortModels(managed), Self.sortModels(external))
    }

    private func isSameDirectory(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func classifyExternalSource(for dirURL: URL) -> KataGoModelSource {
        let p = dirURL.standardizedFileURL.path
        if p.hasPrefix("/opt/homebrew/") || p.hasPrefix("/usr/local/share/katago") || p.hasPrefix("/usr/local/Cellar/katago") {
            return .homebrew
        }
        return .external
    }

    private func makeModelDescriptor(at url: URL, source: KataGoModelSource) -> ManagedKataGoModel? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let modifiedAt = attrs?[.modificationDate] as? Date
        let fileName = url.lastPathComponent
        return ManagedKataGoModel(
            url: url.standardizedFileURL,
            fileName: fileName,
            fileSizeBytes: sizeBytes,
            modifiedAt: modifiedAt,
            source: source,
            role: Self.inferRole(fileName: fileName),
            architectureSummary: Self.inferArchitectureSummary(fileName: fileName)
        )
    }

    private static func sortModels(_ models: [ManagedKataGoModel]) -> [ManagedKataGoModel] {
        models.sorted { a, b in
            if a.isHumanSLModel != b.isHumanSLModel {
                return !a.isHumanSLModel
            }
            let ra = modelRankScore(a.fileName)
            let rb = modelRankScore(b.fileName)
            if ra != rb { return ra < rb }
            return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
        }
    }

    private static func modelRankScore(_ fileName: String) -> Int {
        let lower = fileName.lowercased()
        if lower.contains("tf3-b11") { return 0 }
        if lower.contains("tf3-b10") { return 1 }
        if lower.contains("tf3") { return 2 }
        if lower.contains("b28c512") { return 3 }
        if lower.contains("tf2") { return 4 }
        if lower.contains("b18c384") { return 5 }
        if lower.contains("kata1") { return 6 }
        if lower.contains("g170-b40") { return 7 }
        if lower.contains("g170") { return 8 }
        return 9
    }

    // MARK: - Import, Copy & Delete Operations

    /// Validates and copies a local `.bin.gz` / `.txt.gz` file into `~/Library/Application Support/OpenFoxGo/Models/`.
    func importModel(from sourceURL: URL, replaceExisting: Bool = false) throws -> ManagedKataGoModel {
        let fm = FileManager.default
        let standardizedSource = sourceURL.standardizedFileURL
        guard fm.fileExists(atPath: standardizedSource.path) else {
            throw KataGoModelManagerError.sourceNotFound(standardizedSource.path)
        }

        let fileName = standardizedSource.lastPathComponent
        guard Self.isSupportedModelFileName(fileName) else {
            throw KataGoModelManagerError.invalidFileExtension(fileName)
        }
        guard Self.validateGzipHeader(at: standardizedSource) else {
            throw KataGoModelManagerError.invalidGzipFile(fileName)
        }

        try ensureModelsDirectoryExists()
        let destinationURL = modelsDirectoryURL.appendingPathComponent(fileName).standardizedFileURL

        // Already stored in the managed Application Support directory at the same path.
        if standardizedSource.resolvingSymlinksInPath().path == destinationURL.resolvingSymlinksInPath().path {
            if let existing = makeModelDescriptor(at: destinationURL, source: .appSupport) {
                return existing
            }
        }

        if fm.fileExists(atPath: destinationURL.path) {
            if !replaceExisting {
                // Idempotent check: if file sizes and SHA-256 hashes match, treat as already imported.
                let srcSize = (try? fm.attributesOfItem(atPath: standardizedSource.path)[.size] as? NSNumber)?.int64Value
                let dstSize = (try? fm.attributesOfItem(atPath: destinationURL.path)[.size] as? NSNumber)?.int64Value
                if let srcSize, let dstSize, srcSize == dstSize,
                   let srcHash = try? Self.sha256Hex(of: standardizedSource),
                   let dstHash = try? Self.sha256Hex(of: destinationURL),
                   srcHash == dstHash,
                   let existing = makeModelDescriptor(at: destinationURL, source: .appSupport) {
                    return existing
                }
                throw KataGoModelManagerError.fileAlreadyExists(fileName)
            }
        }

        // Copy to a hidden temporary file inside Models/ first, then atomically replace/move.
        let stagingURL = modelsDirectoryURL
            .appendingPathComponent(".import-\(UUID().uuidString).tmp")
            .standardizedFileURL
        defer { try? fm.removeItem(at: stagingURL) }

        try fm.copyItem(at: standardizedSource, to: stagingURL)
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: stagingURL, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: stagingURL, to: destinationURL)
        }

        guard let installed = makeModelDescriptor(at: destinationURL, source: .appSupport) else {
            throw KataGoModelManagerError.sourceNotFound(destinationURL.path)
        }
        return installed
    }

    /// Safely deletes a model inside `~/Library/Application Support/OpenFoxGo/Models/`.
    /// Refuses to delete any file outside the managed directory.
    func deleteManagedModel(at url: URL) throws {
        let standardized = url.standardizedFileURL
        guard isManagedURL(standardized) else {
            throw KataGoModelManagerError.cannotDeleteExternalModel(standardized.path)
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: standardized.path) else {
            return
        }
        try fm.removeItem(at: standardized)
    }

    // MARK: - Official Catalog Refresh & Verified Download

    /// Queries `katagotraining.org` API to refresh the latest published official networks for each architecture tier.
    func fetchLatestCatalog() async throws -> [KataGoModelCatalogEntry] {
        let (data, statusCode) = try await network.fetchData(from: Self.officialNetworksAPIURL)
        guard (200...299).contains(statusCode) else {
            throw KataGoModelManagerError.httpStatus(statusCode)
        }
        return try Self.parseCatalogNetworksJSON(data, fallbackCatalog: Self.defaultCatalog)
    }

    /// Parses the paginated `katagotraining.org/api/networks/` response and merges latest models with curated entries.
    static func parseCatalogNetworksJSON(
        _ data: Data,
        fallbackCatalog: [KataGoModelCatalogEntry] = defaultCatalog
    ) throws -> [KataGoModelCatalogEntry] {
        struct NetworkListResponse: Decodable {
            let results: [NetworkRecord]
        }
        struct NetworkRecord: Decodable {
            let name: String
            let created_at: String?
            let network_size: String?
            let is_random: Bool?
            let model_file: String?
            let model_file_bytes: Int64?
            let model_file_sha256: String?
        }

        let decoded: NetworkListResponse
        do {
            decoded = try JSONDecoder().decode(NetworkListResponse.self, from: data)
        } catch {
            throw KataGoModelManagerError.invalidCatalogPayload(error.localizedDescription)
        }

        var latestBySize: [String: NetworkRecord] = [:]
        for record in decoded.results {
            guard record.is_random != true,
                  let sizeKey = record.network_size?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !sizeKey.isEmpty,
                  let modelFile = record.model_file,
                  let url = URL(string: modelFile),
                  isTrustedCatalogDownloadURL(url),
                  isSupportedModelFileName(url.lastPathComponent) else {
                continue
            }
            if latestBySize[sizeKey] == nil {
                latestBySize[sizeKey] = record
            }
        }

        let merged: [KataGoModelCatalogEntry] = fallbackCatalog.map { base in
            guard let live = latestBySize[base.id],
                  let urlString = live.model_file,
                  let url = URL(string: urlString),
                  isTrustedCatalogDownloadURL(url) else {
                return base
            }
            let fileName = url.lastPathComponent
            guard isSupportedModelFileName(fileName) else { return base }
            let datePrefix = live.created_at.map { String($0.prefix(10)) } ?? base.publishedAt
            return KataGoModelCatalogEntry(
                id: base.id,
                title: base.title,
                badge: base.badge,
                summary: base.summary,
                fileName: fileName,
                downloadURL: url,
                expectedBytes: live.model_file_bytes ?? base.expectedBytes,
                expectedSHA256: live.model_file_sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? base.expectedSHA256,
                role: base.role,
                publishedAt: datePrefix
            )
        }

        return merged
    }

    /// Downloads an official catalog model, verifies gzip header & optional SHA-256 digest,
    /// and atomically installs it into `~/Library/Application Support/OpenFoxGo/Models/`.
    func downloadCatalogModel(
        _ entry: KataGoModelCatalogEntry,
        replaceExisting: Bool = true,
        progress: @escaping @Sendable (Int64, Int64) -> Void,
        onVerifying: (@Sendable () -> Void)? = nil
    ) async throws -> ManagedKataGoModel {
        guard Self.isTrustedCatalogDownloadURL(entry.downloadURL) else {
            throw KataGoModelManagerError.untrustedDownloadURL(entry.downloadURL)
        }
        guard Self.isSupportedModelFileName(entry.fileName) else {
            throw KataGoModelManagerError.invalidFileName(entry.fileName)
        }

        try ensureModelsDirectoryExists()
        let destinationURL = modelsDirectoryURL.appendingPathComponent(entry.fileName).standardizedFileURL
        if !replaceExisting, FileManager.default.fileExists(atPath: destinationURL.path) {
            throw KataGoModelManagerError.fileAlreadyExists(entry.fileName)
        }

        let downloadedTempURL = try await network.downloadFile(from: entry.downloadURL, progress: progress)
        let cleanupTempDir = downloadedTempURL.deletingLastPathComponent()
        defer {
            let fm = FileManager.default
            if cleanupTempDir.lastPathComponent.hasPrefix("OpenFoxGo-ModelDownload-") {
                try? fm.removeItem(at: cleanupTempDir)
            } else {
                try? fm.removeItem(at: downloadedTempURL)
            }
        }

        try Task.checkCancellation()
        onVerifying?()

        return try await Task.detached(priority: .userInitiated) { [modelsDirectoryURL] in
            let fm = FileManager.default
            guard Self.validateGzipHeader(at: downloadedTempURL) else {
                throw KataGoModelManagerError.invalidGzipFile(entry.fileName)
            }

            if let expectedSHA = entry.expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !expectedSHA.isEmpty {
                let actualSHA = try Self.sha256Hex(of: downloadedTempURL).lowercased()
                guard actualSHA == expectedSHA else {
                    throw KataGoModelManagerError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
                }
            }

            try fm.createDirectory(at: modelsDirectoryURL, withIntermediateDirectories: true)
            let stagingURL = modelsDirectoryURL
                .appendingPathComponent(".download-\(UUID().uuidString).tmp")
                .standardizedFileURL
            defer { try? fm.removeItem(at: stagingURL) }

            // Move or copy across volumes safely into Models/ staging path, then atomic replace/move.
            do {
                try fm.moveItem(at: downloadedTempURL, to: stagingURL)
            } catch {
                try fm.copyItem(at: downloadedTempURL, to: stagingURL)
            }

            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: stagingURL, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: stagingURL, to: destinationURL)
            }

            guard let installed = self.makeModelDescriptor(at: destinationURL, source: .appSupport) else {
                throw KataGoModelManagerError.sourceNotFound(destinationURL.path)
            }
            return installed
        }.value
    }
}
