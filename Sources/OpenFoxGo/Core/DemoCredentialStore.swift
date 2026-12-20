import Foundation
import YehuGoKit

/// Multi-select workspace/mode scopes for automatic step-by-step AI analysis.
struct AutoAnalyzeScenes: OptionSet, Codable, Equatable, Sendable {
    let rawValue: Int

    /// 对弈（包含在线实时对弈与本地摆棋 / 本地 AI 切磋）
    static let play = AutoAnalyzeScenes(rawValue: 1 << 0)
    /// 观战（在线直播观战）
    static let spectate = AutoAnalyzeScenes(rawValue: 1 << 1)
    /// 打谱（棋谱复盘与分支试下）
    static let archive = AutoAnalyzeScenes(rawValue: 1 << 2)

    static let all: AutoAnalyzeScenes = [.play, .spectate, .archive]
    static let none: AutoAnalyzeScenes = []

    static let orderedOptions: [(scene: AutoAnalyzeScenes, title: String)] = [
        (.play, "对弈"),
        (.spectate, "观战"),
        (.archive, "打谱"),
    ]

    var summaryTitle: String {
        let names = Self.orderedOptions.compactMap { contains($0.scene) ? $0.title : nil }
        return names.isEmpty ? "已全部关闭" : names.joined(separator: "、")
    }

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(Int.self)
        self.rawValue = raw & Self.all.rawValue
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue & Self.all.rawValue)
    }
}

/// Multi-select board overlay layers for AI candidate moves and territory visualization.
struct PlayOverlayLayers: OptionSet, Codable, Equatable, Sendable {
    let rawValue: Int

    /// 本地 KataGo 候选推荐选点
    static let localCandidates = PlayOverlayLayers(rawValue: 1 << 0)
    /// 本地 KataGo 领地归属色块
    static let localTerritory = PlayOverlayLayers(rawValue: 1 << 1)
    /// 远端野狐云局势领地色块
    static let remoteTerritory = PlayOverlayLayers(rawValue: 1 << 2)

    static let all: PlayOverlayLayers = [.localCandidates, .localTerritory, .remoteTerritory]
    static let defaultLayers: PlayOverlayLayers = [.localCandidates, .localTerritory]
    static let none: PlayOverlayLayers = []

    static let orderedOptions: [(layer: PlayOverlayLayers, title: String)] = [
        (.localCandidates, "推荐选点"),
        (.localTerritory, "本地领地"),
        (.remoteTerritory, "远端云领地"),
    ]

    var summaryTitle: String {
        let names = Self.orderedOptions.compactMap { contains($0.layer) ? $0.title : nil }
        return names.isEmpty ? "已隐藏" : names.joined(separator: "、")
    }

    static func fromLegacySourceRaw(_ raw: Int) -> PlayOverlayLayers {
        switch raw {
        case 0: return [.localCandidates, .localTerritory]
        case 1: return [.localTerritory]
        case 2: return [.remoteTerritory]
        case 3: return .none
        default: return .defaultLayers
        }
    }

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(Int.self)
        self.rawValue = raw & Self.all.rawValue
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue & Self.all.rawValue)
    }
}

/// Stone color choice when sending or counter-proposing a custom game invitation.
enum InviteColorPreference: Int, Codable, CaseIterable, Equatable, Sendable {
    /// 猜先（由服务器自动抽签决定黑白）
    case guess = 0
    /// 我执黑先行
    case iPlayBlack = 1
    /// 我执白后行
    case iPlayWhite = 2

    var displayName: String {
        switch self {
        case .guess: return "猜先"
        case .iPlayBlack: return "我执黑"
        case .iPlayWhite: return "我执白"
        }
    }
}

