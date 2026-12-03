import Foundation

public enum MathOp: Sendable {
    case add, sub, mul, div, rem

    var word: String {
        switch self {
        case .add: return "add"
        case .sub: return "subtract"
        case .mul: return "multiply"
        case .div: return "divide"
        case .rem: return "remainder"
        }
    }
}

/// Arithmetic across Red's scalar types (runtime/datatypes/integer.reds, float.reds and friends).
public enum Numeric {
    /// A value as a 32-bit integer when it is a whole-number scalar.
    public static func int32(_ v: Value) -> Int32? {
        switch v {
        case .integer(let i): return i
        case .float(let f), .percent(let f):
            guard f.isFinite, f >= -2147483648, f <= 2147483647 else { return nil }
            return Int32(f)
        case .char(let c): return Int32(truncatingIfNeeded: c)
        default: return nil
        }
    }

    public static func double(_ v: Value) -> Double? {
        switch v {
        case .integer(let i): return Double(i)
        case .float(let f), .percent(let f), .time(let f): return f
        case .char(let c): return Double(c)
        default: return nil
        }
    }

    public static func math(_ I: Interpreter, _ op: MathOp, _ a: Value, _ b: Value) throws(Signal) -> Value {
        switch (a, b) {
        case (.integer(let x), .integer(let y)):
            return try intMath(I, op, x, y)
        case (.integer, .float), (.integer, .percent), (.integer, .time),
            (.float, .integer), (.float, .float), (.float, .percent), (.float, .time), (.float, .char),
            (.percent, .integer), (.percent, .float), (.percent, .percent), (.percent, .time),
            (.time, .integer), (.time, .float), (.time, .percent), (.time, .time):
            return try floatMath(I, op, a, b)
        case (.char(let c), .integer(let y)):
            return try charMath(I, op, c, Int64(y))
        case (.char(let c), .char(let d)):
            return try charMath(I, op, c, Int64(d))
        case (.integer(let x), .char(let c)):
            return try intMath(I, op, x, Int32(truncatingIfNeeded: c))
        case (.char(let c), .float(let f)), (.char(let c), .percent(let f)):
            // the float operand is truncated first; out-of-range values overflow
            guard f.isFinite, f > -2147483649, f < 2147483648 else { throw I.error("math", "overflow") }
            return try charMath(I, op, c, Int64(f))

        case (.pair(let x1, let y1), .pair(let x2, let y2)):
            return try pairMath(I, op, x1, y1, x2, y2)
        case (.pair(let x, let y), .integer(let n)):
            return try pairMath(I, op, x, y, n, n)
        case (.pair(let x, let y), .float(let f)), (.pair(let x, let y), .percent(let f)):
            // as upstream: scaling by a float gives a point; adding one truncates it first
            switch op {
            case .mul:
                if !f.isFinite { throw I.error("script", "invalid-arg", b) }
                return .point2D(Float(Double(x) * f), Float(Double(y) * f))
            case .div:
                if f.isNaN { throw I.error("script", "invalid-arg", b) }
                return .point2D(Float(Double(x) / f), Float(Double(y) / f))
            default:
                guard f.isFinite, f > -2147483649, f < 2147483648 else { throw I.error("script", "invalid-arg", b) }
                return try pairMath(I, op, x, y, Int32(f), Int32(f))
            }
        case (.integer(let n), .pair(let x, let y)):
            if op == .sub || op == .div { throw I.error("script", "not-related", .word(op.word), .datatype(.pair)) }
            return .pair(try pairPart(I, op, x, n), try pairPart(I, op, y, n))
        case (.float(let f), .pair(let x, let y)):
            if op == .sub || op == .div { throw I.error("script", "not-related", .word(op.word), .datatype(.pair)) }
            return .pair(try pairPartF(I, op, x, f), try pairPartF(I, op, y, f))
        case (.pair(let x, let y), .point2D(let px, let py)):
            return .point2D(try pointPart(I, op, Float(x), px), try pointPart(I, op, Float(y), py))
        case (.point2D(let x1, let y1), .point2D(let x2, let y2)):
            return .point2D(try pointPart(I, op, x1, x2), try pointPart(I, op, y1, y2))
        case (.point2D(let x1, let y1), .pair(let x2, let y2)):
            return .point2D(try pointPart(I, op, x1, Float(x2)), try pointPart(I, op, y1, Float(y2)))
        case (.point2D(let x, let y), .integer), (.point2D(let x, let y), .float), (.point2D(let x, let y), .percent):
            let n = Float(double(b)!)
            return .point2D(try pointPart(I, op, x, n), try pointPart(I, op, y, n))
        case (.integer, .point3D(let x, let y, let z)), (.float, .point3D(let x, let y, let z)), (.percent, .point3D(let x, let y, let z)):
            if op == .sub || op == .div { throw I.error("script", "not-related", .word(op.word), .datatype(.point3D)) }
            let n = Float(double(a)!)
            return .point3D(try pointPart(I, op, x, n), try pointPart(I, op, y, n), try pointPart(I, op, z, n))
        case (.integer, .point2D(let x, let y)), (.float, .point2D(let x, let y)), (.percent, .point2D(let x, let y)):
            if op == .sub || op == .div { throw I.error("script", "not-related", .word(op.word), .datatype(.point2D)) }
            let n = Float(double(a)!)
            return .point2D(try pointPart(I, op, x, n), try pointPart(I, op, y, n))
        case (.point3D(let x1, let y1, let z1), .point3D(let x2, let y2, let z2)):
            return .point3D(
                try pointPart(I, op, x1, x2), try pointPart(I, op, y1, y2), try pointPart(I, op, z1, z2))
        case (.point3D(let x, let y, let z), .integer), (.point3D(let x, let y, let z), .float):
            let n = Float(double(b)!)
            return .point3D(try pointPart(I, op, x, n), try pointPart(I, op, y, n), try pointPart(I, op, z, n))

        case (.tuple(let t), .tuple(let u)):
            var out = Tuple(Array(repeating: 0, count: Swift.max(Int(t.count), Int(u.count))))
            for i in 0..<Int(out.count) {
                let l = i < Int(t.count) ? Double(t[i]) : 0
                let r = i < Int(u.count) ? Double(u[i]) : 0
                out[i] = try tuplePart(I, op, l, r)
            }
            return .tuple(out)
        case (.tuple(let t), .integer), (.tuple(let t), .float), (.tuple(let t), .percent):
            var out = t
            let r = double(b)!
            for i in 0..<Int(t.count) { out[i] = try tuplePart(I, op, Double(t[i]), r) }
            return .tuple(out)
        case (.integer, .tuple(let t)), (.float, .tuple(let t)):
            if op == .sub || op == .div { throw I.error("script", "not-related", .word(op.word), .datatype(.tuple)) }
            var out = t
            let l = double(a)!
            for i in 0..<Int(t.count) { out[i] = try tuplePart(I, op, Double(t[i]), l) }
            return .tuple(out)

        case (.date(let d), _), (_, .date(let d)):
            _ = d
            return try DateOps.math(I, op, a, b)
        case (.money, _), (_, .money):
            return try MoneyOps.math(I, op, a, b)
        case (.vector(let v), _):
            let vop: VectorOps.Op
            switch op {
            case .add: vop = .add
            case .sub: vop = .sub
            case .mul: vop = .mul
            case .div: vop = .div
            case .rem: vop = .rem
            }
            return try VectorOps.math(I, vop, v, b)
        default:
            if let hook = I.mathHook, let v = try hook(I, op, a, b) { return v }
            throw I.error("script", "invalid-type", .datatype(isNumberLike(a) ? b.type : a.type))
        }
    }

