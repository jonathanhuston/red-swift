import AppKit
import RedCore

/// One parsed Draw command. Parsing is separate from rendering so a Draw block can be validated
/// without a graphics context (the test backend) and rendered by any sink.
/// What a pen or fill-pen paints with.
enum Paint {
    case off
    case color(NSColor)
    /// kind: "linear", "radial" or "diamond"; points and radius are optional explicit geometry.
    case gradient(kind: String, colors: [NSColor], stops: [CGFloat], points: [CGPoint], radius: CGFloat?, spread: String)
    /// A tile drawn by a Draw block. mode: "tile", "flip-x", "flip-y" or "flip-xy".
    case pattern(size: CGSize, crop: CGRect?, mode: String, ops: [DrawOp])
    case bitmap(ImageObject, crop: CGRect?, mode: String)
}

/// One command of the shape sub-dialect; `relative` is the lit-word form.
enum ShapeCmd {
    case move(CGPoint, relative: Bool)
    case line([CGPoint], relative: Bool)
    case hline(CGFloat, relative: Bool)
    case vline(CGFloat, relative: Bool)
    case arc(CGPoint, rx: CGFloat, ry: CGFloat, angle: CGFloat, sweep: Bool, large: Bool, relative: Bool)
    case curve([CGPoint], relative: Bool)
    case curv([CGPoint], relative: Bool)
    case qcurve([CGPoint], relative: Bool)
    case qcurv([CGPoint], relative: Bool)
    case close
}

indirect enum DrawOp {
    case pen(Paint)
    case fillPen(Paint)
    case linePattern([CGFloat])
    case shadow(offset: CGSize, blur: CGFloat, color: NSColor?)
    case shape([ShapeCmd])
    case clipShape([ShapeCmd], [DrawOp]?)
    case invertMatrix
    /// Pen-targeted matrix operations ('pen / 'fill-pen): they move the gradient or pattern, not the shapes.
    case penMatrix(CGAffineTransform)
    case penMatrixSet(CGAffineTransform)
    case penMatrixInvert
    case transform(center: CGPoint?, angle: CGFloat, sx: CGFloat, sy: CGFloat, translate: CGPoint, [DrawOp]?)
    case lineWidth(CGFloat)
    case lineJoin(CGLineJoin)
    case lineCap(CGLineCap)
    case antiAlias(Bool)
    case line([CGPoint])
    case box(CGPoint, CGPoint, CGFloat)
    case circle(CGPoint, CGFloat, CGFloat)
    case ellipse(CGPoint, CGSize)
    case polygon([CGPoint])
    case arc(center: CGPoint, radius: CGSize, begin: CGFloat, sweep: CGFloat, closed: Bool)
    case curve([CGPoint])
    case spline([CGPoint], closed: Bool)
    case text(CGPoint, String)
    /// `text pos <rich-text face>`: a laid-out text box.
    case textBox(CGPoint, Context)
    case font(Context)
    case image(ImageObject, CGPoint?, CGPoint?)
    case push([DrawOp])
    case translate(CGPoint, [DrawOp]?)
    case scale(CGFloat, CGFloat, [DrawOp]?)
    case rotate(CGFloat, CGPoint?, [DrawOp]?)
    case skew(CGFloat, CGFloat, [DrawOp]?)
    case matrix(CGAffineTransform)
    case resetMatrix
    case clip(CGRect, [DrawOp]?)
}

/// Parses the Draw dialect (ported from the grammar in upstream's modules/view/draw.red).
struct DrawParser {
    let I: Interpreter
    let cells: ContiguousArray<Value>
    var pos: Int
    let block: Series

    init(_ I: Interpreter, _ block: Series) {
        self.I = I
        self.block = block
        cells = block.buf.cells
        pos = block.head
    }

    func bad(_ at: Int) -> Signal {
        I.error("script", "invalid-draw", .block(Series(block.buf, Swift.min(at, cells.count))))
    }

    /// The value at `pos`, with words looked up (named colours, variables).
    private func value(_ i: Int) -> Value? {
        guard i < cells.count else { return nil }
        switch cells[i] {
        case .word(let w), .getWord(let w):
            if let v = try? I.get(w), !v.isUnset { return v }
            return cells[i]
        default:
            return cells[i]
        }
    }

    mutating func point() -> CGPoint? {
        guard let v = value(pos) else { return nil }
        switch v {
        case .pair(let x, let y):
            pos += 1
            return CGPoint(x: CGFloat(x), y: CGFloat(y))
        case .point2D(let x, let y):
            pos += 1
            return CGPoint(x: CGFloat(x), y: CGFloat(y))
        default:
            return nil
        }
    }

    mutating func number() -> CGFloat? {
        guard let v = value(pos) else { return nil }
        switch v {
        case .integer(let i):
            pos += 1
            return CGFloat(i)
        case .float(let f), .percent(let f):
            pos += 1
            return CGFloat(f)
        default:
            return nil
        }
    }

