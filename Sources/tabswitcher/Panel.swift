import AppKit

private let rowH: CGFloat = 36
private let listW: CGFloat = 620
private let pad: CGFloat = 8
private let headerH: CGFloat = 34

/// Borderless, non-activating panel: showing it never steals focus from the
/// app you are switching away from.
final class SwitcherPanel {
    var onClick: ((Int) -> Void)?

    private let window: NSPanel
    private let effect = NSVisualEffectView()
    private let header = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "No windows")
    private let previewView = NSImageView()
    private var rows: [RowView] = []
    private var maxRows = 12
    private var showPreview = false
    private var previewWidth: CGFloat = 900
    private var top = 0
    private var screen: NSScreen?

    init() {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: listW, height: 200),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .popUpMenu
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.appearance = NSAppearance(named: .darkAqua)

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        window.contentView = effect

        header.font = .systemFont(ofSize: 15, weight: .medium)
        header.textColor = .labelColor
        header.lineBreakMode = .byTruncatingHead
        effect.addSubview(header)

        empty.font = .systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        effect.addSubview(empty)

        previewView.imageScaling = .scaleProportionallyUpOrDown
        previewView.wantsLayer = true
        previewView.layer?.cornerRadius = 6
        previewView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        effect.addSubview(previewView)
    }

    func present(maxRows: Int, preview: Bool, previewWidth: Int) {
        self.maxRows = maxRows
        self.showPreview = preview
        self.previewWidth = CGFloat(previewWidth)
        top = 0
        previewView.image = nil
        let mouse = NSEvent.mouseLocation
        screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        while rows.count < maxRows {
            let r = RowView()
            r.onClick = { [weak self, weak r] in
                guard let self, let r else { return }
                self.onClick?(r.index)
            }
            effect.addSubview(r)
            rows.append(r)
        }
    }

    func setPreviewEnabled(_ on: Bool) {
        showPreview = on
        if !on { previewView.image = nil }
    }

    func dismiss() {
        window.orderOut(nil)
        previewView.image = nil
    }

    func setPreview(_ image: NSImage?) {
        previewView.image = image
    }

    func update(items: [WinItem], selected: Int, searchMode: Bool, query: String) {
        let visible = min(items.count, maxRows)
        if selected < top { top = selected }
        if selected >= top + visible { top = selected - visible + 1 }
        top = max(0, min(top, items.count - visible))

        let hdr = searchMode ? headerH : 0
        let listH = CGFloat(max(visible, 1)) * rowH
        var innerH = hdr + listH
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Preview: requested width, but never wider than the screen allows; 16:10 box.
        let previewW = max(200, min(previewWidth, sf.width - listW - pad * 3 - 80))
        if showPreview { innerH = max(innerH, min(previewW * 0.625, sf.height - pad * 2 - 80)) }
        let width = listW + (showPreview ? previewW + pad : 0) + pad * 2
        let height = innerH + pad * 2

        // Layout top-down (AppKit y is bottom-up).
        var y = height - pad
        header.isHidden = !searchMode
        if searchMode {
            header.stringValue = "🔍 " + query + "▏"
            header.frame = NSRect(x: pad + 10, y: y - headerH + 6, width: listW - 20, height: 22)
            y -= headerH
        }
        empty.isHidden = !items.isEmpty
        empty.stringValue = searchMode ? "No matches" : "No windows"
        empty.frame = NSRect(x: pad + 12, y: y - rowH + 9, width: listW - 24, height: 18)

        for (slot, row) in rows.enumerated() {
            let i = top + slot
            guard slot < visible, i < items.count else { row.isHidden = true; continue }
            row.isHidden = false
            row.index = i
            row.frame = NSRect(x: pad, y: y - rowH, width: listW, height: rowH)
            row.set(items[i], selected: i == selected)
            y -= rowH
        }

        previewView.isHidden = !showPreview
        if showPreview {
            previewView.frame = NSRect(x: pad * 2 + listW, y: pad, width: previewW, height: innerH)
        }

        let origin = NSPoint(x: sf.midX - width / 2, y: sf.midY - height / 2 + sf.height * 0.1)
        window.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        if !window.isVisible { window.orderFrontRegardless() }
    }
}

private final class RowView: NSView {
    var index = 0
    var onClick: (() -> Void)?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let app = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 7
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 14)
        title.lineBreakMode = .byTruncatingTail
        app.font = .systemFont(ofSize: 12)
        app.textColor = .secondaryLabelColor
        app.alignment = .right
        app.lineBreakMode = .byTruncatingTail
        [icon, title, app].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = NSRect(x: 10, y: (h - 24) / 2, width: 24, height: 24)
        app.frame = NSRect(x: bounds.width - 170, y: (h - 16) / 2, width: 160, height: 16)
        title.frame = NSRect(x: 44, y: (h - 18) / 2, width: bounds.width - 44 - 180, height: 18)
    }

    func set(_ w: WinItem, selected: Bool) {
        icon.image = w.icon
        title.stringValue = w.displayTitle
        var a = w.appName
        if w.minimized { a += " · min" } else if w.hidden { a += " · hidden" }
        app.stringValue = a
        let dim = w.minimized || w.hidden
        title.textColor = dim ? .secondaryLabelColor : .labelColor
        layer?.backgroundColor = selected
            ? NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            : NSColor.clear.cgColor
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}