/// Persisted last-used rule preset for friend / lobby player invitations.
struct SavedInviteRulePreset: Codable, Equatable, Sendable {
    /// `1` = 段位升降级 (`E_PlayingType_Dan`), `2` = 友谊赛 (`E_PlayingType_Leisure`).
    var playingType: Int32 = 2
    /// `19`, `13`, or `9`.
    var boardSize: Int32 = 19
    /// `1` = 中国规则 (`E_ChineseRule`), `2` = 日韩规则 (`E_JanpaneseRule`).
    var chessRule: Int32 = 1
    /// `0` = 分先, `1` = 让先（不贴目）, `2...9` = 让 2~9 子.
    var handicap: Int32 = 0
    var colorPreference: InviteColorPreference = .guess
    /// Main time in minutes (`JuShiConst`: 1, 5, 10, 15, 20, 30, 40, 60, 90).
    var mainMinutes: Int32 = 10
    /// Byoyomi period length in seconds (`DuMiaoConst`: 15, 20, 30, 40, 60).
    var byoyomiSeconds: Int32 = 30
    /// Number of byoyomi periods (`DuMiaoNumConst`: 1, 3, 5, 10).
    var byoyomiPeriods: Int32 = 3
    var allowRetract: Bool = true
    var allowJudgeSituation: Bool = true
    var allowDraw: Bool = true

    static let allowedBoardSizes: [Int32] = [19, 13, 9]
    static let allowedMainMinutes: [Int32] = [1, 5, 10, 15, 20, 30, 40, 60, 90]
    static let allowedByoyomiSeconds: [Int32] = [15, 20, 30, 40, 60]
    static let allowedByoyomiPeriods: [Int32] = [1, 3, 5, 10]

    /// Standard FoxWQ komi representation (`375` = 中国3¾子/7.5目, `650` = 日韩6.5目, `0` = 让先/让子).
    var resolvedKomi: Int32 {
        if handicap >= 1 { return 0 }
        return chessRule == 2 ? 650 : 375
    }

    var komiDescription: String {
        if handicap >= 1 { return "不贴目" }
        return chessRule == 2 ? "黑贴 6.5 目" : "黑贴 3¾ 子（7.5 目）"
    }

    func toProtoGameRule(myUID: Int64, targetUID: Int64) -> ProtoGameRule {
        let clampedSize = Self.allowedBoardSizes.contains(boardSize) ? boardSize : 19
        let clampedHandicap = max(0, min(9, handicap))
        let resolvedPlayingType: Int32 = (playingType == 1) ? 1 : 2
        let resolvedChessRule: Int32 = (chessRule == 2) ? 2 : 1
        let resolvedMainMinutes = max(1, min(90, mainMinutes))
        let resolvedByoSec = max(15, min(60, byoyomiSeconds))
        let resolvedByoNum = max(1, min(10, byoyomiPeriods))

        let blackUID: Int64
        let whiteUID: Int64
        switch colorPreference {
        case .guess:
            blackUID = 0
            whiteUID = 0
        case .iPlayBlack:
            blackUID = myUID
            whiteUID = targetUID
        case .iPlayWhite:
            blackUID = targetUID
            whiteUID = myUID
        }

        let komi: Int32 = (clampedHandicap >= 1) ? 0 : (resolvedChessRule == 2 ? 650 : 375)
        return ProtoGameRule(
            boardSize: clampedSize,
            playingType: resolvedPlayingType,
            handicap: clampedHandicap,
            komi: komi,
            blackUID: blackUID,
            jushiTime: resolvedMainMinutes * 60,
            dumiaoTime: resolvedByoSec,
            dumiaoNum: resolvedByoNum,
            whiteUID: whiteUID,
            chessRule: resolvedChessRule,
            allowRetract: allowRetract,
            allowJudgeSituation: allowJudgeSituation,
            allowDraw: allowDraw,
            additionalRule: 0,
            allowGameResearch: false
        )
    }

