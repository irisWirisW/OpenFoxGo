import AppKit
import CoreText
import Foundation
import YehuGoKit

// MARK: - Crash-Safe Cached Canvas Typography

/// Crash-safe, O(1)-cached font and CoreText attribute dictionary builder for `NSView.draw(_:)` canvases.
///
/// AppKit's `+monospacedSystemFontOfSize:weight:` and `+monospacedDigitSystemFontOfSize:weight:` are marked
/// `NS_ASSUME_NONNULL` in Objective-C headers, yet internally delegate to nullable `+[NSFont fontWithDescriptor:size:]`.
/// Under transient `fontd` IPC stalls or heavy per-frame descriptor queries, Objective-C can return `0x0` (`nil`),
/// which Swift boxes into `Any` inside `[NSAttributedString.Key: Any]` and crashes in CoreText `TAttributes::ApplyFont`.
@MainActor
enum CanvasText {
    enum FontKind: Int, Hashable {
        case system = 0
        case monospaced = 1
        case monospacedDigits = 2
    }

    private struct CacheKey: Hashable {
        let kind: FontKind
        let weightBits: UInt
        let quarterPtSize: Int
    }

    private static var fontCache: [CacheKey: NSFont] = [:]

    private static let emergencyFallbackFont: NSFont = {
        if let ct = CTFontCreateUIFontForLanguage(.system, 12, nil) {
            return ct as NSFont
        }
        return CTFontCreateWithName("Helvetica" as CFString, 12, nil) as NSFont
    }()

    @inline(__always)
    static func isValidObjCPointer(_ obj: AnyObject) -> Bool {
        unsafeBitCast(obj, to: UInt.self) != 0
    }

    static func font(size: CGFloat, weight: NSFont.Weight = .regular, kind: FontKind = .system) -> NSFont {
        let safeSize = size.isFinite ? max(6.0, min(96.0, size)) : 12.0
        let quarterPt = Int((safeSize * 4.0).rounded())
        let quantizedSize = CGFloat(quarterPt) / 4.0
        let key = CacheKey(kind: kind, weightBits: weight.rawValue.bitPattern, quarterPtSize: quarterPt)

        if let cached = fontCache[key], isValidObjCPointer(cached) {
            return cached
        }

        let candidate: NSFont
        switch kind {
        case .monospaced:
            candidate = NSFont.monospacedSystemFont(ofSize: quantizedSize, weight: weight)
        case .monospacedDigits:
            candidate = NSFont.monospacedDigitSystemFont(ofSize: quantizedSize, weight: weight)
        case .system:
            candidate = NSFont.systemFont(ofSize: quantizedSize, weight: weight)
        }

        let resolved: NSFont
        if isValidObjCPointer(candidate) {
            resolved = candidate
        } else if let ct = CTFontCreateUIFontForLanguage(.system, quantizedSize, nil),
                  isValidObjCPointer(ct as NSFont) {
            resolved = ct as NSFont
        } else {
            let ctNamed = CTFontCreateWithName("Menlo" as CFString, quantizedSize, nil) as NSFont
            resolved = isValidObjCPointer(ctNamed) ? ctNamed : emergencyFallbackFont
        }

        if fontCache.count >= 256 {
            fontCache.removeAll(keepingCapacity: true)
        }
        fontCache[key] = resolved
        return resolved
    }

    static func attributes(
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        kind: FontKind = .system,
        color: NSColor
    ) -> [NSAttributedString.Key: Any] {
        let resolvedFont = font(size: size, weight: weight, kind: kind)
        var dict: [NSAttributedString.Key: Any] = [:]
        if isValidObjCPointer(resolvedFont) {
            dict[.font] = resolvedFont
        } else if isValidObjCPointer(emergencyFallbackFont) {
            dict[.font] = emergencyFallbackFont
        }
        if isValidObjCPointer(color) {
            dict[.foregroundColor] = color
        }
        return dict
    }
}

// MARK: - Application Appearance Mode

enum AppAppearanceMode: String, CaseIterable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    @MainActor
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Studio Visual Tokens (Adaptive Light / Dark macOS AppKit)

