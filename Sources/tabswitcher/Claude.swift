import AppKit
import Darwin
import SQLite3

/// A Claude Code or Antigravity CLI session running in a kitty window, directly or inside tmux.
struct ClaudeSession: Equatable {
    /// The kitty OS window (same id as the window list's CGWindowID).
    let windowID: CGWindowID
    let kittySocket: String
    let kittyWindowID: Int
    let title: String
    let cwd: String
    /// Session is working (busy).
    let busy: Bool
    /// Short badge/label tag: "agy", "cwk", "cpr", or custom `tabswitcher_badge`.
    let tag: String
    let badgeColor: String?
    let customIcon: String?
    let customSubtitle: String?

    var folder: String { cwd.isEmpty ? (tag.isEmpty ? "claude" : tag) : (cwd as NSString).lastPathComponent }
}

/// What to show for a kitty OS window in the window list: its active
/// tab's session title (or program), folder, and optional badge/custom overrides.
struct KittyLabel: Equatable {
    let title: String
    let folder: String
    /// Full working directory of the active tab.
    var cwd: String = ""
    let busy: Bool
    let tag: String
    let badgeColor: String?
    let customIcon: String?
    let customSubtitle: String?
    /// Shown under the title instead of the folder path (e.g. the playing track).
    var detail: String? = nil
}

struct KittyScan: Equatable {
    var sessions: [ClaudeSession] = []
    var labels: [CGWindowID: KittyLabel] = [:]
}

/// Asks every kitty instance (remote control socket) what runs in its
/// windows. A window running a tmux client is looked up on that tmux
/// server. Claude sessions are titled from Claude's own files (SessionFiles).
enum ClaudeScanner {
    static let defaultSockets = ["/tmp/mykitty*", "/tmp/kitty*"]

    /// Blocking; call off the main thread.
    static func scan(socketGlobs: [String]) -> KittyScan {
        guard let kitty = kittyPath() else { return KittyScan() }
        let sockets = socketGlobs.flatMap(expandGlob).filter(isSocket)
        var parts = Array(repeating: KittyScan(), count: sockets.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sockets.count) { i in
            let found = scanKitty(kitty: kitty, socket: sockets[i])
            lock.lock()
            parts[i] = found
            lock.unlock()
        }
        var out = KittyScan()
        for p in parts {
            out.sessions += p.sessions
            out.labels.merge(p.labels) { a, _ in a }
        }
        return out
    }

