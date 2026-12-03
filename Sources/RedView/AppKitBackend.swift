import AppKit
import RedCore

/// A flipped view that paints a `base`-like face: background colour, image, text, then Draw.
class RedBaseView: NSView {
    weak var backend: AppKitBackend?
    var face: Context?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let backend, let face else { return }
        // a face never paints outside itself (views no longer clip by default)
        NSGraphicsContext.current?.cgContext.clip(to: bounds)
        backend.paint(face, in: bounds)
    }

    private func point(_ event: NSEvent) -> (Int, Int) {
        let p = convert(event.locationInWindow, from: nil)
        return (Int(p.x), Int(p.y))
    }

    override func mouseDown(with event: NSEvent) {
        guard let backend, let face else { return }
        if !backend.isEnabled(face) { return }
        let type = event.clickCount == 2 ? "dbl-click" : "down"
        backend.send(type, face: face, offset: point(event), flags: backend.flags(event) | EventObject.down)
    }

    override func mouseUp(with event: NSEvent) {
        guard let backend, let face else { return }
        if !backend.isEnabled(face) { return }
        backend.send("up", face: face, offset: point(event), flags: backend.flags(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let backend, let face else { return }
        backend.send("alt-down", face: face, offset: point(event), flags: backend.flags(event) | EventObject.altDown)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let backend, let face else { return }
        backend.send("alt-up", face: face, offset: point(event), flags: backend.flags(event))
    }

    // keyboard
    override var acceptsFirstResponder: Bool {
        guard let backend, let face else { return false }
        return backend.wantsKeys(face)
    }

    override func keyDown(with event: NSEvent) {
        guard let backend, let face else { return }
        let key = backend.keyValue(event)
        let flags = backend.flags(event)
        if backend.send("key-down", face: face, flags: flags, key: key) == "stop" { return }
        backend.send("key", face: face, flags: flags, key: key)
    }

    override func keyUp(with event: NSEvent) {
        guard let backend, let face else { return }
        backend.send("key-up", face: face, flags: backend.flags(event), key: backend.keyValue(event))
    }

    // hover: `over` on entering and leaving, and on every move for all-over or draggable faces
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self,
            userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        guard let backend, let face else { return }
        backend.send("over", face: face, offset: point(event), flags: backend.flags(event))
    }

    override func mouseExited(with event: NSEvent) {
        guard let backend, let face else { return }
        backend.send("over", face: face, offset: point(event), flags: backend.flags(event) | EventObject.away)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let backend, let face, backend.wantsEveryMove(face) else { return }
        backend.send("over", face: face, offset: point(event), flags: backend.flags(event))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let backend, let face, backend.wantsEveryMove(face) else { return }
        backend.send("over", face: face, offset: point(event), flags: backend.flags(event) | EventObject.down)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let backend, let face, Face.type(face) != "window", case .block(let block) = Face.get(face, "menu"),
            let handle = Face.handle(face)
        else { return super.menu(for: event) }
        return backend.buildMenu(block, title: "", handle: handle)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let backend, let face else { return }
        backend.send("wheel", face: face, offset: point(event), flags: backend.flags(event), picked: .float(Double(event.scrollingDeltaY)))
    }
}

/// A `text` face: a label that still reports mouse clicks (its default actor is on-down).
final class RedLabel: NSTextField {
    weak var backend: AppKitBackend?
    var face: Context?

    private func point(_ event: NSEvent) -> (Int, Int) {
        let p = convert(event.locationInWindow, from: nil)
        return (Int(p.x), isFlipped ? Int(p.y) : Int(bounds.height - p.y))
    }

    override func mouseDown(with event: NSEvent) {
        guard let backend, let face, backend.isEnabled(face) else { return }
        backend.send(event.clickCount == 2 ? "dbl-click" : "down", face: face, offset: point(event), flags: backend.flags(event) | EventObject.down)
    }

    override func mouseUp(with event: NSEvent) {
        guard let backend, let face, backend.isEnabled(face) else { return }
        backend.send("up", face: face, offset: point(event), flags: backend.flags(event))
    }
}

/// A push-button cell whose title may use nearly the whole width. Upstream's VID sizes buttons
/// for the narrow bezel insets of older macOS; with today's wider insets labels would be clipped.
final class RedButtonCell: NSButtonCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        var r = super.titleRect(forBounds: rect)
        r.origin.x = rect.minX + 3
        r.size.width = rect.width - 6
        return r
    }
}

