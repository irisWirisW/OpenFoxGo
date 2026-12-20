import AppKit
import Foundation
import YehuGoKit

@MainActor
package func runOpenFoxGoDesktop() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = AppStore()
    private var mainWindowController: MainWindowController?
    private var appearanceObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = store.settings.appAppearance.nsAppearance
        installAdaptiveAppIcon()
        let controller = MainWindowController(store: store)
        mainWindowController = controller
        buildMainMenu()
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)

        store.bootstrapOnLaunch()
    }

    private static var usesNativeCompiledAppIcon: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app" &&
            Bundle.main.url(forResource: "Assets", withExtension: "car") != nil
    }

    private func installAdaptiveAppIcon() {
        // Packaged OpenFoxGo.app bundles include a compiled Assets.car from AppIcon.icon
        // with Apple's standard macOS squircle padding and Liquid Glass appearances.
        // Overwriting NSApp.applicationIconImage would replace it with a static image.
        guard !Self.usesNativeCompiledAppIcon else { return }

        applyApplicationIcon(for: NSApp.effectiveAppearance)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.applyApplicationIcon(for: NSApp.effectiveAppearance)
            }
        }
    }

    private func applyApplicationIcon(for appearance: NSAppearance) {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let resourceName = isDark ? "AppIcon-Dark" : "AppIcon-Default"
        if let url = AppResources.url(forResource: resourceName, withExtension: "png"),
           let rawImage = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = Self.makeDockAlignedAppIcon(from: rawImage)
        } else if let icnsURL = AppResources.url(forResource: "AppIcon", withExtension: "icns"),
                  let image = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = image
        }
    }

    /// Places a full-bleed 1024×1024 squircle icon into Apple's standard macOS Dock canvas
    /// (824×824 centered with 100px transparent padding and soft drop shadow).
    private static func makeDockAlignedAppIcon(from source: NSImage) -> NSImage {
        let canvasSize = 1024
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: canvasSize,
            pixelsHigh: canvasSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return source
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.28)
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        shadow.shadowBlurRadius = 24
        shadow.set()

        source.draw(
            in: NSRect(x: 100, y: 100, width: 824, height: 824),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        let result = NSImage(size: NSSize(width: canvasSize, height: canvasSize))
        result.addRepresentation(rep)
        return result
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Synchronously reap all managed KataGo subprocesses (analysis/gtp/benchmark) and temp .cfg files
        // so quitting the app never leaves orphaned GPU/CPU processes behind.
        KataGoManagedProcessRegistry.shared.terminateAllSynchronously(graceMilliseconds: 250)
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        if let firstSGF = urls.first(where: { $0.pathExtension.lowercased() == "sgf" }) {
            store.archive.importLocalSGFFile(url: firstSGF)
        }
    }

    // MARK: - Native macOS Menu Bar

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. Application Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "OpenFoxGo")
        appMenu.addItem(withTitle: "关于 OpenFoxGo", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: "登录 / 账号管理…", action: #selector(openAccountOrLogin), keyEquivalent: "l")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 OpenFoxGo", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 OpenFoxGo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. File Menu (SGF Open / Export / Send to Review Room / Close Room)
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "打开本地 SGF 棋谱…", action: #selector(openLocalSGF), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "导出当前 SGF 棋谱…", action: #selector(exportCurrentSGF), keyEquivalent: "s")
        fileMenu.addItem(withTitle: "导出含 AI 评注 SGF…", action: #selector(exportAnnotatedSGF), keyEquivalent: "S")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "将当前棋盘转入复盘房间", action: #selector(sendBoardToArchive), keyEquivalent: "r")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "关闭当前房间", action: #selector(closeActiveRoomMenu), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 3. Edit Menu (enables standard Copy/Paste/Cut/Select All in text fields!)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: #selector(MainWindowController.undoEditOrMove(_:)), keyEquivalent: "z").target = mainWindowController
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 4. View / Rooms Menu (⌘1 棋室大厅 + 快捷进入房间 + Themes + Coordinates + Sound)
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "房间与视图")
        viewMenu.addItem(withTitle: "棋室大厅", action: #selector(selectLobbyMenu), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "进入人机对弈房间", action: #selector(enterLocalAIRoomMenu), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "进入自由摆棋房间", action: #selector(enterLocalSandboxRoomMenu), keyEquivalent: "3")
        viewMenu.addItem(withTitle: "进入棋谱复盘房间", action: #selector(enterReviewRoomMenu), keyEquivalent: "4")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "显示 / 隐藏手数", action: #selector(toggleMoveNumbersMenu), keyEquivalent: "n")
        viewMenu.addItem(withTitle: "静音 / 开启落子音效", action: #selector(toggleSoundMenu), keyEquivalent: "M")

        viewMenu.addItem(.separator())
        let themeSubmenu = NSMenu(title: "棋盘主题")
        for (idx, theme) in BoardAppearanceTheme.allCases.enumerated() {
            let item = NSMenuItem(title: theme.displayName, action: #selector(selectBoardThemeMenu(_:)), keyEquivalent: "")
            item.tag = idx
            themeSubmenu.addItem(item)
        }
        let themeRoot = NSMenuItem(title: "棋盘主题", action: nil, keyEquivalent: "")
        themeRoot.submenu = themeSubmenu
        viewMenu.addItem(themeRoot)

        let coordSubmenu = NSMenu(title: "坐标显示")
        for (idx, coord) in BoardCoordinateStyle.allCases.enumerated() {
            let item = NSMenuItem(title: coord.displayName, action: #selector(selectCoordStyleMenu(_:)), keyEquivalent: "")
            item.tag = idx
            coordSubmenu.addItem(item)
        }
        let coordRoot = NSMenuItem(title: "坐标显示", action: nil, keyEquivalent: "")
        coordRoot.submenu = coordSubmenu
        viewMenu.addItem(coordRoot)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // 5. Tools Menu
        let toolsMenuItem = NSMenuItem()
        let toolsMenu = NSMenu(title: "工具")
        toolsMenu.addItem(withTitle: "AI 切磋 / 好友约战…", action: #selector(openChallenge), keyEquivalent: "k")
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(withTitle: "FGW 实时抓包监视器…", action: #selector(openPacketSniffer), keyEquivalent: "p")
        toolsMenu.addItem(withTitle: "KataGo 引擎与模型管理…", action: #selector(openKataGoCenter), keyEquivalent: "")
        toolsMenu.addItem(withTitle: "网络诊断与通用 RPC 调试台…", action: #selector(openDiagnostics), keyEquivalent: "d")
        toolsMenuItem.submenu = toolsMenu
        mainMenu.addItem(toolsMenuItem)

        // 6. Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        // 7. Help Menu (`⌘/` Keyboard Shortcuts Cheat Sheet)
        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: "帮助")
        helpMenu.addItem(withTitle: "快捷键速查…", action: #selector(openShortcutHelp), keyEquivalent: "/")
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
        NSApp.helpMenu = helpMenu
    }

    @objc private func openShortcutHelp() {
        mainWindowController?.presentShortcutHelpSheet()
    }

    @objc private func checkForUpdates() {
        mainWindowController?.presentUpdateSheet(triggerCheck: true)
    }

    @objc private func openSettings() {
        mainWindowController?.showSettingsWindow()
    }

    @objc private func openAccountOrLogin() {
        mainWindowController?.presentAccountOrLoginSheet()
    }

    @objc private func openLocalSGF() {
        mainWindowController?.promptOpenSGFFile()
    }

    @objc private func exportCurrentSGF() {
        mainWindowController?.promptExportSGFFile()
    }

    @objc private func exportAnnotatedSGF() {
        mainWindowController?.promptExportAnnotatedSGFFile()
    }

    @objc private func sendBoardToArchive() {
        store.sendCurrentPlayBoardToArchive()
    }

    @objc private func closeActiveRoomMenu() {
        mainWindowController?.closeCurrentRoomOrWindow(nil)
    }

    @objc private func selectLobbyMenu() {
        mainWindowController?.selectLobby()
    }

    @objc private func enterLocalAIRoomMenu() {
        let mode: LocalGTPOpponentMode = (store.play.localGTPMode == .off) ? .aiWhite : store.play.localGTPMode
        mainWindowController?.enterLocalPlayRoom(opponentMode: mode)
    }

    @objc private func enterLocalSandboxRoomMenu() {
        mainWindowController?.enterLocalPlayRoom(opponentMode: .off)
    }

    @objc private func enterReviewRoomMenu() {
        mainWindowController?.openOrFocusReviewRoom()
    }

    @objc private func toggleMoveNumbersMenu() {
        store.settings.toggleShowMoveNumbers()
    }

    @objc private func toggleSoundMenu() {
        store.settings.toggleSoundMuted()
    }

    @objc private func selectBoardThemeMenu(_ sender: NSMenuItem) {
        let all = BoardAppearanceTheme.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        store.settings.setBoardTheme(all[sender.tag])
    }

    @objc private func selectCoordStyleMenu(_ sender: NSMenuItem) {
        let all = BoardCoordinateStyle.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        store.settings.setCoordinateStyle(all[sender.tag])
    }

    @objc private func openChallenge() {
        mainWindowController?.presentChallengeSheet()
    }

    @objc private func openDiagnostics() {
        mainWindowController?.showDiagnosticsWindow(initialTab: DiagnosticsTab.nodes.rawValue)
    }

    @objc private func openPacketSniffer() {
        mainWindowController?.showDiagnosticsWindow(initialTab: DiagnosticsTab.sniffer.rawValue)
    }

    @objc private func openKataGoCenter() {
        mainWindowController?.showKataGoConfigWindow()
    }
}
