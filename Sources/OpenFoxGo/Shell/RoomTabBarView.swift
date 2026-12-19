import AppKit
import Foundation
import YehuGoKit

/// Top multi-tab navigation bar implementing Scheme A ("固定棋室大厅 + 动态房间标签栏").
@MainActor
final class RoomTabBarView: NSView {
    var onSelectLobby: (() -> Void)?
    var onSelectRoom: ((UUID) -> Void)?
    var onCloseRoom: ((UUID) -> Void)?
    var onNewLocalAIRoom: ((LocalGTPOpponentMode) -> Void)?
    var onOpenLocalSGFRoom: (() -> Void)?
    var onOpenPhotoImportRoom: (() -> Void)?
    var onOpenUpdates: (() -> Void)?

    private let lobbyTabView = RoomTabChipView(
        id: nil,
        symbolName: "building.columns.fill",
        title: "棋室大厅",
        badgeText: nil,
        accent: StudioTheme.jade,
        isClosable: false
    )
    private let scrollView = NSScrollView()
    private let roomsStack = UIFactory.hStack(spacing: 6, alignment: .centerY)
    private let newRoomButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let updateBadgeButton = UIFactory.button(
        title: "新版本",
        symbol: "arrow.down.circle.fill",
        prominent: false,
        controlSize: .small,
        tint: StudioTheme.jade
    )
    private let bottomHairline = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        bottomHairline.layer?.backgroundColor = StudioTheme.hairline.withAlphaComponent(0.55).cgColor
    }

    private func setupLayout() {
        lobbyTabView.onSelect = { [weak self] in
            self?.onSelectLobby?()
        }

        let vDivider = UIFactory.divider(vertical: true)
        vDivider.heightAnchor.constraint(equalToConstant: 20).isActive = true

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let docView = NSView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addAutoLayoutSubview(roomsStack)
        scrollView.documentView = docView
        NSLayoutConstraint.activate([
            roomsStack.topAnchor.constraint(equalTo: docView.topAnchor),
            roomsStack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
            roomsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 2),
            roomsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -2),
            docView.heightAnchor.constraint(equalTo: scrollView.heightAnchor),
        ])

        configureNewRoomMenu()
        newRoomButton.controlSize = .small
        newRoomButton.font = .systemFont(ofSize: 12, weight: .medium)
        newRoomButton.bezelStyle = .rounded
        newRoomButton.setContentHuggingPriority(.required, for: .horizontal)

        updateBadgeButton.target = self
        updateBadgeButton.action = #selector(handleTapUpdate)
        updateBadgeButton.isHidden = true
        updateBadgeButton.setContentHuggingPriority(.required, for: .horizontal)

        bottomHairline.wantsLayer = true
        bottomHairline.translatesAutoresizingMaskIntoConstraints = false

        let trailingStack = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            updateBadgeButton,
            newRoomButton,
        ])
        trailingStack.setHuggingPriority(.required, for: .horizontal)

        addAutoLayoutSubview(lobbyTabView)
        addAutoLayoutSubview(vDivider)
        addAutoLayoutSubview(scrollView)
        addAutoLayoutSubview(trailingStack)
        addAutoLayoutSubview(bottomHairline)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),

            lobbyTabView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            lobbyTabView.centerYAnchor.constraint(equalTo: centerYAnchor),

            vDivider.leadingAnchor.constraint(equalTo: lobbyTabView.trailingAnchor, constant: 8),
            vDivider.centerYAnchor.constraint(equalTo: centerYAnchor),

            scrollView.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor, constant: 8),
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            scrollView.trailingAnchor.constraint(equalTo: trailingStack.leadingAnchor, constant: -8),

            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    private func configureNewRoomMenu() {
        let menu = NSMenu(title: "新建房间")
        let titleItem = NSMenuItem(title: "+ 新建房间", action: nil, keyEquivalent: "")
        menu.addItem(titleItem)

        let aiWhite = NSMenuItem(title: "进入人机对弈房（AI 执白）", action: #selector(handleNewAIWhite), keyEquivalent: "")
        aiWhite.target = self
        aiWhite.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
        menu.addItem(aiWhite)

        let aiBlack = NSMenuItem(title: "进入人机对弈房（AI 执黑）", action: #selector(handleNewAIBlack), keyEquivalent: "")
        aiBlack.target = self
        aiBlack.image = NSImage(systemSymbolName: "cpu.fill", accessibilityDescription: nil)
        menu.addItem(aiBlack)

        let sandbox = NSMenuItem(title: "进入自由摆棋房", action: #selector(handleNewSandbox), keyEquivalent: "")
        sandbox.target = self
        sandbox.image = NSImage(systemSymbolName: "circle.grid.3x3", accessibilityDescription: nil)
        menu.addItem(sandbox)

        menu.addItem(.separator())

        let openSGF = NSMenuItem(title: "打开本地棋谱 (.sgf) 进入复盘房…", action: #selector(handleOpenSGF), keyEquivalent: "")
        openSGF.target = self
        openSGF.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.addItem(openSGF)

        let photoImport = NSMenuItem(title: "拍照 / 截图识谱进入复盘房…", action: #selector(handlePhotoImport), keyEquivalent: "")
        photoImport.target = self
        photoImport.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
        menu.addItem(photoImport)

        newRoomButton.menu = menu
    }

    func render(
        activeTarget: ActiveNavigationTarget,
        rooms: [RoomTabItem],
        lobbyBadgeText: String?,
        lobbyBadgeColor: NSColor,
        availableUpdateVersion: String?
    ) {
        lobbyTabView.update(
            symbolName: "building.columns.fill",
            title: "棋室大厅",
            badgeText: lobbyBadgeText,
            accent: lobbyBadgeColor,
            isSelected: activeTarget == .lobby
        )

        for view in roomsStack.arrangedSubviews {
            roomsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for room in rooms {
            let accent = Self.accentColor(for: room.kind.accentStyle)
            let isSelected = (activeTarget == .room(room.id))
            let chip = RoomTabChipView(
                id: room.id,
                symbolName: room.kind.symbolName,
                title: room.title,
                badgeText: room.badgeText,
                accent: accent,
                isClosable: room.isClosable
            )
            chip.update(
                symbolName: room.kind.symbolName,
                title: room.title,
                badgeText: room.badgeText,
                accent: accent,
                isSelected: isSelected
            )
            let roomID = room.id
            chip.onSelect = { [weak self] in
                self?.onSelectRoom?(roomID)
            }
            chip.onClose = { [weak self] in
                self?.onCloseRoom?(roomID)
            }
            roomsStack.addArrangedSubview(chip)
        }

        if let ver = availableUpdateVersion, !ver.isEmpty {
            updateBadgeButton.title = "更新 \(ver)"
            updateBadgeButton.isHidden = false
        } else {
            updateBadgeButton.isHidden = true
        }
    }

    private static func accentColor(for style: RoomAccentStyle) -> NSColor {
        switch style {
        case .liveMatch: return StudioTheme.vermilion
        case .spectate: return StudioTheme.jade
        case .localPlay: return StudioTheme.indigo
        case .review: return StudioTheme.amber
        }
    }

    @objc private func handleNewAIWhite() { onNewLocalAIRoom?(.aiWhite) }
    @objc private func handleNewAIBlack() { onNewLocalAIRoom?(.aiBlack) }
    @objc private func handleNewSandbox() { onNewLocalAIRoom?(.off) }
    @objc private func handleOpenSGF() { onOpenLocalSGFRoom?() }
    @objc private func handlePhotoImport() { onOpenPhotoImportRoom?() }
    @objc private func handleTapUpdate() { onOpenUpdates?() }
}

// MARK: - Individual Room Tab Chip

@MainActor
private final class RoomTabChipView: NSView {
    let roomID: UUID?
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = UIFactory.label("", size: 12.5, weight: .medium)
    private let badgePill = PillBadge(text: "", color: StudioTheme.jade)
    private let closeButton = NSButton()
    private let accentBar = NSView()

    private var accentColor: NSColor
    private var isSelected: Bool = false
    private var isHovered: Bool = false
    private let isClosable: Bool
    private var trackingArea: NSTrackingArea?

    init(
        id: UUID?,
        symbolName: String,
        title: String,
        badgeText: String?,
        accent: NSColor,
        isClosable: Bool
    ) {
        self.roomID = id
        self.accentColor = accent
        self.isClosable = isClosable
        super.init(frame: .zero)
        wantsLayer = true
        setupChip(symbolName: symbolName, title: title, badgeText: badgeText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupChip(symbolName: String, title: String, badgeText: String?) {
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),
        ])

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = UIFactory.symbolImage("xmark", pointSize: 9.5, weight: .bold)
        closeButton.contentTintColor = StudioTheme.secondaryText
        closeButton.toolTip = "退出并关闭此房间 (⌘W)"
        closeButton.target = self
        closeButton.action = #selector(handleCloseTap)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])
        closeButton.isHidden = !isClosable

        var views: [NSView] = [iconView, titleLabel, badgePill]
        if isClosable {
            views.append(closeButton)
        }
        let row = UIFactory.hStack(spacing: 6, alignment: .centerY, views: views)

        accentBar.wantsLayer = true
        accentBar.layer?.cornerRadius = 1.5
        accentBar.translatesAutoresizingMaskIntoConstraints = false

        addAutoLayoutSubview(row)
        addAutoLayoutSubview(accentBar)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: isClosable ? -8 : -11),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),

            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            accentBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            accentBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            accentBar.heightAnchor.constraint(equalToConstant: 2.5),
        ])

        update(symbolName: symbolName, title: title, badgeText: badgeText, accent: accentColor, isSelected: false)
    }

    func update(
        symbolName: String,
        title: String,
        badgeText: String?,
        accent: NSColor,
        isSelected: Bool
    ) {
        self.accentColor = accent
        self.isSelected = isSelected
        iconView.image = UIFactory.symbolImage(symbolName, pointSize: 12.5, weight: isSelected ? .semibold : .medium)
        iconView.contentTintColor = isSelected ? accent : StudioTheme.secondaryText
        titleLabel.stringValue = title
        titleLabel.font = CanvasText.font(size: 12.5, weight: isSelected ? .semibold : .medium)
        titleLabel.textColor = isSelected ? StudioTheme.primaryText : StudioTheme.secondaryText

        if let badgeText, !badgeText.isEmpty {
            badgePill.configure(text: badgeText, color: accent)
            badgePill.isHidden = false
        } else {
            badgePill.isHidden = true
        }
        accentBar.isHidden = !isSelected
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        if isSelected {
            layer.backgroundColor = accentColor.withAlphaComponent(0.13).cgColor
            layer.borderColor = accentColor.withAlphaComponent(0.34).cgColor
            layer.borderWidth = 1.0
        } else if isHovered {
            layer.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            layer.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            layer.borderWidth = 0.75
        } else {
            layer.backgroundColor = NSColor.labelColor.withAlphaComponent(0.028).cgColor
            layer.borderColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
            layer.borderWidth = 0.75
        }
        accentBar.layer?.backgroundColor = accentColor.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if isClosable, !closeButton.isHidden, closeButton.frame.insetBy(dx: -3, dy: -3).contains(local) {
            super.mouseDown(with: event)
            return
        }
        onSelect?()
    }

    override func otherMouseUp(with event: NSEvent) {
        // Middle-click closes a closable room tab just like modern macOS browsers/IDEs
        if event.buttonNumber == 2, isClosable {
            onClose?()
        } else {
            super.otherMouseUp(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isClosable else { return nil }
        let menu = NSMenu()
        let closeItem = NSMenuItem(title: "退出并关闭房间", action: #selector(handleCloseTap), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc private func handleCloseTap() {
        onClose?()
    }
}
