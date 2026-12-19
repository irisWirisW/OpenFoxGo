import CryptoKit
import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

private final class MockKataGoModelNetworkClient: KataGoModelNetworkClient, @unchecked Sendable {
    private let lock = NSLock()
    var fetchResponses: [String: (Data, Int)] = [:]
    var downloadPayloads: [String: Data] = [:]
    var failDownload = false
    private(set) var fetchedURLs: [URL] = []
    private(set) var downloadedURLs: [URL] = []

    func fetchData(from url: URL) async throws -> (Data, Int) {
        let resp: (Data, Int)? = lock.withLock {
            fetchedURLs.append(url)
            return fetchResponses[url.absoluteString]
        }
        return resp ?? (Data(), 404)
    }

    func downloadFile(
        from url: URL,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        let (shouldFail, payload): (Bool, Data) = lock.withLock {
            downloadedURLs.append(url)
            return (failDownload, downloadPayloads[url.absoluteString] ?? Data())
        }
        if shouldFail {
            throw URLError(.networkConnectionLost)
        }
        let total = Int64(payload.count)
        progress(total / 2, total)
        progress(total, total)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenFoxGo-ModelDownload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try payload.write(to: dest)
        return dest
    }
}

private func makeFakeGzipPayload(tag: String) -> Data {
    // Minimal valid gzip magic header (0x1F, 0x8B) + payload bytes.
    var data = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00])
    data.append(Data(tag.utf8))
    return data
}

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@MainActor
private func makeModelTestEnvironment(
    root: URL,
    initialConfig: LocalKataGoConfig = LocalKataGoConfig(),
    network: any KataGoModelNetworkClient = MockKataGoModelNetworkClient()
) -> (SettingsStore, KataGoModelStorage, URL, URL) {
    let modelsDir = root.appendingPathComponent("ApplicationSupport/OpenFoxGo/Models", isDirectory: true)
    let externalDir = root.appendingPathComponent("ExternalModels", isDirectory: true)
    let storage = KataGoModelStorage(
        modelsDirectoryURL: modelsDir,
        externalSearchDirectories: [externalDir],
        network: network
    )
    var prefs = SavedDemoCredentials()
    prefs.localKataGoConfig = initialConfig
    let sdk = YehuGoSDK(configuration: YehuGoConfiguration(deviceID: "test-model-device"))
    let context = AppContext(sdk: sdk, preferences: prefs, sound: nil, savePreferences: { _ in })
    let play = PlayStore(context: context)
    let archive = ArchiveStore(context: context)
    let settings = SettingsStore(context: context, play: play, archive: archive, modelStorage: storage)
    return (settings, storage, modelsDir, externalDir)
}

struct KataGoModelManagerTests {
    @Test("Default managed models directory targets Application Support/OpenFoxGo/Models")
    func defaultModelsDirectoryPath() {
        let url = KataGoModelStorage.defaultModelsDirectoryURL
        let comps = url.pathComponents
        #expect(comps.suffix(3) == ["Application Support", "OpenFoxGo", "Models"])
    }

    @Test("Filename validation, role inference, architecture summary, and URL allowlist behave safely")
    func validationAndClassificationHelpers() {
        #expect(KataGoModelStorage.isSupportedModelFileName("kata1-tf3-b10c512-s3203M-d5937M.bin.gz"))
        #expect(KataGoModelStorage.isSupportedModelFileName("custom.txt.gz"))
        #expect(!KataGoModelStorage.isSupportedModelFileName("model.zip"))
        #expect(!KataGoModelStorage.isSupportedModelFileName("../escape.bin.gz"))
        #expect(!KataGoModelStorage.isSupportedModelFileName(".hidden.bin.gz"))
        #expect(!KataGoModelStorage.isSupportedModelFileName("dir/model.bin.gz"))

        #expect(KataGoModelStorage.inferRole(fileName: "b18c384nbt-humanv0.bin.gz") == .humanSL)
        #expect(KataGoModelStorage.inferRole(fileName: "kata1-tf3-b11c768-s12802M-d6703M.bin.gz") == .main)
        #expect(KataGoModelStorage.inferArchitectureSummary(fileName: "kata1-tf3-b11c768-s12802M-d6703M.bin.gz").contains("TF3"))
        #expect(KataGoModelStorage.inferArchitectureSummary(fileName: "b18c384nbt-humanv0.bin.gz").contains("Human SL"))

        #expect(KataGoModelStorage.isTrustedCatalogDownloadURL(URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/test.bin.gz")!))
        #expect(KataGoModelStorage.isTrustedCatalogDownloadURL(URL(string: "https://github.com/lightvector/KataGo/releases/download/v1.15.0/b18c384nbt-humanv0.bin.gz")!))
        #expect(!KataGoModelStorage.isTrustedCatalogDownloadURL(URL(string: "http://media.katagotraining.org/test.bin.gz")!))
        #expect(!KataGoModelStorage.isTrustedCatalogDownloadURL(URL(string: "https://evil.example.com/model.bin.gz")!))
    }

