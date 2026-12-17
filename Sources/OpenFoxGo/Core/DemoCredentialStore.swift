import Foundation
import YehuGoKit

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
    var autoAnalyzeEveryMove: Bool = true
    var playOverlaySourceRaw: Int = 0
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

    // Software Update Preferences
    var autoCheckUpdatesOnLaunch: Bool = true
    var skippedUpdateVersion: String = ""
    var lastUpdateCheckTimestamp: Double = 0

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
        autoAnalyzeEveryMove = try c.decodeIfPresent(Bool.self, forKey: .autoAnalyzeEveryMove) ?? true
        playOverlaySourceRaw = try c.decodeIfPresent(Int.self, forKey: .playOverlaySourceRaw) ?? 0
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
        autoCheckUpdatesOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdatesOnLaunch) ?? true
        skippedUpdateVersion = try c.decodeIfPresent(String.self, forKey: .skippedUpdateVersion) ?? ""
        lastUpdateCheckTimestamp = try c.decodeIfPresent(Double.self, forKey: .lastUpdateCheckTimestamp) ?? 0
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
