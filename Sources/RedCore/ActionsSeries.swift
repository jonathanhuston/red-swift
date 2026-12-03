/// Series actions: navigation, pick/poke, append/insert/change, copy, remove/take/clear,
/// find/select, and the in-place rearrangers.
extension Interpreter {
    func needSeries(_ v: Value) throws(Signal) -> SeriesRef {
        guard let s = SeriesRef(v) else { throw error("script", "invalid-arg", v) }
        return s
    }

    /// Inserts `value` into the series at buffer position `at`; returns how many elements went in.
    @discardableResult
    func insertValue(
        _ s: SeriesRef, at: Int, _ value: Value, part: Value?, only: Bool, dup: Int?, action: String
    ) throws(Signal) -> Int {
        let times = dup ?? 1
        if times <= 0 { return 0 }
        // /part on a series value selects a stretch of it first: a count (negative: the elements
        // before its position) or another position in the same series
        var value = value
        var part = part
        if let p = part, !only, let source = SeriesRef(value) {
            var lo = source.index, hi = source.count
            switch p {
            case .integer, .float:
                let n = try partCount(source, p)
                if n >= 0 {
                    hi = Swift.min(hi, lo + n)
                } else {
                    hi = lo
                    lo = Swift.max(0, lo + n)
                }
            default:
                guard let other = SeriesRef(p), other.sameBuffer(source) else { throw error("script", "invalid-part", p) }
                let q = Swift.min(other.index, source.count)
                (lo, hi) = (Swift.min(lo, q), Swift.max(lo, q))
            }
            value = copyRange(source, from: lo, count: Swift.max(0, hi - lo), deep: false)
            part = nil
        }
        switch s {
        case .block(_, let target):
            var items = ContiguousArray<Value>()
            var spliced = false
            let elementType = target.buf.elementType
            if !only || elementType != nil {
                switch value {
                case .block(let v), .paren(let v), .hash(let v), .vector(let v), .path(let v), .setPath(let v),
                    .getPath(let v), .litPath(let v):
                    spliced = true
                    var n = v.length
                    if let part { n = Swift.max(0, Swift.min(n, try partCount(SeriesRef(value)!, part))) }
                    items = ContiguousArray(v.buf.cells[v.head..<(v.head + n)])
                default: break
                }
            }
            if !spliced { items = [value] }
            if let elementType {
                // a vector only holds values of its element type
                _ = elementType
                for i in items.indices {
                    guard let fitted = VectorOps.fit(target.buf, items[i]) else { throw error("script", "invalid-arg", items[i]) }
                    items[i] = fitted
                }
            }
            if times > 1 {
                let one = items
                // a result too large to hold is an error, not an attempt
                if one.count > 0 && times > 268_435_456 / one.count { throw error("internal", "no-memory") }
                for _ in 1..<times { items.append(contentsOf: one) }
            }
            try SeriesOps.insert(self, target.buf, at: at, items, action: action, new: value)
            return items.count
        case .text(let type, let target):
            var chars = textOf(value, for: type)
            if let part, !only, let blk = value.anyBlock, let count = Numeric.int32(part) {
                // a block's /part counts its elements (a negative count takes those before its position)
                let n = Int(count)
                let lo = n < 0 ? Swift.max(0, blk.head + n) : blk.head
                let hi = n < 0 ? blk.head : Swift.min(blk.buf.cells.count, blk.head + n)
                chars = []
                for cell in blk.buf.cells[lo..<Swift.max(lo, hi)] { chars.append(contentsOf: textOf(cell, for: type)) }
            } else if let part {
                // /part limits the characters added
                var n = chars.count
                if let count = Numeric.int32(part) {
                    n = Int(count)
                } else if let v = SeriesRef(value) {
                    n = try partCount(v, part)
                }
                chars = ContiguousArray(chars[0..<Swift.max(0, Swift.min(chars.count, n))])
            }
            if times > 1 {
                let one = chars
                // a result too large to hold is an error, not an attempt
                if one.count > 0 && times > 268_435_456 / one.count { throw error("internal", "no-memory") }
                for _ in 1..<times { chars.append(contentsOf: one) }
            }
            try SeriesOps.insertText(self, target.buf, at: at, chars, action: action)
            return chars.count
        case .bin(let target):
            var bytes = try bytesOf(value)
            if let part, case .integer(let n) = part { bytes = ContiguousArray(bytes.prefix(Swift.max(0, Int(n)))) }
            if times > 1 {
                let one = bytes
                // a result too large to hold is an error, not an attempt
                if one.count > 0 && times > 268_435_456 / one.count { throw error("internal", "no-memory") }
                for _ in 1..<times { bytes.append(contentsOf: one) }
            }
            let i = Swift.min(at, target.buf.bytes.count)
            target.buf.bytes.insert(contentsOf: bytes, at: i)
            return bytes.count
        }
    }

    func removeRange(_ s: SeriesRef, at: Int, count: Int, action: String = "remove") throws(Signal) {
        if count <= 0 { return }
        switch s {
        case .block(_, let t): try SeriesOps.remove(self, t.buf, at: at, count: count, action: action)
        case .text(_, let t): try SeriesOps.removeText(self, t.buf, at: at, count: count, action: action)
        case .bin(let t):
            let n = Swift.min(count, t.buf.bytes.count - at)
            if n > 0 { t.buf.bytes.removeSubrange(at..<(at + n)) }
        }
    }

