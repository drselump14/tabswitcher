import AppKit

enum SwitcherMode { case windows, claude }

private let kittyBundleID = "net.kovidgoyal.kitty"

/// Switcher state machine. Main thread only.
final class Switcher {
    let store: WindowStore
    let configStore: ConfigStore
    let panel: SwitcherPanel
    let preview = PreviewProvider()

    private(set) var active = false
    private(set) var mode = SwitcherMode.windows
    /// Modifiers held to open this time; releasing them switches.
    private(set) var hold: Mods = .cmd
    /// Last scan, shown at once on the next open while a new scan runs.
    private var kitty = KittyScan()
    private var claudeScanning = false
    private(set) var searchMode = false
    /// cmd+p: stay open after cmd is released; keys then work without cmd.
    private(set) var pinned = false
    private var query = ""
    private var all: [WinItem] = []
    private var filtered: [WinItem] = []
    private var selected = 0
    /// Starts from config `preview`; cmd+shift+p flips it until the config file changes.
    private var previewOn = false
    private var seenConfigVersion = -1
    /// quit_app pressed once: the app (pid) waiting for a second press.
    private(set) var pendingQuit: pid_t?

    init(store: WindowStore, configStore: ConfigStore) {
        self.store = store
        self.configStore = configStore
        self.panel = SwitcherPanel()
        panel.onClick = { [weak self] i in
            self?.selected = i
            self?.commit()
        }
        panel.onHover = { [weak self] i in self?.select(i) }
        panel.onScroll = { [weak self] d in self?.move(d) }
    }

    // MARK: Actions

    func open(reverse: Bool = false, mode: SwitcherMode = .windows, hold: Mods = .cmd) {
        self.mode = mode
        self.hold = hold
        configStore.reloadIfChanged()
        if configStore.version != seenConfigVersion {
            seenConfigVersion = configStore.version
            previewOn = configStore.config.preview
        }
        let cfg = configStore.config
        all = items()
        active = true
        searchMode = false
        pinned = false
        pendingQuit = nil
        query = ""
        filtered = all
        selected = filtered.count > 1 ? (reverse ? filtered.count - 1 : 1) : 0
        if mode == .claude || all.contains(where: { $0.bundleID == kittyBundleID }) { scanKitty() }
        panel.present(maxRows: cfg.maxRows, preview: previewOn, previewWidth: cfg.previewWidth,
                      previewOpacity: cfg.previewOpacity, listOpacity: cfg.listOpacity,
                      accent: cfg.accentColor, background: cfg.backgroundColor)
        if previewOn || CGPreflightScreenCaptureAccess() { preview.warm() }
        render(immediatePreview: true)

        // Refresh titles / new windows behind the scenes; keep the selection.
        store.refresh { [weak self] in
            guard let self, self.active else { return }
            self.reload()
        }
    }

    private func reload() {
        let keep = filtered.indices.contains(selected) ? filtered[selected].id : nil
        all = items()
        applyFilter(keepSelection: keep)
    }

    private func items() -> [WinItem] {
        mode == .claude ? claudeItems() : labeled(store.ordered(configStore.config))
    }

    /// kitty windows titled by what runs in their active tab (Claude/agy
    /// session title, tmux pane, program, or custom user_vars), folder on the right.
    private func labeled(_ list: [WinItem]) -> [WinItem] {
        let icons = configStore.config.icons
        return list.map { w in
            var w = w
            if let spec = w.bundleID.flatMap({ icons[$0] }), let icon = BadgeIcon.loadCustomIcon(spec) {
                w.icon = icon
            }
            guard w.bundleID == kittyBundleID, let l = kitty.labels[w.id] else { return w }
            var item = w
            if !l.title.isEmpty { item.title = l.title }
            item.subtitle = l.detail ?? ClaudeScanner.prettyPath(l.cwd)
            if let custom = l.customSubtitle, !custom.isEmpty {
                item.appName = l.busy ? "\(custom) \u{00B7} working" : custom
            } else {
                // Folder is on the line under the title now.
                var right = l.tag.isEmpty ? w.appName : l.tag
                if l.busy { right += " \u{00B7} working" }
                item.appName = right
            }
            if let icon = BadgeIcon.resolve(customIcon: l.customIcon, tag: l.tag, badgeColor: l.badgeColor) {
                item.icon = icon
            }
            return item
        }
    }

