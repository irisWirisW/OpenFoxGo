import Foundation
import YehuGoKit

extension LiveGameSnapshot {
    var gameEndDisplay: String {
        guard let outcome else { return "胜负未定" }
        switch outcome {
        case .roomClosed: return "房间已关闭"
        case .broadcastClosed: return "观战房间已关闭"
        case .readyTimeout: return "准备超时，房间已关闭"
        case .draw: return "和棋"
        case .invalid:
            if let tips = lastGameResult?.invalidGameTips, !tips.isEmpty { return tips }
            return "无效对局（不计胜负）"
        case .win(let color, let method):
            let side = color == .black ? "黑" : "白"
            switch method {
            case .score(let hundredths):
                return String(format: "%@胜 %.2f 子", side, Double(hundredths) / 100)
            case .resignation: return "\(side)中盘胜"
            case .time: return "\(side)超时胜"
            case .forfeit: return "\(side)不战胜"
            case .decision: return "\(side)胜"
            @unknown default: return "\(side)胜"
            }
        case .unknown:
            return "胜负未定"
        @unknown default:
            return "胜负未定"
        }
    }
}
