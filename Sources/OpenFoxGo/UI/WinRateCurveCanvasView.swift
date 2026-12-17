import AppKit
import Foundation
import YehuGoKit

/// Interactive CoreGraphics Dual-Series Black Winrate & Score-Lead Curve.
/// Supports rendering Local KataGo (`points`, jade) alongside Remote Cloud Analysis (`secondaryPoints`, indigo),
/// switching between Winrate %, Score Lead (±目差), and Dual Overlay, marking blunder/mistake turns,
/// and click/drag scrubbing to inspect or jump to any move number.
final class WinRateCurveCanvasView: NSView {
    enum MetricMode: Int, CaseIterable {
        case winRate = 0
        case scoreLead = 1
        case dual = 2

        var shortTitle: String {
            switch self {
            case .winRate: return "胜率"
            case .scoreLead: return "目差"
            case .dual: return "双轨"
            }
        }

        var next: MetricMode {
            MetricMode(rawValue: (rawValue + 1) % MetricMode.allCases.count) ?? .winRate
        }
    }

    var points: [JueyiWinRatePoint] = [] { didSet { needsDisplay = true } }
    var secondaryPoints: [JueyiWinRatePoint] = [] { didSet { needsDisplay = true } }
    var primaryLabel: String = "本地 KataGo" { didSet { needsDisplay = true } }
    var secondaryLabel: String = "远端云分析" { didSet { needsDisplay = true } }
    var emptyHintText: String = "落子后自动生成本地 KataGo 与远端云局势双胜率曲线" { didSet { needsDisplay = true } }
    var currentMove: Int = 0 { didSet { needsDisplay = true } }
    var metricMode: MetricMode = .dual { didSet { needsDisplay = true } }
    /// Turn numbers classified as major blunders (highlighted with vermilion dots on the curve).
    var blunderTurnNumbers: Set<Int> = [] { didSet { needsDisplay = true } }
    /// Turn numbers classified as mistakes (highlighted with amber dots on the curve).
    var mistakeTurnNumbers: Set<Int> = [] { didSet { needsDisplay = true } }
    var onSelectMove: ((Int) -> Void)?

    private let headerH: CGFloat = 21
    private let padH: CGFloat = 8
    private var modePillRect: CGRect = .zero

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !modePillRect.isEmpty && modePillRect.contains(pt) {
            metricMode = metricMode.next
            return
        }
        guard pt.y >= headerH else { return }
        scrub(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !modePillRect.isEmpty && modePillRect.contains(pt) { return }
        guard pt.y >= headerH else { return }
        scrub(with: event)
    }

    private var combinedSortedMoves: [Int] {
        let all = Set(points.map(\.moveNumber)).union(secondaryPoints.map(\.moveNumber))
        return all.sorted()
    }

    private func xAxisBounds(moves: [Int]) -> (minMove: CGFloat, maxMove: CGFloat) {
        let lo = CGFloat(moves.first ?? 0)
        let hiVal = max(moves.last ?? 1, currentMove > 0 ? currentMove : 1)
        let hi = max(lo + 1, CGFloat(hiVal))
        return (lo, hi)
    }