    /// Character arithmetic: whole numbers, truncating division, and the result must be a valid
    /// code point.
    private static func charMath(_ I: Interpreter, _ op: MathOp, _ c: UInt32, _ y: Int64) throws(Signal) -> Value {
        let x = Int64(c)
        var r: Int64
        switch op {
        case .add: r = x + y
        case .sub: r = x - y
        case .mul: r = x * y
        case .div:
            if y == 0 { throw I.error("math", "zero-divide") }
            r = x / y
        case .rem:
            if y == 0 { throw I.error("math", "zero-divide") }
            r = x % y
        }
        guard r >= 0, r <= 0x10FFFF else { throw I.error("math", "overflow") }
        return .char(UInt32(r))
    }

    private static func isNumberLike(_ v: Value) -> Bool {
        switch v {
        case .integer, .float, .percent, .char, .pair, .tuple, .time, .date, .point2D, .point3D, .money: return true
        default: return false
        }
    }

    public static func intMath(_ I: Interpreter, _ op: MathOp, _ x: Int32, _ y: Int32) throws(Signal) -> Value {
        switch op {
        case .add:
            let (r, o) = x.addingReportingOverflow(y)
            return o ? .float(Double(x) + Double(y)) : .integer(r)
        case .sub:
            let (r, o) = x.subtractingReportingOverflow(y)
            return o ? .float(Double(x) - Double(y)) : .integer(r)
        case .mul:
            let (r, o) = x.multipliedReportingOverflow(by: y)
            return o ? .float(Double(x) * Double(y)) : .integer(r)
        case .div:
            if y == 0 { throw I.error("math", "zero-divide") }
            if x == Int32.min && y == -1 { throw I.error("math", "overflow") }
            if x % y == 0 { return .integer(x / y) }
            return .float(Double(x) / Double(y))
        case .rem:
            if y == 0 { throw I.error("math", "zero-divide") }
            if y == -1 {
                if x == Int32.min { throw I.error("math", "overflow") }
                return .integer(0)
            }
            return .integer(x % y)
        }
    }

