import AppKit
import Combine
import Foundation
import YehuGoKit

enum AppWorkspace: Int, CaseIterable {
    case play = 0
    case archive = 1
    case community = 2

    var title: String {
        switch self {
        case .play: return "对弈与观战"
        case .archive: return "棋谱与复盘"
        case .community: return "发现与棋友"
        }
    }

    var subtitle: String {
        switch self {
        case .play: return "匹配 · 直播 · 摆棋"
        case .archive: return "高段棋谱 · AI 胜率"
        case .community: return "排行 · 私聊 · 资讯"
        }
    }

    var symbol: String {
        switch self {
        case .play: return "circle.grid.3x3.fill"
        case .archive: return "books.vertical.fill"
        case .community: return "person.2.fill"
        }
    }
}

/// Native macOS vibrancy sidebar (`NSVisualEffectView.material = .sidebar`) with 3 focused workspaces
/// and a bottom Account / Session card.
@MainActor
final class SidebarViewController: NSViewController {
    private let store: AppStore
    private let onSelectWorkspace: (AppWorkspace) -> Void
    private let onOpenAccountOrLogin: () -> Void
    private let onOpenSettings: () -> Void
    private let onOpenUpdates: () -> Void
    private var cancellables = Set<AnyCancellable>()

    private let tableView = NSTableView()
    private let updateCard = CardView()
    private let updateTitleLabel = UIFactory.label("发现新版本", size: 12, weight: .semibold, color: StudioTheme.jade)
    private let updateBadge = PillBadge(text: "升级", color: StudioTheme.jade)
    private let settingsCard = CardView()
    private let accountCard = CardView()
    private let statusDot = NSView()
    private let accountNameLabel = UIFactory.label("未登录野狐", size: 13, weight: .semibold)
    private let accountSubLabel = UIFactory.label("点击登录开启对弈", size: 11, color: StudioTheme.secondaryText)
    private let taskBadge = PillBadge(text: "", color: StudioTheme.amber)

    var selectedWorkspace: AppWorkspace = .play {
        didSet {
            if tableView.selectedRow != selectedWorkspace.rawValue {
                tableView.selectRowIndexes(IndexSet(integer: selectedWorkspace.rawValue), byExtendingSelection: false)
            }
        }
    }

    init(
        store: AppStore,
        onSelectWorkspace: @escaping (AppWorkspace) -> Void,
        onOpenAccountOrLogin: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenUpdates: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onSelectWorkspace = onSelectWorkspace
        self.onOpenAccountOrLogin = onOpenAccountOrLogin
        self.onOpenSettings = onOpenSettings
        self.onOpenUpdates = onOpenUpdates
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let fx = NSVisualEffectView()
        fx.material = .sidebar
        fx.blendingMode = .behindWindow
        fx.state = .followsWindowActiveState
        view = fx

        setupUI()
        bindStore()
        renderAccountCard()
        tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    }

