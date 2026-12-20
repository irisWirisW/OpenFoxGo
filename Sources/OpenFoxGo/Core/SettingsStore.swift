import AppKit
import YehuGoKit

@MainActor
final class SettingsStore {
    let context: AppContext
    var kataGoEnvReport: KataGoEnvironmentReport?
    var isProbingKataGoEnv: Bool = false
    var isProbingRemoteKataGo: Bool = false
    var lastRemoteProbeResult: KataGoRemoteProbeResult?
    var kataGoBenchmarkResult: KataGoBenchmarkResult?
    var isRunningKataGoBenchmark: Bool = false
    var isAutoDetectingKataGo: Bool = false
    var isRecoveringKataGoEngine: Bool = false
    var kataGoLifecycleState: KataGoEngineLifecycleState = .stopped
    var kataGoDiskCacheStats: LocalKataGoAnalysisCache.CacheStats?
    var kataGoCompiledCacheStats: KataGoCompiledCacheStats?
    var cachedDiscoveredKataGoModels: [DiscoveredKataGoModel] = []
    var managedKataGoModels: [ManagedKataGoModel] = []
    var externalKataGoModels: [ManagedKataGoModel] = []
    var officialModelCatalog: [KataGoModelCatalogEntry] = KataGoModelStorage.defaultCatalog
    var isRefreshingOfficialModelCatalog: Bool = false
    var officialModelCatalogUpdatedAt: Date?
    var modelDownloadState: KataGoModelDownloadState = .idle
    var isCopyingKataGoModels: Bool = false
    let modelStorage: KataGoModelStorage
    private var hasLoadedDiscoveredModels: Bool = false
    private var isRefreshingDiscoveredModels: Bool = false
    private var needsAdditionalModelRefresh: Bool = false
    private var activeModelRefreshTask: Task<[DiscoveredKataGoModel], Never>?
    private var activeModelDownloadTask: Task<Void, Never>?
    nonisolated(unsafe) private var lifecycleObserverTask: Task<Void, Never>?

    var modelsDirectoryURL: URL { modelStorage.modelsDirectoryURL }

    var kataGoModelStorageStats: KataGoModelStorageStats {
        let managedBytes = managedKataGoModels.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
        return KataGoModelStorageStats(
            managedCount: managedKataGoModels.count,
            managedBytes: managedBytes,
            externalCount: externalKataGoModels.count,
            directoryURL: modelStorage.modelsDirectoryURL
        )
    }

    var isActiveMainModelManaged: Bool {
        modelStorage.isManagedPath(context.localKataGoConfig.modelPath)
    }

    var isActiveHumanModelManaged: Bool {
        modelStorage.isManagedPath(context.localKataGoConfig.humanModelPath)
    }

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
    var voiceCountdownEnabled: Bool { GoSoundEngine.shared.voiceCountdownEnabled }
    var autoSaveFinishedGames: Bool { context.autoSaveFinishedGames }
    var autoQueueFinishedGameReview: Bool { context.autoQueueFinishedGameReview }
    var autoRejoinOnReconnect: Bool { context.autoRejoinOnReconnect }
    var desktopNotificationsEnabled: Bool { context.desktopNotificationsEnabled }
    private var needsInitialKataGoAutoDiscover: Bool = false

    private let play: PlayStore
    private let archive: ArchiveStore

    init(
        context: AppContext,
        play: PlayStore,
        archive: ArchiveStore,
        modelStorage: KataGoModelStorage = KataGoModelStorage()
    ) {
        self.context = context
        self.play = play
        self.archive = archive
        self.modelStorage = modelStorage
        let loaded = context.savedCredentials
        self.appAppearance = AppAppearanceMode(rawValue: loaded.appAppearanceRaw) ?? .system
        self.boardTheme = BoardAppearanceTheme(rawValue: loaded.boardThemeRaw) ?? .classicKaya
        self.coordinateStyle = BoardCoordinateStyle(rawValue: loaded.coordinateStyleRaw) ?? .standardAT
        self.showMoveNumbers = loaded.showMoveNumbers
        self.activePlayHoverPVMode = BoardHoverPVMode(rawValue: loaded.activePlayHoverPVModeRaw) ?? .optionKey
        self.defaultSandboxBoardSize = [9, 13, 19].contains(loaded.defaultSandboxBoardSize) ? loaded.defaultSandboxBoardSize : 19
        needsInitialKataGoAutoDiscover = !context.localKataGoConfig.remoteConfig.mode.isRemote
            && context.localKataGoConfig.binaryPath.isEmpty
            && context.localKataGoConfig.modelPath.isEmpty
        guard let sound = context.sound else { return }
        let resolvedMuted = loaded.soundMuted ?? sound.isMuted
        sound.applyPreferences(
            isMuted: resolvedMuted,
            volume: loaded.soundVolume,
            stoneSoundEnabled: loaded.stoneSoundEnabled,
            gameStartSoundEnabled: loaded.gameStartSoundEnabled,
            turnChimeEnabled: loaded.turnChimeEnabled,
            byoyomiTickEnabled: loaded.byoyomiTickEnabled,
            voiceCountdownEnabled: loaded.voiceCountdownEnabled
        )
    }