    private static func scanKitty(kitty: String, socket: String) -> KittyScan {
        guard let data = run(kitty, ["@", "--to", "unix:" + socket, "ls"], timeout: 1.5),
              let osWindows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return KittyScan() }
        var out = KittyScan()
        for os in osWindows {
            guard let pwid = os["platform_window_id"] as? Int else { continue }
            let wid = CGWindowID(pwid)
            for tab in os["tabs"] as? [[String: Any]] ?? [] {
                let tabActive = tab["is_active"] as? Bool ?? false
                for win in tab["windows"] as? [[String: Any]] ?? [] {
                    guard let kid = win["id"] as? Int else { continue }
                    let d = applyCustomVars(describeWindow(win), userVars: win["user_vars"] as? [String: String])
                    if d.claude {
                        out.sessions.append(ClaudeSession(windowID: wid, kittySocket: socket, kittyWindowID: kid,
                                                          title: d.title, cwd: d.cwd, busy: d.busy,
                                                          tag: d.tag, badgeColor: d.badgeColor,
                                                          customIcon: d.customIcon, customSubtitle: d.customSubtitle))
                    }
                    if tabActive && (win["is_active"] as? Bool ?? false) || out.labels[wid] == nil {
                        out.labels[wid] = KittyLabel(title: d.title, folder: folderName(d.cwd), cwd: d.cwd, busy: d.busy,
                                                     tag: d.tag, badgeColor: d.badgeColor,
                                                     customIcon: d.customIcon, customSubtitle: d.customSubtitle,
                                                     detail: d.detail)
                    }
                }
            }
        }
        return out
    }

    /// Row icons for agent sessions (overridable by `tabswitcher_icon`); when
    /// they can't load, the row falls back to the tag badge.
    static let claudeIcon = "app:com.anthropic.claudefordesktop"
    static let agyIcon = "bundle:AgyIcon.png"
    static let opencodeIcon = "bundle:OpenCodeIcon.png"
    static let spotifyIcon = "sbar:spotify:#1DB954"

    struct WindowDesc: Equatable {
        var title: String
        var cwd: String
        var busy: Bool
        var claude: Bool
        var tag: String = ""
        var badgeColor: String? = nil
        var customIcon: String? = nil
        var customSubtitle: String? = nil
        var detail: String? = nil
    }

    /// Applies kitty `user_vars` overrides (`tabswitcher_title`, `tabswitcher_subtitle`,
    /// `tabswitcher_icon`, `tabswitcher_badge`) on top of the detected window description.
    static func applyCustomVars(_ desc: WindowDesc, userVars: [String: String]?) -> WindowDesc {
        guard let vars = userVars, !vars.isEmpty else { return desc }
        var d = desc
        if let t = vars["tabswitcher_title"], !t.isEmpty { d.title = t }
        if let sub = vars["tabswitcher_subtitle"], !sub.isEmpty { d.customSubtitle = sub }
        if let icon = vars["tabswitcher_icon"], !icon.isEmpty { d.customIcon = icon }
        if let badge = vars["tabswitcher_badge"], !badge.isEmpty {
            let parsed = BadgeIcon.parseBadgeSpec(badge)
            if !parsed.text.isEmpty { d.tag = parsed.text }
            d.badgeColor = parsed.color
        }
        return d
    }

    private static func describeWindow(_ win: [String: Any]) -> WindowDesc {
        let procs = win["foreground_processes"] as? [[String: Any]] ?? []
        let kittyTitle = win["title"] as? String ?? ""
        var cwd = win["cwd"] as? String ?? ""
        for p in procs {
            let cmd = p["cmdline"] as? [String] ?? []
            if let c = p["cwd"] as? String, !c.isEmpty { cwd = c }
            guard let exe = cmd.first.map({ ($0 as NSString).lastPathComponent }) else { continue }
            if let spec = AgentRegistry.forProcess(exe) {
                return describeWindow(for: spec, pid: p["pid"] as? Int, terminalTitle: kittyTitle, cwd: cwd)
            }
            if exe == "tmux", let pane = tmuxPane(tmuxArgs: cmd) {
                return pane
            }
        }
        return WindowDesc(title: kittyTitle, cwd: cwd, busy: false, claude: false)
    }

    /// Dispatches a detected process to the reader for its registry kind.
    private static func describeWindow(for spec: AgentSpec, pid: Int?, terminalTitle: String, cwd: String) -> WindowDesc {
        switch spec.kind {
        case "agy":
            let s = describeAgy(pid: pid, cwd: cwd)
            return WindowDesc(title: s.title, cwd: s.cwd, busy: s.busy, claude: true, tag: spec.tag,
                              badgeColor: spec.color, customIcon: spec.icon)
        case "opencode":
            let s = describeOpencode(terminalTitle: terminalTitle, cwd: cwd)
            return WindowDesc(title: s.title, cwd: s.cwd, busy: s.busy, claude: true, tag: spec.tag,
                              badgeColor: spec.color, customIcon: spec.icon)
        default: // claude
            let s = describe(pid: pid, terminalTitle: terminalTitle, cwd: cwd)
            let a = AgentRegistry.forTag(s.tag) ?? spec
            return WindowDesc(title: s.title, cwd: s.cwd, busy: s.busy, claude: true, tag: s.tag,
                              badgeColor: a.color, customIcon: a.icon)
        }
    }

    /// Title and state from Claude's own files, else the terminal title:
    /// a /rename name, else your latest message in the session.
    private static func describe(pid: Int?, terminalTitle: String, cwd: String) -> (title: String, cwd: String, busy: Bool, tag: String) {
        let (fallback, spin) = cleanTitle(terminalTitle)
        guard let pid, let info = SessionFiles.info(pid: pid) else { return (fallback, cwd, spin, "") }
        let dir = info.cwd.isEmpty ? cwd : info.cwd
        let tag = SessionFiles.profileTag(configDirName: info.configDir.lastPathComponent)
        if info.nameSource == "user", !info.name.isEmpty { return (info.name, dir, info.busy, tag) }
        if let p = SessionFiles.lastPrompt(info) { return (p, dir, info.busy, tag) }
        return (fallback, dir, info.busy, tag)
    }

    /// Title and state from Antigravity CLI's own presence lock and
    /// conversation_summaries.db.
    private static func describeAgy(pid: Int?, cwd: String) -> (title: String, cwd: String, busy: Bool) {
        guard let pid, let info = AgySessionFiles.info(pid: pid) else { return ("agy", cwd, false) }
        let dir = info.cwd.isEmpty ? cwd : info.cwd
        let title = !info.title.isEmpty ? info.title : (!info.preview.isEmpty ? info.preview : "agy")
        return (title, dir, info.busy)
    }

    /// Title and state from opencode's sqlite db, matched by the window's cwd.
    private static func describeOpencode(terminalTitle: String, cwd: String) -> (title: String, cwd: String, busy: Bool) {
        let fallback = opencodeTitle(terminalTitle)
        guard let info = OpencodeSessionFiles.info(cwd: cwd) else { return (fallback, cwd, false) }
        let dir = info.cwd.isEmpty ? cwd : info.cwd
        let title = !info.title.isEmpty ? info.title : fallback
        return (title, dir, info.busy)
    }

    /// opencode titles its terminal `OC | <session title>`.
    static func opencodeTitle(_ raw: String) -> String {
        for prefix in ["OC | ", "OC|"] where raw.hasPrefix(prefix) {
            let t = raw.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? "opencode" : t
        }
        return raw.isEmpty ? "opencode" : raw
    }

    /// The Claude pane on the tmux server the client talks to, else its
    /// active pane (pane title, or the running command).
    private static func tmuxPane(tmuxArgs: [String]) -> WindowDesc? {
        guard let tmux = tmuxPath() else { return nil }
        var server: [String] = []
        for (i, a) in tmuxArgs.enumerated() where (a == "-L" || a == "-S") && i + 1 < tmuxArgs.count {
            server = [a, tmuxArgs[i + 1]]
            break
        }
        let fmt = "#{pane_current_command}\t#{pane_title}\t#{pane_current_path}\t#{pane_pid}\t#{pane_active}#{window_active}\t#{pane_id}"
        guard let data = run(tmux, server + ["list-panes", "-a", "-F", fmt], timeout: 1.0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var active: WindowDesc?
        var activePane: (command: String, id: String)?
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 6 else { continue }
            if isClaude(command: f[0], title: f[1]) {
                return describeWindow(for: AgentRegistry.forProcess("claude") ?? AgentRegistry.all[0],
                                      pid: Int(f[3]), terminalTitle: f[1], cwd: f[2])
            }
            if let spec = AgentRegistry.forProcess(f[0]) {
                return describeWindow(for: spec, pid: Int(f[3]), terminalTitle: f[1], cwd: f[2])
            }
            if active == nil || f[4] == "11" {
                active = WindowDesc(title: paneTitle(title: f[1], command: f[0]), cwd: f[2], busy: false, claude: false)
                activePane = (f[0], f[5])
            }
        }
        if let (command, pane) = activePane, isSpotifyPlayer(command: command) {
            active?.title = "Spotify"
            active?.customIcon = spotifyIcon
            if let data = run(tmux, server + ["capture-pane", "-p", "-t", pane], timeout: 1.0),
               let track = nowPlaying(screen: String(decoding: data, as: UTF8.self)) {
                active?.detail = track
            }
        }
        return active
    }

    /// Nix wraps the binary, so the process shows up as ".spotify_player".
    static func isSpotifyPlayer(command: String) -> Bool {
        command.hasPrefix("spotify_player") || command.hasPrefix(".spotify_player")
    }

    /// "▶ Track • Artists" from spotify_player's Playback box. Only lines below
    /// the box header count, because the track list marks the playing row with
    /// the same icon. nil when the box isn't on screen.
    static func nowPlaying(screen: String) -> String? {
        let lines = screen.split(separator: "\n")
        guard let header = lines.lastIndex(where: { $0.contains("┌Playback") }) else { return nil }
        for line in lines[(header + 1)...] {
            guard let icon = ["▶", "▌▌"].lazy.compactMap({ line.range(of: $0) }).first else { continue }
            let text = line[icon.lowerBound...]
                .trimmingCharacters(in: CharacterSet(charactersIn: "│").union(.whitespaces))
            return text.contains(" • ") ? text : nil
        }
        return nil
    }

    /// tmux's default pane title is the host name; show the command then.
    static func paneTitle(title: String, command: String) -> String {
        let host = ProcessInfo.processInfo.hostName
        let short = host.split(separator: ".").first.map(String.init) ?? host
        if title.isEmpty || title == host || title == short || title.hasSuffix(".local") { return command }
        return title
    }

    /// Full path with the home folder as `~`; nil when unknown.
    static func prettyPath(_ cwd: String) -> String? {
        if cwd.isEmpty { return nil }
        let home = NSHomeDirectory()
        if cwd == home { return "~" }
        if cwd.hasPrefix(home + "/") { return "~" + cwd.dropFirst(home.count) }
        return cwd
    }

    static func folderName(_ cwd: String) -> String {
        if cwd.isEmpty { return "" }
        if cwd == NSHomeDirectory() { return "~" }
        return (cwd as NSString).lastPathComponent
    }

    /// Claude shows up as "claude" or as its version ("2.1.336").
    static func isClaude(command: String, title: String) -> Bool {
        if command == "claude" { return true }
        let parts = command.split(separator: ".")
        if parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            return true
        }
        return false
    }

    /// Antigravity CLI shows up as "antigravity" or "agy".
    static func isAgy(command: String) -> Bool {
        command == "antigravity" || command == "agy"
    }

    /// opencode's TUI runs as "opencode".
    static func isOpencode(command: String) -> Bool {
        command == "opencode"
    }

    /// Strips Claude's status glyph: ✳ = idle, braille spinner = working.
    static func cleanTitle(_ raw: String) -> (String, Bool) {
        guard let first = raw.unicodeScalars.first else { return ("Claude", false) }
        let busy = (0x2800...0x28FF).contains(first.value)
        if busy || first == "\u{2733}" {
            let rest = String(raw.unicodeScalars.dropFirst()).trimmingCharacters(in: .whitespaces)
            return (rest.isEmpty ? "Claude" : rest, busy)
        }
        return (raw, false)
    }

    /// Focuses the kitty window (tab) inside its OS window.
    static func focusKittyWindow(_ s: ClaudeSession) {
        guard let kitty = kittyPath() else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = run(kitty, ["@", "--to", "unix:" + s.kittySocket, "focus-window", "--match", "id:\(s.kittyWindowID)"],
                    timeout: 1.0)
        }
    }

    // MARK: - Helpers

    private static func kittyPath() -> String? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.kovidgoyal.kitty") {
            let p = url.appendingPathComponent("Contents/MacOS/kitty").path
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return firstExecutable(["/Applications/kitty.app/Contents/MacOS/kitty", "/opt/homebrew/bin/kitty"])
    }

    private static func tmuxPath() -> String? {
        // the nix profile first: tmux moved there from Homebrew
        firstExecutable([NSHomeDirectory() + "/.nix-profile/bin/tmux", "/run/current-system/sw/bin/tmux",
                         "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"])
    }

    private static func firstExecutable(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func expandGlob(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }

    private static func isSocket(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK
    }

    /// Runs a command, returning stdout, or nil on failure or timeout.
    private static func run(_ exe: String, _ args: [String], timeout: TimeInterval) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        // Launched at login the app has no LANG; tmux then swaps non-ASCII and
        // tabs in -F output for "_", which breaks the tab-separated parse.
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let done = DispatchSemaphore(value: 0)
        var data = Data()
        DispatchQueue.global().async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            return nil
        }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}

