import AppKit
import YehuGoKit

@MainActor
final class SettingsStore {
    let context: AppContext
    var kataGoEnvReport: KataGoEnvironmentReport?
    var isProbingKataGoEnv: Bool = false
    var kataGoBenchmarkResult: KataGoBenchmarkResult?
    var isRunningKataGoBenchmark: Bool = false
    var isAutoDetectingKataGo: Bool = false
    var kataGoDiskCacheStats: LocalKataGoAnalysisCache.CacheStats?
    var cachedDiscoveredKataGoModels: [DiscoveredKataGoModel] = []
    private var hasLoadedDiscoveredModels: Bool = false
    private var isRefreshingDiscoveredModels: Bool = false

    var showMoveNumbers: Bool = false
    // Desktop Board Appearance, Sound & Navigation Preferences
    var appAppearance: AppAppearanceMode = .system
    var boardTheme: BoardAppearanceTheme = .classicKaya
    var coordinateStyle: BoardCoordinateStyle = .standardAT
    var activePlayHoverPVMode: BoardHoverPVMode = .optionKey
    var defaultSandboxBoardSize: Int = 19
    var isSoundMuted: Bool { GoSoundEngine.shared.isMuted }
    var soundVolume: Float { GoSoundEngine.shared.volume }
    var stoneSoundEnabled: Bool { GoSoundEngine.shared.stoneSoundEnabled }
    var gameStartSoundEnabled: Bool { GoSoundEngine.shared.gameStartSoundEnabled }
    var turnChimeEnabled: Bool { GoSoundEngine.shared.turnChimeEnabled }
    var byoyomiTickEnabled: Bool { GoSoundEngine.shared.byoyomiTickEnabled }
    private var needsInitialKataGoAutoDiscover: Bool = false

    private let play: PlayStore
    private let archive: ArchiveStore

    init(context: AppContext, play: PlayStore, archive: ArchiveStore) {
        self.context = context
        self.play = play
        self.archive = archive
        let loaded = context.savedCredentials
        self.appAppearance = AppAppearanceMode(rawValue: loaded.appAppearanceRaw) ?? .system
        self.boardTheme = BoardAppearanceTheme(rawValue: loaded.boardThemeRaw) ?? .classicKaya
        self.coordinateStyle = BoardCoordinateStyle(rawValue: loaded.coordinateStyleRaw) ?? .standardAT
        self.showMoveNumbers = loaded.showMoveNumbers
        self.activePlayHoverPVMode = BoardHoverPVMode(rawValue: loaded.activePlayHoverPVModeRaw) ?? .optionKey
        self.defaultSandboxBoardSize = [9, 13, 19].contains(loaded.defaultSandboxBoardSize) ? loaded.defaultSandboxBoardSize : 19
        needsInitialKataGoAutoDiscover = context.localKataGoConfig.binaryPath.isEmpty && context.localKataGoConfig.modelPath.isEmpty
        guard let sound = context.sound else { return }
        let resolvedMuted = loaded.soundMuted ?? sound.isMuted
        sound.applyPreferences(
            isMuted: resolvedMuted,
            volume: loaded.soundVolume,
            stoneSoundEnabled: loaded.stoneSoundEnabled,
            gameStartSoundEnabled: loaded.gameStartSoundEnabled,
            turnChimeEnabled: loaded.turnChimeEnabled,
            byoyomiTickEnabled: loaded.byoyomiTickEnabled
        )
    }

    func discoverKataGoIfNeeded() {
        guard needsInitialKataGoAutoDiscover else { return }
        needsInitialKataGoAutoDiscover = false
        Task { [weak self] in
            await self?.autoDetectLocalKataGoConfig(silentToast: true)
        }
    }

    // MARK: - Desktop Preferences & Local KataGo Configuration

    func setAppAppearance(_ mode: AppAppearanceMode) {
        appAppearance = mode
        context.savedCredentials.appAppearanceRaw = mode.rawValue
        DemoCredentialStore.save(context.savedCredentials)
        NSApp.appearance = mode.nsAppearance
        context.notify(.settings, .liveGame, .archive)
    }

