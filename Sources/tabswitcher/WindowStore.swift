import AppKit
import ApplicationServices

struct WinItem {
    let id: CGWindowID
    let pid: pid_t
    let ax: AXUIElement
    var title: String
    var appName: String
    var bundleID: String?
    var icon: NSImage?
    var minimized: Bool
    var hidden: Bool
    /// Extra step after focusing the OS window (e.g. pick the kitty tab).
    var onFocus: (() -> Void)? = nil
    /// Second line under the title (kitty: the active tab's folder). Searched too.
    var subtitle: String? = nil

    var displayTitle: String { title.isEmpty ? appName : title }
    var isKitty: Bool { bundleID == "net.kovidgoyal.kitty" }
}

/// Keeps the window list and most-recently-used order. Public API is main-thread
/// only; Accessibility scans run on `scanQueue` so a hung app never blocks the UI.
final class WindowStore {
    private(set) var items: [CGWindowID: WinItem] = [:]
    private var mru: [CGWindowID] = []
    /// CG window ids that are not real windows (brute force found nothing). Per pid.
    private var unresolvable: [pid_t: Set<CGWindowID>] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private let scanQueue = DispatchQueue(label: "tabswitcher.scan", qos: .userInitiated)
    private var scanning = false
    private var rescanPending = false
    private var pendingCompletions: [() -> Void] = []
    private var refreshDebounce: DispatchWorkItem?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// Just closed / quit; a scan already in flight must not bring them back.
    private var closedIDs: [CGWindowID: Date] = [:]
    private var quitPIDs: [pid_t: Date] = [:]

