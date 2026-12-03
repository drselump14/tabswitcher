import AppKit

/// Switcher state machine. Main thread only.
final class Switcher {
    let store: WindowStore
    let configStore: ConfigStore
    let panel: SwitcherPanel
    let preview = PreviewProvider()

    private(set) var active = false
    private(set) var searchMode = false
    /// cmd+p: stay open after cmd is released; keys then work without cmd.
    private(set) var pinned = false
    private var query = ""
    private var all: [WinItem] = []
    private var filtered: [WinItem] = []
    private var selected = 0
    /// Starts from config `preview`; cmd+p flips it until the config file changes.
    private var previewOn = false
    private var seenConfigVersion = -1

    init(store: WindowStore, configStore: ConfigStore) {
        self.store = store
        self.configStore = configStore
        self.panel = SwitcherPanel()
        panel.onClick = { [weak self] i in
            self?.selected = i
            self?.commit()
        }
    }

    // MARK: Actions

    func open(reverse: Bool = false) {
        configStore.reloadIfChanged()
        if configStore.version != seenConfigVersion {
            seenConfigVersion = configStore.version
            previewOn = configStore.config.preview
        }
        let cfg = configStore.config
        all = store.ordered(cfg)
        active = true
        searchMode = false
        pinned = false
        query = ""
        filtered = all
        selected = filtered.count > 1 ? (reverse ? filtered.count - 1 : 1) : 0
        panel.present(maxRows: cfg.maxRows, preview: previewOn, previewWidth: cfg.previewWidth,
                      previewOpacity: cfg.previewOpacity, listOpacity: cfg.listOpacity,
                      accent: cfg.accentColor, background: cfg.backgroundColor)
        render()
        if previewOn { preview.begin() }

        // Refresh titles / new windows behind the scenes; keep the selection.
        store.refresh { [weak self] in
            guard let self, self.active else { return }
            let keep = self.filtered.indices.contains(self.selected) ? self.filtered[self.selected].id : nil
            self.all = self.store.ordered(self.configStore.config)
            self.applyFilter(keepSelection: keep)
        }
    }

    func move(_ delta: Int) {
        guard active, !filtered.isEmpty else { return }
        selected = (selected + delta + filtered.count) % filtered.count
        render()
    }

    /// cmd+w: close the selected window; the switcher stays open.
    func closeSelected() {
        guard active, filtered.indices.contains(selected) else { return }
        let w = filtered[selected]
        store.close(w)
        drop { $0.id == w.id }
    }

    /// cmd+q: quit the selected window's app; the switcher stays open.
    func quitSelectedApp() {
        guard active, filtered.indices.contains(selected) else { return }
        let w = filtered[selected]
        store.quit(pid: w.pid)
        drop { $0.pid == w.pid }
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
        if previewOn { preview.begin() } else { preview.end() }
        render()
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
        if let target { store.focus(target) }
    }

    func cancel() {
        guard active else { return }
        close()
    }

    private func close() {
        active = false
        searchMode = false
        pinned = false
        panel.dismiss()
        preview.end()
    }

    // MARK: Filtering / rendering

    private func applyFilter(keepSelection: CGWindowID?) {
        if searchMode && !query.isEmpty {
            let q = query.lowercased()
            filtered = all.enumerated()
                .compactMap { (i, w) -> (Int, Int, WinItem)? in
                    guard let s = fuzzyScore(q, "\(w.appName) \(w.title)".lowercased()) else { return nil }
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

    private func render() {
        panel.update(items: filtered, selected: selected, searchMode: searchMode, pinned: pinned, query: query)
        if previewOn {
            let item = filtered.indices.contains(selected) ? filtered[selected] : nil
            preview.request(item?.id) { [weak self] image in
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
