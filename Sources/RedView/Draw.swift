import AppKit
import RedCore

/// One parsed Draw command. Parsing is separate from rendering so a Draw block can be validated
/// without a graphics context (the test backend) and rendered by any sink.
indirect enum DrawOp {
    case pen(NSColor?)
    case fillPen(NSColor?)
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

    private mutating func point() -> CGPoint? {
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

    private mutating func number() -> CGFloat? {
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

    private mutating func word(_ names: [String]) -> String? {
        guard pos < cells.count, let w = cells[pos].anyWord else { return nil }
        let name = w.name.lowercased()
        guard names.contains(name) else { return nil }
        pos += 1
        return name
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
                    if word(["off"]) != nil { ops.append(.pen(nil)); continue }
                    guard let c = color() else { throw bad(start) }
                    ops.append(.pen(c))
                case "fill-pen":
                    if word(["off"]) != nil { ops.append(.fillPen(nil)); continue }
                    guard let c = color() else { throw bad(start) }
                    ops.append(.fillPen(c))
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
                    guard let p = point(), let v = value(pos), let s = v.anyString else { throw bad(start) }
                    pos += 1
                    ops.append(.text(p, s.string))
                case "font":
                    guard let v = value(pos), case .object(let f) = v else { throw bad(start) }
                    pos += 1
                    ops.append(.font(f))
                case "image":
                    guard let v = value(pos), case .image(let img) = v else { throw bad(start) }
                    pos += 1
                    let a = point()
                    let b = a == nil ? nil : point()
                    ops.append(.image(img, a, b))
                case "push":
                    guard let sub = try subBlock() else { throw bad(start) }
                    ops.append(.push(sub))
                case "translate":
                    guard let p = point() else { throw bad(start) }
                    ops.append(.translate(p, try subBlock()))
                case "scale":
                    guard let sx = number(), let sy = number() else { throw bad(start) }
                    ops.append(.scale(sx, sy, try subBlock()))
                case "rotate":
                    guard let a = number() else { throw bad(start) }
                    let c = point()
                    ops.append(.rotate(a, c, try subBlock()))
                case "skew":
                    guard let sx = number() else { throw bad(start) }
                    ops.append(.skew(sx, number() ?? 0, try subBlock()))
                case "matrix":
                    guard pos < cells.count, case .block(let m) = cells[pos] else { throw bad(start) }
                    pos += 1
                    let n = m.buf.cells[m.head...].compactMap { Numeric.double($0) }
                    guard n.count == 6 else { throw bad(start) }
                    ops.append(.matrix(CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])))
                case "reset-matrix":
                    ops.append(.resetMatrix)
                case "clip":
                    guard let a = point(), let b = point() else { throw bad(start) }
                    let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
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
    var pen: NSColor? = .black
    var fill: NSColor?
    var font: NSFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    var fontColor: NSColor?
}

enum DrawRenderer {
    /// Parses and renders a face's draw block; errors are reported once to the console.
    static func render(_ I: Interpreter, _ cmds: Series, in ctx: CGContext, size: CGSize) {
        var parser = DrawParser(I, cmds)
        let ops: [DrawOp]
        do {
            ops = try parser.parse()
        } catch {
            if case .failed(let text) = I.outcome(of: error) { print(text) }
            return
        }
        ctx.saveGState()
        // half-pixel offset so one-point lines land on pixel centres, as upstream
        ctx.translateBy(x: 0.5, y: 0.5)
        ctx.setLineWidth(1)
        var state = DrawState()
        run(ops, ctx, &state, base: ctx.ctm)
        ctx.restoreGState()
    }

    private static func paintPath(_ ctx: CGContext, _ state: DrawState, closed: Bool) {
        let fill = closed ? state.fill : nil
        if let fill, let pen = state.pen {
            ctx.setFillColor(fill.cgColor)
            ctx.setStrokeColor(pen.cgColor)
            ctx.drawPath(using: .fillStroke)
        } else if let fill {
            ctx.setFillColor(fill.cgColor)
            ctx.fillPath()
        } else if let pen = state.pen {
            ctx.setStrokeColor(pen.cgColor)
            ctx.strokePath()
        } else {
            ctx.beginPath()
        }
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
            case .pen(let c): state.pen = c
            case .fillPen(let c): state.fill = c
            case .lineWidth(let w): ctx.setLineWidth(w)
            case .lineJoin(let j): ctx.setLineJoin(j)
            case .lineCap(let c): ctx.setLineCap(c)
            case .antiAlias(let on): ctx.setShouldAntialias(on)
            case .line(let pts):
                ctx.beginPath()
                ctx.addLines(between: pts)
                paintPath(ctx, state, closed: false)
            case .box(let a, let b, let radius):
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                ctx.beginPath()
                if radius > 0 {
                    let r = min(radius, min(rect.width, rect.height) / 2)
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
                } else {
                    ctx.addRect(rect)
                }
                paintPath(ctx, state, closed: true)
            case .circle(let c, let rx, let ry):
                ctx.beginPath()
                ctx.addEllipse(in: CGRect(x: c.x - rx, y: c.y - ry, width: rx * 2, height: ry * 2))
                paintPath(ctx, state, closed: true)
            case .ellipse(let o, let s):
                ctx.beginPath()
                ctx.addEllipse(in: CGRect(origin: o, size: s))
                paintPath(ctx, state, closed: true)
            case .polygon(let pts):
                ctx.beginPath()
                ctx.addLines(between: pts)
                ctx.closePath()
                paintPath(ctx, state, closed: true)
            case .arc(let center, let radius, let begin, let sweep, let closed):
                ctx.beginPath()
                ctx.saveGState()
                ctx.translateBy(x: center.x, y: center.y)
                ctx.scaleBy(x: radius.width, y: radius.height)
                let start = begin * .pi / 180
                let end = (begin + sweep) * .pi / 180
                if closed { ctx.move(to: .zero) }
                // the context is flipped, so "clockwise: false" sweeps clockwise on screen
                ctx.addArc(center: .zero, radius: 1, startAngle: start, endAngle: end, clockwise: sweep < 0)
                if closed { ctx.closePath() }
                ctx.restoreGState()
                paintPath(ctx, state, closed: closed)
            case .curve(let pts):
                ctx.beginPath()
                ctx.move(to: pts[0])
                if pts.count == 3 {
                    ctx.addQuadCurve(to: pts[2], control: pts[1])
                } else {
                    ctx.addCurve(to: pts[3], control1: pts[1], control2: pts[2])
                }
                paintPath(ctx, state, closed: false)
            case .spline(let pts, let closed):
                // Catmull-Rom through the points
                ctx.beginPath()
                let n = pts.count
                func p(_ i: Int) -> CGPoint { closed ? pts[(i + n) % n] : pts[min(max(i, 0), n - 1)] }
                ctx.move(to: pts[0])
                let last = closed ? n : n - 1
                for i in 0..<last {
                    let p0 = p(i - 1), p1 = p(i), p2 = p(i + 1), p3 = p(i + 2)
                    let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                    let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                    ctx.addCurve(to: p2, control1: c1, control2: c2)
                }
                if closed { ctx.closePath() }
                paintPath(ctx, state, closed: closed)
            case .text(let p, let s):
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: state.font, .foregroundColor: state.fontColor ?? state.pen ?? NSColor.black,
                ]
                NSAttributedString(string: s, attributes: attrs).draw(at: p)
            case .font(let f):
                var size = NSFont.systemFontSize
                if let n = Numeric.double(Face.get(f, "size")) { size = CGFloat(n) * 94 / 72 }
                var font = NSFont.systemFont(ofSize: size)
                if let name = Face.get(f, "name").anyString?.string, let named = NSFont(name: name, size: size) { font = named }
                var styles: [String] = []
                switch Face.get(f, "style") {
                case .word(let w): styles = [w.name.lowercased()]
                case .block(let b): styles = b.buf.cells.compactMap { $0.anyWord?.name.lowercased() }
                default: break
                }
                var traits: NSFontDescriptor.SymbolicTraits = []
                if styles.contains("bold") { traits.insert(.bold) }
                if styles.contains("italic") { traits.insert(.italic) }
                if !traits.isEmpty { font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: size) ?? font }
                state.font = font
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