    private static func floatMath(_ I: Interpreter, _ op: MathOp, _ a: Value, _ b: Value) throws(Signal) -> Value {
        let l = double(a)!
        let r = double(b)!
        var result: Double
        switch op {
        case .add: result = l + r
        case .sub: result = l - r
        case .mul: result = l * r
        case .div:
            if r == 0 { throw I.error("math", "zero-divide") }
            result = l / r
        case .rem:
            if r == 0 { throw I.error("math", "zero-divide") }
            result = fmod(l, r)
        }
        let lt = a.type
        let rt = b.type
        if lt == .time {
            if op == .div && rt == .time { return .float(result) }
            return .time(result)
        }
        if rt == .time {
            return op == .div ? .float(result) : .time(result)
        }
        if lt == .percent { return .percent(result) }
        return .float(result)
    }

    private static func pairPart(_ I: Interpreter, _ op: MathOp, _ x: Int32, _ y: Int32) throws(Signal) -> Int32 {
        switch op {
        case .add: return x &+ y
        case .sub: return x &- y
        case .mul: return x &* y
        case .div:
            if y == 0 { throw I.error("math", "zero-divide") }
            return x / y
        case .rem:
            if y == 0 { throw I.error("math", "zero-divide") }
            return x % y
        }
    }

    /// Pair arithmetic on whole numbers; a component that overflows or does not divide exactly
    /// turns the whole result into a point2D!, as upstream.
    private static func pairMath(_ I: Interpreter, _ op: MathOp, _ x1: Int32, _ y1: Int32, _ x2: Int32, _ y2: Int32) throws(Signal) -> Value {
        func part(_ a: Int32, _ b: Int32) throws(Signal) -> Int32? {
            switch op {
            case .add:
                let (r, o) = a.addingReportingOverflow(b)
                return o ? nil : r
            case .sub:
                let (r, o) = a.subtractingReportingOverflow(b)
                return o ? nil : r
            case .mul:
                let (r, o) = a.multipliedReportingOverflow(by: b)
                return o ? nil : r
            case .div:
                if b == 0 { throw I.error("math", "zero-divide") }
                if b == -1 && a == Int32.min { return nil }
                return a % b == 0 ? a / b : nil
            case .rem:
                if b == 0 { throw I.error("math", "zero-divide") }
                return b == -1 ? 0 : a % b
            }
        }
        if let x = try part(x1, x2), let y = try part(y1, y2) { return .pair(x, y) }
        return .point2D(
            try pointPart(I, op, Float(x1), Float(x2)), try pointPart(I, op, Float(y1), Float(y2)))
    }

    private static func pairPartF(_ I: Interpreter, _ op: MathOp, _ x: Int32, _ f: Double) throws(Signal) -> Int32 {
        var r: Double
        switch op {
        case .add: r = Double(x) + f
        case .sub: r = Double(x) - f
        case .mul: r = Double(x) * f
        case .div:
            if f == 0 { throw I.error("math", "zero-divide") }
            r = Double(x) / f
        case .rem:
            if f == 0 { throw I.error("math", "zero-divide") }
            r = fmod(Double(x), f)
        }
        if !r.isFinite { throw I.error("math", "overflow") }
        r = Swift.min(Swift.max(r, -2147483648), 2147483647)
        return Int32(r)
    }

    private static func pointPart(_ I: Interpreter, _ op: MathOp, _ x: Float, _ y: Float) throws(Signal) -> Float {
        switch op {
        case .add: return x + y
        case .sub: return x - y
        case .mul: return x * y
        case .div:
            if y == 0 { throw I.error("math", "zero-divide") }
            return x / y
        case .rem:
            if y == 0 { throw I.error("math", "zero-divide") }
            return fmodf(x, y)
        }
    }

