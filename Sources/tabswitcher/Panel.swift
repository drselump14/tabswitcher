import AppKit

/// Row height: taller when some row shows a folder line under its title.
private let rowH1: CGFloat = 40
private let rowH2: CGFloat = 50
private let listW: CGFloat = 500
private let pad: CGFloat = 10
private let headerH: CGFloat = 48
private let footerH: CGFloat = 28
private let radius: CGFloat = 16

/// Flat theme defaults: graphite panel, blue selection (config: background_color / accent_color).
private let defaultBackground = NSColor(hex: "#2B2B2E")!
private let defaultAccent = NSColor(hex: "#2F62D8")!

/// Borderless, non-activating panel: showing it never steals focus from the
/// app you are switching away from.
final class SwitcherPanel {
    var onClick: ((Int) -> Void)?
    /// Mouse moved onto row i.
    var onHover: ((Int) -> Void)?
    /// Scroll wheel: +1 down the list, -1 up.
    var onScroll: ((Int) -> Void)?

    private let window: NSPanel
    private let container = NSView()
    private let tint = NSView()
    private let header = HeaderView()
    private let empty = NSTextField(labelWithString: "No windows")
    private let footer = NSTextField(labelWithString: "")
    private let previewPanel = PreviewPanel()
    private var rows: [RowView] = []
    private var maxRows = 12
    private var showPreview = false
    private var previewWidth: CGFloat = 1100
    private var accent: NSColor = defaultAccent
    private var background: NSColor = defaultBackground
    private var top = 0
    private var screen: NSScreen?
    /// Cursor position last acted on: hover only selects after a real move, so
    /// a parked cursor never fights the keyboard as rows shift under it.
    private var lastMouse = NSPoint.zero
    private var scrollAccum: CGFloat = 0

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
        window.contentView = container

        tint.wantsLayer = true
        tint.autoresizingMask = [.width, .height]
        container.addSubview(tint)

        container.addSubview(header)

        empty.font = .systemFont(ofSize: 13)
        empty.textColor = NSColor.white.withAlphaComponent(0.45)
        empty.alignment = .center
        container.addSubview(empty)