enum StudioTheme {
    // Warm Kaya Go-board heritage palette
    static let kayaLight = NSColor(srgbRed: 0.92, green: 0.77, blue: 0.49, alpha: 1)
    static let kayaMid = NSColor(srgbRed: 0.85, green: 0.67, blue: 0.37, alpha: 1)
    static let kayaDeep = NSColor(srgbRed: 0.72, green: 0.52, blue: 0.25, alpha: 1)
    static let kayaStroke = NSColor(srgbRed: 0.46, green: 0.29, blue: 0.11, alpha: 0.62)

    // Semantic accents (restrained, studio-grade)
    static let jade = NSColor(srgbRed: 0.10, green: 0.58, blue: 0.46, alpha: 1)
    static let indigo = NSColor(srgbRed: 0.29, green: 0.40, blue: 0.84, alpha: 1)
    static let amber = NSColor(srgbRed: 0.85, green: 0.55, blue: 0.14, alpha: 1)
    static let vermilion = NSColor(srgbRed: 0.84, green: 0.26, blue: 0.23, alpha: 1)

    // Dynamic native surfaces
    static var windowCanvas: NSColor { .windowBackgroundColor }
    static var cardSurface: NSColor { .controlBackgroundColor }
    static var subtleFill: NSColor { NSColor.labelColor.withAlphaComponent(0.045) }
    static var hairline: NSColor { NSColor.separatorColor }
    static var primaryText: NSColor { .labelColor }
    static var secondaryText: NSColor { .secondaryLabelColor }
    static var tertiaryText: NSColor { .tertiaryLabelColor }
}

// MARK: - Auto Layout Helpers

extension NSView {
    @discardableResult
    func addAutoLayoutSubview(_ view: NSView) -> NSView {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        return view
    }

    func pinEdges(to other: NSView, insets: NSEdgeInsets = .init(top: 0, left: 0, bottom: 0, right: 0)) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: other.topAnchor, constant: insets.top),
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -insets.right),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -insets.bottom),
        ])
    }

    func pinEdgesToSafeArea(of other: NSView, insets: NSEdgeInsets = .init(top: 0, left: 0, bottom: 0, right: 0)) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: other.safeAreaLayoutGuide.topAnchor, constant: insets.top),
            leadingAnchor.constraint(equalTo: other.safeAreaLayoutGuide.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.safeAreaLayoutGuide.trailingAnchor, constant: -insets.right),
            bottomAnchor.constraint(equalTo: other.safeAreaLayoutGuide.bottomAnchor, constant: -insets.bottom),
        ])
    }
}

// MARK: - Label & Button Builders