    /// A new series holding `count` elements of `s` starting at buffer position `from`.
    func copyRange(_ s: SeriesRef, from: Int, count: Int, deep: Bool) -> Value {
        let lo = Swift.max(0, Swift.min(from, s.count))
        let n = Swift.max(0, Swift.min(count, s.count - lo))
        switch s {
        case .block(let t, let src):
            return Value.list(t, Series(SeriesOps.copy(src.buf, from: lo, count: n, deep: deep)))
        case .text(let t, let src):
            return Value.text(t, Str(StringBuffer(ContiguousArray(src.buf.s[lo..<(lo + n)]))))
        case .bin(let src):
            return .binary(Bin(BinaryBuffer(ContiguousArray(src.buf.bytes[lo..<(lo + n)]))))
        }
    }

    // MARK: Finding

    struct FindOptions {
        var part: Int?
        var only = false
        var caseSensitive = false
        var same = false
        var skip = 1
        var last = false
        var reverse = false
        var match = false
    }

    /// Length of the match of `value` at buffer position `i`, or nil.
    private func matchLength(_ s: SeriesRef, _ i: Int, _ value: Value, _ o: FindOptions, limit: Int) -> Int? {
        switch s {
        case .block(_, let b):
            let cells = b.buf.cells
            guard i < limit else { return nil }
            func eq(_ a: Value, _ v: Value) -> Bool {
                if a.type == .money || v.type == .money { return MoneyOps.findEqual(a, v) }
                if o.same { return Compare.same(a, v) }
                if o.caseSensitive { return Compare.strictEqual(a, v) }
                return Compare.equal(a, v)
            }
            if !o.only {
                switch value {
                case .datatype(let t):
                    if cells[i].type == t { return 1 }
                    if case .datatype(let u) = cells[i], u == t { return 1 }
                    return nil
                case .typeset(let ts):
                    return ts.contains(cells[i].type) ? 1 : nil
                case .block(let v), .paren(let v), .hash(let v), .path(let v), .setPath(let v), .getPath(let v), .litPath(let v):
                    let n = v.length
                    if n == 0 || i + n > limit { return nil }
                    for k in 0..<n where !eq(cells[i + k], v.buf.cells[v.head + k]) { return nil }
                    return n
                default: break
                }
            }
            return eq(cells[i], value) ? 1 : nil
        case .text(let type, let t):
            let chars = t.buf.s
            guard i < limit else { return nil }
            @inline(__always) func fold(_ c: UInt32) -> UInt32 { (o.caseSensitive || o.same) ? c : Compare.foldCase(c) }
            switch value {
            case .char(let c):
                return fold(chars[i]) == fold(c) ? 1 : nil
            case .bitset(let bs):
                return BitsetOps.contains(bs, chars[i]) ? 1 : nil
            default:
                let needle: ContiguousArray<UInt32>
                if let v = value.anyString {
                    if case .tag = value, type != .tag {
                        needle = scalars(Molder.mold(value))
                    } else {
                        needle = ContiguousArray(v.buf.s[v.head...])
                    }
                } else {
                    needle = scalars(Molder.form(value))
                }
                let n = needle.count
                if n == 0 || i + n > limit { return nil }
                for k in 0..<n where fold(chars[i + k]) != fold(needle[k]) { return nil }
                return n
            }
        case .bin(let t):
            let bytes = t.buf.bytes
            guard i < limit else { return nil }
            switch value {
            case .integer(let v): return bytes[i] == UInt8(truncatingIfNeeded: v) ? 1 : nil
            case .char(let c): return UInt32(bytes[i]) == c ? 1 : nil
            case .bitset(let bs): return BitsetOps.contains(bs, UInt32(bytes[i])) ? 1 : nil
            default:
                guard let needle = try? bytesOf(value), !needle.isEmpty, i + needle.count <= limit else { return nil }
                for k in 0..<needle.count where bytes[i + k] != needle[k] { return nil }
                return needle.count
            }
        }
    }

    /// Buffer position and length of the first match, honouring the search options.
    func findIn(_ s: SeriesRef, _ value: Value, _ o: FindOptions) -> (Int, Int)? {
        let start = s.index
        var limit = s.count
        if let p = o.part { limit = Swift.max(start, Swift.min(limit, start + p)) }
        let step = Swift.max(1, o.skip)
        if o.match { return matchLength(s, start, value, o, limit: limit).map { (start, $0) } }
        if o.reverse {
            var i = start - step
            while i >= 0 {
                if let n = matchLength(s, i, value, o, limit: s.count) { return (i, n) }
                i -= step
            }
            return nil
        }
        if o.last {
            var i = start + ((limit - start - 1) / step) * step
            while i >= start {
                if let n = matchLength(s, i, value, o, limit: limit) { return (i, n) }
                i -= step
            }
            return nil
        }
        var i = start
        while i < limit {
            if let n = matchLength(s, i, value, o, limit: limit) { return (i, n) }
            i += step
        }
        return nil
    }

}

