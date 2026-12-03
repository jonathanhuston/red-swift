import CoreGraphics
import Foundation
import ImageIO

/// `image!` behaviour, following upstream's runtime/datatypes/image.reds. Pixels are stored
/// RGBA with A = 255 for opaque; Red-level tuples carry the inverse (0 = opaque).
enum ImageOps {
    /// upstream get-position: the pixel offset for an integer or pair index, and whether it is out of range.
    static func position(_ img: ImageObject, head: Int, _ index: Value, base: Int) -> (offset: Int, out: Bool)? {
        let w = img.width, h = img.height
        var idx: Int
        var out = false
        var base = base
        switch index {
        case .integer(let n): idx = Int(n)
        case .pair(let px, let py):
            let x = Int(px)
            var y = Int(py)
            if base == 1 {
                if x > w || x <= 0 || y > h || y <= 0 { out = true }
            } else {
                if x >= w || x < 0 || y >= h || y < 0 { out = true }
            }
            if base == 1 && y > 0 { y -= 1 }
            idx = y * w + x
        default: return nil
        }
        if base == 1 && idx <= 0 { base -= 1 }
        var offset = head + idx - base
        if offset < 0 {
            offset = 0
            idx = 0
        }
        let max = w * h
        if offset >= max {
            offset = max
            idx = 0
        }
        if idx == 0 { out = true }
        return (offset, out)
    }

