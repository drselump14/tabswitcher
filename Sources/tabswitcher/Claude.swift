import AppKit
import Darwin

/// A Claude Code session running in a kitty window, directly or inside tmux.
struct ClaudeSession: Equatable {
    /// The kitty OS window (same id as the window list's CGWindowID).
    let windowID: CGWindowID
    let kittySocket: String
    let kittyWindowID: Int
    let title: String
    let cwd: String
    /// Claude is working (its session file says busy).
    let busy: Bool

    var folder: String { cwd.isEmpty ? "claude" : (cwd as NSString).lastPathComponent }
}

/// What to show for a kitty OS window in the window list: its active
/// tab's session title (or program) and folder.
struct KittyLabel: Equatable {
    let title: String
    let folder: String
    let busy: Bool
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
                    let d = describeWindow(win)
                    if d.claude {
                        out.sessions.append(ClaudeSession(windowID: wid, kittySocket: socket, kittyWindowID: kid,
                                                          title: d.title, cwd: d.cwd, busy: d.busy))
                    }
                    if tabActive && (win["is_active"] as? Bool ?? false) || out.labels[wid] == nil {
                        out.labels[wid] = KittyLabel(title: d.title, folder: folderName(d.cwd), busy: d.busy)
                    }
                }
            }
        }
        return out
    }

    private struct WindowDesc {
        var title: String, cwd: String, busy: Bool, claude: Bool
    }

    private static func describeWindow(_ win: [String: Any]) -> WindowDesc {
        let procs = win["foreground_processes"] as? [[String: Any]] ?? []
        let kittyTitle = win["title"] as? String ?? ""
        var cwd = win["cwd"] as? String ?? ""
        for p in procs {
            let cmd = p["cmdline"] as? [String] ?? []
            if let c = p["cwd"] as? String, !c.isEmpty { cwd = c }
            guard let exe = cmd.first.map({ ($0 as NSString).lastPathComponent }) else { continue }
            if exe == "claude" {
                let s = describe(pid: p["pid"] as? Int, terminalTitle: kittyTitle, cwd: cwd)
                return WindowDesc(title: s.title, cwd: s.cwd, busy: s.busy, claude: true)
            }
            if exe == "tmux", let pane = tmuxPane(tmuxArgs: cmd) {
                return pane
            }
        }
        return WindowDesc(title: kittyTitle, cwd: cwd, busy: false, claude: false)
    }

    /// Title and state from Claude's own files, else the terminal title:
    /// a /rename name, else your latest message in the session.
    private static func describe(pid: Int?, terminalTitle: String, cwd: String) -> (title: String, cwd: String, busy: Bool) {
        let (fallback, spin) = cleanTitle(terminalTitle)
        guard let pid, let info = SessionFiles.info(pid: pid) else { return (fallback, cwd, spin) }
        let dir = info.cwd.isEmpty ? cwd : info.cwd
        if info.nameSource == "user", !info.name.isEmpty { return (info.name, dir, info.busy) }
        if let p = SessionFiles.lastPrompt(info) { return (p, dir, info.busy) }
        return (fallback, dir, info.busy)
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
        let fmt = "#{pane_current_command}\t#{pane_title}\t#{pane_current_path}\t#{pane_pid}\t#{pane_active}#{window_active}"
        guard let data = run(tmux, server + ["list-panes", "-a", "-F", fmt], timeout: 1.0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var active: WindowDesc?
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 5 else { continue }
            if isClaude(command: f[0], title: f[1]) {
                let s = describe(pid: Int(f[3]), terminalTitle: f[1], cwd: f[2])
                return WindowDesc(title: s.title, cwd: s.cwd, busy: s.busy, claude: true)
            }
            if active == nil || f[4] == "11" {
                active = WindowDesc(title: paneTitle(title: f[1], command: f[0]), cwd: f[2], busy: false, claude: false)
            }
        }
        return active
    }

    /// tmux's default pane title is the host name; show the command then.
    static func paneTitle(title: String, command: String) -> String {
        let host = ProcessInfo.processInfo.hostName
        let short = host.split(separator: ".").first.map(String.init) ?? host
        if title.isEmpty || title == host || title == short || title.hasSuffix(".local") { return command }
        return title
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