/// The native backend: Red faces as AppKit windows and views, following upstream's macOS backend
/// (modules/view/backends/macOS) for class choices, coordinates and font sizing.
public final class AppKitBackend: NSObject, ViewBackend, NSWindowDelegate {
    public let name = "appkit"
    public let version: Tuple
    weak var interpreter: Interpreter?
    /// With `headless`, windows are created and drawn but never put on screen.
    public var headless = false
    /// "light", "dark", or nil to follow the system.
    public var appearance: String?

    private var nextHandle = 1000
    var objects: [Int: NSObject] = [:]
    private var faces: [Int: Context] = [:]

    /// Handles by face, for the moment between creating a view and Red storing its handle.
    private var handles: [ObjectIdentifier: Int] = [:]

    func face(forHandle handle: Int) -> Context? { faces[handle] }
    func view(of face: Context) -> NSView? {
        guard let h = handles[ObjectIdentifier(face)] ?? Face.handle(face) else { return nil }
        return objects[h] as? NSView
    }
    private var timers: [Int: Timer] = [:]
    private var awake: Value?

    public override init() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        version = Tuple([UInt8(clamping: v.majorVersion), UInt8(clamping: v.minorVersion), UInt8(clamping: v.patchVersion)])
        super.init()
    }

    // MARK: Screens

    public func screens() -> [(x: Int, y: Int, width: Int, height: Int, scale: Double, handle: Int)] {
        let all = NSScreen.screens
        guard let main = all.first else { return [(0, 0, 1440, 900, 1.0, 1)] }
        let mainHeight = main.frame.height
        return all.enumerated().map { i, s in
            let f = s.frame
            let scale = Double(s.backingScaleFactor)
            // top-left origin, sizes in pixels (Red divides by the scale again)
            return (Int(f.minX), Int(mainHeight - f.maxY), Int(f.width * scale), Int(f.height * scale), scale, i + 1)
        }
    }

    public func currentScreen() -> Int { 1 }

    public func systemFont() -> (name: String, size: Int) {
        let f = NSFont.systemFont(ofSize: 0)
        return (f.familyName ?? "Helvetica", Int(f.pointSize * 0.75 + 0.5))
    }

    // MARK: Facet helpers

    func color(_ v: Value) -> NSColor? {
        guard case .tuple(let t) = v, t.count >= 3 else { return nil }
        let a: CGFloat = t.count >= 4 ? CGFloat(255 - Int(t[3])) / 255 : 1
        return NSColor(srgbRed: CGFloat(t[0]) / 255, green: CGFloat(t[1]) / 255, blue: CGFloat(t[2]) / 255, alpha: a)
    }

    func isEnabled(_ face: Context) -> Bool { Face.get(face, "enabled?").isTruthy }

    func text(_ face: Context) -> String {
        Face.get(face, "text").anyString?.string ?? ""
    }

    func pair(_ v: Value) -> (CGFloat, CGFloat) {
        switch v {
        case .pair(let x, let y): return (CGFloat(x), CGFloat(y))
        case .point2D(let x, let y): return (CGFloat(x), CGFloat(y))
        default: return (0, 0)
        }
    }

    /// The font, colour and alignment a face asks for (upstream scales Red sizes by 94/72).
    func textAttributes(_ face: Context) -> (font: NSFont, color: NSColor?, align: NSTextAlignment?, vAlign: String?) {
        var font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        var color: NSColor?
        if case .object(let f) = Face.get(face, "font") {
            font = FontSupport.font(f, defaultSize: font.pointSize)
            color = self.color(Face.get(f, "color"))
        }
        var align: NSTextAlignment?
        var vAlign: String?
        if case .object(let p) = Face.get(face, "para") {
            switch Face.get(p, "align").anyWord?.name.lowercased() {
            case "left": align = .left
            case "center": align = .center
            case "right": align = .right
            default: break
            }
            vAlign = Face.get(p, "v-align").anyWord?.name.lowercased()
        }
        return (font, color, align, vAlign)
    }

    public func sizeText(_ I: Interpreter, face: Context, text: String?) -> (width: Double, height: Double) {
        let attrs = textAttributes(face)
        let s = NSAttributedString(string: text ?? self.text(face), attributes: [.font: attrs.font])
        let size = s.size()
        return (Double(ceil(size.width)), Double(ceil(size.height)))
    }

    /// The colour of text and Draw lines that were given none. Red's default is black, which is
    /// kept wherever the script painted a background of its own (on the face or anything it sits
    /// in); on the system's own background it follows the appearance (light text in dark mode).
    func ink(_ face: Context) -> NSColor {
        let type = Face.type(face)
        // a push button's bezel and an editor's well are the system's, whatever lies behind them
        if type == "button" || type == "toggle" || type == "drop-list" || type == "drop-down" {
            return NSColor.controlTextColor
        }
        var f = face, depth = 0
        while depth < 100 {
            if color(Face.get(f, "color")) != nil { return NSColor.black }
            if depth == 0, type == "field" || type == "area" || type == "text-list" { return NSColor.controlTextColor }
            guard case .object(let parent) = Face.get(f, "parent") else { break }
            f = parent
            depth += 1
        }
        return NSColor.labelColor
    }

    /// A face the script coloured itself keeps Red's light look for everything inside it (control
    /// bezels, default text), whatever the system appearance: its colours were chosen for that.
    private func tone(_ view: NSView?, _ face: Context) {
        let want: NSAppearance? = color(Face.get(face, "color")) != nil ? NSAppearance(named: .aqua) : nil
        if view?.appearance?.name != want?.name { view?.appearance = want }
    }

    /// Follows the system appearance unless `--appearance light|dark` (or RED_APPEARANCE) says otherwise.
    private func applyAppearance() {
        switch appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    private func attributed(_ face: Context, defaultAlign: NSTextAlignment) -> NSAttributedString {
        let a = textAttributes(face)
        let style = NSMutableParagraphStyle()
        style.alignment = a.align ?? defaultAlign
        var attrs: [NSAttributedString.Key: Any] = [.font: a.font, .paragraphStyle: style]
        attrs[.foregroundColor] = a.color ?? ink(face)
        if case .object(let f) = Face.get(face, "font") { attrs.merge(FontSupport.decorations(f)) { _, new in new } }
        return NSAttributedString(string: text(face), attributes: attrs)
    }

    // MARK: Painting base faces

    func paint(_ face: Context, in bounds: NSRect) {
        if let c = color(Face.get(face, "color")) {
            c.setFill()
            bounds.fill()
        }
        let type = Face.type(face)
        if case .image(let img, _) = Face.get(face, "image"), let cg = ImageSupport.cgImage(img),
            let ctx = NSGraphicsContext.current?.cgContext
        {
            // stored top-down; flip so it is the right way up in this flipped view
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: bounds)
            ctx.restoreGState()
        }
        if type == "group-box" {
            let title = attributed(face, defaultAlign: .left)
            let titleSize = title.size()
            let top = text(face).isEmpty ? 3 : titleSize.height / 2
            let frame = NSRect(x: 3.5, y: top + 0.5, width: bounds.width - 7, height: bounds.height - top - 4)
            let path = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
            ink(face).withAlphaComponent(0.04).setFill()
            path.fill()
            ink(face).withAlphaComponent(0.2).setStroke()
            path.stroke()
            if !text(face).isEmpty {
                let box = NSRect(x: 12, y: 0, width: titleSize.width + 6, height: titleSize.height)
                (color(Face.get(face, "color")) ?? NSColor.windowBackgroundColor).setFill()
                box.fill()
                title.draw(at: NSPoint(x: 15, y: 0))
            }
        }
        if type == "tab-panel" {
            let frame = NSRect(x: 0.5, y: 14.5, width: bounds.width - 1, height: bounds.height - 15)
            let path = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
            ink(face).withAlphaComponent(0.04).setFill()
            path.fill()
            ink(face).withAlphaComponent(0.2).setStroke()
            path.stroke()
        }
        if type == "rich-text", case .string = Face.get(face, "text") {
            RichText.draw(RichText.build(interpreter, face, defaultColor: ink(face)), at: .zero)
        }
        if type == "base", !text(face).isEmpty {
            let a = textAttributes(face)
            let s = attributed(face, defaultAlign: .center)
            let size = s.size()
            // centred both ways unless a para asks otherwise (then the vertical default is top)
            var y = (bounds.height - size.height) / 2
            if case .object = Face.get(face, "para") {
                switch a.vAlign {
                case "middle": break
                case "bottom": y = bounds.height - size.height
                default: y = 0
                }
            }
            s.draw(in: NSRect(x: 0, y: y, width: bounds.width, height: size.height))
        }
        if case .block(let cmds) = Face.get(face, "draw"), let I = interpreter, let ctx = NSGraphicsContext.current?.cgContext {
            DrawRenderer.render(I, cmds, in: ctx, size: bounds.size, ink: ink(face))
        } else if case .object(let actors) = Face.get(face, "actors"), actors.find(Symbols.intern("on-drawing")) >= 0,
            let ctx = NSGraphicsContext.current?.cgContext
        {
            // no draw block: the face paints itself from its on-drawing actor, through draw-face
            let saved = drawing
            drawing = (face, ctx, bounds.size)
            _ = send("drawing", face: face)
            drawing = saved
        }
    }

    /// The face being painted by an `on-drawing` actor, and where its `draw-face` calls render.
    var drawing: (face: Context, ctx: CGContext, size: CGSize)?

    func drawFace(_ I: Interpreter, _ face: Context, _ cmds: Series) {
        guard let d = drawing, d.face === face else { return }
        DrawRenderer.render(I, cmds, in: d.ctx, size: d.size, ink: ink(face))
    }

    // MARK: Creating views

    public func makeView(_ I: Interpreter, face: Context, parent: Int) throws(Signal) -> Int {
        interpreter = I
        EventLoop.ensureApp(regular: !headless)
        applyAppearance()
        nextHandle += 1
        let handle = nextHandle
        let type = Face.type(face)
        let (x, y) = pair(Face.get(face, "offset"))
        let (w, h) = pair(Face.get(face, "size"))
        let frame = NSRect(x: x, y: y, width: w, height: h)

        if type == "window" {
            let screenHeight = NSScreen.screens.first?.frame.height ?? 900
            var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
            var flags: [String] = []
            switch Face.get(face, "flags") {
            case .word(let fw): flags = [fw.name.lowercased()]
            case .block(let b): flags = b.buf.cells.compactMap { $0.anyWord?.name.lowercased() }
            default: break
            }
            if flags.contains("resize") { mask.insert(.resizable) }
            if flags.contains("no-title") || flags.contains("no-border") { mask = [.borderless] }
            let rect = NSRect(x: x, y: screenHeight - y - h, width: w, height: h)
            let win = NSWindow(contentRect: rect, styleMask: mask, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.title = text(face)
            win.delegate = self
            let content = RedBaseView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            content.backend = self
            content.face = face
            win.contentView = content
            if let c = color(Face.get(face, "color")) { win.backgroundColor = c }
            tone(win.contentView, face)
            objects[handle] = win
            faces[handle] = face
            return handle
        }

        let view: NSView
        switch type {
        case "button", "toggle", "check", "radio":
            let b = NSButton(frame: frame)
            if type == "button" || type == "toggle" { b.cell = RedButtonCell(textCell: "") }
            b.target = self
            b.action = #selector(buttonAction(_:))
            b.tag = handle
            // labels are clipped, never wrapped (a wrapped label drops its last word)
            b.cell?.wraps = false
            b.cell?.lineBreakMode = .byClipping
            switch type {
            case "check": b.setButtonType(.switch)
            case "radio": b.setButtonType(.radio)
            case "toggle": b.setButtonType(.pushOnPushOff)
            default: b.setButtonType(.momentaryPushIn)
            }
            if type == "button" || type == "toggle" {
                // upstream: rounded bezel when the VID rules gave the button a size class
                var cls = ""
                if case .block(let opts) = Face.get(face, "options"), let i = interpreterSelect(opts, "class") { cls = i }
                switch cls {
                case "mini":
                    b.bezelStyle = .rounded
                    b.controlSize = .mini
                case "small":
                    b.bezelStyle = .rounded
                    b.controlSize = .small
                case "regular":
                    b.bezelStyle = .rounded
                    b.controlSize = .regular
                default:
                    b.bezelStyle = .regularSquare
                }
            }
            view = b
        case "text":
            let t = RedLabel(labelWithString: "")
            t.backend = self
            t.face = face
            t.frame = frame
            t.isBezeled = false
            t.drawsBackground = false
            t.isEditable = false
            t.isSelectable = false
            view = t
        default:
            if let widget = makeWidget(type, face, frame, handle) {
                view = widget
            } else {
                let b = RedBaseView(frame: frame)
                b.backend = self
                b.face = face
                view = b
            }
        }
        objects[handle] = view
        faces[handle] = face
        handles[ObjectIdentifier(face)] = handle
        if type == "tab-panel" {
            // upstream's macOS path realizes the panes before their tab-panel; adopt them now
            for pane in Face.pane(face) {
                if let v = self.view(of: pane), v.superview == nil { view.addSubview(v) }
            }
        }
        apply(face, to: view, all: true)
        if let win = objects[parent] as? NSWindow {
            win.contentView?.addSubview(view)
        } else if let p = objects[parent] as? NSView {
            p.addSubview(view)
        }
        startTimer(handle, face)
        return handle
    }

    /// Places a tab-panel's panes in its content area and shows only the selected one.
    func layoutTabs(_ tab: Context) {
        var selected = selectedIndex(tab)
        let panes = Face.pane(tab)
        if selected < 0 && !panes.isEmpty {
            selected = 0
            Face.setQuiet(tab, "selected", .integer(1))
        }
        let (w, h) = pair(Face.get(tab, "size"))
        for (i, pane) in panes.enumerated() {
            guard let v = view(of: pane) else { continue }
            v.frame = NSRect(x: 1, y: 28, width: max(0, w - 2), height: max(0, h - 29))
            v.isHidden = i != selected

        }
    }

    private func interpreterSelect(_ block: Series, _ key: String) -> String? {
        let cells = block.buf.cells
        var i = block.head
        while i + 1 < cells.count {
            if let w = cells[i].anyWord, w.name.lowercased() == key { return cells[i + 1].anyWord?.name.lowercased() }
            i += 1
        }
        return nil
    }

    /// Pushes a face's facets to its native view.
    private func apply(_ face: Context, to view: NSView, all: Bool) {
        let (x, y) = pair(Face.get(face, "offset"))
        let (w, h) = pair(Face.get(face, "size"))
        let frame = NSRect(x: x, y: y, width: w, height: h)
        if view.frame != frame { view.frame = frame }
        view.isHidden = !Face.get(face, "visible?").isTruthy
        tone(view, face)
        defer {
            // a tab-panel decides where its panes go and which one shows
            if case .object(let parent) = Face.get(face, "parent"), Face.type(parent) == "tab-panel" { layoutTabs(parent) }
        }
        if applyWidget(face, view) { return }
        if let b = view as? NSButton, !(view is NSPopUpButton) {
            b.attributedTitle = attributed(face, defaultAlign: .center)
            b.isEnabled = isEnabled(face)
            if Face.type(face) != "button" {
                switch Face.get(face, "data") {
                case .logic(let on): b.state = on ? .on : .off
                default: b.state = .off
                }
            }
        } else if let t = view as? NSTextField {
            let a = textAttributes(face)
            if t.isEditable {
                if t.stringValue != text(face) { t.stringValue = text(face) }
                t.font = a.font
                t.textColor = a.color ?? ink(face)
                if let al = a.align { t.alignment = al }
                t.isEnabled = isEnabled(face)
            } else {
                t.attributedStringValue = attributed(face, defaultAlign: .left)
                if let c = color(Face.get(face, "color")) {
                    t.drawsBackground = true
                    t.backgroundColor = c
                } else {
                    t.drawsBackground = false
                }
            }
        } else {
            view.needsDisplay = true
        }
    }

    public func updateView(_ I: Interpreter, face: Context) throws(Signal) {
        guard case .block(let st) = Face.get(face, "state"), st.length >= 2, case .handle(let h) = st.buf.cells[st.head] else { return }
        var mask: Int32 = 0
        if case .integer(let m) = st.buf.cells[st.head + 1] { mask = m }
        st.buf.cells[st.head + 1] = .integer(0)
        if let win = objects[h.id] as? NSWindow {
            win.title = text(face)
            if let c = color(Face.get(face, "color")) { win.backgroundColor = c }
            tone(win.contentView, face)
            let (x, y) = pair(Face.get(face, "offset"))
            let (w, hh) = pair(Face.get(face, "size"))
            if mask & 0x6 != 0 {
                let screenHeight = NSScreen.screens.first?.frame.height ?? 900
                let rect = win.frameRect(forContentRect: NSRect(x: x, y: screenHeight - y - hh, width: w, height: hh))
                win.setFrame(rect, display: true)
            }
            if mask & 0x200 != 0 {
                if Face.get(face, "visible?").isTruthy {
                    if !headless { win.makeKeyAndOrderFront(nil) }
                } else {
                    win.orderOut(nil)
                }
            }
            win.contentView?.needsDisplay = true
            if mask & 0x400 != 0 { applyFocus(win, face) }
            if mask & 0x40 != 0 { installWindowMenu(face, handle: h.id) }
        } else if let view = objects[h.id] as? NSView {
            apply(face, to: view, all: false)
        }
        if mask & 0x10000 != 0 { startTimer(h.id, face) }
    }

    public func onChangeFacet(
        _ I: Interpreter, owner: Context, word: Sym, value: Value, action: Sym, new: Value, index: Int, part: Int
    ) throws(Signal) {
        try updateView(I, face: owner)
    }

    public func redraw(_ I: Interpreter, face: Context) {
        if let h = Face.handle(face), let v = objects[h] as? NSView { v.needsDisplay = true }
    }

    public func showWindow(_ I: Interpreter, handle: Int) {
        guard let win = objects[handle] as? NSWindow else { return }
        if let face = face(forHandle: handle) {
            installWindowMenu(face, handle: handle)
            applyFocus(win, face)
        }
        if headless {
            win.contentView?.layoutSubtreeIfNeeded()
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func destroyView(_ I: Interpreter, face: Context, empty: Bool) throws(Signal) {
        for child in Face.pane(face) { try destroyView(I, face: child, empty: empty) }
        guard let h = Face.handle(face) else { return }
        timers[h]?.invalidate()
        timers[h] = nil
        if let win = objects[h] as? NSWindow {
            win.delegate = nil
            win.orderOut(nil)
            win.close()
            // destroying a window ends the innermost event loop, as upstream does
            EventLoop.postQuit()
        } else if let view = objects[h] as? NSView {
            view.removeFromSuperview()
        }
        objects[h] = nil
        faces[h] = nil
        handles[ObjectIdentifier(face)] = nil
        Face.setQuiet(face, "state", .none)
    }

    // MARK: Timers

    private func startTimer(_ handle: Int, _ face: Context) {
        timers[handle]?.invalidate()
        timers[handle] = nil
        var interval = 0.0
        switch Face.get(face, "rate") {
        case .integer(let n): if n > 0 { interval = 1.0 / Double(n) }
        case .time(let t), .float(let t): interval = t
        default: break
        }
        guard interval > 0 else { return }
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let face = self.faces[handle] else { return }
                self.send("time", face: face)
            }
        }
        RunLoop.main.add(t, forMode: .default)
        RunLoop.main.add(t, forMode: .eventTracking)
        timers[handle] = t
    }

    // MARK: Events

    func flags(_ event: NSEvent) -> UInt32 {
        var f: UInt32 = 0
        let m = event.modifierFlags
        if m.contains(.control) { f |= EventObject.control }
        if m.contains(.shift) { f |= EventObject.shift }
        if m.contains(.option) { f |= EventObject.alt }
        if m.contains(.command) { f |= EventObject.command }
        return f
    }

    private func windowFace(of face: Context) -> Value {
        var f = face
        var guardCount = 0
        while Face.type(f) != "window", case .object(let p) = Face.get(f, "parent"), guardCount < 100 {
            f = p
            guardCount += 1
        }
        return Face.type(f) == "window" ? .object(f) : .none
    }

    /// Delivers an event to Red (`system/view/awake`). Returns the word the handlers answered with.
    @discardableResult
    func send(
        _ type: String, face: Context, offset: (Int, Int)? = nil, flags: UInt32 = 0, key: Value = .none, picked: Value = .none
    ) -> String? {
        guard let I = interpreter else { return nil }
        if awake == nil {
            if case .value(let fn) = I.execute("get in system/view 'awake") { awake = fn }
        }
        guard let awake else { return nil }
        let e = EventObject(type: Symbols.intern(type))
        e.face = .object(face)
        e.window = windowFace(of: face)
        if let offset { e.offset = .pair(Int32(offset.0), Int32(offset.1)) }
        e.flags = flags
        e.key = key
        e.picked = picked
        do {
            let r = try I.apply(awake, [.event(e)])
            return r.anyWord?.name.lowercased()
        } catch {
            // (an event handler runs inside whatever called `view`: the frames below it stay as they are)
            let outcome = I.outcome(of: error, resetStack: false)
            switch outcome {
            case .failed(let text): print(text)
            case .quit(let status): exit(status)
            case .halted:
                // Ctrl-C: leave the event loop that is running and let the halt reach its caller
                haltLoop = true
                EventLoop.postQuit()
            default: break
            }
            return nil
        }
    }

    /// Set when a halt (Ctrl-C) interrupted an event handler; the event loop then ends with it.
    var haltLoop = false

    /// The console calls this once a Ctrl-C at its prompt has been dealt with, so the halt
    /// does not linger and end the next event loop.
    public func clearHalt() { haltLoop = false }

    @objc private func buttonAction(_ sender: NSButton) {
        guard let face = faces[sender.tag] else { return }
        let type = Face.type(face)
        if type == "check" || type == "toggle" {
            Face.setQuiet(face, "data", .logic(sender.state == .on))
            send("change", face: face)
        } else {
            // for a radio, Red's own handler turns the click into `change` and clears its siblings
            send("click", face: face)
        }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        for (h, obj) in objects where obj === sender {
            if let face = faces[h] { send("close", face: face) }
        }
        return false
    }

    // MARK: Event loop

    public func doEvents(_ I: Interpreter, noWait: Bool) throws(Signal) -> Bool {
        interpreter = I
        EventLoop.ensureApp(regular: !headless)
        let exit = EventLoop.run(noWait: noWait, activate: !noWait && !headless)
        if haltLoop {
            haltLoop = false
            throw .halt
        }
        return exit != .idle || noWait
    }

    public func exitEventLoop() { EventLoop.postQuit() }

    /// Open windows, most recently created first (scripted input and snapshots act on the newest).
    private func newestWindowFirst() -> [NSObject] {
        objects.filter { $0.value is NSWindow }.sorted { $0.key > $1.key }.map { $0.value }
    }

    // MARK: Scripted input

    /// Posts a real mouse click (down and up events) into the first window at a point given in
    /// its content area, top-left origin. Used to exercise the full event path without a person.
    public func postClick(x: Double, y: Double) {
        for obj in newestWindowFirst() {
            guard let win = obj as? NSWindow, let content = win.contentView else { continue }
            let location = NSPoint(x: x, y: Double(content.bounds.height) - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            return
        }
    }

    /// Posts a mouse drag from one content point to another (down, a few moves, up).
    public func postDrag(fromX: Double, fromY: Double, toX: Double, toY: Double) {
        for obj in newestWindowFirst() {
            guard let win = obj as? NSWindow, let content = win.contentView else { continue }
            let height = Double(content.bounds.height)
            func post(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
                if let e = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1)
                {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            post(.leftMouseDown, fromX, fromY)
            for step in 1...4 {
                let t = Double(step) / 4
                post(.leftMouseDragged, fromX + (toX - fromX) * t, fromY + (toY - fromY) * t)
            }
            post(.leftMouseUp, toX, toY)
            return
        }
    }

    /// Posts key presses for each character of `text` to the first window ("\n" is Return).
    public func postKeys(_ text: String) {
        for obj in newestWindowFirst() {
            guard let win = obj as? NSWindow else { continue }
            for ch in text {
                let isReturn = ch == "\n"
                let chars = isReturn ? "\r" : String(ch)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                        isARepeat: false, keyCode: isReturn ? 36 : 0)
                    {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
            return
        }
    }

    // MARK: Snapshots

    /// PNG data of the first open window's content, for checks from scripts and tests.
    public func snapshot() -> Data? {
        for obj in newestWindowFirst() {
            guard let win = obj as? NSWindow, let view = win.contentView else { continue }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            // the view does not paint the window's own background; put it underneath
            if let cg = rep.cgImage,
                let ctx = CGContext(
                    data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            {
                let full = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
                // the background is a system colour that depends on the window's appearance
                var bg = NSColor.white.cgColor
                win.effectiveAppearance.performAsCurrentDrawingAppearance {
                    bg = (win.backgroundColor.usingColorSpace(.deviceRGB) ?? .white).cgColor
                }
                ctx.setFillColor(bg)
                ctx.fill(full)
                ctx.draw(cg, in: full)
                if let out = ctx.makeImage() {
                    return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
                }
            }
            return rep.representation(using: .png, properties: [:])
        }
        return nil
    }
}
