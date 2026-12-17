import AppKit

extension BoardNavigation {
    @MainActor
    static func command(for event: NSEvent, in view: NSView) -> Self? {
        guard event.type == .keyDown,
              let window = view.window, window === event.window, window.isKeyWindow,
              window.attachedSheet == nil, !view.isHiddenOrHasHiddenAncestor,
              !(window.firstResponder is NSText), !(window.firstResponder is NSControl),
              !(window.firstResponder is NSCollectionView) else { return nil }
        return command(keyCode: event.keyCode, modifiers: event.modifierFlags, isRepeat: event.isARepeat)
    }

    static func command(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isRepeat: Bool) -> Self? {
        // AppKit also sets function and numericPad on arrow keys.
        guard modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        let shifted = modifiers.contains(.shift)
        switch keyCode {
        case 123: return .step(shifted ? -10 : -1)
        case 124: return .step(shifted ? 10 : 1)
        case 115 where !shifted && !isRepeat: return .start
        case 119 where !shifted && !isRepeat: return .end
        case 53 where !shifted && !isRepeat: return .escape
        case 49 where !shifted && !isRepeat: return .togglePlayback
        default: return nil
        }
    }
}
