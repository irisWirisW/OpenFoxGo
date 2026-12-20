import AppKit
import YehuGoKit

@MainActor
final class AccountStore {
    let context: AppContext
    private var sessionGeneration: UInt64 = 0
    var homeTaskRedPoint: FetchTaskRedPointResponse?
    // MARK: - Account & Inbox
    var taskAwards: [TaskAwardItem] = []
    var taskCurStatuses: [TaskCurStatusItem] = []
    var onlineTaskStatus: TaskOnlineCurStatus?
    var onlineTreeStatus: AppOnlineTreeStatusResponse?
    var taskAwardLogs: [TaskAwardItem] = []
    var seasonTaskInfo: FetchSeasonTaskInfoResponse?
    var seasonScoreInfo: FetchSeasonScoreTaskInfoResponse?
    var seasonAwards: [TaskAwardItem] = []
    var seasonAwardLogs: [TaskAwardItem] = []
    var systemNotices: [SystemNoticeItem] = []
    var noticeCategories: [NoticeTotalCategoryItem] = []
    var selectedNoticeCategory: SystemNoticeCategory = .unknown
    var categorizedNotices: [SystemNoticeItem] = []
    var canLoadMoreNotices: Bool = false
    var lobbyAnnouncement: String = ""
    var unreadTaskCount: Int32 = 0
    var myRecentGames: [ChessBookSummary] = []

    var displayedSystemNotices: [SystemNoticeItem] {
        selectedNoticeCategory == .unknown ? systemNotices : categorizedNotices
    }

    /// Unified bottom-left account badge count matching every actionable item inside AccountSheetController:
    /// pending task awards + completed daily tasks (`20028:1010`) + online task (`20028:1012`) + ripe online tree (`20028:1021`) + claimable season awards + unread system notices.
    var accountInboxBadgeCount: Int32 {
        let pendingAwards = taskAwards.filter(\.canClaim).count
        let claimableDaily = taskCurStatuses.filter(\.canClaim).count
        let claimableOnline = (onlineTaskStatus?.canClaim == true) ? 1 : 0
        let ripeTree = (onlineTreeStatus?.isRipe == true) ? 1 : 0
        let claimableSeason = max(
            Int(seasonTaskInfo?.curSeasonAwardCount ?? 0),
            (seasonTaskInfo?.taskInfos.filter(\.canClaim).count ?? 0) + seasonAwards.filter(\.canClaim).count
        )
        let unreadNotices = max(
            systemNotices.filter(\.isUnread).count,
            Int(noticeCategories.reduce(0) { $0 + $1.unreadCount })
        )
        let base = pendingAwards + claimableDaily + claimableOnline + ripeTree + claimableSeason + unreadNotices
        if base == 0, homeTaskRedPoint?.showRedPoint == true {
            return 1
        }
        return Int32(base)
    }

    var accountInboxBadgeTooltip: String {
        var parts: [String] = []
        let pendingAwards = taskAwards.filter(\.canClaim).count
        let claimableDaily = taskCurStatuses.filter(\.canClaim).count
        let claimableOnline = (onlineTaskStatus?.canClaim == true) ? 1 : 0
        let ripeTree = (onlineTreeStatus?.isRipe == true) ? 1 : 0
        let claimableSeason = max(
            Int(seasonTaskInfo?.curSeasonAwardCount ?? 0),
            (seasonTaskInfo?.taskInfos.filter(\.canClaim).count ?? 0) + seasonAwards.filter(\.canClaim).count
        )
        let unreadNotices = max(
            systemNotices.filter(\.isUnread).count,
            Int(noticeCategories.reduce(0) { $0 + $1.unreadCount })
        )
        if pendingAwards > 0 { parts.append("待领奖励 \(pendingAwards)") }
        if claimableDaily > 0 { parts.append("可领任务 \(claimableDaily)") }
        if claimableOnline > 0 { parts.append("在线任务可领") }
        if ripeTree > 0 { parts.append("发财树可领") }
        if claimableSeason > 0 { parts.append("赛季奖励 \(claimableSeason)") }
        if unreadNotices > 0 { parts.append("未读通知 \(unreadNotices)") }
        if parts.isEmpty, let rp = homeTaskRedPoint, rp.showRedPoint {
            parts.append(rp.content.isEmpty ? "首页任务红点提示" : rp.content)
        }
        return parts.isEmpty ? "个人中心" : parts.joined(separator: " · ")
    }