    func start() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.appActivated(app.processIdentifier)
        }
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // Give the app a moment to create its windows.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self?.observe(app)
                self?.scheduleRefresh()
            }
        }
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.appTerminated(app.processIdentifier)
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            observe(app)
        }
        refresh()
    }

    /// Windows in MRU order, filtered by config.
    func ordered(_ cfg: Config) -> [WinItem] {
        var out: [WinItem] = []
        var seen = Set<CGWindowID>()
        for id in mru {
            guard let w = items[id], seen.insert(id).inserted else { continue }
            out.append(w)
        }
        // Anything not yet in MRU (shouldn't happen after refresh, but be safe).
        for (id, w) in items where !seen.contains(id) { out.append(w) }
        return out.filter { w in
            if w.minimized && !cfg.showMinimized { return false }
            if w.hidden && !cfg.showHidden { return false }
            return !cfg.isIgnored(app: w.appName, bundleID: w.bundleID, title: w.title)
        }
    }

    /// Every window in MRU order, without config filtering.
    func orderedAll() -> [WinItem] {
        var out: [WinItem] = []
        var seen = Set<CGWindowID>()
        for id in mru {
            guard let w = items[id], seen.insert(id).inserted else { continue }
            out.append(w)
        }
        for (id, w) in items where !seen.contains(id) { out.append(w) }
        return out
    }

    func moveToFront(_ id: CGWindowID) {
        if let i = mru.firstIndex(of: id) { mru.remove(at: i) }
        mru.insert(id, at: 0)
    }

    // MARK: Focus

    func focus(_ w: WinItem) {
        moveToFront(w.id)
        let ax = w.ax, wid = w.id, pid = w.pid
        let app = NSRunningApplication(processIdentifier: pid)
        if app?.isHidden == true { app?.unhide() }
        scanQueue.async {
            if w.minimized {
                AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            var psn = ProcessSerialNumber()
            if getProcessForPID(pid, &psn) == noErr {
                _ = _SLPSSetFrontProcessWithOptions(&psn, wid, kCPSUserGenerated)
                makeKeyWindow(&psn, wid)
            } else {
                DispatchQueue.main.async { app?.activate() }
            }
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }
    }

    /// Presses the window's close button. If the app asks to save, the window
    /// stays and the next scan brings it back.
    func close(_ w: WinItem) {
        closedIDs[w.id] = Date()
        forget { $0.id == w.id }
        let ax = w.ax
        scanQueue.async {
            if let button: AXUIElement = axCopy(ax, kAXCloseButtonAttribute) {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
        }
        scheduleRefresh(after: 0.5)
    }

    func minimize(_ w: WinItem) {
        if var it = items[w.id] { it.minimized = true; items[w.id] = it }
        let ax = w.ax
        scanQueue.async {
            AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        }
        scheduleRefresh(after: 0.5)
    }

    func quit(pid: pid_t) {
        quitPIDs[pid] = Date()
        forget { $0.pid == pid }
        NSRunningApplication(processIdentifier: pid)?.terminate()
    }

    private func forget(_ gone: (WinItem) -> Bool) {
        let ids = items.values.filter(gone).map(\.id)
        ids.forEach { items[$0] = nil }
        mru.removeAll { ids.contains($0) }
    }

    // MARK: Refresh

    func scheduleRefresh(after delay: TimeInterval = 0.3) {
        refreshDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Rescans all windows in the background, then calls `completion` on main.
    func refresh(_ completion: (() -> Void)? = nil) {
        if let c = completion { pendingCompletions.append(c) }
        if scanning { rescanPending = true; return }
        scanning = true
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ownPID
        }
        let appInfo = apps.map { AppInfo(pid: $0.processIdentifier, name: $0.localizedName ?? "?",
                                         bundleID: $0.bundleIdentifier, icon: $0.icon, hidden: $0.isHidden) }
        let known = items
        let unres = unresolvable
        scanQueue.async { [weak self] in
            let result = scanWindows(appInfo, known: known, unresolvable: unres)
            DispatchQueue.main.async { self?.applyScan(result) }
        }
    }

    private func applyScan(_ r: ScanResult) {
        let cutoff = Date().addingTimeInterval(-2)
        closedIDs = closedIDs.filter { $0.value > cutoff }
        quitPIDs = quitPIDs.filter { $0.value > cutoff }
        items = r.items.filter { closedIDs[$0.key] == nil && quitPIDs[$0.value.pid] == nil }
        unresolvable = r.unresolvable
        // Seed MRU: keep existing order, then front-to-back z-order of new windows.
        mru.removeAll { items[$0] == nil }
        let inMRU = Set(mru)
        let fresh = r.zOrder.filter { !inMRU.contains($0) && items[$0] != nil }
        let rest = items.keys.filter { !inMRU.contains($0) && !fresh.contains($0) }.sorted()
        if mru.isEmpty {
            mru = fresh + rest
        } else {
            // New windows that appeared since last scan are probably the newest.
            mru = fresh + mru + rest
        }
        scanning = false
        let cbs = pendingCompletions
        pendingCompletions = []
        cbs.forEach { $0() }
        if rescanPending {
            rescanPending = false
            refresh()
        }
    }

    // MARK: App / window events

    private func appActivated(_ pid: pid_t) {
        guard pid != ownPID else { return }
        scanQueue.async { [weak self] in
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            guard let win: AXUIElement = axCopy(axApp, kAXFocusedWindowAttribute) else { return }
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(win, &wid) == .success, wid != 0 else { return }
            DispatchQueue.main.async { self?.windowFocused(wid) }
        }
    }

    fileprivate func windowFocused(_ wid: CGWindowID) {
        moveToFront(wid)
        if items[wid] == nil { scheduleRefresh(after: 0.1) }
    }

    private func appTerminated(_ pid: pid_t) {
        if let obs = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        unresolvable[pid] = nil
        let gone = items.values.filter { $0.pid == pid }.map(\.id)
        gone.forEach { items[$0] = nil }
        mru.removeAll { gone.contains($0) }
    }

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard pid != ownPID, observers[pid] == nil else { return }
        var obs: AXObserver?
        guard AXObserverCreate(pid, axCallback, &obs) == .success, let obs else { return }
        let axApp = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                  kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                  kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                  kAXApplicationHiddenNotification, kAXApplicationShownNotification] {
            AXObserverAddNotification(obs, axApp, n as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
    }

    fileprivate func handleAX(_ element: AXUIElement, _ notification: String) {
        switch notification {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            scanQueue.async { [weak self] in
                var wid: CGWindowID = 0
                guard _AXUIElementGetWindow(element, &wid) == .success, wid != 0 else { return }
                DispatchQueue.main.async { self?.windowFocused(wid) }
            }
        default:
            scheduleRefresh()
        }
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let store = Unmanaged<WindowStore>.fromOpaque(refcon).takeUnretainedValue()
    store.handleAX(element, notification as String)
}

// MARK: - Background scan (no shared state)

struct AppInfo {
    let pid: pid_t
    let name: String
    let bundleID: String?
    let icon: NSImage?
    let hidden: Bool
}

struct ScanResult {
    var items: [CGWindowID: WinItem] = [:]
    var unresolvable: [pid_t: Set<CGWindowID>] = [:]
    var zOrder: [CGWindowID] = []
}

func axCopy<T>(_ el: AXUIElement, _ attr: String) -> T? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
    return v as? T
}

private let validSubroles: Set<String> = [kAXStandardWindowSubrole, kAXDialogSubrole]

private func scanWindows(_ apps: [AppInfo], known: [CGWindowID: WinItem],
                         unresolvable: [pid_t: Set<CGWindowID>]) -> ScanResult {
    var result = ScanResult()

    // All normal-layer windows on every Space, per pid.
    var cgByPID: [pid_t: Set<CGWindowID>] = [:]
    if let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            if let b = info[kCGWindowBounds as String] as? [String: CGFloat],
               (b["Width"] ?? 0) < 40 || (b["Height"] ?? 0) < 40 { continue }
            if !isUserWindowByTags(wid) { continue }
            cgByPID[pid, default: []].insert(wid)
        }
    }
    if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
        result.zOrder = list.compactMap { info in
            (info[kCGWindowLayer as String] as? Int) == 0 ? info[kCGWindowNumber as String] as? CGWindowID : nil
        }
    }

    let debug = ProcessInfo.processInfo.environment["TABSWITCHER_DEBUG"] != nil
    let lock = NSLock()
    // Apps are independent; scan them in parallel so one slow app doesn't add up.
    DispatchQueue.concurrentPerform(iterations: apps.count) { idx in
        let app = apps[idx]
        let tApp = Date()
        defer {
            if debug {
                let ms = Int(Date().timeIntervalSince(tApp) * 1000)
                if ms > 20 { NSLog("scan \(app.name): \(ms) ms, cg=\(cgByPID[app.pid]?.count ?? 0)") }
            }
        }
        let axApp = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)
        var found: [CGWindowID: AXUIElement] = [:]

        if let wins: [AXUIElement] = axCopy(axApp, kAXWindowsAttribute) {
            for w in wins {
                var wid: CGWindowID = 0
                if _AXUIElementGetWindow(w, &wid) == .success, wid != 0, isUserWindowByTags(wid) {
                    found[wid] = w
                }
            }
        }
        // Reuse elements found earlier (e.g. by brute force) for windows still alive.
        let cgIDs = cgByPID[app.pid] ?? []
        for (wid, item) in known where item.pid == app.pid && found[wid] == nil && cgIDs.contains(wid) {
            found[wid] = item.ax
        }

        // Windows on other Spaces: brute-force AX element ids.
        let skip = (unresolvable[app.pid] ?? []).intersection(cgIDs)
        let missing = cgIDs.subtracting(found.keys).subtracting(skip)
        var stillMissing = missing
        var completed = true
        if !missing.isEmpty {
            completed = bruteForceWindows(pid: app.pid, want: missing) { wid, el in
                found[wid] = el
                stillMissing.remove(wid)
            }
        }
        // Only remember misses from a full pass; a timed-out pass retries next scan.
        let unres = completed ? skip.union(stillMissing) : skip
        let read = found.compactMap { wid, el in readWindow(el, wid: wid, app: app) }

        lock.lock()
        if !unres.isEmpty { result.unresolvable[app.pid] = unres }
        for item in read { result.items[item.id] = item }
        lock.unlock()
    }
    return result
}