    private func scrub(with event: NSEvent) {
        let moves = combinedSortedMoves
        guard !moves.isEmpty, bounds.width > 12 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let plotW = max(1, bounds.width - padH * 2)
        let ratio = max(0, min(1, (pt.x - padH) / plotW))
        let (minMove, maxMove) = xAxisBounds(moves: moves)
        let targetMove = Double(minMove) + Double(ratio) * Double(maxMove - minMove)
        if let nearest = moves.min(by: { abs(Double($0) - targetMove) < abs(Double($1) - targetMove) }) {
            onSelectMove?(nearest)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds

        // Subtle surface background
        let bgPath = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.035).cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.09).cgColor)
        ctx.setLineWidth(0.8)
        ctx.addPath(bgPath)
        ctx.strokePath()

        let plotTop = headerH + 2
        let plotBottom = max(plotTop + 1, rect.height - 6)
        let plotW = max(1, rect.width - padH * 2)
        let plotH = max(1, plotBottom - plotTop)
        let midY = plotTop + plotH * 0.5

        // Horizontal guide lines (25% / 75%)
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.07).cgColor)
        ctx.setLineWidth(0.7)
        for pct in [0.25, 0.75] {
            let y = plotTop + plotH * pct
            ctx.move(to: CGPoint(x: 4, y: y))
            ctx.addLine(to: CGPoint(x: rect.width - 4, y: y))
        }
        ctx.strokePath()

        // 50% / 0目 equilibrium dashed line (neutral color so amber score-lead track never collides with it)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.9)
        ctx.setLineDash(phase: 0, lengths: [3.5, 3.5])
        ctx.move(to: CGPoint(x: 4, y: midY))
        ctx.addLine(to: CGPoint(x: rect.width - 4, y: midY))
        ctx.strokePath()
        ctx.restoreGState()

        let primarySorted = points.sorted { $0.moveNumber < $1.moveNumber }
        let secondarySorted = secondaryPoints.sorted { $0.moveNumber < $1.moveNumber }

        guard !primarySorted.isEmpty || !secondarySorted.isEmpty else {
            modePillRect = .zero
            let hint = emptyHintText as NSString
            let attrs = CanvasText.attributes(
                size: 11,
                weight: .regular,
                kind: .system,
                color: StudioTheme.tertiaryText
            )
            let sz = hint.size(withAttributes: attrs)
            hint.draw(at: CGPoint(x: max(6, (rect.width - sz.width) / 2), y: (rect.height - sz.height) / 2), withAttributes: attrs)
            return
        }

        let allMoves = combinedSortedMoves
        let (minMove, maxMove) = xAxisBounds(moves: allMoves)
        let span = max(1, maxMove - minMove)

        let scoreSeries = primarySorted.isEmpty ? secondarySorted : primarySorted
        let maxAbsLead: Double = {
            let maxVal = scoreSeries.map { abs($0.scoreLead) }.max() ?? 15.0
            return max(15.0, min(50.0, ceil(maxVal / 5.0) * 5.0))
        }()

        func xCoord(_ moveNum: Int) -> CGFloat {
            let norm = max(0, min(1, (CGFloat(moveNum) - minMove) / span))
            return padH + norm * plotW
        }

        func yCoordWinRate(_ blackWR: Double) -> CGFloat {
            let norm = max(0, min(1, blackWR / 100.0))
            return plotTop + (1.0 - norm) * plotH
        }

        func yCoordScoreLead(_ lead: Double) -> CGFloat {
            let clamped = max(-maxAbsLead, min(maxAbsLead, lead))
            let norm = (clamped + maxAbsLead) / (2.0 * maxAbsLead)
            return plotTop + (1.0 - norm) * plotH
        }

        func primaryY(_ pt: JueyiWinRatePoint) -> CGFloat {
            metricMode == .scoreLead ? yCoordScoreLead(pt.scoreLead) : yCoordWinRate(pt.blackWinRate)
        }

        // Primary area fill + curve (Local KataGo — jade)
        if primarySorted.count >= 2 {
            let linePath = CGMutablePath()
            let areaPath = CGMutablePath()
            for (idx, pt) in primarySorted.enumerated() {
                let x = xCoord(pt.moveNumber)
                let y = primaryY(pt)
                if idx == 0 {
                    linePath.move(to: CGPoint(x: x, y: y))
                    areaPath.move(to: CGPoint(x: x, y: midY))
                    areaPath.addLine(to: CGPoint(x: x, y: y))
                } else {
                    linePath.addLine(to: CGPoint(x: x, y: y))
                    areaPath.addLine(to: CGPoint(x: x, y: y))
                }
            }
            let lastX = xCoord(primarySorted.last!.moveNumber)
            areaPath.addLine(to: CGPoint(x: lastX, y: midY))
            areaPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(areaPath)
            ctx.clip()
            let colors = [
                StudioTheme.jade.withAlphaComponent(0.20).cgColor,
                StudioTheme.indigo.withAlphaComponent(0.08).cgColor,
            ]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: plotTop), end: CGPoint(x: 0, y: plotBottom), options: [])
            }
            ctx.restoreGState()

            ctx.setStrokeColor(StudioTheme.jade.cgColor)
            ctx.setLineWidth(1.9)
            ctx.addPath(linePath)
            ctx.strokePath()
        } else if let single = primarySorted.first {
            let cx = xCoord(single.moveNumber)
            let cy = primaryY(single)
            ctx.setFillColor(StudioTheme.jade.cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7))
        }

        // Dual mode: overlay Black score-lead curve in warm amber (falls back to remote series when local is empty)
        if metricMode == .dual {
            if scoreSeries.count >= 2 {
                let scorePath = CGMutablePath()
                for (idx, pt) in scoreSeries.enumerated() {
                    let x = xCoord(pt.moveNumber)
                    let y = yCoordScoreLead(pt.scoreLead)
                    if idx == 0 {
                        scorePath.move(to: CGPoint(x: x, y: y))
                    } else {
                        scorePath.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                ctx.saveGState()
                ctx.setStrokeColor(StudioTheme.amber.withAlphaComponent(0.88).cgColor)
                ctx.setLineWidth(1.4)
                ctx.addPath(scorePath)
                ctx.strokePath()
                ctx.restoreGState()
            } else if let single = scoreSeries.first {
                let cx = xCoord(single.moveNumber)
                let cy = yCoordScoreLead(single.scoreLead)
                ctx.setFillColor(StudioTheme.amber.cgColor)
                ctx.fillEllipse(in: CGRect(x: cx - 3, y: cy - 3, width: 6, height: 6))
            }
        }

        // Secondary curve (Remote Cloud Analysis — indigo dashed)
        if secondarySorted.count >= 2 {
            let remotePath = CGMutablePath()
            for (idx, pt) in secondarySorted.enumerated() {
                let x = xCoord(pt.moveNumber)
                let y = primaryY(pt)
                if idx == 0 {
                    remotePath.move(to: CGPoint(x: x, y: y))
                } else {
                    remotePath.addLine(to: CGPoint(x: x, y: y))
                }
            }
            ctx.saveGState()
            ctx.setStrokeColor(StudioTheme.indigo.cgColor)
            ctx.setLineWidth(1.7)
            ctx.setLineDash(phase: 0, lengths: [4.5, 2.5])
            ctx.addPath(remotePath)
            ctx.strokePath()
            ctx.restoreGState()
        } else if let single = secondarySorted.first {
            let cx = xCoord(single.moveNumber)
            let cy = primaryY(single)
            ctx.setFillColor(StudioTheme.indigo.cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7))
        }

        // Blunder / Mistake turn markers along primary series
        if !blunderTurnNumbers.isEmpty || !mistakeTurnNumbers.isEmpty {
            let sourcePoints = primarySorted.isEmpty ? secondarySorted : primarySorted
            for pt in sourcePoints {
                let isBlunder = blunderTurnNumbers.contains(pt.moveNumber)
                let isMistake = !isBlunder && mistakeTurnNumbers.contains(pt.moveNumber)
                guard isBlunder || isMistake else { continue }
                let cx = xCoord(pt.moveNumber)
                let cy = primaryY(pt)
                let r: CGFloat = isBlunder ? 3.2 : 2.3
                let dotRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.setFillColor((isBlunder ? StudioTheme.vermilion : StudioTheme.amber).cgColor)
                ctx.fillEllipse(in: dotRect)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
                ctx.setLineWidth(isBlunder ? 1.0 : 0.7)
                ctx.strokeEllipse(in: dotRect)
            }
        }

        // Subtle Y-axis edge scale hints (winrate on left, ±目 on right when score-lead is visible)
        let scaleAttrs = CanvasText.attributes(size: 8.0, weight: .medium, kind: .monospacedDigits, color: StudioTheme.tertiaryText)
        if metricMode == .winRate || metricMode == .dual {
            ("100%" as NSString).draw(at: CGPoint(x: 6, y: plotTop), withAttributes: scaleAttrs)
            ("0%" as NSString).draw(at: CGPoint(x: 6, y: plotBottom - 10), withAttributes: scaleAttrs)
        }
        if metricMode == .scoreLead || metricMode == .dual {
            let topTxt = "+\(Int(maxAbsLead))" as NSString
            let botTxt = "-\(Int(maxAbsLead))" as NSString
            let topSz = topTxt.size(withAttributes: scaleAttrs)
            let botSz = botTxt.size(withAttributes: scaleAttrs)
            topTxt.draw(at: CGPoint(x: rect.width - topSz.width - 6, y: plotTop), withAttributes: scaleAttrs)
            botTxt.draw(at: CGPoint(x: rect.width - botSz.width - 6, y: plotBottom - 10), withAttributes: scaleAttrs)
        }

        // Current move vertical cursor (always visible across the entire move timeline)
        let cursorX = xCoord(currentMove)
        ctx.setStrokeColor(StudioTheme.vermilion.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.1)
        ctx.move(to: CGPoint(x: cursorX, y: plotTop))
        ctx.addLine(to: CGPoint(x: cursorX, y: plotBottom))
        ctx.strokePath()

        let primaryNear = primarySorted.min(by: { abs($0.moveNumber - currentMove) < abs($1.moveNumber - currentMove) })
        let secondaryNear = secondarySorted.min(by: { abs($0.moveNumber - currentMove) < abs($1.moveNumber - currentMove) })
        if let p = primaryNear, abs(p.moveNumber - currentMove) <= 2 {
            let px = xCoord(p.moveNumber)
            let py = primaryY(p)
            let dotRect = CGRect(x: px - 3.6, y: py - 3.6, width: 7.2, height: 7.2)
            ctx.setFillColor(StudioTheme.jade.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: dotRect)
        }
        if metricMode == .dual,
           let sc = scoreSeries.min(by: { abs($0.moveNumber - currentMove) < abs($1.moveNumber - currentMove) }),
           abs(sc.moveNumber - currentMove) <= 2 {
            let sx = xCoord(sc.moveNumber)
            let sy = yCoordScoreLead(sc.scoreLead)
            let dotRect = CGRect(x: sx - 3.2, y: sy - 3.2, width: 6.4, height: 6.4)
            ctx.setFillColor(StudioTheme.amber.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.1)
            ctx.strokeEllipse(in: dotRect)
        }
        if let s = secondaryNear, abs(s.moveNumber - currentMove) <= 2 {
            let sx = xCoord(s.moveNumber)
            let sy = primaryY(s)
            let dotRect = CGRect(x: sx - 3.6, y: sy - 3.6, width: 7.2, height: 7.2)
            ctx.setFillColor(StudioTheme.indigo.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: dotRect)
        }

        // Header bar: clickable metric mode toggle pill at top-left ("胜率" / "目差 ±15" / "双轨 ±15")
        let pillText: String = {
            switch metricMode {
            case .winRate: return "胜率"
            case .scoreLead: return "目差 ±\(Int(maxAbsLead))"
            case .dual: return "双轨 ±\(Int(maxAbsLead))"
            }
        }()
        let pillLabel = pillText as NSString
        let pillAttrs = CanvasText.attributes(size: 9.0, weight: .semibold, kind: .system, color: StudioTheme.secondaryText)
        let pillSz = pillLabel.size(withAttributes: pillAttrs)
        modePillRect = CGRect(x: 6, y: 3, width: pillSz.width + 10, height: pillSz.height + 4)
        let pillPath = CGPath(roundedRect: modePillRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.08).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        pillLabel.draw(at: CGPoint(x: modePillRect.minX + 5, y: modePillRect.minY + 2), withAttributes: pillAttrs)

        // Compact legend at top-right inside dedicated header band
        var legendItems: [(String, NSColor)] = []
        if !primarySorted.isEmpty { legendItems.append((primaryLabel, StudioTheme.jade)) }
        if metricMode == .dual && !scoreSeries.isEmpty { legendItems.append(("目差", StudioTheme.amber)) }
        if !secondarySorted.isEmpty { legendItems.append((secondaryLabel, StudioTheme.indigo)) }
        if !legendItems.isEmpty {
            let textAttrs = CanvasText.attributes(
                size: 9.5,
                weight: .semibold,
                kind: .system,
                color: StudioTheme.secondaryText
            )
            var rightX = rect.width - 8
            for (title, color) in legendItems.reversed() {
                let ns = title as NSString
                let sz = ns.size(withAttributes: textAttrs)
                rightX -= sz.width
                ns.draw(at: CGPoint(x: rightX, y: 4), withAttributes: textAttrs)
                rightX -= 9
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: CGRect(x: rightX, y: 6.5, width: 6, height: 6))
                rightX -= 8
            }
        }
    }
}
