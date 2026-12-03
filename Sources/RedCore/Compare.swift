import Foundation

/// Equality and ordering (`=`, `==`, `=?`, `<` and friends, and the order `sort` uses).
public enum Compare {
    /// Red's lax float equality: equal within a few units in the last place.
    static func almostEqual(_ a: Double, _ b: Double) -> Bool {
        if a == b { return true }
        if a.isNaN || b.isNaN { return false }
        if a.isInfinite || b.isInfinite { return false }
        if (a < 0) != (b < 0) { return Swift.abs(a - b) < Double.leastNonzeroMagnitude * 10 }
        let x = Int64(bitPattern: a.bitPattern)
        let y = Int64(bitPattern: b.bitPattern)
        return Swift.abs(x - y) <= 10
    }

    private static func number(_ v: Value) -> Double? {
        switch v {
        case .integer(let i): return Double(i)
        case .float(let f), .percent(let f): return f
        default: return nil
        }
    }

    public static func equal(_ a: Value, _ b: Value) -> Bool {
        switch (a, b) {
        case (.integer(let x), .integer(let y)): return x == y
        case (.integer, .float), (.float, .integer), (.float, .float), (.integer, .percent), (.percent, .integer),
            (.float, .percent), (.percent, .float), (.percent, .percent):
            return almostEqual(number(a)!, number(b)!)
        case (.char(let x), .char(let y)): return x == y
        case (.char(let c), .integer(let i)), (.integer(let i), .char(let c)): return Int64(c) == Int64(i)
        case (.time(let x), .time(let y)): return almostEqual(x, y)
        case (.none, .none), (.unset, .unset): return true
        case (.logic(let x), .logic(let y)): return x == y
        case (.pair(let x1, let y1), .pair(let x2, let y2)): return x1 == x2 && y1 == y2
        case (.point2D(let x1, let y1), .point2D(let x2, let y2)): return almostEqual32(x1, x2) && almostEqual32(y1, y2)
        case (.pair(let x1, let y1), .point2D(let x2, let y2)), (.point2D(let x2, let y2), .pair(let x1, let y1)):
            return Float(x1) == x2 && Float(y1) == y2
        case (.point3D(let x1, let y1, let z1), .point3D(let x2, let y2, let z2)):
            return almostEqual32(x1, x2) && almostEqual32(y1, y2) && almostEqual32(z1, z2)
        case (.tuple(let t), .tuple(let u)):
            let n = Swift.max(Int(t.count), Int(u.count))
            for i in 0..<n where (i < Int(t.count) ? t[i] : 0) != (i < Int(u.count) ? u[i] : 0) { return false }
            return true
        case (.date(let x), .date(let y)): return DateOps.instant(x) == DateOps.instant(y)
        case (.datatype(let x), .datatype(let y)): return x == y
        case (.typeset(let x), .typeset(let y)): return x == y
        case (.word(let x), .word(let y)), (.word(let x), .setWord(let y)), (.word(let x), .getWord(let y)),
            (.word(let x), .litWord(let y)), (.setWord(let x), .word(let y)), (.setWord(let x), .setWord(let y)),
            (.setWord(let x), .getWord(let y)), (.setWord(let x), .litWord(let y)), (.getWord(let x), .word(let y)),
            (.getWord(let x), .setWord(let y)), (.getWord(let x), .getWord(let y)), (.getWord(let x), .litWord(let y)),
            (.litWord(let x), .word(let y)), (.litWord(let x), .setWord(let y)), (.litWord(let x), .getWord(let y)),
            (.litWord(let x), .litWord(let y)),
            (.refinement(let x), .refinement(let y)), (.issue(let x), .issue(let y)):
            return Symbols.same(x.sym, y.sym)
        case (.string(let x), .string(let y)), (.file(let x), .file(let y)), (.url(let x), .url(let y)),
            (.tag(let x), .tag(let y)), (.email(let x), .email(let y)), (.ref(let x), .ref(let y)):
            return compareText(x, y, caseSensitive: false) == 0
        case (.binary(let x), .binary(let y)):
            return x.buf.bytes[x.head...].elementsEqual(y.buf.bytes[y.head...])
        case (.block(let x), .block(let y)), (.paren(let x), .paren(let y)), (.hash(let x), .hash(let y)),
            (.block(let x), .hash(let y)), (.hash(let x), .block(let y)),
            (.path(let x), .path(let y)), (.setPath(let x), .setPath(let y)), (.getPath(let x), .getPath(let y)),
            (.litPath(let x), .litPath(let y)):
            return blocksEqual(x, y, strict: false)
        case (.map(let x), .map(let y)):
            if x === y { return true }
            guard x.keys.count == y.keys.count else { return false }
            let pair = (ObjectIdentifier(x), ObjectIdentifier(y))
            if inProgress.contains(where: { $0.0 == pair.0 && $0.1 == pair.1 }) { return true }
            inProgress.append(pair)
            defer { inProgress.removeLast() }
            for (i, k) in x.keys.enumerated() {
                guard let j = y.keys.firstIndex(where: { strictKeyEqual($0, k) }) else { return false }
                if !equal(x.values[i], y.values[j]) { return false }
            }
            return true
        case (.object(let x), .object(let y)), (.error(let x), .error(let y)):
            if x === y { return true }
            guard x.count == y.count else { return false }
            // objects that refer to each other: a pair already being compared counts as equal
            let pair = (ObjectIdentifier(x), ObjectIdentifier(y))
            if inProgress.contains(where: { $0.0 == pair.0 && $0.1 == pair.1 }) { return true }
            inProgress.append(pair)
            defer { inProgress.removeLast() }
            for i in 0..<x.count {
                if !Symbols.same(x.syms[i], y.syms[i]) || !equal(x.values[i], y.values[i]) { return false }
            }
            return true
        case (.function(let x), .function(let y)): return x === y
        case (.native(let x), .native(let y)): return x === y
        case (.op(let x), .op(let y)): return x === y
        case (.bitset(let x), .bitset(let y)):
            return x.complemented == y.complemented && trimmed(x.bytes) == trimmed(y.bytes)
        case (.money, .money), (.money, .integer), (.integer, .money), (.money, .float), (.float, .money):
            return MoneyOps.equal(a, b)
        case (.image(let x, let hx), .image(let y, let hy)):
            // as upstream: same pixel count and same pixels
            return (x === y && hx == hy) || (x.width * x.height == y.width * y.height && x.pixels == y.pixels)
        case (.handle(let x), .handle(let y)): return x.id == y.id
        case (.string, .file), (.string, .url), (.string, .tag), (.string, .email), (.string, .ref),
            (.file, .string), (.file, .url), (.url, .string), (.url, .file), (.tag, .string), (.email, .string),
            (.ref, .string):
            // string-like values of different types are equal when their text is
            return compareText(a.anyString!, b.anyString!, caseSensitive: false) == 0
        case (.vector(let x), .vector(let y)):
            return x.buf.elementType == y.buf.elementType && blocksEqual(x, y, strict: false)
        case (.event(let x), .event(let y)): return x === y
        default: return false
        }
    }