    deinit {
        lifecycleObserverTask?.cancel()
    }

    func startObservingKataGoLifecycleIfNeeded() {
        guard lifecycleObserverTask == nil else { return }
        let engine = context.localKataGoAnalysis
        lifecycleObserverTask = Task { [weak self] in
            let stream = await engine.observeLifecycleStates()
            for await state in stream {
                if Task.isCancelled { break }
                guard let self else { break }
                if self.kataGoLifecycleState != state {
                    self.kataGoLifecycleState = state
                    self.context.notify(.settings, .diagnostics)
                }
            }
        }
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
        NSApp?.appearance = mode.nsAppearance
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

    func setVoiceCountdownEnabled(_ enabled: Bool) {
        GoSoundEngine.shared.voiceCountdownEnabled = enabled
        context.savedCredentials.voiceCountdownEnabled = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setAutoSaveFinishedGames(_ enabled: Bool) {
        context.autoSaveFinishedGames = enabled
        context.savedCredentials.autoSaveFinishedGames = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setAutoQueueFinishedGameReview(_ enabled: Bool) {
        context.autoQueueFinishedGameReview = enabled
        context.savedCredentials.autoQueueFinishedGameReview = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setAutoRejoinOnReconnect(_ enabled: Bool) {
        context.autoRejoinOnReconnect = enabled
        context.savedCredentials.autoRejoinOnReconnect = enabled
        DemoCredentialStore.save(context.savedCredentials)
        context.notify(.settings)
    }

    func setDesktopNotificationsEnabled(_ enabled: Bool) {
        context.desktopNotificationsEnabled = enabled
        context.savedCredentials.desktopNotificationsEnabled = enabled
        if let svc = context.notifications as? DesktopNotificationService {
            svc.isEnabled = enabled
        }
        if enabled {
            context.notifications.requestAuthorizationIfNeeded()
        }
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
        context.autoAnalyzeScenes = defaults.autoAnalyzeScenes
        play.playOverlayLayers = defaults.playOverlayLayers
        context.showPolicyHeatmap = defaults.showPolicyHeatmap
        context.showOwnershipStdev = defaults.showOwnershipStdev
        context.showDeadStoneMarkers = defaults.showDeadStoneMarkers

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
        context.savedCredentials.autoAnalyzeScenes = defaults.autoAnalyzeScenes
        context.savedCredentials.playOverlayLayers = defaults.playOverlayLayers
        context.savedCredentials.showPolicyHeatmap = defaults.showPolicyHeatmap
        context.savedCredentials.showOwnershipStdev = defaults.showOwnershipStdev
        context.savedCredentials.showDeadStoneMarkers = defaults.showDeadStoneMarkers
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
        NSApp?.appearance = appAppearance.nsAppearance
        context.savePreferences(context.savedCredentials)
        if play.playMode == .sandbox && play.sandboxMoves.isEmpty && play.sandboxEngine.boardSize != defaultSandboxBoardSize {
            play.clearSandbox(boardSize: defaultSandboxBoardSize)
        }
        context.showToast("已恢复默认偏好设置（已保留账号与 KataGo 路径配置）")
        context.notify(.liveGame, .archive, .auth, .diagnostics, .settings)
    }

    func openSettings(tabIndex: Int = 0) {
        context.onOpenSettingsTab?(tabIndex)
    }

    func openKataGoModelManager() {
        context.onOpenModelManager?()
    }

    func openKataGoConfig() {
        context.onOpenKataGoConfig?()
    }

    func updateLocalKataGoConfig(_ newConfig: LocalKataGoConfig, silentToast: Bool = false) async {
        let oldConfig = context.localKataGoConfig
        context.localKataGoConfig = newConfig
        context.savedCredentials.localKataGoConfig = newConfig
        context.savePreferences(context.savedCredentials)
        await context.kataGoEngineHub.updateConfig(newConfig)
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
                if context.localAnalysisEnabled {
                    if play.isAutoAnalyzeEnabledForCurrentMode {
                        play.schedulePlayDualMoveAnalysis()
                    }
                    if archive.isAutoAnalyzeEnabled {
                        archive.scheduleArchiveDualStepAnalysis()
                    }
                }
            }
        }

        if oldConfig.modelPath != newConfig.modelPath
            || oldConfig.humanModelPath != newConfig.humanModelPath
            || oldConfig.quickScanModelPath != newConfig.quickScanModelPath {
            Task { [weak self] in
                await self?.refreshDiscoveredLocalKataGoModels(force: true)
            }
        }

        if !silentToast {
            let msg: String
            if newConfig.remoteConfig.mode.isRemote {
                msg = newConfig.isReadyForAnalysis
                    ? "远程 KataGo 算力配置已生效（\(newConfig.remoteConfig.mode.displayName) · \(newConfig.remoteConfig.displayEndpointSummary)）"
                    : "已保存远程算力配置（请完善远程地址或启动命令）"
            } else {
                msg = newConfig.isReadyForAnalysis
                    ? "本地 KataGo 配置已生效（\(newConfig.preset.displayName) · \(newConfig.activeModelFileName)）"
                    : "已保存配置（请确认可执行文件与权重路径存在）"
            }
            context.showToast(msg)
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
        let storage = modelStorage
        let currentExtras = [context.localKataGoConfig.modelPath, context.localKataGoConfig.humanModelPath]
        let (discovered, managed, external) = await Task.detached(priority: .userInitiated) { () -> (LocalKataGoConfig, [ManagedKataGoModel], [ManagedKataGoModel]) in
            var cfg = LocalKataGoConfig.autoDiscover()
            let scanned = storage.scanModels(extraPaths: currentExtras + [cfg.modelPath, cfg.humanModelPath])
            // Prefer Application Support managed models when available.
            if let preferredMain = scanned.managed.first(where: { !$0.isHumanSLModel })
                ?? scanned.external.first(where: { !$0.isHumanSLModel }) {
                cfg.modelPath = preferredMain.path
            }
            if let preferredHuman = scanned.managed.first(where: { $0.isHumanSLModel })
                ?? scanned.external.first(where: { $0.isHumanSLModel }) {
                cfg.humanModelPath = preferredHuman.path
            }
            return (cfg, scanned.managed, scanned.external)
        }.value

        applyScannedModels(managed: managed, external: external, activeConfig: discovered)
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

    /// Scans Application Support (`~/Library/Application Support/OpenFoxGo/Models`) and external
    /// Homebrew/user directories off `@MainActor`, updating both managed and discovered model inventories.
    @discardableResult
    func refreshDiscoveredLocalKataGoModels(force: Bool = false) async -> [DiscoveredKataGoModel] {
        if !force && hasLoadedDiscoveredModels {
            return cachedDiscoveredKataGoModels
        }
        if isRefreshingDiscoveredModels {
            if force {
                needsAdditionalModelRefresh = true
            }
            if let inFlight = activeModelRefreshTask {
                return await inFlight.value
            }
            return cachedDiscoveredKataGoModels
        }

        isRefreshingDiscoveredModels = true
        let task = Task { @MainActor [weak self] () -> [DiscoveredKataGoModel] in
            guard let self else { return [] }
            defer {
                self.isRefreshingDiscoveredModels = false
                self.activeModelRefreshTask = nil
            }

            repeat {
                self.needsAdditionalModelRefresh = false
                let storage = self.modelStorage
                let cfg = self.context.localKataGoConfig
                let extras = [cfg.modelPath, cfg.humanModelPath]
                let (managed, external) = await Task.detached(priority: .utility) {
                    storage.scanModels(extraPaths: extras)
                }.value

                let changed = self.applyScannedModels(
                    managed: managed,
                    external: external,
                    activeConfig: self.context.localKataGoConfig
                )
                if changed {
                    self.context.notify(.diagnostics, .settings)
                }
            } while self.needsAdditionalModelRefresh

            return self.cachedDiscoveredKataGoModels
        }
        activeModelRefreshTask = task
        return await task.value
    }

    @discardableResult
    private func applyScannedModels(
        managed: [ManagedKataGoModel],
        external: [ManagedKataGoModel],
        activeConfig: LocalKataGoConfig
    ) -> Bool {
        let managedNames = Set(managed.map(\.fileName))
        let activePaths = Set([activeConfig.modelPath, activeConfig.humanModelPath].filter { !$0.isEmpty })

        // Build deduplicated DiscoveredKataGoModel list prioritizing Application Support models.
        var combined: [DiscoveredKataGoModel] = managed.map(\.discoveredModel)
        for ext in external {
            // Avoid showing duplicate external copy in quick pickers when already saved in Application Support,
            // unless the user's current active configuration specifically points to that external path.
            if managedNames.contains(ext.fileName) && !activePaths.contains(ext.path) {
                continue
            }
            combined.append(ext.discoveredModel)
        }

        let changed = (managed != managedKataGoModels)
            || (external != externalKataGoModels)
            || (combined != cachedDiscoveredKataGoModels)
        managedKataGoModels = managed
        externalKataGoModels = external
        cachedDiscoveredKataGoModels = combined
        hasLoadedDiscoveredModels = true
        return changed
    }

    // MARK: - KataGo Application Support Model Management

    func ensureModelsDirectoryURL() -> URL {
        _ = try? modelStorage.ensureModelsDirectoryExists()
        return modelStorage.modelsDirectoryURL
    }

    func managedModel(matchingFileName fileName: String) -> ManagedKataGoModel? {
        managedKataGoModels.first { $0.fileName == fileName }
    }

    func activateMainKataGoModel(_ model: ManagedKataGoModel) async {
        var cfg = context.localKataGoConfig
        cfg.modelPath = model.path
        await updateLocalKataGoConfig(cfg)
    }

    func activateQuickScanKataGoModel(_ model: ManagedKataGoModel?) async {
        var cfg = context.localKataGoConfig
        cfg.quickScanModelPath = model?.path ?? ""
        await updateLocalKataGoConfig(cfg)
    }

    func activateHumanKataGoModel(_ model: ManagedKataGoModel) async {
        var cfg = context.localKataGoConfig
        cfg.humanModelPath = model.path
        await updateLocalKataGoConfig(cfg)
    }

    func clearHumanKataGoModel() async {
        guard !context.localKataGoConfig.humanModelPath.isEmpty else { return }
        var cfg = context.localKataGoConfig
        cfg.humanModelPath = ""
        await updateLocalKataGoConfig(cfg, silentToast: true)
        context.showToast("已清除 Human SL 拟人权重配置")
    }

    /// Copies a local `.bin.gz` / `.txt.gz` model file into `~/Library/Application Support/OpenFoxGo/Models/`.
    @discardableResult
    func importKataGoModel(
        from sourceURL: URL,
        replaceExisting: Bool = false,
        activateAfterImport: Bool = true
    ) async throws -> ManagedKataGoModel {
        isCopyingKataGoModels = true
        context.notify(.settings, .diagnostics)
        defer {
            isCopyingKataGoModels = false
            context.notify(.settings, .diagnostics)
        }

        let storage = modelStorage
        let imported = try await Task.detached(priority: .userInitiated) {
            try storage.importModel(from: sourceURL, replaceExisting: replaceExisting)
        }.value

        await refreshDiscoveredLocalKataGoModels(force: true)

        var cfg = context.localKataGoConfig
        var activated = false
        if imported.isHumanSLModel {
            if activateAfterImport || cfg.humanModelPath.isEmpty || cfg.humanModelPath == sourceURL.standardizedFileURL.path {
                cfg.humanModelPath = imported.path
                activated = true
            }
        } else {
            if activateAfterImport || !cfg.isModelAvailable || cfg.modelPath == sourceURL.standardizedFileURL.path {
                cfg.modelPath = imported.path
                activated = true
            }
        }

        if activated {
            await updateLocalKataGoConfig(cfg, silentToast: true)
            context.showToast("已导入并启用模型「\(imported.fileName)」（保存至 Application Support）")
        } else {
            context.showToast("已导入模型「\(imported.fileName)」至 Application Support")
            context.notify(.settings, .diagnostics)
        }
        return imported
    }

    /// Copies an external model (e.g. Homebrew or Downloads) into `~/Library/Application Support/OpenFoxGo/Models/`.
    /// If the external model is currently active in `localKataGoConfig`, seamlessly switches to the managed copy.
    @discardableResult
    func copyExternalModelToAppSupport(
        _ model: ManagedKataGoModel,
        activateAfterCopy: Bool = false
    ) async throws -> ManagedKataGoModel {
        isCopyingKataGoModels = true
        context.notify(.settings, .diagnostics)
        defer {
            isCopyingKataGoModels = false
            context.notify(.settings, .diagnostics)
        }

        let storage = modelStorage
        let copied = try await Task.detached(priority: .userInitiated) {
            try storage.importModel(from: model.url, replaceExisting: false)
        }.value

        await refreshDiscoveredLocalKataGoModels(force: true)

        var cfg = context.localKataGoConfig
        var configChanged = false
        if copied.isHumanSLModel {
            if activateAfterCopy || cfg.humanModelPath == model.path || cfg.humanModelPath.isEmpty {
                cfg.humanModelPath = copied.path
                configChanged = true
            }
        } else {
            if activateAfterCopy || cfg.modelPath == model.path || !cfg.isModelAvailable {
                cfg.modelPath = copied.path
                configChanged = true
            }
        }

        if configChanged {
            await updateLocalKataGoConfig(cfg, silentToast: true)
            context.showToast("已保存「\(copied.fileName)」到 Application Support 并切换启用")
        } else {
            context.showToast("已复制「\(copied.fileName)」到 Application Support")
            context.notify(.settings, .diagnostics)
        }
        return copied
    }

    /// Copies all external models not yet present in `~/Library/Application Support/OpenFoxGo/Models/`.
    @discardableResult
    func copyAllExternalModelsToAppSupport() async -> Int {
        guard !isCopyingKataGoModels else { return 0 }
        let existingNames = Set(managedKataGoModels.map(\.fileName))
        let candidates = externalKataGoModels.filter { !existingNames.contains($0.fileName) }
        guard !candidates.isEmpty else {
            context.showToast("所有已发现的外部模型均已保存在 Application Support 中")
            return 0
        }

        isCopyingKataGoModels = true
        context.notify(.settings, .diagnostics)
        defer {
            isCopyingKataGoModels = false
            context.notify(.settings, .diagnostics)
        }

        let storage = modelStorage
        let results: [(sourcePath: String, copied: ManagedKataGoModel)] = await Task.detached(priority: .userInitiated) {
            var imported: [(String, ManagedKataGoModel)] = []
            for item in candidates {
                if let saved = try? storage.importModel(from: item.url, replaceExisting: false) {
                    imported.append((item.path, saved))
                }
            }
            return imported
        }.value

        await refreshDiscoveredLocalKataGoModels(force: true)

        var cfg = context.localKataGoConfig
        var switched = false
        for (sourcePath, saved) in results {
            if cfg.modelPath == sourcePath {
                cfg.modelPath = saved.path
                switched = true
            }
            if cfg.humanModelPath == sourcePath {
                cfg.humanModelPath = saved.path
                switched = true
            }
        }
        if switched {
            await updateLocalKataGoConfig(cfg, silentToast: true)
        }
        if results.isEmpty {
            context.showToast("未能复制外部模型，请检查磁盘空间与文件权限", isError: true)
        } else {
            let suffix = switched ? "，并已自动切换到应用目录副本" : ""
            context.showToast("已将 \(results.count) 个模型复制到 Application Support\(suffix)")
        }
        context.notify(.settings, .diagnostics)
        return results.count
    }

    /// Deletes a managed model inside `~/Library/Application Support/OpenFoxGo/Models/`.
    /// If the deleted model is currently active, stops running engines first and falls back cleanly.
    func deleteManagedKataGoModel(_ model: ManagedKataGoModel) async throws {
        guard model.isManaged, modelStorage.isManagedURL(model.url) else {
            throw KataGoModelManagerError.cannotDeleteExternalModel(model.path)
        }

        let deletingActiveMain = (context.localKataGoConfig.modelPath == model.path)
        let deletingActiveHuman = (context.localKataGoConfig.humanModelPath == model.path)
        let deletingActiveQuickScan = (context.localKataGoConfig.quickScanModelPath == model.path)
        if deletingActiveMain || deletingActiveHuman || deletingActiveQuickScan {
            play.stopLocalTasks()
            archive.stopLocalTasks()
            await context.kataGoEngineHub.stopAll()
            await context.localKataGoGTP.stop()
        }

        let storage = modelStorage
        try await Task.detached(priority: .userInitiated) {
            try storage.deleteManagedModel(at: model.url)
        }.value

        await refreshDiscoveredLocalKataGoModels(force: true)

        if deletingActiveMain || deletingActiveHuman || deletingActiveQuickScan {
            var cfg = context.localKataGoConfig
            if deletingActiveMain {
                let fallback = managedKataGoModels.first(where: { !$0.isHumanSLModel })
                    ?? externalKataGoModels.first(where: { !$0.isHumanSLModel })
                cfg.modelPath = fallback?.path ?? ""
            }
            if deletingActiveHuman {
                let fallbackHuman = managedKataGoModels.first(where: { $0.isHumanSLModel })
                    ?? externalKataGoModels.first(where: { $0.isHumanSLModel })
                cfg.humanModelPath = fallbackHuman?.path ?? ""
            }
            if deletingActiveQuickScan {
                cfg.quickScanModelPath = ""
            }
            await updateLocalKataGoConfig(cfg, silentToast: true)
        }

        context.showToast("已从 Application Support 删除模型「\(model.fileName)」")
        context.notify(.settings, .diagnostics, .liveGame, .archive)
    }

    /// Refreshes the official online model catalog from `katagotraining.org`.
    func refreshOfficialModelCatalog() async {
        guard !isRefreshingOfficialModelCatalog else { return }
        isRefreshingOfficialModelCatalog = true
        context.notify(.settings, .diagnostics)
        defer {
            isRefreshingOfficialModelCatalog = false
            context.notify(.settings, .diagnostics)
        }

        do {
            let latest = try await modelStorage.fetchLatestCatalog()
            officialModelCatalog = latest
            officialModelCatalogUpdatedAt = Date()
            context.showToast("已同步 katagotraining.org 最新官方权重列表")
        } catch {
            context.showToast("刷新官方模型目录失败：\(error.localizedDescription)", isError: true)
        }
    }

    /// Starts downloading an official KataGo model directly into `~/Library/Application Support/OpenFoxGo/Models/`.
    func startOfficialModelDownload(_ entry: KataGoModelCatalogEntry, activateIfUnconfigured: Bool = true) {
        guard !modelDownloadState.isBusy else {
            context.showToast("当前已有模型正在下载，请等待完成或取消后再试", isError: true)
            return
        }

        modelDownloadState = .downloading(
            entry: entry,
            progress: 0,
            receivedBytes: 0,
            totalBytes: entry.expectedBytes
        )
        context.notify(.settings, .diagnostics)

        let storage = modelStorage
        let throttle = ProgressEmitThrottle(intervalSeconds: 0.08)
        activeModelDownloadTask = Task { [weak self] in
            guard let self else { return }

            do {
                let saved = try await storage.downloadCatalogModel(
                    entry,
                    replaceExisting: true,
                    progress: { [weak self] received, expected in
                        let resolvedTotal = expected > 0 ? expected : entry.expectedBytes
                        let forceEmit = resolvedTotal > 0 && received >= resolvedTotal
                        guard throttle.shouldEmit(force: forceEmit) else { return }
                        let frac = resolvedTotal > 0 ? min(1.0, max(0.0, Double(received) / Double(resolvedTotal))) : 0.0
                        Task { @MainActor [weak self] in
                            guard let self, case .downloading(let cur, _, _, _) = self.modelDownloadState, cur.id == entry.id else {
                                return
                            }
                            self.modelDownloadState = .downloading(
                                entry: entry,
                                progress: frac,
                                receivedBytes: received,
                                totalBytes: resolvedTotal
                            )
                            self.context.notify(.settings)
                        }
                    },
                    onVerifying: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.modelDownloadState = .verifying(entry: entry)
                            self.context.notify(.settings)
                        }
                    }
                )

                self.modelDownloadState = .idle
                self.activeModelDownloadTask = nil
                await self.refreshDiscoveredLocalKataGoModels(force: true)

                var cfg = self.context.localKataGoConfig
                var autoActivated = false
                if activateIfUnconfigured {
                    if saved.isHumanSLModel && cfg.humanModelPath.isEmpty {
                        cfg.humanModelPath = saved.path
                        autoActivated = true
                    } else if !saved.isHumanSLModel && !cfg.isModelAvailable {
                        cfg.modelPath = saved.path
                        autoActivated = true
                    }
                }
                if autoActivated {
                    await self.updateLocalKataGoConfig(cfg, silentToast: true)
                    self.context.showToast("模型「\(saved.fileName)」已下载并自动启用")
                } else {
                    self.context.showToast("模型「\(saved.fileName)」已校验并保存到 Application Support")
                    self.context.notify(.settings, .diagnostics)
                }
            } catch is CancellationError {
                self.modelDownloadState = .idle
                self.activeModelDownloadTask = nil
                self.context.notify(.settings, .diagnostics)
            } catch let modelErr as KataGoModelManagerError where modelErr == .downloadCancelled {
                self.modelDownloadState = .idle
                self.activeModelDownloadTask = nil
                self.context.notify(.settings, .diagnostics)
            } catch {
                self.modelDownloadState = .failed(fileName: entry.fileName, message: error.localizedDescription)
                self.activeModelDownloadTask = nil
                self.context.showToast("下载模型失败：\(error.localizedDescription)", isError: true)
                self.context.notify(.settings, .diagnostics)
            }
        }
    }

    func cancelOfficialModelDownload() {
        activeModelDownloadTask?.cancel()
        activeModelDownloadTask = nil
        if modelDownloadState.isBusy {
            modelDownloadState = .idle
            context.showToast("已取消模型下载")
            context.notify(.settings, .diagnostics)
        }
    }

    func clearModelDownloadError() {
        if case .failed = modelDownloadState {
            modelDownloadState = .idle
            context.notify(.settings)
        }
    }

    func fetchLocalKataGoRuntimeStatus() async -> KataGoEngineRuntimeStatus {
        startObservingKataGoLifecycleIfNeeded()
        let aRunning = await context.localKataGoAnalysis.isRunning()
        let aPID = await context.localKataGoAnalysis.processIdentifier()
        let lifecycle = await context.localKataGoAnalysis.lifecycleState()
        kataGoLifecycleState = lifecycle
        let gRunning = await context.localKataGoGTP.isRunning()
        let gPID = await context.localKataGoGTP.processIdentifier()
        let qsRunning = await context.kataGoEngineHub.isQuickScanRunning()
        let qsPID = await context.kataGoEngineHub.quickScanPID()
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
            humanModelName: humanName,
            lifecycleState: lifecycle,
            quickScanRunning: qsRunning,
            quickScanPID: qsPID,
            quickScanModelName: context.localKataGoConfig.activeQuickScanModelFileName
        )
    }

    /// One-click engine recovery: stops any wedged local processes, restarts & re-warms `katago analysis`,
    /// and resumes active auto-analysis if enabled.
    func recoverLocalKataGoEngine() async {
        guard context.localKataGoConfig.isReadyForAnalysis else {
            context.showToast("请先配置有效的 KataGo 可执行文件与权重模型", isError: true)
            return
        }
        guard !isRecoveringKataGoEngine else { return }
        startObservingKataGoLifecycleIfNeeded()
        isRecoveringKataGoEngine = true
        context.notify(.settings, .diagnostics)
        defer {
            isRecoveringKataGoEngine = false
            context.notify(.settings, .diagnostics)
        }

        play.stopLocalTasks()
        archive.stopLocalTasks()
        await context.kataGoEngineHub.stopQuickScan()
        await context.localKataGoGTP.stop()

        do {
            let pid = try await context.localKataGoAnalysis.recoverEngine()
            kataGoLifecycleState = await context.localKataGoAnalysis.lifecycleState()
            let pidText = pid.map { " (PID \($0))" } ?? ""
            context.showToast("已重启并恢复 KataGo 分析引擎\(pidText)")
            if context.localAnalysisEnabled {
                if play.isAutoAnalyzeEnabledForCurrentMode {
                    play.schedulePlayDualMoveAnalysis(forceCurrent: true)
                }
                if archive.isAutoAnalyzeEnabled {
                    archive.scheduleArchiveDualStepAnalysis(force: true)
                }
            }
            context.notify(.liveGame, .archive, .diagnostics, .settings)
        } catch {
            kataGoLifecycleState = await context.localKataGoAnalysis.lifecycleState()
            context.showToast("引擎恢复失败：\(error.localizedDescription)", isError: true)
            context.notify(.diagnostics, .settings)
        }
    }

    func stopLocalKataGoEngines() async {
        play.stopLocalTasks()
        archive.stopLocalTasks()
        await context.kataGoEngineHub.stopAll()
        await context.localKataGoGTP.stop()
        let refreshedCompiled = await Task.detached(priority: .utility) { () -> KataGoCompiledCacheStats in
            _ = KataGoManagedProcessRegistry.shared.purgeCompiledCoreMLCaches(includeANECache: false)
            return KataGoManagedProcessRegistry.shared.compiledCoreMLCacheStats()
        }.value
        kataGoCompiledCacheStats = refreshedCompiled
        context.showToast("已停止本地 KataGo 进程并释放内存（下次分析或对弈时自动唤醒）")
        context.notify(.liveGame, .archive, .diagnostics, .settings)
    }

    func clearLocalKataGoEvalCache() async {
        await context.localKataGoAnalysis.clearEvalCache()
        play.invalidateLocalResults()
        context.showToast("已清空本地 KataGo 搜索与评估缓存")
        context.notify(.liveGame, .diagnostics, .settings)
    }

    func loadRemoteKataGoBearerToken(account: String? = nil) -> String {
        let acct = account ?? context.localKataGoConfig.remoteConfig.bearerTokenKeychainAccount
        return KataGoRemoteSecretStore.loadBearerToken(account: acct) ?? ""
    }

    @discardableResult
    func saveRemoteKataGoBearerToken(_ token: String, account: String? = nil) -> Bool {
        let acct = account ?? context.localKataGoConfig.remoteConfig.bearerTokenKeychainAccount
        return KataGoRemoteSecretStore.saveBearerToken(token, account: acct)
    }

    func probeRemoteKataGo(
        remoteConfig: KataGoRemoteConfig,
        ephemeralBearerToken: String? = nil
    ) async -> KataGoRemoteProbeResult {
        guard !isProbingRemoteKataGo else {
            return KataGoRemoteProbeResult(success: false, latencyMilliseconds: 0, detail: "正在测试连通性，请稍候…")
        }
        isProbingRemoteKataGo = true
        context.notify(.settings, .diagnostics)
        defer {
            isProbingRemoteKataGo = false
            context.notify(.settings, .diagnostics)
        }

        let result: KataGoRemoteProbeResult
        switch remoteConfig.mode {
        case .webSocket:
            let tokenProvider: (@Sendable () -> String?)?
            if let token = ephemeralBearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) {
                let resolved: String? = token.isEmpty ? nil : token
                tokenProvider = { resolved }
            } else {
                tokenProvider = nil
            }
            result = await WebSocketKataGoTransport.probe(
                remoteConfig: remoteConfig,
                tokenProvider: tokenProvider
            )
        case .sshTunnel:
            result = await SSHTunnelKataGoTransport.probe(remoteConfig: remoteConfig)
        case .local:
            result = await KataGoEngineHub.probeRemote(remoteConfig)
        @unknown default:
            result = KataGoRemoteProbeResult(success: false, latencyMilliseconds: 0, detail: "未知的远程模式")
        }

        lastRemoteProbeResult = result
        context.showToast(result.summaryText, isError: !result.success)
        return result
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
        async let diskTask = LocalKataGoAnalysisCache.shared.stats()
        async let compiledTask = Task.detached(priority: .utility) {
            KataGoManagedProcessRegistry.shared.compiledCoreMLCacheStats()
        }.value
        let (stats, compiledStats) = await (diskTask, compiledTask)
        let changed = (stats != kataGoDiskCacheStats) || (compiledStats != kataGoCompiledCacheStats)
        kataGoDiskCacheStats = stats
        kataGoCompiledCacheStats = compiledStats
        if notifyObservers && changed {
            context.notify(.diagnostics, .settings)
        }
        return stats
    }