    init(context: AppContext) {
        self.context = context
    }

    func endOnlineSession() {
        sessionGeneration &+= 1
        lobbyAnnouncement = ""
        homeTaskRedPoint = nil
        context.myUserPanel = nil
        context.myVipInfo = nil
        taskAwards = []
        taskCurStatuses = []
        onlineTaskStatus = nil
        onlineTreeStatus = nil
        taskAwardLogs = []
        seasonTaskInfo = nil
        seasonScoreInfo = nil
        seasonAwards = []
        seasonAwardLogs = []
        systemNotices = []
        noticeCategories = []
        selectedNoticeCategory = .unknown
        categorizedNotices = []
        canLoadMoreNotices = false
        unreadTaskCount = 0
        myRecentGames = []
    }

    func handlePush(_ event: FGWPushEvent) {
        switch event {
        case .gameMoneyChange(let mc):
            if mc.uid == context.myUID || mc.uid == 0 {
                if context.myUserPanel != nil {
                    context.myUserPanel?.money = mc.totalMoney
                }
                let sign = mc.changeMoney >= 0 ? "+" : ""
                context.appendLog("野狐币变动：\(sign)\(mc.changeMoney)，当前余额 \(mc.totalMoney)")
                context.notify(.accountInbox)
            }

        case .userInfoUpdate(let info):
            if info.uid == context.myUID || info.uid == 0 {
                if let money = info.money, context.myUserPanel != nil {
                    context.myUserPanel?.money = money
                }
                if let newGrade = info.grade, context.myUserPanel != nil {
                    let oldGrade = context.myUserPanel?.grade ?? newGrade
                    context.myUserPanel?.grade = newGrade
                    if newGrade != oldGrade {
                        context.showToast("段位更新：\(FoxRankFormatter.formatGrade(Int(newGrade)))")
                    }
                }
                context.appendLog("账号资料同步：money=\(info.money.map(String.init) ?? "-") grade=\(info.grade.map { FoxRankFormatter.formatGrade(Int($0)) } ?? "-")")
                context.notify(.accountInbox)
            }

        case .taskAwardCount:
            Task { await self.refreshTasksAndNotices() }

        case .taskOnlineStatus(let onlineStatus):
            context.appendLog("在线任务/发财树推送：msg=\(onlineStatus.messageID) status=\(onlineStatus.status) award=\(onlineStatus.awardMoney)")
            if onlineStatus.messageID == TaskMessageID.appOnlineTreeStatusNotify.rawValue, onlineStatus.status == 1 {
                context.showToast("发财树奖励已成熟，可前往个人中心领取")
            }
            Task { await self.refreshTasksAndNotices() }

        case .taskAwardNotify(let notify):
            let msg = notify.message.isEmpty ? "任务 #\(notify.taskID) 已达成，可前往个人中心领取奖励" : notify.message
            context.appendLog("任务达成推送：tid=\(notify.taskID) type=\(notify.notifyType) count=\(notify.finishCount) msg=\(notify.message)")
            context.showToast(msg)
            Task { await self.refreshTasksAndNotices() }

        case .roomVoteRebate(let rebate):
            if rebate.isTriggerRebate, rebate.vipRebateMoney > 0 {
                let text = "触发赛季竞猜返利：+\(rebate.vipRebateMoney) 狐币（赛季 \(rebate.seasonKey)）"
                context.appendLog(text)
                context.showToast(text)
                Task { await self.refreshMyAccountPanel() }
            }

        case .systemNoticePush(let push):
            context.showToast("收到\(push.noticeTypeDisplay)（\(push.unreadCount) 条未读）")
            Task { await self.refreshTasksAndNotices() }

        case .registerAwardMoney(let award):
            let desc = award.desc.isEmpty ? "收到奖励 \(award.money) 狐币" : award.desc
            context.appendLog("注册/系统赠送狐币推送：money=\(award.money) desc=\(award.desc)")
            context.showToast(desc)
            Task { await self.refreshMyAccountPanel() }

        case .flyCutterRoomScore(let score):
            context.appendLog("飞刀房间积分更新：winner=\(score.winnerUID) score=\(score.score)/\(score.gameLimit)")

        case .enterFlyCutterRoomSfx(let sfx):
            let nick = sfx.userInfo?.nickname ?? "UID \(sfx.userInfo?.uid ?? 0)"
            context.appendLog("飞刀房入场播报：\(nick) (rank=\(sfx.supportRankOrder))")

        case .roomChampionScore(let score):
            context.appendLog("棋神争霸积分更新：胜方 \(score.winnerUID) (\(score.winnerScore)) vs 负方 \(score.loserUID) (\(score.loserScore))")

        case .lobbyBroadcast(let notice):
            if !notice.content.isEmpty {
                lobbyAnnouncement = notice.content
                context.notify(.accountInbox)
            }
        default:
            break
        }
    }

