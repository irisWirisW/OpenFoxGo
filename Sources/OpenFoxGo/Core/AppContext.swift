import AppKit
import Combine
import Foundation
import YehuGoKit
/// Granular change domains so AppKit view controllers refresh only what changed.
enum StoreDomain: Hashable {
    case auth
    case liveGame
    case rooms
    case chat
    case archive
    case community
    case accountInbox
    case diagnostics
    case settings
    case updates
    case toast
}

@MainActor
final class AppContext {
    let sdk: YehuGoSDK
    let didChange = PassthroughSubject<StoreDomain, Never>()

    // MARK: - Transient Toast Banner
    var toastMessage: String = ""
    var toastIsError: Bool = false

    // MARK: - Auth & Session
    var savedCredentials: SavedDemoCredentials
    private let accountTokens: any SavedAccountTokenStore
    let savePreferences: (SavedDemoCredentials) -> Void
    var savedAccounts: [SavedAccount] {
        savedCredentials.rememberCredentials ? savedCredentials.savedAccounts : []
    }
    var currentLogin: LoginResponse?
    var fgwStatus: FGWSessionStatus?
    var isConnectedFGW: Bool { fgwStatus != nil }
    var isLoggingIn: Bool = false
    var authFeedback: String = ""

    var pendingMultiAccounts: [MultiAccountInfo] = []
    var pendingMultiAccountLogin: LoginResponse?
    var qrCodeURL: String?

    var myUID: Int64 { fgwStatus?.uid ?? currentLogin?.uid ?? 0 }
    var myGrade: Int32 { Int32(myUserPanel?.grade ?? 0) }
    var refreshedTokenOverride: String?
    var myToken: String { refreshedTokenOverride ?? currentLogin?.resolvedSessionToken ?? savedToken(for: myUID) ?? "" }
    var myNickname: String {
        if let panel = myUserPanel, !panel.username.isEmpty { return panel.username }
        if let nick = currentLogin?.username, !nick.isEmpty { return nick }
        if let account = savedAccounts.first(where: { $0.uid == myUID }), !account.nickname.isEmpty {
            return account.nickname
        }
        return myUID > 0 ? "棋友 \(myUID)" : "未登录"
    }

    // Real-time Per-Move Dual-Engine Positional Analysis (远端 + 本地逐手实测分析)
    var autoAnalyzeScenes: AutoAnalyzeScenes = .all
    var autoAnalyzeEveryMove: Bool {
        get { !autoAnalyzeScenes.isEmpty }
        set { autoAnalyzeScenes = newValue ? .all : .none }
    }
    var localAnalysisEnabled: Bool = true
    var remoteAnalysisEnabled: Bool = true

    func isAutoAnalyzeEnabled(for scene: AutoAnalyzeScenes) -> Bool {
        !autoAnalyzeScenes.intersection(scene).isEmpty
    }

    func isAutoAnalyzeEnabled(forPlayMode mode: PlayStageMode) -> Bool {
        switch mode {
        case .sandbox, .livePlaying:
            return autoAnalyzeScenes.contains(.play)
        case .spectating:
            return autoAnalyzeScenes.contains(.spectate)
        }
    }
    // Advanced Local KataGo Visualizations, Pondering, Regional Analysis & Final Scoring
    var showPolicyHeatmap: Bool = false
    var showOwnershipStdev: Bool = false
    var showDeadStoneMarkers: Bool = true
    var diskAnalysisCacheEnabled: Bool = true
    var requireMoveConfirm: Bool = false
    var onRequestSwitchWorkspace: ((AppWorkspace) -> Void)?
    var onOpenDiagnosticsTab: ((Int) -> Void)?
    var onOpenSettingsTab: ((Int) -> Void)?
    var onOpenModelManager: (() -> Void)?
    var onOpenKataGoConfig: (() -> Void)?

