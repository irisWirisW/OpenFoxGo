import AppKit
import Foundation
import YehuGoKit

/// Single player's clock & identity card framing the Go board.
final class PlayerSeatCardView: NSView {
    private let card = CardView()
    private let stoneDot: StoneDotView
    private let nameLabel = UIFactory.label("黑方", size: 13, weight: .semibold)
    private let rankLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText)
    private let meBadge = PillBadge(text: "我", color: StudioTheme.jade)
    private let capturesLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let clockPrimaryLabel = UIFactory.label("—", size: 20, weight: .bold, monospacedDigits: true)
    private let clockDetailLabel = UIFactory.label("", size: 11, color: StudioTheme.secondaryText, monospacedDigits: true)
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var progressWidthConstraint: NSLayoutConstraint?
    private var lastProgressRatio: CGFloat = -1
    var onTap: (() -> Void)? {
        didSet {
            toolTip = onTap != nil ? "点击查看棋手详细资料与历史对局" : nil
            window?.invalidateCursorRects(for: self)
        }
    }

    init(isBlack: Bool) {
        self.stoneDot = StoneDotView(isBlack: isBlack, size: 13)
        super.init(frame: .zero)

        card.cornerRadius = 9
        addAutoLayoutSubview(card)
        card.pinEdges(to: self)

        meBadge.isHidden = true
        clockPrimaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        clockDetailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rankLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        rankLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        let topRow = UIFactory.hStack(spacing: 4, views: [
            stoneDot, nameLabel, rankLabel, meBadge
        ])
        topRow.heightAnchor.constraint(equalToConstant: 21).isActive = true

        let subRow = UIFactory.hStack(spacing: 6, alignment: .centerY, views: [
            capturesLabel, UIFactory.spacer(), clockDetailLabel
        ])

        progressTrack.wantsLayer = true
        progressTrack.layer?.cornerRadius = 2
        progressTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.heightAnchor.constraint(equalToConstant: 4).isActive = true

        progressFill.wantsLayer = true
        progressFill.layer?.cornerRadius = 2
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)
        let widthC = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: 0.01)
        progressWidthConstraint = widthC
        NSLayoutConstraint.activate([
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            widthC,
        ])
        progressTrack.isHidden = false
        progressFill.isHidden = true

        let body = UIFactory.vStack(spacing: 3, views: [topRow, clockPrimaryLabel, subRow, progressTrack])
        topRow.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        subRow.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        progressTrack.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true

        card.addAutoLayoutSubview(body)
        body.pinEdges(to: card, insets: .init(top: 6, left: 10, bottom: 6, right: 10))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onTap != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if bounds.contains(loc), let onTap {
            onTap()
            return
        }
        super.mouseUp(with: event)
    }

    private func setProgressBar(ratio: Double?, fillColor: NSColor) {
        progressTrack.isHidden = false
        guard let ratio, ratio > 0.0005 else {
            progressFill.isHidden = true
            return
        }
        progressFill.isHidden = false
        progressFill.layer?.backgroundColor = fillColor.cgColor
        let clamped = max(0.015, min(1.0, CGFloat(ratio)))
        if abs(clamped - lastProgressRatio) > 0.0005 {
            lastProgressRatio = clamped
            if let old = progressWidthConstraint { old.isActive = false }
            let newC = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: clamped)
            newC.isActive = true
            progressWidthConstraint = newC
        }
    }

    func update(
        name: String,
        rank: String,
        isMe: Bool,
        captures: Int,
        isActive: Bool,
        clock: GoPlayerClock?,
        statusFallback: String = ""
    ) {
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        rankLabel.stringValue = rank
        rankLabel.isHidden = rank.isEmpty
        meBadge.isHidden = !isMe
        capturesLabel.stringValue = "提 \(captures)"

        let inByoYomi = clock?.isInByoYomi ?? false
        let urgent = (clock?.isUrgent ?? false) && isActive
        let accent: NSColor = {
            if urgent { return StudioTheme.vermilion }
            if inByoYomi && isActive { return StudioTheme.amber }
            if isActive { return StudioTheme.jade }
            return StudioTheme.secondaryText
        }()

        if let clock {
            if clock.isInByoYomi {
                clockPrimaryLabel.stringValue = "读秒 \(clock.dumiaoTime)s"
                clockPrimaryLabel.textColor = isActive ? accent : StudioTheme.secondaryText
                clockDetailLabel.stringValue = "剩 \(clock.dumiaoNum) 次"
                clockDetailLabel.textColor = isActive ? accent : StudioTheme.secondaryText

                let fillColor = isActive ? accent : StudioTheme.amber.withAlphaComponent(0.45)
                setProgressBar(ratio: clock.byoYomiProgress, fillColor: fillColor)
            } else {
                clockPrimaryLabel.stringValue = clock.jushiFormatted
                clockPrimaryLabel.textColor = isActive ? StudioTheme.primaryText : StudioTheme.secondaryText
                clockDetailLabel.stringValue = "读秒 \(clock.dumiaoTime)s × \(clock.dumiaoNum)"
                clockDetailLabel.textColor = StudioTheme.secondaryText

                let lowMainTime = isActive && clock.jushiSeconds <= 30 && clock.jushiProgress <= 0.25
                let fillColor: NSColor
                if lowMainTime {
                    fillColor = StudioTheme.amber
                } else if isActive {
                    fillColor = StudioTheme.jade
                } else {
                    fillColor = StudioTheme.secondaryText.withAlphaComponent(0.35)
                }
                setProgressBar(ratio: clock.jushiProgress, fillColor: fillColor)
            }
        } else {
            clockPrimaryLabel.stringValue = isActive ? "行棋中" : (statusFallback.isEmpty ? "等待计时" : statusFallback)
            clockPrimaryLabel.textColor = isActive ? accent : StudioTheme.tertiaryText
            clockDetailLabel.stringValue = ""
            setProgressBar(ratio: nil, fillColor: accent)
        }

        card.fillColor = isActive
            ? accent.withAlphaComponent(urgent ? 0.14 : 0.08)
            : StudioTheme.cardSurface
        card.borderColor = isActive
            ? accent.withAlphaComponent(0.65)
            : NSColor.labelColor.withAlphaComponent(0.09)
        card.borderWidth = isActive ? 1.5 : 0.9
    }
}