    static func pixel(_ img: ImageObject, _ offset: Int) -> Value {
        let i = offset * 4
        guard offset >= 0, i + 3 < img.pixels.count else { return .none }
        return .tuple(Tuple([img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], 255 - img.pixels[i + 3]]))
    }

    static func pick(_ I: Interpreter, _ img: ImageObject, head: Int, _ index: Value) throws(Signal) -> Value {
        guard let p = position(img, head: head, index, base: 1) else { throw I.error("script", "invalid-arg", index) }
        return p.out ? .none : pixel(img, p.offset)
    }

    static func poke(_ I: Interpreter, _ img: ImageObject, head: Int, _ index: Value, _ value: Value) throws(Signal) {
        guard let p = position(img, head: head, index, base: 1) else { throw I.error("script", "invalid-arg", index) }
        if p.out { throw I.error("script", "out-of-range", index) }
        guard case .tuple(let t) = value, t.count >= 3 else { throw I.error("script", "invalid-arg", value) }
        let i = p.offset * 4
        img.pixels[i] = t[0]
        img.pixels[i + 1] = t[1]
        img.pixels[i + 2] = t[2]
        img.pixels[i + 3] = t.count > 3 ? 255 - t[3] : 255
        img.version &+= 1
    }

    /// kind: "rgb", "alpha" or "argb" (the stored 32-bit pixels, in memory order B G R A).
    static func extract(_ img: ImageObject, _ kind: String) -> Value {
        var out = ContiguousArray<UInt8>()
        let px = img.pixels
        var i = 0
        switch kind {
        case "rgb":
            out.reserveCapacity(px.count / 4 * 3)
            while i < px.count {
                out.append(px[i])
                out.append(px[i + 1])
                out.append(px[i + 2])
                i += 4
            }
        case "alpha":
            out.reserveCapacity(px.count / 4)
            while i < px.count {
                out.append(255 - px[i + 3])
                i += 4
            }
        default:
            out.reserveCapacity(px.count)
            while i < px.count {
                out.append(px[i + 2])
                out.append(px[i + 1])
                out.append(px[i])
                out.append(px[i + 3])
                i += 4
            }
        }
        return .binary(Bin(BinaryBuffer(out)))
    }

    static func setData(_ I: Interpreter, _ img: ImageObject, _ kind: String, _ value: Value) throws(Signal) {
        let count = img.width * img.height
        if count == 0 { return }
        defer { img.version &+= 1 }
        switch value {
        case .binary(let b):
            let bytes = b.buf.bytes
            var p = b.head
            var i = 0
            switch kind {
            case "rgb":
                while i < count, p + 2 < bytes.count {
                    img.pixels[i * 4] = bytes[p]
                    img.pixels[i * 4 + 1] = bytes[p + 1]
                    img.pixels[i * 4 + 2] = bytes[p + 2]
                    p += 3
                    i += 1
                }
            case "alpha":
                while i < count, p < bytes.count {
                    img.pixels[i * 4 + 3] = 255 - bytes[p]
                    p += 1
                    i += 1
                }
            default:
                while i < count, p + 3 < bytes.count {
                    img.pixels[i * 4 + 2] = bytes[p]
                    img.pixels[i * 4 + 1] = bytes[p + 1]
                    img.pixels[i * 4] = bytes[p + 2]
                    img.pixels[i * 4 + 3] = bytes[p + 3]
                    p += 4
                    i += 1
                }
            }
        case .tuple(let t) where t.count >= 3:
            let a: UInt8 = t.count > 3 ? 255 - t[3] : 255
            for i in 0..<count {
                if kind != "alpha" {
                    img.pixels[i * 4] = t[0]
                    img.pixels[i * 4 + 1] = t[1]
                    img.pixels[i * 4 + 2] = t[2]
                }
                if kind == "argb" { img.pixels[i * 4 + 3] = a }
                if kind == "alpha" { img.pixels[i * 4 + 3] = 255 - t[0] }
            }
        case .integer(let n):
            let v = UInt32(bitPattern: n)
            for i in 0..<count {
                if kind == "alpha" {
                    img.pixels[i * 4 + 3] = 255 - UInt8(v & 0xFF)
                } else {
                    img.pixels[i * 4] = UInt8(v & 0xFF)
                    img.pixels[i * 4 + 1] = UInt8((v >> 8) & 0xFF)
                    img.pixels[i * 4 + 2] = UInt8((v >> 16) & 0xFF)
                    if kind == "argb" { img.pixels[i * 4 + 3] = 255 - UInt8(v >> 24) }
                }
            }
        default:
            throw I.error("script", "invalid-arg", value)
        }
    }

    static func crop(_ img: ImageObject, x: Int, y: Int, w: Int, h: Int) -> ImageObject {
        let out = ImageObject(width: Swift.max(0, w), height: Swift.max(0, h))
        guard w > 0, h > 0 else { return out }
        for row in 0..<h {
            let src = ((y + row) * img.width + x) * 4
            let dst = row * w * 4
            for k in 0..<(w * 4) { out.pixels[dst + k] = img.pixels[src + k] }
        }
        return out
    }

    /// upstream image/copy, with the same reading of /part.
    static func copy(_ I: Interpreter, _ img: ImageObject, head: Int, part: Value?) throws(Signal) -> ImageObject {
        let width = img.width, height = img.height
        if width <= 0 || height <= 0 { return ImageObject(width: 0, height: 0) }
        var x = head % width
        var y = head / width
        var w = 0, h = 0
        if let part {
            switch part {
            case .pair(let sx, let sy):
                let px = Int(sx), py = Int(sy)
                if px > 0 && py > 0 && head < width * height {
                    w = Swift.min(width - x, px)
                    h = Swift.min(height - y, py)
                } else if px < 0 && py < 0 && head > 0 {
                    w = -px
                    h = -py
                    if x == 0 { x = width }
                    if w > x {
                        w = x
                        x = 0
                    } else {
                        x -= w
                    }
                    if y < height { y += 1 }
                    if h > y {
                        h = y
                        y = 0
                    } else {
                        y -= h
                    }
                } else {
                    return ImageObject(width: 0, height: 0)
                }
            case .image(let other, let otherHead):
                guard other === img else { throw I.error("script", "invalid-refine-arg", .word("part"), part) }
                let lo = Swift.min(head, otherHead), hi = Swift.max(head, otherHead)
                x = lo % width
                y = lo / width
                w = hi % width - x
                h = hi / width - y
            default:
                throw I.error("script", "invalid-refine-arg", .word("part"), part)
            }
        } else {
            if head == 0 {
                let out = ImageObject(width: width, height: height)
                out.pixels = img.pixels
                return out
            }
            w = width - x
            h = height - y
        }
        if w <= 0 || h <= 0 { return ImageObject(width: 0, height: 0) }
        return crop(img, x: x, y: y, w: w, h: h)
    }

    /// upstream image/change: a tuple sets one pixel, an image is pasted at the position. Returns the new head.
    static func change(_ I: Interpreter, _ img: ImageObject, head: Int, _ value: Value) throws(Signal) -> Int {
        switch value {
        case .tuple:
            try poke(I, img, head: 0, .integer(Int32(head + 1)), value)
            return head + 1
        case .image(let src, _):
            let w1 = img.width, h1 = img.height
            if w1 * h1 <= head || src.width <= 0 || src.height <= 0 { return head }
            let x = head % w1
            var y1 = head / w1
            var y2 = 0
            while y1 < h1, y2 < src.height {
                var x1 = x, x2 = 0
                while x1 < w1, x2 < src.width {
                    let d = (y1 * w1 + x1) * 4, s = (y2 * src.width + x2) * 4
                    for k in 0..<4 { img.pixels[d + k] = src.pixels[s + k] }
                    x1 += 1
                    x2 += 1
                }
                y1 += 1
                y2 += 1
            }
            img.version &+= 1
            return (y1 - 1) * w1 + Swift.min(x + src.width, w1)
        default:
            throw I.error("script", "invalid-type", .datatype(value.type))
        }
    }

    // MARK: Codecs (ImageIO)

    static let utis: [String: String] = [
        "png": "public.png", "jpeg": "public.jpeg", "gif": "com.compuserve.gif", "bmp": "com.microsoft.bmp", "tiff": "public.tiff",
    ]

    static func cgImage(_ img: ImageObject) -> CGImage? {
        guard img.width > 0, img.height > 0 else { return nil }
        var opaque = true
        var i = 3
        while i < img.pixels.count {
            if img.pixels[i] != 255 {
                opaque = false
                break
            }
            i += 4
        }
        let data = Data(img.pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .last
        return CGImage(
            width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: img.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func encode(_ img: ImageObject, format: String) -> Data? {
        guard let uti = utis[format], let cg = cgImage(img) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, uti as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func decode(_ data: Data) -> ImageObject? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return fromCGImage(cg)
    }

    /// Reads the pixels straight from the decoded bitmap when its layout is a plain 8-bit RGB(A)
    /// one, so colours are not altered by a colour-managed redraw; otherwise draws it.
    static func fromCGImage(_ cg: CGImage) -> ImageObject? {
        let w = cg.width, h = cg.height
        let out = ImageObject(width: w, height: h)
        if w == 0 || h == 0 { return out }
        let alpha = cg.alphaInfo
        let order = cg.bitmapInfo.intersection(.byteOrderMask)
        let plainOrder = order == [] || order == .byteOrder32Big
        if cg.bitsPerComponent == 8, cg.colorSpace?.model == .rgb, plainOrder, cg.bitsPerPixel == 32 || cg.bitsPerPixel == 24,
            let raw = cg.dataProvider?.data, let p = CFDataGetBytePtr(raw)
        {
            let bpp = cg.bitsPerPixel / 8
            let stride = cg.bytesPerRow
            let alphaFirst = alpha == .first || alpha == .premultipliedFirst || alpha == .noneSkipFirst
            let hasAlpha = bpp == 4 && (alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast)
            let premultiplied = alpha == .premultipliedFirst || alpha == .premultipliedLast
            if CFDataGetLength(raw) >= stride * (h - 1) + w * bpp {
                for y in 0..<h {
                    var s = y * stride
                    var d = y * w * 4
                    for _ in 0..<w {
                        let c = (bpp == 4 && alphaFirst) ? s + 1 : s
                        var r = p[c], g = p[c + 1], b = p[c + 2]
                        var a: UInt8 = 255
                        if hasAlpha { a = alphaFirst ? p[s] : p[s + 3] }
                        if premultiplied, a != 255 {
                            if a == 0 {
                                r = 0
                                g = 0
                                b = 0
                            } else {
                                r = UInt8(Swift.min(255, (Int(r) * 255 + Int(a) / 2) / Int(a)))
                                g = UInt8(Swift.min(255, (Int(g) * 255 + Int(a) / 2) / Int(a)))
                                b = UInt8(Swift.min(255, (Int(b) * 255 + Int(a) / 2) / Int(a)))
                            }
                        }
                        out.pixels[d] = r
                        out.pixels[d + 1] = g
                        out.pixels[d + 2] = b
                        out.pixels[d + 3] = a
                        s += bpp
                        d += 4
                    }
                }
                return out
            }
        }
        // any other layout (indexed, grey, 16-bit...): draw it into an RGBA bitmap
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = pixels.withUnsafeMutableBytes { rawBuf in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var i = 0
        while i < pixels.count {
            let a = Int(pixels[i + 3])
            if a != 255 && a != 0 {
                pixels[i] = UInt8(Swift.min(255, (Int(pixels[i]) * 255 + a / 2) / a))
                pixels[i + 1] = UInt8(Swift.min(255, (Int(pixels[i + 1]) * 255 + a / 2) / a))
                pixels[i + 2] = UInt8(Swift.min(255, (Int(pixels[i + 2]) * 255 + a / 2) / a))
            }
            i += 4
        }
        out.pixels = ContiguousArray(pixels)
        return out
    }
}

extension Natives {
    static func registerImages(_ I: Interpreter) {
        I.defNew("image-encode", "[img [image!] where [any-type!] format [word!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .image(let img, _) = I.stack[b] else { throw I.error("script", "invalid-arg", I.stack[b]) }
            let format = I.stack[b + 2].anyWord?.name.lowercased() ?? ""
            guard img.width > 0, img.height > 0, let data = ImageOps.encode(img, format: format) else { throw I.error("access", "bad-media") }
            let dst = I.stack[b + 1]
            switch dst {
            case .file(let f):
                let path = I.localPath(f.string)
                do {
                    try data.write(to: URL(fileURLWithPath: path))
                } catch {
                    throw I.error("access", "cannot-open", dst)
                }
                return dst
            default:
                return .binary(Bin(BinaryBuffer(ContiguousArray(data))))
            }
        }
        I.defNew("image-decode", "[data [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let src = I.stack[b]
            var data: Data
            switch src {
            case .binary(let bin):
                data = Data(bin.buf.bytes[bin.head...])
            case .file(let f):
                guard let d = FileManager.default.contents(atPath: I.localPath(f.string)) else { throw I.error("access", "cannot-open", src) }
                data = d
            case .url(let u):
                guard let url = URL(string: u.string), let d = try? Data(contentsOf: url) else { throw I.error("access", "cannot-open", src) }
                data = d
            default:
                throw I.error("script", "invalid-arg", src)
            }
            guard let img = ImageOps.decode(data) else { throw I.error("access", "bad-media") }
            return .image(img, 0)
        }
    }

    /// The image codecs of system/codecs, with upstream's names, MIME types and suffixes.
    static let imageCodecSource = """
        Red []
        put system/codecs 'png context [
            title: "" name: 'PNG mime-type: [image/png] suffixes: [%.png]
            encode: func [img [image!] where [any-type!]][image-encode img :where 'png]
            decode: func [data [any-type!]][image-decode :data]
        ]
        put system/codecs 'jpeg context [
            title: "" name: 'JPEG mime-type: [image/jpeg] suffixes: [%.jpg %.jpeg %.jpe %.jfif]
            encode: func [img [image!] where [any-type!]][image-encode img :where 'jpeg]
            decode: func [data [any-type!]][image-decode :data]
        ]
        put system/codecs 'bmp context [
            title: "" name: 'BMP mime-type: [image/bmp] suffixes: [%.bmp]
            encode: func [img [image!] where [any-type!]][image-encode img :where 'bmp]
            decode: func [data [any-type!]][image-decode :data]
        ]
        put system/codecs 'gif context [
            title: "" name: 'GIF mime-type: [image/gif] suffixes: [%.gif]
            encode: func [img [image!] where [any-type!]][image-encode img :where 'gif]
            decode: func [data [any-type!]][image-decode :data]
        ]
        put system/codecs 'tiff context [
            title: "" name: 'TIFF mime-type: [image/tiff] suffixes: [%.tif %.tiff]
            encode: func [img [image!] where [any-type!]][image-encode img :where 'tiff]
            decode: func [data [any-type!]][image-decode :data]
        ]
        """
}
