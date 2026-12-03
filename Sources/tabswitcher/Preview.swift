import AppKit
import ScreenCaptureKit

/// Thumbnails of the selected window via ScreenCaptureKit. Main thread API.
/// Needs Screen Recording permission; without it the preview stays empty.
final class PreviewProvider {
    private var content: SCShareableContent?
    private var waiting: [(SCShareableContent?) -> Void] = []
    private var fetching = false
    private var cache: [CGWindowID: NSImage] = [:]
    private var generation = 0
    private var debounce: DispatchWorkItem?

    func begin() {
        cache = [:]
        content = nil
        shareable { _ in }  // warm up while the user is still choosing
    }

    func end() {
        generation += 1
        debounce?.cancel()
        cache = [:]
        content = nil
    }

    func request(_ id: CGWindowID?, done: @escaping (NSImage?) -> Void) {
        generation += 1
        let gen = generation
        debounce?.cancel()
        guard let id else { done(nil); return }
        if let img = cache[id] { done(img); return }
        // Keep showing the previous thumbnail until this one arrives (less flicker).
        let work = DispatchWorkItem { [weak self] in
            self?.capture(id) { img in
                guard let self else { return }
                if let img { self.cache[id] = img }
                if gen == self.generation { done(img) }
            }
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func shareable(_ cb: @escaping (SCShareableContent?) -> Void) {
        if let content { cb(content); return }
        waiting.append(cb)
        if fetching { return }
        fetching = true
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, err in
            DispatchQueue.main.async {
                if let err { NSLog("tabswitcher: preview unavailable: \(err.localizedDescription)") }
                self.content = content
                self.fetching = false
                let w = self.waiting
                self.waiting = []
                w.forEach { $0(content) }
            }
        }
    }

    private func capture(_ id: CGWindowID, _ done: @escaping (NSImage?) -> Void) {
        shareable { content in
            guard let win = content?.windows.first(where: { $0.windowID == id }) else { done(nil); return }
            let filter = SCContentFilter(desktopIndependentWindow: win)
            let cfg = SCStreamConfiguration()
            // Up to 2400pt at 2x so a large preview stays sharp.
            let scale = min(1, 2400 / max(win.frame.width, win.frame.height, 1))
            cfg.width = max(1, Int(win.frame.width * scale * 2))
            cfg.height = max(1, Int(win.frame.height * scale * 2))
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { cg, _ in
                let img = cg.map { NSImage(cgImage: $0, size: NSSize(width: $0.width / 2, height: $0.height / 2)) }
                DispatchQueue.main.async { done(img) }
            }
        }
    }
}