    // Local KataGo Engines (Analysis JSON + Dual-Engine Hub + GTP)
    var localKataGoConfig: LocalKataGoConfig
    let localKataGoAnalysis: LocalKataGoAnalysisEngine
    let kataGoEngineHub: KataGoEngineHub
    let localKataGoGTP: LocalKataGoGTPEngine
    var autoReconnectEnabled: Bool = true
    var autoSaveFinishedGames: Bool = true
    var autoQueueFinishedGameReview: Bool = false
    var autoRejoinOnReconnect: Bool = true
    var desktopNotificationsEnabled: Bool = true
    var onAutoQueueFinishedGame: ((SGFGame, String) -> Void)?
    var onRefreshDockBadge: (() -> Void)?
    var myUserPanel: UserInfoPanelResponse?
    var myVipInfo: VipInfoResponse?
    var recentPushLog: [String] = []

    let sound: GoSoundEngine?
    let notifications: any DesktopNotificationDelivering

    init(
        sdk: YehuGoSDK,
        preferences loaded: SavedDemoCredentials,
        sound: GoSoundEngine?,
        notifications: any DesktopNotificationDelivering = DesktopNotificationService.shared,
        accountTokens: any SavedAccountTokenStore = KeychainAccountTokens(),
        savePreferences: @escaping (SavedDemoCredentials) -> Void = DemoCredentialStore.save
    ) {
        self.sdk = sdk
        self.sound = sound
        self.notifications = notifications
        self.accountTokens = accountTokens
        self.savePreferences = savePreferences
        self.savedCredentials = loaded
        self.requireMoveConfirm = loaded.requireMoveConfirm
        self.autoReconnectEnabled = loaded.autoReconnectEnabled
        self.autoSaveFinishedGames = loaded.autoSaveFinishedGames
        self.autoQueueFinishedGameReview = loaded.autoQueueFinishedGameReview
        self.autoRejoinOnReconnect = loaded.autoRejoinOnReconnect
        self.desktopNotificationsEnabled = loaded.desktopNotificationsEnabled
        if let svc = notifications as? DesktopNotificationService {
            svc.isEnabled = loaded.desktopNotificationsEnabled
        }
        self.localAnalysisEnabled = loaded.localAnalysisEnabled
        self.remoteAnalysisEnabled = loaded.remoteAnalysisEnabled
        self.autoAnalyzeScenes = loaded.autoAnalyzeScenes
        self.showPolicyHeatmap = loaded.showPolicyHeatmap
        self.showOwnershipStdev = loaded.showOwnershipStdev
        self.showDeadStoneMarkers = loaded.showDeadStoneMarkers
        self.diskAnalysisCacheEnabled = loaded.diskAnalysisCacheEnabled
        let initialKataGo = loaded.localKataGoConfig ?? LocalKataGoConfig()
        self.localKataGoConfig = initialKataGo
        let initialTransport = KataGoEngineHub.makeTransport(for: initialKataGo.remoteConfig)
        let primaryAnalysis = LocalKataGoAnalysisEngine(config: initialKataGo, transport: initialTransport)
        self.localKataGoAnalysis = primaryAnalysis
        self.kataGoEngineHub = KataGoEngineHub(primaryEngine: primaryAnalysis, config: initialKataGo)
        self.localKataGoGTP = LocalKataGoGTPEngine(config: initialKataGo)
        if loaded.rememberCredentials {
            var seen = Set<Int64>()
            var accounts = loaded.savedAccounts
            if let uid = Int64(loaded.lastUID), uid > 0, !loaded.lastToken.isEmpty {
                accounts.insert(SavedAccount(uid: uid, nickname: loaded.lastNickname), at: 0)
            }
            savedCredentials.savedAccounts = accounts.filter { $0.uid > 0 && seen.insert($0.uid).inserted }
        } else {
            savedCredentials.scrubLoginCredentials()
        }
    }

    func notify(_ domains: StoreDomain...) {
        for d in domains {
            didChange.send(d)
        }
    }

    func showToast(_ message: String, isError: Bool = false) {
        toastMessage = message
        toastIsError = isError
        notify(.toast)
    }

    func appendLog(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let entry = "[\(formatter.string(from: Date()))] \(line)"
        recentPushLog.insert(entry, at: 0)
        if recentPushLog.count > 120 { recentPushLog.removeLast() }
        notify(.diagnostics)
    }

    func savedToken(for uid: Int64) -> String? {
        guard uid > 0, savedAccounts.contains(where: { $0.uid == uid }) else { return nil }
        if uid == Int64(savedCredentials.lastUID), !savedCredentials.lastToken.isEmpty {
            return savedCredentials.lastToken
        }
        return try? accountTokens.token(for: uid)
    }

