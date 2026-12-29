import AppKit
import Yams

struct IgnoreRule {
    var app: String?                 // exact app name
    var bundleID: String?            // exact bundle id
    var title: NSRegularExpression?  // regex on window title

    /// All fields that are set must match. A rule with no fields matches nothing.
    func matches(app appName: String, bundleID bid: String?, title t: String) -> Bool {
        if app == nil && bundleID == nil && title == nil { return false }
        if let a = app, a != appName { return false }
        if let b = bundleID, b != bid { return false }
        if let re = title {
            let r = NSRange(t.startIndex..., in: t)
            if re.firstMatch(in: t, range: r) == nil { return false }
        }
        return true
    }
}

struct Config {
    var preview = false
    var maxRows = 12
    var showMinimized = false
    /// Shortcut hints at the bottom of the panel.
    var showHints = true
    var showHidden = true
    var previewWidth = 1100
    var previewOpacity = 1.0
    var listOpacity = 0.85
    var accentColor: NSColor?       // nil = blue #2F62D8
    var backgroundColor: NSColor?   // nil = graphite #2B2B2E
    var keys = Keymap()
    var ignore: [IgnoreRule] = []
    /// Bundle id -> icon spec (see BadgeIcon) shown instead of the app's own icon.
    /// Programs without a bundle id (e.g. Homebrew's mpv) are matched by app name.
    var icons: [String: String] = [:]
    /// kitty remote-control sockets (globs) to look for Claude sessions in.
    var claudeKittySockets = ClaudeScanner.defaultSockets

    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tabswitcher")
    static let path = dir.appendingPathComponent("config.yaml")

    func isIgnored(app: String, bundleID: String?, title: String) -> Bool {
        ignore.contains { $0.matches(app: app, bundleID: bundleID, title: title) }
    }
}

/// Loads the config, re-reading it only when the file's mtime changes.
/// A broken file keeps the last good config and logs the error.
final class ConfigStore {
    private(set) var config = Config()
    /// Bumped on every reload, so several readers can each notice a change.
    private(set) var version = 0
    private var mtime: Date?

    init() {
        if !FileManager.default.fileExists(atPath: Config.path.path) {
            try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
            try? defaultConfig.write(to: Config.path, atomically: true, encoding: .utf8)
        }
        reloadIfChanged()
    }

    @discardableResult
    func reloadIfChanged() -> Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: Config.path.path)
        let m = attrs?[.modificationDate] as? Date
        if m == mtime { return false }
        mtime = m
        version += 1
        guard let text = try? String(contentsOf: Config.path, encoding: .utf8) else {
            config = Config()
            return true
        }
        do {
            config = try parseConfig(text)
        } catch {
            NSLog("tabswitcher: config.yaml: \(error) (keeping previous config)")
        }
        return true
    }
}

// MARK: - YAML

private struct RawConfig: Decodable {
    var preview: Bool?
    var max_rows: Int?
    var show_minimized: Bool?
    var show_hints: Bool?
    var show_hidden: Bool?
    var preview_width: Int?
    var preview_opacity: Double?
    var list_opacity: Double?
    var accent_color: String?
    var background_color: String?
    var keys: [String: OneOrMany]?
    var ignore: [RawRule]?
    var icons: [String: String]?
    var claude_kitty_sockets: OneOrMany?
}

/// `next: cmd+j` or `next: [cmd+j, down]`.
private enum OneOrMany: Decodable {
    case one(String), many([String])
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .one(s) } else { self = .many(try c.decode([String].self)) }
    }
    var list: [String] { switch self { case .one(let s): return [s]; case .many(let a): return a } }
}

private struct RawRule: Decodable {
    var app: String?
    var bundle_id: String?
    var title: String?
}

