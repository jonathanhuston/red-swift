import AppKit
import Foundation
import RedCore

/// Loads Red's View module into an interpreter and connects it to a backend. Upstream's
/// `system/view/platform` routines keep their own specs; their bodies are the closures below.
public enum ViewBoot {
    public static func install() {
        Interpreter.viewBooter = { I, engine in boot(I, engine: engine) }
        Interpreter.bootHooks.append { I in
            // the clipboard lives in AppKit, so its natives are defined here
            I.defNew("read-clipboard", "[\"Return the contents of the system clipboard\"]") { (_: Interpreter, _: Int) throws(Signal) -> Value in
                guard let s = NSPasteboard.general.string(forType: .string) else { return .none }
                return .str(s)
            }
            I.defNew("write-clipboard", "[\"Write content to the system clipboard\" data [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                let pb = NSPasteboard.general
                pb.clearContents()
                return .logic(pb.setString(Molder.form(I.stack[b]), forType: .string))
            }
        }
    }

    /// Windows are built and drawn but never shown (for scripted checks).
    public static var headless = false
    /// "light" or "dark" to force a window appearance; nil follows the system.
    public static var appearance: String?
    /// The AppKit backend in use, when the native engine was booted.
    public private(set) static var appKit: AppKitBackend?

    public static func boot(_ I: Interpreter, engine: String) {
        if I.viewBooted { return }
        I.viewBooted = true
        I.guiEngine = engine
        let backend: ViewBackend = engine == "test" ? TestBackend() : makeNativeBackend()
        register(I, backend)
        if engine != "test" {
            // as upstream: `wait` sleeps, then handles what is queued in one pass
            I.waitHook = { (I: Interpreter, seconds: Double) throws(Signal) -> Void in
                if seconds > 0 { Thread.sleep(forTimeInterval: seconds) }
                _ = try backend.doEvents(I, noWait: true)
            }
        }
        I.bootFile("modules/view/view.red")
        // draw.red is Red/System upstream; its one Red-level function is defined here
        I.bootSource(
            "draw", """
            draw: function [
                "Draws scalable vector graphics to an image"
                image [image! pair!] "Image or size for an image"
                cmd   [block!] "Draw commands"
                /transparent "Make a transparent image, if pair! spec is used"
                return: [image!]
            ][
                if pair? image [image: make image! either transparent [reduce [image 255.255.255.0]] [image]]
                system/view/platform/draw-image image cmd
                image
            ]
            """)
    }

    static func makeNativeBackend() -> ViewBackend {
        let b = AppKitBackend()
        b.headless = headless
        b.appearance = appearance
        appKit = b
        return b
    }

    private static func faceArg(_ I: Interpreter, _ v: Value) throws(Signal) -> Context {
        guard case .object(let c) = v else { throw I.error("script", "invalid-arg", v) }
        return c
    }

