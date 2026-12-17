import Foundation
import Testing
import YehuGoKit
@testable import OpenFoxGoDesktop

@MainActor
final class InMemoryAccountTokens: SavedAccountTokenStore {
    var values: [Int64: String] = [:]
    var failWrites = false

    func token(for uid: Int64) -> String? { values[uid] }
    func save(_ token: String, for uid: Int64) throws {
        if failWrites { throw CocoaError(.fileWriteNoPermission) }
        values[uid] = token
    }
    func remove(for uid: Int64) { values[uid] = nil }
    func removeAll() { values.removeAll() }
}

@MainActor
struct SavedAccountsTests {
    private let tokens = InMemoryAccountTokens()

    private func makeContext(_ preferences: SavedDemoCredentials = SavedDemoCredentials()) -> AppContext {
        AppContext(sdk: YehuGoSDK(), preferences: preferences, sound: nil, accountTokens: tokens, savePreferences: { _ in })
    }

    private func connectedApp() -> AppStore {
        let context = makeContext()
        context.fgwStatus = FGWSessionStatus(
            host: "offline", port: 0, uid: 11, fgwHandle: 0, fgwServerID: 0,
            clientSessionID: 0, lastHeartbeatLatencyMs: nil
        )
        context.rememberAccount(uid: 11, nickname: "First", token: "fake")
        context.rememberAccount(uid: 22, nickname: "Second", token: "fake")
        tokens.values[22] = nil
        return AppStore(context: context)
    }

    @Test("An unavailable saved login prompts for verification without disconnecting")
    func missingSavedLogin() async {
        let app = connectedApp()
        await app.switchAccount(to: 22)
        #expect(app.context.myUID == 11)
        #expect(app.context.myNickname == "First")
        #expect(app.context.authFeedback.contains("重新登录"))
        #expect(app.loginRevision == 0)
    }

    @Test("Selecting the current account or a second click during login is a no-op")
    func repeatedSwitch() async {
        let app = connectedApp()
        tokens.values[11] = nil
        await app.switchAccount(to: 11)
        app.context.isLoggingIn = true
        await app.switchAccount(to: 22)
        #expect(app.context.authFeedback.isEmpty)
        #expect(app.context.myUID == 11)
        #expect(app.context.isLoggingIn)
    }

    @Test("A match or an active game prevents changing accounts")
    func busyWithGame() async {
        let app = connectedApp()
        app.play.isAutoMatching = true
        #expect(app.accountSwitchBlocked)
        app.play.isAutoMatching = false
        app.play.playMode = .livePlaying
        await app.switchAccount(to: 22)
        #expect(app.context.authFeedback.contains("对局"))
        #expect(app.context.myUID == 11)
        app.play.playMode = .sandbox
        #expect(!app.accountSwitchBlocked)
    }

