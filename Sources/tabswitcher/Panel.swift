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
    private let previewPanel = PreviewPanel()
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

    }

    func present(maxRows: Int, preview: Bool, previewWidth: Int, previewOpacity: Double, listOpacity: Double) {
        window.alphaValue = listOpacity
        self.maxRows = maxRows
        self.showPreview = preview
        self.previewWidth = CGFloat(previewWidth)
        previewPanel.opacity = previewOpacity
        top = 0
        previewPanel.clear()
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
        if !on { previewPanel.clear() }
    }

    func dismiss() {
        window.orderOut(nil)
        previewPanel.clear()
    }

    func setPreview(_ image: NSImage?) {
        guard showPreview, window.isVisible, let image else { previewPanel.clear(); return }
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        previewPanel.show(image, beside: window.frame, in: sf, maxWidth: previewWidth)
    }

    func update(items: [WinItem], selected: Int, searchMode: Bool, pinned: Bool, query: String) {
        let showHeader = searchMode || pinned
        let visible = min(items.count, maxRows)
        if selected < top { top = selected }
        if selected >= top + visible { top = selected - visible + 1 }
        top = max(0, min(top, items.count - visible))

        let hdr = showHeader ? headerH : 0
        let listH = CGFloat(max(visible, 1)) * rowH
        let width = listW + pad * 2
        let height = hdr + listH + pad * 2

        // Layout top-down (AppKit y is bottom-up).
        var y = height - pad
        header.isHidden = !showHeader
        if showHeader {
            header.stringValue = searchMode ? "🔍 " + query + "▏"
                : "📌 Pinned · n/p move · return switch · esc cancel"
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

        // Always dead center of the screen; the preview panel moves around it.
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: (sf.midX - width / 2).rounded(), y: (sf.midY - height / 2).rounded(),
                           width: width, height: height)
        window.setFrame(frame, display: true)
        if !window.isVisible { window.orderFrontRegardless() }
        if showPreview { previewPanel.reposition(beside: frame, in: sf, maxWidth: previewWidth) }
    }
}

/// Separate floating panel for the window thumbnail: no background, sized to the
/// captured window's aspect ratio, limited only by the screen.
private final class PreviewPanel {
    var opacity: Double = 1.0
    private let window: NSPanel
    private let imageView = NSImageView()
    private var image: NSImage?
    private let gap: CGFloat = 16
    private let margin: CGFloat = 24

    init() {
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .popUpMenu
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 10
        imageView.layer?.masksToBounds = true
        window.contentView = imageView
    }

    func clear() {
        image = nil
        imageView.image = nil
        window.orderOut(nil)
    }

    func show(_ img: NSImage, beside main: NSRect, in sf: NSRect, maxWidth: CGFloat) {
        image = img
        imageView.image = img
        window.alphaValue = opacity
        reposition(beside: main, in: sf, maxWidth: maxWidth)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    /// Right of the list if it fits best, otherwise left; vertically centered on the list.
    func reposition(beside main: NSRect, in sf: NSRect, maxWidth: CGFloat) {
        guard let img = image, img.size.width > 0, img.size.height > 0 else { return }
        let rightSpace = sf.maxX - main.maxX - gap - margin
        let leftSpace = main.minX - sf.minX - gap - margin
        let onRight = rightSpace >= min(maxWidth, leftSpace)
        let boxW = max(120, min(maxWidth, onRight ? rightSpace : leftSpace))
        let boxH = sf.height - margin * 2
        let scale = min(boxW / img.size.width, boxH / img.size.height)
        let w = (img.size.width * scale).rounded(), h = (img.size.height * scale).rounded()
        let x = onRight ? main.maxX + gap : main.minX - gap - w
        var y = main.midY - h / 2
        y = min(max(y, sf.minY + margin), sf.maxY - margin - h)
        window.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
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
