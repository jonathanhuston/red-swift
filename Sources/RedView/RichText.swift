import AppKit
import RedCore

/// Rich-text boxes: a face of type `rich-text` whose `text` is styled by the ranges in `data`
/// (see upstream's draw.red `parse-text-styles` and backends/macOS/text-box.reds).
@MainActor
enum RichText {
    struct Box {
        let storage: NSTextStorage
        let layout: NSLayoutManager
        let container: NSTextContainer
        /// The text as Unicode scalars, for converting Red positions to UTF-16 ones.
        let scalars: [Unicode.Scalar]

        func utf16(_ index: Int) -> Int {
            var n = 0
            var i = 0
            while i < index && i < scalars.count {
                n += scalars[i].utf16.count
                i += 1
            }
            return n
        }

        func scalarIndex(utf16 offset: Int) -> Int {
            var n = 0
            var i = 0
            while i < scalars.count && n < offset {
                n += scalars[i].utf16.count
                i += 1
            }
            return i
        }
    }

    static func color(_ v: Value) -> NSColor? {
        guard case .tuple(let t) = v, t.count >= 3 else { return nil }
        let a: CGFloat = t.count >= 4 ? CGFloat(255 - Int(t[3])) / 255 : 1
        return NSColor(srgbRed: CGFloat(t[0]) / 255, green: CGFloat(t[1]) / 255, blue: CGFloat(t[2]) / 255, alpha: a)
    }