    private mutating func color() -> NSColor? {
        guard let v = value(pos) else { return nil }
        switch v {
        case .tuple(let t) where t.count >= 3:
            pos += 1
            let a: CGFloat = t.count >= 4 ? CGFloat(255 - Int(t[3])) / 255 : 1
            return NSColor(srgbRed: CGFloat(t[0]) / 255, green: CGFloat(t[1]) / 255, blue: CGFloat(t[2]) / 255, alpha: a)
        case .issue(let w):
            let hex = Array(w.name.unicodeScalars.map { $0.value })
            guard hex.count == 6 || hex.count == 3, hex.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }) else { return nil }
            func h(_ c: UInt32) -> CGFloat { CGFloat(c <= 57 ? c - 48 : (c <= 70 ? c - 55 : c - 87)) }
            pos += 1
            if hex.count == 3 { return NSColor(srgbRed: h(hex[0]) / 15, green: h(hex[1]) / 15, blue: h(hex[2]) / 15, alpha: 1) }
            return NSColor(
                srgbRed: (h(hex[0]) * 16 + h(hex[1])) / 255, green: (h(hex[2]) * 16 + h(hex[3])) / 255,
                blue: (h(hex[4]) * 16 + h(hex[5])) / 255, alpha: 1)
        default:
            return nil
        }
    }

    mutating func word(_ names: [String]) -> String? {
        guard pos < cells.count, let w = cells[pos].anyWord else { return nil }
        let name = w.name.lowercased()
        guard names.contains(name) else { return nil }
        pos += 1
        return name
    }

    /// `'pen` / `'fill-pen` after a transform word select what it applies to; both are accepted.
    private mutating func penTarget() -> String? {
        guard pos < cells.count, case .litWord(let w) = cells[pos] else { return nil }
        let name = w.name.lowercased()
        guard name == "pen" || name == "fill-pen" else { return nil }
        pos += 1
        return name
    }

    /// A pen specification: off, a colour, or a gradient.
    private mutating func paint(_ start: Int) throws(Signal) -> Paint {
        if word(["off"]) != nil { return .off }
        if let kind = word(["linear", "radial", "diamond"]) {
            var colors: [NSColor] = []
            var stops: [CGFloat] = []
            var points: [CGPoint] = []
            var radius: CGFloat?
            // older form: an offset pair and start/stop numbers come before the colours
            if let v = value(pos), case .pair = v {
                if let p = point() { points.append(p) }
                while colors.isEmpty, let n = number() { if radius == nil { radius = n } }
                radius = nil
            }
            while true {
                if let c = color() {
                    colors.append(c)
                    if let v = value(pos), case .float(let f) = v {
                        pos += 1
                        stops.append(CGFloat(f))
                    } else {
                        stops.append(-1)
                    }
                } else {
                    break
                }
            }
            guard colors.count >= 2 else { throw bad(start) }
            while let p = point() { points.append(p) }
            if let n = number() { radius = n }
            while let p = point() { points.append(p) }
            let spread = word(["pad", "repeat", "reflect"]) ?? "pad"
            // unspecified stops are spread evenly
            for i in stops.indices where stops[i] < 0 {
                stops[i] = colors.count == 1 ? 0 : CGFloat(i) / CGFloat(colors.count - 1)
            }
            return .gradient(kind: kind, colors: colors, stops: stops, points: points, radius: radius, spread: spread)
        }
        if let kind = word(["pattern", "bitmap"]) {
            var size = CGSize.zero
            var image: ImageObject?
            if kind == "pattern" {
                guard let sz = point() else { throw bad(start) }
                size = CGSize(width: sz.x, height: sz.y)
            } else {
                guard let v = value(pos), case .image(let img, _) = v else { throw bad(start) }
                pos += 1
                image = img
                size = CGSize(width: img.width, height: img.height)
            }
            var crop: CGRect?
            if let a = point() {
                let b = point() ?? CGPoint(x: size.width - a.x, y: size.height - a.y)
                crop = CGRect(x: a.x, y: a.y, width: min(b.x, size.width - a.x), height: min(b.y, size.height - a.y))
            }
            let mode = word(["tile", "flip-x", "flip-y", "flip-xy", "clamp"]) ?? "tile"
            if let image { return .bitmap(image, crop: crop, mode: mode) }
            guard let sub = try subBlock() else { throw bad(start) }
            return .pattern(size: size, crop: crop, mode: mode, ops: sub)
        }
        guard let c = color() else { throw bad(start) }
        return .color(c)
    }

    static let commandWords: Set<String> = [
        "pen", "fill-pen", "line-width", "line-join", "line-cap", "line-pattern", "anti-alias", "line", "box", "triangle",
        "polygon", "circle", "ellipse", "arc", "curve", "spline", "text", "font", "image", "push", "translate", "scale",
        "rotate", "skew", "matrix", "reset-matrix", "invert-matrix", "transform", "clip", "shape", "shadow",
    ]

    /// Parses a shape block.
    func shapeCommands(_ block: Series) throws(Signal) -> [ShapeCmd] {
        var p = DrawParser(I, block)
        var out: [ShapeCmd] = []
        while p.pos < p.cells.count {
            let start = p.pos
            let cell = p.cells[p.pos]
            p.pos += 1
            var relative = false
            let name: String
            switch cell {
            case .word(let w): name = w.name.lowercased()
            case .litWord(let w):
                name = w.name.lowercased()
                relative = true
            default: throw p.bad(start)
            }
            switch name {
            case "move":
                guard let pt = p.point() else { throw p.bad(start) }
                out.append(.move(pt, relative: relative))
            case "line":
                var pts: [CGPoint] = []
                while let pt = p.point() { pts.append(pt) }
                guard !pts.isEmpty else { throw p.bad(start) }
                out.append(.line(pts, relative: relative))
            case "hline":
                guard let n = p.number() else { throw p.bad(start) }
                out.append(.hline(n, relative: relative))
            case "vline":
                guard let n = p.number() else { throw p.bad(start) }
                out.append(.vline(n, relative: relative))
            case "arc":
                guard let pt = p.point(), let rx = p.number(), let ry = p.number(), let angle = p.number() else { throw p.bad(start) }
                var sweep = false
                var large = false
                while let flag = p.word(["sweep", "large"]) {
                    if flag == "sweep" { sweep = true } else { large = true }
                }
                out.append(.arc(pt, rx: rx, ry: ry, angle: angle, sweep: sweep, large: large, relative: relative))
            case "curve", "curv", "qcurve", "qcurv":
                var pts: [CGPoint] = []
                while let pt = p.point() { pts.append(pt) }
                guard !pts.isEmpty else { throw p.bad(start) }
                switch name {
                case "curve": out.append(.curve(pts, relative: relative))
                case "curv": out.append(.curv(pts, relative: relative))
                case "qcurve": out.append(.qcurve(pts, relative: relative))
                default: out.append(.qcurv(pts, relative: relative))
                }
            case "close":
                out.append(.close)
            default:
                throw p.bad(start)
            }
        }
        return out
    }

    private mutating func subBlock() throws(Signal) -> [DrawOp]? {
        guard pos < cells.count, case .block(let b) = cells[pos] else { return nil }
        pos += 1
        var p = DrawParser(I, b)
        return try p.parse()
    }

    private mutating func points(min: Int, at start: Int) throws(Signal) -> [CGPoint] {
        var pts: [CGPoint] = []
        while let p = point() { pts.append(p) }
        if pts.count < min { throw bad(start) }
        return pts
    }

    mutating func parse() throws(Signal) -> [DrawOp] {
        var ops: [DrawOp] = []
        while pos < cells.count {
            let start = pos
            let cell = cells[pos]
            pos += 1
            switch cell {
            case .setWord:
                continue  // named positions in the block
            case .block(let b):
                var p = DrawParser(I, b)
                ops.append(contentsOf: try p.parse())
                continue
            case .word(let w):
                switch w.name.lowercased() {
                case "pen":
                    ops.append(.pen(try paint(start)))
                case "fill-pen":
                    ops.append(.fillPen(try paint(start)))
                case "line-pattern":
                    var dashes: [CGFloat] = []
                    while let n = number() { dashes.append(n) }
                    ops.append(.linePattern(dashes))
                case "shadow":
                    if word(["off"]) != nil {
                        ops.append(.shadow(offset: .zero, blur: 0, color: nil))
                        continue
                    }
                    guard let o = point() else { throw bad(start) }
                    let blur = number() ?? 0
                    _ = number()  // spread is not supported by CoreGraphics shadows
                    let c = color() ?? NSColor(white: 0, alpha: 0.5)
                    _ = word(["inset"])
                    ops.append(.shadow(offset: CGSize(width: o.x, height: o.y), blur: blur, color: c))
                case "shape":
                    guard pos < cells.count, case .block(let b) = cells[pos] else { throw bad(start) }
                    pos += 1
                    ops.append(.shape(try shapeCommands(b)))
                case "invert-matrix":
                    ops.append(penTarget() != nil ? .penMatrixInvert : .invertMatrix)
                case "transform":
                    let target = penTarget()
                    // [center] angle scale-x scale-y translation
                    var center: CGPoint?
                    if let v = value(pos), case .pair = v, let v2 = value(pos + 1), Numeric.double(v2) != nil { center = point() }
                    guard let angle = number(), let sx = number(), let sy = number(), let t = point() else { throw bad(start) }
                    if target != nil {
                        var m = CGAffineTransform(translationX: t.x, y: t.y)
                        m = m.rotated(by: angle * .pi / 180).scaledBy(x: sx, y: sy)
                        ops.append(.penMatrix(m))
                        continue
                    }
                    ops.append(.transform(center: center, angle: angle, sx: sx, sy: sy, translate: t, try subBlock()))
                case "line-width":
                    guard let n = number() else { throw bad(start) }
                    ops.append(.lineWidth(n))
                case "line-join":
                    guard let j = word(["miter", "round", "bevel", "miter-bevel"]) else { throw bad(start) }
                    ops.append(.lineJoin(j == "round" ? .round : (j == "bevel" ? .bevel : .miter)))
                case "line-cap":
                    guard let c = word(["flat", "square", "round"]) else { throw bad(start) }
                    ops.append(.lineCap(c == "round" ? .round : (c == "square" ? .square : .butt)))
                case "anti-alias":
                    guard let v = value(pos), case .logic(let on) = v else {
                        guard let s = word(["on", "off"]) else { throw bad(start) }
                        ops.append(.antiAlias(s == "on"))
                        continue
                    }
                    pos += 1
                    ops.append(.antiAlias(on))
                case "line":
                    ops.append(.line(try points(min: 2, at: start)))
                case "box":
                    guard let a = point(), let b = point() else { throw bad(start) }
                    ops.append(.box(a, b, number() ?? 0))
                case "triangle":
                    let pts = try points(min: 3, at: start)
                    if pts.count != 3 { throw bad(start) }
                    ops.append(.polygon(pts))
                case "polygon":
                    ops.append(.polygon(try points(min: 3, at: start)))
                case "circle":
                    guard let c = point(), let r = number() else { throw bad(start) }
                    ops.append(.circle(c, r, number() ?? r))
                case "ellipse":
                    guard let o = point(), let s = point() else { throw bad(start) }
                    ops.append(.ellipse(o, CGSize(width: s.x, height: s.y)))
                case "arc":
                    guard let c = point(), let r = point(), let begin = number(), let sweep = number() else { throw bad(start) }
                    let closed = word(["closed"]) != nil
                    ops.append(.arc(center: c, radius: CGSize(width: r.x, height: r.y), begin: begin, sweep: sweep, closed: closed))
                case "curve":
                    let pts = try points(min: 3, at: start)
                    if pts.count > 4 { throw bad(start) }
                    ops.append(.curve(pts))
                case "spline":
                    let pts = try points(min: 2, at: start)
                    ops.append(.spline(pts, closed: word(["closed"]) != nil))
                case "text":
                    guard let p = point(), let v = value(pos) else { throw bad(start) }
                    if case .object(let box) = v {
                        pos += 1
                        ops.append(.textBox(p, box))
                        continue
                    }
                    guard let s = v.anyString else { throw bad(start) }
                    pos += 1
                    ops.append(.text(p, s.string))
                case "font":
                    guard let v = value(pos), case .object(let f) = v else { throw bad(start) }
                    pos += 1
                    ops.append(.font(f))
                case "image":
                    guard let v = value(pos), case .image(let img, _) = v else { throw bad(start) }
                    pos += 1
                    let a = point()
                    let b = a == nil ? nil : point()
                    ops.append(.image(img, a, b))
                case "push":
                    guard let sub = try subBlock() else { throw bad(start) }
                    ops.append(.push(sub))
                case "translate":
                    let target = penTarget()
                    guard let p = point() else { throw bad(start) }
                    if target != nil {
                        ops.append(.penMatrix(CGAffineTransform(translationX: p.x, y: p.y)))
                        continue
                    }
                    ops.append(.translate(p, try subBlock()))
                case "scale":
                    let target = penTarget()
                    guard let sx = number(), let sy = number() else { throw bad(start) }
                    if target != nil {
                        ops.append(.penMatrix(CGAffineTransform(scaleX: sx, y: sy)))
                        continue
                    }
                    ops.append(.scale(sx, sy, try subBlock()))
                case "rotate":
                    let target = penTarget()
                    guard let a = number() else { throw bad(start) }
                    let c = point()
                    if target != nil {
                        ops.append(.penMatrix(CGAffineTransform(rotationAngle: a * .pi / 180)))
                        continue
                    }
                    ops.append(.rotate(a, c, try subBlock()))
                case "skew":
                    let target = penTarget()
                    guard let sx = number() else { throw bad(start) }
                    let sy = number() ?? 0
                    if target != nil {
                        ops.append(.penMatrix(CGAffineTransform(a: 1, b: tan(sy * .pi / 180), c: tan(sx * .pi / 180), d: 1, tx: 0, ty: 0)))
                        continue
                    }
                    ops.append(.skew(sx, sy, try subBlock()))
                case "matrix":
                    let target = penTarget()
                    guard pos < cells.count, case .block(let m) = cells[pos] else { throw bad(start) }
                    pos += 1
                    let n = m.buf.cells[m.head...].compactMap { Numeric.double($0) }
                    guard n.count == 6 else { throw bad(start) }
                    let t = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
                    ops.append(target != nil ? .penMatrix(t) : .matrix(t))
                case "reset-matrix":
                    ops.append(penTarget() != nil ? .penMatrixSet(.identity) : .resetMatrix)
                case "clip":
                    if pos < cells.count, case .block(let sb) = cells[pos] {
                        // clip to a shape
                        pos += 1
                        let cmds = try shapeCommands(sb)
                        _ = word(["replace", "intersect", "union", "xor", "exclude"])
                        ops.append(.clipShape(cmds, try subBlock()))
                        continue
                    }
                    guard let a = point(), let b = point() else { throw bad(start) }
                    let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                    _ = word(["replace", "intersect", "union", "xor", "exclude"])
                    ops.append(.clip(rect, try subBlock()))
                default:
                    throw bad(start)
                }
            default:
                throw bad(start)
            }
        }
        return ops
    }
}

