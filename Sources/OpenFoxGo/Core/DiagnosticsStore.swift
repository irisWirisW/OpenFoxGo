import Foundation
import YehuGoKit

struct RPCDebugHistoryEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let serverType: UInt32
    let serverID: UInt32
    let messageID: Int32
    let bodyHex: String
    let succeeded: Bool
    let summary: String
    let latencyMs: Double
}

@MainActor
final class DiagnosticsStore {
    let context: AppContext
    // MARK: - Diagnostics (Secondary Utility Window)
    var dynamicConfig: DynamicServerConfiguration?
    var versionUpdate: VersionUpdateResponse?
    var probeLog: [String] = []
    var rpcDebugHistory: [RPCDebugHistoryEntry] = []

    init(context: AppContext) {
        self.context = context
    }

    var clientVersion: String { context.sdk.configuration.clientVersion }
    var logFileURL: URL { YehuGoLogger.shared.logFileURL }

    // MARK: - Local engine diagnostics

    struct KataGoSelfTestResult {
        let analysis: LocalKataGoAnalysisResult
        let warmupMilliseconds: Double
        let elapsedSeconds: Double
        var visitsPerSecond: Double { Double(analysis.rootVisits) / elapsedSeconds }
    }

    static func selfTestVisits(for config: LocalKataGoConfig) -> Int {
        max(40, min(400, config.autoStepMaxVisits))
    }

    func runKataGoSelfTest(config: LocalKataGoConfig) async throws -> KataGoSelfTestResult {
        let engine = context.localKataGoAnalysis
        let firstMove = GoMove(index: 1, color: .black, x: 15, y: 3)
        let warmupStart = CFAbsoluteTimeGetCurrent()
        _ = try await engine.analyzePosition(
            boardSize: 19, moves: [firstMove], komi: config.defaultKomi, maxVisits: 2
        )
        let warmupMilliseconds = (CFAbsoluteTimeGetCurrent() - warmupStart) * 1000

        let start = CFAbsoluteTimeGetCurrent()
        let result = try await engine.analyzePosition(
            boardSize: 19,
            moves: [
                firstMove,
                GoMove(index: 2, color: .white, x: 3, y: 15),
                GoMove(index: 3, color: .black, x: 15, y: 15),
                GoMove(index: 4, color: .white, x: 3, y: 3),
            ],
            komi: config.defaultKomi,
            maxVisits: Self.selfTestVisits(for: config)
        )
        return KataGoSelfTestResult(
            analysis: result,
            warmupMilliseconds: warmupMilliseconds,
            elapsedSeconds: max(0.001, CFAbsoluteTimeGetCurrent() - start)
        )
    }

    func recentKataGoOutput() async -> [String] {
        await context.localKataGoAnalysis.recentStderrLines(limit: 25)
    }

    // MARK: - Local diagnostic history

    func recentPacketTrace() -> [FGWPacketRecord] {
        context.sdk.sessionClient.recentPacketTrace(limit: 400)
    }

    func subscribePacketTrace() -> AsyncStream<FGWPacketRecord> {
        context.sdk.sessionClient.subscribePacketTrace()
    }

    func clearPacketTrace() {
        context.sdk.sessionClient.clearPacketTrace()
    }

    func exportPackets(_ packets: [FGWPacketRecord], to url: URL) throws {
        let data = try JSONSerialization.data(
            withJSONObject: packets.map { $0.toJSONObject() },
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: url, options: .atomic)
    }