    private static func trimmed(_ b: ContiguousArray<UInt8>) -> ArraySlice<UInt8> {
        var n = b.count
        while n > 0 && b[n - 1] == 0 { n -= 1 }
        return b[0..<n]
    }

    static func strictKeyEqual(_ a: Value, _ b: Value) -> Bool {
        if let x = a.anyWord, let y = b.anyWord { return Symbols.same(x.sym, y.sym) }
        return equal(a, b)
    }

    /// Pairs of buffers being compared, so cyclic structures terminate (a pair met again is
    /// taken as equal, which makes two cycles of the same shape equal).
    private static var inProgress: [(ObjectIdentifier, ObjectIdentifier)] = []

    static func blocksEqual(_ x: Series, _ y: Series, strict: Bool) -> Bool {
        if x.buf === y.buf && x.index == y.index { return true }
        guard x.length == y.length else { return false }
        let key = (ObjectIdentifier(x.buf), ObjectIdentifier(y.buf))
        if inProgress.contains(where: { $0.0 == key.0 && $0.1 == key.1 }) { return true }
        inProgress.append(key)
        defer { inProgress.removeLast() }
        var i = x.head
        var j = y.head
        while i < x.buf.cells.count {
            let ok = strict ? strictEqual(x.buf.cells[i], y.buf.cells[j]) : equal(x.buf.cells[i], y.buf.cells[j])
            if !ok { return false }
            i += 1
            j += 1
        }
        return true
    }

    /// Single-precision "close enough": within a few representable values of each other.
    static func almostEqual32(_ a: Float, _ b: Float) -> Bool {
        if a == b { return true }
        if a.isNaN || b.isNaN { return false }
        let x = Int64(Int32(bitPattern: a.bitPattern)), y = Int64(Int32(bitPattern: b.bitPattern))
        if (x < 0) != (y < 0) { return false }
        return Swift.abs(x - y) <= 10
    }