/// Renders parsed Draw commands with CoreGraphics. The context is expected to be flipped
/// (origin top-left), as in a face's view.
struct DrawState {
    var pen: Paint = .color(.black)
    var fill: Paint = .off
    var font: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    var fontColor: NSColor?
    /// Underline / strike-through from the font's style.
    var fontDecorations: [NSAttributedString.Key: Any] = [:]
    /// The transform applied to gradient and pattern pens (set by the 'pen / 'fill-pen forms).
    var penMatrix: CGAffineTransform = .identity
}

enum DrawRenderer {
    /// Parses and renders a face's draw block; errors are reported once to the console.
    /// `ink` is the pen a block starts with: black, as in Red, unless the face sits on the
    /// system's own background (see `AppKitBackend.ink`).
    static func render(_ I: Interpreter, _ cmds: Series, in ctx: CGContext, size: CGSize, ink: NSColor = .black) {
        var parser = DrawParser(I, cmds)
        let ops: [DrawOp]
        do {
            ops = try parser.parse()
        } catch {
            if case .failed(let text) = I.outcome(of: error, resetStack: false) { print(text) }
            return
        }
        ctx.saveGState()
        // half-pixel offset so one-point lines land on pixel centres, as upstream
        ctx.translateBy(x: 0.5, y: 0.5)
        ctx.setLineWidth(1)
        var state = DrawState()
        state.pen = .color(ink)
        run(ops, ctx, &state, base: ctx.ctm)
        ctx.restoreGState()
    }