    static func fromProtoGameRule(_ rule: ProtoGameRule, myUID: Int64) -> SavedInviteRulePreset {
        var preset = SavedInviteRulePreset()
        preset.playingType = (rule.playingType == 1) ? 1 : 2
        preset.boardSize = allowedBoardSizes.contains(rule.boardSize) ? rule.boardSize : 19
        preset.chessRule = (rule.chessRule == 2) ? 2 : 1
        preset.handicap = max(0, min(9, rule.handicap))
        if rule.blackUID == 0 && rule.whiteUID == 0 {
            preset.colorPreference = .guess
        } else if myUID > 0 && rule.blackUID == myUID {
            preset.colorPreference = .iPlayBlack
        } else if myUID > 0 && rule.whiteUID == myUID {
            preset.colorPreference = .iPlayWhite
        } else {
            preset.colorPreference = .guess
        }
        let mins = max(1, rule.jushiTime / 60)
        preset.mainMinutes = allowedMainMinutes.min(by: { abs($0 - mins) < abs($1 - mins) }) ?? 10
        preset.byoyomiSeconds = allowedByoyomiSeconds.min(by: { abs($0 - rule.dumiaoTime) < abs($1 - rule.dumiaoTime) }) ?? 30
        preset.byoyomiPeriods = allowedByoyomiPeriods.min(by: { abs($0 - rule.dumiaoNum) < abs($1 - rule.dumiaoNum) }) ?? 3
        preset.allowRetract = rule.allowRetract ?? true
        preset.allowJudgeSituation = rule.allowJudgeSituation ?? true
        preset.allowDraw = rule.allowDraw ?? true
        return preset
    }
}

/// Locally tracked entry for a player added to the FoxWQ blacklist (`20047:2010`/`2011`).
struct BlockedUserRecord: Codable, Equatable, Identifiable, Sendable {
    var id: Int64 { uid }
    let uid: Int64
    var nickname: String
    var blockedAt: Date

    init(uid: Int64, nickname: String = "", blockedAt: Date = Date()) {
        self.uid = uid
        self.nickname = nickname
        self.blockedAt = blockedAt
    }
}

/// Persists Demo login inputs, account metadata, local KataGo config, and desktop board preferences
/// locally with owner-only (`0600`) file permissions.
struct SavedDemoCredentials: Codable, Equatable {
    var rememberCredentials: Bool = true
    var autoLoginOnLaunch: Bool = false
    var loginAccount: String = ""
    var loginPassword: String = ""
    var smsAreaCode: String = "86"
    var smsPhone: String = ""
    var email: String = ""
    var savedAccounts: [SavedAccount] = []
    var lastUID: String = ""
    /// Legacy single-account installations only. New session tokens go to Keychain.
    var lastToken: String = ""
    var lastNickname: String = ""
    /// Stable per-installation random device UUID (never cleared by credential scrubbing).
    var deviceID: String = ""

    // Local KataGo & Desktop UI Preferences
    var localKataGoConfig: LocalKataGoConfig? = nil
    var appAppearanceRaw: String = "system"
    var boardThemeRaw: String = "kaya"
    var coordinateStyleRaw: String = "standard"
    var showMoveNumbers: Bool = false
    var requireMoveConfirm: Bool = false
    var activePlayHoverPVModeRaw: String = "optionKey"
    var defaultSandboxBoardSize: Int = 19
    var autoPlayIntervalSeconds: Double = 1.0
    var autoReconnectEnabled: Bool = true
    var localAnalysisEnabled: Bool = true
    var remoteAnalysisEnabled: Bool = true
    var autoAnalyzeScenes: AutoAnalyzeScenes = .all
    var autoAnalyzeEveryMove: Bool {
        get { !autoAnalyzeScenes.isEmpty }
        set { autoAnalyzeScenes = newValue ? .all : .none }
    }
    var playOverlayLayers: PlayOverlayLayers = .defaultLayers
    var showPolicyHeatmap: Bool = false
    var showOwnershipStdev: Bool = false
    var showDeadStoneMarkers: Bool = true
    var diskAnalysisCacheEnabled: Bool = true

    // Audio Preferences (soundMuted is optional so first upgrade inherits legacy UserDefaults value)
    var soundMuted: Bool? = nil
    var soundVolume: Float = 0.72
    var stoneSoundEnabled: Bool = true
    var gameStartSoundEnabled: Bool = true
    var turnChimeEnabled: Bool = true
    var byoyomiTickEnabled: Bool = true
    var voiceCountdownEnabled: Bool = false

    // Gameplay Automation & Desktop Alerts
    var autoSaveFinishedGames: Bool = true
    var autoQueueFinishedGameReview: Bool = false
    var autoRejoinOnReconnect: Bool = true
    var desktopNotificationsEnabled: Bool = true

