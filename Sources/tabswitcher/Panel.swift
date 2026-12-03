import AppKit

private let rowH: CGFloat = 40
private let listW: CGFloat = 640
private let pad: CGFloat = 10
private let headerH: CGFloat = 48
private let radius: CGFloat = 16

/// Default slate tint laid over the blur, so a dark wallpaper reads as frosted
/// glass instead of flat black.
private let tintBase = NSColor(srgbRed: 0.14, green: 0.15, blue: 0.20, alpha: 1)

/// Borderless, non-activating panel: showing it never steals focus from the
/// app you are switching away from.
final class SwitcherPanel {
    var onClick: ((Int) -> Void)?

    private let window: NSPanel
    private let container = NSView()
    private let effect = NSVisualEffectView()
    private let tint = NSView()
    private let header = HeaderView()
    private let empty = NSTextField(labelWithString: "No windows")
    private let previewPanel = PreviewPanel()
    private var rows: [RowView] = []
    private var maxRows = 12
    private var showPreview = false
    private var previewWidth: CGFloat = 900
    private var accent: NSColor = .controlAccentColor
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
        window.appearance = NSAppearance(named: .vibrantDark)

        container.wantsLayer = true
        container.layer?.cornerRadius = radius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        window.contentView = container

        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        container.addSubview(effect)

        tint.wantsLayer = true
        tint.autoresizingMask = [.width, .height]
        container.addSubview(tint)

        container.addSubview(header)

        empty.font = .systemFont(ofSize: 13)
        empty.textColor = NSColor.white.withAlphaComponent(0.45)
        empty.alignment = .center
        container.addSubview(empty)
    }

    func present(maxRows: Int, preview: Bool, previewWidth: Int, previewOpacity: Double,
                 listOpacity: Double, accent: NSColor?, background: NSColor?) {
        // Opacity only thins the tint; text and icons stay fully crisp.
        tint.layer?.backgroundColor = (background ?? tintBase).withAlphaComponent(0.75 * listOpacity).cgColor
        self.accent = accent ?? .controlAccentColor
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
            container.addSubview(r)
            rows.append(r)
        }
    }

    var windowNumber: Int { window.windowNumber }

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
            header.frame = NSRect(x: pad, y: y - headerH + 10, width: listW, height: headerH - 10)
            header.show(search: searchMode, query: query, accent: accent)
            y -= headerH
        }
        empty.isHidden = !items.isEmpty
        empty.stringValue = searchMode ? "No matches" : "No windows"
        empty.frame = NSRect(x: pad, y: y - rowH + 11, width: listW, height: 18)

        let q = searchMode ? query : ""
        for (slot, row) in rows.enumerated() {
            let i = top + slot
            guard slot < visible, i < items.count else { row.isHidden = true; continue }
            row.isHidden = false
            row.index = i
            row.frame = NSRect(x: pad, y: y - rowH, width: listW, height: rowH)
            row.set(items[i], selected: i == selected, query: q, accent: accent)
            y -= rowH
        }

        // Always dead center of the screen; the preview panel moves around it.
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: (sf.midX - width / 2).rounded(), y: (sf.midY - height / 2).rounded(),
                           width: width, height: height)
        window.setFrame(frame, display: true)
        effect.frame = container.bounds
        tint.frame = container.bounds
        if !window.isVisible { window.orderFrontRegardless() }
        if showPreview { previewPanel.reposition(beside: frame, in: sf, maxWidth: previewWidth) }
    }
}