    private static func penColor(_ p: Paint) -> NSColor? {
        if case .color(let c) = p { return c }
        return nil
    }

    private static func isOff(_ p: Paint) -> Bool {
        if case .off = p { return true }
        return false
    }

    /// Fills the current clip region with a gradient laid over `box`.
    private static func drawGradient(
        _ ctx: CGContext, kind: String, colors: [NSColor], stops: [CGFloat], points: [CGPoint], radius: CGFloat?,
        spread: String, box: CGRect, matrix: CGAffineTransform
    ) {
        let space = CGColorSpaceCreateDeviceRGB()
        var colors = colors, stops = stops
        if let first = stops.first, first > 0 {
            colors.insert(colors[0], at: 0)
            stops.insert(0, at: 0)
        }
        guard let gradient = CGGradient(colorsSpace: space, colors: colors.map { $0.cgColor } as CFArray, locations: stops) else { return }
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        if kind == "linear" {
            // as upstream: the pen matrix moves the two end points
            let a = (points.count >= 2 ? points[0] : CGPoint(x: box.minX, y: box.midY)).applying(matrix)
            let b = (points.count >= 2 ? points[1] : CGPoint(x: box.maxX, y: box.midY)).applying(matrix)
            ctx.drawLinearGradient(gradient, start: a, end: b, options: options)
        } else {
            // diamond is drawn as radial
            let center = points.first ?? CGPoint(x: box.midX, y: box.midY)
            let r = radius ?? max(box.width, box.height) / 2
            let focal = points.count >= 2 ? points[1] : center
            ctx.concatenate(matrix)
            ctx.drawRadialGradient(gradient, startCenter: focal, startRadius: 0, endCenter: center, endRadius: r, options: options)
        }
    }

