import AppKit
import CoreGraphics

private enum Key {
    static let tab: Int64 = 48
    static let grave: Int64 = 50
    static let n: Int64 = 45
    static let p: Int64 = 35
    static let j: Int64 = 38
    static let k: Int64 = 40
    static let s: Int64 = 1
    static let v: Int64 = 9
    static let w: Int64 = 13
    static let q: Int64 = 12
    static let comma: Int64 = 43
    static let esc: Int64 = 53
    static let ret: Int64 = 36
    static let enter: Int64 = 76
    static let backspace: Int64 = 51
    static let up: Int64 = 126
    static let down: Int64 = 125
}

/// Global keyboard hook. While the switcher is open it swallows every key.
///
/// Hold mode (cmd held):  tab / cmd+n / down = next, shift+tab / cmd+p / ` / up = previous,
///                        cmd+s = search, cmd+v = toggle preview, cmd+w = close window,
///                        cmd+q = quit app, cmd+, = open config, cmd+p = pin, esc = cancel
/// Pinned:                same keys as hold mode, cmd not needed; releasing cmd does nothing., return or releasing cmd = switch.
/// Search mode:           type to filter, cmd/ctrl+n|p or arrows to move, cmd+v = preview, return = switch, esc = cancel.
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
            if switcher.active && !switcher.searchMode && !switcher.pinned && !event.flags.contains(.maskCommand) {
                switcher.commit()
            }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if swallowed.remove(code) != nil { return nil }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let f = event.flags
            let cmd = f.contains(.maskCommand), shift = f.contains(.maskShift)
            let ctrl = f.contains(.maskControl), alt = f.contains(.maskAlternate)

            if !switcher.active {
                guard cmd && code == Key.tab && !ctrl && !alt else { return Unmanaged.passUnretained(event) }
                swallowed.insert(code)
                switcher.open(reverse: shift)
                return nil
            }

            swallowed.insert(code)
            let action: (() -> Void)?
            if !switcher.searchMode {
                switch code {
                case Key.tab: action = { [s = switcher] in s.move(shift ? -1 : 1) }
                case Key.n, Key.j, Key.down: action = { [s = switcher] in s.move(1) }
                case Key.k, Key.up, Key.grave: action = { [s = switcher] in s.move(-1) }
                case Key.p: action = { [s = switcher] in s.togglePin() }
                case Key.s: action = { [s = switcher] in s.enterSearch() }
                case Key.v: action = { [s = switcher] in s.togglePreview() }
                case Key.w: action = { [s = switcher] in s.closeSelected() }
                case Key.q: action = { [s = switcher] in s.quitSelectedApp() }
                case Key.comma: action = { [s = switcher] in s.openConfig() }
                case Key.esc: action = { [s = switcher] in s.cancel() }
                case Key.ret, Key.enter: action = { [s = switcher] in s.commit() }
                default: action = nil
                }
            } else {
                switch code {
                case Key.esc: action = { [s = switcher] in s.cancel() }
                case Key.ret, Key.enter: action = { [s = switcher] in s.commit() }
                case Key.down: action = { [s = switcher] in s.move(1) }
                case Key.up: action = { [s = switcher] in s.move(-1) }
                case Key.tab: action = { [s = switcher] in s.move(shift ? -1 : 1) }
                case Key.n where cmd || ctrl: action = { [s = switcher] in s.move(1) }
                case Key.p where cmd || ctrl: action = { [s = switcher] in s.move(-1) }
                case Key.j where cmd || ctrl: action = { [s = switcher] in s.move(1) }
                case Key.k where cmd || ctrl: action = { [s = switcher] in s.move(-1) }
                case Key.comma where cmd: action = { [s = switcher] in s.openConfig() }
                case Key.v where cmd: action = { [s = switcher] in s.togglePreview() }
                case Key.w where cmd: action = { [s = switcher] in s.closeSelected() }
                case Key.q where cmd: action = { [s = switcher] in s.quitSelectedApp() }
                case Key.backspace: action = { [s = switcher] in s.backspace(word: alt || ctrl) }
                default:
                    if cmd || ctrl {
                        action = nil
                    } else {
                        let text = chars(event)
                        action = text.isEmpty ? nil : { [s = switcher] in s.type(text) }
                    }
                }
            }
            action?()
            return nil

        default:
            return Unmanaged.passUnretained(event)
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