private func readWindow(_ el: AXUIElement, wid: CGWindowID, app: AppInfo) -> WinItem? {
    let attrs = [kAXSubroleAttribute, kAXTitleAttribute, kAXMinimizedAttribute] as CFArray
    var values: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(el, attrs, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
          let v = values as? [Any], v.count == 3 else { return nil }
    guard let subrole = v[0] as? String, validSubroles.contains(subrole) else { return nil }
    return WinItem(id: wid, pid: app.pid, ax: el,
                   title: (v[1] as? String) ?? "",
                   appName: app.name, bundleID: app.bundleID, icon: app.icon,
                   minimized: (v[2] as? Bool) ?? false, hidden: app.hidden)
}

/// Returns false if it gave up on the time cap before checking every id.
@discardableResult
private func bruteForceWindows(pid: pid_t, want: Set<CGWindowID>, _ found: (CGWindowID, AXUIElement) -> Void) -> Bool {
    var token = Data(count: 20)
    var p = pid
    var zero: Int32 = 0
    var magic: Int32 = 0x636f636f  // "coco"
    token.replaceSubrange(0..<4, with: Data(bytes: &p, count: 4))
    token.replaceSubrange(4..<8, with: Data(bytes: &zero, count: 4))
    token.replaceSubrange(8..<12, with: Data(bytes: &magic, count: 4))
    var remaining = want
    let deadline = Date().addingTimeInterval(0.5)
    for elementID: UInt64 in 0..<1000 {
        if remaining.isEmpty { return true }
        if Date() > deadline { return false }
        var eid = elementID
        token.replaceSubrange(12..<20, with: Data(bytes: &eid, count: 8))
        guard let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
        AXUIElementSetMessagingTimeout(el, 0.1)
        var wid: CGWindowID = 0
        guard _AXUIElementGetWindow(el, &wid) == .success, remaining.contains(wid) else { continue }
        guard let sub: String = axCopy(el, kAXSubroleAttribute), validSubroles.contains(sub) else { continue }
        remaining.remove(wid)
        found(wid, el)
    }
    return true
}