    /// The tile image of a pattern or bitmap pen, already arranged for its flip mode.
    private static func tile(_ paint: Paint) -> CGImage? {
        var base: CGImage?
        var mode = "tile"
        switch paint {
        case .pattern(let size, let crop, let m, let ops):
            mode = m
            guard size.width.isFinite, size.height.isFinite, size.width <= 8192, size.height <= 8192 else { return nil }
            let w = Int(size.width.rounded()), h = Int(size.height.rounded())
            guard w > 0, h > 0 else { return nil }
            let img = ImageObject(width: w, height: h)
            ImageRenderer.draw(ops, onto: img)
            base = ImageSupport.cgImage(img)
            if let crop, let b = base { base = b.cropping(to: crop) }
        case .bitmap(let img, let crop, let m):
            mode = m
            base = ImageSupport.cgImage(img)
            if let crop, let b = base { base = b.cropping(to: crop) }
        default:
            return nil
        }
        guard let base else { return nil }
        let fx = mode == "flip-x" || mode == "flip-xy"
        let fy = mode == "flip-y" || mode == "flip-xy"
        let w = base.width, h = base.height
        let tw = fx ? w * 2 : w, th = fy ? h * 2 : h
        guard let ctx = CGContext(
            data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: tw * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        // The tile is drawn into a flipped context later, so it is stored upside down here:
        // row 0 of the cell ends at the bottom of the bitmap.
        func cell(_ col: Int, _ row: Int, _ mx: Bool, _ my: Bool) {
            ctx.saveGState()
            // bitmap y is up; the cell's rows are placed from the bottom (flipped storage)
            ctx.translateBy(x: CGFloat(col * w), y: CGFloat(row * h))
            ctx.translateBy(x: mx ? CGFloat(w) : 0, y: my ? 0 : CGFloat(h))
            ctx.scaleBy(x: mx ? -1 : 1, y: my ? 1 : -1)
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
            ctx.restoreGState()
        }
        cell(0, 0, false, false)
        if fx { cell(1, 0, true, false) }
        if fy { cell(0, 1, false, true) }
        if fx && fy { cell(1, 1, true, true) }
        return ctx.makeImage()
    }

    /// Fills the current clip region with one paint.
    private static func fillClip(_ ctx: CGContext, _ paint: Paint, box: CGRect, matrix: CGAffineTransform) {
        switch paint {
        case .off, .color: break
        case .gradient(let kind, let colors, let stops, let points, let radius, let spread):
            drawGradient(ctx, kind: kind, colors: colors, stops: stops, points: points, radius: radius, spread: spread, box: box, matrix: matrix)
        case .pattern, .bitmap:
            guard let image = tile(paint) else { return }
            ctx.concatenate(matrix)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), byTiling: true)
        }
    }

    /// Fills (when closed) and strokes a path with the current pens.
    private static func paintPath(_ ctx: CGContext, _ path: CGPath, _ state: DrawState, closed: Bool) {
        if closed {
            switch state.fill {
            case .off: break
            case .color(let c):
                ctx.addPath(path)
                ctx.setFillColor(c.cgColor)
                ctx.fillPath()
            default:
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                fillClip(ctx, state.fill, box: path.boundingBoxOfPath, matrix: state.penMatrix)
                ctx.restoreGState()
            }
        }
        switch state.pen {
        case .off: break
        case .color(let c):
            ctx.addPath(path)
            ctx.setStrokeColor(c.cgColor)
            ctx.strokePath()
        default:
            ctx.saveGState()
            ctx.addPath(path)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            fillClip(ctx, state.pen, box: path.boundingBoxOfPath, matrix: state.penMatrix)
            ctx.restoreGState()
        }
    }

    /// Builds a path from shape commands (SVG-like, with relative forms).
    static func shapePath(_ cmds: [ShapeCmd]) -> CGPath {
        let path = CGMutablePath()
        var cur = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        func abs(_ p: CGPoint, _ rel: Bool) -> CGPoint { rel ? CGPoint(x: cur.x + p.x, y: cur.y + p.y) : p }
        for cmd in cmds {
            switch cmd {
            case .move(let p, let rel):
                cur = abs(p, rel)
                start = cur
                path.move(to: cur)
                lastControl = nil
            case .line(let pts, let rel):
                for p in pts {
                    cur = abs(p, rel)
                    path.addLine(to: cur)
                }
                lastControl = nil
            case .hline(let n, let rel):
                cur = CGPoint(x: rel ? cur.x + n : n, y: cur.y)
                path.addLine(to: cur)
                lastControl = nil
            case .vline(let n, let rel):
                cur = CGPoint(x: cur.x, y: rel ? cur.y + n : n)
                path.addLine(to: cur)
                lastControl = nil
            case .arc(let p, let rx, let ry, let angle, let sweep, let large, let rel):
                let end = abs(p, rel)
                addArc(path, from: cur, to: end, rx: rx, ry: ry, rotation: angle * .pi / 180, large: large, sweep: sweep)
                cur = end
                lastControl = nil
            case .curve(let pts, let rel):
                var i = 0
                while i + 2 < pts.count {
                    let c1 = abs(pts[i], rel), c2 = abs(pts[i + 1], rel), e = abs(pts[i + 2], rel)
                    path.addCurve(to: e, control1: c1, control2: c2)
                    lastControl = c2
                    cur = e
                    i += 3
                }
            case .curv(let pts, let rel):
                var i = 0
                while i + 1 < pts.count {
                    let c1 = lastControl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                    let c2 = abs(pts[i], rel), e = abs(pts[i + 1], rel)
                    path.addCurve(to: e, control1: c1, control2: c2)
                    lastControl = c2
                    cur = e
                    i += 2
                }
            case .qcurve(let pts, let rel):
                var i = 0
                while i + 1 < pts.count {
                    let c = abs(pts[i], rel), e = abs(pts[i + 1], rel)
                    path.addQuadCurve(to: e, control: c)
                    lastControl = c
                    cur = e
                    i += 2
                }
            case .qcurv(let pts, let rel):
                for p in pts {
                    let c = lastControl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                    let e = abs(p, rel)
                    path.addQuadCurve(to: e, control: c)
                    lastControl = c
                    cur = e
                }
            case .close:
                path.closeSubpath()
                cur = start
                lastControl = nil
            }
        }
        return path
    }

    /// An SVG-style elliptical arc between two points, added as Bézier segments.
    private static func addArc(_ path: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx: CGFloat, ry: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = Swift.abs(rx), ry = Swift.abs(ry)
        if rx == 0 || ry == 0 || p0 == p1 {
            path.addLine(to: p1)
            return
        }
        let cosR = cos(rotation), sinR = sin(rotation)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosR * dx + sinR * dy, y1 = -sinR * dx + cosR * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1 / ry, cyp = -coef * ry * x1 / rx
        let cx = cosR * cxp - sinR * cyp + (p0.x + p1.x) / 2
        let cy = sinR * cxp + cosR * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            var a = acos(max(-1, min(1, dot / len)))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let theta = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        var t = CGAffineTransform(translationX: cx, y: cy)
        t = t.rotated(by: rotation)
        t = t.scaledBy(x: rx, y: ry)
        path.addArc(center: .zero, radius: 1, startAngle: theta, endAngle: theta + delta, clockwise: delta < 0, transform: t)
    }

    private static func scoped(_ sub: [DrawOp]?, _ ctx: CGContext, _ state: inout DrawState, base: CGAffineTransform, _ change: () -> Void) {
        if let sub {
            ctx.saveGState()
            change()
            var inner = state
            run(sub, ctx, &inner, base: base)
            ctx.restoreGState()
        } else {
            change()
        }
    }

    static func run(_ ops: [DrawOp], _ ctx: CGContext, _ state: inout DrawState, base: CGAffineTransform) {
        for op in ops {
            switch op {
            case .pen(let p):
                state.pen = p
                state.penMatrix = .identity
            case .fillPen(let p):
                state.fill = p
                state.penMatrix = .identity
            case .penMatrix(let m): state.penMatrix = m.concatenating(state.penMatrix)
            case .penMatrixSet(let m): state.penMatrix = m
            case .penMatrixInvert: state.penMatrix = state.penMatrix.inverted()
            case .lineWidth(let w): ctx.setLineWidth(w)
            case .lineJoin(let j): ctx.setLineJoin(j)
            case .lineCap(let c): ctx.setLineCap(c)
            case .linePattern(let dashes): ctx.setLineDash(phase: 0, lengths: dashes)
            case .antiAlias(let on): ctx.setShouldAntialias(on)
            case .shadow(let offset, let blur, let color):
                if let color {
                    ctx.setShadow(offset: offset, blur: blur, color: color.cgColor)
                } else {
                    ctx.setShadow(offset: .zero, blur: 0, color: nil)
                }
            case .line(let pts):
                let path = CGMutablePath()
                path.addLines(between: pts)
                paintPath(ctx, path, state, closed: false)
            case .box(let a, let b, let radius):
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                let path = CGMutablePath()
                if radius > 0 {
                    let r = min(radius, min(rect.width, rect.height) / 2)
                    path.addRoundedRect(in: rect, cornerWidth: r, cornerHeight: r)
                } else {
                    path.addRect(rect)
                }
                paintPath(ctx, path, state, closed: true)
            case .circle(let c, let rx, let ry):
                let path = CGMutablePath()
                path.addEllipse(in: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2))
                paintPath(ctx, path, state, closed: true)
            case .ellipse(let o, let s):
                let path = CGMutablePath()
                path.addEllipse(in: CGRect(origin: o, size: s))
                paintPath(ctx, path, state, closed: true)
            case .polygon(let pts):
                let path = CGMutablePath()
                path.addLines(between: pts)
                path.closeSubpath()
                paintPath(ctx, path, state, closed: true)
            case .arc(let center, let radius, let begin, let sweep, let closed):
                let path = CGMutablePath()
                var t = CGAffineTransform(translationX: center.x, y: center.y)
                t = t.scaledBy(x: radius.width, y: radius.height)
                let start = begin * .pi / 180
                let end = (begin + sweep) * .pi / 180
                if closed { path.move(to: .zero, transform: t) }
                // the context is flipped, so "clockwise: false" sweeps clockwise on screen
                path.addArc(center: .zero, radius: 1, startAngle: start, endAngle: end, clockwise: sweep < 0, transform: t)
                if closed { path.closeSubpath() }
                paintPath(ctx, path, state, closed: closed)
            case .curve(let pts):
                let path = CGMutablePath()
                path.move(to: pts[0])
                if pts.count == 3 {
                    path.addQuadCurve(to: pts[2], control: pts[1])
                } else {
                    path.addCurve(to: pts[3], control1: pts[1], control2: pts[2])
                }
                paintPath(ctx, path, state, closed: false)
            case .spline(let pts, let closed):
                // Catmull-Rom through the points
                let path = CGMutablePath()
                let n = pts.count
                func p(_ i: Int) -> CGPoint { closed ? pts[(i + n) % n] : pts[min(max(i, 0), n - 1)] }
                path.move(to: pts[0])
                let last = closed ? n : n - 1
                for i in 0..<last {
                    let p0 = p(i - 1), p1 = p(i), p2 = p(i + 1), p3 = p(i + 2)
                    let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                    let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                    path.addCurve(to: p2, control1: c1, control2: c2)
                }
                if closed { path.closeSubpath() }
                paintPath(ctx, path, state, closed: closed)
            case .shape(let cmds):
                paintPath(ctx, shapePath(cmds), state, closed: true)
            case .clipShape(let cmds, let sub):
                scoped(sub, ctx, &state, base: base) {
                    ctx.addPath(shapePath(cmds))
                    ctx.clip()
                }
            case .invertMatrix:
                let m = ctx.ctm
                ctx.concatenate(m.inverted())
                ctx.concatenate(m.inverted())
            case .transform(let center, let angle, let sx, let sy, let translate, let sub):
                scoped(sub, ctx, &state, base: base) {
                    ctx.translateBy(x: translate.x, y: translate.y)
                    if let c = center { ctx.translateBy(x: c.x, y: c.y) }
                    ctx.rotate(by: angle * .pi / 180)
                    ctx.scaleBy(x: sx, y: sy)
                    if let c = center { ctx.translateBy(x: -c.x, y: -c.y) }
                }
            case .text(let p, let s):
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: state.font, .foregroundColor: state.fontColor ?? penColor(state.pen) ?? NSColor.black,
                ]
                attrs.merge(state.fontDecorations) { _, new in new }
                NSAttributedString(string: s, attributes: attrs).draw(at: p)
            case .textBox(let p, let face):
                RichText.draw(RichText.build(nil, face, defaultColor: penColor(state.pen)), at: p)
            case .font(let f):
                state.font = FontSupport.font(f, defaultSize: NSFont.systemFontSize)
                state.fontDecorations = FontSupport.decorations(f)
                if case .tuple(let t) = Face.get(f, "color"), t.count >= 3 {
                    state.fontColor = NSColor(srgbRed: CGFloat(t[0]) / 255, green: CGFloat(t[1]) / 255, blue: CGFloat(t[2]) / 255, alpha: 1)
                }
            case .image(let img, let a, let b):
                guard let cg = ImageSupport.cgImage(img) else { break }
                let origin = a ?? .zero
                var rect = CGRect(x: origin.x, y: origin.y, width: CGFloat(img.width), height: CGFloat(img.height))
                if let b { rect = CGRect(x: min(origin.x, b.x), y: min(origin.y, b.y), width: abs(b.x - origin.x), height: abs(b.y - origin.y)) }
                // images are stored top-down; flip locally so they are not drawn upside down
                ctx.saveGState()
                ctx.translateBy(x: rect.minX, y: rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
                ctx.restoreGState()
            case .push(let sub):
                ctx.saveGState()
                var inner = state
                run(sub, ctx, &inner, base: base)
                ctx.restoreGState()
            case .translate(let p, let sub):
                scoped(sub, ctx, &state, base: base) { ctx.translateBy(x: p.x, y: p.y) }
            case .scale(let sx, let sy, let sub):
                scoped(sub, ctx, &state, base: base) { ctx.scaleBy(x: sx, y: sy) }
            case .rotate(let angle, let center, let sub):
                scoped(sub, ctx, &state, base: base) {
                    if let c = center { ctx.translateBy(x: c.x, y: c.y) }
                    ctx.rotate(by: angle * .pi / 180)
                    if let c = center { ctx.translateBy(x: -c.x, y: -c.y) }
                }
            case .skew(let sx, let sy, let sub):
                scoped(sub, ctx, &state, base: base) {
                    ctx.concatenate(CGAffineTransform(a: 1, b: tan(sy * .pi / 180), c: tan(sx * .pi / 180), d: 1, tx: 0, ty: 0))
                }
            case .matrix(let m):
                ctx.concatenate(m)
            case .resetMatrix:
                ctx.concatenate(ctx.ctm.inverted())
                ctx.concatenate(base)
            case .clip(let rect, let sub):
                scoped(sub, ctx, &state, base: base) { ctx.clip(to: rect) }
            }
        }
    }
}