/// Claude Code's own files: `<config>/sessions/<pid>.json` for every
/// running session (id, cwd, name, busy/idle) and the session transcript
/// `<config>/projects/<cwd>/<id>.jsonl`. Config dirs: ~/.claude*.
enum SessionFiles {
    struct Info {
        let configDir: URL
        let sessionID: String
        let cwd: String
        let name: String
        let nameSource: String
        let busy: Bool
    }

    static func configDirs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.sorted()
            .map { home.appendingPathComponent($0) }
    }

    /// Maps Claude config dir name to short profile tag (`cwk`, `cpr`).
    static func profileTag(configDirName: String) -> String {
        for a in AgentRegistry.all where a.kind == "claude" {
            if (a.configDir as NSString).lastPathComponent == configDirName { return a.tag }
        }
        // Legacy names, unless the agent was explicitly excluded in config.
        switch configDirName {
        case ".claude-work": return AgentRegistry.forTag("cwk") != nil ? "cwk" : ""
        case ".claude-personal": return AgentRegistry.forTag("cpr") != nil ? "cpr" : ""
        default: return ""
        }
    }

    static func info(pid: Int) -> Info? {
        for dir in configDirs() {
            let f = dir.appendingPathComponent("sessions/\(pid).json")
            guard let data = try? Data(contentsOf: f),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = j["sessionId"] as? String else { continue }
            return Info(configDir: dir, sessionID: id, cwd: j["cwd"] as? String ?? "",
                        name: j["name"] as? String ?? "", nameSource: j["nameSource"] as? String ?? "",
                        busy: (j["status"] as? String) == "busy")
        }
        return nil
    }

    /// `/Users/a_b/x.y` -> `-Users-a-b-x-y`
    static func projectDirName(_ cwd: String) -> String {
        String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    static func transcript(_ i: Info) -> URL? {
        let projects = i.configDir.appendingPathComponent("projects")
        let direct = projects.appendingPathComponent(projectDirName(i.cwd)).appendingPathComponent(i.sessionID + ".jsonl")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        for d in (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let u = projects.appendingPathComponent(d).appendingPathComponent(i.sessionID + ".jsonl")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// Your latest message that says something (not a slash command or a
    /// one-word reply), from the transcript's last 256 KB.
    static func lastPrompt(_ i: Info) -> String? {
        guard let url = transcript(i), let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        try? fh.seek(toOffset: size > 256 << 10 ? size - (256 << 10) : 0)
        guard let data = try? fh.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() where line.contains("\"type\":\"user\"") {
            if let p = humanPrompt(String(line)) { return p }
        }
        return nil
    }

    static func humanPrompt(_ line: String) -> String? {
        guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              j["type"] as? String == "user", j["isSidechain"] as? Bool != true, j["isMeta"] as? Bool != true,
              let msg = j["message"] as? [String: Any] else { return nil }
        if let origin = j["origin"] as? [String: Any], let kind = origin["kind"] as? String, kind != "human" { return nil }
        var text = ""
        if let s = msg["content"] as? String { text = s }
        else if let parts = msg["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: " ")
        }
        return cleanPrompt(text)
    }

    /// One line, no pastes or command tags; nil when too thin to name a session.
    static func cleanPrompt(_ raw: String) -> String? {
        var s = raw
        while let a = s.range(of: "<"), let tagEnd = s.range(of: ">", range: a.upperBound..<s.endIndex) {
            let tag = s[a.upperBound..<tagEnd.lowerBound]
            guard let name = tag.split(separator: " ").first, name.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "_" }),
                  let close = s.range(of: "</\(name)>", range: tagEnd.upperBound..<s.endIndex) else { break }
            s.removeSubrange(a.lowerBound..<close.upperBound)
        }
        s = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        s = s.trimmingCharacters(in: .whitespaces)
        let words = s.split(separator: " ").filter { $0.filter(\.isLetter).count >= 2 }
        if s.hasPrefix("/") || words.count < 3 { return nil }
        return s
    }
}

