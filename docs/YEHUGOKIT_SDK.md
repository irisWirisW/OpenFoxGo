# YehuGoKit 框架使用指南 (SDK Reference)

本文档面向参与或扩展 `OpenFoxGo` 客户端的开发者，系统介绍 `Frameworks/` 目录下预编译框架 **`YehuGoKit`** 的公开 Swift 接口、核心数据模型、并发隔离模型与调用约定。

> **文档边界说明**：`YehuGoKit` 将底层网络传输、会话路由、围棋规则引擎、SGF 解析器与本地 KataGo 进程驱动封装为类型安全的 Swift 6 接口。客户端业务代码只需面向本文档所述的高层 `YehuGoSDK`、棋盘模型与本地引擎 Actor 编程。

---

## 目录

1. [框架概述与工程集成](#1-框架概述与工程集成)
   - [1.1 平台、并发与 ABI 兼容约定](#11-平台并发与-abi-兼容约定)
   - [1.2 架构切换 (`arm64` / `x86_64`)](#12-架构切换-arm64--x86_64)
   - [1.3 OpenFoxGo 调用边界铁律](#13-openfoxgo-调用边界铁律)
2. [顶层入口：`YehuGoSDK` 与服务总览](#2-顶层入口yehugosdk-与服务总览)
3. [认证、长连接会话与实时推送](#3-认证长连接会话与实时推送)
   - [3.1 登录与多账号消歧 (`YehuAuthService`)](#31-登录与多账号消歧-yehuauthservice)
   - [3.2 FGW 会话保活与重连 (`FGWSessionClient`)](#32-fgw-会话保活与重连-fgwsessionclient)
   - [3.3 实时服务端推送流 (`FGWPushEvent`)](#33-实时服务端推送流-fgwpushevent)
4. [围棋规则引擎、SGF 棋谱与读秒计时](#4-围棋规则引擎sgf-棋谱与读秒计时)
   - [4.1 基础棋盘坐标与着手模型](#41-基础棋盘坐标与着手模型)
   - [4.2 棋盘规则引擎 (`GoBoardEngine`)](#42-棋盘规则引擎-goboardengine)
   - [4.3 SGF 解析与带评注序列化 (`SGFGame`)](#43-sgf-解析与带评注序列化-sgfgame)
   - [4.4 双人局时与读秒计时器 (`GoDualClock`)](#44-双人局时与读秒计时器-godualclock)
5. [实时对弈与直播观战会话 (`YehuLiveGameSession`)](#5-实时对弈与直播观战会话-yehulivegamesession)
   - [5.1 会话生命周期与快照流 (`LiveGameSnapshot`)](#51-会话生命周期与快照流-livegamesnapshot)
   - [5.2 在线对弈流程与局内操作](#52-在线对弈流程与局内操作)
   - [5.3 直播观战流程与心跳续期](#53-直播观战流程与心跳续期)
6. [各领域业务服务 API 速查](#6-各领域业务服务-api-速查)
   - [6.1 大厅匹配、约战与擂台挑战 (`sdk.matchmaking`)](#61-大厅匹配约战与擂台挑战-sdkmatchmaking)
   - [6.2 直播房间、观众列表与观战互动 (`sdk.broadcast` / `sdk.interaction`)](#62-直播房间观众列表与观战互动-sdkbroadcast--sdkinteraction)
   - [6.3 云端棋谱、榜单、棋手档案与资讯 (`sdk.httpClient` / `sdk.homePage`)](#63-云端棋谱榜单棋手档案与资讯-sdkhttpclient--sdkhomepage)
   - [6.4 好友社交、大厅在线列表与房间/私信聊天 (`sdk.social` / `sdk.pcChat`)](#64-好友社交大厅在线列表与房间私信聊天-sdksocial--sdkpcchat)
   - [6.5 账号资产、任务奖励与系统通知 (`sdk.account`)](#65-账号资产任务奖励与系统通知-sdkaccount)
7. [AI 局势分析与本地 KataGo 引擎驱动](#7-ai-局势分析与本地-katago-引擎驱动)
   - [7.1 统一分析局面输入 (`GoAnalysisPosition`)](#71-统一分析局面输入-goanalysisposition)
   - [7.2 本地多线程分析引擎 (`LocalKataGoAnalysisEngine`)](#72-本地多线程分析引擎-localkatagoanalysisengine)
   - [7.3 本地 GTP 对弈引擎 (`LocalKataGoGTPEngine`)](#73-本地-gtp-对弈引擎-localkatagogtpengine)
   - [7.4 环境探测、磁盘缓存、复盘统计与进程回收](#74-环境探测磁盘缓存复盘统计与进程回收)
   - [7.5 远端云形势判断与复盘报告 (`sdk.ai`)](#75-远端云形势判断与复盘报告-sdkai)
8. [错误处理、静默日志与通信诊断](#8-错误处理静默日志与通信诊断)

---

## 1. 框架概述与工程集成

### 1.1 平台、并发与 ABI 兼容约定

- **最低系统与语言版本**：macOS 26.0+，采用 **Swift 6** 严格并发模式编译，并开启了 **Library Evolution**（`-enable-library-evolution`）。
- **并发安全性 (`Sendable` & `actor`)**：
  - 所有公开的值类型模型（棋盘快照、协议响应、SGF、分析结果）均遵循 `Sendable`。
  - 所有无状态/委托式业务服务（`YehuGoSDK` 及旗下 `Yehu*Service`、`YehuGoClient`）均为 `final class` 且遵循 `Sendable`，可安全跨并发域传递。
  - 所有持有长连接或子进程状态的核心组件（`FGWSessionClient`、`PCChatClient`、`YehuLiveGameSession`、`LocalKataGoAnalysisEngine`、`LocalKataGoGTPEngine`、`LocalKataGoAnalysisCache`）均为独立 **`actor`**，不会阻塞 `@MainActor` 主线程 UI。
- **二进制枚举兼容 (`@unknown default:`)**：
  - 由于启用了 Library Evolution，对来自 `YehuGoKit` 的公开 `enum`（如 `FGWPushEvent`、`LiveGamePhase`、`LiveGameOutcome`、`YehuLoginOutcome` 等）执行 `switch` 时，**必须**提供 `@unknown default:` 分支，以保证未来框架升级时的源码与二进制兼容性。

### 1.2 架构切换 (`arm64` / `x86_64`)

仓库提供按 CPU 架构独立打包的两个单架构框架，`Package.swift` 默认链接 Apple Silicon 版本：

- `Frameworks/YehuGoKit-arm64.xcframework`（默认）
- `Frameworks/YehuGoKit-x86_64.xcframework`（Intel Mac 按需切换）

```bash
# Apple Silicon (默认)
swift build
swift test --parallel

# Intel x86_64 构建
YEHUGOKIT_ARCH=x86_64 swift build --arch x86_64
```

### 1.3 OpenFoxGo 调用边界铁律

在 `OpenFoxGo` 客户端工程中，`Tests/OpenFoxGoTests/DependencyBoundaryTests.swift` 会自动守护以下调用边界：

1. **禁止 UI 层直连 SDK 或引擎**：只有 `Sources/OpenFoxGo/Core/` 目录下的领域 Store 可以访问 `context.sdk`、`context.localKataGoAnalysis` 和 `context.localKataGoGTP`；`Features/`、`Shell/`、`Modals/` 与 `UI/` 严禁直接调用底层句柄。
2. **统一通过 `GoAnalysisPosition` 构造分析请求与缓存键**：业务代码不得直接调用 `PositionalJudgementRequest(...)` 或 `LocalKataGoAnalysisCache.makeKey(...)`，必须经由 `GoAnalysisPosition` 的 `judgementRequest(uid:)` 与 `cacheKey(config:region:)` 生成，避免让子棋、贴目与先后手语义出现偏差。
3. **遵循客户端功能边界**：尽管框架底层包含部分完备性模型定义，但 `OpenFoxGo` 桌面端专注于对弈、观战、打谱、AI 复盘与棋友交流，**不集成**死活题闯关、商城充值、抽奖福盒或广告统计相关的界面与业务。

---

## 2. 顶层入口：`YehuGoSDK` 与服务总览

`YehuGoSDK` 是访问在线业务能力的唯一推荐门面（Facade）。默认初始化即可共享同一套配置（`YehuGoConfiguration`）、HTTP 客户端与 FGW 长连接会话：

```swift
import YehuGoKit

let sdk = YehuGoSDK()
```

```text
YehuGoSDK
 ├── configuration: YehuGoConfiguration        // 端点与客户端版本/区域配置 (.default)
 ├── httpClient: YehuGoClient                  // HTTP/HTTPS 公开查询与认证客户端
 ├── sessionClient: FGWSessionClient (actor)   // FGW 长连接多路复用会话与推送源
 ├── pcChat: PCChatClient (actor)              // 观战房间跨端聊天服桥接客户端
 │
 ├── auth: YehuAuthService                     // 密码/短信/邮箱/Token 登录、多账号选择与连接引导
 ├── homePage: YehuHomePageService             // 首页轮播、直播赛程预告与预约订阅
 ├── broadcast: YehuBroadcastService           // 直播大厅房间列表、进退直播间、观众列表订阅
 ├── interaction: YehuSpectatorInteractionService // 观战形势竞猜、投票互动、魔法表情、棋盘皮肤
 ├── matchmaking: YehuMatchmakingService       // 场次人数、对局锁、自动匹配、棋友约战与擂台赛
 ├── gameplay: YehuLiveGameControlService      // 无状态对局指令（落子、停着、认输、点目、悔棋、续盘）
 ├── ai: YehuAIAnalysisService                 // 云端形势判断、绝艺复盘曲线与精解报告查询
 ├── social: YehuSocialService                 // 个人面板、关注/黑名单、大厅棋友、房间聊天与私信
 ├── account: YehuAccountService               // VIP 状态、每日任务、在线发财树与系统通知收件箱
 │
 └── makeLiveGameSession(localUID:) -> YehuLiveGameSession (actor)
       // 有状态单局对弈/观战状态机（自动维护棋盘提子、手数同步与双人读秒时钟）
```

> **提示**：框架中也保留了早期兼容聚合类 `YehuLiveGameService`，新编写的 Store 代码请优先通过 `sdk.<domain>` 子服务与 `YehuLiveGameSession` 调用。

---

## 3. 认证、长连接会话与实时推送

### 3.1 登录与多账号消歧 (`YehuAuthService`)

一个手机号或邮箱可能绑定多个围棋账号。推荐使用返回 `YehuLoginOutcome` 的登录方法，一次性完成「HTTP 认证 + 多账号检查 + FGW 长连接握手」：

```swift
let outcome = try await sdk.auth.loginByPasswordWithAccountSelection(
    userIdentifier: username,
    plainPassword: password
)

switch outcome {
case let .authenticated(httpLogin, fgwLogin):
    // 单账号直接完成 HTTP 登录与 FGW 网关连接
    let uid = fgwLogin.isSuccess ? (httpLogin.uid ?? 0) : 0
    let token = httpLogin.resolvedSessionToken

case let .requiresAccountSelection(accounts, pendingLogin):
    // 展示 accounts ([MultiAccountInfo]) 供用户选择具体角色后完成连接：
    if let chosen = accounts.first(where: \.isSelectable) {
        let (httpLogin, fgwLogin) = try await sdk.auth.completeMultiAccountLogin(
            account: chosen,
            pendingLogin: pendingLogin
        )
        _ = (httpLogin, fgwLogin)
    }

@unknown default:
    break
}
```

其他常用认证方法：

| 方法 | 说明 |
| --- | --- |
| `sdk.httpClient.requestSMSVerificationCode(phoneNum:nationCode:...)` | 请求发送手机短信验证码 |
| `sdk.auth.loginBySMSWithAccountSelection(phoneNum:code:nationCode:areaCode:)` | 短信验证码登录（支持多账号选择） |
| `sdk.httpClient.requestEmailVerificationCode(email:language:)` | 请求发送邮箱验证码 |
| `sdk.auth.loginByEmailAndConnectFGW(email:code:areaCode:)` | 邮箱验证码登录（返回 `YehuLoginOutcome`） |
| `sdk.auth.autoLoginAndConnectFGW(uid:token:)` | 使用 Keychain 保存的 `uid` + `token` 免密自动登录并建立长连接 |
| `sdk.auth.refreshSessionToken(uid:currentToken:)` | 刷新 HTTP Session Token，返回新 Token 字符串 |

### 3.2 FGW 会话保活与重连 (`FGWSessionClient`)

`sdk.sessionClient` 是负责维持在线状态的 `actor`，登录成功后会自动按周期维护底层心跳，同时也提供显式控制接口供顶层 `AppStore` 管理网络切换与断线重连：

| 方法 (`await sdk.sessionClient.*`) | 说明 |
| --- | --- |
| `currentStatus() -> FGWSessionStatus?` | 返回当前连接的节点地址、`uid`、`fgwHandle` 及最近一次心跳延迟（未连接时为 `nil`） |
| `sendHeartbeat(timeoutSeconds:)` | 主动发送一次心跳并返回 `(response, rttMs)` |
| `updateSession(timeoutSeconds:)` | 在长连接内续期网关会话凭据 |
| `reconnect(sessionTokenOverride:timeoutSeconds:)` | 使用最近一次登录参数（或新刷新的 Token）原位重连网关 |
| `disconnect()` | 主动断开长连接并清理挂起请求 |

### 3.3 实时服务端推送流 (`FGWPushEvent`)

通过 `sdk.sessionClient.subscribePushEvents()` 可获取多播 `AsyncStream<FGWPushEvent>`（支持多个消费者独立订阅）：

```swift
let stream = sdk.sessionClient.subscribePushEvents()
Task {
    for await event in stream {
        switch event {
        case .kickOut(let notify):
            // 账号在别处登录或会话失效 (notify.reasonPhrase)
            break
        case .disconnected(let reason):
            // 连接断开，可触发指数退避重连
            break
        case .enterRoom(let notify):
            // 匹配或约战成功，分配到对局房间 notify.roomKey
            break
        case .privateChatMessage(let msg):
            // 收到好友/棋友私信
            break
        default:
            break
        }
    }
}
```

常见 `FGWPushEvent` 分类概览：

| 业务域 | 核心事件枚举分支 |
| --- | --- |
| **连接与会话** | `.kickOut`、`.disconnected` |
| **匹配与约战** | `.autoInviteConfirm`、`.autoInviteTimeout`、`.autoInviteCancelled`、`.invitePlayerResult`、`.invitePlayerCancelled`、`.gameRuleConfirm`、`.autoInviteMakeRule`、`.enterRoom`、`.challengeEvent` |
| **实时对弈** | `.startSetPiece`、`.setPiece`、`.skipSetPiece`、`.undoExecuted`、`.countdown`、`.resumeCountdown`、`.gamePauseResume`、`.opponentOffline`、`.opponentReconnect`、`.undoConfirm`、`.calculateConfirm`、`.calculateAnswer`、`.drawConfirm`、`.admitWinConfirm`、`.gameJudgingState`、`.judgmentFormsResult`、`.continueGameRequest`、`.continueGameResult`、`.continueGameCancel`、`.flyCutterEvent`、`.capitalMultiEvent`、`.gameEnd`、`.gameResult`、`.roomDestroyed`、`.roomReadyTimeout`、`.gameRoomOpError` |
| **直播观战** | `.broadcastOperation`、`.broadcastEnvInfo`、`.broadcastReset`、`.broadcastClearCache`、`.broadcastRoomClosed`、`.liveComment`、`.liveWinRate` |
| **观战互动** | `.supportPush`（形势竞猜阶段/赔率/结算推送）、`.votePush`、`.magicEmoji`、`.championPresent`、`.championScoreChange`、`.redPacket` |
| **聊天与在线列表** | `.roomChatMessage`、`.chatRoomSystemNotify`、`.privateChatMessage`、`.lobbyUserCount`、`.userEnterLobby`、`.userExitLobby`、`.lobbyUserInfoChange`、`.roomUserCount`、`.userEnterRoom`、`.userExitRoom`、`.roomUserInfoChange` |
| **资产、任务与通知** | `.userInfoUpdate`、`.gameMoneyChange`、`.taskAwardCount`、`.taskOnlineStatus`、`.taskAwardNotify`、`.systemNoticePush`、`.lobbyBroadcast` |

---

## 4. 围棋规则引擎、SGF 棋谱与读秒计时

`YehuGoKit` 内置了纯值类型、零外部依赖的围棋核心模型，可脱离网络连接独立用于本地摆棋、打谱与单元测试。

### 4.1 基础棋盘坐标与着手模型

- **坐标系约定**：`GoBoardPoint(x: Int, y: Int)` 采用 **0-based 左上角原点**（`x` 为从左向右的列索引 `0..<boardSize`，`y` 为从上向下的行索引 `0..<boardSize`）。
- **常用转换辅助**：
  - `point.displayLabel(boardSize: 19)`：生成人类可读棋盘坐标（如 `"Q16"`，自动跳过字母 `I`）。
  - `point.gtpVertex(boardSize: 19)` / `GoBoardPoint.fromGTP("Q16", boardSize: 19)`：与 KataGo GTP 顶点字符串互转。
- **着手 `GoMove`**：
  - `GoMove(index: Int, color: GoStoneColor, x: Int?, y: Int?)`
  - 当 `x == nil || y == nil` 时表示虚手（停一手，`move.isPass == true`）。

### 4.2 棋盘规则引擎 (`GoBoardEngine`)

`GoBoardEngine` 负责维护 `grid: [[GoStoneColor?]]`（索引方式为 `grid[y][x]`）、双方提子数（`blackCaptures` / `whiteCaptures`）以及合法性校验：

```swift
var engine = GoBoardEngine(boardSize: 19)

// 1. 严格规则落子（自动执行提子，并校验越界、已有子、禁入点自杀与劫争）
do {
    let capturedCount = try engine.play(
        GoMove(index: 1, color: .black, x: 15, y: 3),
        allowsMultiStoneSuicide: false
    )
    _ = capturedCount
} catch let error as GoMoveError {
    // error: .outOfBounds | .occupied | .suicide | .ko
    print(error.localizedDescription)
}

// 2. 从置子与手数列表一次性快速重放到指定手数（适合打谱跳转）
let replayed = GoBoardEngine.replay(
    boardSize: 19,
    setupBlack: GoBoardEngine.standardHandicapPoints(boardSize: 19, count: 2),
    moves: moves,
    upTo: 50
)
```

### 4.3 SGF 解析与带评注序列化 (`SGFGame`)

- **解析 SGF 文本**：`let game = SGFGame.parse(rawSGFString)`（自动提取对局者、段位、贴目、规则、置子 `AB`/`AW`、先后手 `PL` 与主干着手 `moves`）。
- **从着手构造 SGF**：`SGFGame.fromMoves(boardSize:blackPlayer:whitePlayer:komi:rules:result:setupBlack:setupWhite:moves:)`。
- **导出标准 SGF**：`let sgfText = game.serialize()`。
- **导出含 AI 胜率、目差与候选变化分支的评注 SGF**：
  ```swift
  let annotatedSGF = game.serializeAnnotated(
      analyses: stepAnalysesByTurn,
      summary: reviewSummary,
      includeVariations: true,
      preferLocal: true
  )
  ```

### 4.4 双人局时与读秒计时器 (`GoDualClock`)

`GoDualClock` 封装了黑白双方的保留时间（局时 `jushiSeconds`）与读秒（`dumiaoTime` × `dumiaoNum` 次）：

- `clocks.configure(users: gameUsers, rule: gameRule, moveCount: moves.count)`：根据房间规则与玩家快照初始化双钟。
- `clocks.applyCountdown(countdownNotify, ...)`：应用服务端下发的精确校准帧。
- `clocks.tickOneSecond()`：本地每秒驱动当前行棋方倒计时递减，可通过 `clock.isInByoYomi`、`clock.isUrgent`、`clock.jushiFormatted`、`clock.activeProgress` 直接绑定读秒进度条 UI。

---

## 5. 实时对弈与直播观战会话 (`YehuLiveGameSession`)

虽然可以通过 `sdk.gameplay` 单独发送落子或点目 RPC，但实际对弈与观战涉及复杂的序号校验（`synSeqID`）、广播增量帧拼装、断线全盘重同步与读秒走表。框架为此提供了高内聚的 **`YehuLiveGameSession` (`actor`)**。

### 5.1 会话生命周期与快照流 (`LiveGameSnapshot`)

```swift
let liveSession = sdk.makeLiveGameSession(localUID: myUID)

// 1. 订阅不可变状态快照流，回切 @MainActor 刷新 Store / 棋盘
Task {
    for await snapshot in await liveSession.subscribeSnapshots() {
        await MainActor.run {
            self.liveSnapshot = snapshot
        }
    }
}

// 2. 启动后台推送监听与每秒读秒计时器
await liveSession.startListening(enableClockTicker: true)
```

`LiveGameSnapshot` 包含渲染对局舞台所需的全部状态：
- **阶段与身份**：`phase`（`.idle` / `.playing` / `.enteringBroadcast(UUID)` / `.spectating` / `.ended(summary:)`）、`roomKey`、`gameNo`、`myColor`、`currentTurn`、`isMyTurn`、`isGameOver`。
- **棋盘与时钟**：`boardSize`、`grid`、`moves`、`blackCaptures`、`whiteCaptures`、`users`、`rule`、`clocks`。
- **待确认交互请求**：`pendingUndo`（悔棋请求）、`pendingScoring`（点目结果确认）、`pendingDraw`（和棋请求）、`pendingRematch`（再来一局请求）、`pendingAdmitWin`。
- **结算与直播附加信息**：`outcome: LiveGameOutcome?`、`liveComments`（直播讲解员评注）、`latestWinRate` / `winRateHistory`（直播间内嵌胜率）、`supportConfig`（形势竞猜阶段配置）、` snapshot.sgfGame()`（随时一键转为 `SGFGame` 供保存或复盘）。

### 5.2 在线对弈流程与局内操作

当收到 `.enterRoom(notify)` 或通过 `queryActiveGameLock()` 检测到未结束的对局房间时：

```swift
// 1. 绑定对局房间并向服务端拉取完整棋局环境
await liveSession.attachLiveRoom(
    roomKey: notify.roomKey,
    users: notify.gameUsers
)
try await liveSession.syncEnvironment()

// 2. 局内交互操作（均自动携带当前 roomKey 与 synSeqID）
_ = try await liveSession.playMove(x: 15, y: 3)   // 落子
_ = try await liveSession.pass()                  // 停一手（虚手）
_ = try await liveSession.requestScoring()        // 申请点目
_ = try await liveSession.answerScoring(accept: true) // 同意/拒绝点目结果
_ = try await liveSession.requestUndo()           // 申请悔棋
_ = try await liveSession.answerUndo(accept: false)
_ = try await liveSession.requestAIJudge()        // 申请 AI 裁决
_ = try await liveSession.resign()                // 认输
```

### 5.3 直播观战流程与心跳续期

进入直播间观战支持防竞态的「两阶段挂载」（防止快速切换房间时旧房间的延迟响应覆盖新房间状态）：

```swift
// 1. 生成本次进房请求令牌，将快照置为 .enteringBroadcast(requestID)
let requestID = await liveSession.prepareForBroadcastRoom(roomBrief)

// 2. 调用直播服务进入房间，拉取初始全量操作流
let response = try await sdk.broadcast.enterRoom(roomBrief)

// 3. 校验 requestID 仍为最新后完成挂载，自动重放历史着法并开始接收实时落子推送
_ = await liveSession.completeBroadcastEntry(
    roomBrief,
    requestID: requestID,
    response: response
)

// 4. 观战期间定期向该广播节点发送观战心跳续期
_ = try await sdk.broadcast.sendBroadcastHeartbeat(
    broadcastServer: roomBrief.broadcastServer,
    seq: 0,
    enteredRoomKeys: [roomBrief.roomKey]
)

// 5. 退出观战时通知服务端并重置会话
try await sdk.broadcast.leaveRoom(roomBrief)
await liveSession.reset()
```

---

## 6. 各领域业务服务 API 速查

### 6.1 大厅匹配、约战与擂台挑战 (`sdk.matchmaking`)

类型为 `YehuMatchmakingService`：

- **匹配服初始化与对局锁恢复**：
  - `loginGameSvrMgr(supportFlyCutter:)`：登录对局管理服务（返回结果内含 `lockResponse`，若 `activeRoomKey != nil` 说明账号有尚未结束的对局可断线重连）。
  - `queryActiveGameLock()`：单独查询当前进行中的对局锁。
- **场次信息与自动匹配**：
  - `fetchFieldOnlineCounts()` / `fetchFieldConfigs()` / `checkFieldPermission(fieldIDs:)`：查询各场次（见 `FoxFieldConst`，如 `.board19_5m30s3`、`.board19_1m20s3` 等）在线人数、用时规则与准入权限。
  - `startAutoMatch(fieldID:onlyAdjoinGrade:color:)` / `cancelAutoMatch()`：发起或取消自动匹配。
  - `answerAutoMatchConfirm(inviterID:sessionID:accept:)`：响应 `.autoInviteConfirm` 匹配确认推送。
- **指定棋友约战与规则协商**：
  - `invitePlayer(targetUID:rule:fieldID:)` / `cancelInvite(sessionID:)`：向指定 UID 发起对局邀请。
  - `changeGameRule(sessionID:rule:negotiationInfo:)` / `answerGameRule(sessionID:accept:rule:negotiationInfo:)`：在收到 `.gameRuleConfirm` 时修改或接受对局条件。
  - `lookupInviteRoomCode(_:)`：按房间口令查询约战信息。
- **擂台/挑战赛报名**：
  - `fetchChallengeRoomInfo(roomID:)`、`registerChallenge(roomKey:)`、`unregisterChallenge(roomKey:type:)`、`fetchChallengeRegisterList(roomKey:)`。

### 6.2 直播房间、观众列表与观战互动 (`sdk.broadcast` / `sdk.interaction`)

- **`sdk.broadcast` (`YehuBroadcastService`)**：
  - `fetchHomeRooms(startIndex:count:)`：拉取首页推荐与热门直播间列表（返回 `[LiveRoomBrief]`）。
  - `fetchRooms(filter:startIndex:count:)`：按分类筛选（`BroadcastRoomFilterType`：`.homeAll` / `.proAndTopDan` / `.hotRooms` / `.feidao`）。
  - `fetchShareRoomInfo(roomKey:broadcastServer:)`：获取直播间观众人数、双方支持率总额等扩展信息。
  - `fetchSpectators(roomKey:gamerUIDs:)` / `subscribeRoomUsers(roomKey:)` / `unsubscribeRoomUsers(roomKey:)`：拉取并订阅房间观众进出动态。
- **`sdk.interaction` (`YehuSpectatorInteractionService`)**：
  - `fetchSupportBetInfo(roomKey:gameNo:stage:startIndex:count:)`：查询当前对局指定阶段（`stage` 可由 `GameSupportConfig.preferredQueryStage(forMoveCount:)` 推算）的形势竞猜池、双方赔率与支持明细。
  - `placeSupportBet(roomKey:gameNo:stage:targetUID:money:item:)`：参与观战形势竞猜支持黑方或白方。
  - `fetchVoteInfo(voteRoundKey:)` / `submitVote(voteRoundKey:choice:ticket:freeVote:)`：直播间选点/胜负投票互动。
  - `fetchMagicEmojiInfo()` / `sendMagicEmoji(roomKey:gameNo:emoji:)`：对局内互动表情。
  - `fetchSkins(type:sceneID:)` / `selectSkin(type:skinID:sceneID:)`：账号云端棋盘/棋子皮肤选项。

### 6.3 云端棋谱、榜单、棋手档案与资讯 (`sdk.httpClient` / `sdk.homePage`)

- **`sdk.httpClient` (`YehuGoClient`)**（无需建立 FGW 长连接即可调用的公开/签名 HTTP 接口）：
  - `fetchDynamicServerConfig(useFallbackOnError:)`：动态获取可用网关与聊天节点列表（`DynamicServerConfiguration`）。
  - `fetchChessBookList(category:count:srcUID:dstUID:lastCode:token:username:)`：分页拉取云端棋谱摘要列表（`ChessBookCategory`：`.highDanLive` 高段直播、`.topFeatured` 精选、`.playerGames` 指定棋手对局、`.myFavorites` 我的收藏；传入上一页末尾 `chessID` 作为 `lastCode` 即可翻页）。
  - `fetchChessBookDetail(chessID:srcUID:token:translate:)`：下载完整云端棋谱，调用 `detail.parseSGF()` 即可转为 `SGFGame`。
  - `fetchMonthlyLeaderboard()`：获取月度人气棋手排行榜（`[MonthlyRankPlayer]`）。
  - `fetchPlayerProfile(uid:)` / `fetchPlayerProfile(nickname:)`：查询棋手详细战绩、段位（可配合 `FoxRankFormatter` 格式化职业/业余段位与国籍）及头像地址 `profile.resolvedAvatarURL()`。
  - `fetchNews(page:type:startIndex:count:)`：获取围棋赛事新闻列表（`[NewsItem]`）。
- **`sdk.homePage` (`YehuHomePageService`)**：
  - `fetchBanners()`：获取大厅活动横幅（客户端侧按需过滤展示类型）。
  - `fetchLivePreviews()` / `subscribeLivePreview(liveKey:)` / `unsubscribeLivePreview(liveKey:)`：拉取近期大赛直播预告日程并订阅开播提醒。

### 6.4 好友社交、大厅在线列表与房间/私信聊天 (`sdk.social` / `sdk.pcChat`)

- **个人资料与对局历史 (`sdk.social`)**：
  - `fetchUserInfoPanel(targetUID:targetName:)`：获取棋手资产、升降级条件、近期战绩串（`lastPerf`）与会员状态。
  - `updateUserSignature(uid:signature:)`：更新个人签名。
  - `fetchHistoryGameRecords(whiteUID:blackUID:)`：查询两名棋手之间的历史交手记录。
  - `uploadRecordChessbook(...)`：上传自摆/记谱棋谱到云端。
- **关注好友、黑名单与大厅棋友 (`sdk.social`)**：
  - `fetchFollowList(uid:page:pageCount:)` / `addFollow(uid:targetUID:)` / `deleteFollow(uid:targetUID:)`：管理关注列表及好友在线状态（`FoxUserOnlineState`）。
  - `addBlacklist(uid:targetUID:)` / `removeBlacklist(uid:targetUID:)` / `checkBlacklist(uid:targetUID:)`：管理黑名单。
  - `subscribeLobbyUsers(lobbyID:)` / `sendLobbyUserListHeartbeat(lobbyID:)` / `unsubscribeLobbyUsers(lobbyID:)`：订阅大厅在线棋友列表。
- **房间公屏聊天（双通道互补）**：
  1. **FGW 房间聊天 (`sdk.social`)**：`let node = try await sdk.social.discoverRoomChatServer(roomKey: key)` -> `enterRoomChat(roomKey:chatNode:)` -> `sendRoomChatMessage(...)`（通过 `FGWPushEvent.roomChatMessage` 接收）。
  2. **跨端观战聊天服 (`sdk.pcChat: PCChatClient`)**：热门直播间观众弹幕常经由独立聊天节点广播，可通过 `await sdk.pcChat.connectAndLogin(nodes: config.oldChatNodes, uid: myUID, sessionToken: myToken)` 登录并 `enterRoom(roomKey)`，监听 `await sdk.pcChat.eventStream()` 中的 `.message(pcMsg)`，调用 `pcMsg.toRoomChatMessage(activeRoomKey: roomKey)` 即可统一合并展示。
- **棋友私信 (`sdk.social`)**：
  - `fetchPrivateChatUsers(lastUID:lastChatID:maxCount:)`、`fetchPrivateChatHistory(targetUID:limit:)`、`sendPrivateChat(targetUID:content:)`、`fetchPrivateChatUnreadCounts()`、`markPrivateChatRead(targetUID:maxChatID:)`。

### 6.5 账号资产、任务奖励与系统通知 (`sdk.account`)

类型为 `YehuAccountService`：

- **会员与每日奖励**：
  - `fetchVipInfo()`：查询黄金/铂金/自习室会员到期时间。
  - `fetchTaskCurStatusList(uid:...)` / `fetchTaskAwardList(uid:...)`：拉取每日任务进度与待领取奖励列表。
  - `claimTaskAward(uid:awardID:)` / `claimAllTaskAwards(uid:)` / `claimAllCurrentTaskAwards(uid:taskBillIDs:)`：一键领取任务奖励。
  - `fetchAppOnlineTreeStatus(uid:treeType:)` / `claimAppOnlineTreeAward(uid:treeType:)`：查询并领取在线时长奖励树。
- **系统通知收件箱**：
  - `fetchRecentSystemNotices(markRead:)` / `fetchSystemNoticeCategories(uid:)` / `fetchSystemNoticeList(uid:category:lastNoticeID:limit:)`：按分类查询系统通知（竞猜结算、狐币到账、赛事通知等）。
  - `markSystemNoticeRead(uid:noticeID:)` / `deleteSystemNotice(uid:noticeID:)`：标记已读或删除通知。

---

## 7. AI 局势分析与本地 KataGo 引擎驱动

### 7.1 统一分析局面输入 (`GoAnalysisPosition`)

`GoAnalysisPosition` 将对弈快照（`LiveGameSnapshot`）、本地/云端棋谱（`SGFGame`）与自由摆棋分支统一抽象为不可变局面描述，确保让子置子、贴目、规则集（`KataGoRuleSet`）与下一手行棋方在所有分析路径上完全一致：

```swift
// 从 SGF 棋谱构造（也可从 LiveGameSnapshot 构造：GoAnalysisPosition(snapshot: liveSnapshot)）
let fullPosition = GoAnalysisPosition(sgf: sgfGame, fallbackRules: .chinese)

// 截取到第 68 手的局面，或追加试下变化分支
let turn68 = fullPosition.prefix(68)
let variation = turn68.withMoves([GoMove(index: 69, color: turn68.nextPlayer, x: 3, y: 3)])

// 统一生成缓存键与云端形势判断请求（符合 DependencyBoundaryTests 规范）
let cacheKey = turn68.cacheKey(config: kataGoConfig)
let remoteReq = turn68.judgementRequest(uid: myUID)
```

### 7.2 本地多线程分析引擎 (`LocalKataGoAnalysisEngine`)

`LocalKataGoAnalysisEngine` (`actor`) 通过 KataGo Analysis JSON 协议驱动长驻分析进程，支持并发查询、搜索中实时流式回调（`onUpdate`）、候选点主变化（PV）、领地归属网格（`ownershipGrid`）、策略先验热力图（`policyGrid`）、人类棋风拟合（HumanSL）以及局部死活框选分析（`allowMoves`）：

```swift
let config = LocalKataGoConfig.autoDiscover() // 自动扫描本机 Homebrew KataGo 可执行文件与权重模型
let analysisEngine = LocalKataGoAnalysisEngine(config: config)

// 可选：限制仅分析右上角矩形区域内的选点
let cornerFilter = KataGoMoveFilter.rectRegion(
    player: turn68.nextPlayer,
    minX: 11, maxX: 18, minY: 0, maxY: 7,
    boardSize: turn68.boardSize
)

let finalResult = try await analysisEngine.analyzePosition(
    turn68,
    maxVisits: config.maxVisits,
    includeOwnershipStdev: false,
    reportDuringSearchEvery: config.streamingReportIntervalSeconds,
    priority: 10,
    allowMoves: [cornerFilter],
    onUpdate: { partial in
        // 搜索进行中的实时增量结果 (partial.isDuringSearch == true)
    }
)

// 结果提取：
// finalResult.blackWinRatePercent / finalResult.blackScoreLead
// finalResult.candidates ([AICandidateMove]: 含坐标、胜率、目差、计算量 visits 与 pv 变化序列)
// finalResult.territoryOverlay() / finalResult.estimatedFinalScore(on: turn68.replay().grid)
```

对于整局棋谱快速复盘生成胜率曲线，可调用 `analyzeGameTurns(...)` 并配合 `KataGoFullScanStrideMode` 采样手数列表。

### 7.3 本地 GTP 对弈引擎 (`LocalKataGoGTPEngine`)

`LocalKataGoGTPEngine` (`actor`) 用于沙盒模式下与本地 KataGo 进行人机对弈或终局死子点目：

- `generateMove(boardSize:komi:setupBlack:setupWhite:moves:for:rules:)`：请求 AI 生成下一手落子坐标（当 `rawVertex.lowercased() == "resign"` 时表示 AI 认输，`"pass"` 表示停着）。
- `finalScore(boardSize:komi:setupBlack:setupWhite:moves:rules:)`：计算终局死子列表与最终胜负目差（`KataGoFinalScoreResult`）。

### 7.4 环境探测、磁盘缓存、复盘统计与进程回收

- **环境探测与跑分 (`KataGoEnvironmentProbe`)**：
  - `KataGoEnvironmentProbe.probe(binaryPath:configuredBackend:)`：校验可执行文件版本、编译后端（Metal / OpenCL / Eigen）及兼容性提示。
  - `KataGoEnvironmentProbe.runBenchmark(config:visits:...)`：实测不同搜索线程数下的 `visits/s` 并给出推荐线程数。
- **持久化磁盘缓存 (`LocalKataGoAnalysisCache.shared`)**：
  - `await LocalKataGoAnalysisCache.shared.lookup(key: cacheKey, minVisits: targetVisits)` / `store(key:result:)`：跨会话复用高计算量局面评估结果。
- **整局复盘恶手统计 (`GameReviewSummary`)**：
  - 将每手分析存入 `[Int: MoveStepAnalysis]` 后，调用 `GameReviewSummary.build(from: analyses, boardSize: 19)` 即可自动按布局/中盘/官子三阶段统计黑白双方 AI 一选/三选吻合度、平均胜率损失、恶手/失误计数（`MoveQualityGrade`）及全场最大失误手列表（`topBlunders`）。
- **零孤儿进程与 CoreML/ANE 临时编译产物回收 (`KataGoManagedProcessRegistry`)**：
  - 应用退出时（`applicationWillTerminate`），务必同步调用：
    ```swift
    KataGoManagedProcessRegistry.shared.terminateAllSynchronously()
    ```
    以确保所有 KataGo 子进程、临时 `.cfg` 配置文件及各进程在 `$TMPDIR` 下产生的 `model_<pid>_*.mlmodelc` 临时模型被干净清理。
  - 若需统计或手动清理历史残留的 CoreML 临时编译包与 `e5rt` ANE 缓存，可调用 `KataGoManagedProcessRegistry.shared.compiledCoreMLCacheStats()` 与 `purgeCompiledCoreMLCaches(includeANECache: true)`。

### 7.5 远端云形势判断与复盘报告 (`sdk.ai`)

当用户未安装本地 KataGo 时，可通过 `sdk.ai` (`YehuAIAnalysisService`) 使用云端分析能力：

- `requestPositionalJudgement(_:)`：传入 `position.judgementRequest(uid: myUID)` 获取远端胜率、目差与形势领地矩阵（可用 `RemoteStepEvaluation(turnNumber:response:)` 包装后直接写入 `MoveStepAnalysis.remote`）。
- `requestNewJueyiReplay(uid:qipuID:)` / `fetchJueyiHistory(uid:token:...)` / `fetchJueyiReportResult(chessID:uid:token:)`：查询云端历史复盘胜率走势点（`[JueyiWinRatePoint]`）与吻合度统计。

---

## 8. 错误处理、静默日志与通信诊断

### 8.1 错误类型与可读文案转换

- **`YehuGoError`**：框架统一抛出的网络与会话错误枚举（均实现 `LocalizedError`），核心分支包括：
  - `.notConnected` / `.connectionFailed(String)` / `.connectionClosed(String)`
  - `.rpcTimeout(messageID: Int32, seconds: Double)`
  - `.httpStatus(Int, String)` / `.serverError(code: Int, message: String)` / `.decodingFailed(String)`
- **`GoMoveError`**：本地棋盘落子规则错误（`.outOfBounds` / `.occupied` / `.suicide` / `.ko`）。
- **业务错误码本地化描述**：
  - 登录返回码：`YehuLoginErrorCode.describe(code, fallback: rawDesc)`
  - 房间与对局操作码：`FoxRoomErrorFormatter.describe(errorCode)`
  - 终局原因格式化：`FoxRoomErrorFormatter.formatGameEndReason(reason, winner: winner, points: points, desc: desc)`

### 8.2 结构化静默日志 (`YehuGoLogger`)

`YehuGoLogger.shared` 默认开启文件落盘，不会向标准输出刷屏，且在写入前自动对 URL 与报文中的验证码、密码、Token 等敏感字段做脱敏处理：

- **默认日志文件路径**：
  ```text
  ~/Library/Logs/YehuGoKit/yehugokit.log
  ```
- **常用接口**：
  - `YehuGoLogger.shared.info("Store", "Entered room \(roomID)")`（支持 `.debug` / `.info` / `.warn` / `.error`）
  - `YehuGoLogger.shared.setSink(customSink)`：挂载遵循 `YehuLogSink` 的内存订阅器，供客户端诊断窗口实时展示运行日志。

### 8.3 节点测速与实时通信抓包

- **网关连通性探测**：`try await FGWConnection.probeHeartbeat(host: node.ip, port: UInt16(node.port))` 返回 TCP 建连耗时与握手探测结果（`FGWProbeResult`）。
- **实时收发包追踪**：`sdk.sessionClient.subscribePacketTrace()` 返回 `AsyncStream<FGWPacketRecord>`（也可通过 `sdk.sessionClient.recentPacketTrace(limit:)` 读取环形缓冲区快照），每条记录包含方向（`.tx` / `.rxRPC` / `.rxPush` / `.rxOpError`）、目标服务名 `serviceName`、往返耗时 `latencyMs` 以及结构化字段树预览 `decodedTree`，用于驱动客户端内置的「FGW 实时抓包监视器」。