@MainActor
enum UIFactory {
    static func label(
        _ text: String = "",
        size: CGFloat = 13,
        weight: NSFont.Weight = .regular,
        color: NSColor = StudioTheme.primaryText,
        monospaced: Bool = false,
        monospacedDigits: Bool = false,
        lines: Int = 1
    ) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        let kind: CanvasText.FontKind = monospaced ? .monospaced : (monospacedDigits ? .monospacedDigits : .system)
        field.font = CanvasText.font(size: size, weight: weight, kind: kind)
        field.textColor = color
        field.maximumNumberOfLines = lines
        field.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func symbolImage(
        _ name: String,
        pointSize: CGFloat = 14,
        weight: NSFont.Weight = .medium,
        tint: NSColor? = nil
    ) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        if let tint {
            return img?.withSymbolConfiguration(.init(paletteColors: [tint])) ?? img
        }
        return img
    }

    static func button(
        title: String,
        symbol: String? = nil,
        prominent: Bool = false,
        destructive: Bool = false,
        controlSize: NSControl.ControlSize = .regular,
        tint: NSColor? = nil,
        target: AnyObject? = nil,
        action: Selector? = nil
    ) -> NSButton {
        let btn = NSButton(title: title, target: target, action: action)
        btn.bezelStyle = .rounded
        btn.controlSize = controlSize
        btn.font = .systemFont(ofSize: controlSize == .small ? 12 : (controlSize == .mini ? 11 : 13), weight: prominent ? .semibold : .medium)
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            btn.image = img
            btn.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        if destructive {
            btn.hasDestructiveAction = true
            btn.contentTintColor = StudioTheme.vermilion
        } else if prominent {
            btn.bezelColor = tint ?? StudioTheme.jade
            btn.keyEquivalent = ""
        } else if let tint {
            btn.contentTintColor = tint
        }
        return btn
    }

    static func textField(
        placeholder: String,
        secure: Bool = false,
        controlSize: NSControl.ControlSize = .regular
    ) -> NSTextField {
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        field.placeholderString = placeholder
        field.bezelStyle = .roundedBezel
        field.controlSize = controlSize
        field.font = .systemFont(ofSize: controlSize == .small ? 12 : 13)
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func hStack(
        spacing: CGFloat = 8,
        alignment: NSLayoutConstraint.Attribute = .centerY,
        views: [NSView] = []
    ) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = spacing
        stack.alignment = alignment
        stack.distribution = .fill
        return stack
    }

    static func vStack(
        spacing: CGFloat = 8,
        alignment: NSLayoutConstraint.Attribute = .leading,
        views: [NSView] = []
    ) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = spacing
        stack.alignment = alignment
        stack.distribution = .fill
        return stack
    }

    static func divider(vertical: Bool = false) -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        if vertical {
            box.widthAnchor.constraint(equalToConstant: 1).isActive = true
        } else {
            box.heightAnchor.constraint(equalToConstant: 1).isActive = true
        }
        return box
    }

    static func spacer(horizontal: Bool = true) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(.init(1), for: horizontal ? .horizontal : .vertical)
        v.setContentCompressionResistancePriority(.init(1), for: horizontal ? .horizontal : .vertical)
        return v
    }
}

// MARK: - Surface Card