/// Antigravity CLI's own state: each running `antigravity` process holds an
/// open lock file `~/.gemini/antigravity-cli/presence/<conversation_id>.lock`,
/// and `~/.gemini/antigravity-cli/conversation_summaries.db` stores the title,
/// run status, and workspace URI for each conversation.
enum AgySessionFiles {
    struct Info {
        let conversationID: String
        let title: String
        let preview: String
        let cwd: String
        let busy: Bool
    }

    static let baseDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity-cli")

    static func info(pid: Int) -> Info? {
        guard let id = conversationID(forPID: pid_t(pid)) else { return nil }
        return summary(forID: id)
    }

    /// Finds the open `presence/<id>.lock` FD on `pid` (or its direct child
    /// processes when `pid` is a shell running inside tmux).
    static func conversationID(forPID pid: pid_t) -> String? {
        let prefix = baseDir.appendingPathComponent("presence").path + "/"
        if let id = presenceLockID(pid: pid, prefix: prefix) { return id }
        for child in childPIDs(of: pid) {
            if let id = presenceLockID(pid: child, prefix: prefix) { return id }
        }
        return nil
    }

    private static let dbLock = NSLock()

    private static func presenceLockID(pid: pid_t, prefix: String) -> String? {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let count = Int(bytes) / stride + 64
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let actual = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(count * stride))
        guard actual > 0 else { return nil }
        let n = Int(actual) / stride
        for i in 0..<n where fds[i].proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var vnode = vnode_fdinfowithpath()
            let got = proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO,
                                     &vnode, Int32(MemoryLayout<vnode_fdinfowithpath>.size))
            guard got > 0 else { continue }
            let path = withUnsafePointer(to: vnode.pvip.vip_path) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if path.hasPrefix(prefix), path.hasSuffix(".lock") {
                return String(path.dropFirst(prefix.count).dropLast(5))
            }
        }
        return nil
    }

    private static func childPIDs(of pid: pid_t) -> [pid_t] {
        var buf = [pid_t](repeating: 0, count: 64)
        let bytes = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.stride))
        guard bytes > 0 else { return [] }
        return Array(buf.prefix(Int(bytes) / MemoryLayout<pid_t>.stride))
    }

    private static func summary(forID id: String) -> Info? {
        dbLock.lock()
        defer { dbLock.unlock() }
        let dbPath = baseDir.appendingPathComponent("conversation_summaries.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return annotationFallback(forID: id)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let sql = "SELECT title, preview, status, not_fully_idle, workspace_uris FROM conversation_summaries WHERE conversation_id = ? LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return annotationFallback(forID: id)
        }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return annotationFallback(forID: id) }

        func col(_ i: Int32) -> String {
            sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
        }
        let title = col(0)
        let preview = col(1)
        let status = col(2)
        let notFullyIdle = sqlite3_column_int(stmt, 3) != 0
        let cwd = parseWorkspacePath(col(4))
        let busy = status == "CASCADE_RUN_STATUS_RUNNING" || notFullyIdle
        return Info(conversationID: id, title: title, preview: preview, cwd: cwd, busy: busy)
    }

    private static func annotationFallback(forID id: String) -> Info? {
        let f = baseDir.appendingPathComponent("annotations/\(id).pbtxt")
        guard let text = try? String(contentsOf: f, encoding: .utf8),
              let start = text.range(of: "title:\""),
              let end = text.range(of: "\"", range: start.upperBound..<text.endIndex) else { return nil }
        let title = String(text[start.upperBound..<end.lowerBound])
        return Info(conversationID: id, title: title, preview: "", cwd: "", busy: false)
    }

    /// Parses `["file:///Users/..."]` into `/Users/...`.
    static func parseWorkspacePath(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String],
              let first = uris.first,
              let url = URL(string: first) else { return "" }
        return url.path
    }
}