    static func build(_ I: Interpreter?, _ face: Context, defaultColor: NSColor? = nil) -> Box {
        let text = Face.get(face, "text").anyString?.string ?? ""
        var font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        var fg = defaultColor ?? NSColor.black
        if case .object(let f) = Face.get(face, "font") {
            font = FontSupport.font(f, defaultSize: font.pointSize)
            if let c = color(Face.get(f, "color")) { fg = c }
        }
        let para = NSMutableParagraphStyle()
        para.defaultTabInterval = font.advancement(forGlyph: font.glyph(withName: "space")).width * 4
        para.tabStops = []
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .foregroundColor: fg]
        if case .object(let f) = Face.get(face, "font") { attrs.merge(FontSupport.decorations(f)) { _, new in new } }
        let storage = NSTextStorage(string: text, attributes: attrs)
        var size = NSSize(width: 1.0e7, height: 1.0e7)
        switch Face.get(face, "size") {
        case .pair(let w, let h):
            if w != 0 { size.width = CGFloat(w) }
            if h != 0 { size.height = CGFloat(h) }
        case .point2D(let w, let h):
            if w != 0 { size.width = CGFloat(w) }
            if h != 0 { size.height = CGFloat(h) }
        default: break
        }
        let container = NSTextContainer(size: size)
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let box = Box(storage: storage, layout: layout, container: container, scalars: Array(text.unicodeScalars))
        if case .block(let styles) = Face.get(face, "data"), styles.length > 1 {
            applyStyles(I, box, styles, base: font)
        }
        return box
    }

    private static func applyStyles(_ I: Interpreter?, _ box: Box, _ styles: Series, base: NSFont) {
        let cells = styles.buf.cells
        let total = box.scalars.count
        var range = NSRange(location: 0, length: 0)
        var i = styles.head
        func resolved(_ k: Int) -> Value? {
            guard k < cells.count else { return nil }
            if case .word(let w) = cells[k], let I, let v = try? I.get(w) { return v }
            return cells[k]
        }
        func eachFont(_ change: (NSFont) -> NSFont) {
            guard range.length > 0, NSMaxRange(range) <= box.storage.length else { return }
            var edits: [(NSRange, NSFont)] = []
            box.storage.enumerateAttribute(.font, in: range) { value, r, _ in
                edits.append((r, change((value as? NSFont) ?? base)))
            }
            for (r, f) in edits { box.storage.addAttribute(.font, value: f, range: r) }
        }
        func add(_ key: NSAttributedString.Key, _ value: Any) {
            guard range.length > 0, NSMaxRange(range) <= box.storage.length else { return }
            box.storage.addAttribute(key, value: value, range: range)
        }
        box.storage.beginEditing()
        while i < cells.count {
            let cell = cells[i]
            i += 1
            switch cell {
            case .pair(let x, let y):
                let idx = Swift.max(0, Int(x) - 1)
                var len = Swift.max(0, Int(y))
                if idx + len > total { len = Swift.max(0, total - idx) }
                let start = box.utf16(idx)
                range = NSRange(location: start, length: box.utf16(idx + len) - start)
            case .tuple:
                if let c = color(cell) { add(.foregroundColor, c) }
            case .string(let s):
                let name = s.string
                eachFont { f in
                    NSFont(descriptor: f.fontDescriptor.withFamily(name), size: f.pointSize) ?? f
                }
            case .integer, .float:
                if let n = Numeric.double(cell) {
                    let size = CGFloat(n) * 94 / 72
                    eachFont { f in NSFont(descriptor: f.fontDescriptor, size: size) ?? f }
                }
            case .word(let w):
                switch w.name.lowercased() {
                case "bold":
                    eachFont { f in NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
                case "italic":
                    eachFont { f in NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                case "underline":
                    add(.underlineStyle, NSUnderlineStyle.single.rawValue)
                    if let v = resolved(i), let c = color(v) {
                        add(.underlineColor, c)
                        i += 1
                    }
                    if i < cells.count, case .litWord = cells[i] { i += 1 }
                case "strike":
                    add(.strikethroughStyle, NSUnderlineStyle.single.rawValue)
                    if let v = resolved(i), let c = color(v) {
                        add(.strikethroughColor, c)
                        i += 1
                    }
                    if i < cells.count, case .litWord = cells[i] { i += 1 }
                case "border":
                    if let v = resolved(i), color(v) != nil { i += 1 }
                    if i < cells.count, case .litWord = cells[i] { i += 1 }
                case "backdrop":
                    if let v = resolved(i), let c = color(v) {
                        add(.backgroundColor, c)
                        i += 1
                    }
                default:
                    // a colour word
                    if let v = resolved(i - 1), let c = color(v) { add(.foregroundColor, c) }
                }
            default:
                break
            }
        }
        box.storage.endEditing()
    }

    /// Draws the box with its top-left corner at `origin` in the current (flipped) graphics context.
    static func draw(_ box: Box, at origin: CGPoint) {
        let glyphs = box.layout.glyphRange(for: box.container)
        box.layout.drawBackground(forGlyphRange: glyphs, at: origin)
        box.layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }

    private static func lineHeight(_ box: Box, glyph: Int) -> CGFloat {
        box.layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).height
    }

    /// upstream OS-text-box-metrics. type: 0 caret offset, 1 caret index, 2 line height, 3 size,
    /// 4 line count, 5 character index, 6 lower caret offset.
    static func metrics(_ I: Interpreter, _ face: Context, _ arg: Value, _ type: Int) -> Value {
        let box = build(I, face)
        let layout = box.layout, tc = box.container
        layout.ensureLayout(for: tc)
        let glyphs = layout.glyphRange(for: tc)
        let length = box.storage.length
        switch type {
        case 0, 2, 6:
            let pos = Swift.max(0, Int(Numeric.int32(arg) ?? 1) - 1)
            let c16 = Swift.min(box.utf16(pos), length)
            var x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0
            var trailing: CGFloat = 0
            if length == 0 || glyphs.length == 0 {
                let font = (box.storage.length > 0 ? box.storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil)
                    ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
                h = layout.defaultLineHeight(for: font)
            } else if c16 >= length {
                // past the end: after the last character, or on the line added after a final line break
                let extra = layout.extraLineFragmentRect
                if extra.height > 0 {
                    x = extra.minX
                    y = extra.minY
                    h = extra.height
                } else {
                    let g = glyphs.location + glyphs.length - 1
                    let line = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                    let used = layout.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
                    x = used.maxX
                    y = line.minY
                    h = line.height
                }
                trailing = x
            } else {
                let g = layout.glyphIndexForCharacter(at: c16)
                var lineRange = NSRange()
                let line = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: &lineRange)
                let used = layout.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
                x = line.minX + layout.location(forGlyphAt: g).x
                y = line.minY
                h = line.height
                trailing = g + 1 < NSMaxRange(lineRange) ? line.minX + layout.location(forGlyphAt: g + 1).x : used.maxX
            }
            if type == 2 { return .float(Double(h)) }
            if type == 6 { return .point2D(Float(trailing), Float(y + h)) }
            return .point2D(Float(x), Float(y))
        case 1, 5:
            var p = CGPoint.zero
            switch arg {
            case .pair(let px, let py): p = CGPoint(x: CGFloat(px), y: CGFloat(py))
            case .point2D(let px, let py): p = CGPoint(x: CGFloat(px), y: CGFloat(py))
            default: break
            }
            var fraction: CGFloat = 0
            let c16 = layout.characterIndex(for: p, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
            var idx = box.scalarIndex(utf16: c16)
            if type == 1 && fraction > 0.5 { idx += 1 }
            return .integer(Int32(idx + 1))
        case 3:
            let r = layout.boundingRect(forGlyphRange: glyphs, in: tc)
            return .point2D(Float(r.width), Float(r.height))
        case 4:
            var count = 0
            var g = glyphs.location
            while g < NSMaxRange(glyphs) {
                var r = NSRange()
                _ = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: &r)
                count += 1
                g = Swift.max(NSMaxRange(r), g + 1)
            }
            return .integer(Int32(Swift.max(count, 1)))
        default:
            return .none
        }
    }
}