    public static func strictEqual(_ a: Value, _ b: Value) -> Bool {
        guard a.type == b.type else { return false }
        switch (a, b) {
        case (.point2D(let x1, let y1), .point2D(let x2, let y2)): return x1 == x2 && y1 == y2
        case (.point3D(let x1, let y1, let z1), .point3D(let x2, let y2, let z2)): return x1 == x2 && y1 == y2 && z1 == z2
        case (.money, .money): return MoneyOps.strictEqual(a, b)
        case (.float(let x), .float(let y)), (.percent(let x), .percent(let y)), (.time(let x), .time(let y)):
            return x == y
        case (.word(let x), .word(let y)), (.setWord(let x), .setWord(let y)), (.getWord(let x), .getWord(let y)),
            (.litWord(let x), .litWord(let y)), (.refinement(let x), .refinement(let y)), (.issue(let x), .issue(let y)):
            return x.sym == y.sym
        case (.string(let x), .string(let y)), (.file(let x), .file(let y)), (.url(let x), .url(let y)),
            (.tag(let x), .tag(let y)), (.email(let x), .email(let y)), (.ref(let x), .ref(let y)):
            return compareText(x, y, caseSensitive: true) == 0
        case (.block(let x), .block(let y)), (.paren(let x), .paren(let y)), (.hash(let x), .hash(let y)),
            (.path(let x), .path(let y)), (.setPath(let x), .setPath(let y)), (.getPath(let x), .getPath(let y)),
            (.litPath(let x), .litPath(let y)):
            return blocksEqual(x, y, strict: true)
        case (.tuple(let t), .tuple(let u)): return t == u
        case (.date(let x), .date(let y)): return x == y
        case (.char(let x), .char(let y)): return x == y
        default: return equal(a, b)
        }
    }

    /// `same?`: identical scalars, or the very same series at the same position.
    public static func same(_ a: Value, _ b: Value) -> Bool {
        guard a.type == b.type else { return false }
        switch (a, b) {
        case (.money, .money): return MoneyOps.strictEqual(a, b)
        case (.block(let x), .block(let y)), (.paren(let x), .paren(let y)), (.hash(let x), .hash(let y)),
            (.path(let x), .path(let y)), (.setPath(let x), .setPath(let y)), (.getPath(let x), .getPath(let y)),
            (.litPath(let x), .litPath(let y)):
            return x.buf === y.buf && x.index == y.index
        case (.string(let x), .string(let y)), (.file(let x), .file(let y)), (.url(let x), .url(let y)),
            (.tag(let x), .tag(let y)), (.email(let x), .email(let y)), (.ref(let x), .ref(let y)):
            return x.buf === y.buf && x.index == y.index
        case (.binary(let x), .binary(let y)): return x.buf === y.buf && x.index == y.index
        case (.map(let x), .map(let y)): return x === y
        case (.object(let x), .object(let y)), (.error(let x), .error(let y)): return x === y
        case (.bitset(let x), .bitset(let y)): return x === y
        case (.image(let x, let hx), .image(let y, let hy)): return x === y && hx == hy
        case (.word(let x), .word(let y)), (.setWord(let x), .setWord(let y)), (.getWord(let x), .getWord(let y)),
            (.litWord(let x), .litWord(let y)):
            return x.sym == y.sym && x.ctx === y.ctx
        case (.float(let x), .float(let y)), (.percent(let x), .percent(let y)), (.time(let x), .time(let y)):
            return x.bitPattern == y.bitPattern || x == y
        default: return strictEqual(a, b)
        }
    }

    public static func compareText(_ x: Str, _ y: Str, caseSensitive: Bool) -> Int {
        let a = x.buf.s
        let b = y.buf.s
        var i = x.head
        var j = y.head
        while i < a.count && j < b.count {
            var c = a[i]
            var d = b[j]
            if !caseSensitive {
                c = foldCase(c)
                d = foldCase(d)
            }
            if c != d { return c < d ? -1 : 1 }
            i += 1
            j += 1
        }
        let ra = a.count - i
        let rb = b.count - j
        return ra == rb ? 0 : (ra < rb ? -1 : 1)
    }

    /// Simple case folding for comparisons (ASCII fast path, Unicode lower-casing otherwise).
    @inline(__always)
    public static func foldCase(_ c: UInt32) -> UInt32 {
        if c < 128 { return (c >= 65 && c <= 90) ? c + 32 : c }
        guard let u = Unicode.Scalar(c) else { return c }
        let low = u.properties.lowercaseMapping.unicodeScalars
        return low.count == 1 ? low.first!.value : c
    }

