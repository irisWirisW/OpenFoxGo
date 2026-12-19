# OpenFoxGo / YehuGoKit 全链路消息处理审计报告

> 审计基准：`YehuGoKit` + `Sources/OpenFoxGo` + 真机运行日志 `~/Library/Logs/YehuGoKit/yehugokit.log`  
> 审计日期：2026-12-20

---

## 1. 审计结论总览

OpenFoxGo 当前通过 **4 条传输通道** 与野狐服务器交互：FGW TCP 网关（主业务 + 实时推送）、Legacy PC Chat TCP（大厅公共聊天 + `20010` 老版直播室聊天）、Legacy Transit TCP（老版 `20010` 房间押分）、以及 HTTP/HTTPS CGI（登录、动态配置、棋谱、绝艺报告、拍照识谱等）。

**核心结论：主对弈、主观战、匹配邀请、房间聊天、私信、大厅在线人数、账号面板等核心链路已基本闭环，但并未达到“100% 所有消息都正确处理”**。审计共发现 **4 类明确缺陷/漏接**、**若干半闭环/仅日志消息**，以及 **19 个协议已定义但未注册解码器的 Notify ID**。

### 1.1 各通道消息覆盖统计

| 传输通道 | 协议定义范围 | 已解码 / 已接入 | 完整闭环 | 半闭环 / 仅日志 | 缺陷 / 漏转发 / 漏解码 | 主动排除（范围外） |
|---|---|---:|---:|---:|---:|---:|
| **FGW Push (`FGWPushEvent`)** | 77 个枚举分支（75 类推送 + `rawEnvelope` + `disconnected`） | 77 | 61 | 6 | **8**（6 路由断链 + 1 覆盖 Bug + 1 `rawEnvelope` 分片丢包） | 2 (`luckyBox`, `lotteryJackpot`) |
| **FGW 协议 `*Notify` 枚举未注册解码** | 分布于 7 个协议文件 | 0 | 0 | 0 | **19 个 Notify ID**（落入 `rawEnvelope`） | — |
| **PCChat TCP (`OLD_CHAT_IP:8010`)** | 12 个 `PCChatMessageID`（含 4 个下行推送/回包） | 9 | 9 | 0 | **3 个下行帧未解码**（实测日志中 `26013` 出现 13 次） | 0 |
| **Legacy Transit TCP (`OLD_TRANSIT_IP:8010`)** | 4 个外层帧 + 12 个内层逻辑 ID | 10 | 8 | 2 | 2 对逻辑 ID 仅声明未封装（`BetRatio`、`BetFeeConfig`） | 0 |
| **HTTP/HTTPS CGI (`YehuGoClient`)** | 25 个接口方法 | 25 | 21 | 2 | 0（全部按请求-响应消费） | 2（新闻/月榜 UI 已按产品需求移除） |

### 1.2 高优先级问题摘要（P0 / P1）

| 优先级 | 问题 | 影响范围 | 关键位置 |
|---|---|---|---|
| **P0** | **`20046:201` (`SubscribeLobby`) 多分片响应被截断** | 进入大厅后仅保留第 1 片约 25KB 用户，第 2..N 片落入 `.rawEnvelope` 丢弃，大厅初始在线列表严重不全（日志实测连续丢失 11 片） | `FGWSessionClient.swift` (`routeEnvelope` / `takeReply`) |
| **P0** | **`lobbyUserInfoChange` (`20046:404`) 稀疏增量直接覆写整条记录** | 实测 `20046:404` 报文仅 13–16 字节（仅含 `uid` + 单个变更字段），直接 `lobbyOnlineUsers[idx] = user` 会把玩家昵称、段位、胜负清空为默认值（日志实测 13,021 次） | `Sources/OpenFoxGo/Core/CommunityStore.swift:109-116` |
| **P0** | **`AppStore.handleGlobalPushEvent` 漏转发 6 个已实现的 `AccountStore` 事件** | `.taskAwardNotify`、`.roomVoteRebate`、`.registerAwardMoney`、`.flyCutterRoomScore`、`.enterFlyCutterRoomSfx`、`.roomChampionScore` 在 `AccountStore` 中已写好处理逻辑，但在 `AppStore` 掉进 `default: break` 永不触发 | `Sources/OpenFoxGo/Core/AppStore.swift:726-728` vs `AccountStore.swift:144-177` |
| **P1** | **`PCChatClient` 未解码 `26013` (`gmPunishResponse`) / `26009` (`receiveBranch`) / `26018` (`allPeopleCount`)** | 实测日志出现 13 次 `msgTypeID=26013` 被丢弃；禁言/GM 处罚反馈与聊天室分支图无法触达 UI | `YehuGoKit` (`PCChatClient.swift`) |
| **P1** | **对弈应答类 Notify 未注册解码器：`31000:318` (`drawAnswerNotify`)、`31000:326` (`admitWinAnswerNotify`)** | 对手拒绝和棋/拒绝认输等应答推送无法解码为事件，UI 缺少明确反馈 | `PushEventBus.swift` + `LiveGameplayProtocol.swift` |
| **P2** | **UI 半闭环 / 仅日志消费** | `LiveGameSnapshot.broadcastConclusion`（`614` 讲解结论）无 UI 展示；`supportPush` / `votePush` / `redPacket` 仅 Toast/聊天流无常驻交互卡片；`sendOneWay` 回包（`30017:101`、`30022:101`、`30048:2`）产生 `.rawEnvelope` 噪音 | `PlayViewController.swift` / `SpectateStore.swift` / `FGWSessionClient.swift` |

