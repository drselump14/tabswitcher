import AppKit
import CoreGraphics

private let backspaceCode: Int64 = 51

/// Global keyboard hook. While the switcher is open it swallows every key.
/// Which key does what comes from `keys:` in config.yaml (see Keymap).
///
/// List mode:   hold the activate modifier (cmd); releasing it switches.
/// Pinned:      same bindings, modifier optional; releasing it does nothing.
/// Search mode: type to filter; bound non-letter keys and modified keys act.
final class KeyTap {
    private let switcher: Switcher
    private var tap: CFMachPort?
    /// keycodes whose keyDown we ate; their keyUp is eaten too.
    private var swallowed = Set<Int64>()

    init(switcher: Switcher) { self.switcher = switcher }

    func start() -> Bool {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                          callback: tapCallback, userInfo: refcon) else {
            return false
        }
        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)

        case .flagsChanged:
            if switcher.active && !switcher.searchMode && !switcher.pinned
                && !Mods(event.flags).isSuperset(of: switcher.hold) {
                switcher.commit()
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if swallowed.remove(code) != nil { return nil }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let mods = Mods(event.flags)

            if !switcher.active {
                guard !mods.isDisjoint(with: [.cmd, .ctrl, .alt]) else { return Unmanaged.passUnretained(event) }
                switcher.configStore.reloadIfChanged()  // a stat(); picks up a new activate key
                let modes: [(KeySpec, SwitcherMode)] = [(keymap.activate, .windows)]
                    + (keymap.claudeActivate.map { [($0, .claude)] } ?? [])
                for (act, mode) in modes where code == act.code {
                    let reverse: Bool
                    if mods == act.mods { reverse = false }
                    else if !act.mods.contains(.shift) && mods == act.mods.union(.shift) { reverse = true }
                    else { continue }
                    swallowed.insert(code)
                    switcher.open(reverse: reverse, mode: mode, hold: act.mods.subtracting(.shift))
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            swallowed.insert(code)
            let search = switcher.searchMode
            if switcher.pendingQuit != nil {
                let a = keymap.action(code: code, mods: mods, search: search, hold: switcher.hold)
                if a != .quitApp {
                    switcher.cancelConfirm()
                    if a == .cancel { return nil }  // esc only dismisses the question
                }
            }
            if search && code == backspaceCode {
                switcher.backspace(word: mods.contains(.alt) || mods.contains(.ctrl))
                return nil
            }
            if let action = keymap.action(code: code, mods: mods, search: search, hold: switcher.hold) {
                perform(action)
            } else if search && mods.isDisjoint(with: [.cmd, .ctrl]) {
                let text = chars(event)
                if !text.isEmpty { switcher.type(text) }
            }
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private var keymap: Keymap { switcher.configStore.config.keys }

    private func perform(_ action: KeyAction) {
        let s = switcher
        switch action {
        case .next: s.move(1)
        case .prev: s.move(-1)
        case .pin: s.togglePin()
        case .search: s.enterSearch()
        case .preview: s.togglePreview()
        case .closeWindow: s.closeSelected()
        case .minimizeWindow: s.minimizeSelected()
        case .quitApp: s.quitSelectedApp()
        case .openConfig: s.openConfig()
        case .switchTo: s.commit()
        case .cancel: s.cancel()
        }
    }

    private func chars(_ event: CGEvent) -> String {
        var len = 0
        var buf = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &len, unicodeString: &buf)
        let s = String(utf16CodeUnits: buf, count: len)
        return s.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f }) ? s : ""
    }
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                         _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