/// opencode's own state: one sqlite db holds every session
/// (`~/.local/share/opencode/opencode.db`). A window is matched to its
/// project's newest session by path.
enum OpencodeSessionFiles {
    struct Info {
        let sessionID: String
        let title: String
        let cwd: String
        let busy: Bool
    }

    static let dbPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/opencode/opencode.db").path
    private static let lock = NSLock()

    /// Newest session whose directory is `cwd` or a parent of it.
    static func info(cwd: String) -> Info? {
        guard let rows = sessions() else { return nil }
        if let exact = rows.first(where: { !cwd.isEmpty && $0.cwd == cwd }) { return exact }
        if cwd.isEmpty { return nil }
        return rows.filter { !$0.cwd.isEmpty && cwd.hasPrefix($0.cwd + "/") }
            .max { $0.cwd.count < $1.cwd.count }
    }

    private static func sessions() -> [Info]? {
        lock.lock()
        defer { lock.unlock() }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let sql = """
            SELECT id, COALESCE(title, ''), COALESCE(directory, ''), time_busy, time_idle
            FROM session_v2
            WHERE parent_id IS NULL AND time_archived IS NULL
            ORDER BY time_updated DESC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        func col(_ i: Int32) -> String {
            sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
        }
        var out: [Info] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let busy = sqlite3_column_int64(stmt, 3)
            let idle = sqlite3_column_int64(stmt, 4)
            out.append(Info(sessionID: col(0), title: col(1), cwd: col(2), busy: busy > idle))
        }
        return out
    }
}
