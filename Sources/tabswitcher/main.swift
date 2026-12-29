import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    let configStore = ConfigStore()
    let store = WindowStore()
    var switcher: Switcher!
    var keyTap: KeyTap!
    var statusItem: NSStatusItem?
    var trustTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        switcher = Switcher(store: store, configStore: configStore)
        keyTap = KeyTap(switcher: switcher)
        setupMenu()

        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(opts) {
            startEngine()
        } else {
            NSLog("tabswitcher: waiting for Accessibility permission")
            trustTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() {
                    t.invalidate()
                    self?.startEngine()
                }
            }
        }
    }

    private func startEngine() {
        store.start()
        if !keyTap.start() {
            NSLog("tabswitcher: failed to create event tap")
            let a = NSAlert()
            a.messageText = "tabswitcher could not install its keyboard hook"
            a.informativeText = "Check System Settings → Privacy & Security → Accessibility, then relaunch."
            a.runModal()
            NSApp.terminate(nil)
        }
    }

    private func setupMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "tabswitcher")
        let menu = NSMenu()
        menu.addItem(withTitle: "Edit Config…", action: #selector(openConfig), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Refresh Windows", action: #selector(refresh), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit tabswitcher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func openConfig() { NSWorkspace.shared.open(Config.path) }
    @objc private func refresh() { store.refresh() }
}

// `tabswitcher --list`: print what the switcher would show, then exit.
if CommandLine.arguments.contains("--list") {
    guard AXIsProcessTrusted() else {
        print("no Accessibility permission for this process"); exit(1)
    }
    let cfg = ConfigStore().config
    let store = WindowStore()
    let t0 = Date()
    store.refresh {
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let shown = store.ordered(cfg)
        for w in shown {
            let flag = w.minimized ? " [min]" : (w.hidden ? " [hidden]" : "")
            print("\(w.id)\t\(w.appName)\t\(w.displayTitle)\(flag)")
        }
        print("-- \(shown.count) shown, \(store.items.count - shown.count) ignored, scan \(ms) ms")
        exit(0)
    }
    RunLoop.main.run()
}

// `tabswitcher --claude`: print the Claude sessions found, then exit.
if CommandLine.arguments.contains("--claude") {
    let cfg = ConfigStore().config
    let t0 = Date()
    let scan = ClaudeScanner.scan(socketGlobs: cfg.claudeKittySockets)
    let found = scan.sessions
    for (id, l) in scan.labels.sorted(by: { $0.key < $1.key }) {
        let tag = l.tag.isEmpty ? "" : "[\(l.tag)] "
        print("window \(id)\t\(tag)\(l.title)\t\(l.detail ?? l.folder)")
    }
    for s in found {
        let tag = s.tag.isEmpty ? "" : "[\(s.tag)] "
        print("\(s.windowID)\t\(s.busy ? "working" : "idle")\t\(tag)\(s.folder)\t\(s.title)\t(kitty \(s.kittySocket) #\(s.kittyWindowID))")
    }
    print("-- \(found.count) sessions, \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    exit(0)
}

// `tabswitcher --keys`: print the effective key bindings, then exit.
if CommandLine.arguments.contains("--keys") {
    print(ConfigStore().config.keys.describe())
    exit(0)
}

// `tabswitcher --demo [query]`: show the panel (no key hook) for a few seconds
// and print its window number, for screenshots while styling.
if let i = CommandLine.arguments.firstIndex(of: "--demo") {
    let query = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : nil
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let cs = ConfigStore()
    let store = WindowStore()
    let sw = Switcher(store: store, configStore: cs)
    store.refresh {
        sw.open()
        if let q = query {
            if q == "pin" { sw.togglePin() } else { sw.enterSearch(); sw.type(q) }
        }
        print(sw.panel.windowNumber)
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
    }
    app.run()
}

// Single instance.
let me = ProcessInfo.processInfo.processIdentifier
if let bid = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: bid).contains(where: { $0.processIdentifier != me }) {
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
