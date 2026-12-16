import Foundation

/// One entry in the shared agent registry. csess, ags and tabswitcher all read
/// `~/.config/agents.json`, then the per-tool `~/.config/<tool>/agents.json`,
/// which overrides it by `id`. Adding an agent of an existing `kind` is a config
/// edit; only a brand new kind needs code here.
struct AgentSpec {
    let id: String
    let name: String
    let kind: String        // claude | agy | opencode
    let tag: String
    let color: String       // "#RRGGBB"
    let icon: String        // tabswitcher icon spec
    let process: [String]   // process basenames that mean "this agent is running"
    let configDir: String   // expanded path
}

enum AgentRegistry {
    private static let loaded = load()

    static var all: [AgentSpec] { loaded.agents }
    /// Agent ids dropped by an "exclude" list or "enabled": false.
    static var excluded: Set<String> { loaded.excluded }

    static func forProcess(_ basename: String) -> AgentSpec? {
        all.first { $0.process.contains(basename) }
    }

    static func forTag(_ tag: String) -> AgentSpec? {
        all.first { $0.tag == tag || $0.id == tag }
    }

    static func forConfigDir(_ path: String) -> AgentSpec? {
        let p = (path as NSString).standardizingPath
        return all.first { a in
            guard !a.configDir.isEmpty else { return false }
            let d = (a.configDir as NSString).standardizingPath
            return p == d || p.hasSuffix("/" + (d as NSString).lastPathComponent)
        }
    }

    // MARK: loading

    private static var globalPath: String {
        ProcessInfo.processInfo.environment["AGENTS_CONFIG"]
            ?? (NSHomeDirectory() + "/.config/agents.json")
    }

    private static var localPath: String {
        ProcessInfo.processInfo.environment["AGENTS_LOCAL_CONFIG"]
            ?? (NSHomeDirectory() + "/.config/tabswitcher/agents.json")
    }

    private static func load() -> (agents: [AgentSpec], excluded: Set<String>) {
        // Layered: built-in < global < per-tool. Entries merge by id, field by
        // field. Any layer can drop lower agents with a top-level "exclude":
        // ["id", ...] or an entry carrying "enabled": false.
        var order: [String] = []
        var merged: [String: [String: Any]] = [:]
        var dropped = Set<String>()

        func remove(_ id: String) {
            dropped.insert(id)
            merged[id] = nil
            order.removeAll { $0 == id }
        }
        func add(_ layer: [String: Any]) {
            for id in layer["exclude"] as? [String] ?? [] { remove(id) }
            for e in layer["agents"] as? [[String: Any]] ?? [] {
                guard let id = e["id"] as? String, !id.isEmpty else { continue }
                if let en = e["enabled"] as? Bool, !en { remove(id); continue }
                dropped.remove(id)
                if merged[id] == nil { merged[id] = [:]; order.append(id) }
                for (k, v) in e { merged[id]![k] = v }
            }
        }

        add(["agents": builtin])
        add(readLayer(globalPath))
        add(readLayer(localPath))
        let specs = order.compactMap { spec(from: merged[$0]!) }
        return (specs.isEmpty ? builtin.compactMap { spec(from: $0) } : specs, dropped)
    }

    /// Parses one agents.json layer (empty if absent or broken), so a bad local
    /// file falls back to the layers below it.
    private static func readLayer(_ path: String) -> [String: Any] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        let body = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private static func spec(from r: [String: Any]) -> AgentSpec? {
        guard let id = r["id"] as? String, !id.isEmpty else { return nil }
        func str(_ k: String, _ d: String) -> String { r[k] as? String ?? d }
        let dir = str("config_dir", "")
        return AgentSpec(
            id: id,
            name: str("name", id),
            kind: str("kind", "claude"),
            tag: str("tag", id),
            color: str("color", ""),
            icon: str("icon", ""),
            process: (r["process"] as? [String]) ?? [id],
            configDir: dir.hasPrefix("~/") ? NSHomeDirectory() + String(dir.dropFirst(1)) : dir)
    }

    private static let builtin: [[String: Any]] = [
        ["id": "cwk", "name": "Claude (work)", "kind": "claude", "tag": "cwk", "color": "#D97757",
         "icon": "app:com.anthropic.claudefordesktop", "process": ["claude"],
         "config_dir": NSHomeDirectory() + "/.claude-work"],
        ["id": "cpr", "name": "Claude (personal)", "kind": "claude", "tag": "cpr", "color": "#0D9488",
         "icon": "app:com.anthropic.claudefordesktop", "process": ["claude"],
         "config_dir": NSHomeDirectory() + "/.claude-personal"],
        ["id": "agy", "name": "Antigravity", "kind": "agy", "tag": "agy", "color": "#6366F1",
         "icon": "bundle:AgyIcon.png", "process": ["antigravity", "agy"],
         "config_dir": NSHomeDirectory() + "/.gemini/antigravity-cli"],
        ["id": "opencode", "name": "opencode", "kind": "opencode", "tag": "oc", "color": "#52525B",
         "icon": "bundle:OpenCodeIcon.png", "process": ["opencode"],
         "config_dir": NSHomeDirectory() + "/.local/share/opencode"],
    ]
}
