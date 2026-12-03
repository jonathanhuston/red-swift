import Foundation

/// `mold` (source form) and `form` (display form) of values.
public struct MoldOptions {
    public var only = false
    public var all = false
    public var flat = false
    /// Stop once this many characters have been produced (`/part`).
    public var limit: Int?
    public init() {}
}

public enum Molder {
    /// Produces the console text of an error (installed by the interpreter, which owns the catalog).
    public static var errorFormatter: ((Context) -> String)?

    public static func mold(_ v: Value, only: Bool = false, all: Bool = false, flat: Bool = false, limit: Int? = nil) -> String {
        var m = MoldState()
        m.opts.only = only
        m.opts.all = all
        m.opts.flat = flat
        m.opts.limit = limit
        m.mold(v, indent: 0, top: true)
        return m.result()
    }

    public static func form(_ v: Value, limit: Int? = nil) -> String {
        var m = MoldState()
        m.opts.limit = limit
        m.form(v)
        return m.result()
    }

    /// Red's float formatting (runtime/datatypes/float.reds form-float): `%.16g`, a retry at
    /// `%.14g` when the tail looks like binary noise, exponent tidied, and `.0` added.
    public static func formFloat(_ f: Double, percent: Bool = false) -> String {
        if f.isNaN { return "1.#NaN" }
        if f.isInfinite { return f < 0 ? "-1.#INF" : "1.#INF" }
        if abs(f) < Double.ulpOfOne { return percent ? "0%" : "0.0" }
        var s = String(format: percent ? "%.13g" : "%.16g", f)
        var tried = false
        while true {
            let u = Array(s.utf8)
            let ePos = u.firstIndex(of: UInt8(ascii: "e"))
            var pretty = false
            var tailEnd = 0
            if let ePos {
                if ePos > 16 {
                    tailEnd = ePos
                    pretty = true
                }
            } else if u.count > 16 {
                let first = u[0] == UInt8(ascii: "-") ? u[1] : u[0]
                if first != UInt8(ascii: "0") || u.count > 17 {
                    tailEnd = u.count
                    pretty = true
                }
            }
            if pretty && !tried {
                let a = u[tailEnd - 2]
                let b = u[tailEnd - 1]
                if (a == UInt8(ascii: "0") && b == UInt8(ascii: "1")) || (a == UInt8(ascii: "9") && b == UInt8(ascii: "9")) {
                    tried = true
                    s = String(format: "%.14g", f)
                    continue
                }
            }
            break
        }
        // exponent: drop "+" and leading zeros
        var mantissa = s
        var exponent = ""
        if let e = s.firstIndex(of: "e") {
            mantissa = String(s[..<e])
            var x = s[s.index(after: e)...]
            var neg = false
            if x.hasPrefix("-") {
                neg = true
                x = x.dropFirst()
            } else if x.hasPrefix("+") {
                x = x.dropFirst()
            }
            while x.count > 1 && x.hasPrefix("0") { x = x.dropFirst() }
            exponent = "e" + (neg ? "-" : "") + x
        }
        if percent { return mantissa + exponent + "%" }
        if !mantissa.contains(".") { mantissa += ".0" }
        return mantissa + exponent
    }

    /// Short float form used inside points (`%.7g`, no forced `.0`).
    public static func formFloat32(_ f: Float) -> String {
        if f.isNaN { return "1.#NaN" }
        if f.isInfinite { return f < 0 ? "-1.#INF" : "1.#INF" }
        var s = String(format: "%.7g", Double(f))
        if let e = s.firstIndex(of: "e") {
            let mantissa = String(s[..<e])
            var x = s[s.index(after: e)...]
            var neg = false
            if x.hasPrefix("-") {
                neg = true
                x = x.dropFirst()
            } else if x.hasPrefix("+") {
                x = x.dropFirst()
            }
            while x.count > 1 && x.hasPrefix("0") { x = x.dropFirst() }
            s = mantissa + "e" + (neg ? "-" : "") + x
        }
        return s
    }

    public static func formTime(_ t: Double) -> String {
        var out = ""
        var time = t
        if time < 0 {
            out += "-"
            time = -time
        }
        if !time.isFinite { return out + (time.isNaN ? "1.#NaN" : "1.#INF") }
        time = (time * 1e6).rounded() / 1e6
        let hours = safeInt(time / 3600)
        let minutes = safeInt((time - Double(hours) * 3600) / 60)
        var secs = time - Double(hours) * 3600 - Double(minutes) * 60
        if secs < 0 { secs = 0 }
        out += String(hours) + ":" + (minutes < 10 ? "0" : "") + String(minutes) + ":"
        if secs < 1e-6 {
            out += "00"
        } else {
            // microsecond precision, trailing zeros removed
            var s = String(format: "%.6f", secs)
            if s.contains(".") {
                while s.hasSuffix("0") { s.removeLast() }
                if s.hasSuffix(".") { s.removeLast() }
            }
            if s.count == 1 || s.dropFirst().hasPrefix(".") { out += "0" }
            out += s
        }
        return out
    }