        footer.lineBreakMode = .byTruncatingTail
        container.addSubview(footer)
    }

    func present(maxRows: Int, preview: Bool, previewWidth: Int, previewOpacity: Double,
                 listOpacity: Double, accent: NSColor?, background: NSColor?) {
        // Flat color, no blur: opacity shows the desktop through the background
        // only; text and icons stay fully crisp.
        tint.layer?.backgroundColor = (background ?? defaultBackground).withAlphaComponent(listOpacity).cgColor
        self.background = background ?? defaultBackground
        self.accent = accent ?? defaultAccent
        self.maxRows = maxRows
        self.showPreview = preview
        self.previewWidth = CGFloat(previewWidth)
        previewPanel.opacity = previewOpacity
        top = 0
        previewPanel.clear()
        let mouse = NSEvent.mouseLocation
        lastMouse = mouse
        scrollAccum = 0
        screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        while rows.count < maxRows {
            let r = RowView()
            r.onClick = { [weak self, weak r] in
                guard let self, let r else { return }
                self.onClick?(r.index)
            }
            r.onHover = { [weak self, weak r] in
                guard let self, let r else { return }
                let m = NSEvent.mouseLocation
                guard m != self.lastMouse else { return }
                self.lastMouse = m
                self.onHover?(r.index)
            }
            r.onScroll = { [weak self] e in self?.scrolled(e) }
            container.addSubview(r)
            rows.append(r)
        }
    }

    var windowNumber: Int { window.windowNumber }

    /// Max point bounds and backing scale for the preview panel on the active screen.
    var previewMetrics: (maxBox: CGSize, scale: CGFloat) {
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let listFrameW = listW + pad * 2
        let sideSpace = max(120, (sf.width - listFrameW) / 2 - 16 - 24)
        let boxH = max(120, sf.height - 48)
        return (CGSize(width: sideSpace, height: boxH), screen?.backingScaleFactor ?? 2)
    }

    /// Wheel: one row per notch. Trackpad: one row per 24pt of travel.
    private func scrolled(_ e: NSEvent) {
        if !e.hasPreciseScrollingDeltas {
            if e.scrollingDeltaY != 0 { onScroll?(e.scrollingDeltaY < 0 ? 1 : -1) }
            return
        }
        if e.phase == .began { scrollAccum = 0 }
        scrollAccum += e.scrollingDeltaY
        while abs(scrollAccum) >= 24 {
            onScroll?(scrollAccum < 0 ? 1 : -1)
            scrollAccum += scrollAccum < 0 ? 24 : -24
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
        previewPanel.show(image, beside: window.frame, in: sf, size: previewWidth)
    }

    func update(items: [WinItem], selected: Int, searchMode: Bool, pinned: Bool, query: String,
                confirm: String? = nil, emptyText: String? = nil, hints: [(key: String, label: String)] = []) {
        let showHeader = searchMode || pinned || confirm != nil
        let visible = min(items.count, maxRows)
        if selected < top { top = selected }
        if selected >= top + visible { top = selected - visible + 1 }
        top = max(0, min(top, items.count - visible))

        let rowH = items.contains(where: { $0.subtitle != nil }) ? rowH2 : rowH1
        let hdr = showHeader ? headerH : 0
        let listH = CGFloat(max(visible, 1)) * rowH
        let width = listW + pad * 2
        let ftr = hints.isEmpty ? 0 : footerH
        let height = hdr + listH + ftr + pad * 2

        // Layout top-down (AppKit y is bottom-up).
        var y = height - pad
        header.isHidden = !showHeader
        if showHeader {
            header.frame = NSRect(x: pad, y: y - headerH + 10, width: listW, height: headerH - 10)
            if let confirm {
                header.showConfirm(confirm)
            } else {
                header.show(search: searchMode, query: query, accent: accent)
            }
            y -= headerH
        }
        empty.isHidden = !items.isEmpty
        empty.stringValue = searchMode ? "No matches" : (emptyText ?? "No windows")
        empty.frame = NSRect(x: pad, y: y - rowH + 11, width: listW, height: 18)

        let q = searchMode ? query : ""
        for (slot, row) in rows.enumerated() {
            let i = top + slot
            guard slot < visible, i < items.count else { row.isHidden = true; continue }
            row.isHidden = false
            row.index = i
            row.frame = NSRect(x: pad, y: y - rowH, width: listW, height: rowH)
            row.set(items[i], selected: i == selected, query: q, accent: accent, background: background)
            y -= rowH
        }

        footer.isHidden = hints.isEmpty
        if !hints.isEmpty {
            let s = NSMutableAttributedString()
            let keyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.75)]
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: NSColor.white.withAlphaComponent(0.45)]
            for (i, h) in hints.enumerated() {
                if i > 0 { s.append(NSAttributedString(string: "   ", attributes: labelAttrs)) }
                s.append(NSAttributedString(string: h.key, attributes: keyAttrs))
                s.append(NSAttributedString(string: " " + h.label, attributes: labelAttrs))
            }
            footer.attributedStringValue = s
            footer.frame = NSRect(x: pad + 12, y: pad + (footerH - 16) / 2 - 2, width: listW - 24, height: 16)
        }

        // Always dead center of the screen; the preview panel moves around it.
        let sf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: (sf.midX - width / 2).rounded(), y: (sf.midY - height / 2).rounded(),
                           width: width, height: height)
        window.setFrame(frame, display: true)
        tint.frame = container.bounds
        if !window.isVisible { window.orderFrontRegardless() }
        if showPreview { previewPanel.reposition(beside: frame, in: sf, size: previewWidth) }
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
        icon.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        text.font = .systemFont(ofSize: 16, weight: .regular)
        text.lineBreakMode = .byTruncatingHead
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = NSColor.white.withAlphaComponent(0.4)
        hint.alignment = .right
        [icon, text, hint].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    func showConfirm(_ question: String) {
        layout()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.contentTintColor = NSColor.systemOrange
        text.attributedStringValue = NSAttributedString(string: question,
            attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 15, weight: .semibold)])
        hint.stringValue = "any other key cancels"
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = NSRect(x: 12, y: (h - 18) / 2, width: 18, height: 18)
        hint.frame = NSRect(x: bounds.width - 280, y: (h - 16) / 2, width: 266, height: 16)
        text.frame = NSRect(x: 38, y: (h - 21) / 2, width: bounds.width - 38 - 290, height: 21)
    }

    func show(search: Bool, query: String, accent: NSColor) {
        let h = bounds.height
        icon.frame = NSRect(x: 12, y: (h - 18) / 2, width: 18, height: 18)
        hint.frame = NSRect(x: bounds.width - 280, y: (h - 16) / 2, width: 266, height: 16)
        text.frame = NSRect(x: 38, y: (h - 21) / 2, width: bounds.width - 38 - 290, height: 21)
        if search {
            icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            icon.contentTintColor = NSColor.white.withAlphaComponent(0.55)
            // Cursor sits where typing goes: before the placeholder, after the query.
            let s = NSMutableAttributedString(string: query, attributes: [.foregroundColor: NSColor.white])
            s.append(NSAttributedString(string: "\u{258F}", attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.8)]))
            if query.isEmpty {
                s.append(NSAttributedString(string: "Search windows",
                    attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.35)]))
            }
            text.attributedStringValue = s
            hint.stringValue = "return switch \u{00B7} esc cancel"
        } else {
            icon.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
            icon.contentTintColor = NSColor.white.withAlphaComponent(0.8)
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

    func show(_ img: NSImage, beside main: NSRect, in sf: NSRect, size: CGFloat) {
        image = img
        imageView.image = img
        window.alphaValue = opacity
        reposition(beside: main, in: sf, size: size)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    /// Right of the list if it fits best, otherwise left; vertically centered on the list.
    /// Every window gets the same area as a 16:10 window `size` wide, so wide-short
    /// and squarish windows look equally big; then it is shrunk to fit the screen.
    func reposition(beside main: NSRect, in sf: NSRect, size: CGFloat) {
        guard let img = image, img.size.width > 0, img.size.height > 0 else { return }
        let area = size * size * 10 / 16
        let fit = (area / (img.size.width * img.size.height)).squareRoot()
        let wantW = img.size.width * fit
        let rightSpace = sf.maxX - main.maxX - gap - margin
        let leftSpace = main.minX - sf.minX - gap - margin
        let onRight = rightSpace >= min(wantW, leftSpace)
        let boxW = max(120, onRight ? rightSpace : leftSpace)
        let boxH = sf.height - margin * 2
        let scale = min(fit, boxW / img.size.width, boxH / img.size.height)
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
    var onHover: (() -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    private let highlight = CALayer()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let app = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "")
    private let kittyBadge = KittyBadge()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        highlight.cornerRadius = 0
        highlight.isHidden = true
        layer?.addSublayer(highlight)
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.lineBreakMode = .byTruncatingTail
        app.font = .systemFont(ofSize: 12)
        app.alignment = .right
        app.lineBreakMode = .byTruncatingTail
        // Paths keep their end (the folder you're in) when cut.
        sub.lineBreakMode = .byTruncatingHead
        [icon, title, app, sub, kittyBadge].forEach(addSubview)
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
        // Bottom-right corner of the icon, hanging slightly off it.
        kittyBadge.frame = NSRect(x: icon.frame.maxX - 10, y: icon.frame.minY - 4, width: 15, height: 15)
        app.frame = NSRect(x: bounds.width - 144, y: (h - 16) / 2, width: 130, height: 16)
        let textW = bounds.width - 50 - 154
        if sub.isHidden {
            title.frame = NSRect(x: 50, y: (h - 19) / 2, width: textW, height: 19)
        } else {
            // 19 + 2 + 15 stacked, centered.
            let top = (h + 36) / 2
            title.frame = NSRect(x: 50, y: top - 19, width: textW, height: 19)
            sub.frame = NSRect(x: 50, y: top - 36, width: textW, height: 15)
        }
    }

    func set(_ w: WinItem, selected: Bool, query: String, accent: NSColor, background: NSColor) {
        icon.image = w.icon
        icon.alphaValue = w.hidden || w.minimized ? 0.55 : 1
        kittyBadge.isHidden = !w.isKitty
        // Border matches what's behind the row, so the badge looks cut out of it.
        kittyBadge.ring = selected ? accent : background

        var a = w.appName
        if w.minimized { a += " \u{00B7} min" } else if w.hidden { a += " \u{00B7} hidden" }
        app.stringValue = a
        app.textColor = NSColor.white.withAlphaComponent(selected ? 0.8 : 0.42)

        let dim = (w.minimized || w.hidden) && !selected
        let base = NSColor.white.withAlphaComponent(dim ? 0.5 : (selected ? 1 : 0.9))
        // Same weight selected or not: a weight change widens the text and reads as a size jump.
        let font = NSFont.systemFont(ofSize: 14, weight: .regular)
        let s = NSMutableAttributedString(string: w.displayTitle, attributes: [.foregroundColor: base, .font: font])
        // Matched search letters: bright, bold, underlined.
        for r in matchRanges(query, w.displayTitle) {
            s.addAttributes([.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14, weight: .bold),
                             .underlineStyle: NSUnderlineStyle.single.rawValue], range: r)
        }
        title.attributedStringValue = s

        sub.isHidden = w.subtitle == nil
        if let path = w.subtitle {
            let mono = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            let p = NSMutableAttributedString(string: path, attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(selected ? 0.78 : (dim ? 0.35 : 0.5)), .font: mono])
            for r in matchRanges(query, path) {
                p.addAttributes([.foregroundColor: NSColor.white,
                                 .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold),
                                 .underlineStyle: NSUnderlineStyle.single.rawValue], range: r)
            }
            // Paths matter most at the end, other text (a playing track) at the start.
            let isPath = path.hasPrefix("~") || path.hasPrefix("/")
            sub.lineBreakMode = isPath ? .byTruncatingHead : .byTruncatingTail
            sub.attributedStringValue = p
        }

        highlight.isHidden = !selected
        if selected {
            highlight.backgroundColor = accent.cgColor
        }
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }

    // activeAlways: the panel is never key (non-activating), so tracking must
    // not depend on key status.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
                                                                .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseMoved(with event: NSEvent) { onHover?() }
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}

