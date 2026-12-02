import Foundation

struct IgnoreRule {
    var app: String?            // exact app name
    var bundleID: String?       // exact bundle id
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
    var ignore: [IgnoreRule] = []

    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tabswitcher")
    static let path = dir.appendingPathComponent("config.toml")

    func isIgnored(app: String, bundleID: String?, title: String) -> Bool {
        ignore.contains { $0.matches(app: app, bundleID: bundleID, title: title) }
    }
}

/// Loads the config, re-reading it only when the file's mtime changes.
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
        config = parseConfig(text)
        return true
    }
}

// MARK: - Minimal TOML subset: top-level keys, [[ignore]] tables,
// strings ("basic" and 'literal'), booleans, integers, # comments.

func parseConfig(_ text: String) -> Config {
    var cfg = Config()
    var current: IgnoreRule?
    var lineNo = 0

    func flush() {
        if let r = current { cfg.ignore.append(r) }
        current = nil
    }

    for raw in text.components(separatedBy: .newlines) {
        lineNo += 1
        let line = stripComment(raw).trimmingCharacters(in: .whitespaces)
        if line.isEmpty { continue }
        if line == "[[ignore]]" {
            flush()
            current = IgnoreRule()
            continue
        }
        if line.hasPrefix("[") {
            warn(lineNo, "unknown table \(line)")
            flush()
            continue
        }
        guard let eq = line.firstIndex(of: "=") else {
            warn(lineNo, "expected key = value")
            continue
        }
        let key = line[..<eq].trimmingCharacters(in: .whitespaces)
        let valueText = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard let value = parseValue(valueText) else {
            warn(lineNo, "bad value for \(key)")
            continue
        }

        if current != nil {
            switch (key, value) {
            case ("app", .string(let s)): current!.app = s
            case ("bundle_id", .string(let s)): current!.bundleID = s
            case ("title", .string(let s)):
                do { current!.title = try NSRegularExpression(pattern: s) }
                catch { warn(lineNo, "bad regex \(s)") }
            default: warn(lineNo, "unknown ignore key \(key)")
            }
        } else {
            switch (key, value) {
            case ("preview", .bool(let b)): cfg.preview = b
            case ("max_rows", .int(let i)): cfg.maxRows = max(3, i)
            case ("show_minimized", .bool(let b)): cfg.showMinimized = b
            case ("show_hidden", .bool(let b)): cfg.showHidden = b
            default: warn(lineNo, "unknown key \(key)")
            }
        }
    }
    flush()
    return cfg
}

private enum Value { case string(String), bool(Bool), int(Int) }

private func parseValue(_ s: String) -> Value? {
    if s == "true" { return .bool(true) }
    if s == "false" { return .bool(false) }
    if let i = Int(s) { return .int(i) }
    if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") {
        return .string(String(s.dropFirst().dropLast()))
    }
    if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
        var out = ""
        var esc = false
        for c in s.dropFirst().dropLast() {
            if esc {
                switch c {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(c)
                }
                esc = false
            } else if c == "\\" {
                esc = true
            } else {
                out.append(c)
            }
        }
        return .string(out)
    }
    return nil
}

/// Drops a trailing # comment that is not inside a string.
private func stripComment(_ s: String) -> String {
    var quote: Character?
    var esc = false
    for (i, c) in zip(s.indices, s) {
        if let q = quote {
            if esc { esc = false; continue }
            if c == "\\" && q == "\"" { esc = true; continue }
            if c == q { quote = nil }
        } else if c == "\"" || c == "'" {
            quote = c
        } else if c == "#" {
            return String(s[..<i])
        }
    }
    return s
}

private func warn(_ line: Int, _ msg: String) {
    FileHandle.standardError.write("config.toml:\(line): \(msg)\n".data(using: .utf8)!)
}

let defaultConfig = """
# tabswitcher config. Re-read automatically the next time the switcher opens.

# Show a live thumbnail of the selected window (needs Screen Recording permission).
preview = false

# Rows visible at once; the list scrolls past this.
max_rows = 12

show_minimized = true
# Windows of hidden apps (cmd+h)
show_hidden = true

# Ignore rules. Every field given in a rule must match:
#   app       = exact app name
#   bundle_id = exact bundle identifier
#   title     = regex on the window title (use 'single quotes' to skip escaping)
# Seeded from the Contexts exclude list.

[[ignore]]
bundle_id = "com.apple.finder"

[[ignore]]
bundle_id = "com.cocoatech.PathFinder"

[[ignore]]
bundle_id = "com.contextsformac.Contexts"

[[ignore]]
bundle_id = "com.microsoft.teams"
title = '^Microsoft Teams Notification$'

[[ignore]]
bundle_id = "com.kapeli.dash-setapp"

[[ignore]]
bundle_id = "com.apphousekitchen.aldente-pro-setapp"

[[ignore]]
bundle_id = "com.dannystewart.volumehud"

"""
