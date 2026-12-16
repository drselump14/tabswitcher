import AppKit

/// Generates and caches 26×26 badge icons for `agy`/`cwk`/`cpr` and custom
/// kitty `user_vars` (`tabswitcher_icon` / `tabswitcher_badge`).
enum BadgeIcon {
    private static let lock = NSLock()
    private static var badgeCache: [String: NSImage] = [:]
    private static var fileCache: [String: (mtime: Date?, image: NSImage)] = [:]

    private static let palette: [NSColor] = [
        NSColor(hex: "#6366F1")!, // indigo
        NSColor(hex: "#0D9488")!, // teal
        NSColor(hex: "#D97757")!, // terracotta
        NSColor(hex: "#2563EB")!, // blue
        NSColor(hex: "#9333EA")!, // purple
        NSColor(hex: "#D97706")!, // amber
        NSColor(hex: "#E11D48")!, // rose
    ]

    static func resolve(customIcon: String?, tag: String, badgeColor: String?) -> NSImage? {
        if let spec = customIcon, !spec.isEmpty, let img = loadCustomIcon(spec) {
            return img
        }
        guard !tag.isEmpty else { return nil }
        return badge(text: tag, hexColor: badgeColor)
    }

    static func badge(text: String, hexColor: String? = nil) -> NSImage {
        let label = String(text.prefix(4)).uppercased()
        let key = "\(label)|\(hexColor ?? "")"
        lock.lock()
        if let cached = badgeCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let bg = hexColor.flatMap(NSColor.init(hex:)) ?? defaultColor(for: text)
        let img = drawBadge(label: label, background: bg)

        lock.lock()
        badgeCache[key] = img
        lock.unlock()
        return img
    }

    /// Parses `tabswitcher_badge` value: `"k8s"` or `"k8s:#326CE5"`.
    static func parseBadgeSpec(_ raw: String) -> (text: String, color: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = trimmed.lastIndex(of: ":") else { return (trimmed, nil) }
        let colorPart = String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        if NSColor(hex: colorPart) != nil {
            let textPart = String(trimmed[..<idx]).trimmingCharacters(in: .whitespaces)
            return (textPart, colorPart)
        }
        return (trimmed, nil)
    }

    private static func defaultColor(for tag: String) -> NSColor {
        switch tag.lowercased() {
        case "agy": return NSColor(hex: "#6366F1")!
        case "cwk": return NSColor(hex: "#D97757")!
        case "cpr": return NSColor(hex: "#0D9488")!
        case "oc": return NSColor(hex: "#52525B")!
        default:
            var h: UInt64 = 5381
            for b in tag.utf8 { h = ((h << 5) &+ h) &+ UInt64(b) }
            return palette[Int(h % UInt64(palette.count))]
        }
    }