    private func scanKitty() {
        guard !claudeScanning else { return }
        claudeScanning = true
        let globs = configStore.config.claudeKittySockets
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = ClaudeScanner.scan(socketGlobs: globs)
            DispatchQueue.main.async {
                guard let self else { return }
                self.claudeScanning = false
                let changed = found != self.kitty
                self.kitty = found
                if changed, self.active { self.reload() }
            }
        }
    }

    /// Claude/agy sessions as list rows, in window MRU order: session title,
    /// tag + folder (and "working") on the right, and custom badge icon.
    private func claudeItems() -> [WinItem] {
        var byWindow: [CGWindowID: [ClaudeSession]] = [:]
        for s in kitty.sessions { byWindow[s.windowID, default: []].append(s) }
        var out: [WinItem] = []
        for w in store.orderedAll() {
            for s in byWindow[w.id] ?? [] {
                var item = w
                item.title = s.title
                item.subtitle = ClaudeScanner.prettyPath(s.cwd)
                if let custom = s.customSubtitle, !custom.isEmpty {
                    item.appName = s.busy ? "\(custom) \u{00B7} working" : custom
                } else {
                    var right = s.tag.isEmpty ? "claude" : s.tag
                    if s.busy { right += " \u{00B7} working" }
                    item.appName = right
                }
                if let icon = BadgeIcon.resolve(customIcon: s.customIcon, tag: s.tag, badgeColor: s.badgeColor) {
                    item.icon = icon
                }
                item.onFocus = { ClaudeScanner.focusKittyWindow(s) }
                out.append(item)
            }
        }
        return out
    }

    func move(_ delta: Int) {
        guard active, !filtered.isEmpty else { return }
        selected = (selected + delta + filtered.count) % filtered.count
        render()
    }

    /// Mouse hover: select row i without switching.
    func select(_ i: Int) {
        guard active, filtered.indices.contains(i), i != selected else { return }
        selected = i
        render()
    }

    /// cmd+w: close the selected window; the switcher stays open.
    func closeSelected() {
        guard active, filtered.indices.contains(selected) else { return }
        let w = filtered[selected]
        store.close(w)
        drop { $0.id == w.id }
    }

    /// cmd+m: minimize the selected window; the switcher stays open.
    func minimizeSelected() {
        guard active, filtered.indices.contains(selected) else { return }
        let w = filtered[selected]
        store.minimize(w)
        if configStore.config.showMinimized {
            for i in all.indices where all[i].id == w.id { all[i].minimized = true }
            for i in filtered.indices where filtered[i].id == w.id { filtered[i].minimized = true }
            render()
        } else {
            drop { $0.id == w.id }
        }
    }

    /// cmd+q: asks first; pressed again on the same app, quits it. The
    /// switcher stays open.
    func quitSelectedApp() {
        guard active, filtered.indices.contains(selected) else { return }
        let w = filtered[selected]
        guard pendingQuit == w.pid else {
            pendingQuit = w.pid
            render()
            return
        }
        pendingQuit = nil
        store.quit(pid: w.pid)
        drop { $0.pid == w.pid }
    }

    /// Drops a pending quit confirmation; true if there was one.
    @discardableResult
    func cancelConfirm() -> Bool {
        guard pendingQuit != nil else { return false }
        pendingQuit = nil
        render()
        return true
    }

    private func drop(_ gone: (WinItem) -> Bool) {
        all.removeAll(where: gone)
        filtered.removeAll(where: gone)
        selected = min(selected, max(0, filtered.count - 1))
        render()
    }

    /// cmd+,: close the switcher and open config.yaml in its default app.
    func openConfig() {
        guard active else { return }
        close()
        NSWorkspace.shared.open(Config.path)
    }

    func togglePin() {
        guard active, !searchMode else { return }
        pinned.toggle()
        render()
    }

    func togglePreview() {
        guard active else { return }
        previewOn.toggle()
        panel.setPreviewEnabled(previewOn)
        if previewOn { preview.warm() } else { preview.pause() }
        render(immediatePreview: previewOn)
    }

    func enterSearch() {
        guard active else { return }
        searchMode = true
        query = ""
        applyFilter(keepSelection: nil)
    }

    func type(_ s: String) {
        guard active, searchMode else { return }
        query += s
        applyFilter(keepSelection: nil)
    }

    func backspace(word: Bool = false) {
        guard active, searchMode, !query.isEmpty else { return }
        if word {
            query = String(query.dropLast()).trimmingCharacters(in: .whitespaces)
            if let sp = query.lastIndex(of: " ") { query = String(query[...sp]) } else { query = "" }
        } else {
            query.removeLast()
        }
        applyFilter(keepSelection: nil)
    }

    func commit() {
        guard active else { return }
        let target = filtered.indices.contains(selected) ? filtered[selected] : nil
        close()
        if let target {
            store.focus(target)
            target.onFocus?()
        }
    }

    func cancel() {
        guard active else { return }
        close()
    }

    private func close() {
        active = false
        searchMode = false
        pinned = false
        pendingQuit = nil
        panel.dismiss()
        preview.end()
    }

    // MARK: Filtering / rendering

    private func applyFilter(keepSelection: CGWindowID?) {
        if searchMode && !query.isEmpty {
            let q = query.lowercased()
            filtered = all.enumerated()
                .compactMap { (i, w) -> (Int, Int, WinItem)? in
                    guard let s = fuzzyScore(q, "\(w.appName) \(w.title) \(w.subtitle ?? "")".lowercased()) else { return nil }
                    return (s, i, w)
                }
                .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                .map(\.2)
        } else {
            filtered = all
        }
        if let id = keepSelection, let i = filtered.firstIndex(where: { $0.id == id }) {
            selected = i
        } else if searchMode {
            selected = 0
        } else {
            selected = min(selected, max(0, filtered.count - 1))
        }
        render()
    }

    private func render(immediatePreview: Bool = false) {
        var confirm: String?
        if let pid = pendingQuit, let w = all.first(where: { $0.pid == pid }) {
            let key = configStore.config.keys.bindings[.quitApp]?.first?.description ?? "quit_app"
            confirm = "Quit \(w.appName)?  \(key) again"
        }
        let empty = mode == .claude ? (claudeScanning && kitty.sessions.isEmpty ? "Looking for Claude sessions…"
                                                                                : "No Claude sessions") : nil
        panel.update(items: filtered, selected: selected, searchMode: searchMode, pinned: pinned, query: query,
                     confirm: confirm, emptyText: empty,
                     hints: configStore.config.showHints ? configStore.config.keys.hints(previewOn: previewOn) : [])
        if previewOn {
            let item = filtered.indices.contains(selected) ? filtered[selected] : nil
            let metrics = panel.previewMetrics
            preview.request(item?.id, immediate: immediatePreview,
                            maxBox: metrics.maxBox,
                            previewSize: CGFloat(configStore.config.previewWidth),
                            backingScale: metrics.scale) { [weak self] image in
                self?.panel.setPreview(image)
            }
        }
    }
}

/// Subsequence match. Higher is better; nil means no match.
/// Rewards consecutive hits and hits at word starts.
func fuzzyScore(_ query: String, _ text: String) -> Int? {
    if query.isEmpty { return 0 }
    // Space-separated terms must each match (any order).
    let terms = query.split(separator: " ")
    if terms.count > 1 {
        var total = 0
        for t in terms {
            guard let s = fuzzyScore(String(t), text) else { return nil }
            total += s
        }
        return total
    }
    if text.contains(query) { return 1000 - text.count }
    let t = Array(text), q = Array(query)
    var ti = 0, score = 0, streak = 0
    for c in q {
        var hit = false
        while ti < t.count {
            let prev: Character? = ti > 0 ? t[ti - 1] : nil
            if t[ti] == c {
                streak += 1
                score += 2 * streak
                if prev == nil || prev == " " || prev == "-" || prev == "_" || prev == "." || prev == "/" { score += 8 }
                ti += 1
                hit = true
                break
            }
            streak = 0
            ti += 1
        }
        if !hit { return nil }
    }
    return score
}