    func setBoardTheme(_ theme: BoardAppearanceTheme) {
        boardTheme = theme
        context.savedCredentials.boardThemeRaw = theme.rawValue
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func setCoordinateStyle(_ style: BoardCoordinateStyle) {
        coordinateStyle = style
        context.savedCredentials.coordinateStyleRaw = style.rawValue
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func setActivePlayHoverPVMode(_ mode: BoardHoverPVMode) {
        activePlayHoverPVMode = mode
        context.savedCredentials.activePlayHoverPVModeRaw = mode.rawValue
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func resolvedHoverPVMode(isActivelyPlacing: Bool) -> BoardHoverPVMode {
        if activePlayHoverPVMode == .disabled {
            return .disabled
        }
        return isActivelyPlacing ? activePlayHoverPVMode : .automatic
    }

    func setDefaultSandboxBoardSize(_ size: Int) {
        let valid = [9, 13, 19].contains(size) ? size : 19
        defaultSandboxBoardSize = valid
        context.savedCredentials.defaultSandboxBoardSize = valid
        DemoCredentialStore.save(context.savedCredentials)
        if play.playMode == .sandbox && play.sandboxMoves.isEmpty && play.sandboxEngine.boardSize != valid {
            play.clearSandbox(boardSize: valid)
        }
        context.notify(.liveGame, .settings)
    }

    func setSoundMuted(_ muted: Bool, silentToast: Bool = false) {
        GoSoundEngine.shared.isMuted = muted
        context.savedCredentials.soundMuted = muted
        DemoCredentialStore.save(context.savedCredentials)
        if !silentToast {
            context.showToast(muted ? "已关闭棋盘音效" : "已开启棋盘音效")
        }
        context.notify(.liveGame, .archive, .auth, .settings)
    }

    func toggleSoundMuted() {
        setSoundMuted(!GoSoundEngine.shared.isMuted)
    }

    func setSoundVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        GoSoundEngine.shared.volume = clamped
        context.savedCredentials.soundVolume = clamped
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setStoneSoundEnabled(_ enabled: Bool) {
        GoSoundEngine.shared.stoneSoundEnabled = enabled
        context.savedCredentials.stoneSoundEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setGameStartSoundEnabled(_ enabled: Bool) {
        GoSoundEngine.shared.gameStartSoundEnabled = enabled
        context.savedCredentials.gameStartSoundEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setTurnChimeEnabled(_ enabled: Bool) {
        GoSoundEngine.shared.turnChimeEnabled = enabled
        context.savedCredentials.turnChimeEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setByoyomiTickEnabled(_ enabled: Bool) {
        GoSoundEngine.shared.byoyomiTickEnabled = enabled
        context.savedCredentials.byoyomiTickEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setRememberCredentials(_ remember: Bool) {
        context.saveCredentialsPreferences(remember: remember, autoLogin: remember ? context.savedCredentials.autoLoginOnLaunch : false)
    }

    func setAutoLoginOnLaunch(_ autoLogin: Bool) {
        guard context.savedCredentials.rememberCredentials || !autoLogin else { return }
        context.savedCredentials.autoLoginOnLaunch = autoLogin
        context.savePreferences(context.savedCredentials)
        context.notify(.auth, .settings)
    }

    func clearSavedLoginCredentials() {
        guard context.clearSavedLoginCredentials() else { return }
        context.showToast("已清除本地保存的登录账号与会话凭据（已保留偏好与引擎配置）")
    }

    func resetPreferencesToDefaults() {
        let defaults = SavedDemoCredentials()
        appAppearance = AppAppearanceMode(rawValue: defaults.appAppearanceRaw) ?? .system
        boardTheme = BoardAppearanceTheme(rawValue: defaults.boardThemeRaw) ?? .classicKaya
        coordinateStyle = BoardCoordinateStyle(rawValue: defaults.coordinateStyleRaw) ?? .standardAT
        showMoveNumbers = defaults.showMoveNumbers
        context.requireMoveConfirm = defaults.requireMoveConfirm
        play.pendingConfirmCoord = nil
        activePlayHoverPVMode = BoardHoverPVMode(rawValue: defaults.activePlayHoverPVModeRaw) ?? .optionKey
        defaultSandboxBoardSize = defaults.defaultSandboxBoardSize
        archive.autoPlayIntervalSeconds = defaults.autoPlayIntervalSeconds
        context.autoReconnectEnabled = defaults.autoReconnectEnabled
        context.localAnalysisEnabled = defaults.localAnalysisEnabled
        context.remoteAnalysisEnabled = defaults.remoteAnalysisEnabled
        context.autoAnalyzeEveryMove = defaults.autoAnalyzeEveryMove
        play.playOverlaySource = PlayOverlaySource(rawValue: defaults.playOverlaySourceRaw) ?? .localCandidatesAndTerritory

        context.savedCredentials.appAppearanceRaw = defaults.appAppearanceRaw
        context.savedCredentials.boardThemeRaw = defaults.boardThemeRaw
        context.savedCredentials.coordinateStyleRaw = defaults.coordinateStyleRaw
        context.savedCredentials.showMoveNumbers = defaults.showMoveNumbers
        context.savedCredentials.requireMoveConfirm = defaults.requireMoveConfirm
        context.savedCredentials.activePlayHoverPVModeRaw = defaults.activePlayHoverPVModeRaw
        context.savedCredentials.defaultSandboxBoardSize = defaults.defaultSandboxBoardSize
        context.savedCredentials.autoPlayIntervalSeconds = defaults.autoPlayIntervalSeconds
        context.savedCredentials.autoReconnectEnabled = defaults.autoReconnectEnabled
        context.savedCredentials.localAnalysisEnabled = defaults.localAnalysisEnabled
        context.savedCredentials.remoteAnalysisEnabled = defaults.remoteAnalysisEnabled
        context.savedCredentials.autoAnalyzeEveryMove = defaults.autoAnalyzeEveryMove
        context.savedCredentials.playOverlaySourceRaw = defaults.playOverlaySourceRaw
        context.savedCredentials.soundMuted = false
        context.savedCredentials.soundVolume = defaults.soundVolume
        context.savedCredentials.stoneSoundEnabled = defaults.stoneSoundEnabled
        context.savedCredentials.gameStartSoundEnabled = defaults.gameStartSoundEnabled
        context.savedCredentials.turnChimeEnabled = defaults.turnChimeEnabled
        context.savedCredentials.byoyomiTickEnabled = defaults.byoyomiTickEnabled

        GoSoundEngine.shared.applyPreferences(
            isMuted: false,
            volume: defaults.soundVolume,
            stoneSoundEnabled: defaults.stoneSoundEnabled,
            gameStartSoundEnabled: defaults.gameStartSoundEnabled,
            turnChimeEnabled: defaults.turnChimeEnabled,
            byoyomiTickEnabled: defaults.byoyomiTickEnabled
        )
        NSApp.appearance = appAppearance.nsAppearance
        DemoCredentialStore.save(context.savedCredentials)
        if play.playMode == .sandbox && play.sandboxMoves.isEmpty && play.sandboxEngine.boardSize != defaultSandboxBoardSize {
            play.clearSandbox(boardSize: defaultSandboxBoardSize)
        }
        context.showToast("已恢复默认偏好设置（已保留账号与 KataGo 路径配置）")
        context.notify(.liveGame, .archive, .auth, .diagnostics, .settings)
    }

    func openSettings(tabIndex: Int = 0) {
        context.onOpenSettingsTab?(tabIndex)
    }

    func updateLocalKataGoConfig(_ newConfig: LocalKataGoConfig, silentToast: Bool = false) async {
        let oldConfig = context.localKataGoConfig
        context.localKataGoConfig = newConfig
        context.savedCredentials.localKataGoConfig = newConfig
        DemoCredentialStore.save(context.savedCredentials)
        await context.localKataGoAnalysis.updateConfig(newConfig)
        await context.localKataGoGTP.updateConfig(newConfig)

        // If handicap stone count changed while sandbox is still at move 0, immediately apply setup stones
        if oldConfig.gtpHandicapStones != newConfig.gtpHandicapStones,
           play.playMode == .sandbox,
           play.sandboxMoves.isEmpty {
            play.clearSandbox(boardSize: play.sandboxEngine.boardSize)
        } else {
            let affectsResults = oldConfig.modelPath != newConfig.modelPath
                || oldConfig.humanModelPath != newConfig.humanModelPath
                || oldConfig.humanSLProfile != newConfig.humanSLProfile
                || oldConfig.rules != newConfig.rules
                || abs(oldConfig.defaultKomi - newConfig.defaultKomi) > 0.01
                || oldConfig.maxCandidateCount != newConfig.maxCandidateCount
                || abs(oldConfig.minCandidateVisitRatio - newConfig.minCandidateVisitRatio) > 0.001
                || oldConfig.pvMaxLength != newConfig.pvMaxLength

            if affectsResults {
                play.invalidateLocalResults()
                archive.invalidateLocalResults()
                if context.autoAnalyzeEveryMove && context.localAnalysisEnabled {
                    play.schedulePlayDualMoveAnalysis()
                    archive.scheduleArchiveDualStepAnalysis()
                }
            }
        }

        if oldConfig.modelPath != newConfig.modelPath || oldConfig.humanModelPath != newConfig.humanModelPath {
            Task { [weak self] in
                await self?.refreshDiscoveredLocalKataGoModels(force: true)
            }
        }

        if !silentToast {
            context.showToast(
                newConfig.isReadyForAnalysis
                    ? "本地 KataGo 配置已生效（\(newConfig.preset.displayName) · \(newConfig.activeModelFileName)）"
                    : "已保存配置（请确认可执行文件与权重路径存在）"
            )
        }
        context.notify(.liveGame, .archive, .diagnostics, .auth, .settings)
    }

    func applyLocalKataGoPreset(_ preset: KataGoPerformancePreset) async {
        let updated = context.localKataGoConfig.applyingPreset(preset)
        await updateLocalKataGoConfig(updated)
    }

    func autoDetectLocalKataGoConfig(silentToast: Bool = false) async {
        guard !isAutoDetectingKataGo else { return }
        isAutoDetectingKataGo = true
        context.notify(.diagnostics, .settings)
        defer {
            isAutoDetectingKataGo = false
            context.notify(.diagnostics, .settings)
        }
        let (discovered, models) = await Task.detached(priority: .userInitiated) { () -> (LocalKataGoConfig, [DiscoveredKataGoModel]) in
            let cfg = LocalKataGoConfig.autoDiscover()
            let list = LocalKataGoConfig.discoverAvailableModels(extraPaths: [cfg.modelPath, cfg.humanModelPath])
            return (cfg, list)
        }.value
        cachedDiscoveredKataGoModels = models
        hasLoadedDiscoveredModels = true
        if silentToast {
            guard !discovered.binaryPath.isEmpty || !discovered.modelPath.isEmpty else { return }
            var merged = context.localKataGoConfig
            if merged.binaryPath.isEmpty { merged.binaryPath = discovered.binaryPath }
            if merged.modelPath.isEmpty { merged.modelPath = discovered.modelPath }
            if merged.humanModelPath.isEmpty { merged.humanModelPath = discovered.humanModelPath }
            await updateLocalKataGoConfig(merged, silentToast: true)
        } else {
            await updateLocalKataGoConfig(discovered)
        }
    }

    /// Returns cached discovered KataGo models without blocking `@MainActor` on filesystem scans.
    /// Triggers an asynchronous background refresh on first access if not yet loaded.
    func discoveredLocalKataGoModels() -> [DiscoveredKataGoModel] {
        if !hasLoadedDiscoveredModels && !isRefreshingDiscoveredModels {
            Task { [weak self] in
                await self?.refreshDiscoveredLocalKataGoModels()
            }
        }
        return cachedDiscoveredKataGoModels
    }

    /// Scans common Homebrew/user directories off `@MainActor` and updates `cachedDiscoveredKataGoModels`.
    @discardableResult
    func refreshDiscoveredLocalKataGoModels(force: Bool = false) async -> [DiscoveredKataGoModel] {
        if !force && hasLoadedDiscoveredModels {
            return cachedDiscoveredKataGoModels
        }
        guard !isRefreshingDiscoveredModels else { return cachedDiscoveredKataGoModels }
        isRefreshingDiscoveredModels = true
        defer { isRefreshingDiscoveredModels = false }

        let extras = [context.localKataGoConfig.modelPath, context.localKataGoConfig.humanModelPath]
        let models = await Task.detached(priority: .utility) {
            LocalKataGoConfig.discoverAvailableModels(extraPaths: extras)
        }.value

        let changed = (models != cachedDiscoveredKataGoModels)
        cachedDiscoveredKataGoModels = models
        hasLoadedDiscoveredModels = true
        if changed {
            context.notify(.diagnostics)
        }
        return models
    }

    func fetchLocalKataGoRuntimeStatus() async -> KataGoEngineRuntimeStatus {
        let aRunning = await context.localKataGoAnalysis.isRunning()
        let aPID = await context.localKataGoAnalysis.processIdentifier()
        let gRunning = await context.localKataGoGTP.isRunning()
        let gPID = await context.localKataGoGTP.processIdentifier()
        let humanName: String? = context.localKataGoConfig.isHumanModelAvailable
            ? URL(fileURLWithPath: context.localKataGoConfig.humanModelPath).lastPathComponent
            : nil
        return KataGoEngineRuntimeStatus(
            isConfigured: context.localKataGoConfig.isReadyForAnalysis,
            analysisRunning: aRunning,
            analysisPID: aPID,
            gtpRunning: gRunning,
            gtpPID: gPID,
            modelName: context.localKataGoConfig.activeModelFileName,
            humanModelName: humanName
        )
    }

    func stopLocalKataGoEngines() async {
        play.stopLocalTasks()
        archive.stopLocalTasks()
        await context.localKataGoAnalysis.stop()
        await context.localKataGoGTP.stop()
        context.showToast("已停止本地 KataGo 进程并释放内存（下次分析或对弈时自动唤醒）")
        context.notify(.liveGame, .archive, .diagnostics, .settings)
    }

    func clearLocalKataGoEvalCache() async {
        await context.localKataGoAnalysis.clearEvalCache()
        context.showToast("已清空本地 KataGo 搜索与评估缓存")
        context.notify(.diagnostics, .settings)
    }

    func probeLocalKataGoEnvironment() async {
        guard !isProbingKataGoEnv else { return }
        isProbingKataGoEnv = true
        context.notify(.diagnostics, .settings)
        defer {
            isProbingKataGoEnv = false
            context.notify(.diagnostics, .settings)
        }
        do {
            let report = try await KataGoEnvironmentProbe.probe(
                binaryPath: context.localKataGoConfig.binaryPath,
                configuredBackend: context.localKataGoConfig.computeBackend
            )
            kataGoEnvReport = report
            if let warn = report.compatibilityWarning {
                context.showToast(warn, isError: true)
            } else {
                context.showToast("环境检测通过：\(report.summaryText)")
            }
        } catch {
            kataGoEnvReport = nil
            context.showToast("环境检测失败：\(error.localizedDescription)", isError: true)
        }
    }

    func runLocalKataGoBenchmark(autoApplyRecommendedThreads: Bool = true) async {
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("请先配置有效的 KataGo 可执行文件与模型权重", isError: true)
            return
        }
        guard !isRunningKataGoBenchmark else { return }
        isRunningKataGoBenchmark = true
        context.notify(.diagnostics, .settings)
        defer {
            isRunningKataGoBenchmark = false
            context.notify(.diagnostics, .settings)
        }
        do {
            let result = try await KataGoEnvironmentProbe.runBenchmark(config: context.localKataGoConfig)
            kataGoBenchmarkResult = result
            if autoApplyRecommendedThreads,
               let recThreads = result.recommendedSearchThreads,
               recThreads != context.localKataGoConfig.numSearchThreads {
                var updated = context.localKataGoConfig
                updated.numSearchThreads = max(1, min(32, recThreads))
                updated.preset = .custom
                await updateLocalKataGoConfig(updated, silentToast: true)
                context.showToast("性能基准完成：\(result.summaryText)（已自动应用推荐线程数）")
            } else {
                context.showToast("性能基准完成：\(result.summaryText)")
            }
        } catch {
            context.showToast("性能基准测试失败：\(error.localizedDescription)", isError: true)
        }
    }

    @discardableResult
    func refreshKataGoDiskCacheStats(notifyObservers: Bool = true) async -> LocalKataGoAnalysisCache.CacheStats {
        let stats = await LocalKataGoAnalysisCache.shared.stats()
        let changed = (stats != kataGoDiskCacheStats)
        kataGoDiskCacheStats = stats
        if notifyObservers && changed {
            context.notify(.diagnostics, .settings)
        }
        return stats
    }

    func clearKataGoDiskCache() async {
        await LocalKataGoAnalysisCache.shared.clearAll()
        kataGoDiskCacheStats = await LocalKataGoAnalysisCache.shared.stats()
        context.showToast("已清空本地 KataGo 磁盘局面缓存")
        context.notify(.diagnostics, .settings)
    }

    // MARK: - KataGo Visualization, Cache, Pondering & Regional Controls

    func setShowPolicyHeatmap(_ enabled: Bool) {
        guard context.showPolicyHeatmap != enabled else { return }
        context.showPolicyHeatmap = enabled
        context.savedCredentials.showPolicyHeatmap = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func setShowOwnershipStdev(_ enabled: Bool) {
        guard context.showOwnershipStdev != enabled else { return }
        context.showOwnershipStdev = enabled
        context.savedCredentials.showOwnershipStdev = enabled
        DemoCredentialStore.save(context.savedCredentials)
        if enabled && context.localAnalysisEnabled && context.autoAnalyzeEveryMove {
            play.schedulePlayDualMoveAnalysis(forceCurrent: true)
            archive.scheduleArchiveDualStepAnalysis()
        }
        context.notify(.liveGame, .archive, .settings)
    }

    func setShowDeadStoneMarkers(_ enabled: Bool) {
        guard context.showDeadStoneMarkers != enabled else { return }
        context.showDeadStoneMarkers = enabled
        context.savedCredentials.showDeadStoneMarkers = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func setDiskAnalysisCacheEnabled(_ enabled: Bool) {
        guard context.diskAnalysisCacheEnabled != enabled else { return }
        context.diskAnalysisCacheEnabled = enabled
        context.savedCredentials.diskAnalysisCacheEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.diagnostics, .settings)
    }

    func openKataGoAdvancedSettings() {
        context.onOpenDiagnosticsTab?(3)
    }

    func setShowMoveNumbers(_ enabled: Bool) {
        showMoveNumbers = enabled
        context.savedCredentials.showMoveNumbers = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func toggleShowMoveNumbers() {
        setShowMoveNumbers(!showMoveNumbers)
    }

    func setRequireMoveConfirm(_ enabled: Bool) {
        context.requireMoveConfirm = enabled
        context.savedCredentials.requireMoveConfirm = enabled
        DemoCredentialStore.save(context.savedCredentials)
        play.pendingConfirmCoord = nil
        context.notify(.liveGame, .settings)
    }

    func toggleRequireMoveConfirm() {
        setRequireMoveConfirm(!context.requireMoveConfirm)
    }

    // MARK: - Real-Time Per-Move Dual-Engine Analysis Coordinator (远端 + 本地逐手实测分析)

    func setAutoAnalyzeEveryMove(_ enabled: Bool) {
        guard context.autoAnalyzeEveryMove != enabled else { return }
        context.autoAnalyzeEveryMove = enabled
        context.savedCredentials.autoAnalyzeEveryMove = context.autoAnalyzeEveryMove
        DemoCredentialStore.save(context.savedCredentials)
        if context.autoAnalyzeEveryMove {
            play.schedulePlayDualMoveAnalysis()
            archive.scheduleArchiveDualStepAnalysis()
            let activeSources = [
                context.localAnalysisEnabled ? "本地 KataGo" : nil,
                context.remoteAnalysisEnabled ? "远端云" : nil,
            ].compactMap { $0 }
            let desc = activeSources.isEmpty ? "请至少勾选本地或远端引擎" : activeSources.joined(separator: " + ")
            context.showToast("已开启逐手自动分析（\(desc)）")
        } else {
            play.cancelRemoteAnalysis()
            play.cancelLocalAnalysis()
            archive.cancelStepAnalysis()
            Task { await context.localKataGoAnalysis.terminateAllQueries() }
            context.showToast("已暂停自动逐手分析（仍可手动点击分析）")
        }
        context.notify(.liveGame, .archive, .settings)
    }

    func toggleAutoAnalyzeEveryMove() {
        setAutoAnalyzeEveryMove(!context.autoAnalyzeEveryMove)
    }

    func setLocalAnalysisEnabled(_ enabled: Bool) {
        guard context.localAnalysisEnabled != enabled else { return }
        context.localAnalysisEnabled = enabled
        context.savedCredentials.localAnalysisEnabled = context.localAnalysisEnabled
        if !context.localAnalysisEnabled {
            play.cancelLocalAnalysis()
            archive.isEvaluatingArchiveLocal = false
            Task { await context.localKataGoAnalysis.terminateAllQueries() }
            context.showToast("已暂停本地 KataGo 自动跟算（仍可手动点击「本地深度分析」）")
        } else {
            if context.autoAnalyzeEveryMove {
                play.schedulePlayDualMoveAnalysis()
                archive.scheduleArchiveDualStepAnalysis()
            }
            context.showToast("已开启本地 KataGo 逐手自动分析 (\(context.localKataGoConfig.autoStepMaxVisits) visits)")
        }
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func toggleLocalAnalysisEnabled() {
        setLocalAnalysisEnabled(!context.localAnalysisEnabled)
    }

    func setRemoteAnalysisEnabled(_ enabled: Bool) {
        guard context.remoteAnalysisEnabled != enabled else { return }
        context.remoteAnalysisEnabled = enabled
        context.savedCredentials.remoteAnalysisEnabled = context.remoteAnalysisEnabled
        if !context.remoteAnalysisEnabled {
            play.cancelRemoteAnalysis()
            archive.isEvaluatingArchiveRemote = false
            if play.playOverlaySource == .remoteTerritoryOnly {
                play.playOverlaySource = .localCandidatesAndTerritory
                context.savedCredentials.playOverlaySourceRaw = play.playOverlaySource.rawValue
            }
            context.showToast("已关闭远端云 AI 分析（仅使用本地 KataGo，不再发送云端形势请求）")
        } else {
            if context.autoAnalyzeEveryMove {
                play.schedulePlayDualMoveAnalysis()
                archive.scheduleArchiveDualStepAnalysis()
            }
            context.showToast("已开启远端云 AI 局势分析")
        }
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func toggleRemoteAnalysisEnabled() {
        setRemoteAnalysisEnabled(!context.remoteAnalysisEnabled)
    }
}