enum ImageSupport {
    static func cgImage(_ img: ImageObject) -> CGImage? {
        guard img.width > 0, img.height > 0 else { return nil }
        let data = Data(img.pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: img.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Draws parsed commands onto an `image!` value's pixels.
enum ImageRenderer {
    static func draw(_ ops: [DrawOp], onto img: ImageObject) {
        guard img.width > 0, img.height > 0 else { return }
        let bytesPerRow = img.width * 4
        var pixels = [UInt8](img.pixels)
        pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            // top-left origin, like a face
            ctx.translateBy(x: 0, y: CGFloat(img.height))
            ctx.scaleBy(x: 1, y: -1)
            let graphics = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            ctx.setLineWidth(1)
            var state = DrawState()
            DrawRenderer.run(ops, ctx, &state, base: ctx.ctm)
            NSGraphicsContext.restoreGraphicsState()
        }
        img.pixels = ContiguousArray(pixels)
    }
}

/// Builds an NSFont from a font! object (name, size, style, weight), as upstream's macOS font.reds.
enum FontSupport {
    static func styles(_ f: Context) -> [String] {
        switch Face.get(f, "style") {
        case .word(let w): return [w.name.lowercased()]
        case .block(let b): return b.buf.cells.compactMap { $0.anyWord?.name.lowercased() }
        default: return []
        }
    }

    /// The text attributes for the `underline` and `strike` styles.
    static func decorations(_ f: Context) -> [NSAttributedString.Key: Any] {
        let styles = styles(f)
        var out: [NSAttributedString.Key: Any] = [:]
        if styles.contains("underline") { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if styles.contains("strike") { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return out
    }

    /// NSFontWeightTrait value of a weight from 100 to 900.
    static func traitWeight(_ weight: Int) -> CGFloat {
        switch (weight + 50) / 100 {
        case 0, 1: return -0.8
        case 2: return -0.6
        case 3: return -0.4
        case 4: return 0
        case 5: return 0.23
        case 6: return 0.3
        case 7: return 0.4
        case 8: return 0.56
        default: return 0.62
        }
    }

    static func font(_ f: Context, defaultSize: CGFloat) -> NSFont {
        var size = defaultSize
        if let n = Numeric.double(Face.get(f, "size")) { size = CGFloat(n) * 94 / 72 }
        let styles = styles(f)
        var weight = 0
        if f.find(Symbols.intern("weight")) >= 0, let w = Numeric.int32(Face.get(f, "weight")) { weight = Int(w) }
        var traits: NSFontDescriptor.SymbolicTraits = []
        // a weight replaces `bold`
        if styles.contains("bold") && weight <= 0 { traits.insert(.bold) }
        if styles.contains("italic") { traits.insert(.italic) }
        var base = NSFont.systemFont(ofSize: size)
        var named = false
        if let name = Face.get(f, "name").anyString?.string,
            let found = NSFont(name: name, size: size) ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size)
        {
            base = found
            named = true
        }
        if weight > 0 {
            if named, let family = base.familyName {
                // the family's face closest to the weight
                var t: [NSFontDescriptor.TraitKey: Any] = [.weight: traitWeight(weight)]
                if traits.contains(.italic) { t[.symbolic] = NSFontDescriptor.SymbolicTraits.italic.rawValue }
                let d = NSFontDescriptor(fontAttributes: [.family: family, .traits: t])
                if let w = NSFont(descriptor: d, size: size) { return w }
            } else {
                base = NSFont.systemFont(ofSize: size, weight: NSFont.Weight(traitWeight(weight)))
            }
        }
        if !traits.isEmpty {
            let d = base.fontDescriptor.withSymbolicTraits(traits)
            base = NSFont(descriptor: d, size: size) ?? base
        }
        return base
    }
}
