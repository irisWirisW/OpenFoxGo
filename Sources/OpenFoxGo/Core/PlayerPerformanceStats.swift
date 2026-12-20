import Foundation
import YehuGoKit

/// Rank-tier filter for Lobby online player lists.
enum LobbyRankTierFilter: Int, CaseIterable, Equatable, Sendable {
    case all = 0
    case pro = 1
    case highDan = 2 // 7D - 9D
    case midDan = 3  // 1D - 6D
    case kyu = 4     // 18K - 1K

    var displayName: String {
        switch self {
        case .all: return "全部段位"
        case .pro: return "职业棋手"
        case .highDan: return "高段 7D-9D"
        case .midDan: return "中段 1D-6D"
        case .kyu: return "级位 18K-1K"
        }
    }

    func matches(_ user: LobbyPlayerEntry) -> Bool {
        switch self {
        case .all:
            return true
        case .pro:
            return user.occupation > 0 || user.grade >= 101
        case .highDan:
            return user.occupation == 0 && user.grade >= 25 && user.grade <= 27
        case .midDan:
            return user.occupation == 0 && user.grade >= 19 && user.grade <= 24
        case .kyu:
            return user.occupation == 0 && user.grade > 0 && user.grade <= 18
        }
    }
}

/// Pure helper for filtering & sorting Lobby online players (followed friends pinned to top).
enum LobbyUserFilterEngine {
    static func filterAndSort(
        users: [LobbyPlayerEntry],
        query: String,
        statusIndex: Int,
        rankTier: LobbyRankTierFilter,
        onlyFollowed: Bool,
        followedUIDs: Set<Int64>
    ) -> [LobbyPlayerEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = users.filter { user in
            if onlyFollowed && !followedUIDs.contains(user.uid) {
                return false
            }
            let matchesStatus: Bool = {
                switch statusIndex {
                case 1: return user.status == .idle
                case 2: return user.status == .playing
                case 3: return user.status == .watching
                default: return true
                }
            }()
            guard matchesStatus else { return false }
            guard rankTier.matches(user) else { return false }
            guard !q.isEmpty else { return true }
            return user.displayName.lowercased().contains(q)
                || String(user.uid).contains(q)
                || user.rankDisplay.lowercased().contains(q)
        }
        // Stable partition: followed players pinned first, preserving server ordering within each group.
        var pinned: [LobbyPlayerEntry] = []
        var others: [LobbyPlayerEntry] = []
        pinned.reserveCapacity(filtered.count)
        others.reserveCapacity(filtered.count)
        for u in filtered {
            if followedUIDs.contains(u.uid) {
                pinned.append(u)
            } else {
                others.append(u)
            }
        }
        return pinned + others
    }
}

/// Recent 20-game performance, Black/White winrate split, and rank promotion progress calculator.
struct PlayerPerformanceStats: Equatable, Sendable {
    let sampleCount: Int
    let wins: Int
    let losses: Int
    let blackWins: Int
    let blackLosses: Int
    let whiteWins: Int
    let whiteLosses: Int
    /// Recent match outcome symbols (newest first, e.g. `"胜胜负胜…"`).
    let recentTrendString: String
    /// Raw server promotion/demotion rule string (e.g. `"近20局胜14局升段"`).
    let upDownCondition: String
    /// Raw server recent performance string (e.g. `"近10局 7胜3负"`).
    let lastPerf: String

    var winRatePercent: Double {
        let total = wins + losses
        return total > 0 ? (Double(wins) / Double(total)) * 100.0 : 0
    }

    var blackWinRatePercent: Double {
        let total = blackWins + blackLosses
        return total > 0 ? (Double(blackWins) / Double(total)) * 100.0 : 0
    }

    var whiteWinRatePercent: Double {
        let total = whiteWins + whiteLosses
        return total > 0 ? (Double(whiteWins) / Double(total)) * 100.0 : 0
    }

    var blackWhiteSummary: String {
        let bTotal = blackWins + blackLosses
        let wTotal = whiteWins + whiteLosses
        let bText = bTotal > 0
            ? String(format: "执黑 %d胜%d负 (%.0f%%)", blackWins, blackLosses, blackWinRatePercent)
            : "执黑暂无"
        let wText = wTotal > 0
            ? String(format: "执白 %d胜%d负 (%.0f%%)", whiteWins, whiteLosses, whiteWinRatePercent)
            : "执白暂无"
        return "\(bText)  ·  \(wText)"
    }

    var overallSummary: String {
        let total = wins + losses
        guard total > 0 else { return "暂无近期完整对局样本" }
        return String(format: "近 %d 局：%d胜 %d负（胜率 %.1f%%）", total, wins, losses, winRatePercent)
    }

    /// Computes stats from recent `ChessBookSummary` games (up to 20) and optional `UserInfoPanelResponse`.
    static func compute(
        uid: Int64,
        panel: UserInfoPanelResponse?,
        recentGames: [ChessBookSummary],
        maxGames: Int = 20
    ) -> PlayerPerformanceStats {
        let sample = Array(recentGames.prefix(maxGames))
        var wins = 0
        var losses = 0
        var bWins = 0
        var bLosses = 0
        var wWins = 0
        var wLosses = 0
        var trendChars: [String] = []

        for game in sample {
            // Winner coding in ChessBookSummary: 1 = Black, 2 = White
            let isBlack = (game.blackUID == uid)
            let isWhite = (game.whiteUID == uid)
            guard isBlack || isWhite else { continue }
            guard game.winner == 1 || game.winner == 2 else { continue }
            let didWin = (isBlack && game.winner == 1) || (isWhite && game.winner == 2)
            if didWin {
                wins += 1
                if isBlack { bWins += 1 } else { wWins += 1 }
                trendChars.append("胜")
            } else {
                losses += 1
                if isBlack { bLosses += 1 } else { wLosses += 1 }
                trendChars.append("负")
            }
        }

        return PlayerPerformanceStats(
            sampleCount: wins + losses,
            wins: wins,
            losses: losses,
            blackWins: bWins,
            blackLosses: bLosses,
            whiteWins: wWins,
            whiteLosses: wLosses,
            recentTrendString: trendChars.joined(),
            upDownCondition: panel?.upDownCondition.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            lastPerf: panel?.lastPerf.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
    }
}