/// Marks a row as living in kitty: a small dark tile with a terminal prompt.
private final class KittyBadge: NSView {
    private let prompt = CAShapeLayer()
    var ring: NSColor = defaultBackground { didSet { layer?.borderColor = ring.cgColor } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor(hex: "#1E1E22")!.cgColor
        layer?.borderWidth = 1.5
        prompt.fillColor = nil
        prompt.strokeColor = NSColor(hex: "#F2C14E")!.cgColor
        prompt.lineWidth = 1.6
        prompt.lineCap = .round
        prompt.lineJoin = .round
        layer?.addSublayer(prompt)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // ">_" in a 10pt box centered in the tile (layer y is bottom-up).
        let s: CGFloat = 10, o = CGPoint(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: o.x + 0.2 * s, y: o.y + 0.75 * s))
        p.addLine(to: CGPoint(x: o.x + 0.45 * s, y: o.y + 0.5 * s))
        p.addLine(to: CGPoint(x: o.x + 0.2 * s, y: o.y + 0.25 * s))
        p.move(to: CGPoint(x: o.x + 0.55 * s, y: o.y + 0.22 * s))
        p.addLine(to: CGPoint(x: o.x + 0.85 * s, y: o.y + 0.22 * s))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        prompt.frame = bounds
        prompt.path = p
        CATransaction.commit()
    }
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