extension Natives {
    static func registerSeries(_ I: Interpreter) {
        // navigation
        I.def("head", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, _) = I.stack[b] { return .image(img, 0) }
            return try I.needSeries(I.stack[b]).at(0)
        }
        I.def("tail", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, _) = I.stack[b] { return .image(img, img.width * img.height) }
            let s = try I.needSeries(I.stack[b])
            return s.at(s.count)
        }
        I.def("next", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, let h) = I.stack[b] { return .image(img, Swift.min(h + 1, img.width * img.height)) }
            let s = try I.needSeries(I.stack[b])
            return s.at(s.index + 1)
        }
        I.def("back", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, let h) = I.stack[b] { return .image(img, Swift.max(h - 1, 0)) }
            let s = try I.needSeries(I.stack[b])
            return s.at(s.index - 1)
        }
        I.def("skip", "series offset") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, let h) = I.stack[b] {
                guard let p = ImageOps.position(img, head: h, I.stack[b + 1], base: 0) else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
                return .image(img, p.offset)
            }
            let s = try I.needSeries(I.stack[b])
            guard let n = Numeric.int32(I.stack[b + 1]) else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
            return s.at(s.index + Int(n))
        }
        I.def("at", "series index") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, let h) = I.stack[b] {
                guard let p = ImageOps.position(img, head: h, I.stack[b + 1], base: 1) else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
                return .image(img, p.offset)
            }
            let s = try I.needSeries(I.stack[b])
            guard let n = Numeric.int32(I.stack[b + 1]) else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
            return s.at(n > 0 ? s.index + Int(n) - 1 : s.index + Int(n))
        }
        I.def("head?", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(_, let h) = I.stack[b] { return .logic(h == 0) }
            return .logic(try I.needSeries(I.stack[b]).index == 0)
        }
        I.def("tail?", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, let h) = I.stack[b] { return .logic(h >= img.width * img.height) }
            let s = try I.needSeries(I.stack[b])
            return .logic(s.index >= s.count)
        }
        I.def("index?", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if let w = I.stack[b].anyWord {
                // position of a word in its context (used for face facets)
                return w.index >= 0 ? .int(Int(w.index) + 1) : .none
            }
            // the stored position, even when the series has since shrunk below it
            let v = I.stack[b]
            if let s = v.anyBlock { return .int(s.index + 1) }
            if let s = v.anyString { return .int(s.index + 1) }
            if case .binary(let s) = v { return .int(s.index + 1) }
            if case .vector(let s) = v { return .int(s.index + 1) }
            if case .image(_, let h) = v { return .int(h + 1) }
            return .int(try I.needSeries(v).index + 1)
        }
        I.def("length?", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if let s = SeriesRef(v) { return .int(s.length) }
            switch v {
            case .map(let m): return .int(m.keys.count)
            case .object(let c), .error(let c): return .int(c.count)
            case .tuple(let t): return .int(Int(t.count))
            case .bitset(let bs): return .int(bs.bytes.count * 8)
            case .image(let img, _): return .int(img.width * img.height)
            case .none: return .none
            default: throw I.error("script", "invalid-arg", v)
            }
        }

        I.def("pick", "series index") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            var sel = I.stack[b + 1]
            if case .logic(let l) = sel { sel = .integer(l ? 1 : 2) }
            if let s = SeriesRef(v) {
                guard let n = Numeric.int32(sel) else {
                    return try I.pathGet(v, sel, path: Series(BlockBuffer()))
                }
                guard let i = I.position(s.index, Int(n), s.count) else { return .none }
                return s.element(i)
            }
            if case .bitset(let bs) = v {
                switch sel {
                case .char(let c): return .logic(BitsetOps.contains(bs, c))
                case .integer(let n): return .logic(n >= 0 && BitsetOps.contains(bs, UInt32(n)))
                default: return .logic(false)
                }
            }
            return try I.pathGet(v, sel, path: Series(BlockBuffer([v, sel])))
        }
        I.def("poke", "series index value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            var sel = I.stack[b + 1]
            let value = I.stack[b + 2]
            if case .logic(let l) = sel { sel = .integer(l ? 1 : 2) }
            if case .image(let img, let h) = v {
                try ImageOps.poke(I, img, head: h, sel, value)
                return value
            }
            if let s = SeriesRef(v) {
                guard let n = Numeric.int32(sel), let i = I.position(s.index, Int(n), s.count) else {
                    throw I.error("script", "out-of-range", sel)
                }
                switch s {
                case .block(_, let t):
                    if t.buf.elementType != nil {
                        guard let fitted = VectorOps.fit(t.buf, value) else { throw I.error("script", "invalid-arg", value) }
                        try SeriesOps.poke(I, t.buf, i, fitted)
                    } else {
                        try SeriesOps.poke(I, t.buf, i, value)
                    }
                case .text(_, let t):
                    guard case .char(let c) = value else { throw I.error("script", "invalid-arg", value) }
                    try SeriesOps.pokeChar(I, t.buf, i, c)
                case .bin(let t):
                    switch value {
                    case .integer(let n) where n >= 0 && n <= 255: t.buf.bytes[i] = UInt8(n)
                    case .char(let c) where c <= 255: t.buf.bytes[i] = UInt8(c)
                    case .integer, .char: throw I.error("script", "out-of-range", value)
                    default: throw I.error("script", "invalid-arg", value)
                    }
                }
                return value
            }
            if case .bitset(let bs) = v {
                try BitsetOps.apply(I, bs, sel, on: value.isTruthy)
                return value
            }
            _ = try I.pathSet(v, sel, value, path: Series(BlockBuffer([v, sel])))
            return value
        }

        I.def("append", "series value part length only dup count") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .bitset(let bs) = I.stack[b] {
                try BitsetOps.apply(I, bs, I.stack[b + 1], on: true)
                return I.stack[b]
            }
            let s = try I.needSeries(I.stack[b])
            let dup: Int? = I.on(b, 5) ? Numeric.int32(I.stack[b + 6]).map { Int($0) } : nil
            try I.insertValue(
                s, at: s.count, I.stack[b + 1], part: I.on(b, 2) ? I.stack[b + 3] : nil, only: I.on(b, 4), dup: dup,
                action: "append")
            // append answers with the head of the series, whatever position it was given
            return s.at(0)
        }
        I.def("insert", "series value part length only dup count") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let s = try I.needSeries(I.stack[b])
            let dup: Int? = I.on(b, 5) ? Numeric.int32(I.stack[b + 6]).map { Int($0) } : nil
            let n = try I.insertValue(
                s, at: s.index, I.stack[b + 1], part: I.on(b, 2) ? I.stack[b + 3] : nil, only: I.on(b, 4), dup: dup,
                action: "insert")
            return s.at(s.index + n)
        }
        I.def("change", "series value part range only dup count") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .image(let img, let h) = I.stack[b] { return .image(img, try ImageOps.change(I, img, head: h, I.stack[b + 1])) }
            let s = try I.needSeries(I.stack[b])
            let dup: Int? = I.on(b, 5) ? Numeric.int32(I.stack[b + 6]).map { Int($0) } : nil
            // What will be written is built (and checked) first, in a scratch series of the same
            // kind: the value may be the target itself, and a bad value must leave the target alone.
            let scratch: SeriesRef
            let material: Value
            switch s {
            case .block(let t, let target):
                let buf = BlockBuffer()
                buf.elementType = target.buf.elementType
                buf.elementBits = target.buf.elementBits
                scratch = .block(t, Series(buf))
                material = .block(Series(buf))
            case .text(let t, _):
                let buf = StringBuffer()
                scratch = .text(t, Str(buf))
                material = .string(Str(buf))
            case .bin:
                let buf = BinaryBuffer()
                scratch = .bin(Bin(buf))
                material = .binary(Bin(buf))
            }
            let n = try I.insertValue(scratch, at: 0, I.stack[b + 1], part: nil, only: I.on(b, 4), dup: dup, action: "insert")
            var replaced = n
            var start = s.index
            if I.on(b, 2) {
                let p = try I.partCount(s, I.stack[b + 3])
                if p < 0 {
                    // a negative range replaces what is before the position
                    start = Swift.max(0, s.index + p)
                    replaced = s.index - start
                } else {
                    replaced = p
                }
            }
            try I.removeRange(s, at: start, count: Swift.min(replaced, Swift.max(0, s.count - start)), action: "remove")
            if n > 0 { try I.insertValue(s, at: Swift.min(start, s.count), material, part: nil, only: false, dup: nil, action: "insert") }
            return s.at(start + n)
        }

        I.def("copy", "value part length deep types kind") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            let deep = I.on(b, 3)
            if let s = SeriesRef(v) {
                var from = s.index
                var count = s.length
                if I.on(b, 1), case .pair(let a, let c) = I.stack[b + 2] {
                    // a pair gives start and end positions, each with `at` semantics
                    @MainActor func pos(_ n: Int32) -> Int {
                        let p = n > 0 ? s.index + Int(n) - 1 : s.index + Int(n)
                        return Swift.max(0, Swift.min(p, s.count))
                    }
                    from = pos(a)
                    count = Swift.max(0, pos(c) - from)
                } else if I.on(b, 1) {
                    let n = try I.partCount(s, I.stack[b + 2])
                    if n < 0 {
                        from = Swift.max(0, s.index + n)
                        count = s.index - from
                    } else {
                        count = Swift.min(n, s.length)
                    }
                }
                SeriesOps.cycleFound = false
                let copy = I.copyRange(s, from: from, count: count, deep: deep)
                if SeriesOps.cycleFound {
                    SeriesOps.cycleFound = false
                    throw I.error("internal", "no-cycle")
                }
                return copy
            }
            switch v {
            case .object(let c):
                return .object(try I.makeObject(spec: nil, proto: c))
            case .error(let c):
                return .error(try I.makeObject(spec: nil, proto: c))
            case .map(let m):
                let out = MapObject()
                out.keys = m.keys
                out.values = deep ? ContiguousArray(m.values.map { SeriesOps.deepCopy($0, strings: true) }) : m.values
                return .map(out)
            case .bitset(let bs):
                let out = BitsetObject()
                out.bytes = bs.bytes
                out.complemented = bs.complemented
                return .bitset(out)
            case .image(let img, let h):
                return .image(try ImageOps.copy(I, img, head: h, part: I.on(b, 1) ? I.stack[b + 2] : nil), 0)
            default:
                return v
            }
        }

        I.def("remove", "series part length key key-arg") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if case .map(let m) = v {
                if I.on(b, 3) { I.mapRemove(m, I.stack[b + 4]) }
                return v
            }
            if case .none = v { return .none }
            if case .bitset(let bs) = v {
                if I.on(b, 3) { try BitsetOps.apply(I, bs, I.stack[b + 4], on: false) }
                return v
            }
            let s = try I.needSeries(v)
            if I.on(b, 3), case .block(_, let blk) = s {
                // /key: remove a key and its value
                var o = Interpreter.FindOptions()
                o.skip = 2
                if let (i, _) = I.findIn(s, I.stack[b + 4], o) { try SeriesOps.remove(I, blk.buf, at: i, count: 2) }
                return v
            }
            var n = 1
            if I.on(b, 1) { n = try I.partCount(s, I.stack[b + 2]) }
            try I.removeRange(s, at: s.index, count: Swift.min(n, s.length))
            return v
        }
        I.def("take", "series part length deep last") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if case .none = v { return .none }
            let s = try I.needSeries(v)
            let last = I.on(b, 4)
            if I.on(b, 1) {
                let n = Swift.max(0, Swift.min(try I.partCount(s, I.stack[b + 2]), s.length))
                let from = last ? s.count - n : s.index
                let out = I.copyRange(s, from: from, count: n, deep: I.on(b, 3))
                try I.removeRange(s, at: from, count: n, action: "take")
                return out
            }
            if s.length <= 0 { return .none }
            let i = last ? s.count - 1 : s.index
            let out = s.element(i)
            try I.removeRange(s, at: i, count: 1, action: "take")
            return out
        }
        I.def("clear", "series") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            switch v {
            case .none: return .none
            case .map(let m):
                m.keys.removeAll()
                m.values.removeAll()
                return v
            case .bitset(let bs):
                for i in bs.bytes.indices { bs.bytes[i] = 0 }
                return v
            default:
                let s = try I.needSeries(v)
                try I.removeRange(s, at: s.index, count: s.length, action: "clear")
                return v
            }
        }

        func findOptions(_ I: Interpreter, _ b: Int, _ s: SeriesRef) throws(Signal) -> Interpreter.FindOptions {
            // find: series value /part length /only /case /same /any /with wild /skip size /last /reverse /tail /match
            var o = Interpreter.FindOptions()
            if I.on(b, 2) { o.part = try I.partCount(s, I.stack[b + 3]) }
            o.only = I.on(b, 4)
            o.caseSensitive = I.on(b, 5)
            o.same = I.on(b, 6)
            if I.on(b, 10), let n = Numeric.int32(I.stack[b + 11]) { o.skip = Int(n) }
            o.last = I.on(b, 12)
            o.reverse = I.on(b, 13)
            return o
        }
        I.def("find", "series value part length only case same any with wild skip size last reverse tail match") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            let value = I.stack[b + 1]
            switch v {
            case .none: return .none
            case .map(let m):
                guard let i = I.mapIndex(m, value, caseSensitive: I.on(b, 5)) else { return .none }
                if case .setWord(let w) = m.keys[i] { return .word(w) }
                return m.keys[i]
            case .object(let c), .error(let c):
                guard let w = value.anyWord else { return .none }
                return c.find(w.sym) >= 0 ? .logic(true) : .none
            case .bitset(let bs):
                switch value {
                case .char(let c): return BitsetOps.contains(bs, c) ? .logic(true) : .none
                case .integer(let n): return (n >= 0 && BitsetOps.contains(bs, UInt32(n))) ? .logic(true) : .none
                default: return .none
                }
            case .typeset(let ts):
                if case .datatype(let t) = value { return ts.contains(t) ? .logic(true) : .none }
                return .none
            default:
                // a vector only holds its element type: nothing else is ever found in it
                if case .vector(let vs) = v, value.type != vs.buf.elementType { return .none }
                let s = try I.needSeries(v)
                var o = try findOptions(I, b, s)
                o.match = I.on(b, 15)
                guard let (i, n) = I.findIn(s, value, o) else { return .none }
                return s.at(I.on(b, 14) ? i + n : i)
            }
        }
        I.def("select", "series value part length only case same any with wild skip size last reverse") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            let value = I.stack[b + 1]
            switch v {
            case .none: return .none
            case .map(let m):
                return I.mapGet(m, value) ?? .none
            case .object(let c), .error(let c):
                guard let w = value.anyWord else { return .none }
                let i = c.find(w.sym)
                return i >= 0 ? c.values[Int(i)] : .none
            default:
                if case .vector(let vs) = v, value.type != vs.buf.elementType { return .none }
                let s = try I.needSeries(v)
                let o = try findOptions(I, b, s)
                guard let (i, n) = I.findIn(s, value, o) else { return .none }
                let k = i + n
                return k < s.count ? s.element(k) : .none
            }
        }
        I.def("put", "series key value case") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            let key = I.stack[b + 1]
            let value = I.stack[b + 2]
            switch v {
            case .map(let m):
                I.mapPut(m, key, value, caseSensitive: I.on(b, 3))
            case .object(let c):
                guard let w = key.anyWord else { throw I.error("script", "invalid-arg", key) }
                let i = c.find(w.sym)
                if i < 0 { throw I.error("script", "invalid-arg", key) }
                try I.setObjectField(c, Int(i), value, word: Word(w.sym, ctx: c, index: i))
            default:
                let s = try I.needSeries(v)
                guard case .block(_, let blk) = s else { throw I.error("script", "invalid-arg", v) }
                var o = Interpreter.FindOptions()
                o.caseSensitive = I.on(b, 3)
                o.only = true
                if let (i, n) = I.findIn(s, key, o) {
                    if i + n < blk.buf.cells.count {
                        try SeriesOps.poke(I, blk.buf, i + n, value)
                    } else {
                        try SeriesOps.insert(I, blk.buf, at: blk.buf.cells.count, [value], action: "append")
                    }
                } else {
                    try SeriesOps.insert(I, blk.buf, at: blk.buf.cells.count, [key, value], action: "append")
                }
            }
            return value
        }

        I.def("reverse", "series part length skip size") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            switch v {
            case .pair(let x, let y): return .pair(y, x)
            case .point2D(let x, let y): return .point2D(y, x)
            case .point3D(let x, let y, let z): return .point3D(z, y, x)
            case .tuple(let t):
                var bytes = t.bytes
                var n = bytes.count
                if I.on(b, 1) {
                    guard case .integer(let p) = I.stack[b + 2], p >= 0 else { throw I.error("script", "out-of-range", I.stack[b + 2]) }
                    n = Swift.min(n, Int(p))
                }
                var skip = 1
                if I.on(b, 3) {
                    guard case .integer(let k) = I.stack[b + 4], k > 0, n % Int(k) == 0 else {
                        throw I.error("script", "out-of-range", I.stack[b + 4])
                    }
                    skip = Int(k)
                }
                // reverse groups of `skip` bytes within the first n bytes
                var groups: [[UInt8]] = []
                var i = 0
                while i < n {
                    groups.append(Array(bytes[i..<Swift.min(i + skip, n)]))
                    i += skip
                }
                bytes.replaceSubrange(0..<n, with: groups.reversed().flatMap { $0 })
                return .tuple(Tuple(bytes))
            default: break
            }
            let s = try I.needSeries(v)
            var n = s.length
            if I.on(b, 1) { n = Swift.max(0, Swift.min(n, try I.partCount(s, I.stack[b + 2]))) }
            let lo = s.index
            let hi = lo + n
            var skip = 1
            if I.on(b, 3) {
                guard case .integer(let k) = I.stack[b + 4], k > 0, n % Int(k) == 0 else {
                    throw I.error("script", "out-of-range", I.stack[b + 4])
                }
                skip = Int(k)
            }
            // with /skip, whole records change places and keep their inner order
            @MainActor func reversed<T>(_ items: ArraySlice<T>) -> [T] {
                if skip == 1 { return items.reversed() }
                var out: [T] = []
                var i = items.endIndex - skip
                while i >= items.startIndex {
                    out.append(contentsOf: items[i..<(i + skip)])
                    i -= skip
                }
                return out
            }
            switch s {
            case .block(_, let t):
                try SeriesOps.rearrange(I, t.buf, action: "reverse", done: "reversed", index: lo, part: n) { () throws(Signal) in
                    // (the owner's handler may have shrunk the series meanwhile)
                    let l = Swift.min(lo, t.buf.cells.count)
                    var h = Swift.min(hi, t.buf.cells.count)
                    h -= (h - l) % skip
                    if h > l { t.buf.cells.replaceSubrange(l..<h, with: reversed(Array(t.buf.cells[l..<h])[...])) }
                }
            case .text(_, let t): t.buf.s.replaceSubrange(lo..<hi, with: reversed(Array(t.buf.s[lo..<hi])[...]))
            case .bin(let t): t.buf.bytes.replaceSubrange(lo..<hi, with: reversed(Array(t.buf.bytes[lo..<hi])[...]))
            }
            return v
        }
        I.def("swap", "series1 series2") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let a = try I.needSeries(I.stack[b])
            let c = try I.needSeries(I.stack[b + 1])
            guard a.length > 0, c.length > 0 else { return I.stack[b] }
            switch (a, c) {
            case (.block(_, let x), .block(_, let y)):
                let tmp = x.buf.cells[x.head]
                x.buf.cells[x.head] = y.buf.cells[y.head]
                y.buf.cells[y.head] = tmp
            case (.text(_, let x), .text(_, let y)):
                let tmp = x.buf.s[x.head]
                x.buf.s[x.head] = y.buf.s[y.head]
                y.buf.s[y.head] = tmp
            case (.bin(let x), .bin(let y)):
                let tmp = x.buf.bytes[x.head]
                x.buf.bytes[x.head] = y.buf.bytes[y.head]
                y.buf.bytes[y.head] = tmp
            default:
                throw I.error("script", "invalid-arg", I.stack[b + 1])
            }
            return I.stack[b]
        }
        I.def("move", "origin target part length") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            // follows upstream's series.reds move; the result is the target
            let from = try I.needSeries(I.stack[b])
            let to = try I.needSeries(I.stack[b + 1])
            let target = I.stack[b + 1]
            if from.index >= from.count { return target }
            var n = 1
            if I.on(b, 2) {
                n = try I.partCount(from, I.stack[b + 3])
                if n <= 0 { return target }
                n = Swift.min(n, from.length)
            }
            if from.sameBuffer(to) {
                let src = from.index, tail = from.count
                var dst = to.index
                if src <= dst && dst < src + n { return target }  // the target is inside the moved part
                if dst > src && dst != tail && n > tail - dst { return I.stack[b] }
                if dst > tail { dst = tail }
                let moved = I.copyRange(from, from: src, count: n, deep: false)
                try I.removeRange(from, at: src, count: n)
                var at = dst
                if dst > src {
                    // moving forward lands the items past the target element
                    at = dst == tail ? tail - n : dst + 1 - n
                }
                try I.insertValue(to, at: Swift.min(at, to.count), moved, part: nil, only: false, dup: nil, action: "insert")
                return target
            }
            let blockLike = { (s: SeriesRef) -> Bool in if case .block = s { return true } else { return false } }
            let textLike = { (s: SeriesRef) -> Bool in if case .text = s { return true } else { return false } }
            if (blockLike(from) && textLike(to)) || (textLike(from) && blockLike(to)) {
                throw I.error("script", "move-bad", .datatype(I.stack[b].type), .datatype(target.type))
            }
            let moved = I.copyRange(from, from: from.index, count: n, deep: false)
            try I.removeRange(from, at: from.index, count: n)
            try I.insertValue(to, at: Swift.min(to.index, to.count), moved, part: nil, only: false, dup: nil, action: "insert")
            return target
        }
        I.def("sort", "series case skip size compare comparator part length all reverse stable") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            // follows upstream's block.reds / string.reds sort and runtime/sort.reds
            let v = I.stack[b]
            let s = try I.needSeries(v)
            var lo = s.index
            var n = Swift.max(0, s.count - lo)
            if n <= 0 { return v }
            if I.on(b, 6) {
                let part = try I.partCount(s, I.stack[b + 7])
                if part < n {
                    n = part
                    if part < 0 {
                        // a negative part sorts what is before the position
                        let back = Swift.min(-part, lo)
                        lo -= back
                        n = back
                    }
                }
            }
            if n == 0 { return v }
            let caseSensitive = I.on(b, 1), all = I.on(b, 8), reverse = I.on(b, 9)
            var step = 1
            if I.on(b, 2) {
                guard let k = Numeric.int32(I.stack[b + 3]), k > 0, n % Int(k) == 0, Int(k) <= n else {
                    throw I.error("script", "invalid-refine-arg", .refinement(Word("skip")), I.stack[b + 3])
                }
                step = Int(k)
            } else if all {
                throw I.error("script", "bad-refines")
            }
            var keyOffset = 0
            var fn: Value?
            if I.on(b, 4) {
                let comparator = I.stack[b + 5]
                switch comparator {
                case .function, .native: fn = comparator
                case .integer(let k):
                    if all || !I.on(b, 2) { throw I.error("script", "bad-refines") }
                    guard k >= 1, Int(k) <= step else { throw I.error("script", "out-of-range", comparator) }
                    keyOffset = Int(k) - 1
                default:
                    throw I.error("script", "invalid-refine-arg", .refinement(Word("compare")), comparator)
                }
            }
            var records: [[Value]] = []
            records.reserveCapacity(n / step)
            var i = lo
            while i < lo + n {
                var rec: [Value] = []
                for k in 0..<step { rec.append(s.element(i + k)) }
                records.append(rec)
                i += step
            }
            /// What a comparator function is handed for one record.
            @MainActor func argument(_ rec: [Value]) -> Value {
                if !(all && I.on(b, 2)) { return rec[0] }
                switch s {
                case .block(let t, let series):
                    let buf = BlockBuffer(ContiguousArray(rec))
                    buf.elementType = series.buf.elementType
                    buf.elementBits = series.buf.elementBits
                    return Value.list(t, Series(buf))
                case .text(let t, _):
                    var chars = ContiguousArray<UInt32>()
                    for c in rec { if case .char(let ch) = c { chars.append(ch) } }
                    return Value.text(t, Str(StringBuffer(chars)))
                case .bin:
                    var bytes = ContiguousArray<UInt8>()
                    for c in rec { if case .integer(let n) = c { bytes.append(UInt8(truncatingIfNeeded: n)) } }
                    return .binary(Bin(BinaryBuffer(bytes)))
                }
            }
            var foldText = false
            if case .text = s { foldText = !caseSensitive }
            var sorter = RedSort(records: records) { (x: [Value], y: [Value]) throws(Signal) -> Int in
                if let fn {
                    // as upstream: the function sees the pair the other way round unless /reverse
                    let a = argument(x), c = argument(y)
                    let r = try I.apply(fn, reverse ? [a, c] : [c, a])
                    switch r {
                    case .logic(let l): return l ? 1 : -1
                    case .integer(let k): return Int(k)
                    case .float(let f): return f > 0 ? 1 : (f < 0 ? -1 : 0)
                    case .none: return -1
                    default: return 1
                    }
                }
                let from = all ? 0 : keyOffset
                let count = all ? step : 1
                for k in from..<(from + count) {
                    let l = reverse ? y[k] : x[k], r = reverse ? x[k] : y[k]
                    if foldText, case .char(let lc) = l, case .char(let rc) = r {
                        // strings sort without regard to case unless /case
                        let lf = Compare.foldCase(lc), rf = Compare.foldCase(rc)
                        if lf != rf { return lf < rf ? -1 : 1 }
                        continue
                    }
                    let c = Compare.sortOrder(l, r, caseSensitive: caseSensitive)
                    if c != 0 { return c }
                }
                return 0
            }
            if I.on(b, 10) { try sorter.mergeSort() } else { try sorter.quickSort() }
            let items = sorter.records.flatMap { $0 }
            switch s {
            case .block(_, let t):
                try SeriesOps.rearrange(I, t.buf, action: "sort", done: "sorted", index: lo, part: n) { () throws(Signal) in
                    for (k, item) in items.enumerated() where lo + k < t.buf.cells.count { t.buf.cells[lo + k] = item }
                }
            case .text(_, let t):
                // (a comparator function may have shrunk the series meanwhile)
                for (k, item) in items.enumerated() where lo + k < t.buf.s.count {
                    if case .char(let c) = item { t.buf.s[lo + k] = c }
                }
            case .bin(let t):
                for (k, item) in items.enumerated() where lo + k < t.buf.bytes.count {
                    if case .integer(let c) = item { t.buf.bytes[lo + k] = UInt8(truncatingIfNeeded: c) }
                }
            }
            return v
        }
        I.def("trim", "series head tail auto lines all with str") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            // follows upstream's string.reds / binary.reds / block.reds
            let v = I.stack[b]
            let head = I.on(b, 1)
            let tail = I.on(b, 2)
            let lines = I.on(b, 4)
            let all = I.on(b, 5)
            let with = I.on(b, 6)
            let withArg = I.stack[b + 7]
            if let blk = v.anyBlock {
                // blocks: every none goes
                var cells = Array(blk.buf.cells[blk.head...])
                cells.removeAll { $0.isNone }
                blk.buf.cells.replaceSubrange(blk.head..., with: cells)
                blk.buf.nl = nil
                return v
            }
            /// The characters `/with` removes (tab, LF, CR and space for a plain /all).
            @MainActor func withSet() throws(Signal) -> Set<UInt32>? {
                if !with { return [9, 10, 13, 32] }
                switch withArg {
                case .char(let c): return [c]
                case .integer(let n): return [UInt32(bitPattern: n)]
                case .binary(let bin): return Set(bin.buf.bytes[bin.head...].map { UInt32($0) })
                default:
                    guard let t = withArg.anyString else { throw I.error("script", "invalid-arg", withArg) }
                    let set = Set(t.buf.s[t.head...])
                    return set.isEmpty ? nil : set
                }
            }
            if case .binary(let bin) = v {
                var bytes = Array(bin.buf.bytes[bin.head...])
                if all && !with {
                    bytes.removeAll { $0 == 0 }
                } else if all || with {
                    if let set = try withSet() { bytes.removeAll { set.contains(UInt32($0)) } }
                } else {
                    if head || !tail { while let f = bytes.first, f == 0 { bytes.removeFirst() } }
                    if tail || !head { while let l = bytes.last, l == 0 { bytes.removeLast() } }
                }
                bin.buf.bytes.replaceSubrange(bin.head..., with: bytes)
                return v
            }
            guard let str = v.anyString else { throw I.error("script", "invalid-arg", v) }
            var chars = Array(str.buf.s[str.head...])
            func isWhite(_ c: UInt32) -> Bool {
                (c > 0 && c < 33) || c == 133 || c == 160 || c == 5760 || c == 6158 || (c >= 8192 && c <= 8202) || c == 8232
                    || c == 8233 || c == 8239 || c == 8287 || c == 12288
            }
            func isSpace(_ c: UInt32) -> Bool {
                c == 32 || c == 9 || c == 133 || c == 160 || c == 5760 || c == 6158 || (c >= 8192 && c <= 8202) || c == 8232
                    || c == 8233 || c == 8239 || c == 8287 || c == 12288
            }
            if all || with {
                if let set = try withSet() { chars.removeAll { set.contains($0) } }
            } else if lines {
                // runs of white space become one space; none at either end
                var out: [UInt32] = []
                var pad = 0
                for c in chars {
                    if isWhite(c) {
                        if pad == 1 {
                            out.append(32)
                            pad = 2
                        }
                    } else {
                        out.append(c)
                        pad = 1
                    }
                }
                if pad == 2 { out.removeLast() }
                chars = out
            } else {
                var lo = 0, hi = chars.count
                var appendLF = false
                if head || !tail { while lo < hi, isWhite(chars[lo]) { lo += 1 } }
                if tail || !head {
                    while lo < hi, isWhite(chars[hi - 1]) {
                        if chars[hi - 1] == 10 { appendLF = true }
                        hi -= 1
                    }
                }
                var out: [UInt32] = []
                if !head && !tail {
                    // the default also trims both edges of every line
                    var outside = false
                    var left: Int?
                    for c in chars[lo..<hi] {
                        if isSpace(c) {
                            if outside { continue }
                            if left == nil { left = out.count }
                        } else if c == 10 {
                            outside = true
                            if let l = left {
                                out.removeSubrange(l...)
                                left = nil
                            }
                        } else {
                            outside = false
                            left = nil
                        }
                        out.append(c)
                    }
                } else {
                    out = Array(chars[lo..<hi])
                }
                if appendLF && !tail { out.append(10) }
                chars = out
            }
            str.buf.s.replaceSubrange(str.head..., with: chars)
            return v
        }
    }
}
