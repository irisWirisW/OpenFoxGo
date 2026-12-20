import AppKit
import Combine
import Foundation
import YehuGoKit

/// Centralized Blacklist Management sheet: view all blocked users, one-click unblock,
/// or manually add/remove a player by UID.
@MainActor
final class BlacklistSheetController: NSViewController {
    private let store: AppStore
    private var cancellables = Set<AnyCancellable>()

    private let uidInputField = UIFactory.textField(placeholder: "输入对手 UID（例如 123456）…", controlSize: .small)
    private let countLabel = UIFactory.label("", size: 11.5, color: StudioTheme.secondaryText)
    private let tableView = NSTableView()
    private let emptyLabel = UIFactory.label("黑名单为空（拉黑棋友后可在此集中查看与一键移出）", size: 12, color: StudioTheme.tertiaryText)

    init(store: AppStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 380))
        setupUI()
        bindStore()
        render()
    }

    private func setupUI() {
        let titleLbl = UIFactory.label("黑名单管理", size: 16, weight: .bold)
        let closeBtn = UIFactory.button(title: "完成", prominent: true, controlSize: .small, target: self, action: #selector(closeSheet))
        let topRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            titleLbl, countLabel, UIFactory.spacer(), closeBtn
        ])

        let addBtn = UIFactory.button(title: "加入黑名单", controlSize: .small, tint: StudioTheme.vermilion, target: self, action: #selector(addBlockedUID))
        let manualUnblockBtn = UIFactory.button(title: "按 UID 移出", controlSize: .small, target: self, action: #selector(removeBlockedUID))
        let inputRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [uidInputField, addBtn, manualUnblockBtn])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("BlacklistCol"))
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 40
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.delegate = self
        tableView.dataSource = self

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        emptyLabel.alignment = .center

        let host = NSView()
        host.addAutoLayoutSubview(scroll)
        host.addAutoLayoutSubview(emptyLabel)
        scroll.pinEdges(to: host)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])

        let stack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [topRow, inputRow, host])
        for v in [topRow, inputRow, host] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        view.addAutoLayoutSubview(stack)
        stack.pinEdges(to: view, insets: .init(top: 16, left: 18, bottom: 16, right: 18))
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .community }
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)
    }

    private func render() {
        let count = store.community.blockedUsers.count
        countLabel.stringValue = "共 \(count) 人"
        emptyLabel.isHidden = count > 0
        tableView.reloadData()
    }

    @objc private func addBlockedUID() {
        guard let uid = Int64(uidInputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), uid > 0 else {
            store.context.showToast("请输入有效的数字 UID", isError: true)
            return
        }
        uidInputField.stringValue = ""
        Task { await store.community.blockUser(uid: uid) }
    }

    @objc private func removeBlockedUID() {
        guard let uid = Int64(uidInputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)), uid > 0 else {
            store.context.showToast("请输入有效的数字 UID", isError: true)
            return
        }
        uidInputField.stringValue = ""
        Task { await store.community.unblockUser(uid: uid) }
    }

    @objc private func handleRowUnblock(_ sender: NSButton) {
        let row = sender.tag
        let list = store.community.blockedUsers
        guard list.indices.contains(row) else { return }
        let targetUID = list[row].uid
        Task { await store.community.unblockUser(uid: targetUID) }
    }

    @objc private func closeSheet() {
        dismiss(nil)
    }
}

extension BlacklistSheetController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        store.community.blockedUsers.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let record = store.community.blockedUsers[row]
        let cell = NSView()
        let title = record.nickname.isEmpty ? "棋友 \(record.uid)" : "\(record.nickname)（UID \(record.uid)）"
        let titleLbl = UIFactory.label(title, size: 12, weight: .semibold)
        let unblockBtn = UIFactory.button(title: "移出黑名单", controlSize: .mini, tint: StudioTheme.jade, target: self, action: #selector(handleRowUnblock(_:)))
        unblockBtn.tag = row
        let rowStack = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [titleLbl, UIFactory.spacer(), unblockBtn])
        cell.addAutoLayoutSubview(rowStack)
        rowStack.pinEdges(to: cell, insets: .init(top: 4, left: 10, bottom: 4, right: 10))
        return cell
    }
}
