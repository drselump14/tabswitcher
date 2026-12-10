import CoreGraphics
import Foundation

struct Mods: OptionSet, Hashable {
    let rawValue: Int
    static let cmd = Mods(rawValue: 1)
    static let shift = Mods(rawValue: 2)
    static let ctrl = Mods(rawValue: 4)
    static let alt = Mods(rawValue: 8)

    init(rawValue: Int) { self.rawValue = rawValue }

    init(_ flags: CGEventFlags) {
        var m: Mods = []
        if flags.contains(.maskCommand) { m.insert(.cmd) }
        if flags.contains(.maskShift) { m.insert(.shift) }
        if flags.contains(.maskControl) { m.insert(.ctrl) }
        if flags.contains(.maskAlternate) { m.insert(.alt) }
        self = m
    }

    var description: String {
        var parts: [String] = []
        if contains(.cmd) { parts.append("cmd") }
        if contains(.ctrl) { parts.append("ctrl") }
        if contains(.alt) { parts.append("alt") }
        if contains(.shift) { parts.append("shift") }
        return parts.joined(separator: "+")
    }
}

struct KeySpec: Hashable, CustomStringConvertible {
    let code: Int64
    let mods: Mods

    /// Parses "cmd+shift+tab", "ctrl+n", "escape", "cmd+,".
    init?(_ text: String) {
        var tokens = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let keyName = tokens.popLast(), let code = keyCodes[keyName] else { return nil }
        var m: Mods = []
        for t in tokens {
            switch t {
            case "cmd", "command": m.insert(.cmd)
            case "shift": m.insert(.shift)
            case "ctrl", "control": m.insert(.ctrl)
            case "alt", "opt", "option": m.insert(.alt)
            default: return nil
            }
        }
        self.code = code
        self.mods = m
    }

    init(code: Int64, mods: Mods) {
        self.code = code
        self.mods = mods
    }

    var description: String {
        let name = keyNames[code] ?? "key\(code)"
        return mods.isEmpty ? name : "\(mods.description)+\(name)"
    }

    /// Mac menu style: ⌃⌥⇧⌘ then the key, e.g. "⇧⌘P".
    var symbol: String {
        var s = ""
        if mods.contains(.ctrl) { s += "\u{2303}" }
        if mods.contains(.alt) { s += "\u{2325}" }
        if mods.contains(.shift) { s += "\u{21E7}" }
        if mods.contains(.cmd) { s += "\u{2318}" }
        let name = keyNames[code] ?? "key\(code)"
        let special = ["tab": "\u{21E5}", "return": "\u{21A9}", "enter": "\u{2324}", "escape": "esc",
                       "space": "space", "up": "\u{2191}", "down": "\u{2193}", "left": "\u{2190}", "right": "\u{2192}"]
        return s + (special[name] ?? name.uppercased())
    }

    /// Keys that never produce text, so in search mode they can match
    /// without a modifier.
    var isNonPrinting: Bool { nonPrinting.contains(code) }
}

enum KeyAction: String, CaseIterable {
    case next, prev, pin, search, preview
    case closeWindow = "close_window"
    case minimizeWindow = "minimize_window"
    case quitApp = "quit_app"
    case openConfig = "open_config"
    case switchTo = "switch"
    case cancel
}

struct Keymap {
    var activate = KeySpec("cmd+tab")!
    /// Opens the switcher with only Claude Code sessions; nil = off.
    var claudeActivate: KeySpec? = KeySpec("alt+tab")!
    var bindings: [KeyAction: [KeySpec]] = defaultBindings

    static let defaultBindings: [KeyAction: [KeySpec]] = [
        .next: ["cmd+tab", "cmd+j", "cmd+n", "down", "ctrl+n", "ctrl+j"],
        .prev: ["cmd+shift+tab", "cmd+k", "cmd+p", "cmd+`", "up", "ctrl+p", "ctrl+k"],
        .pin: ["cmd+i"],
        .search: ["cmd+s"],
        .preview: ["cmd+shift+p"],
        .closeWindow: ["cmd+w"],
        .minimizeWindow: ["cmd+m"],
        .quitApp: ["cmd+q"],
        .openConfig: ["cmd+,"],
        .switchTo: ["return", "enter"],
        .cancel: ["escape"],
    ].mapValues { $0.map { KeySpec($0)! } }

    /// Modifiers you hold while switching (activate minus shift). Releasing
    /// them switches; inside the switcher bindings match with or without them.
    var holdMods: Mods { activate.mods.subtracting(.shift) }

    /// Action for a key pressed while the switcher is open.
    ///
    /// List mode (held or pinned): hold modifiers are ignored on both sides, so
    /// "cmd+j" works as j while cmd is held and as plain j when pinned.
    /// Search mode: printing keys need their exact modifiers (and at least one
    /// of cmd/ctrl/alt) so plain typing still filters; non-printing keys
    /// (arrows, tab, return, escape...) ignore the hold modifiers.
    ///
    /// `hold` is what the user holds right now (claude_activate may use
    /// another modifier); bindings are written for `holdMods`.
    func action(code: Int64, mods: Mods, search: Bool, hold: Mods? = nil) -> KeyAction? {
        let loose = mods.subtracting(hold ?? holdMods)
        for a in KeyAction.allCases {
            for spec in bindings[a] ?? [] where spec.code == code {
                if !search || spec.isNonPrinting {
                    if spec.mods.subtracting(holdMods) == loose { return a }
                } else if spec.mods == mods && !spec.mods.isDisjoint(with: [.cmd, .ctrl, .alt]) {
                    return a
                }
            }
        }
        return nil
    }

    /// Footer hints: first binding of each less obvious action.
    func hints(previewOn: Bool) -> [(key: String, label: String)] {
        let wanted: [(KeyAction, String)] = [
            (.preview, previewOn ? "hide preview" : "preview"), (.search, "search"), (.pin, "pin"),
            (.closeWindow, "close"), (.minimizeWindow, "minimize"), (.quitApp, "quit"), (.openConfig, "config"),
        ]
        return wanted.compactMap { a, label in bindings[a]?.first.map { ($0.symbol, label) } }
    }

    func describe() -> String {
        var lines = ["activate: \(activate)  (+shift = open from the bottom)",
                     "claude_activate: \(claudeActivate.map(\.description) ?? "off")  (Claude sessions only)"]
        for a in KeyAction.allCases {
            lines.append("\(a.rawValue): " + (bindings[a] ?? []).map(\.description).joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - US ANSI key codes

private let keyCodes: [String: Int64] = {
    var m: [String: Int64] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50,
        "tab": 48, "space": 49, "backspace": 51, "escape": 53, "return": 36, "enter": 76,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "delete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
        "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]
    m["esc"] = 53
    m["grave"] = 50
    m["comma"] = 43
    m["period"] = 47
    m["slash"] = 44
    m["minus"] = 27
    m["equal"] = 24
    m["semicolon"] = 41
    m["quote"] = 39
    m["backslash"] = 42
    m["leftbracket"] = 33
    m["rightbracket"] = 30
    m["forwarddelete"] = 117
    return m
}()

/// Canonical name per code (first alias wins for the primary spellings below).
private let keyNames: [Int64: String] = {
    var names: [Int64: String] = [:]
    for (k, v) in keyCodes where names[v] == nil || k.count < names[v]!.count && v != 53 {
        names[v] = k
    }
    names[53] = "escape"
    return names
}()

private let nonPrinting: Set<Int64> = [48, 36, 76, 53, 51, 123, 124, 125, 126, 117, 115, 119, 116, 121,
                                       122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