    private static func tuplePart(_ I: Interpreter, _ op: MathOp, _ l: Double, _ r: Double) throws(Signal) -> UInt8 {
        var v: Double
        switch op {
        case .add: v = l + r
        case .sub: v = l - r
        case .mul: v = l * r
        case .div:
            if r == 0 { throw I.error("math", "zero-divide") }
            v = (l / r).rounded(.towardZero)
        case .rem:
            if r == 0 { throw I.error("math", "zero-divide") }
            v = fmod(l, r)
        }
        v = v.rounded(.towardZero)
        return UInt8(Swift.min(255, Swift.max(0, v)))
    }

    public static func negate(_ I: Interpreter, _ v: Value) throws(Signal) -> Value {
        switch v {
        case .money(let m): return .money(MoneyObject(units: -m.units, currency: m.currency))
        case .integer(let i):
            return i == Int32.min ? .float(2147483648.0) : .integer(-i)
        case .float(let f): return .float(-f)
        case .percent(let f): return .percent(-f)
        case .time(let t): return .time(-t)
        case .pair(let x, let y): return .pair(0 &- x, 0 &- y)
        case .point2D(let x, let y): return .point2D(-x, -y)
        case .point3D(let x, let y, let z): return .point3D(-x, -y, -z)
        default: throw I.error("script", "invalid-type", .datatype(v.type))
        }
    }

    public static func absolute(_ I: Interpreter, _ v: Value) throws(Signal) -> Value {
        switch v {
        case .money(let m): return .money(MoneyObject(units: m.magnitude, currency: m.currency))
        case .integer(let i):
            if i == Int32.min { throw I.error("math", "overflow") }
            return .integer(Swift.abs(i))
        case .float(let f): return .float(Swift.abs(f))
        case .percent(let f): return .percent(Swift.abs(f))
        case .time(let t): return .time(Swift.abs(t))
        case .pair(let x, let y):
            if x == Int32.min || y == Int32.min { throw I.error("math", "overflow") }
            return .pair(Swift.abs(x), Swift.abs(y))
        case .point2D(let x, let y): return .point2D(Swift.abs(x), Swift.abs(y))
        case .point3D(let x, let y, let z): return .point3D(Swift.abs(x), Swift.abs(y), Swift.abs(z))
        case .char: return v
        default: throw I.error("script", "invalid-type", .datatype(v.type))
        }
    }

    public static func power(_ I: Interpreter, _ base: Value, _ exp: Value) throws(Signal) -> Value {
        if case .integer(let b) = base, case .integer(let e) = exp, e >= 0 {
            var result: Int64 = 1
            var overflow = false
            var k: Int32 = 0
            while k < e {
                let (r, o) = result.multipliedReportingOverflow(by: Int64(b))
                if o || r > Int64(Int32.max) || r < Int64(Int32.min) {
                    overflow = true
                    break
                }
                result = r
                k += 1
            }
            if !overflow { return .integer(Int32(result)) }
            return .float(pow(Double(b), Double(e)))
        }
        guard let b = double(base), let e = double(exp) else {
            throw I.error("script", "invalid-type", .datatype(double(base) == nil ? base.type : exp.type))
        }
        let r = pow(b, e)
        if case .percent = base { return .percent(r) }
        return .float(r)
    }

    public static func isZero(_ v: Value) -> Bool? {
        switch v {
        case .integer(let i): return i == 0
        case .float(let f), .percent(let f), .time(let f): return f == 0
        case .money(let m): return m.units == 0
        case .char(let c): return c == 0
        case .pair(let x, let y): return x == 0 && y == 0
        case .point2D(let x, let y): return x == 0 && y == 0
        case .point3D(let x, let y, let z): return x == 0 && y == 0 && z == 0
        case .tuple(let t): return t.bytes.allSatisfy { $0 == 0 }
        default: return nil
        }
    }

    /// -1, 0 or 1 for the sign of a number.
    public static func sign(_ v: Value) -> Int? {
        switch v {
        case .integer(let i): return i < 0 ? -1 : (i > 0 ? 1 : 0)
        case .float(let f), .percent(let f), .time(let f): return f < 0 ? -1 : (f > 0 ? 1 : 0)
        case .money(let m): return m.units < 0 ? -1 : (m.units > 0 ? 1 : 0)
        default: return nil
        }
    }
}
