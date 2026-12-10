import AppKit
import ScreenCaptureKit

/// Thumbnails of the selected window via ScreenCaptureKit. Main thread API.
/// Needs Screen Recording permission; without it the preview stays empty.
final class PreviewProvider {
    private var content: SCShareableContent?
    private var contentFresh = false
    private var waiting: [(SCShareableContent?) -> Void] = []
    private var fetching = false
    private var cache: [CGWindowID: NSImage] = [:]
    private var generation = 0
    private var debounce: DispatchWorkItem?

    /// Refreshes SCShareableContent in the background once per switcher open.
    func warm() {
        if !contentFresh { refreshShareable { _ in } }
    }

    /// Stops pending captures while keeping cached thumbnails and content for
    /// instant re-toggle within the same switcher session.
    func pause() {
        generation += 1
        debounce?.cancel()
    }

    /// Clears per-open thumbnail cache; retains last SCShareableContent as a
    /// fast fallback while the next open refreshes it in the background.
    func end() {
        generation += 1
        debounce?.cancel()
        cache = [:]
        contentFresh = false
    }

    func request(_ id: CGWindowID?, immediate: Bool = false,
                 maxBox: CGSize = CGSize(width: 1100, height: 900),
                 previewSize: CGFloat = 1100, backingScale: CGFloat = 2,
                 done: @escaping (NSImage?) -> Void) {
        generation += 1
        let gen = generation
        debounce?.cancel()
        guard let id else { done(nil); return }
        if let img = cache[id] { done(img); return }
        let run: () -> Void = { [weak self] in
            self?.capture(id, maxBox: maxBox, previewSize: previewSize, backingScale: backingScale) { img in
                guard let self else { return }
                if let img { self.cache[id] = img }
                if gen == self.generation { done(img) }
            }
        }
        if immediate {
            run()
            return
        }
        // Keep showing the previous thumbnail until this one arrives (less flicker).
        let work = DispatchWorkItem(block: run)
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func refreshShareable(_ cb: @escaping (SCShareableContent?) -> Void) {
        if contentFresh, let content { cb(content); return }
        waiting.append(cb)
        if fetching { return }
        fetching = true
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, err in
            DispatchQueue.main.async {
                if let err { NSLog("tabswitcher: preview unavailable: \(err.localizedDescription)") }
                if let content {
                    self.content = content
                    self.contentFresh = true
                }
                self.fetching = false
                let w = self.waiting
                self.waiting = []
                w.forEach { $0(self.content) }
            }
        }
    }

    private func capture(_ id: CGWindowID, maxBox: CGSize, previewSize: CGFloat,
                         backingScale: CGFloat, _ done: @escaping (NSImage?) -> Void) {
        // Use existing SCShareableContent immediately if it already knows this
        // window, avoiding a cold IPC wait while a background refresh runs.
        if let win = content?.windows.first(where: { $0.windowID == id }) {
            captureWindow(win, maxBox: maxBox, previewSize: previewSize, backingScale: backingScale, done)
            return
        }
        refreshShareable { content in
            guard let win = content?.windows.first(where: { $0.windowID == id }) else { done(nil); return }
            self.captureWindow(win, maxBox: maxBox, previewSize: previewSize, backingScale: backingScale, done)
        }
    }

    private func captureWindow(_ win: SCWindow, maxBox: CGSize, previewSize: CGFloat,
                               backingScale: CGFloat, _ done: @escaping (NSImage?) -> Void) {
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        // Match the displayed preview size at the screen's backing scale so we
        // stay Retina-sharp without capturing millions of unused pixels.
        let w = max(win.frame.width, 1), h = max(win.frame.height, 1)
        let area = previewSize * previewSize * 10 / 16
        let fit = (area / (w * h)).squareRoot()
        let scale = min(1, fit, maxBox.width / w, maxBox.height / h)
        cfg.width = max(1, Int((w * scale * backingScale).rounded()))
        cfg.height = max(1, Int((h * scale * backingScale).rounded()))
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { cg, err in
            if let err { NSLog("tabswitcher: preview capture failed: \(err.localizedDescription)") }
            let img = cg.map {
                NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) / backingScale,
                                                  height: CGFloat($0.height) / backingScale))
            }
            DispatchQueue.main.async { done(img) }
        }
    }
}