/// Search field look-alike (search mode) or pinned banner.
private final class HeaderView: NSView {
    private let icon = NSImageView()
    private let text = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        text.font = .systemFont(ofSize: 16, weight: .regular)
        text.lineBreakMode = .byTruncatingHead
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = NSColor.white.withAlphaComponent(0.4)
        hint.alignment = .right
        [icon, text, hint].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(search: Bool, query: String, accent: NSColor) {
        let h = bounds.height
        icon.frame = NSRect(x: 12, y: (h - 18) / 2, width: 18, height: 18)
        hint.frame = NSRect(x: bounds.width - 280, y: (h - 16) / 2, width: 266, height: 16)
        text.frame = NSRect(x: 38, y: (h - 21) / 2, width: bounds.width - 38 - 290, height: 21)
        if search {
            icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            icon.contentTintColor = NSColor.white.withAlphaComponent(0.55)
            let s = NSMutableAttributedString()
            if query.isEmpty {
                s.append(NSAttributedString(string: "Search windows",
                    attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.35)]))
            } else {
                s.append(NSAttributedString(string: query, attributes: [.foregroundColor: NSColor.white]))
            }
            s.append(NSAttributedString(string: "\u{258F}", attributes: [.foregroundColor: accent]))
            text.attributedStringValue = s
            hint.stringValue = "return switch \u{00B7} esc cancel"
        } else {
            icon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
            icon.contentTintColor = accent
            text.attributedStringValue = NSAttributedString(string: "Pinned",
                attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 15, weight: .semibold)])
            hint.stringValue = "j/k move \u{00B7} return switch \u{00B7} esc cancel"
        }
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
    private let highlight = CAGradientLayer()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let app = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        highlight.cornerRadius = 10
        highlight.cornerCurve = .continuous
        highlight.isHidden = true
        layer?.addSublayer(highlight)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.lineBreakMode = .byTruncatingTail
        app.font = .systemFont(ofSize: 12)
        app.alignment = .right
        app.lineBreakMode = .byTruncatingTail
        [icon, title, app].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.frame = bounds.insetBy(dx: 0, dy: 2)
        CATransaction.commit()
        icon.frame = NSRect(x: 12, y: (h - 26) / 2, width: 26, height: 26)
        app.frame = NSRect(x: bounds.width - 182, y: (h - 16) / 2, width: 168, height: 16)
        title.frame = NSRect(x: 50, y: (h - 19) / 2, width: bounds.width - 50 - 192, height: 19)
    }

    func set(_ w: WinItem, selected: Bool, query: String, accent: NSColor) {
        icon.image = w.icon
        icon.alphaValue = w.hidden || w.minimized ? 0.55 : 1

        var a = w.appName
        if w.minimized { a += " \u{00B7} min" } else if w.hidden { a += " \u{00B7} hidden" }
        app.stringValue = a
        app.textColor = NSColor.white.withAlphaComponent(selected ? 0.8 : 0.42)

        let dim = (w.minimized || w.hidden) && !selected
        let base = NSColor.white.withAlphaComponent(dim ? 0.5 : (selected ? 1 : 0.9))
        let font = NSFont.systemFont(ofSize: 14, weight: selected ? .semibold : .regular)
        let s = NSMutableAttributedString(string: w.displayTitle, attributes: [.foregroundColor: base, .font: font])
        // Matched search letters: accent-tinted (or bright + underlined on the accent row).
        let mark = selected ? NSColor.white : (accent.blended(withFraction: 0.35, of: .white) ?? accent)
        for r in matchRanges(query, w.displayTitle) {
            s.addAttributes([.foregroundColor: mark, .font: NSFont.systemFont(ofSize: 14, weight: .bold)], range: r)
            if selected { s.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
        }
        title.attributedStringValue = s

        highlight.isHidden = !selected
        if selected {
            let top = accent.blended(withFraction: 0.18, of: .white) ?? accent
            highlight.colors = [top.withAlphaComponent(0.92).cgColor, accent.withAlphaComponent(0.85).cgColor]
            highlight.startPoint = CGPoint(x: 0.5, y: 1)
            highlight.endPoint = CGPoint(x: 0.5, y: 0)
            highlight.borderWidth = 1
            highlight.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        }
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// UTF-16 ranges in `title` to highlight for a search query: each term as a
/// substring if present, otherwise its letters in order (like the fuzzy match).
func matchRanges(_ query: String, _ title: String) -> [NSRange] {
    let lower = title.lowercased()
    guard !query.isEmpty, lower.utf16.count == title.utf16.count else { return [] }
    let t = Array(lower.utf16)
    var out: [NSRange] = []
    for term in query.lowercased().split(separator: " ") {
        let q = Array(term.utf16)
        let r = (lower as NSString).range(of: String(term))
        if r.location != NSNotFound { out.append(r); continue }
        var ti = 0, hits: [NSRange] = []
        for c in q {
            while ti < t.count && t[ti] != c { ti += 1 }
            if ti == t.count { hits = []; break }
            hits.append(NSRange(location: ti, length: 1))
            ti += 1
        }
        out += hits
    }
    return out
}