    private func setupUI() {
        // Brand Header (with top safe padding under unified titlebar)
        let stoneB = StoneDotView(isBlack: true, size: 14)
        let stoneW = StoneDotView(isBlack: false, size: 14)
        let brandTitle = UIFactory.label("OpenFoxGo", size: 15, weight: .bold)
        let brandSub = UIFactory.label("FoxWQ · macOS", size: 10, weight: .medium, color: StudioTheme.tertiaryText)
        let brandRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            stoneB, stoneW, UIFactory.vStack(spacing: 1, alignment: .leading, views: [brandTitle, brandSub]), UIFactory.spacer()
        ])

        // Navigation Table (Source List style)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("NavCol"))
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.style = .sourceList
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.dataSource = self

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        // Bottom Account Card
        accountCard.cornerRadius = 10
        accountCard.fillColor = NSColor.labelColor.withAlphaComponent(0.05)
        accountCard.borderColor = NSColor.labelColor.withAlphaComponent(0.10)

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
        ])

        taskBadge.isHidden = true

        let acctTextStack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [accountNameLabel, accountSubLabel])
        let acctRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            statusDot, acctTextStack, UIFactory.spacer(), taskBadge
        ])
        accountCard.addAutoLayoutSubview(acctRow)
        acctRow.pinEdges(to: accountCard, insets: .init(top: 10, left: 10, bottom: 10, right: 10))

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleAccountCardClick))
        accountCard.addGestureRecognizer(click)

        // Subtle Preferences Entry Row above Account Card
        settingsCard.cornerRadius = 8
        settingsCard.fillColor = NSColor.labelColor.withAlphaComponent(0.035)
        settingsCard.borderColor = NSColor.labelColor.withAlphaComponent(0.08)
        let settingsIcon = NSImageView(image: UIFactory.symbolImage("gearshape", pointSize: 13, weight: .medium) ?? NSImage())
        settingsIcon.contentTintColor = StudioTheme.secondaryText
        settingsIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            settingsIcon.widthAnchor.constraint(equalToConstant: 16),
            settingsIcon.heightAnchor.constraint(equalToConstant: 16),
        ])
        let settingsTitle = UIFactory.label("偏好设置", size: 12, weight: .medium)
        let settingsShortcut = UIFactory.label("⌘,", size: 11, color: StudioTheme.tertiaryText, monospaced: true)
        let settingsRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            settingsIcon, settingsTitle, UIFactory.spacer(), settingsShortcut
        ])
        settingsCard.addAutoLayoutSubview(settingsRow)
        settingsRow.pinEdges(to: settingsCard, insets: .init(top: 7, left: 10, bottom: 7, right: 10))
        settingsCard.toolTip = "打开应用设置（外观、交互、音效、AI 引擎与网络）"
        let settingsClick = NSClickGestureRecognizer(target: self, action: #selector(handleSettingsCardClick))
        settingsCard.addGestureRecognizer(settingsClick)

        // Collapsible Update Notification Card (only visible when a newer GitHub release is available)
        updateCard.cornerRadius = 8
        updateCard.fillColor = StudioTheme.jade.withAlphaComponent(0.11)
        updateCard.borderColor = StudioTheme.jade.withAlphaComponent(0.32)
        let updateIcon = NSImageView(image: UIFactory.symbolImage("arrow.down.circle.fill", pointSize: 13, weight: .semibold, tint: StudioTheme.jade) ?? NSImage())
        updateIcon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            updateIcon.widthAnchor.constraint(equalToConstant: 16),
            updateIcon.heightAnchor.constraint(equalToConstant: 16),
        ])
        let updateRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            updateIcon, updateTitleLabel, UIFactory.spacer(), updateBadge
        ])
        updateCard.addAutoLayoutSubview(updateRow)
        updateRow.pinEdges(to: updateCard, insets: .init(top: 7, left: 10, bottom: 7, right: 10))
        updateCard.toolTip = "点击查看新版说明并一键更新"
        let updateClick = NSClickGestureRecognizer(target: self, action: #selector(handleUpdateCardClick))
        updateCard.addGestureRecognizer(updateClick)
        updateCard.isHidden = true

        let bottomStack = UIFactory.vStack(spacing: 8, alignment: .leading, views: [
            updateCard, settingsCard, accountCard
        ])
        for card in [updateCard, settingsCard, accountCard] {
            card.widthAnchor.constraint(equalTo: bottomStack.widthAnchor).isActive = true
        }

        view.addAutoLayoutSubview(brandRow)
        view.addAutoLayoutSubview(scroll)
        view.addAutoLayoutSubview(bottomStack)

        NSLayoutConstraint.activate([
            brandRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            brandRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            brandRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: brandRow.bottomAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -10),

            bottomStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            bottomStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            bottomStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .auth || $0 == .accountInbox || $0 == .updates }
            .sink { [weak self] domain in
                if domain == .updates {
                    self?.renderUpdateCard()
                } else {
                    self?.renderAccountCard()
                }
            }
            .store(in: &cancellables)
        renderUpdateCard()
    }

    private func renderUpdateCard() {
        if let release = store.updates.availableRelease {
            updateTitleLabel.stringValue = "新版本 \(release.version.displayTag)"
            updateBadge.configure(text: "升级", color: StudioTheme.jade)
            updateCard.isHidden = false
        } else {
            updateCard.isHidden = true
        }
    }

    private func renderAccountCard() {
        if store.context.isConnectedFGW {
            statusDot.layer?.backgroundColor = StudioTheme.jade.cgColor
            accountNameLabel.stringValue = store.context.myNickname
            if let panel = store.context.myUserPanel {
                accountSubLabel.stringValue = "\(panel.rankDisplay) · 狐币 \(panel.money)"
            } else if let g = store.context.currentLogin?.grade, g != 0 {
                accountSubLabel.stringValue = "\(FoxRankFormatter.formatGrade(g)) · UID \(store.context.myUID)"
            } else {
                accountSubLabel.stringValue = "在线 · UID \(store.context.myUID)"
            }
            let badgeCount = store.account.accountInboxBadgeCount
            if badgeCount > 0 {
                taskBadge.configure(text: "\(badgeCount)", color: StudioTheme.amber)
                taskBadge.isHidden = false
            } else {
                taskBadge.isHidden = true
            }
            accountCard.toolTip = store.account.accountInboxBadgeTooltip
        } else {
            statusDot.layer?.backgroundColor = StudioTheme.tertiaryText.cgColor
            accountNameLabel.stringValue = "登录野狐账号"
            accountSubLabel.stringValue = !store.context.savedCredentials.lastUID.isEmpty
                ? "上次账号：\(store.context.savedCredentials.lastNickname.isEmpty ? store.context.savedCredentials.lastUID : store.context.savedCredentials.lastNickname)"
                : "点击登录开启实时对弈"
            taskBadge.isHidden = true
            accountCard.toolTip = "点击登录野狐账号"
        }
    }

    @objc private func handleAccountCardClick() {
        onOpenAccountOrLogin()
    }

    @objc private func handleSettingsCardClick() {
        onOpenSettings()
    }

    @objc private func handleUpdateCardClick() {
        onOpenUpdates()
    }
}

extension SidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        AppWorkspace.allCases.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let ws = AppWorkspace(rawValue: row) else { return nil }
        let cell = NSView()
        let icon = NSImageView(image: UIFactory.symbolImage(ws.symbol, pointSize: 15, weight: .medium) ?? NSImage())
        icon.contentTintColor = StudioTheme.jade
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
        ])

        let title = UIFactory.label(ws.title, size: 13, weight: .semibold)
        let sub = UIFactory.label(ws.subtitle, size: 10, color: StudioTheme.secondaryText)
        let stack = UIFactory.vStack(spacing: 1, alignment: .leading, views: [title, sub])
        let rowView = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [icon, stack])

        cell.addAutoLayoutSubview(rowView)
        rowView.pinEdges(to: cell, insets: .init(top: 6, left: 8, bottom: 6, right: 8))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard let ws = AppWorkspace(rawValue: row) else { return }
        onSelectWorkspace(ws)
    }
}