    /// -1, 0 or 1; nil when the two values cannot be ordered.
    public static func order(_ a: Value, _ b: Value, caseSensitive: Bool = false) -> Int? {
        func cmp<T: Comparable>(_ x: T, _ y: T) -> Int { x < y ? -1 : (x > y ? 1 : 0) }
        switch (a, b) {
        case (.integer(let x), .integer(let y)): return cmp(x, y)
        case (.integer, .float), (.float, .integer), (.float, .float), (.integer, .percent), (.percent, .integer),
            (.float, .percent), (.percent, .float), (.percent, .percent):
            let x = number(a)!
            let y = number(b)!
            if x.isNaN || y.isNaN { return nil }
            return cmp(x, y)
        case (.char(let x), .char(let y)): return cmp(x, y)
        case (.char(let c), .integer(let i)): return cmp(Int64(c), Int64(i))
        case (.integer(let i), .char(let c)): return cmp(Int64(i), Int64(c))
        case (.time(let x), .time(let y)): return cmp(x, y)
        case (.time(let x), .integer(let n)): return cmp(x, Double(n))
        case (.integer(let n), .time(let y)): return cmp(Double(n), y)
        case (.time(let x), .float(let f)), (.float(let f), .time(let x)):
            if f.isNaN { return nil }
            if case .time = a { return cmp(x, f) }
            return cmp(f, x)
        case (.date(let x), .date(let y)): return cmp(DateOps.instant(x), DateOps.instant(y))
        case (.pair(let x1, let y1), .pair(let x2, let y2)):
            let c = cmp(x1, x2)
            return c != 0 ? c : cmp(y1, y2)
        case (.point2D(let x1, let y1), .point2D(let x2, let y2)):
            let c = cmp(x1, x2)
            return c != 0 ? c : cmp(y1, y2)
        case (.tuple(let t), .tuple(let u)):
            let n = Swift.max(Int(t.count), Int(u.count))
            for i in 0..<n {
                let c = cmp(i < Int(t.count) ? t[i] : 0, i < Int(u.count) ? u[i] : 0)
                if c != 0 { return c }
            }
            return 0
        case (.logic(let x), .logic(let y)): return cmp(x ? 1 : 0, y ? 1 : 0)
        case (.none, .none): return 0
        case (.string(let x), .string(let y)), (.file(let x), .file(let y)), (.url(let x), .url(let y)),
            (.tag(let x), .tag(let y)), (.email(let x), .email(let y)), (.ref(let x), .ref(let y)):
            return compareText(x, y, caseSensitive: caseSensitive)
        case (.word(let x), .word(let y)), (.setWord(let x), .setWord(let y)), (.getWord(let x), .getWord(let y)),
            (.litWord(let x), .litWord(let y)), (.refinement(let x), .refinement(let y)), (.issue(let x), .issue(let y)):
            let l = caseSensitive ? x.name : x.name.lowercased()
            let r = caseSensitive ? y.name : y.name.lowercased()
            return cmp(l, r)
        case (.binary(let x), .binary(let y)):
            let l = x.buf.bytes[x.head...]
            let r = y.buf.bytes[y.head...]
            return l.lexicographicallyPrecedes(r) ? -1 : (r.lexicographicallyPrecedes(l) ? 1 : 0)
        case (.block(let x), .block(let y)), (.paren(let x), .paren(let y)), (.hash(let x), .hash(let y)),
            (.path(let x), .path(let y)), (.setPath(let x), .setPath(let y)), (.getPath(let x), .getPath(let y)),
            (.litPath(let x), .litPath(let y)):
            var i = x.head
            var j = y.head
            while i < x.buf.cells.count && j < y.buf.cells.count {
                let l = x.buf.cells[i]
                let r = y.buf.cells[j]
                if let c = order(l, r, caseSensitive: caseSensitive) {
                    if c != 0 { return c }
                } else if l.type == .money && r.type == .money {
                    return nil  // different currencies cannot be ordered
                } else if l.type != r.type {
                    return cmp(l.type.rawValue, r.type.rawValue)
                }
                i += 1
                j += 1
            }
            return cmp(x.buf.cells.count - i, y.buf.cells.count - j)
        case (.money, _), (_, .money):
            return MoneyOps.order(a, b)
        case (.vector(let x), .vector(let y)):
            return VectorOps.order(x, y)
        default: return nil
        }
    }

    /// Total order used by `sort`: comparable values by value, otherwise by datatype.
    public static func sortOrder(_ a: Value, _ b: Value, caseSensitive: Bool) -> Int {
        if case .money(let x) = a, case .money(let y) = b { return MoneyOps.sortOrder(x, y) }
        if let c = order(a, b, caseSensitive: caseSensitive) { return c }
        let x = a.type.rawValue
        let y = b.type.rawValue
        return x < y ? -1 : (x > y ? 1 : 0)
    }
}
