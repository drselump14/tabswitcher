import Foundation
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
    var showMinimized = true
    var showHidden = true
    var previewWidth = 900
    var previewOpacity = 1.0
    var listOpacity = 0.85
    var ignore: [IgnoreRule] = []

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
    var show_hidden: Bool?
    var preview_width: Int?
    var preview_opacity: Double?
    var list_opacity: Double?
    var ignore: [RawRule]?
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
    if let v = raw.show_hidden { cfg.showHidden = v }
    if let v = raw.preview_width { cfg.previewWidth = max(200, v) }
    if let v = raw.preview_opacity { cfg.previewOpacity = min(1, max(0.1, v)) }
    if let v = raw.list_opacity { cfg.listOpacity = min(1, max(0.1, v)) }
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
# Max preview width in points; height follows the window's shape, limited by the screen.
preview_width: 900
# Transparency, 0.1 (faint) to 1.0 (solid).
list_opacity: 0.85
preview_opacity: 1.0

# Rows visible at once; the list scrolls past this.
max_rows: 12

show_minimized: true
# Windows of hidden apps (cmd+h)
show_hidden: true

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