    // Local Blacklist Mirror (synced with server 20047:2010/2011)
    var blockedUsers: [BlockedUserRecord] = []

    // Software Update Preferences
    var autoCheckUpdatesOnLaunch: Bool = true
    var skippedUpdateVersion: String = ""
    var lastUpdateCheckTimestamp: Double = 0

    // Friend / Lobby Player Invite Preset
    var savedInviteRulePreset: SavedInviteRulePreset? = nil

    private enum LegacyCodingKeys: String, CodingKey {
        case autoAnalyzeEveryMove
        case playOverlaySourceRaw
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rememberCredentials = try c.decodeIfPresent(Bool.self, forKey: .rememberCredentials) ?? true
        autoLoginOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoLoginOnLaunch) ?? false
        loginAccount = try c.decodeIfPresent(String.self, forKey: .loginAccount) ?? ""
        loginPassword = try c.decodeIfPresent(String.self, forKey: .loginPassword) ?? ""
        smsAreaCode = try c.decodeIfPresent(String.self, forKey: .smsAreaCode) ?? "86"
        smsPhone = try c.decodeIfPresent(String.self, forKey: .smsPhone) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        savedAccounts = try c.decodeIfPresent([SavedAccount].self, forKey: .savedAccounts) ?? []
        lastUID = try c.decodeIfPresent(String.self, forKey: .lastUID) ?? ""
        lastToken = try c.decodeIfPresent(String.self, forKey: .lastToken) ?? ""
        lastNickname = try c.decodeIfPresent(String.self, forKey: .lastNickname) ?? ""
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
        localKataGoConfig = try c.decodeIfPresent(LocalKataGoConfig.self, forKey: .localKataGoConfig)
        appAppearanceRaw = try c.decodeIfPresent(String.self, forKey: .appAppearanceRaw) ?? "system"
        boardThemeRaw = try c.decodeIfPresent(String.self, forKey: .boardThemeRaw) ?? "kaya"
        coordinateStyleRaw = try c.decodeIfPresent(String.self, forKey: .coordinateStyleRaw) ?? "standard"
        showMoveNumbers = try c.decodeIfPresent(Bool.self, forKey: .showMoveNumbers) ?? false
        requireMoveConfirm = try c.decodeIfPresent(Bool.self, forKey: .requireMoveConfirm) ?? false
        activePlayHoverPVModeRaw = try c.decodeIfPresent(String.self, forKey: .activePlayHoverPVModeRaw) ?? "optionKey"
        let decodedSize = try c.decodeIfPresent(Int.self, forKey: .defaultSandboxBoardSize) ?? 19
        defaultSandboxBoardSize = [9, 13, 19].contains(decodedSize) ? decodedSize : 19
        let decodedSpeed = try c.decodeIfPresent(Double.self, forKey: .autoPlayIntervalSeconds) ?? 1.0
        autoPlayIntervalSeconds = max(0.25, min(5.0, decodedSpeed))
        autoReconnectEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoReconnectEnabled) ?? true
        localAnalysisEnabled = try c.decodeIfPresent(Bool.self, forKey: .localAnalysisEnabled) ?? true
        remoteAnalysisEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteAnalysisEnabled) ?? true
        if let decodedScenes = try c.decodeIfPresent(AutoAnalyzeScenes.self, forKey: .autoAnalyzeScenes) {
            autoAnalyzeScenes = decodedScenes.intersection(.all)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let legacyAuto = try legacy.decodeIfPresent(Bool.self, forKey: .autoAnalyzeEveryMove) ?? true
            autoAnalyzeScenes = legacyAuto ? .all : .none
        }
        if let decodedLayers = try c.decodeIfPresent(PlayOverlayLayers.self, forKey: .playOverlayLayers) {
            playOverlayLayers = decodedLayers.intersection(.all)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let legacySource = try legacy.decodeIfPresent(Int.self, forKey: .playOverlaySourceRaw) ?? 0
            playOverlayLayers = PlayOverlayLayers.fromLegacySourceRaw(legacySource)
        }
        showPolicyHeatmap = try c.decodeIfPresent(Bool.self, forKey: .showPolicyHeatmap) ?? false
        showOwnershipStdev = try c.decodeIfPresent(Bool.self, forKey: .showOwnershipStdev) ?? false
        showDeadStoneMarkers = try c.decodeIfPresent(Bool.self, forKey: .showDeadStoneMarkers) ?? true
        diskAnalysisCacheEnabled = try c.decodeIfPresent(Bool.self, forKey: .diskAnalysisCacheEnabled) ?? true
        soundMuted = try c.decodeIfPresent(Bool.self, forKey: .soundMuted)
        soundVolume = max(0.0, min(1.0, try c.decodeIfPresent(Float.self, forKey: .soundVolume) ?? 0.72))
        stoneSoundEnabled = try c.decodeIfPresent(Bool.self, forKey: .stoneSoundEnabled) ?? true
        gameStartSoundEnabled = try c.decodeIfPresent(Bool.self, forKey: .gameStartSoundEnabled) ?? true
        turnChimeEnabled = try c.decodeIfPresent(Bool.self, forKey: .turnChimeEnabled) ?? true
        byoyomiTickEnabled = try c.decodeIfPresent(Bool.self, forKey: .byoyomiTickEnabled) ?? true
        voiceCountdownEnabled = try c.decodeIfPresent(Bool.self, forKey: .voiceCountdownEnabled) ?? false
        autoSaveFinishedGames = try c.decodeIfPresent(Bool.self, forKey: .autoSaveFinishedGames) ?? true
        autoQueueFinishedGameReview = try c.decodeIfPresent(Bool.self, forKey: .autoQueueFinishedGameReview) ?? false
        autoRejoinOnReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoRejoinOnReconnect) ?? true
        desktopNotificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .desktopNotificationsEnabled) ?? true
        blockedUsers = try c.decodeIfPresent([BlockedUserRecord].self, forKey: .blockedUsers) ?? []
        autoCheckUpdatesOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdatesOnLaunch) ?? true
        skippedUpdateVersion = try c.decodeIfPresent(String.self, forKey: .skippedUpdateVersion) ?? ""
        lastUpdateCheckTimestamp = try c.decodeIfPresent(Double.self, forKey: .lastUpdateCheckTimestamp) ?? 0
        savedInviteRulePreset = try c.decodeIfPresent(SavedInviteRulePreset.self, forKey: .savedInviteRulePreset)
    }

    mutating func scrubLoginCredentials() {
        autoLoginOnLaunch = false
        loginAccount = ""
        loginPassword = ""
        smsPhone = ""
        email = ""
        savedAccounts = []
        lastUID = ""
        lastToken = ""
        lastNickname = ""
    }

    var hasSavedLoginCredentials: Bool {
        !savedAccounts.isEmpty || !loginAccount.isEmpty || !loginPassword.isEmpty || !smsPhone.isEmpty || !email.isEmpty || !lastUID.isEmpty || !lastToken.isEmpty
    }
}

enum DemoCredentialStore {
    static var storageFileURL: URL { fileURL }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("OpenFoxGo", isDirectory: true)
            .appendingPathComponent("credentials.json")
    }

    private static let placeholderZeroUUID = "00000000-0000-0000-0000-000000000000"

    static func isValidDeviceID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != placeholderZeroUUID
    }

    /// Ensures `creds.deviceID` holds a stable non-zero random UUID, generating and persisting one on first run.
    static func ensureDeviceID(in creds: inout SavedDemoCredentials) -> String {
        let existing = creds.deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidDeviceID(existing) {
            if creds.deviceID != existing {
                creds.deviceID = existing
                save(creds)
            }
            return existing
        }
        let generated = UUID().uuidString
        creds.deviceID = generated
        save(creds)
        return generated
    }

    static func load() -> SavedDemoCredentials {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(SavedDemoCredentials.self, from: data) else {
            return SavedDemoCredentials()
        }
        return decoded
    }

    static func save(_ creds: SavedDemoCredentials) {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(creds)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Silently ignore local persistence failure so login flow is never interrupted.
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