    @Test("Importing validates gzip header, copies atomically into Models/, handles conflicts, and protects external files from deletion")
    func importConflictAndSafeDelete() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo-model-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let modelsDir = root.appendingPathComponent("Models", isDirectory: true)
        let externalDir = root.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let storage = KataGoModelStorage(modelsDirectoryURL: modelsDir, externalSearchDirectories: [externalDir])

        // 1. Reject corrupt non-gzip file.
        let corruptURL = externalDir.appendingPathComponent("corrupt.bin.gz")
        try Data("<html>404</html>".utf8).write(to: corruptURL)
        #expect(throws: KataGoModelManagerError.invalidGzipFile("corrupt.bin.gz")) {
            _ = try storage.importModel(from: corruptURL)
        }

        // 2. Import valid gzip model into managed Application Support folder.
        let srcV1 = externalDir.appendingPathComponent("kata1-b18c384nbt-test.bin.gz")
        let payloadV1 = makeFakeGzipPayload(tag: "version-1")
        try payloadV1.write(to: srcV1)

        let imported = try storage.importModel(from: srcV1)
        #expect(imported.isManaged)
        #expect(storage.isManagedURL(imported.url))
        #expect(FileManager.default.fileExists(atPath: imported.path))
        #expect(try Data(contentsOf: imported.url) == payloadV1)

        // 3. Re-importing identical file is idempotent.
        let reimported = try storage.importModel(from: srcV1, replaceExisting: false)
        #expect(reimported.url == imported.url)

        // 4. Conflicting file with same name requires replaceExisting: true.
        let payloadV2 = makeFakeGzipPayload(tag: "version-2-different-bytes")
        try payloadV2.write(to: srcV1)
        #expect(throws: KataGoModelManagerError.fileAlreadyExists("kata1-b18c384nbt-test.bin.gz")) {
            _ = try storage.importModel(from: srcV1, replaceExisting: false)
        }

        let replaced = try storage.importModel(from: srcV1, replaceExisting: true)
        #expect(try Data(contentsOf: replaced.url) == payloadV2)

        // 5. Refuse deleting external file outside managed Models/.
        #expect(throws: KataGoModelManagerError.cannotDeleteExternalModel(srcV1.standardizedFileURL.path)) {
            try storage.deleteManagedModel(at: srcV1)
        }
        #expect(FileManager.default.fileExists(atPath: srcV1.path))

        // 6. Deleting managed copy removes only the managed copy and leaves external untouched.
        try storage.deleteManagedModel(at: replaced.url)
        #expect(!FileManager.default.fileExists(atPath: replaced.path))
        #expect(FileManager.default.fileExists(atPath: srcV1.path))
    }

    @Test("Official katagotraining.org catalog JSON updates latest networks per tier and preserves curated fallbacks")
    func parseOfficialCatalogJSON() throws {
        let json = """
        {
          "count": 2,
          "results": [
            {
              "name": "kata1-tf3-b11c768-s99999M-d9999M",
              "created_at": "2026-12-18T10:00:00Z",
              "network_size": "tf3-b11c768",
              "is_random": false,
              "model_file": "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-tf3-b11c768-s99999M-d9999M.bin.gz",
              "model_file_bytes": 265000000,
              "model_file_sha256": "ABCDEF0123456789"
            },
            {
              "name": "kata1-tf3-b10c512-evil",
              "created_at": "2026-12-18T10:00:00Z",
              "network_size": "tf3-b10c512",
              "is_random": false,
              "model_file": "https://untrusted.example.com/evil.bin.gz",
              "model_file_bytes": 1234,
              "model_file_sha256": "deadbeef"
            }
          ]
        }
        """
        let merged = try KataGoModelStorage.parseCatalogNetworksJSON(Data(json.utf8))
        let flagship = try #require(merged.first(where: { $0.id == "tf3-b11c768" }))
        #expect(flagship.fileName == "kata1-tf3-b11c768-s99999M-d9999M.bin.gz")
        #expect(flagship.expectedBytes == 265_000_000)
        #expect(flagship.expectedSHA256 == "abcdef0123456789")
        #expect(flagship.publishedAt == "2026-12-18")

        // Untrusted URL must be ignored and fallback preserved.
        let balanced = try #require(merged.first(where: { $0.id == "tf3-b10c512" }))
        #expect(balanced.downloadURL.host == "media.katagotraining.org")

        // Human SL entry remains intact.
        #expect(merged.contains(where: { $0.id == "humanv0" && $0.role == .humanSL }))
    }

    @Test("Catalog download verifies SHA-256 and installs atomically into Application Support")
    func verifiedCatalogDownload() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo-model-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let goodPayload = makeFakeGzipPayload(tag: "verified-tf3-weights")
        let goodURL = URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-tf3-b10c512-mock.bin.gz")!
        let badURL = URL(string: "https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-tf3-b10c512-bad.bin.gz")!

        let mockNet = MockKataGoModelNetworkClient()
        mockNet.downloadPayloads[goodURL.absoluteString] = goodPayload
        mockNet.downloadPayloads[badURL.absoluteString] = makeFakeGzipPayload(tag: "tampered-payload")

        let storage = KataGoModelStorage(
            modelsDirectoryURL: root.appendingPathComponent("Models", isDirectory: true),
            externalSearchDirectories: [],
            network: mockNet
        )

        // 1. Valid SHA-256 download succeeds and lands in Models/.
        let goodEntry = KataGoModelCatalogEntry(
            id: "tf3-b10c512",
            title: "Mock TF3",
            badge: "推荐",
            summary: "Test",
            fileName: "kata1-tf3-b10c512-mock.bin.gz",
            downloadURL: goodURL,
            expectedBytes: Int64(goodPayload.count),
            expectedSHA256: sha256Hex(goodPayload),
            role: .main,
            publishedAt: "2026-12-18"
        )
        let saved = try await storage.downloadCatalogModel(goodEntry, progress: { _, _ in })
        #expect(saved.isManaged)
        #expect(saved.fileName == goodEntry.fileName)
        #expect(try Data(contentsOf: saved.url) == goodPayload)

        // 2. SHA-256 mismatch rejects file without writing into Models/.
        let badEntry = KataGoModelCatalogEntry(
            id: "tf3-bad",
            title: "Tampered",
            badge: "测试",
            summary: "Test",
            fileName: "kata1-tf3-b10c512-bad.bin.gz",
            downloadURL: badURL,
            expectedBytes: 100,
            expectedSHA256: String(repeating: "0", count: 64),
            role: .main,
            publishedAt: "2026-12-18"
        )
        do {
            _ = try await storage.downloadCatalogModel(badEntry, progress: { _, _ in })
            Issue.record("Expected checksumMismatch error")
        } catch let err as KataGoModelManagerError {
            if case .checksumMismatch = err {
                // expected
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: storage.modelsDirectoryURL.appendingPathComponent(badEntry.fileName).path))
    }

    @Test("SettingsStore migrates active external model to Application Support and falls back cleanly on delete")
    @MainActor
    func settingsStoreMigrationAndDeleteFallback() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openfoxgo-model-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let externalDir = root.appendingPathComponent("ExternalModels", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let extModelA = externalDir.appendingPathComponent("kata1-b18c384nbt-a.bin.gz")
        let extModelB = externalDir.appendingPathComponent("kata1-tf3-b10c512-b.bin.gz")
        try makeFakeGzipPayload(tag: "model-a").write(to: extModelA)
        try makeFakeGzipPayload(tag: "model-b").write(to: extModelB)

        var cfg = LocalKataGoConfig()
        cfg.modelPath = extModelA.standardizedFileURL.path

        let (settings, storage, _, _) = makeModelTestEnvironment(root: root, initialConfig: cfg)
        await settings.refreshDiscoveredLocalKataGoModels(force: true)

        #expect(settings.managedKataGoModels.isEmpty)
        #expect(settings.externalKataGoModels.count == 2)
        #expect(!settings.isActiveMainModelManaged)

        // Copy active external model A into Application Support -> active modelPath seamlessly updates to managed copy.
        let extItemA = try #require(settings.externalKataGoModels.first(where: { $0.fileName == "kata1-b18c384nbt-a.bin.gz" }))
        let copiedA = try await settings.copyExternalModelToAppSupport(extItemA)
        #expect(copiedA.isManaged)
        #expect(settings.context.localKataGoConfig.modelPath == copiedA.path)
        #expect(settings.isActiveMainModelManaged)
        #expect(storage.isManagedPath(settings.context.localKataGoConfig.modelPath))

        // Copy remaining external model B as well.
        let copiedCount = await settings.copyAllExternalModelsToAppSupport()
        #expect(copiedCount == 1)
        #expect(settings.managedKataGoModels.count == 2)

        // Deleting active model A should fall back to managed model B.
        try await settings.deleteManagedKataGoModel(copiedA)
        #expect(settings.managedKataGoModels.count == 1)
        #expect(settings.context.localKataGoConfig.modelPath.hasSuffix("kata1-tf3-b10c512-b.bin.gz"))
        #expect(settings.isActiveMainModelManaged)
    }
}
