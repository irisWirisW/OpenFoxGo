import AppKit
import Combine
import Foundation
import YehuGoKit

/// Unified Account Profile, VIP Status, Daily Tasks, Check-In & System Notices sheet.
@MainActor
final class AccountSheetController: NSViewController {
    private let store: AppStore
    private var cancellables = Set<AnyCancellable>()

    private let nameLabel = UIFactory.label("", size: 18, weight: .bold)
    private let rankBadge = PillBadge(text: "—", color: StudioTheme.jade)
    private let metaLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText)
    private let coinTile = MetricCardView(title: "狐币", value: "—", accent: StudioTheme.amber)
    private let qiliTile = MetricCardView(title: "棋力值", value: "—", accent: StudioTheme.indigo)
    private let vipTile = MetricCardView(title: "会员权益", value: "—", accent: StudioTheme.jade)
    private let perfCard = CardView()
    private let perfRankProgressLabel = UIFactory.label("", size: 11.5, weight: .semibold, color: StudioTheme.jade)
    private let perfSummaryLabel = UIFactory.label("", size: 11, color: StudioTheme.primaryText, monospacedDigits: true)
    private let perfTrendLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)

    private enum TaskTab: Int {
        case daily = 0
        case season = 1
        case logs = 2
    }

    private enum TaskDisplayRow {
        case onlineTask(TaskOnlineCurStatus)
        case onlineTree(AppOnlineTreeStatusResponse)
        case currentTask(TaskCurStatusItem)
        case pendingAward(TaskAwardItem)
        case seasonSummary(String)
        case seasonTask(SeasonTaskInfo)
        case seasonScoreTask(SeasonScoreTaskInfo)
        case seasonAward(TaskAwardItem)
        case awardLog(TaskAwardItem, isSeason: Bool)
    }

    private var activeTaskTab: TaskTab = .daily
    private var taskRows: [TaskDisplayRow] = []
    private var noticeFilterCategories: [SystemNoticeCategory] = [.unknown]

    private let signatureField = UIFactory.textField(placeholder: "编辑个性签名…", controlSize: .small)
    private let nickCheckField = UIFactory.textField(placeholder: "昵称可用性校验 / 随机昵称…", controlSize: .small)
    private let taskProgressLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText)
    private let taskTabControl = NSSegmentedControl(labels: ["日常与待领", "赛季任务", "领取记录"], trackingMode: .selectOne, target: nil, action: nil)
    private let noticeCategoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let loadMoreNoticesButton = UIFactory.button(title: "加载更多", controlSize: .mini, target: nil, action: nil)
    private let tasksTable = NSTableView()
    private let noticesTable = NSTableView()

    init(store: AppStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 660))
        setupUI()
        bindStore()
        render()
        Task {
            await store.account.refreshMyAccountPanel()
            await store.account.refreshTasksAndNotices()
            await store.account.refreshSeasonTasksAndLogs()
        }
    }

    private func setupUI() {
        let refreshBtn = UIFactory.button(title: "刷新", symbol: "arrow.clockwise", controlSize: .small, target: self, action: #selector(refreshAll))
        let renewTokenBtn = UIFactory.button(title: "刷新令牌", symbol: "key.fill", controlSize: .small, target: self, action: #selector(renewToken))
        let closeBtn = UIFactory.button(title: "完成", prominent: true, controlSize: .small, target: self, action: #selector(closeSheet))
        let logoutBtn = UIFactory.button(title: "退出登录", destructive: true, controlSize: .small, target: self, action: #selector(logout))

        let topRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            nameLabel, rankBadge, UIFactory.spacer(), refreshBtn, renewTokenBtn, logoutBtn, closeBtn
        ])

        let metricsRow = UIFactory.hStack(spacing: 8, views: [coinTile, qiliTile, vipTile])
        metricsRow.distribution = .fillEqually

        perfCard.cornerRadius = 8
        let perfStack = UIFactory.vStack(spacing: 4, alignment: .leading, views: [
            perfRankProgressLabel,
            perfSummaryLabel,
            perfTrendLabel,
        ])
        perfCard.addAutoLayoutSubview(perfStack)
        perfStack.pinEdges(to: perfCard, insets: .init(top: 8, left: 10, bottom: 8, right: 10))

        let saveSigBtn = UIFactory.button(title: "保存签名", controlSize: .small, target: self, action: #selector(saveSignature))
        let checkInBtn = UIFactory.button(title: "每日签到", symbol: "calendar.badge.checkmark", controlSize: .small, tint: StudioTheme.jade, target: self, action: #selector(doCheckIn))
        let sigRow = UIFactory.hStack(spacing: 8, views: [signatureField, saveSigBtn, checkInBtn])

        let randomNickBtn = UIFactory.button(title: "随机昵称", symbol: "dice", controlSize: .small, target: self, action: #selector(fillRandomNick))
        let checkNickBtn = UIFactory.button(title: "校验可用", controlSize: .small, target: self, action: #selector(checkNickValid))
        let nickRow = UIFactory.hStack(spacing: 8, views: [nickCheckField, randomNickBtn, checkNickBtn])

        // Tasks section
        taskTabControl.selectedSegment = 0
        taskTabControl.controlSize = .small
        taskTabControl.target = self
        taskTabControl.action = #selector(taskTabChanged(_:))
        let claimAllBtn = UIFactory.button(title: "一键领取全部奖励", symbol: "gift.fill", prominent: true, controlSize: .small, target: self, action: #selector(claimAll))
        let tasksHeader = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("任务与奖励", size: 13, weight: .semibold),
            taskTabControl,
            taskProgressLabel,
            UIFactory.spacer(),
            claimAllBtn,
        ])

        let tCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("TaskCol"))
        tasksTable.addTableColumn(tCol)
        tasksTable.headerView = nil
        tasksTable.rowHeight = 36
        tasksTable.delegate = self
        tasksTable.dataSource = self
        let tasksScroll = NSScrollView()
        tasksScroll.documentView = tasksTable
        tasksScroll.hasVerticalScroller = true
        tasksScroll.borderType = .bezelBorder
        tasksScroll.heightAnchor.constraint(equalToConstant: 184).isActive = true

        // Notices section
        noticeCategoryPopup.controlSize = .small
        noticeCategoryPopup.target = self
        noticeCategoryPopup.action = #selector(noticeCategoryChanged(_:))
        loadMoreNoticesButton.target = self
        loadMoreNoticesButton.action = #selector(loadMoreNoticesClicked)
        loadMoreNoticesButton.isHidden = true
        let noticesHeader = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.label("系统公告与通知", size: 13, weight: .semibold),
            noticeCategoryPopup,
            UIFactory.spacer(),
            loadMoreNoticesButton,
        ])
        let nCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("NoticeCol"))
        noticesTable.addTableColumn(nCol)
        noticesTable.headerView = nil
        noticesTable.rowHeight = 52
        noticesTable.delegate = self
        noticesTable.dataSource = self
        let noticesScroll = NSScrollView()
        noticesScroll.documentView = noticesTable
        noticesScroll.hasVerticalScroller = true
        noticesScroll.borderType = .bezelBorder

        let stack = UIFactory.vStack(spacing: 10, alignment: .leading, views: [
            topRow,
            metaLabel,
            metricsRow,
            perfCard,
            sigRow,
            nickRow,
            UIFactory.divider(),
            tasksHeader,
            tasksScroll,
            noticesHeader,
            noticesScroll,
        ])
        for v in [topRow, metricsRow, perfCard, sigRow, nickRow, tasksHeader, tasksScroll, noticesHeader, noticesScroll] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        view.addAutoLayoutSubview(stack)
        stack.pinEdges(to: view, insets: .init(top: 18, left: 20, bottom: 18, right: 20))
    }

    private func bindStore() {
        store.didChange
            .filter { $0 == .auth || $0 == .accountInbox }
            .sink { [weak self] _ in self?.render() }
            .store(in: &cancellables)
    }

    private func rebuildTaskRows() {
        var rows: [TaskDisplayRow] = []
        switch activeTaskTab {
        case .daily:
            if let online = store.account.onlineTaskStatus, online.cfgFinishCount > 0 || online.awardMoney > 0 {
                rows.append(.onlineTask(online))
            }
            if let tree = store.account.onlineTreeStatus, tree.treeStatus != nil {
                rows.append(.onlineTree(tree))
            }
            for cur in store.account.taskCurStatuses {
                rows.append(.currentTask(cur))
            }
            for award in store.account.taskAwards {
                rows.append(.pendingAward(award))
            }

        case .season:
            var summaryParts: [String] = []
            if let score = store.account.seasonScoreInfo {
                summaryParts.append("赛季 Lv.\(score.curLevel)（积分 \(score.curScore)/\(max(score.curSubCfgScore, 1))）")
            }
            if let info = store.account.seasonTaskInfo {
                if info.curSeasonEndDays > 0 {
                    summaryParts.append("剩余 \(info.curSeasonEndDays) 天")
                }
                if info.curSeasonAwardCount > 0 {
                    summaryParts.append("可领 \(info.curSeasonAwardCount) 项")
                }
            }
            if !summaryParts.isEmpty {
                rows.append(.seasonSummary(summaryParts.joined(separator: " · ")))
            }
            for st in store.account.seasonTaskInfo?.taskInfos ?? [] {
                rows.append(.seasonTask(st))
            }
            for sc in store.account.seasonScoreInfo?.taskInfos ?? [] {
                rows.append(.seasonScoreTask(sc))
            }
            for sa in store.account.seasonAwards {
                rows.append(.seasonAward(sa))
            }

        case .logs:
            for item in store.account.taskAwardLogs {
                rows.append(.awardLog(item, isSeason: false))
            }
            for item in store.account.seasonAwardLogs {
                rows.append(.awardLog(item, isSeason: true))
            }
        }
        taskRows = rows
    }

    private func rebuildNoticeCategoryPopup() {
        var categories: [SystemNoticeCategory] = [.unknown]
        var titles: [String] = ["全部最近"]

        let totalUnread = store.account.noticeCategories.reduce(0) { $0 + $1.unreadCount }
        if totalUnread > 0 {
            titles[0] = "全部最近（\(totalUnread) 未读）"
        }

        if store.account.noticeCategories.isEmpty {
            for cat in SystemNoticeCategory.allCases where cat != .unknown {
                categories.append(cat)
                titles.append(cat.displayName)
            }
        } else {
            for item in store.account.noticeCategories {
                let cat = item.category
                guard cat != .unknown, !categories.contains(cat) else { continue }
                categories.append(cat)
                let unreadSuffix = item.unreadCount > 0 ? "（\(item.unreadCount) 未读）" : ""
                titles.append("\(item.displayName)\(unreadSuffix)")
            }
        }

        noticeFilterCategories = categories
        noticeCategoryPopup.removeAllItems()
        noticeCategoryPopup.addItems(withTitles: titles)
        if let idx = categories.firstIndex(of: store.account.selectedNoticeCategory) {
            noticeCategoryPopup.selectItem(at: idx)
        } else {
            noticeCategoryPopup.selectItem(at: 0)
        }
        loadMoreNoticesButton.isHidden = !(store.account.selectedNoticeCategory != .unknown && store.account.canLoadMoreNotices)
    }

    private func render() {
        nameLabel.stringValue = store.context.myNickname
        if let panel = store.context.myUserPanel {
            rankBadge.configure(text: panel.rankDisplay, color: StudioTheme.jade)
            let rtt = store.context.fgwStatus?.lastHeartbeatLatencyMs.map { String(format: " · RTT %.0fms", $0) } ?? ""
            metaLabel.stringValue = "UID \(panel.uid) · \(panel.statusDisplay)\(rtt) · 升降级：\(panel.upDownCondition.isEmpty ? "暂无" : panel.upDownCondition)"
            coinTile.setValue("\(panel.money)")
            qiliTile.setValue("\(panel.qili)")
        } else {
            rankBadge.configure(text: store.context.isConnectedFGW ? "在线" : "未登录", color: StudioTheme.secondaryText)
            metaLabel.stringValue = "UID \(store.context.myUID)"
        }

        if let vip = store.context.myVipInfo {
            vipTile.setValue(vip.summaryDisplay)
        } else if let panel = store.context.myUserPanel, !panel.memberEndDate.isEmpty {
            vipTile.setValue("会员至 \(panel.memberEndDate)")
        } else {
            vipTile.setValue("普通棋友")
        }

        let perf = PlayerPerformanceStats.compute(
            uid: store.context.myUID,
            panel: store.context.myUserPanel,
            recentGames: store.account.myRecentGames,
            maxGames: 20
        )
        perfRankProgressLabel.stringValue = "段位进度：\(perf.upDownCondition.isEmpty ? "暂无升降级条件" : perf.upDownCondition)"
        if perf.wins + perf.losses > 0 {
            perfSummaryLabel.stringValue = "\(perf.overallSummary) · \(perf.blackWhiteSummary)"
            perfTrendLabel.stringValue = "走势（新→旧）：\(perf.recentTrendString)"
        } else {
            perfSummaryLabel.stringValue = perf.lastPerf.isEmpty ? "近 20 局战绩：加载中或暂无对局记录" : "近期战绩：\(perf.lastPerf)"
            perfTrendLabel.stringValue = ""
        }

        rebuildTaskRows()
        rebuildNoticeCategoryPopup()

        let pendingCount = store.account.taskAwards.filter(\.canClaim).count
        let dailyClaimable = store.account.taskCurStatuses.filter(\.canClaim).count
        let onlineClaimable = (store.account.onlineTaskStatus?.canClaim == true) ? 1 : 0
        let ripeTree = (store.account.onlineTreeStatus?.isRipe == true) ? 1 : 0
        let seasonClaimable = (store.account.seasonTaskInfo?.taskInfos.filter(\.canClaim).count ?? 0) + store.account.seasonAwards.filter(\.canClaim).count
        let totalClaimable = pendingCount + dailyClaimable + onlineClaimable + ripeTree + seasonClaimable
        taskProgressLabel.stringValue = totalClaimable > 0
            ? "（可领 \(totalClaimable) 项）"
            : ""

        tasksTable.reloadData()
        noticesTable.reloadData()
    }

    @objc private func refreshAll() {
        Task {
            await store.account.refreshMyAccountPanel()
            await store.account.refreshTasksAndNotices()
            await store.account.refreshSeasonTasksAndLogs()
        }
    }

    @objc private func taskTabChanged(_ sender: NSSegmentedControl) {
        activeTaskTab = TaskTab(rawValue: sender.selectedSegment) ?? .daily
        if activeTaskTab != .daily {
            Task { await store.account.refreshSeasonTasksAndLogs() }
        }
        render()
    }

    @objc private func noticeCategoryChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < noticeFilterCategories.count else { return }
        let selected = noticeFilterCategories[idx]
        Task { await store.account.selectNoticeCategory(selected) }
    }

    @objc private func loadMoreNoticesClicked() {
        Task { await store.account.loadMoreSystemNotices() }
    }

    @objc private func renewToken() {
        Task { await store.refreshSessionToken() }
    }

    @objc private func saveSignature() {
        Task { await store.account.updateSignature(signatureField.stringValue) }
    }

    @objc private func fillRandomNick() {
        Task {
            if let nick = await store.account.fetchRandomNickname() {
                nickCheckField.stringValue = nick
            }
        }
    }

    @objc private func checkNickValid() {
        Task { await store.account.checkNicknameValid(nickCheckField.stringValue) }
    }

    @objc private func doCheckIn() {
        Task { await store.account.checkInDailyAward() }
    }

    @objc private func claimAll() {
        Task { await store.account.claimAllTaskAwards() }
    }

    @objc private func claimTaskRow(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < taskRows.count else { return }
        switch taskRows[row] {
        case .onlineTask:
            Task { await store.account.claimOnlineTaskAward() }
        case .onlineTree:
            Task { await store.account.claimOnlineTreeAward() }
        case .currentTask(let item):
            Task { await store.account.claimCurrentTaskAward(item) }
        case .pendingAward(let item):
            Task { await store.account.claimTaskAward(item) }
        case .seasonTask(let item):
            Task { await store.account.claimSeasonTaskAward(item) }
        case .seasonAward(let item):
            Task { await store.account.claimSeasonAwardItem(item) }
        case .seasonSummary, .seasonScoreTask, .awardLog:
            break
        }
    }

    @objc private func claimMailGoldClicked(_ sender: NSButton) {
        let notices = store.account.displayedSystemNotices
        let row = sender.tag
        guard row >= 0, row < notices.count else { return }
        Task { await store.account.claimMailGold(for: notices[row]) }
    }

    @objc private func markNoticeReadClicked(_ sender: NSButton) {
        let notices = store.account.displayedSystemNotices
        let row = sender.tag
        guard row >= 0, row < notices.count else { return }
        Task { await store.account.markNoticeRead(notices[row]) }
    }

    @objc private func deleteNoticeClicked(_ sender: NSButton) {
        let notices = store.account.displayedSystemNotices
        let row = sender.tag
        guard row >= 0, row < notices.count else { return }
        Task { await store.account.deleteSystemNotice(notices[row]) }
    }

    @objc private func logout() {
        Task {
            await store.disconnectSession()
            dismiss(nil)
        }
    }

    @objc private func closeSheet() {
        dismiss(nil)
    }
}