    @Test("Recent accounts are unique by UID and renewed tokens stay out of preferences")
    func recentAccounts() throws {
        var saved = SavedDemoCredentials()
        let context = AppContext(
            sdk: YehuGoSDK(), preferences: saved, sound: nil,
            accountTokens: tokens, savePreferences: { saved = $0 }
        )
        context.rememberAccount(uid: 11, nickname: "First", token: "fake-original")
        context.rememberAccount(uid: 22, nickname: "Second", token: "fake-second")
        context.rememberAccount(uid: 11, nickname: "", token: "fake-renewed")
        #expect(saved.savedAccounts == [
            SavedAccount(uid: 11, nickname: "First"), SavedAccount(uid: 22, nickname: "Second")
        ])
        #expect(saved.lastUID == "11")
        #expect(saved.lastNickname == "First")
        let encoded = try JSONEncoder().encode(saved)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("fake-"))
        let restored = makeContext(try JSONDecoder().decode(SavedDemoCredentials.self, from: encoded))
        #expect(restored.savedToken(for: 11) == "fake-renewed")
        #expect(restored.savedToken(for: 22) == "fake-second")
        #expect(restored.savedToken(for: 33) == nil)
    }

    @Test("A temporary login keeps saved accounts and their startup selection")
    func temporaryLogin() {
        let app = connectedApp()
        let previous = app.context.savedCredentials
        app.saveLogin(uid: 33, nickname: "Temporary", token: "fake-third", preferences: .init(remember: false, autoLogin: false))
        #expect(app.context.savedCredentials == previous)
        #expect(tokens.values[33] == nil)
    }

    @Test("Failed keychain writes leave the prior startup selection unchanged")
    func failedNewAccountSave() {
        let app = connectedApp()
        let previous = app.context.savedCredentials
        tokens.failWrites = true
        app.saveLogin(uid: 33, nickname: "New", token: "fake-third", preferences: .init(remember: true, autoLogin: true))
        #expect(app.context.savedCredentials == previous)
        #expect(app.context.toastIsError)
    }

    @Test("Legacy preferences remain usable when switching to a second account")
    func legacyAccount() throws {
        let data = Data(#"{"lastUID":"12","lastNickname":"Legacy","lastToken":"fake-old"}"#.utf8)
        let context = makeContext(try JSONDecoder().decode(SavedDemoCredentials.self, from: data))
        #expect(context.savedAccounts == [SavedAccount(uid: 12, nickname: "Legacy")])
        #expect(context.savedToken(for: 12) == "fake-old")
        context.rememberAccount(uid: 23, nickname: "New", token: "fake-new")
        #expect(context.savedCredentials.lastToken.isEmpty)
        #expect(tokens.values == [12: "fake-old", 23: "fake-new"])
        #expect(context.savedAccounts.map(\.uid) == [23, 12])
    }

    @Test("Forgetting an account removes only its token and never auto-selects a new login")
    func forgetOne() {
        let context = makeContext()
        context.rememberAccount(uid: 1, nickname: "A", token: "fake-a")
        context.rememberAccount(uid: 2, nickname: "B", token: "fake-b")
        context.saveCredentialsPreferences(remember: true, autoLogin: true, account: "B", password: "fake-form")
        context.forgetAccount(uid: 2)
        #expect(tokens.values == [1: "fake-a"])
        #expect(context.savedAccounts.map(\.uid) == [1])
        #expect(context.savedCredentials.lastUID == "1")
        #expect(!context.savedCredentials.autoLoginOnLaunch)
        #expect(context.savedCredentials.loginPassword.isEmpty)
        context.forgetAccount(uid: 1)
        #expect(!context.savedCredentials.hasSavedLoginCredentials)
    }

    @Test("Clearing or disabling saved logins keeps desktop settings and removes all tokens")
    func disableRemember() {
        var preferences = SavedDemoCredentials()
        preferences.deviceID = "test-device"
        preferences.showMoveNumbers = true
        let context = makeContext(preferences)
        let settings = SettingsStore(context: context, play: PlayStore(context: context), archive: ArchiveStore(context: context))
        context.rememberAccount(uid: 1, nickname: "A", token: "fake-a")
        context.rememberAccount(uid: 2, nickname: "B", token: "fake-b")
        settings.clearSavedLoginCredentials()
        #expect(context.savedAccounts.isEmpty)
        #expect(tokens.values.isEmpty)
        context.rememberAccount(uid: 3, nickname: "C", token: "fake-c")
        settings.setRememberCredentials(false)
        context.rememberAccount(uid: 3, nickname: "C", token: "fake-late")
        #expect(tokens.values.isEmpty)
        #expect(context.savedAccounts.isEmpty)
        #expect(!context.savedCredentials.hasSavedLoginCredentials)
        #expect(context.savedCredentials.deviceID == "test-device")
        #expect(context.savedCredentials.showMoveNumbers)
    }

    @Test("Failed Keychain writes do not replace a working account or persist a token in preferences")
    func writeFailure() {
        let context = makeContext()
        context.rememberAccount(uid: 1, nickname: "A", token: "fake-a")
        tokens.failWrites = true
        context.rememberAccount(uid: 2, nickname: "B", token: "fake-b")
        #expect(context.savedCredentials.lastUID == "1")
        #expect(context.savedToken(for: 1) == "fake-a")
        #expect(context.savedToken(for: 2) == nil)
        #expect(context.savedCredentials.lastToken.isEmpty)
        #expect(context.toastIsError)
    }
}