    func clearKataGoDiskCache() async {
        await LocalKataGoAnalysisCache.shared.clearAll()
        play.clearAllCachedRoomAnalyses()
        kataGoDiskCacheStats = await LocalKataGoAnalysisCache.shared.stats()
        context.showToast("已清空本地 KataGo 磁盘与房间分析缓存")
        context.notify(.liveGame, .diagnostics, .settings)
    }

    @discardableResult
    func clearKataGoCompiledCaches() async -> KataGoCompiledCacheStats {
        let (reclaimed, remaining) = await Task.detached(priority: .userInitiated) {
            let purged = KataGoManagedProcessRegistry.shared.purgeCompiledCoreMLCaches(includeANECache: true)
            let after = KataGoManagedProcessRegistry.shared.compiledCoreMLCacheStats()
            return (purged, after)
        }.value
        kataGoCompiledCacheStats = remaining
        let mb = Double(reclaimed.totalBytes) / (1024.0 * 1024.0)
        if reclaimed.totalCount > 0 {
            context.showToast(String(format: "已清理 CoreML/ANE 编译缓存（%d 项 · 释放 %.1f MB）", reclaimed.totalCount, mb))
        } else {
            context.showToast("当前没有残留的 CoreML/ANE 编译缓存")
        }
        context.notify(.diagnostics, .settings)
        return reclaimed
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
        context.savePreferences(context.savedCredentials)
        if enabled && context.localAnalysisEnabled {
            if play.isAutoAnalyzeEnabledForCurrentMode {
                play.schedulePlayDualMoveAnalysis(forceCurrent: true)
            }
            if archive.isAutoAnalyzeEnabled {
                archive.scheduleArchiveDualStepAnalysis()
            }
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
        openKataGoConfig()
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

    func setAutoAnalyzeScenes(_ scenes: AutoAnalyzeScenes) {
        let normalized = scenes.intersection(.all)
        guard context.autoAnalyzeScenes != normalized else { return }
        context.autoAnalyzeScenes = normalized
        context.savedCredentials.autoAnalyzeScenes = normalized
        context.savePreferences(context.savedCredentials)

        let playEnabled = play.isAutoAnalyzeEnabledForCurrentMode
        let archiveEnabled = archive.isAutoAnalyzeEnabled

        if playEnabled {
            play.schedulePlayDualMoveAnalysis()
        } else {
            play.cancelRemoteAnalysis()
            play.cancelLocalAnalysis()
        }

        if archiveEnabled {
            archive.scheduleArchiveDualStepAnalysis()
        } else {
            archive.cancelStepAnalysis()
        }

        if !playEnabled && !archiveEnabled {
            Task { await context.localKataGoAnalysis.terminateAllQueries() }
        }

        if normalized.isEmpty {
            context.showToast("已关闭所有场景的逐手自动分析（仍可手动点击分析）")
        } else {
            let activeSources = [
                context.localAnalysisEnabled ? "本地 KataGo" : nil,
                context.remoteAnalysisEnabled ? "远端云" : nil,
            ].compactMap { $0 }
            let sourceNote = activeSources.isEmpty ? " · 请至少勾选本地或远端引擎" : " · \(activeSources.joined(separator: " + "))"
            context.showToast("逐手自动分析：\(normalized.summaryTitle)\(sourceNote)")
        }
        context.notify(.liveGame, .archive, .settings)
    }

    func setAutoAnalyzeScene(_ scene: AutoAnalyzeScenes, enabled: Bool) {
        var updated = context.autoAnalyzeScenes
        if enabled {
            updated.insert(scene)
        } else {
            updated.remove(scene)
        }
        setAutoAnalyzeScenes(updated)
    }

    func toggleAutoAnalyzeScene(_ scene: AutoAnalyzeScenes) {
        setAutoAnalyzeScene(scene, enabled: !context.isAutoAnalyzeEnabled(for: scene))
    }

    func setAutoAnalyzeEveryMove(_ enabled: Bool) {
        setAutoAnalyzeScenes(enabled ? .all : .none)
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
            if play.isAutoAnalyzeEnabledForCurrentMode {
                play.schedulePlayDualMoveAnalysis()
            }
            if archive.isAutoAnalyzeEnabled {
                archive.scheduleArchiveDualStepAnalysis()
            }
            context.showToast("已开启本地 KataGo 逐手自动分析 (\(context.localKataGoConfig.autoStepMaxVisits) visits)")
        }
        context.savePreferences(context.savedCredentials)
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
            if play.playOverlayLayers.contains(.remoteTerritory) {
                play.playOverlayLayers.remove(.remoteTerritory)
                context.savedCredentials.playOverlayLayers = play.playOverlayLayers
            }
            context.showToast("已关闭远端云 AI 分析（仅使用本地 KataGo，不再发送云端形势请求）")
        } else {
            if play.isAutoAnalyzeEnabledForCurrentMode {
                play.schedulePlayDualMoveAnalysis()
            }
            if archive.isAutoAnalyzeEnabled {
                archive.scheduleArchiveDualStepAnalysis()
            }
            context.showToast("已开启远端云 AI 局势分析")
        }
        context.savePreferences(context.savedCredentials)
        context.notify(.liveGame, .archive, .settings)
    }

    func toggleRemoteAnalysisEnabled() {
        setRemoteAnalysisEnabled(!context.remoteAnalysisEnabled)
    }
}