extension AccountSheetController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === tasksTable { return max(1, taskRows.count) }
        return max(1, store.account.displayedSystemNotices.count)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSView()
        if tableView === tasksTable {
            if taskRows.isEmpty {
                let emptyMsg: String
                switch activeTaskTab {
                case .daily: emptyMsg = "暂无进行中或待领取的每日任务奖励"
                case .season: emptyMsg = "暂无赛季任务或赛季待领奖励"
                case .logs: emptyMsg = "暂无历史任务奖励领取记录"
                }
                let lbl = UIFactory.label(emptyMsg, size: 12, color: StudioTheme.tertiaryText)
                cell.addAutoLayoutSubview(lbl)
                lbl.pinEdges(to: cell, insets: .init(top: 8, left: 8, bottom: 8, right: 8))
                return cell
            }
            var views: [NSView] = []
            switch taskRows[row] {
            case .onlineTask(let status):
                let progressText = status.canClaim
                    ? "已达标 · 可领取"
                    : "进度 \(status.curFinishCount)/\(status.cfgFinishCount)"
                views.append(UIFactory.label("[在线时长] 第 \(max(1, status.curSubID)) 阶段（\(progressText)）", size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                if status.awardMoney > 0 {
                    views.append(UIFactory.label("+\(status.awardMoney) 狐币", size: 12, weight: .bold, color: status.canClaim ? StudioTheme.amber : StudioTheme.secondaryText, monospacedDigits: true))
                }
                if status.canClaim {
                    let btn = UIFactory.button(title: "领取", prominent: true, controlSize: .mini, target: self, action: #selector(claimTaskRow(_:)))
                    btn.tag = row
                    views.append(btn)
                }

            case .onlineTree(let tree):
                let ts = tree.treeStatus
                let amount = ts?.awardMoney ?? 0
                let statusText: String
                if tree.isRipe {
                    statusText = "已成熟 · 可领取"
                } else if let rem = ts?.remainingTime, rem > 0 {
                    statusText = "剩余 \(rem / 60) 分 \(rem % 60) 秒"
                } else {
                    statusText = tree.waitingWords.isEmpty ? "成长中" : tree.waitingWords
                }
                let title = tree.briefDesc.isEmpty ? "发财树（\(statusText)）" : "发财树 · \(tree.briefDesc)（\(statusText)）"
                views.append(UIFactory.label(title, size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                if amount > 0 {
                    views.append(UIFactory.label("+\(amount) 狐币", size: 12, weight: .bold, color: tree.isRipe ? StudioTheme.amber : StudioTheme.secondaryText, monospacedDigits: true))
                }
                if tree.isRipe {
                    let btn = UIFactory.button(title: "领取", prominent: true, controlSize: .mini, target: self, action: #selector(claimTaskRow(_:)))
                    btn.tag = row
                    views.append(btn)
                }

            case .currentTask(let item):
                let name = item.taskName.isEmpty ? "每日任务 #\(item.taskID)" : item.taskName
                views.append(UIFactory.label("[任务] \(name)", size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                views.append(UIFactory.label(item.statusDisplay, size: 11, weight: .semibold, color: item.canClaim ? StudioTheme.jade : StudioTheme.secondaryText, monospacedDigits: true))
                if item.canClaim {
                    let btn = UIFactory.button(title: "领取", prominent: true, controlSize: .mini, target: self, action: #selector(claimTaskRow(_:)))
                    btn.tag = row
                    views.append(btn)
                }

            case .pendingAward(let item):
                let titleText = item.awardDescription.isEmpty
                    ? "待领奖励 #\(item.taskID) · \(item.awardTypeDisplay)"
                    : item.awardDescription
                let amountText = item.awardAmount > 0 ? "+\(item.awardAmount) \(item.awardTypeDisplay)" : item.awardTypeDisplay
                views.append(UIFactory.label("[奖励] \(titleText)（\(item.statusDisplay)）", size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                views.append(UIFactory.label(amountText, size: 12, weight: .bold, color: item.canClaim ? StudioTheme.amber : StudioTheme.secondaryText, monospacedDigits: true))
                if item.canClaim {
                    let btn = UIFactory.button(title: "领取", prominent: true, controlSize: .mini, target: self, action: #selector(claimTaskRow(_:)))
                    btn.tag = row
                    views.append(btn)
                }

            case .seasonSummary(let summary):
                views.append(UIFactory.label(summary, size: 12, weight: .semibold, color: StudioTheme.indigo))
                views.append(UIFactory.spacer())

            case .seasonTask(let item):
                let name = item.taskName.isEmpty ? "赛季任务 #\(item.taskID)" : item.taskName
                views.append(UIFactory.label("[赛季] \(name)", size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                views.append(UIFactory.label(item.statusDisplay, size: 11, weight: .semibold, color: item.canClaim ? StudioTheme.jade : StudioTheme.secondaryText, monospacedDigits: true))
                if item.canClaim {
                    let btn = UIFactory.button(title: "领取", prominent: true, controlSize: .mini, target: self, action: #selector(claimTaskRow(_:)))
                    btn.tag = row
                    views.append(btn)
                }

            case .seasonScoreTask(let item):
                let name = item.taskName.isEmpty ? "赛季积分任务 #\(item.taskID)" : item.taskName
                let scoreText = item.scoreCount > 0 ? "+\(item.scoreCount) 分" : ""
                views.append(UIFactory.label("[积分] \(name)", size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                if !scoreText.isEmpty {
                    views.append(UIFactory.label(scoreText, size: 11, weight: .bold, color: StudioTheme.amber, monospacedDigits: true))
                }
                views.append(UIFactory.label(item.statusDisplay, size: 11, color: StudioTheme.secondaryText, monospacedDigits: true))

            case .seasonAward(let item):
                let titleText = item.awardDescription.isEmpty
                    ? "赛季奖励 #\(item.awardID) · \(item.awardTypeDisplay)"
                    : item.awardDescription
                let amountText = item.awardAmount > 0 ? "+\(item.awardAmount) \(item.awardTypeDisplay)" : item.awardTypeDisplay
                views.append(UIFactory.label("[赛季奖励] \(titleText)", size: 12, weight: .medium))
                views.append(UIFactory.spacer())
                views.append(UIFactory.label(amountText, size: 12, weight: .bold, color: item.canClaim ? StudioTheme.amber : StudioTheme.secondaryText, monospacedDigits: true))
                if item.canClaim {
                    let btn = UIFactory.button(title: "领取", prominent: true, controlSize: .mini, target: self, action: #selector(claimTaskRow(_:)))
                    btn.tag = row
                    views.append(btn)
                }

            case .awardLog(let item, let isSeason):
                let tag = isSeason ? "[赛季记录]" : "[领取记录]"
                let titleText = item.awardDescription.isEmpty
                    ? "任务 #\(item.taskID) · \(item.awardTypeDisplay)"
                    : item.awardDescription
                let amountText = item.awardAmount > 0 ? "+\(item.awardAmount) \(item.awardTypeDisplay)" : item.awardTypeDisplay
                views.append(UIFactory.label("\(tag) \(titleText)", size: 12, weight: .regular))
                views.append(UIFactory.spacer())
                views.append(UIFactory.label("\(amountText) · \(item.statusDisplay)", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true))
            }
            let rowView = UIFactory.hStack(spacing: 8, alignment: .centerY, views: views)
            cell.addAutoLayoutSubview(rowView)
            rowView.pinEdges(to: cell, insets: .init(top: 5, left: 8, bottom: 5, right: 8))
            return cell
        }

        let notices = store.account.displayedSystemNotices
        if notices.isEmpty {
            let lbl = UIFactory.label("暂无系统公告", size: 12, color: StudioTheme.tertiaryText)
            cell.addAutoLayoutSubview(lbl)
            lbl.pinEdges(to: cell, insets: .init(top: 8, left: 8, bottom: 8, right: 8))
            return cell
        }
        let notice = notices[row]
        let prefix = notice.isUnread ? "● " : ""
        let titleText = notice.typeName.isEmpty ? "系统通知 #\(notice.noticeID)" : notice.typeName
        let title = UIFactory.label("\(prefix)\(titleText)", size: 12, weight: notice.isUnread ? .bold : .semibold, color: notice.isUnread ? StudioTheme.indigo : StudioTheme.primaryText)
        let body = UIFactory.label(notice.content, size: 11, color: StudioTheme.secondaryText, lines: 2)
        let textStack = UIFactory.vStack(spacing: 2, alignment: .leading, views: [title, body])

        var actionViews: [NSView] = []
        let goldBtn = UIFactory.button(title: "领狐币", controlSize: .mini, tint: StudioTheme.amber, target: self, action: #selector(claimMailGoldClicked(_:)))
        goldBtn.tag = row
        actionViews.append(goldBtn)
        if notice.isUnread {
            let readBtn = UIFactory.button(title: "已读", controlSize: .mini, target: self, action: #selector(markNoticeReadClicked(_:)))
            readBtn.tag = row
            actionViews.append(readBtn)
        }
        let delBtn = UIFactory.button(title: "删除", destructive: true, controlSize: .mini, target: self, action: #selector(deleteNoticeClicked(_:)))
        delBtn.tag = row
        actionViews.append(delBtn)

        let rowView = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [textStack, UIFactory.spacer()] + actionViews)
        cell.addAutoLayoutSubview(rowView)
        rowView.pinEdges(to: cell, insets: .init(top: 4, left: 8, bottom: 4, right: 8))
        return cell
    }
}