    private static func loadCustomIcon(_ spec: String) -> NSImage? {
        let s = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("sf:") {
            let (name, color) = splitIconSpec(String(s.dropFirst(3)))
            return drawSymbolBadge(symbolName: name, background: color ?? NSColor(hex: "#3F3F46")!)
        }
        if s.hasPrefix("sbar:") {
            let (raw, color) = splitIconSpec(String(s.dropFirst(5)))
            let lig = raw.hasPrefix(":") && raw.hasSuffix(":") ? raw : ":\(raw):"
            return drawFontGlyphBadge(text: lig, fontNames: ["sketchybar-app-font"], pointSize: 15,
                                      background: color ?? NSColor(hex: "#3F3F46")!)
        }
        if s.hasPrefix("nf:") {
            let (glyph, color) = splitIconSpec(String(s.dropFirst(3)))
            return drawFontGlyphBadge(text: glyph,
                                      fontNames: ["Symbols Nerd Font", "CaskaydiaCoveNF-Regular", "HackNF-Regular"],
                                      pointSize: 15, background: color ?? NSColor(hex: "#3F3F46")!)
        }
        if s.hasPrefix("bundle:") {
            let name = String(s.dropFirst(7)) as NSString
            guard let url = Bundle.main.url(forResource: name.deletingPathExtension,
                                            withExtension: name.pathExtension) else { return nil }
            return NSImage(contentsOf: url)
        }
        if s.hasPrefix("app:") {
            let bid = String(s.dropFirst(4))
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { return nil }
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        let expanded = (s as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expanded) else { return nil }
        if expanded.hasSuffix(".app") {
            return NSWorkspace.shared.icon(forFile: expanded)
        }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: expanded))?[.modificationDate] as? Date
        lock.lock()
        if let entry = fileCache[expanded], entry.mtime == mtime {
            lock.unlock()
            return entry.image
        }
        lock.unlock()
        guard let img = NSImage(contentsOfFile: expanded) else { return nil }
        lock.lock()
        fileCache[expanded] = (mtime, img)
        lock.unlock()
        return img
    }

    /// Splits `"name:#RRGGBB"` or `":whats_app::#25D366"` into `(name, color)`.
    static func splitIconSpec(_ raw: String) -> (String, NSColor?) {
        guard let idx = raw.lastIndex(of: ":") else { return (raw, nil) }
        let tail = String(raw[raw.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        if let color = NSColor(hex: tail) {
            return (String(raw[..<idx]), color)
        }
        return (raw, nil)
    }

    private static func drawFontGlyphBadge(text: String, fontNames: [String], pointSize: CGFloat,
                                           background: NSColor) -> NSImage? {
        guard let font = fontNames.lazy.compactMap({ NSFont(name: $0, size: pointSize) }).first else { return nil }
        let key = "fg:\(font.fontName)|\(text)|\(background.description)"
        lock.lock()
        if let cached = badgeCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let size = NSSize(width: 26, height: 26)
        let img = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            background.setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
                .ligature: 1,
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrStr)
            let ctx = NSGraphicsContext.current?.cgContext
            let bounds = ctx.map { CTLineGetImageBounds(line, $0) } ?? CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let x = (rect.width - bounds.width) / 2 - bounds.origin.x
            let y = (rect.height - bounds.height) / 2 - bounds.origin.y
            if let ctx {
                ctx.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(line, ctx)
            } else {
                attrStr.draw(at: NSPoint(x: x, y: y))
            }
            return true
        }
        img.isTemplate = false

        lock.lock()
        badgeCache[key] = img
        lock.unlock()
        return img
    }

    private static func drawBadge(label: String, background: NSColor) -> NSImage {
        let size = NSSize(width: 26, height: 26)
        let img = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            background.setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            let fontSize: CGFloat = label.count <= 2 ? 10.5 : (label.count == 3 ? 8.8 : 7.2)
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
                .kern: -0.2,
            ]
            let str = NSAttributedString(string: label, attributes: attrs)
            let sz = str.size()
            let origin = NSPoint(x: (rect.width - sz.width) / 2, y: (rect.height - sz.height) / 2 - 0.5)
            str.draw(at: origin)
            return true
        }
        img.isTemplate = false
        return img
    }

    private static func drawSymbolBadge(symbolName: String, background: NSColor) -> NSImage? {
        let key = "sf:\(symbolName)|\(background.description)"
        lock.lock()
        if let cached = badgeCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        guard let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) else { return nil }
        let size = NSSize(width: 26, height: 26)
        let img = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            background.setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.18).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            let tinted = NSImage(size: sym.size, flipped: false) { r in
                sym.draw(in: r)
                NSColor.white.set()
                r.fill(using: .sourceAtop)
                return true
            }
            let sz = sym.size
            let dest = NSRect(x: (rect.width - sz.width) / 2, y: (rect.height - sz.height) / 2,
                              width: sz.width, height: sz.height)
            tinted.draw(in: dest)
            return true
        }
        img.isTemplate = false

        lock.lock()
        badgeCache[key] = img
        lock.unlock()
        return img
    }
}
