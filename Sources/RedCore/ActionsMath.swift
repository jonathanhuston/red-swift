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

enum BitsetOps {
    static func contains(_ bs: BitsetObject, _ cp: UInt32) -> Bool {
        let byte = Int(cp >> 3)
        let hit = byte < bs.bytes.count && bs.bytes[byte] & (0x80 >> UInt8(cp & 7)) != 0
        return hit != bs.complemented
    }

    static func setBit(_ bs: BitsetObject, _ cp: UInt32, _ on: Bool) {
        let byte = Int(cp >> 3)
        if byte >= bs.bytes.count {
            if !on { return }
            bs.bytes.append(contentsOf: repeatElement(0, count: byte + 1 - bs.bytes.count))
        }
        let mask: UInt8 = 0x80 >> UInt8(cp & 7)
        if on { bs.bytes[byte] |= mask } else { bs.bytes[byte] &= ~mask }
    }

    static func set(_ bs: BitsetObject, _ sel: Value, on: Bool) {
        let flag = on != bs.complemented
        switch sel {
        case .char(let c): setBit(bs, c, flag)
        case .integer(let n): if n >= 0 { setBit(bs, UInt32(n), flag) }
        case .string(let s):
            for c in s.buf.s[s.head...] { setBit(bs, c, flag) }
        default: break
        }
    }

    /// Fills a bitset from a `make bitset!` / `charset` spec.
    static func add(_ I: Interpreter, _ bs: BitsetObject, _ spec: Value) throws(Signal) {
        switch spec {
        case .char(let c): setBit(bs, c, true)
        case .integer(let n):
            if n < 0 { throw I.error("script", "invalid-arg", spec) }
            setBit(bs, UInt32(n), true)
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s):
            for c in s.buf.s[s.head...] { setBit(bs, c, true) }
        case .binary(let b):
            bs.bytes = ContiguousArray(b.buf.bytes[b.head...])
        case .bitset(let other):
            for (i, byte) in other.bytes.enumerated() {
                if i >= bs.bytes.count { bs.bytes.append(0) }
                bs.bytes[i] |= byte
            }
        case .block(let blk):
            let cells = blk.buf.cells
            var i = blk.head
            if i < cells.count, case .word(let w) = cells[i], w.name.lowercased() == "not" {
                bs.complemented = true
                i += 1
            }
            while i < cells.count {
                // ranges: #"a" - #"z"  or  1 - 10
                if i + 2 < cells.count, case .word(let dash) = cells[i + 1], dash.name == "-" {
                    guard let lo = Numeric.int32(cells[i]), let hi = Numeric.int32(cells[i + 2]), lo >= 0, hi >= lo else {
                        throw I.error("script", "invalid-arg", cells[i])
                    }
                    for c in lo...hi { setBit(bs, UInt32(c), true) }
                    i += 3
                } else {
                    try add(I, bs, cells[i])
                    i += 1
                }
            }
        default:
            throw I.error("script", "invalid-arg", spec)
        }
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
            if case .bitset(let bs) = I.stack[b] {
                let out = BitsetObject()
                out.bytes = bs.bytes
                out.complemented = !bs.complemented
                return .bitset(out)
            }
            return try Numeric.negate(I, I.stack[b])
        }
        I.def("absolute", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.absolute(I, I.stack[b]) }
        I.def("power", "number exponent") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Numeric.power(I, I.stack[b], I.stack[b + 1]) }
        I.def("even?", "number") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .integer(let i): return .logic(i & 1 == 0)
            case .char(let c): return .logic(c & 1 == 0)
            case .float(let f), .percent(let f), .time(let f): return .logic(Int64(f.rounded(.towardZero)) & 1 == 0)
            default: throw I.error("script", "invalid-arg", I.stack[b])
            }
        }
        I.def("odd?", "number") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .integer(let i): return .logic(i & 1 != 0)
            case .char(let c): return .logic(c & 1 != 0)
            case .float(let f), .percent(let f), .time(let f): return .logic(Int64(f.rounded(.towardZero)) & 1 != 0)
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
                    let out = BitsetObject()
                    let n = Swift.max(x.bytes.count, y.bytes.count)
                    for i in 0..<n {
                        let l = i < x.bytes.count ? Int32(x.bytes[i]) : 0
                        let r = i < y.bytes.count ? Int32(y.bytes[i]) : 0
                        out.bytes.append(UInt8(truncatingIfNeeded: intOp(l, r)))
                    }
                    return .bitset(out)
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
                let out = BitsetObject()
                out.bytes = bs.bytes
                out.complemented = !bs.complemented
                return .bitset(out)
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
                        var i = n - 1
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