    public static func formDate(_ d: DateValue) -> String {
        // negative years use "/" separators, since "-" would be ambiguous
        let y = Int(d.year)
        let sep = y < 0 ? "/" : "-"
        var out = "\(d.day)\(sep)\(DateMath.monthNames[Int(d.month) - 1].prefix(3))\(sep)"
        out += y < 0 ? "-" + String(format: "%04d", -y) : String(format: "%04d", y)
        if d.hasTime {
            out += "/" + formTime(d.time)
            if d.zone != 0 {
                let z = abs(Int(d.zone))
                out += (d.zone < 0 ? "-" : "+") + String(format: "%02d:%02d", z / 60, z % 60)
            }
        }
        return out
    }

    /// Reads system/options/money-digits (installed by the interpreter).
    public static var moneyDigits: (() -> Int)?

    public static func formMoney(_ m: MoneyObject, all: Bool = false, group: Bool = false) -> String {
        MoneyOps.form(m, all: all, group: group, digits: moneyDigits?() ?? 2)
    }
}

struct MoldState {
    var out = String.UnicodeScalarView()
    var opts = MoldOptions()
    var count = 0
    /// Buffers being molded, to cut cycles.
    var stack: [ObjectIdentifier] = []

    func result() -> String {
        if let limit = opts.limit, count > limit {
            return String(String.UnicodeScalarView(out.prefix(Swift.max(0, limit))))
        }
        return String(out)
    }

    var full: Bool {
        if let limit = opts.limit { return count >= limit }
        return false
    }

    mutating func put(_ s: String) {
        out.append(contentsOf: s.unicodeScalars)
        count += s.unicodeScalars.count
    }

    mutating func put(_ c: UInt32) {
        out.append(Unicode.Scalar(c) ?? "\u{FFFD}")
        count += 1
    }

    mutating func indentBy(_ n: Int) {
        for _ in 0..<n { put("    ") }
    }

    // MARK: mold