/// Equal-width player clocks above the inspector tabs.
final class PlayerClockBarView: NSView {
    let blackSeat = PlayerSeatCardView(isBlack: true)
    let whiteSeat = PlayerSeatCardView(isBlack: false)
    let summary = PositionSummaryView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let stack = UIFactory.hStack(spacing: 8, views: [blackSeat, whiteSeat])
        stack.distribution = .fillEqually
        blackSeat.heightAnchor.constraint(equalTo: whiteSeat.heightAnchor).isActive = true
        addAutoLayoutSubview(stack)
        addAutoLayoutSubview(summary)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            summary.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
            summary.leadingAnchor.constraint(equalTo: leadingAnchor),
            summary.trailingAnchor.constraint(equalTo: trailingAnchor),
            summary.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A single evaluation follows the board even when the inspector shows chat or spectators.
final class PositionSummaryView: NSView {
    private let black = UIFactory.label("黑胜率 —", size: 12, weight: .medium, monospacedDigits: true)
    private let white = UIFactory.label("白胜率 —", size: 12, weight: .medium, monospacedDigits: true)
    private let lead = UIFactory.label("目差 —", size: 13, weight: .semibold, monospacedDigits: true)
    private var position: PositionSummary?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for label in [black, lead, white] { addAutoLayoutSubview(label) }
        NSLayoutConstraint.activate([
            black.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            black.firstBaselineAnchor.constraint(equalTo: lead.firstBaselineAnchor),
            white.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            white.firstBaselineAnchor.constraint(equalTo: lead.firstBaselineAnchor),
            lead.centerXAnchor.constraint(equalTo: centerXAnchor),
            lead.topAnchor.constraint(equalTo: topAnchor),
            lead.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ summary: PositionSummary?) {
        guard position != summary else { return }
        position = summary
        needsDisplay = true
        guard let summary else {
            black.stringValue = "黑胜率 —"
            white.stringValue = "白胜率 —"
            lead.stringValue = "目差 —"
            return
        }
        let percent = (summary.blackWinRate * 10).rounded() / 10
        black.stringValue = String(format: "黑胜率 %.1f%%", percent)
        white.stringValue = String(format: "白胜率 %.1f%%", 100 - percent)
        let points = (abs(summary.blackLead) * 10).rounded() / 10
        let side = summary.blackLead > 0 ? "黑" : "白"
        lead.stringValue = points == 0 ? "双方持平" : String(format: "%@领先 %.1f 目", side, points)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = NSRect(x: 0.5, y: 0.5, width: bounds.width - 1, height: 5)
        let track = NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5)
        guard let position else {
            StudioTheme.subtleFill.setFill()
            track.fill()
            return
        }
        NSColor(white: 0.96, alpha: 1).setFill()
        track.fill()
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        NSColor(white: 0.14, alpha: 1).setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width * position.blackWinRate / 100, height: rect.height).fill()
        NSGraphicsContext.restoreGraphicsState()
        StudioTheme.hairline.setStroke()
        track.lineWidth = 0.75
        track.stroke()
    }
}