func parseConfig(_ text: String) throws -> Config {
    var cfg = Config()
    // An empty or all-comment file decodes as null; treat it as defaults.
    guard let raw = try YAMLDecoder().decode(RawConfig?.self, from: text) else { return cfg }
    if let v = raw.preview { cfg.preview = v }
    if let v = raw.max_rows { cfg.maxRows = max(3, v) }
    if let v = raw.show_minimized { cfg.showMinimized = v }
    if let v = raw.show_hints { cfg.showHints = v }
    if let v = raw.show_hidden { cfg.showHidden = v }
    if let v = raw.preview_width { cfg.previewWidth = max(200, v) }
    if let v = raw.preview_opacity { cfg.previewOpacity = min(1, max(0.1, v)) }
    if let v = raw.list_opacity { cfg.listOpacity = min(1, max(0.1, v)) }
    if let v = raw.accent_color {
        cfg.accentColor = NSColor(hex: v)
        if cfg.accentColor == nil { NSLog("tabswitcher: config.yaml: accent_color: bad hex \(v)") }
    }
    if let v = raw.background_color {
        cfg.backgroundColor = NSColor(hex: v)
        if cfg.backgroundColor == nil { NSLog("tabswitcher: config.yaml: background_color: bad hex \(v)") }
    }
    for (name, value) in raw.keys ?? [:] {
        var specs: [KeySpec] = []
        for text in value.list {
            if let k = KeySpec(text) { specs.append(k) }
            else { NSLog("tabswitcher: config.yaml: keys.\(name): unknown key \"\(text)\"") }
        }
        if name == "claude_activate" {
            if value.list.isEmpty { cfg.keys.claudeActivate = nil }
            else if let first = specs.first, !first.mods.subtracting(.shift).isEmpty { cfg.keys.claudeActivate = first }
            else { NSLog("tabswitcher: config.yaml: keys.claude_activate needs a modifier, e.g. alt+tab") }
        } else if name == "activate" {
            if let first = specs.first, !first.mods.subtracting(.shift).isEmpty { cfg.keys.activate = first }
            else { NSLog("tabswitcher: config.yaml: keys.activate needs a modifier, e.g. cmd+tab") }
        } else if let action = KeyAction(rawValue: name) {
            cfg.keys.bindings[action] = specs   // replaces that action's defaults; [] disables it
        } else {
            NSLog("tabswitcher: config.yaml: keys: unknown action \(name)")
        }
    }
    if let v = raw.claude_kitty_sockets { cfg.claudeKittySockets = v.list }
    if let v = raw.icons { cfg.icons = v }
    for (i, r) in (raw.ignore ?? []).enumerated() {
        var rule = IgnoreRule(app: r.app, bundleID: r.bundle_id)
        if let t = r.title {
            do { rule.title = try NSRegularExpression(pattern: t) }
            catch { NSLog("tabswitcher: config.yaml: ignore[\(i)]: bad regex \(t), rule skipped"); continue }
        }
        cfg.ignore.append(rule)
    }
    return cfg
}

let defaultConfig = """
# tabswitcher config. Re-read automatically the next time the switcher opens.

# Show a live thumbnail of the selected window (needs Screen Recording permission).
preview: false
# Preview size in points: every window gets the area of a 16:10 window this wide
# (wide windows come out wider, square ones narrower); limited by the screen.
preview_width: 1100
# Transparency, 0.1 (faint) to 1.0 (solid). list_opacity only affects the
# background; text stays crisp.
list_opacity: 0.85
# Colors as "#RRGGBB" (flat: graphite panel, blue selection by default).
# accent_color = selected row, background_color = panel.
# accent_color: "#2F62D8"
# background_color: "#2B2B2E"
preview_opacity: 1.0

# Rows visible at once; the list scrolls past this.
max_rows: 12
# Shortcut hints (preview, search, pin, ...) at the bottom of the panel.
show_hints: true

show_minimized: false
# Windows of hidden apps (cmd+h)
show_hidden: true

# Key bindings. Each action replaces its defaults; give one key or a list.
# Format: [cmd+][ctrl+][alt+][shift+]key  (keys: a-z 0-9 , . / ; ' [ ] - = `
# tab space return enter escape backspace up down left right f1-f12 ...).
# While the list is open the activate modifier (cmd) is optional, so
# "cmd+j" also works as plain j when pinned. In search mode letter keys
# need their modifier, so typing still filters. Uncomment to change:
# keys:
#   activate: cmd+tab            # +shift opens from the bottom
#   claude_activate: alt+tab     # only Claude Code sessions (kitty); [] = off
#   next: [cmd+tab, cmd+j, cmd+n, down, ctrl+n, ctrl+j]
#   prev: [cmd+shift+tab, cmd+k, cmd+p, "cmd+`", up, ctrl+p, ctrl+k]
#   pin: cmd+i
#   search: cmd+s
#   preview: cmd+shift+p
#   close_window: cmd+w
#   minimize_window: cmd+m
#   quit_app: cmd+q             # asks first: press again to quit
#   open_config: "cmd+,"
#   switch: [return, enter]
#   cancel: escape

# claude_activate lists Claude Code sessions running in kitty (directly or
# in tmux). kitty needs remote control: allow_remote_control yes and
# listen_on unix:/tmp/mykitty in kitty.conf. Sockets to ask (globs):
# claude_kitty_sockets: ["/tmp/mykitty*", "/tmp/kitty*"]

# Replace an app's icon in the list: bundle id -> image file, "app:<bundle id>"
# or "sf:<symbol>:#RRGGBB". Programs without a bundle id (such as mpv from
# Homebrew) go by app name.
# icons:
#   org.mozilla.firefox: ~/.config/tabswitcher/icons/firefox.png
#   mpv: "app:io.mpv"

# Ignore rules. Every field given in a rule must match:
#   app:       exact app name
#   bundle_id: exact bundle identifier  (osascript -e 'id of app "Name"')
#   title:     regex on the window title (single quotes = no escaping)
# Seeded from the Contexts exclude list.
ignore:
  - bundle_id: com.apple.finder
  - bundle_id: com.cocoatech.PathFinder
  - bundle_id: com.contextsformac.Contexts
  - bundle_id: com.microsoft.teams
    title: '^Microsoft Teams Notification$'
  - bundle_id: com.kapeli.dash-setapp
  - bundle_id: com.apphousekitchen.aldente-pro-setapp
  - bundle_id: com.dannystewart.volumehud

"""

extension NSColor {
    /// "#RRGGBB" or "RRGGBB".
    convenience init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}