    mutating func mold(_ v: Value, indent: Int, top: Bool = false) {
        let only = top && opts.only
        switch v {
        case .unset:
            put(opts.all ? "#(unset)" : "unset")
        case .none:
            put(opts.all ? "#(none)" : "none")
        case .logic(let b):
            put(opts.all ? (b ? "#(true)" : "#(false)") : (b ? "true" : "false"))
        case .integer(let i):
            put(String(i))
        case .float(let f):
            put(Molder.formFloat(f))
        case .percent(let f):
            put(Molder.formFloat(f * 100, percent: true))
        case .char(let c):
            put("#\"")
            escaped(c, inString: false)
            put("\"")
        case .pair(let x, let y):
            put("\(x)x\(y)")
        case .point2D(let x, let y):
            put("(\(Molder.formFloat32(x)), \(Molder.formFloat32(y)))")
        case .point3D(let x, let y, let z):
            put("(\(Molder.formFloat32(x)), \(Molder.formFloat32(y)), \(Molder.formFloat32(z)))")
        case .tuple(let t):
            put(t.bytes.map { String($0) }.joined(separator: "."))
        case .time(let t):
            put(Molder.formTime(t))
        case .date(let d):
            put(Molder.formDate(d))
        case .datatype(let t):
            put(opts.all ? "#(\(t.name))" : t.name)
        case .typeset(let ts):
            put("make typeset! [" + ts.types.map { $0.name }.joined(separator: " ") + "]")
        case .word(let w):
            put(w.name)
        case .setWord(let w):
            put(w.name + ":")
        case .getWord(let w):
            put(":" + w.name)
        case .litWord(let w):
            put("'" + w.name)
        case .refinement(let w):
            put("/" + w.name)
        case .issue(let w):
            put("#" + w.name)
        case .block(let s):
            moldBlock(s, open: only ? "" : "[", close: only ? "" : "]", indent: indent, only: only)
        case .paren(let s):
            moldBlock(s, open: "(", close: ")", indent: indent, only: false)
        case .hash(let s):
            moldBlock(s, open: "make hash! [", close: "]", indent: indent, only: false)
        case .path(let s):
            moldPath(s, indent: indent)
        case .setPath(let s):
            moldPath(s, indent: indent)
            put(":")
        case .getPath(let s):
            put(":")
            moldPath(s, indent: indent)
        case .litPath(let s):
            put("'")
            moldPath(s, indent: indent)
        case .string(let s):
            moldString(s)
        case .file(let s):
            moldFile(s)
        case .url(let s):
            moldURL(s)
        case .tag(let s):
            put("<")
            raw(s)
            put(">")
        case .email(let s):
            raw(s)
        case .ref(let s):
            put("@")
            raw(s)
        case .binary(let b):
            moldBinary(b, indent: indent)
        case .map(let m):
            moldMap(m, indent: indent, only: only)
        case .bitset(let b):
            moldBitset(b)
        case .object(let c):
            moldObject(c, indent: indent, error: false)
        case .error(let c):
            moldObject(c, indent: indent, error: true)
        case .function(let f):
            put("func ")
            moldBlock(f.spec, open: "[", close: "]", indent: indent, only: false)
            moldBlock(f.body, open: "[", close: "]", indent: indent, only: false)
        case .native(let n):
            put(n.isAction ? "make action! [" : "make native! [")
            moldBlock(n.spec, open: "[", close: "]", indent: indent, only: false)
            put("]")
        case .op(let o):
            put("make op! [")
            switch o.target {
            case .function(let f): moldBlock(f.spec, open: "[", close: "]", indent: indent, only: false)
            case .native(let n): moldBlock(n.spec, open: "[", close: "]", indent: indent, only: false)
            default: put("[]")
            }
            put("]")
        case .vector(let s):
            // the element type is spelled out only when it is not the default for its kind
            let t = s.buf.elementType ?? .integer
            let defaultBits = (t == .float || t == .percent) ? 64 : 32
            if s.buf.elementBits != defaultBits {
                moldBlock(s, open: "make vector! [\(t.name) \(s.buf.elementBits) [", close: "]]", indent: indent, only: false)
            } else {
                moldBlock(s, open: "make vector! [", close: "]", indent: indent, only: false)
            }
        case .money(let m):
            put(Molder.formMoney(m, all: opts.all))
        case .image(let img, let head):
            // upstream image/serialize: pixels from the position on, ten to a line
            put("make image! [\(img.width)x\(img.height) #{")
            let total = img.width * img.height
            let flat = opts.flat
            let multi = !flat && (total - head) * 4 > 30
            let inner = String(repeating: "    ", count: indent + 1)
            let outer = String(repeating: "    ", count: indent)
            if multi { put("\n" + inner) }
            var alpha = false
            var count = 0
            var i = Swift.max(0, head)
            while i < total {
                let p = i * 4
                put(hex2(img.pixels[p]) + hex2(img.pixels[p + 1]) + hex2(img.pixels[p + 2]))
                if img.pixels[p + 3] != 255 { alpha = true }
                if !flat {
                    count += 1
                    if count % 10 == 0 { put("\n" + inner) }
                }
                i += 1
                if full { break }
            }
            if multi && count % 10 != 0 { put("\n" + outer) }
            put("}")
            if alpha {
                put(" #{\n" + inner)
                count = 0
                i = 0
                while i < total {
                    put(hex2(255 - img.pixels[i * 4 + 3]))
                    if !flat {
                        count += 1
                        if count % 10 == 0 { put("\n" + inner) }
                    }
                    i += 1
                    if full { break }
                }
                put("\n" + outer + "}")
            }
            put("]")
        case .event(let e):
            put("make event! [type: '" + Symbols.name(e.type) + " offset: ")
            mold(e.offset, indent: indent)
            put(" key: ")
            mold(e.key, indent: indent)
            put("]")
        case .handle(let h):
            put("#[handle! " + String(format: "%08X", h.id) + "h]")
        }
    }

    private func hex2(_ b: UInt8) -> String {
        let digits = Array("0123456789ABCDEF".unicodeScalars)
        var s = String.UnicodeScalarView()
        s.append(digits[Int(b >> 4)])
        s.append(digits[Int(b & 15)])
        return String(s)
    }

    mutating func moldBlock(_ s: Series, open: String, close: String, indent: Int, only: Bool) {
        let id = ObjectIdentifier(s.buf)
        if stack.contains(id) {
            put(open.isEmpty ? "..." : open + "..." + close)
            return
        }
        put(open)
        stack.append(id)
        var indent = indent
        var closeOnNewLine = false
        let cells = s.buf.cells
        let head = s.head
        var i = head
        while i < cells.count {
            if full { break }
            if !opts.flat && s.buf.newLine(at: i) {
                if !only && i == head {
                    closeOnNewLine = true
                    indent += 1
                }
                if !only || i != head { put(10) }
                indentBy(indent)
            } else if i > head {
                put(32)
            }
            mold(cells[i], indent: indent)
            i += 1
        }
        stack.removeLast()
        if closeOnNewLine {
            indent -= 1
            put(10)
            indentBy(indent)
        }
        put(close)
    }