final class CardView: NSView {
    var cornerRadius: CGFloat = 11 { didSet { needsDisplay = true } }
    var fillColor: NSColor = StudioTheme.cardSurface { didSet { needsDisplay = true } }
    var borderColor: NSColor = NSColor.labelColor.withAlphaComponent(0.09) { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 1 { didSet { needsDisplay = true } }
    /// When true, mouse events pass straight through to underlying views (used for floating toasts).
    var ignoresMouseEvents: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        ignoresMouseEvents ? nil : super.hitTest(point)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.backgroundColor = fillColor.cgColor
        layer.borderColor = borderColor.cgColor
        layer.borderWidth = borderWidth
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Pill Badge

final class PillBadge: NSView {
    private let labelField = UIFactory.label("", size: 11, weight: .semibold)
    private var badgeColor: NSColor = StudioTheme.jade
    var usesGlassSurface: Bool = false { didSet { needsDisplay = true } }

    init(text: String = "", color: NSColor = StudioTheme.jade) {
        self.badgeColor = color
        super.init(frame: .zero)
        wantsLayer = true
        labelField.stringValue = text
        labelField.textColor = color
        labelField.setContentHuggingPriority(.required, for: .horizontal)
        labelField.setContentCompressionResistancePriority(.required, for: .horizontal)
        addAutoLayoutSubview(labelField)
        NSLayoutConstraint.activate([
            labelField.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            labelField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            labelField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            labelField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, color: NSColor) {
        labelField.stringValue = text
        badgeColor = color
        labelField.textColor = color
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = bounds.height / 2
        if usesGlassSurface {
            layer.backgroundColor = NSColor.clear.cgColor
            layer.borderColor = nil
            layer.borderWidth = 0
        } else {
            layer.backgroundColor = badgeColor.withAlphaComponent(0.13).cgColor
            layer.borderColor = badgeColor.withAlphaComponent(0.26).cgColor
            layer.borderWidth = 0.75
        }
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

// MARK: - Glossy Mini Stone Indicator

final class StoneDotView: NSView {
    var isBlack: Bool {
        didSet { needsDisplay = true }
    }
    private let diameter: CGFloat

    init(isBlack: Bool, size: CGFloat = 14) {
        self.isBlack = isBlack
        self.diameter = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(ellipseIn: rect, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let colors: [CGColor] = isBlack
            ? [NSColor(white: 0.36, alpha: 1).cgColor, NSColor(white: 0.06, alpha: 1).cgColor]
            : [NSColor.white.cgColor, NSColor(white: 0.82, alpha: 1).cgColor]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
            let center = CGPoint(x: rect.minX + rect.width * 0.32, y: rect.maxY - rect.height * 0.32)
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: 0.5,
                endCenter: CGPoint(x: rect.midX, y: rect.midY),
                endRadius: rect.width * 0.75,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.black.withAlphaComponent(isBlack ? 0.3 : 0.35).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(path)
        ctx.strokePath()
    }
}

// MARK: - Metric Tile

final class MetricCardView: NSView {
    private let titleLabel = UIFactory.label("", size: 11, weight: .medium, color: StudioTheme.secondaryText)
    private let valueLabel = UIFactory.label("—", size: 17, weight: .bold, monospacedDigits: true)
    private var accent: NSColor

    init(title: String, value: String = "—", accent: NSColor = StudioTheme.jade) {
        self.accent = accent
        super.init(frame: .zero)
        wantsLayer = true
        titleLabel.stringValue = title
        valueLabel.stringValue = value

        let stack = UIFactory.vStack(spacing: 4, alignment: .leading, views: [titleLabel, valueLabel])
        addAutoLayoutSubview(stack)
        stack.pinEdges(to: self, insets: .init(top: 9, left: 11, bottom: 9, right: 11))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setValue(_ value: String, accent: NSColor? = nil) {
        valueLabel.stringValue = value
        if let accent {
            self.accent = accent
            needsDisplay = true
        }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous
        layer.backgroundColor = accent.withAlphaComponent(0.065).cgColor
        layer.borderColor = accent.withAlphaComponent(0.18).cgColor
        layer.borderWidth = 0.85
    }
}

// MARK: - Flipped Document View for Top-Aligned NSScrollView

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Lightweight Cached Async Image View

final class AsyncImageView: NSImageView {
    private static let cache = NSCache<NSURL, NSImage>()
    private var currentTask: Task<Void, Never>?
    private var currentURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func load(url: URL?, placeholderSymbol: String = "person.crop.circle") {
        currentTask?.cancel()
        currentURL = url
        guard let url else {
            image = UIFactory.symbolImage(placeholderSymbol, pointSize: 22, weight: .light, tint: StudioTheme.tertiaryText)
            return
        }
        if let cached = Self.cache.object(forKey: url as NSURL) {
            image = cached
            return
        }
        image = UIFactory.symbolImage(placeholderSymbol, pointSize: 22, weight: .light, tint: StudioTheme.tertiaryText)
        currentTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let img = NSImage(data: data) else { return }
            Self.cache.setObject(img, forKey: url as NSURL)
            await MainActor.run {
                guard let self, self.currentURL == url else { return }
                self.image = img
            }
        }
    }
}

// MARK: - Empty Placeholder View

final class EmptyPlaceholderView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = UIFactory.label("", size: 15, weight: .semibold)
    private let subtitleLabel = UIFactory.label("", size: 12, color: StudioTheme.secondaryText, lines: 3)
    private var actionButton: NSButton?
    private var actionHandler: (() -> Void)?

    init(icon: String, title: String, subtitle: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.actionHandler = action
        super.init(frame: .zero)

        iconView.image = UIFactory.symbolImage(icon, pointSize: 32, weight: .light, tint: StudioTheme.tertiaryText)
        titleLabel.stringValue = title
        titleLabel.alignment = .center
        subtitleLabel.stringValue = subtitle
        subtitleLabel.alignment = .center

        var arranged: [NSView] = [iconView, titleLabel, subtitleLabel]
        if let actionTitle, action != nil {
            let btn = UIFactory.button(title: actionTitle, prominent: true, controlSize: .small, target: self, action: #selector(handleAction))
            actionButton = btn
            arranged.append(btn)
        }

        let stack = UIFactory.vStack(spacing: 8, alignment: .centerX, views: arranged)
        addAutoLayoutSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(title: String, subtitle: String) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
    }

    @objc private func handleAction() {
        actionHandler?()
    }
}