    static func register(_ I: Interpreter, _ backend: ViewBackend) {
        func routine(_ name: String, _ fn: @escaping NativeFn) { I.routines[name] = fn }

        routine("make-null-handle") { (_: Interpreter, _: Int) throws(Signal) -> Value in .handle(HandleObject(id: 0)) }
        routine("fetch-all-screens") { (_: Interpreter, _: Int) throws(Signal) -> Value in
            .block(backend.screens().map { s -> Value in
                .block([.pair(Int32(s.x), Int32(s.y)), .pair(Int32(s.width), Int32(s.height)), .float(s.scale), .handle(HandleObject(id: s.handle))])
            })
        }
        routine("get-current-screen") { (_: Interpreter, _: Int) throws(Signal) -> Value in
            .handle(HandleObject(id: backend.currentScreen()))
        }
        routine("get-screen-size") { (_: Interpreter, _: Int) throws(Signal) -> Value in
            let s = backend.screens()[0]
            return .pair(Int32(Double(s.width) / s.scale), Int32(Double(s.height) / s.scale))
        }
        routine("size-text") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let face = try faceArg(I, I.stack[b])
            var text: String?
            if let s = I.stack[b + 1].anyString { text = s.string }
            if text == nil, let s = Face.get(face, "text").anyString { text = s.string }
            guard let text else { return .none }
            let size = backend.sizeText(I, face: face, text: text)
            return .point2D(Float(size.width), Float(size.height))
        }
        routine("on-change-facet") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let owner = try faceArg(I, I.stack[b])
            guard let word = I.stack[b + 1].anyWord, let action = I.stack[b + 3].anyWord else { return .none }
            var index = 0
            var part = 0
            if case .integer(let n) = I.stack[b + 5] { index = Int(n) }
            if case .integer(let n) = I.stack[b + 6] { part = Int(n) }
            try backend.onChangeFacet(
                I, owner: owner, word: word.sym, value: I.stack[b + 2], action: action.sym, new: I.stack[b + 4],
                index: index, part: part)
            return .none
        }
        routine("update-text") { (_: Interpreter, _: Int) throws(Signal) -> Value in .none }
        routine("update-font") { (_: Interpreter, _: Int) throws(Signal) -> Value in .none }
        routine("update-para") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            // flag the face's para facet as changed (bit 18)
            if case .object(let face) = I.stack[b], case .block(let st) = Face.get(face, "state"), st.length >= 2,
                case .integer(let mask) = st.buf.cells[st.head + 1]
            {
                st.buf.cells[st.head + 1] = .integer(mask | 0x40000)
            }
            return .none
        }
        routine("update-scroller") { (_: Interpreter, _: Int) throws(Signal) -> Value in .none }
        routine("destroy-view") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            try backend.destroyView(I, face: try faceArg(I, I.stack[b]), empty: I.stack[b + 1].isTruthy)
            return .none
        }
        routine("detach-image") { (_: Interpreter, _: Int) throws(Signal) -> Value in .none }
        routine("update-view") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .object(let face):
                if Face.type(face) != "screen" { try backend.updateView(I, face: face) }
            case .block(let faces):
                for cell in Array(faces.buf.cells[faces.head...]) {
                    if case .object(let face) = cell, Face.type(face) != "screen" { try backend.updateView(I, face: face) }
                }
            default:
                throw I.error("script", "invalid-arg", I.stack[b])
            }
            return .none
        }
        routine("refresh-window") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        routine("redraw") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            backend.redraw(I, face: try faceArg(I, I.stack[b]))
            return .unset
        }
        routine("show-window") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .handle(let h) = I.stack[b] { backend.showWindow(I, handle: h.id) }
            return .none
        }
        routine("make-view") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            var parent = 0
            if case .handle(let h) = I.stack[b + 1] { parent = h.id }
            return .handle(HandleObject(id: try backend.makeView(I, face: try faceArg(I, I.stack[b]), parent: parent)))
        }
        routine("draw-image") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            // the block is always validated; rendering onto the image needs a graphics context
            guard case .block(let cmds) = I.stack[b + 1] else { return .unset }
            var parser = DrawParser(I, cmds)
            let ops = try parser.parse()
            if case .image(let img, _) = I.stack[b] { ImageRenderer.draw(ops, onto: img) }
            return .unset
        }
        routine("draw-face") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .object(let face) = I.stack[b], case .block(let cmds) = I.stack[b + 1] else { return .unset }
            if let appKit = backend as? AppKitBackend {
                appKit.drawFace(I, face, cmds)
            } else {
                // no rendering on the test backend, but the block is still checked
                var parser = DrawParser(I, cmds)
                _ = try parser.parse()
            }
            return .unset
        }
        routine("do-event-loop") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            .logic(try backend.doEvents(I, noWait: I.stack[b].isTruthy))
        }
        routine("exit-event-loop") { (_: Interpreter, _: Int) throws(Signal) -> Value in
            backend.exitEventLoop()
            return .unset
        }
        routine("request-font") { (_: Interpreter, _: Int) throws(Signal) -> Value in .none }
        routine("request-file") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let appKit = backend as? AppKitBackend else { return .none }
            var filters: [String] = []
            if case .block(let f) = I.stack[b + 2] { filters = f.buf.cells.compactMap { $0.anyString?.string } }
            return appKit.requestFile(
                title: I.stack[b].anyString?.string, name: I.stack[b + 1].anyString?.string, filters: filters,
                save: I.stack[b + 3].isTruthy, multi: I.stack[b + 4].isTruthy)
        }
        routine("request-dir") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let appKit = backend as? AppKitBackend else { return .none }
            return appKit.requestDir(
                title: I.stack[b].anyString?.string, dir: I.stack[b + 1].anyString?.string, multi: I.stack[b + 4].isTruthy)
        }
        routine("request-color") { (_: Interpreter, _: Int) throws(Signal) -> Value in .none }
        routine("text-box-metrics") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .object(let face) = I.stack[b] else { return .none }
            guard Face.type(face) == "rich-text" else { throw I.error("script", "face-type", Face.get(face, "type")) }
            guard case .string = Face.get(face, "text") else { return .none }
            guard backend is AppKitBackend, case .integer(let type) = I.stack[b + 2] else {
                // the test backend has no text engine: one unit per character, as its size-text
                if case .integer(let type) = I.stack[b + 2] {
                    switch type {
                    case 0, 6: return .point2D(0, 0)
                    case 2: return .float(1)
                    case 3: return .point2D(1, 1)
                    default: return .integer(1)
                    }
                }
                return .none
            }
            return RichText.metrics(I, face, I.stack[b + 1], Int(type))
        }
        routine("set-dark-mode") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        routine("support-dark-mode?") { (_: Interpreter, _: Int) throws(Signal) -> Value in .logic(false) }
        routine("toggle-gpu") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }

        // view.red
        routine("event?") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .event = I.stack[b] { return .logic(true) }
            return .logic(false)
        }
        routine("send-event-os") { (_: Interpreter, _: Int) throws(Signal) -> Value in .logic(false) }
        routine("find-flag?") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let flag = I.stack[b + 1].anyWord else { return .logic(false) }
            switch I.stack[b] {
            case .word(let w): return .logic(Symbols.same(w.sym, flag.sym))
            case .block(let list):
                for cell in list.buf.cells[list.head...] {
                    if let w = cell.anyWord, Symbols.same(w.sym, flag.sym) { return .logic(true) }
                }
                return .logic(false)
            default: return .logic(false)
            }
        }
        // test backend helper: an event built from a type word, a face and flag bits
        routine("make-event-wrapper") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let type = I.stack[b].anyWord else { throw I.error("script", "invalid-arg", I.stack[b]) }
            let e = EventObject(type: type.sym)
            e.face = I.stack[b + 1]
            if case .integer(let bits) = I.stack[b + 2] {
                let u = UInt32(bitPattern: bits)
                e.flags = u & 0xFFFF_0000
                let low = u & 0xFFFF
                e.key = low == 0 ? .none : .char(low)
                e.picked = .int(Int(low == 0 ? 1 : low))
            }
            e.offset = .pair(10, 10)
            return .event(e)
        }

        // the backend's start-up, called from platform.red's `init` as `gui-init self`
        I.defNew("gui-init", "[platform [object!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .object(let platform) = I.stack[b] else { return .none }
            Face.setQuiet(platform, "version", .tuple(backend.version))
            Face.setQuiet(platform, "build", .integer(0))
            Face.setQuiet(platform, "product", .integer(0))
            let font = backend.systemFont()
            let screen = backend.screens()[0]
            let size = "\(Int(Double(screen.width) / screen.scale))x\(Int(Double(screen.height) / screen.scale))"
            _ = try I.run("""
                system/view/metrics/dpi: 72
                system/view/metrics/screen-size: \(size)
                system/view/fonts/system: "\(font.name)"
                system/view/fonts/size: \(font.size)
                extend system/view/metrics/misc [scroller: 17x17]
                """)
            return .none
        }
    }
}
