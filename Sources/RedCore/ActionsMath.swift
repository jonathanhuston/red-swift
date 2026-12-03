import Foundation

/// A small deterministic generator behind `random`, so `random/seed` gives repeatable runs.
struct RandomSource {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15

    mutating func seed(_ s: UInt64) { state = s &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<n.
    mutating func below(_ n: UInt64) -> UInt64 { n == 0 ? 0 : next() % n }
    /// Uniform in 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Bitsets store the membership bits for the code points they cover; `complemented` says that
/// every code point beyond the stored bytes is a member (upstream's "not" flag).
enum BitsetOps {
    static func contains(_ bs: BitsetObject, _ cp: UInt32) -> Bool {
        let byte = Int(cp >> 3)
        if byte >= bs.bytes.count { return bs.complemented }
        return bs.bytes[byte] & (0x80 >> UInt8(cp & 7)) != 0
    }

    static func setBit(_ bs: BitsetObject, _ cp: UInt32, _ on: Bool) {
        let byte = Int(cp >> 3)
        if byte >= bs.bytes.count {
            if on == bs.complemented { return }
            bs.bytes.append(contentsOf: repeatElement(bs.complemented ? 0xFF : 0, count: byte + 1 - bs.bytes.count))
        }
        let mask: UInt8 = 0x80 >> UInt8(cp & 7)
        if on { bs.bytes[byte] |= mask } else { bs.bytes[byte] &= ~mask }
    }

    static func complement(_ bs: BitsetObject) -> BitsetObject {
        let out = BitsetObject()
        out.bytes = ContiguousArray(bs.bytes.map { ~$0 })
        out.complemented = !bs.complemented
        return out
    }

    /// Sets or clears the members named by a spec: a char, an integer, a string, or a block of
    /// those with `a - b` ranges.
    static func apply(_ I: Interpreter, _ bs: BitsetObject, _ spec: Value, on: Bool) throws(Signal) {
        switch spec {
        case .char(let c): setBit(bs, c, on)
        case .integer(let n):
            if n < 0 { throw I.error("script", "invalid-arg", spec) }
            setBit(bs, UInt32(n), on)
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s):
            for c in s.buf.s[s.head...] { setBit(bs, c, on) }
        case .binary(let b):
            for (i, byte) in b.buf.bytes[b.head...].enumerated() {
                for k in 0..<8 where byte & (0x80 >> UInt8(k)) != 0 { setBit(bs, UInt32(i * 8 + k), on) }
            }
        case .bitset(let other):
            for (i, byte) in other.bytes.enumerated() {
                for k in 0..<8 where byte & (0x80 >> UInt8(k)) != 0 { setBit(bs, UInt32(i * 8 + k), on) }
            }
        case .block(let blk):
            let cells = blk.buf.cells
            var i = blk.head
            while i < cells.count {
                if case .word(let w) = cells[i], w.name.lowercased() == "not" {
                    i += 1
                    continue
                }
                if i + 2 < cells.count, case .word(let dash) = cells[i + 1], dash.name == "-" {
                    guard let lo = Numeric.int32(cells[i]), let hi = Numeric.int32(cells[i + 2]), lo >= 0, hi >= lo else {
                        throw I.error("script", "invalid-arg", cells[i])
                    }
                    for c in lo...hi { setBit(bs, UInt32(c), on) }
                    i += 3
                } else {
                    try apply(I, bs, cells[i], on: on)
                    i += 1
                }
            }
        default:
            throw I.error("script", "invalid-arg", spec)
        }
    }

    /// Builds a bitset from a `make bitset!` / `charset` spec.
    static func make(_ I: Interpreter, _ spec: Value) throws(Signal) -> BitsetObject {
        let bs = BitsetObject()
        switch spec {
        case .integer(let n):
            if n < 0 { throw I.error("script", "invalid-arg", spec) }
            bs.bytes = ContiguousArray(repeating: 0, count: Swift.max(1, (Int(n) + 7) / 8))
            return bs
        case .float(let f):
            guard f.isFinite, f >= 0, f < 1e9 else { throw I.error("script", "invalid-arg", spec) }
            bs.bytes = ContiguousArray(repeating: 0, count: Swift.max(1, (Int(f) + 7) / 8))
            return bs
        case .binary(let b):
            bs.bytes = ContiguousArray(b.buf.bytes[b.head...])
            if bs.bytes.isEmpty { bs.bytes = [0] }
            return bs
        case .bitset(let other):
            bs.bytes = other.bytes
            bs.complemented = other.complemented
            return bs
        default:
            try apply(I, bs, spec, on: true)
            if bs.bytes.isEmpty { bs.bytes = [0] }
            if case .block(let blk) = spec, case .word(let w)? = blk.buf.cells[blk.head...].first, w.name.lowercased() == "not" {
                return complement(bs)
            }
            return bs
        }
    }

    enum Op { case and, or, xor, exclude }

    /// Bytewise combination following upstream's length and flag rules.
    static func combine(_ a: BitsetObject, _ b: BitsetObject, _ op: Op) -> BitsetObject {
        let out = BitsetObject()
        out.complemented = a.complemented != b.complemented
        let lo = Swift.min(a.bytes.count, b.bytes.count)
        for i in 0..<lo {
            switch op {
            case .and: out.bytes.append(a.bytes[i] & b.bytes[i])
            case .or: out.bytes.append(a.bytes[i] | b.bytes[i])
            case .xor: out.bytes.append(a.bytes[i] ^ b.bytes[i])
            case .exclude: out.bytes.append(a.bytes[i] & ~b.bytes[i])
            }
        }
        let longer = a.bytes.count > b.bytes.count ? a : b
        switch op {
        case .or, .xor:
            out.bytes.append(contentsOf: longer.bytes[lo...])
        case .exclude:
            if a.bytes.count > b.bytes.count { out.bytes.append(contentsOf: a.bytes[lo...]) }
        case .and:
            break
        }
        return out
    }
}

extension Natives {
    static func registerMath(_ I: Interpreter) {
        I.def("add", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.math(I, .add, I.stack[b], I.stack[b + 1]) }
        I.def("subtract", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.math(I, .sub, I.stack[b], I.stack[b + 1]) }
        I.def("multiply", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.math(I, .mul, I.stack[b], I.stack[b + 1]) }
        I.def("divide", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.math(I, .div, I.stack[b], I.stack[b + 1]) }
        I.def("remainder", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.math(I, .rem, I.stack[b], I.stack[b + 1]) }
        I.def("negate", "number") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .bitset(let bs) = I.stack[b] { return .bitset(BitsetOps.complement(bs)) }
            return try Numeric.negate(I, I.stack[b])
        }
        I.def("absolute", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.absolute(I, I.stack[b]) }
        I.def("power", "number exponent") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.power(I, I.stack[b], I.stack[b + 1]) }
        I.def("even?", "number") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .integer(let i): return .logic(i & 1 == 0)
            case .char(let c): return .logic(c & 1 == 0)
            case .float(let f), .percent(let f), .time(let f):
                guard f.isFinite else { throw I.error("script", "invalid-arg", I.stack[b]) }
                // (beyond 2^53 every double is an even whole number)
                return .logic(Swift.abs(f) >= 9.0e15 || Int64(f.rounded(.towardZero)) & 1 == 0)
            case .money(let m): return .logic((m.magnitude / MoneyObject.scale) % 2 == 0)
            default: throw I.error("script", "invalid-arg", I.stack[b])
            }
        }
        I.def("odd?", "number") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .integer(let i): return .logic(i & 1 != 0)
            case .char(let c): return .logic(c & 1 != 0)
            case .float(let f), .percent(let f), .time(let f):
                guard f.isFinite else { throw I.error("script", "invalid-arg", I.stack[b]) }
                return .logic(Swift.abs(f) < 9.0e15 && Int64(f.rounded(.towardZero)) & 1 != 0)
            case .money(let m): return .logic((m.magnitude / MoneyObject.scale) % 2 != 0)
            default: throw I.error("script", "invalid-arg", I.stack[b])
            }
        }

        func bitwise(_ name: String, _ intOp: @escaping (Int32, Int32) -> Int32, _ logicOp: @escaping (Bool, Bool) -> Bool) {
            I.def(name, "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                switch (I.stack[b], I.stack[b + 1]) {
                case (.integer(let x), .integer(let y)): return .integer(intOp(x, y))
                case (.logic(let x), .logic(let y)): return .logic(logicOp(x, y))
                case (.char(let x), .char(let y)): return .char(UInt32(bitPattern: intOp(Int32(x), Int32(y))))
                case (.char(let x), .integer(let y)): return .char(UInt32(bitPattern: intOp(Int32(x), y)))
                case (.integer(let x), .char(let y)): return .integer(intOp(x, Int32(y)))
                case (.pair(let x1, let y1), .pair(let x2, let y2)): return .pair(intOp(x1, x2), intOp(y1, y2))
                case (.tuple(let t), .tuple(let u)):
                    var out = Tuple(Array(repeating: 0, count: Swift.max(Int(t.count), Int(u.count))))
                    for i in 0..<Int(out.count) {
                        let l = i < Int(t.count) ? Int32(t[i]) : 0
                        let r = i < Int(u.count) ? Int32(u[i]) : 0
                        out[i] = UInt8(truncatingIfNeeded: intOp(l, r))
                    }
                    return .tuple(out)
                case (.binary(let x), .binary(let y)):
                    let n = Swift.max(x.length, y.length)
                    var out = ContiguousArray<UInt8>()
                    for i in 0..<n {
                        let l = i < x.length ? Int32(x.buf.bytes[x.head + i]) : 0
                        let r = i < y.length ? Int32(y.buf.bytes[y.head + i]) : 0
                        out.append(UInt8(truncatingIfNeeded: intOp(l, r)))
                    }
                    return .binary(Bin(BinaryBuffer(out)))
                case (.bitset(let x), .bitset(let y)):
                    return .bitset(BitsetOps.combine(x, y, name == "and~" ? .and : (name == "or~" ? .or : .xor)))
                case (.vector(let v), _):
                    return try VectorOps.math(I, name == "and~" ? .and : (name == "or~" ? .or : .xor), v, I.stack[b + 1])
                case (.typeset(let x), .typeset(let y)):
                    let bits = UInt64(bitPattern: Int64(intOp(Int32(truncatingIfNeeded: x.bits), Int32(truncatingIfNeeded: y.bits))))
                    _ = bits
                    switch name {
                    case "and~": return .typeset(Typeset(bits: x.bits & y.bits))
                    case "or~": return .typeset(Typeset(bits: x.bits | y.bits))
                    default: return .typeset(Typeset(bits: x.bits ^ y.bits))
                    }
                default:
                    throw I.error("script", "invalid-type", .datatype(I.stack[b + 1].type))
                }
            }
        }
        bitwise("and~", { $0 & $1 }, { $0 && $1 })
        bitwise("or~", { $0 | $1 }, { $0 || $1 })
        bitwise("xor~", { $0 ^ $1 }, { $0 != $1 })
        I.def("complement", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .integer(let i): return .integer(~i)
            case .logic(let l): return .logic(!l)
            case .tuple(let t): return .tuple(Tuple(t.bytes.map { ~$0 }))
            case .binary(let x): return .binary(Bin(BinaryBuffer(ContiguousArray(x.buf.bytes[x.head...].map { ~$0 }))))
            case .bitset(let bs):
                return .bitset(BitsetOps.complement(bs))
            case .typeset(let ts):
                return .typeset(Typeset(bits: ~ts.bits & Typeset(TypeID.userTypes).bits))
            default: throw I.error("script", "invalid-type", .datatype(I.stack[b].type))
            }
        }
        I.def("complement?", "bits") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .bitset(let bs) = I.stack[b] { return .logic(bs.complemented) }
            return .logic(false)
        }

        I.def("round", "n to scale even down half-down floor ceiling half-ceiling") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            var mode = 0  // half away from zero
            if I.on(b, 3) { mode = 1 }  // even
            if I.on(b, 4) { mode = 2 }  // down (toward zero)
            if I.on(b, 5) { mode = 3 }  // half-down
            if I.on(b, 6) { mode = 4 }  // floor
            if I.on(b, 7) { mode = 5 }  // ceiling
            if I.on(b, 8) { mode = 6 }  // half-ceiling
            if case .money(let m) = v { return try MoneyOps.round(I, m, scale: I.on(b, 1) ? I.stack[b + 2] : nil, mode: mode) }
            func r(_ x: Double) -> Double {
                switch mode {
                case 1: return x.rounded(.toNearestOrEven)
                case 2: return x.rounded(.towardZero)
                case 3:
                    let f = x.rounded(.towardZero)
                    return Swift.abs(x - f) > 0.5 ? x.rounded(.toNearestOrAwayFromZero) : f
                case 4: return x.rounded(.down)
                case 5: return x.rounded(.up)
                case 6: return (x + 0.5).rounded(.down)
                default: return x.rounded(.toNearestOrAwayFromZero)
                }
            }
            var scale = 1.0
            var scaleIsFloat = false
            if I.on(b, 1), case .pair(let x, let y) = v, case .pair(let sx, let sy) = I.stack[b + 2] {
                @MainActor func step(_ n: Int32, _ s: Int32) -> Int32 {
                    s == 0 ? n : Int32(clamping: safeInt(r(Double(n) / Double(Swift.abs(s))) * Double(Swift.abs(s))))
                }
                return .pair(step(x, sx), step(y, sy))
            }
            if I.on(b, 1), case .point2D(let x, let y) = v, case .point2D(let sx, let sy) = I.stack[b + 2] {
                // a point scale rounds each coordinate to its own step
                func step(_ n: Float, _ s: Float) -> Float { s == 0 ? n : Float(r(Double(n) / Double(Swift.abs(s))) * Double(Swift.abs(s))) }
                return .point2D(step(x, sx), step(y, sy))
            }
            if I.on(b, 1) {
                guard let s = Numeric.double(I.stack[b + 2]) else { throw I.error("script", "invalid-arg", I.stack[b + 2]) }
                if s == 0 { return v }  // a zero scale leaves the value as it is
                scale = Swift.abs(s)
                if case .integer = I.stack[b + 2] {} else { scaleIsFloat = true }
            }
            func apply(_ x: Double) -> Double { r(x / scale) * scale }
            switch v {
            case .integer(let i):
                if !I.on(b, 1) { return v }
                let out = apply(Double(i))
                return scaleIsFloat ? .float(out) : .int(safeInt(out))
            case .float(let f):
                let out = apply(f)
                if I.on(b, 1) && !scaleIsFloat {
                    guard out >= -2147483648, out <= 2147483647 else { return .float(out) }
                    return .int(safeInt(out))
                }
                return .float(out)
            case .percent(let f):
                if !I.on(b, 1) { scale = 0.01 }
                return .percent(apply(f))
            case .time(let t):
                return .time(apply(t))
            case .pair(let x, let y):
                return .pair(Int32(clamping: safeInt(apply(Double(x)))), Int32(clamping: safeInt(apply(Double(y)))))
            case .point2D(let x, let y):
                return .point2D(Float(apply(Double(x))), Float(apply(Double(y))))
            case .point3D(let x, let y, let z):
                return .point3D(Float(apply(Double(x))), Float(apply(Double(y))), Float(apply(Double(z))))
            default:
                throw I.error("script", "invalid-arg", v)
            }
        }

        func predicate(_ name: String, _ slot: String, _ test: @escaping (Interpreter, Value) throws(Signal) -> Bool) {
            I.def(name, slot) { (I: Interpreter, b: Int) throws(Signal) -> Value in .logic(try test(I, I.stack[b])) }
        }
        predicate("zero?", "value") { I, v throws(Signal) in
            guard let z = Numeric.isZero(v) else { throw I.error("script", "invalid-arg", v) }
            return z
        }
        predicate("negative?", "number") { I, v throws(Signal) in
            guard let s = Numeric.sign(v) else { throw I.error("script", "invalid-arg", v) }
            return s < 0
        }
        predicate("positive?", "number") { I, v throws(Signal) in
            guard let s = Numeric.sign(v) else { throw I.error("script", "invalid-arg", v) }
            return s > 0
        }
        predicate("NaN?", "value") { _, v throws(Signal) in
            if case .float(let f) = v { return f.isNaN }
            return false
        }
        I.def("sign?", "number") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = Numeric.sign(I.stack[b]) else { throw I.error("script", "invalid-arg", I.stack[b]) }
            return .int(s)
        }

        func trig(_ name: String, _ slot: String, inverse: Bool, _ f: @escaping (Double) -> Double) {
            I.def(name, "\(slot) radians") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                guard var x = Numeric.double(I.stack[b]) else { throw I.error("script", "invalid-arg", I.stack[b]) }
                let radians = I.on(b, 1)
                if !inverse && !radians { x = x * Double.pi / 180 }
                var r = f(x)
                if inverse && !radians { r = r * 180 / Double.pi }
                return .float(r)
            }
        }
        trig("sine", "angle", inverse: false) { x in
            let r = sin(x)
            return Swift.abs(r) < 1e-15 ? 0 : r
        }
        trig("cosine", "angle", inverse: false) { x in
            let r = cos(x)
            return Swift.abs(r) < 1e-15 ? 0 : r
        }
        trig("tangent", "angle", inverse: false) { x in
            let r = tan(x)
            return Swift.abs(r) < 1e-15 ? 0 : r
        }
        trig("arcsine", "sine", inverse: true, asin)
        trig("arccosine", "cosine", inverse: true, acos)
        trig("arctangent", "tangent", inverse: true, atan)
        I.def("arctangent2", "y x radians") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let y = Numeric.double(I.stack[b]), let x = Numeric.double(I.stack[b + 1]) else {
                throw I.error("script", "invalid-arg", I.stack[b])
            }
            let r = atan2(y, x)
            return .float(I.on(b, 2) ? r : r * 180 / Double.pi)
        }
        func unary(_ name: String, _ f: @escaping (Double) -> Double) {
            I.def(name, "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                guard let x = Numeric.double(I.stack[b]) else { throw I.error("script", "invalid-arg", I.stack[b]) }
                return .float(f(x))
            }
        }
        unary("log-2", log2)
        unary("log-10", log10)
        unary("log-e", log)
        unary("exp", exp)
        unary("square-root", sqrt)

        I.def("shift", "data bits left logical") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .integer(let x) = I.stack[b], case .integer(let n) = I.stack[b + 1] else {
                throw I.error("script", "invalid-arg", I.stack[b])
            }
            let k = Int32(n & 31)
            if I.on(b, 2) { return .integer(x << k) }
            if I.on(b, 3) { return .integer(Int32(bitPattern: UInt32(bitPattern: x) >> UInt32(k))) }
            return .integer(x >> k)
        }
        I.def("as-pair", "x y") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let x = Numeric.double(I.stack[b]), let y = Numeric.double(I.stack[b + 1]) else {
                throw I.error("script", "invalid-arg", I.stack[b])
            }
            guard x.isFinite, y.isFinite else { throw I.error("script", "invalid-arg", x.isFinite ? I.stack[b + 1] : I.stack[b]) }
            return .pair(Int32(clamping: safeInt(x)), Int32(clamping: safeInt(y)))
        }
        I.def("as-point2D", "x y") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let x = Numeric.double(I.stack[b]), let y = Numeric.double(I.stack[b + 1]) else {
                throw I.error("script", "invalid-arg", I.stack[b])
            }
            return .point2D(Float(x), Float(y))
        }
        I.def("as-point3D", "x y z") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let x = Numeric.double(I.stack[b]), let y = Numeric.double(I.stack[b + 1]),
                let z = Numeric.double(I.stack[b + 2])
            else { throw I.error("script", "invalid-arg", I.stack[b]) }
            return .point3D(Float(x), Float(y), Float(z))
        }

        I.def("random", "value seed secure only") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if I.on(b, 1) {
                var h: UInt64 = 0
                switch v {
                case .integer(let i): h = UInt64(bitPattern: Int64(i))
                case .float(let f), .time(let f): h = f.bitPattern
                case .date(let d): h = DateOps.instant(d).bitPattern
                default:
                    for c in Molder.mold(v).unicodeScalars { h = h &* 31 &+ UInt64(c.value) }
                }
                I.rng.seed(h)
                return .unset
            }
            if I.on(b, 3), let s = SeriesRef(v) {
                if s.length == 0 { return .none }
                return s.element(s.index + Int(I.rng.below(UInt64(s.length))))
            }
            switch v {
            case .integer(let n):
                if n == 0 { return v }
                let r = Int32(I.rng.below(UInt64(Swift.abs(Int64(n))))) + 1
                return .integer(n < 0 ? -r : r)
            case .float(let f): return .float(I.rng.unit() * f)
            case .money(let m):
                if m.units == 0 { return v }
                // uniform over the amount's 1/100000 units
                let span = UInt64(Swift.min(m.magnitude, Int128(UInt64.max - 1)))
                let r = Int128(I.rng.below(span + 1))
                return .money(MoneyObject(units: m.units < 0 ? -r : r, currency: m.currency))
            case .percent(let f): return .percent(I.rng.unit() * f)
            case .time(let t): return .time((I.rng.unit() * t).rounded(.down))
            case .char(let c): return .char(c == 0 ? 0 : UInt32(I.rng.below(UInt64(c))) + 1)
            case .logic: return .logic(I.rng.next() & 1 == 1)
            case .pair(let x, let y):
                @MainActor func part(_ n: Int32) -> Int32 {
                    if n == 0 { return 0 }
                    let r = Int32(I.rng.below(UInt64(Swift.abs(Int64(n))))) + 1
                    return n < 0 ? -r : r
                }
                return .pair(part(x), part(y))
            case .tuple(let t):
                return .tuple(Tuple(t.bytes.map { $0 == 0 ? 0 : UInt8(I.rng.below(UInt64($0) + 1)) }))
            default:
                guard let s = SeriesRef(v) else { throw I.error("script", "invalid-arg", v) }
                // shuffle in place (Fisher-Yates)
                let lo = s.index
                let n = s.length
                if n < 2 { return v }
                switch s {
                case .block(_, let t):
                    try SeriesOps.rearrange(I, t.buf, action: "random", done: "randomized", index: lo, part: n) { () throws(Signal) in
                        // (the owner's handler may have shrunk the series meanwhile)
                        var i = Swift.min(n, t.buf.cells.count - lo) - 1
                        while i > 0 {
                            let j = Int(I.rng.below(UInt64(i + 1)))
                            t.buf.cells.swapAt(lo + i, lo + j)
                            i -= 1
                        }
                    }
                case .text(_, let t):
                    var i = n - 1
                    while i > 0 {
                        let j = Int(I.rng.below(UInt64(i + 1)))
                        t.buf.s.swapAt(lo + i, lo + j)
                        i -= 1
                    }
                case .bin(let t):
                    var i = n - 1
                    while i > 0 {
                        let j = Int(I.rng.below(UInt64(i + 1)))
                        t.buf.bytes.swapAt(lo + i, lo + j)
                        i -= 1
                    }
                }
                return v
            }
        }
    }
}