    @discardableResult
    func rememberAccount(uid: Int64, nickname: String, token: String) -> Bool {
        guard savedCredentials.rememberCredentials, uid > 0, !token.isEmpty else { return false }
        do {
            // Preserve the legacy login before another account takes its place.
            if let previous = Int64(savedCredentials.lastUID), previous > 0, previous != uid,
               !savedCredentials.lastToken.isEmpty {
                try accountTokens.save(savedCredentials.lastToken, for: previous)
            }
            try accountTokens.save(token, for: uid)
        } catch {
            showToast("无法将账号保存到钥匙串，本次登录仍可使用", isError: true)
            return false
        }
        let previousName = savedAccounts.first { $0.uid == uid }?.nickname ?? ""
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = SavedAccount(uid: uid, nickname: name.isEmpty ? previousName : name)
        savedCredentials.savedAccounts.removeAll { $0.uid == uid }
        savedCredentials.savedAccounts.insert(account, at: 0)
        savedCredentials.lastUID = String(uid)
        savedCredentials.lastNickname = account.nickname
        savedCredentials.lastToken = ""
        savedCredentials.loginPassword = ""
        savedCredentials.loginAccount = ""
        savedCredentials.smsPhone = ""
        savedCredentials.email = ""
        savePreferences(savedCredentials)
        notify(.auth, .settings)
        return true
    }

    func forgetAccount(uid: Int64) {
        guard savedAccounts.contains(where: { $0.uid == uid }) else { return }
        do {
            try accountTokens.remove(for: uid)
        } catch {
            showToast("无法从钥匙串移除该账号，请稍后重试", isError: true)
            return
        }
        savedCredentials.savedAccounts.removeAll { $0.uid == uid }
        if uid == Int64(savedCredentials.lastUID) {
            let next = savedCredentials.savedAccounts.first
            savedCredentials.lastUID = next.map { String($0.uid) } ?? ""
            savedCredentials.lastNickname = next?.nickname ?? ""
            savedCredentials.lastToken = ""
            savedCredentials.autoLoginOnLaunch = false
        }
        // Legacy form fields have no UID, so they cannot safely be attributed to another account.
        savedCredentials.loginAccount = ""
        savedCredentials.loginPassword = ""
        savedCredentials.smsPhone = ""
        savedCredentials.email = ""
        savePreferences(savedCredentials)
        notify(.auth, .settings)
    }

    @discardableResult
    func clearSavedLoginCredentials() -> Bool {
        savedCredentials.scrubLoginCredentials()
        savePreferences(savedCredentials)
        defer { notify(.auth, .settings) }
        do {
            try accountTokens.removeAll()
            return true
        } catch {
            showToast("已清除本地账号记录，但钥匙串清理失败，请稍后重试", isError: true)
            return false
        }
    }

    func saveCredentialsPreferences(
        remember: Bool,
        autoLogin: Bool,
        account: String? = nil,
        password: String? = nil,
        smsArea: String? = nil,
        smsPhone: String? = nil,
        email: String? = nil
    ) {
        savedCredentials.rememberCredentials = remember
        guard remember else {
            clearSavedLoginCredentials()
            return
        }
        savedCredentials.autoLoginOnLaunch = autoLogin
        if let account { savedCredentials.loginAccount = account }
        if let password { savedCredentials.loginPassword = password }
        if let smsArea { savedCredentials.smsAreaCode = smsArea }
        if let smsPhone { savedCredentials.smsPhone = smsPhone }
        if let email { savedCredentials.email = email }
        savePreferences(savedCredentials)
        notify(.auth, .settings)
    }

    func makeRegionFilters(
        rect: AnalysisRegionRect?,
        player: GoStoneColor,
        boardSize: Int
    ) -> [KataGoMoveFilter] {
        guard let rect else { return [] }
        return [
            KataGoMoveFilter.rectRegion(
                player: player,
                minX: rect.minX,
                maxX: rect.maxX,
                minY: rect.minY,
                maxY: rect.maxY,
                boardSize: boardSize,
                untilDepth: 1
            )
        ]
    }
}