---

## 2. 端到端消息分发架构

```text
┌───────────────────────────── 4 条外部传输通道 ─────────────────────────────┐
│ 1. FGW TCP (NetMessage 26200)   → FGWSessionClient                        │
│    ├─ msgID == 100002           → .gameRoomOpError → FGWPushEventBus      │
│    ├─ 命中 PendingRPC (corrID)  → 唤醒 async RPC 调用方（仅消费首包！）    │
│    └─ 未命中 PendingRPC         → FGWPushRouter.decode() → FGWPushEventBus│
│                                     ├─ 消费者 A: YehuLiveGameSession actor│
│                                     │    └─ 输出 LiveGameSnapshot → PlayStore → PlayViewController
│                                     └─ 消费者 B: AppStore.handleGlobalPushEvent
│                                          ├─ play.handlePush       (17 cases)
│                                          ├─ spectate.handlePush   (17 cases)
│                                          ├─ community.handlePush  (5 cases)
│                                          ├─ account.handlePush    (仅转发 6/12 cases ⚠️)
│                                          └─ direct: .kickOut / .disconnected
│                                                                            │
│ 2. PCChat TCP (OLD_CHAT:8010)   → PCChatClient → AsyncStream<PCChatClientEvent>
│                                     └─ SpectateStore.startPCChatObserver() │
│                                          ├─ roomID == 0 → lobbyChatMessages│
│                                          └─ roomID > 0  → roomChatMessages │
│                                                                            │
│ 3. Legacy Transit (OLD_TRANSIT) → LegacyTransitClient (RPC 驱动，无推送总线)│
│                                                                            │
│ 4. HTTP / HTTPS CGI             → YehuGoClient (请求-响应模式)             │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. FGW Push 全量 77 项审计矩阵

状态图例：
- ✅ **完整闭环**：SDK 解码 → 状态更新 → UI 展示/交互
- 🟡 **半闭环 / 仅日志**：已解码并进入 Store，但仅写日志或仅弹 Toast/局部状态，缺少独立 UI 闭环
- 🔴 **缺陷 / 路由断链**：代码逻辑存在 Bug 或路由漏转发
- ⚠️ **兜底含问题**：兜底通道捕获到了不应丢弃的真实业务包
- ⚪ **主动排除**：按产品范围明确不接入

### 3.1 网关与连接生命周期（3 项）

| # | ServerType | MsgID | `FGWPushEvent` | SDK (`LiveGameSession`) | `AppStore` 路由 | Store & UI 消费 | 状态 |
|---:|---|---:|---|---|---|---|---|
| 1 | `FGW (20001)` | `100` / `2001` | `.kickOut` | — | 直接处理 (`AppStore.swift:729`) | 置空连接、停止匹配、Toast 提示异地登录/踢出、写日志 | ✅ |
| 2 | 本地传输事件 | — | `.disconnected` | — | 直接处理 (`AppStore.swift:741`) | 清连接状态、停止匹配、触发自动重连 `scheduleAutoReconnect` | ✅ |
| 3 | 任意未匹配 | 任意 | `.rawEnvelope` | — | `default: break` | 静默丢弃。**实测捕获 `20046:201` 分片包（丢数据）及 `sendOneWay` ACK** | ⚠️ |

### 3.2 匹配、邀请与房间规则协商（9 项）

| # | ServerType | MsgID | `FGWPushEvent` | SDK (`LiveGameSession`) | `AppStore` 路由 | Store & UI 消费 | 状态 |
|---:|---|---:|---|---|---|---|---|
| 4 | `* / 30006` | `100105` | `.autoInviteConfirm` | — | `play` | `pendingMatchConfirm` → 匹配确认弹窗/横幅 | ✅ |
| 5 | `30006` | `100109` | `.autoInviteTimeout` | — | `play` | 清确认态、重置匹配状态、Toast | ✅ |
| 6 | `30006` | `100107` | `.autoInviteCancelled` | — | `play` | 清确认态、重置匹配状态、Toast | ✅ |
| 7 | `30006` | `100127` | `.invitePlayerCancelled` | — | `play` | 清待确认邀请、Toast | ✅ |
| 8 | `30006` | `100128` | `.invitePlayerResult` | — | `play` | 处理邀战被接受/拒绝反馈、Toast | ✅ |
| 9 | `30006` | `100130` | `.gameRuleConfirm` | — | `play` | `pendingRuleConfirm` → 规则协商确认 UI | ✅ |
| 10 | `30006` | `100131` | `.autoInviteMakeRule` | — | `play` | `pendingAutoInviteMakeRule` → 自动匹配拟定规则 UI | ✅ |
| 11 | `* / 30006` | `100140` | `.enterRoom` | 记录房间并进入 `.playing` | `play` | 自动打开/切换对弈房间 Tab、同步房间环境 | ✅ |
| 12 | `30006` | `100138` | `.clientTypeChanged` | — | `play` | 仅 `appendLog`，无 UI 展示对手终端图标变化 | 🟡 |

### 3.3 实时对弈核心协议（26 项，`GAME_SVR = 31000`）

| # | ServerType | MsgID | `FGWPushEvent` | SDK (`LiveGameSession`) | `AppStore` 路由 | Store & UI 消费 | 状态 |
|---:|---|---:|---|---|---|---|---|
| 13 | `31000` | `107` | `.startSetPiece` | 应用开局元数据、重置棋盘/计时 | — (经 Snapshot) | `PlayViewController` 棋盘/对局栏/计时器 | ✅ |
| 14 | `* / 31000` | `203` | `.setPiece` | 落子、提子、刷新手数与回合 | — (经 Snapshot) | `GoBoardCanvasView` 渲染、音效、自动分析 | ✅ |
| 15 | `* / 31000` | `206` | `.skipSetPiece` | 停一手记录与回合切换 | — (经 Snapshot) | 棋盘提示与状态文案 | ✅ |
| 16 | `* / 31000` | `213` | `.undoExecuted` | 棋盘回退步数 | `play` | 棋盘同步 + Toast 提示悔棋成功 | ✅ |
| 17 | `* / 31000` | `108` | `.countdown` | 同步双方主时间/读秒 | — (经 Snapshot) | `ClockBar` 实时刷新 | ✅ |
| 18 | `31000` | `109` | `.resumeCountdown` | 恢复计时器状态 | — (经 Snapshot) | `ClockBar` 实时刷新 | ✅ |
| 19 | `31000` | `215` / `216` | `.gamePauseResume` | 设置 `isPaused` | — (经 Snapshot) | `stageStatusPill` 显示“对局暂停” | ✅ |
| 20 | `31000` | `218` | `.opponentOffline` | 设置 `opponentOffline` + 倒计时 | `play` | `stageStatusPill` 红色警示 + Toast | ✅ |
| 21 | `31000` | `219` | `.opponentReconnect` | 清除 `opponentOffline` | `play` | 恢复正常状态 + Toast | ✅ |
| 22 | `31000` | `110` | `.roomDestroyed` | 标记房间销毁 | `play` | Toast + 状态更新 | ✅ |
| 23 | `31000` | `113` | `.roomReadyTimeout` | 标记就绪超时 | `play` | Toast + 状态更新 | ✅ |
| 24 | `* / 31000` | `402` | `.gameEnd` | `finalizeGame` 写入终局状态 | — (经 Snapshot) | `PlayViewController` 终局展示、隐藏操作按钮 | ✅ |
| 25 | `31000` | `403` | `.gameResult` | `finalizeGame` 写入胜负目数 | — (经 Snapshot) | `PlayViewController` 胜负摘要展示 | ✅ |
| 26 | 任意 (`100002`) | `100002` | `.gameRoomOpError` | — | `play` | 错误 Toast + 回滚乐观落子预览 | ✅ |
| 27 | `* / 31000` | `303` | `.undoConfirm` | 设置 `pendingUndo` | — (经 Snapshot) | `PlayViewController` 悔棋同意/拒绝确认栏 | ✅ |
| 28 | `* / 31000` | `309` | `.calculateConfirm` | 设置 `pendingScoring` | — (经 Snapshot) | `PlayViewController` 点目同意/拒绝确认栏 | ✅ |
| 29 | `31000` | `311` | `.calculateAnswer` | 仅清除 `pendingScoring` | 未转发 | 无专门“对方拒绝点目”Toast 或文案提示 | 🟡 |
| 30 | `* / 31000` | `316` | `.drawConfirm` | 设置 `pendingDraw` | — (经 Snapshot) | `PlayViewController` 和棋同意/拒绝确认栏 | ✅ |
| 31 | `* / 31000` | `324` | `.admitWinConfirm` | 设置 `pendingAdmitWin` | — (经 Snapshot) | `PlayViewController` 申请胜负确认栏 | ✅ |
| 32 | `31000` | `410` | `.gameJudgingState` | 更新 `judgingState` | — (经 Snapshot) | `stageStatusPill` 显示“AI 判定中” | ✅ |
| 33 | `* / 31000` | `334` | `.judgmentFormsResult` | 写入 `lastJudgment` | — (经 Snapshot) | 形势判断/目差展示 | ✅ |
| 34 | `31000` | `423` | `.continueGameRequest` | 设置 `pendingRematch` | — (经 Snapshot) | `PlayViewController` 再来一局确认栏 | ✅ |
| 35 | `31000` | `425` | `.continueGameResult` | 写入 `lastRematchAccepted` | `play` | Toast + 状态更新 | ✅ |
| 36 | `31000` | `427` | `.continueGameCancel` | 清除 `pendingRematch` | — (经 Snapshot) | 自动收起确认栏 | ✅ |
| 37 | `31000` | `800..804` (5 ID) | `.flyCutterEvent` | 更新 `flyCutterState` | — (经 Snapshot) | `stageStatusPill` 徽章 + `stageHeadline` 提示 | ✅ |
| 38 | `31000` | `850..852` (3 ID) | `.capitalMultiEvent` | 更新 `capitalMultiEvent` | — (经 Snapshot) | `PlayViewController` 翻倍确认提示 | ✅ |

### 3.4 挑战赛、直播观战与互动（14 项）

| # | ServerType | MsgID | `FGWPushEvent` | SDK (`LiveGameSession`) | `AppStore` 路由 | Store & UI 消费 | 状态 |
|---:|---|---:|---|---|---|---|---|
| 39 | `30070` | 7 个 ID (`107..125`) | `.challengeEvent` | — | `play` | `ChallengeSheetController` 状态更新 + Toast | ✅ |
| 40 | `30017` | `103` | `.broadcastOperation` | 解码 12 种内层 opType（`107/203/108/109/206/213/402/403/602/611/609/614`） | — (经 Snapshot) | 11 种已闭环；**`614` (`broadcastConclusion`) 仅存字段未在 UI 展示** | ✅ *(614 无 UI)* |
| 41 | `30017` | `120` | `.broadcastEnvInfo` | 解码 4 种内层环境（`108/109/107/501`） | — (经 Snapshot) | 观战棋盘与时钟同步 | ✅ |
| 42 | `30017` | `104` | `.broadcastReset` | 重放 `operations` 重置棋盘 | `spectate` | 棋盘重置 + Toast | ✅ |
| 43 | `30017` | `105` | `.broadcastClearCache` | 清缓存并重放 `operations` | `spectate` | 棋盘重置 + Toast | ✅ |
| 44 | `30017` | `106` | `.broadcastRoomClosed` | `finalizeGame(.broadcastClosed)` | `spectate` | 状态提示 + Toast | ✅ |
| 45 | `31000` | `602` | `.liveComment` | 写入 `liveComments` | `spectate` | 讲解横幅 + 房间聊天流 | ✅ |
| 46 | `31000` | `609` | `.liveWinRate` | 写入 `winRateHistory` | `spectate` | 胜率曲线数据源 fallback (`PlayStore.swift:2288`) | ✅ |
| 47 | `20040/20041` | `10000/1002/1004/1005` | `.supportPush` | — | `spectate` | 更新 `latestSupportBetInfo` + Toast/聊天流（无常驻押分卡片） | 🟡 |
| 48 | `20072/20073/20074` | `10000/1002/1005..1008/101` | `.votePush` | — | `spectate` | 更新 `latestVoteInfo` + Toast/聊天流（无常驻竞猜面板） | 🟡 |
| 49 | `20092` | `102` | `.magicEmoji` | — | `spectate` | 房间聊天消息 + Toast | ✅ |
| 50 | `30071` | `103` / `109` | `.championPresent` | — | `spectate` | 房间聊天礼物播报 + Toast | ✅ |
| 51 | `30071` | `112` | `.championScoreChange` | — | `spectate` | 仅 `appendLog`，未刷新 `championTopList` 或 UI | 🟡 |
| 52 | `20080` | `1001` | `.redPacket` | — | `spectate` | 聊天流播报 + Toast（无“抢红包”按钮交互） | 🟡 |

### 3.5 聊天、大厅与房间在线名单（11 项）

| # | ServerType | MsgID | `FGWPushEvent` | SDK (`LiveGameSession`) | `AppStore` 路由 | Store & UI 消费 | 状态 |
|---:|---|---:|---|---|---|---|---|
| 53 | `30022` | `105` | `.roomChatMessage` | — | `spectate` | `roomChatMessages` → `PlayViewController` 聊天栏 | ✅ |
| 54 | `30022` | `111` | `.chatRoomSystemNotify` | — | `spectate` | `roomChatMessages` 系统灰字提示 | ✅ |
| 55 | `20036` | `1002` | `.privateChatMessage` | — | `community` | `privateMessages` + 未读数 + Toast → `LobbyViewController` | ✅ |
| 56 | `20046` | `401` | `.lobbyUserCount` | — | `community` | `lobbyOnlineTotalCount` → 大厅人数角标 | ✅ |
| 57 | `20046` | `402` | `.userEnterLobby` | — | `community` | 插入/更新 `lobbyOnlineUsers`（上限 300） | ✅ |
| 58 | `20046` | `403` | `.userExitLobby` | — | `community` | 从 `lobbyOnlineUsers` 移除 | ✅ |
| 59 | `20046` | `404` | `.lobbyUserInfoChange` | — | `community` | **🔴 Bug：`lobbyOnlineUsers[idx] = user` 直接覆盖稀疏 delta，清空昵称/段位** | 🔴 |
| 60 | `20045` | `501` | `.roomUserCount` | — | `spectate` | `roomOnlineCount` → 观战人数显示 | ✅ |
| 61 | `20045` | `502` | `.userEnterRoom` | — | `spectate` | 更新 `roomSpectators` | ✅ |
| 62 | `20045` | `503` | `.userExitRoom` | — | `spectate` | 从 `roomSpectators` 移除 | ✅ |
| 63 | `20045` | `504` | `.roomUserInfoChange` | — | `spectate` | `roomSpectators[idx].merged(with: delta)` 正确合并 | ✅ |

### 3.6 账号、任务、系统通知与广播（14 项）

| # | ServerType | MsgID | `FGWPushEvent` | SDK (`LiveGameSession`) | `AppStore` 路由 | Store & UI 消费 | 状态 |
|---:|---|---:|---|---|---|---|---|
| 64 | `31000` | `500` | `.gameMoneyChange` | — | `account` | 更新 `myUserPanel.money` + 日志 | ✅ |
| 65 | `30004` | `5000` | `.userInfoUpdate` | — | `account` | 更新余额/段位 + 段位变动 Toast | ✅ |
| 66 | `20028` | `1002` | `.taskAwardCount` | — | `account` | 自动拉取任务与通知列表 | ✅ |
| 67 | `20028` | `1013` / `1037` | `.taskOnlineStatus` | — | `account` | 发财树成熟 Toast + 刷新任务列表 | ✅ |
| 68 | `20028` | `1014` | `.taskAwardNotify` | — | **🔴 漏转发** | `AccountStore.swift:144` 已实现 Toast+刷新，但 `AppStore` 掉进 `default` | 🔴 |
| 69 | `20028` | `1022` | `.roomVoteRebate` | — | **🔴 漏转发** | `AccountStore.swift:150` 已实现返利 Toast+刷新面板，但 `AppStore` 掉进 `default` | 🔴 |
| 70 | `20037` | `1001` | `.systemNoticePush` | — | `account` | 未读系统通知 Toast + 刷新收件箱 | ✅ |
| 71 | `20037` | `1006/1007/1010/1014/1017/1018` | `.lobbyBroadcast` | — | `account` | 写入 `lobbyAnnouncement` → 公告展示 | ✅ |
| 72 | `20037` | `1008` | `.flyCutterRoomScore` | — | **🔴 漏转发** | `AccountStore.swift:168` 已实现日志记录，但 `AppStore` 掉进 `default` | 🔴 |
| 73 | `20037` | `1013` | `.enterFlyCutterRoomSfx` | — | **🔴 漏转发** | `AccountStore.swift:171` 已实现日志记录，但 `AppStore` 掉进 `default` | 🔴 |
| 74 | `20037` | `1015` | `.registerAwardMoney` | — | **🔴 漏转发** | `AccountStore.swift:162` 已实现赠币 Toast+刷新余额，但 `AppStore` 掉进 `default` | 🔴 |
| 75 | `20037` | `1019` | `.roomChampionScore` | — | **🔴 漏转发** | `AccountStore.swift:175` 已实现日志记录，但 `AppStore` 掉进 `default` | 🔴 |
| 76 | `20071` | `10000` | `.luckyBox` | — | `default: break` | 宝箱推送，按项目范围不接入 | ⚪ |
| 77 | `20087` | `1006` | `.lotteryJackpot` | — | `default: break` | 抽奖奖池推送，按项目范围不接入（日志实测 250 次） | ⚪ |

---

## 4. 其余三条传输通道消息覆盖

### 4.1 Legacy PC Chat TCP (`PCChatClient`, `OLD_CHAT_IP:8010`)

| `msgTypeID` | 协议枚举 (`PCChatMessageID`) | 方向 | `PCChatClient` 处理情况 | OpenFoxGo 消费 | 状态 |
|---:|---|---|---|---|---|
| `100` | `heartBeat` | 双向 | 心跳收发与保活 | 内部保活 | ✅ |
| `26000` / `26001` | `loginRequest` / `loginResponse` | 请求/响应 | 登录握手并返回状态 | `SpectateStore` 连接大厅聊天 | ✅ |
| `26002` | `logoutRequest` | 上行 | 断连登出 | 内部断开 | ✅ |
| `26003` / `26004` | `enterRoomRequest` / `leaveRoomRequest` | 上行 | 加入/退出老版 `20010` 聊天室 | `SpectateStore` 切房间同步 | ✅ |
| `26005` / `26008` | `sendMessageRequest` / `sendMessageResponse` | 请求/响应 | 发消息并回传发送结果 | 大厅与房间发言反馈 | ✅ |
| `26006` | `broadcastChatMessage` | 下行推送 | 解码为 `.chatMessage` | `roomID == 0` → 大厅聊天；`roomID > 0` → 房间聊天 | ✅ |
| **`26009`** | **`receiveBranch`** | 下行推送 | **未解码**（落入 `default:` debug 日志） | 无（聊天室分享变化图无法渲染） | 🔴 |
| **`26013`** | **`gmPunishResponse`** | 下行推送 | **未解码**（实测日志出现 **13 次**） | 无（GM 禁言/踢出/处罚提示丢失） | 🔴 |
| **`26018`** | **`allPeopleCount`** | 下行推送 | **未解码**（落入 `default:` debug 日志） | 无 | 🔴 |

### 4.2 Legacy Transit TCP (`LegacyTransitClient`, `OLD_TRANSIT_IP:8010`)

| 层级 | ID | 名称 | 状态 | 说明 |
|---|---:|---|---|---|
| 外层 | `100` | `heartBeat` | ✅ | 心跳保活 |
| 外层 | `26602` | `auth` | ✅ | 鉴权握手 |
| 外层 | `26600` / `26604` | `logicalWrap` 请求/响应 | 🟡 | 匹配 pending waiter 正常；无 waiter 的主动推送仅 debug 日志 `"Unhandled logical msgid=..."` |
| 内层 | `11041` / `11042` | `BetSummary2` | ✅ | 查询老版 `20010` 房间押分摘要 |
| 内层 | `11043` / `11044` | `BetStageDetail` | ✅ | 查询分阶段押分详情 |
| 内层 | `26660` / `26661` | `MobileBet` | ✅ | 执行押分下注 |
| 内层 | `26662` / `26663` | `MobileLoginBeforeBet` | ✅ | 下注前登录态确认 |
| 内层 | `11045` / `11046` | `BetRatio` | 🟡 | 协议结构体已定义，但 `LegacyTransitClient` 未封装调用方法 |
| 内层 | `26667` / `1510` | `BetFeeConfig` | 🟡 | 仅枚举 ID 定义，无编解码结构体与调用方法 |

### 4.3 HTTP / HTTPS CGI (`YehuGoClient`)

25 个公开接口均采用标准请求-响应模式，不存在异步推送漏接：
- **已接入 UI 闭环（21 个）**：动态服务器配置、版本检查、密码/短信/邮箱/自动/扫码登录、随机昵称、昵称校验、Token 刷新、每日登录奖励、邮件领狐币、玩家资料查询（UID/昵称）、云棋谱列表/详情、绝艺历史/分析报告、拍照识谱、形势判断（KataGo/CGI）、语音解说 URL。
- **按产品范围移除 UI（2 个）**：`fetchNews`（围棋资讯）、`fetchMonthlyLeaderboard`（人气月榜）— SDK 保留方法，按用户要求不展示对应页面。

---

## 5. 协议已定义但未注册 `FGWPushRouter` 解码器的 Notify ID

以下 19 个下行通知 ID 已出现在 `YehuGoKit` 协议层的枚举中，但在 `FGWPushRouter.makeDefault()` 中**没有注册任何解码器**；若服务器下发，全部会落入 `.rawEnvelope` 被静默丢弃：

| ServerType | 协议枚举文件 | 未注册 MsgID | 名称 | 影响评估 |
|---|---|---:|---|---|
| `FGW (20001)` | `FGWProtocol.swift` | `101` | `channelMsgNotify` | 低（网关透传频道消息） |
| `GAME_SVR_MGR (30006)` | `RoomProtocol.swift` | `100200` | `playerGameInfoChangeNotify` | 中（玩家对局状态/胜负统计变更） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `106` | `roomCreateNotify` | 低（常由 `enterRoom` 覆盖） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `111` | `gameUserChangeNotify` | 中（房间内对弈席位/玩家变更） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `112` | `playStateChangeNotify` | 中（对弈阶段状态切换） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | **`318`** | **`drawAnswerNotify`** | **高**（对手同意/拒绝和棋的直接应答） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | **`326`** | **`admitWinAnswerNotify`** | **高**（对手同意/拒绝申请胜负的直接应答） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `611` | `delCommentNotify` | 低（仅在 `BroadcastOperation` 内层解码，顶层 `31000:611` 未注册） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `613` | `addTagNotify` | 低（讲解打标签） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `614` | `addConclusionNotify` | 低（仅在 `BroadcastOperation` 内层解码，顶层 `31000:614` 未注册） |
| `GAME_SVR (31000)` | `LiveGameplayProtocol.swift` | `900..903` (4 个) | `voteChessNotify` / `votePointNotify` / `voteHistoryResultNotify` / `voteOverWarnNotify` | 低（对局内投票互动） |
| `BROADCAST_SVR_MGR (30016)` | `BroadcastProtocol.swift` | `131` | `roomStateChangeNotify` | 中（大厅直播列表房间状态变更） |
| `BROADCAST_SVR (30017)` | `BroadcastProtocol.swift` | `122` | `shareStepNotify` | 低（分享变化步数通知） |
| `CHAT_SVR (30022)` | `ChatRoomProtocol.swift` | `102` | `roomClose` | 中（聊天室关闭通知） |
| `CHAT_SVR (30022)` | `ChatRoomProtocol.swift` | `109` | `announcementNotify` | 中（聊天室公告更新） |
| `GAME_MATCH (20030)` | `GameMatchProtocol.swift` | `301` / `302` | `matchStatusChangeNotify` / `matchResultNotify` | 低（赛事场状态与结果推送） |

---

## 6. 真机运行日志交叉验证 (`~/Library/Logs/YehuGoKit/yehugokit.log`)

通过对实际运行日志中所有 `FGW.PUSH` 与 `PCChat` 下行帧统计，验证了真实线上流量分布并直接定位出 3 个实战问题：

| 通道 / 服务 | MsgID | 日志实测次数 | 当前解码与处理结果 | 诊断结论 |
|---|---:|---:|---|---|
| `FGW 20046` | `404` | **13,021** | `.lobbyUserInfoChange` → `CommunityStore` | **🔴 证实高危 Bug**：实测报文仅 13–16B（稀疏增量），直接赋值覆盖导致大厅列表玩家昵称/段位丢失 |
| `FGW 30017` | `120` | 1,559 | `.broadcastEnvInfo` → `LiveGameSession` | ✅ 正常 |
| `FGW 20046` | `403` | 1,153 | `.userExitLobby` → `CommunityStore` | ✅ 正常 |
| `FGW 20046` | `402` | 868 | `.userEnterLobby` → `CommunityStore` | ✅ 正常 |
| `FGW 30017` | `103` | 537 | `.broadcastOperation` → `LiveGameSession` | ✅ 正常 |
| `FGW 20046` | `401` | 339 | `.lobbyUserCount` → `CommunityStore` | ✅ 正常 |
| `FGW 20087` | `1006` | 250 | `.lotteryJackpot` → 忽略 | ⚪ 按范围排除 |
| `FGW 31000` | `203` | 226 | `.setPiece` → `LiveGameSession` | ✅ 正常 |
| `FGW 20045` | `501..504` | 639 (166/198/207/68) | 房间观战名单 → `SpectateStore` | ✅ 正常（已做字段 `.merged`） |
| `FGW 31000` | `109/108/107/402/403` | 28 | 开局/落子时钟/终局 → `LiveGameSession` | ✅ 正常 |
| `FGW 20037` | `1014/1010/1017` | 28 | `.lobbyBroadcast` → `AccountStore` | ✅ 正常 |
| **`PCChat`** | **`26013`** | **13** | **未解码 (`gmPunishResponse`)** | **🔴 证实漏解码** |
| **`FGW 20046`** | **`201`** | **11** | **`.rawEnvelope` 丢弃** | **🔴 证实多分片截断 Bug**：`SubscribeLobby` 返回 12 片 ~25.6KB 同 `corrID` 报文，仅第 1 片唤醒 RPC，其余 11 片丢失 |
| `FGW 30048` | `2` | 10 | `.rawEnvelope` 丢弃 | ℹ️ `reportOnlineState` 走 `sendOneWay`，服务端 ACK 落入 Push（无害噪音） |
| `FGW 30004` | `5000` | 4 | `.userInfoUpdate` → `AccountStore` | ✅ 正常 |
| `FGW 20071` | `10000` | 3 | `.luckyBox` → 忽略 | ⚪ 按范围排除 |
| `FGW 30017` | `101` | 3 | `.rawEnvelope` 丢弃 | ℹ️ `leaveRoom` 走 `sendOneWay` 的服务端 ACK（无害噪音） |
| `FGW 30022` | `101` | 2 | `.rawEnvelope` 丢弃 | ℹ️ `leaveRoomChat` 走 `sendOneWay` 的服务端 ACK（无害噪音） |
| `FGW 20028` | `1002` | 2 | `.taskAwardCount` → `AccountStore` | ✅ 正常 |
| `FGW 30006` | `100140` | 2 | `.enterRoom` → `LiveGameSession` + `PlayStore` | ✅ 正常 |
| `FGW 30070` | `114` | 1 | `.challengeEvent` → `PlayStore` | ✅ 正常 |

> 补充：日志中 `FGW.OP_ERR`、`Non-FGW NetMessage`、`Transit Unhandled` 均为 **0 次**。

---

## 7. 明确不接入的排除域（按项目范围）

以下服务端协议/消息属于项目明确排除域，刻意不提供 UI 或业务逻辑（解码后忽略或不接 RPC）：
1. **死活题 / 错题本**：`EXERCISE_SVR (30010)`、`GAME_LDVS (20031/20033/20034)`、`GameAiVs (20084)`
2. **商城 / 内购支付**：Shop / IAP 相关微服务
3. **抽奖 / 宝箱**：`LOTTERY_SVR (20087:1006)`、`LUCKY_BOX_SVR_MGR (20071:10000)`
4. **广告 / 推送 / 埋点遥测**：Ads / Push / Telemetry 相关上报与展示
5. **已移除的二级内容面板**：云棋谱库 & 错题本、人气月榜、赛事直播预告、围棋资讯

---

## 8. 推荐修复清单（按优先级排序）

### P0（建议立即修复，均为明确的功能性 Bug）
1. **补齐 `AppStore.handleGlobalPushEvent` 漏转发的 6 个 `AccountStore` 事件**  
   - 文件：`Sources/OpenFoxGo/Core/AppStore.swift:726-728`  
   - 改动：在 `account.handlePush(event)` 分支补上 `.taskAwardNotify`, `.roomVoteRebate`, `.registerAwardMoney`, `.flyCutterRoomScore`, `.enterFlyCutterRoomSfx`, `.roomChampionScore`。
2. **修复 `CommunityStore.handlePush(.lobbyUserInfoChange)` 稀疏增量覆盖 Bug**  
   - 文件：`Sources/OpenFoxGo/Core/CommunityStore.swift:109-116`（及 `LobbyPlayerEntry` 增加 `merged(with:)` 辅助方法）  
   - 改动：仅用非空/非零变更字段合并现有条目（对齐 `SpectateStore` 中 `roomSpectators[idx].merged(with: delta)` 的做法），避免 13B 增量包清空玩家昵称与段位。
3. **支持 `20046:201` (`SubscribeLobby`) 多分片响应流合并**  
   - 文件：`YehuGoKit` (`FGWSessionClient.swift` / `PushEventBus.swift`) + `Sources/OpenFoxGo/Core/CommunityStore.swift`  
   - 改动：方案 A（最小改动）：在 `FGWPushRouter` 注册 `(serverType: .lobbyUserList, messageID: 201)` 解码为增量事件（如 `.lobbyUserListChunk`），使第 2..N 片追加到 `CommunityStore.lobbyOnlineUsers`；或方案 B：在 `FGWSessionClient` 支持流式/多包 RPC 聚合。

### P1（建议尽快补全，提升稳定性与协议完整度）
4. **在 `PCChatClient` 解码 `26013` (`gmPunishResponse`)、`26009` (`receiveBranch`)、`26018` (`allPeopleCount`)**  
   - 文件：`YehuGoKit` (`PCChatClient.swift`) + `Sources/OpenFoxGo/Core/SpectateStore.swift`  
   - 改动：新增 `PCChatClientEvent` 分支，将 GM 禁言/处罚原因透传到 Toast / 聊天流。
5. **补齐对弈关键应答 Notify 解码器**  
   - 注册 `31000:318` (`drawAnswerNotify`)、`31000:326` (`admitWinAnswerNotify`)，并为 `.calculateAnswer`（`31000:311`）补充拒绝时的 Toast 反馈，避免发起点目/和棋/申请胜负被拒后界面静默消失。

### P2（体验打磨与日志降噪）
6. **补齐已解码字段的 UI 呈现**：在 `PlayViewController` 展示 `LiveGameSnapshot.broadcastConclusion`（`614` 讲解结论）；按需补齐 `chatRoom` 的 `102` (`roomClose`)、`109` (`announcementNotify`) 与 `30016:131` (`roomStateChangeNotify`)。
7. **消除 `sendOneWay` ACK 的 `.rawEnvelope` 噪音**：对 `30017:101` (`leaveRoom`)、`30022:101` (`leaveRoomChat`)、`30048:2` (`reportOnlineState`) 改用丢弃响应的轻量 RPC 或在日志级别降噪，便于后续排查真正未知的推送包。

---

## 9. 修复落地记录（2026-12-20）

以下 P0 / P1 及部分 P2 项已全部实现、重建双架构 `YehuGoKit` XCFramework、通过单元测试并重新打包 `dist/OpenFoxGo.app`：

- **[已修复 · P0] `AppStore.handleGlobalPushEvent` 补齐 6 个 `AccountStore` 路由**：转发 `.taskAwardNotify`、`.roomVoteRebate`、`.registerAwardMoney`、`.flyCutterRoomScore`、`.enterFlyCutterRoomSfx`、`.roomChampionScore`（`Sources/OpenFoxGo/Core/AppStore.swift`）。
- **[已修复 · P0] `LobbyPlayerEntry.merged(with:)` 精确线级存在位合并**：在 `LobbyUserListProtocol.swift` 为 `LobbyPlayerEntry` 追踪 Protobuf 线级 `presentFields` 位图（`UInt64`），`20046:404` 稀疏增量包（如 `canInvite: true -> false`、`status: .playing -> .idle`）精准更新变更字段而不再清空 `nickname`/`username`/`grade`；同步应用于 `CommunityStore` 的 `.lobbyUserInfoChange` 与 `.userEnterLobby`。
- **[已修复 · P0] `20046:201` & `20045:301` 多分片响应续包合并**：在 `FGWPushEvent` 新增 `.lobbyUserListChunk` 与 `.roomUserListChunk`，并在 `FGWPushRouter.makeDefault()` 注册解码器；第 1 片继续正常完成 RPC，第 2..N 片由 `CommunityStore` / `SpectateStore` 去重合并入大厅/房间在线列表。
- **[已修复 · P1] `PCChatClient` 补全 `26009` / `26013` / `26018` 解码与消费**：新增 `PCChatBranchMessage`（`26009` 变化图分享）、`PCChatGMPunishResponse`（`26013` GM 禁言/踢人处罚，实测日志出现 13 次）、`PCChatAllPeopleCount`（`26018` PC/移动在线总人数），并在 `SpectateStore.startPCChatObserver()` 接入聊天流与 Toast。
- **[已修复 · P1] 对弈应答 Notify 与房间聊天室 Notify 补全**：新增并注册 `31000:318`（`DrawAnswerNotify`）、`31000:326`（`AdmitWinAnswerNotify`）、`30022:102`（`ChatRoomCloseNotify`）、`30022:109`（`ChatRoomAnnouncementNotify`）；`LiveGameSession` 清理待确认弹窗状态，`PlayStore` 为 `.calculateAnswer` / `.drawAnswer` / `.admitWinAnswer` 提供明确状态栏与 Toast 反馈，`SpectateStore` 将聊天室关闭与公告写入房间聊天流。
- **[已修复 · P2] 观战讲解结论 UI 呈现**：`PlayViewController` 顶部 `stageHeadline` 优先展示 `LiveGameSnapshot.broadcastConclusion`（`614`）。
- **自动化测试验证**：
  - `YehuGoKit`：`MessageAuditFixTests`（3/3 通过，全套 147/147 通过）
  - `OpenFoxGoTests`：`MessageRoutingTests`（3/3 通过，全套 106/106 通过）