    nonisolated static func readLogTail(at url: URL, matching keyword: String?) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            let maxTailBytes: UInt64 = 512 * 1024
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            let fileSize = (try? file.seekToEnd()) ?? 0
            try? file.seek(toOffset: fileSize > maxTailBytes ? fileSize - maxTailBytes : 0)
            let data = (try? file.readToEnd()) ?? Data()
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(400)
            guard let keyword else { return lines.joined(separator: "\n") }
            return lines.filter { $0.contains(keyword) }.joined(separator: "\n")
        }.value
    }

    // MARK: - Diagnostics Utility (⌘D) & Generic FGW RPC Console

    struct RawRPCDebugResult {
        let succeeded: Bool
        let summary: String
        let latencyMs: Double
        let rawHex: String
        let decodedTree: String
    }

    func sendDebugRawRPC(
        serverType: UInt32,
        serverID: UInt32,
        messageID: Int32,
        bodyHex: String,
        timeoutSeconds: Double = 6.0
    ) async -> RawRPCDebugResult {
        guard context.isConnectedFGW else {
            return RawRPCDebugResult(
                succeeded: false,
                summary: "错误：FGW 会话未连接，请先登录野狐账号",
                latencyMs: 0,
                rawHex: "",
                decodedTree: ""
            )
        }
        let bodyData: Data
        do {
            bodyData = try ProtobufInspector.hexToData(bodyHex)
        } catch {
            return RawRPCDebugResult(
                succeeded: false,
                summary: "请求体 Hex 解析失败：\(error.localizedDescription)",
                latencyMs: 0,
                rawHex: "",
                decodedTree: ""
            )
        }
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (reply, rtt) = try await context.sdk.sessionClient.sendRawRPC(
                serverType: serverType,
                serverID: serverID,
                messageID: messageID,
                body: bodyData,
                timeoutSeconds: timeoutSeconds
            )
            let replySvr = reply.head.serverType ?? serverType
            let replySvrID = reply.head.serverID ?? serverID
            let summary = String(
                format: "✓ 成功 · svr=%u/%u msgID=%d · %d B · %.1f ms",
                replySvr, replySvrID, reply.head.messageID, reply.body.count, rtt
            )
            recordRPCDebugHistory(
                serverType: serverType,
                serverID: serverID,
                messageID: messageID,
                bodyHex: bodyHex,
                succeeded: true,
                summary: summary,
                latencyMs: rtt
            )
            context.appendLog("RPC Debug \(serverType):\(messageID) -> \(reply.body.count)B (\(String(format: "%.0fms", rtt)))")
            return RawRPCDebugResult(
                succeeded: true,
                summary: summary,
                latencyMs: rtt,
                rawHex: ProtobufInspector.dataToHex(reply.body),
                decodedTree: ProtobufInspector.prettyPrint(reply.body)
            )
        } catch {
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            let summary = String(format: "✗ 失败 (%.1f ms) · %@", elapsed, error.localizedDescription)
            recordRPCDebugHistory(
                serverType: serverType,
                serverID: serverID,
                messageID: messageID,
                bodyHex: bodyHex,
                succeeded: false,
                summary: summary,
                latencyMs: elapsed
            )
            context.appendLog("RPC Debug \(serverType):\(messageID) 失败: \(error.localizedDescription)")
            return RawRPCDebugResult(
                succeeded: false,
                summary: summary,
                latencyMs: elapsed,
                rawHex: "",
                decodedTree: error.localizedDescription
            )
        }
    }

    private func recordRPCDebugHistory(
        serverType: UInt32,
        serverID: UInt32,
        messageID: Int32,
        bodyHex: String,
        succeeded: Bool,
        summary: String,
        latencyMs: Double
    ) {
        let entry = RPCDebugHistoryEntry(
            timestamp: Date(),
            serverType: serverType,
            serverID: serverID,
            messageID: messageID,
            bodyHex: bodyHex,
            succeeded: succeeded,
            summary: summary,
            latencyMs: latencyMs
        )
        rpcDebugHistory.insert(entry, at: 0)
        if rpcDebugHistory.count > 50 {
            rpcDebugHistory.removeLast(rpcDebugHistory.count - 50)
        }
        context.notify(.diagnostics)
    }

    func refreshDiagnosticsConfig() async {
        do {
            dynamicConfig = try await context.sdk.httpClient.fetchDynamicServerConfig()
            versionUpdate = try? await context.sdk.httpClient.checkVersionUpdate(
                uid: context.myUID,
                accountType: Int(context.currentLogin?.resolvedAccountType ?? 0)
            )
            context.appendLog("已拉取动态节点列表：共 \(dynamicConfig?.nodes.count ?? 0) 个节点")
        } catch {
            context.appendLog("节点拉取失败：\(error.localizedDescription)")
        }
        context.notify(.diagnostics)
    }

    func runTCPProbe() async {
        probeLog.insert("正在探测 FGW 网关连通性…", at: 0)
        context.notify(.diagnostics)
        let host = dynamicConfig?.fgwNodes.first?.ip ?? YehuGoConfiguration.defaultMainlandFGWNode.ip
        let port = UInt16(dynamicConfig?.fgwNodes.first?.port ?? Int(YehuGoConfiguration.defaultMainlandFGWNode.port))
        let probeClient = FGWSessionClient(configuration: context.sdk.configuration)
        let start = Date()
        do {
            _ = try await probeClient.connectAnonymous(host: host, port: port)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            probeLog.insert("✓ TCP/FGW 握手成功 \(host):\(port) (\(ms)ms)", at: 0)
            await probeClient.disconnect()
        } catch {
            probeLog.insert("✗ 探测失败 \(host):\(port) — \(error.localizedDescription)", at: 0)
        }
        context.notify(.diagnostics)
    }
}
