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
    /// Spinner in the title. Claude keeps ✳ during tool runs, so this is
    /// only a hint (not shown).
    let busy: Bool

    var folder: String { cwd.isEmpty ? "claude" : (cwd as NSString).lastPathComponent }
}

/// Finds running Claude sessions by asking every kitty instance (remote
/// control socket) what runs in its windows. A window running a tmux client
/// is looked up on that tmux server: Claude sets the pane title to its
/// session title, prefixed with ✳ when idle or a spinner while working.
enum ClaudeScanner {
    static let defaultSockets = ["/tmp/mykitty*", "/tmp/kitty*"]

    /// Blocking; call off the main thread.
    static func scan(socketGlobs: [String]) -> [ClaudeSession] {
        guard let kitty = kittyPath() else { return [] }
        let sockets = socketGlobs.flatMap(expandGlob).filter(isSocket)
        var out: [[ClaudeSession]] = Array(repeating: [], count: sockets.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sockets.count) { i in
            let found = scanKitty(kitty: kitty, socket: sockets[i])
            lock.lock()
            out[i] = found
            lock.unlock()
        }
        return out.flatMap { $0 }
    }

    private static func scanKitty(kitty: String, socket: String) -> [ClaudeSession] {
        guard let data = run(kitty, ["@", "--to", "unix:" + socket, "ls"], timeout: 1.5),
              let osWindows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var found: [ClaudeSession] = []
        for os in osWindows {
            guard let pwid = os["platform_window_id"] as? Int else { continue }
            for tab in os["tabs"] as? [[String: Any]] ?? [] {
                for win in tab["windows"] as? [[String: Any]] ?? [] {
                    guard let kid = win["id"] as? Int else { continue }
                    let procs = win["foreground_processes"] as? [[String: Any]] ?? []
                    let kittyTitle = win["title"] as? String ?? ""
                    if let s = session(procs: procs, kittyTitle: kittyTitle) {
                        found.append(ClaudeSession(windowID: CGWindowID(pwid), kittySocket: socket, kittyWindowID: kid,
                                                   title: s.title, cwd: s.cwd, busy: s.busy))
                    }
                }
            }
        }
        return found
    }

    private static func session(procs: [[String: Any]], kittyTitle: String) -> (title: String, cwd: String, busy: Bool)? {
        for p in procs {
            let cmd = p["cmdline"] as? [String] ?? []
            let cwd = p["cwd"] as? String ?? ""
            guard let exe = cmd.first.map({ ($0 as NSString).lastPathComponent }) else { continue }
            if exe == "claude" {
                let (title, busy) = cleanTitle(kittyTitle)
                return (title, cwd, busy)
            }
            if exe == "tmux", let pane = claudePane(tmuxArgs: cmd) {
                return pane
            }
        }
        return nil
    }

    /// The first Claude pane on the tmux server the client talks to.
    private static func claudePane(tmuxArgs: [String]) -> (title: String, cwd: String, busy: Bool)? {
        guard let tmux = tmuxPath() else { return nil }
        var server: [String] = []
        for (i, a) in tmuxArgs.enumerated() where (a == "-L" || a == "-S") && i + 1 < tmuxArgs.count {
            server = [a, tmuxArgs[i + 1]]
            break
        }
        let fmt = "#{pane_current_command}\t#{pane_title}\t#{pane_current_path}"
        guard let data = run(tmux, server + ["list-panes", "-a", "-F", fmt], timeout: 1.0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3 else { continue }
            if isClaude(command: f[0], title: f[1]) {
                let (title, busy) = cleanTitle(f[1])
                return (title, f[2], busy)
            }
        }
        return nil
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
        firstExecutable(["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"])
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