    mutating func moldPath(_ s: Series, indent: Int) {
        let id = ObjectIdentifier(s.buf)
        if stack.contains(id) {
            put("...")
            return
        }
        stack.append(id)
        let cells = s.buf.cells
        var i = s.head
        while i < cells.count {
            if i > s.head { put("/") }
            mold(cells[i], indent: indent)
            i += 1
        }
        stack.removeLast()
    }

    /// One character of a string or char literal, with caret escapes (string.reds append-escaped-char).
    mutating func escaped(_ cp: UInt32, inString: Bool) {
        if cp == 0x1E || (cp >= 0x80 && cp <= 0x9F) || (opts.all && cp > 0x7F) {
            put("^(" + String(cp, radix: 16, uppercase: true) + ")")
            return
        }
        switch cp {
        case 0: put("^@")
        case 9: put("^-")
        case 10: put("^/")
        case 0x22: put("^\"")
        case 0x5E: put("^^")
        case 0x7F: put("^~")
        default:
            if cp < 0x20 {
                put("^")
                put(cp + 0x40)
            } else {
                put(cp)
            }
        }
    }

    mutating func moldString(_ str: Str) {
        let s = str.buf.s
        let head = str.head
        var quotes = 0
        var lines = 0
        var i = head
        while i < s.count {
            if s[i] == 0x22 { quotes += 1 } else if s[i] == 10 { lines += 1 }
            i += 1
        }
        let braces = lines >= 3 || quotes > 0 || s.count - head >= 50
        if !braces {
            put("\"")
            i = head
            while i < s.count {
                escaped(s[i], inString: true)
                i += 1
            }
            put("\"")
            return
        }
        put("{")
        var open = 0
        var balanced = true
        i = head
        while i < s.count {
            let cp = s[i]
            switch cp {
            case 0x7B:
                if balanced && !hasClosingBrace(s, from: i) { balanced = false }
                if balanced { open += 1 } else { put("^") }
                put(cp)
            case 0x7D:
                if open > 0 { open -= 1 } else { put("^") }
                put(cp)
            case 0x22:
                put(cp)
            case 0x5E:
                put("^^")
            default:
                escaped(cp, inString: true)
            }
            i += 1
        }
        put("}")
    }

    private func hasClosingBrace(_ s: ContiguousArray<UInt32>, from: Int) -> Bool {
        var depth = 0
        var i = from
        while i < s.count {
            if s[i] == 0x7B {
                depth += 1
            } else if s[i] == 0x7D {
                depth -= 1
                if depth == 0 { return true }
            }
            i += 1
        }
        return false
    }

    mutating func raw(_ str: Str) {
        let s = str.buf.s
        var i = str.head
        while i < s.count {
            put(s[i])
            i += 1
        }
    }

    private func needsEncoding(_ c: UInt32, file: Bool) -> Bool {
        if c <= 0x20 || c == 0x7F { return true }
        switch c {
        case 0x22, 0x25, 0x3B, 0x3C, 0x3E, 0x5B, 0x5C, 0x5D, 0x5E, 0x60, 0x7B, 0x7C, 0x7D: return true
        case 0x28, 0x29, 0x3A, 0x40: return file
        default: return false
        }
    }

    mutating func moldFile(_ str: Str) {
        let s = str.buf.s
        let head = str.head
        put("%")
        if head >= s.count {
            put("\"\"")
            return
        }
        var i = head
        while i < s.count {
            let c = s[i]
            if needsEncoding(c, file: true) {
                put("%" + String(format: "%02X", c))
            } else {
                put(c)
            }
            i += 1
        }
    }

    mutating func moldURL(_ str: Str) {
        let s = str.buf.s
        var i = str.head
        while i < s.count {
            let c = s[i]
            if needsEncoding(c, file: false) {
                put("%" + String(format: "%02X", c))
            } else {
                put(c)
            }
            i += 1
        }
    }

    mutating func moldBinary(_ b: Bin, indent: Int) {
        let bytes = b.buf.bytes
        let head = b.head
        let size = bytes.count - head
        put("#{")
        let wrap = size > 30 && !opts.flat
        if wrap {
            put(10)
            indentBy(indent + 1)
        }
        var n = 0
        var i = head
        while i < bytes.count {
            if full { break }
            put(hex2(bytes[i]))
            n += 1
            if n % 32 == 0 && !opts.flat {
                put(10)
                indentBy(n == size ? indent : indent + 1)
            }
            i += 1
        }
        if wrap && n % 32 != 0 {
            put(10)
            indentBy(indent)
        }
        put("}")
    }