    // MARK: - Account Panel, Tasks, Check-In & Notices

    func refreshMyAccountPanel() async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        let uid = context.myUID
        async let panelTask = try? context.sdk.social.fetchUserInfoPanel(targetUID: uid)
        async let vipTask = try? context.sdk.account.fetchVipInfo()
        async let gamesTask = try? context.sdk.httpClient.fetchChessBookList(
            category: .playerGames,
            count: 20,
            srcUID: uid,
            dstUID: uid,
            token: context.myToken
        )
        let (panel, vip, games) = await (panelTask, vipTask, gamesTask)
        guard generation == sessionGeneration, uid == context.myUID, context.isConnectedFGW else { return }
        if let panel {
            context.myUserPanel = panel
        }
        if let vip {
            context.myVipInfo = vip
        }
        if let games {
            myRecentGames = games
        }
        context.notify(.auth, .accountInbox)
    }

    func updateSignature(_ text: String) async {
        guard context.isConnectedFGW else { return }
        do {
            let resp = try await context.sdk.social.updateUserSignature(uid: context.myUID, signature: text)
            context.showToast(resp.result == 0 ? "个性签名已更新" : resp.resultDesc, isError: resp.result != 0)
            await refreshMyAccountPanel()
        } catch {
            context.showToast("更新签名失败：\(error.localizedDescription)", isError: true)
        }
    }

    func refreshTasksAndNotices() async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        let uid = context.myUID
        async let tasksTask = try? context.sdk.account.fetchTaskAwardList(uid: uid)
        async let curTasksTask = try? context.sdk.account.fetchTaskCurStatusList(uid: uid)
        async let onlineStatusTask = try? context.sdk.account.fetchTaskOnlineCurStatus(uid: uid)
        async let onlineTreeTask = try? context.sdk.account.fetchAppOnlineTreeStatus(uid: uid, treeType: .facai)
        async let noticesTask = try? context.sdk.account.fetchRecentSystemNotices(markRead: false)
        async let categoriesTask = try? context.sdk.account.fetchSystemNoticeCategories(uid: uid)
        async let redPointTask = try? context.sdk.homePage.fetchTaskRedPoint()

        let (tasks, cur, online, tree, notices, categories, rp) = await (
            tasksTask, curTasksTask, onlineStatusTask, onlineTreeTask, noticesTask, categoriesTask, redPointTask
        )
        guard generation == sessionGeneration, uid == context.myUID, context.isConnectedFGW else { return }
        if let tasks {
            taskAwards = tasks.awards
        }
        if let cur {
            taskCurStatuses = cur.tasks
        }
        if let online, online.result == 0 {
            onlineTaskStatus = online.onlineStatus
        }
        if let tree, tree.result == 0 {
            onlineTreeStatus = tree
        }
        if let notices {
            systemNotices = notices.notices
        }
        if let categories, categories.result == 0 {
            noticeCategories = categories.categories
        }
        if let rp, rp.result == 0 {
            homeTaskRedPoint = rp
        }
        if selectedNoticeCategory != .unknown {
            await loadCategoryNotices(selectedNoticeCategory, reset: true)
            guard generation == sessionGeneration else { return }
        }
        unreadTaskCount = accountInboxBadgeCount
        context.notify(.accountInbox)
    }

    func refreshSeasonTasksAndLogs() async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        let uid = context.myUID
        async let seasonInfoTask = try? context.sdk.account.fetchSeasonTaskInfo(uid: uid)
        async let seasonScoreTask = try? context.sdk.account.fetchSeasonScoreTaskInfo(uid: uid)
        async let seasonAwardTask = try? context.sdk.account.fetchSeasonAwardList(uid: uid, curPage: 0, pageCount: 20)
        async let taskLogsTask = try? context.sdk.account.fetchTaskAwardLogList(uid: uid, curPage: 0, pageCount: 20)
        async let seasonLogsTask = try? context.sdk.account.fetchSeasonAwardLogList(uid: uid, curPage: 0, pageCount: 20)

        let (sInfo, sScore, sAwards, tLogs, sLogs) = await (
            seasonInfoTask, seasonScoreTask, seasonAwardTask, taskLogsTask, seasonLogsTask
        )
        guard generation == sessionGeneration, uid == context.myUID, context.isConnectedFGW else { return }
        if let sInfo, sInfo.result == 0 {
            seasonTaskInfo = sInfo
        }
        if let sScore, sScore.result == 0 {
            seasonScoreInfo = sScore
        }
        if let sAwards, sAwards.result == 0 {
            seasonAwards = sAwards.awards
        }
        if let tLogs, tLogs.result == 0 {
            taskAwardLogs = tLogs.awards
        }
        if let sLogs, sLogs.result == 0 {
            seasonAwardLogs = sLogs.awards
        }
        unreadTaskCount = accountInboxBadgeCount
        context.notify(.accountInbox)
    }

    func claimOnlineTaskAward() async {
        guard context.isConnectedFGW else { return }
        do {
            let resp = try await context.sdk.account.claimTaskOnlineAward(uid: context.myUID)
            if resp.result == 0 {
                onlineTaskStatus = resp.onlineStatus
                context.showToast("已领取在线时长任务奖励")
            } else {
                context.showToast("领取在线任务失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .task))", isError: true)
            }
            await refreshTasksAndNotices()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取在线任务失败：\(error.localizedDescription)", isError: true)
        }
    }

    func claimSeasonTaskAward(_ item: SeasonTaskInfo) async {
        guard context.isConnectedFGW, item.canClaim else { return }
        do {
            let billIDs = item.taskBillID != 0 ? [item.taskBillID] : []
            let resp = try await context.sdk.account.claimCurrentSeasonAwards(uid: context.myUID, taskBillIDs: billIDs)
            if resp.result == 0 {
                context.showToast("已领取赛季任务「\(item.taskName)」奖励")
            } else {
                context.showToast(resp.desc.isEmpty ? "领取赛季任务失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .task))" : resp.desc, isError: true)
            }
            await refreshSeasonTasksAndLogs()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取赛季任务失败：\(error.localizedDescription)", isError: true)
        }
    }

    func claimSeasonAwardItem(_ item: TaskAwardItem) async {
        guard context.isConnectedFGW, item.canClaim else { return }
        do {
            let resp = try await context.sdk.account.claimAllSeasonAwards(uid: context.myUID, awardIDs: [item.awardID])
            if resp.result == 0 {
                context.showToast("已领取赛季奖励 #\(item.awardID)")
            } else {
                context.showToast(resp.desc.isEmpty ? "领取赛季奖励失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .task))" : resp.desc, isError: true)
            }
            await refreshSeasonTasksAndLogs()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取赛季奖励失败：\(error.localizedDescription)", isError: true)
        }
    }

    func selectNoticeCategory(_ category: SystemNoticeCategory) async {
        selectedNoticeCategory = category
        if category == .unknown {
            categorizedNotices = []
            canLoadMoreNotices = false
            context.notify(.accountInbox)
            return
        }
        await loadCategoryNotices(category, reset: true)
    }

    func loadMoreSystemNotices() async {
        guard selectedNoticeCategory != .unknown, canLoadMoreNotices else { return }
        await loadCategoryNotices(selectedNoticeCategory, reset: false)
    }

    private func loadCategoryNotices(_ category: SystemNoticeCategory, reset: Bool) async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        let uid = context.myUID
        let pageSize: Int32 = 20
        let lastID: Int64 = reset ? 0 : (categorizedNotices.last?.noticeID ?? 0)
        do {
            let resp = try await context.sdk.account.fetchSystemNoticeList(
                uid: uid,
                category: category,
                lastNoticeID: lastID,
                limit: pageSize
            )
            guard generation == sessionGeneration, uid == context.myUID, selectedNoticeCategory == category else { return }
            if reset {
                categorizedNotices = resp.notices
            } else {
                let existingIDs = Set(categorizedNotices.map(\.noticeID))
                let appended = resp.notices.filter { !existingIDs.contains($0.noticeID) }
                categorizedNotices.append(contentsOf: appended)
            }
            canLoadMoreNotices = resp.notices.count >= Int(pageSize)
            context.notify(.accountInbox)
        } catch {
            context.appendLog("拉取分类通知失败：\(error.localizedDescription)")
        }
    }

    func claimTaskAward(_ item: TaskAwardItem) async {
        guard context.isConnectedFGW else { return }
        do {
            let resp = try await context.sdk.account.claimTaskAward(uid: context.myUID, awardID: item.awardID)
            if resp.result == 0 {
                context.showToast("已领取奖励 #\(item.awardID)")
            } else {
                context.showToast(resp.desc.isEmpty ? "领取失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .task))" : resp.desc, isError: true)
            }
            await refreshTasksAndNotices()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取奖励失败：\(error.localizedDescription)", isError: true)
        }
    }

    func claimCurrentTaskAward(_ item: TaskCurStatusItem) async {
        guard context.isConnectedFGW, item.canClaim else { return }
        do {
            let billIDs = item.taskBillID != 0 ? [item.taskBillID] : []
            let resp = try await context.sdk.account.claimAllCurrentTaskAwards(uid: context.myUID, taskBillIDs: billIDs)
            if resp.result == 0 {
                context.showToast("已领取每日任务「\(item.taskName)」奖励")
            } else {
                context.showToast(resp.desc.isEmpty ? "领取失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .task))" : resp.desc, isError: true)
            }
            await refreshTasksAndNotices()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取每日任务奖励失败：\(error.localizedDescription)", isError: true)
        }
    }

    func claimOnlineTreeAward() async {
        guard context.isConnectedFGW else { return }
        do {
            let resp = try await context.sdk.account.claimAppOnlineTreeAward(uid: context.myUID, treeType: .facai)
            if resp.result == 0 {
                let extra = resp.awardMoney > 0 ? "（+\(resp.awardMoney) 狐币）" : ""
                context.showToast("已领取发财树奖励\(extra)")
            } else {
                context.showToast(resp.awardDesc.isEmpty ? "发财树领取失败：\(FoxRoomErrorFormatter.describe(resp.result, domain: .task))" : resp.awardDesc, isError: true)
            }
            await refreshTasksAndNotices()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取发财树失败：\(error.localizedDescription)", isError: true)
        }
    }

    func claimAllTaskAwards() async {
        guard context.isConnectedFGW else { return }
        let generation = sessionGeneration
        var claimedParts: [String] = []
        do {
            let claimableAwardIDs = taskAwards.filter(\.canClaim).map(\.awardID).filter { $0 != 0 }
            if !claimableAwardIDs.isEmpty {
                let resp = try await context.sdk.account.claimAllTaskAwards(uid: context.myUID, awardIDs: claimableAwardIDs)
                guard generation == sessionGeneration else { return }
                if resp.result == 0, !resp.awardIDs.isEmpty {
                    claimedParts.append("\(resp.awardIDs.count) 项待领奖励")
                }
            }
            let claimableBillIDs = taskCurStatuses.filter(\.canClaim).map(\.taskBillID).filter { $0 != 0 }
            if !claimableBillIDs.isEmpty {
                let resp = try await context.sdk.account.claimAllCurrentTaskAwards(uid: context.myUID, taskBillIDs: claimableBillIDs)
                guard generation == sessionGeneration else { return }
                if resp.result == 0 {
                    claimedParts.append("\(claimableBillIDs.count) 项每日任务")
                }
            }
            if onlineTaskStatus?.canClaim == true {
                let resp = try await context.sdk.account.claimTaskOnlineAward(uid: context.myUID)
                guard generation == sessionGeneration else { return }
                if resp.result == 0 {
                    claimedParts.append("在线时长任务")
                }
            }
            if onlineTreeStatus?.isRipe == true {
                let resp = try await context.sdk.account.claimAppOnlineTreeAward(uid: context.myUID, treeType: .facai)
                guard generation == sessionGeneration else { return }
                if resp.result == 0 {
                    claimedParts.append("发财树")
                }
            }
            let claimableSeasonBillIDs = (seasonTaskInfo?.taskInfos ?? []).filter(\.canClaim).map(\.taskBillID).filter { $0 != 0 }
            if !claimableSeasonBillIDs.isEmpty {
                let resp = try await context.sdk.account.claimCurrentSeasonAwards(uid: context.myUID, taskBillIDs: claimableSeasonBillIDs)
                guard generation == sessionGeneration else { return }
                if resp.result == 0 {
                    claimedParts.append("\(claimableSeasonBillIDs.count) 项赛季任务")
                }
            }
            let claimableSeasonAwardIDs = seasonAwards.filter(\.canClaim).map(\.awardID).filter { $0 != 0 }
            if !claimableSeasonAwardIDs.isEmpty {
                let resp = try await context.sdk.account.claimAllSeasonAwards(uid: context.myUID, awardIDs: claimableSeasonAwardIDs)
                guard generation == sessionGeneration else { return }
                if resp.result == 0 {
                    claimedParts.append("\(claimableSeasonAwardIDs.count) 项赛季奖励")
                }
            }
            if claimedParts.isEmpty {
                context.showToast("当前没有可领取的任务奖励")
            } else {
                context.showToast("已一键领取：" + claimedParts.joined(separator: " + "))
            }
            await refreshTasksAndNotices()
            await refreshSeasonTasksAndLogs()
            await refreshMyAccountPanel()
        } catch {
            context.showToast("领取奖励失败：\(error.localizedDescription)", isError: true)
        }
    }

    func claimMailGold(for notice: SystemNoticeItem) async {
        guard context.myUID > 0, !context.myToken.isEmpty else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.httpClient.claimMailGold(uid: context.myUID, token: context.myToken, msgID: notice.noticeID)
            if resp.result == 0 {
                let left = resp.leftNum.map { "（剩余 \($0) 份）" } ?? ""
                context.showToast("已领取邮件附件狐币\(left)")
                await refreshMyAccountPanel()
                await refreshTasksAndNotices()
            } else {
                context.showToast("邮件领取失败：\(FoxRoomErrorFormatter.describe(Int32(resp.result), domain: .notice))", isError: true)
            }
        } catch {
            context.showToast("领取邮件狐币失败：\(error.localizedDescription)", isError: true)
        }
    }

    func fetchRandomNickname() async -> String? {
        do {
            let resp = try await context.sdk.httpClient.fetchRandomNickname()
            if let nick = resp.nickname, !nick.isEmpty {
                return nick
            }
            context.showToast("获取随机昵称失败：\(FoxRoomErrorFormatter.describe(Int32(resp.result), domain: .auth))", isError: true)
            return nil
        } catch {
            context.showToast("获取随机昵称失败：\(error.localizedDescription)", isError: true)
            return nil
        }
    }

    func checkNicknameValid(_ username: String) async {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            context.showToast("请先输入要校验的昵称", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.httpClient.checkNameValid(username: trimmed)
            if resp.isAvailable {
                context.showToast("昵称「\(trimmed)」可用")
            } else {
                context.showToast(resp.resultDesc ?? "昵称「\(trimmed)」不可用：\(FoxRoomErrorFormatter.describe(Int32(resp.result), domain: .auth))", isError: true)
            }
        } catch {
            context.showToast("昵称校验失败：\(error.localizedDescription)", isError: true)
        }
    }

    func checkInDailyAward() async {
        guard context.myUID > 0, !context.myToken.isEmpty else {
            context.showToast("请先登录野狐账号", isError: true)
            return
        }
        do {
            let resp = try await context.sdk.httpClient.checkLoginAward(uid: context.myUID, token: context.myToken)
            if resp.isSuccess {
                let msg = (resp.resultDesc?.isEmpty == false) ? resp.resultDesc! : "每日签到成功"
                context.showToast(msg, isError: false)
                await refreshTasksAndNotices()
                await refreshMyAccountPanel()
            } else {
                context.showToast("签到失败：\(resp.friendlyMessage)", isError: true)
            }
        } catch {
            context.showToast("签到失败：\(error.localizedDescription)", isError: true)
        }
    }

    func markNoticeRead(_ notice: SystemNoticeItem) async {
        guard context.isConnectedFGW else { return }
        do {
            try await context.sdk.account.markSystemNoticeRead(uid: context.myUID, noticeID: notice.noticeID)
            context.showToast("已标记为已读")
        } catch {
            context.showToast("标记已读失败：\(error.localizedDescription)", isError: true)
        }
        await refreshTasksAndNotices()
    }

    func deleteSystemNotice(_ notice: SystemNoticeItem) async {
        guard context.isConnectedFGW else { return }
        do {
            let code = try await context.sdk.account.deleteSystemNotice(uid: context.myUID, noticeID: notice.noticeID)
            if code == 0 {
                context.showToast("已删除该系统通知")
            } else {
                context.showToast("删除通知失败：\(FoxRoomErrorFormatter.describe(code, domain: .notice))", isError: true)
            }
        } catch {
            context.showToast("删除通知失败：\(error.localizedDescription)", isError: true)
        }
        await refreshTasksAndNotices()
    }
}