    mutating func moldMap(_ m: MapObject, indent: Int, only: Bool) {
        let id = ObjectIdentifier(m)
        if stack.contains(id) {
            put("#[...]")
            return
        }
        if !only { put("#[") }
        if !m.keys.isEmpty {
            stack.append(id)
            let breakLines = !opts.flat
            if breakLines && !only { put(10) }
            for i in 0..<m.keys.count {
                if full { break }
                if breakLines && !only { indentBy(indent + 1) }
                mold(m.keys[i], indent: indent + 1)
                put(32)
                mold(m.values[i], indent: indent + 1)
                if (breakLines && !only) || i + 1 < m.keys.count { put(breakLines ? 10 : 32) }
            }
            stack.removeLast()
            if breakLines && !only { indentBy(indent) }
        }
        if !only { put("]") }
    }

    mutating func moldBitset(_ b: BitsetObject) {
        // a complemented set shows the bytes of the set it is the complement of
        put("make bitset! ")
        if b.complemented { put("[not ") }
        put("#{")
        for byte in b.bytes { put(hex2(b.complemented ? ~byte : byte)) }
        put("}")
        if b.complemented { put("]") }
    }

    mutating func moldObject(_ c: Context, indent: Int, error: Bool) {
        let id = ObjectIdentifier(c)
        if stack.contains(id) {
            put("make object! [...]")
            return
        }
        stack.append(id)
        put(error ? "make error! [" : "make object! [")
        let breakLines = !opts.flat
        for i in 0..<c.count {
            if full { break }
            if breakLines {
                put(10)
                indentBy(indent + 1)
            } else if i > 0 {
                put(32)
            }
            put(Symbols.name(c.syms[i]) + ": ")
            let v = c.values[i]
            switch v {
            case .word(let w): put("'" + w.name)
            case .path: put("'"); mold(v, indent: indent + 1)
            default: mold(v, indent: indent + 1)
            }
        }
        if breakLines && c.count > 0 {
            put(10)
            indentBy(indent)
        }
        put("]")
        stack.removeLast()
    }

    // MARK: form

    mutating func form(_ v: Value) {
        switch v {
        case .money(let m):
            put(Molder.formMoney(m, group: true))
        case .unset:
            break
        case .char(let c):
            put(c)
        case .string(let s), .file(let s), .url(let s), .email(let s):
            raw(s)
        case .tag(let s):
            put("<")
            raw(s)
            put(">")
        case .ref(let s):
            put("@")
            raw(s)
        case .block(let s), .paren(let s), .hash(let s), .vector(let s):
            formBlock(s)
        case .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            // as upstream: each element is formed, with the path's own decoration around them
            if case .getPath = v { put(":") }
            if case .litPath = v { put("'") }
            var i = s.head
            while i < s.buf.cells.count {
                if full { break }
                form(s.buf.cells[i])
                i += 1
                if i < s.buf.cells.count { put("/") }
            }
            if case .setPath = v { put(":") }
        case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w), .refinement(let w), .issue(let w):
            put(w.name)
        case .map(let m):
            for i in 0..<m.keys.count {
                if full { break }
                mold(m.keys[i], indent: 0)
                put(32)
                mold(m.values[i], indent: 0)
                if i + 1 < m.keys.count { put(10) }
            }
        case .error(let c):
            if let f = Molder.errorFormatter { put(f(c)) } else { mold(v, indent: 0) }
        case .object(let c):
            for i in 0..<c.count {
                if full { break }
                put(Symbols.name(c.syms[i]) + ": ")
                mold(c.values[i], indent: 0)
                if i + 1 < c.count { put(10) }
            }
        default:
            mold(v, indent: 0)
        }
    }

    /// Forms each element and joins them with single spaces (nested blocks are flattened).
    mutating func formBlock(_ s: Series) {
        let id = ObjectIdentifier(s.buf)
        if stack.contains(id) {
            put("...")
            return
        }
        stack.append(id)
        let cells = s.buf.cells
        var i = s.head
        var first = true
        while i < cells.count {
            if full { break }
            let before = count
            if !first { put(32) }
            let mark = count
            form(cells[i])
            if count == mark && !first {
                // nothing was produced: take the separator back
                out.removeLast()
                count = before
            } else {
                first = false
            }
            i += 1
        }
        stack.removeLast()
    }
}
