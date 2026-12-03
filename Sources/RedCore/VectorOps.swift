import Foundation

/// `vector!` behaviour (runtime/datatypes/vector.reds): elements are stored as values but always
/// hold what the element type and width can represent.
enum VectorOps {
    enum Op { case add, sub, mul, div, rem, and, or, xor }

    /// A value as it is stored in a vector of this element type and width, or nil when its type does not fit.
    static func fit(_ buf: BlockBuffer, _ v: Value) -> Value? {
        guard let type = buf.elementType, v.type == type else { return nil }
        switch v {
        case .integer(let n):
            switch buf.elementBits {
            case 8: return .integer(Int32(Int8(truncatingIfNeeded: n)))
            case 16: return .integer(Int32(Int16(truncatingIfNeeded: n)))
            default: return v
            }
        case .char(let c):
            switch buf.elementBits {
            case 8: return .char(c & 0xFF)
            case 16: return .char(c & 0xFFFF)
            default: return v
            }
        case .float(let f):
            return buf.elementBits == 32 ? .float(Double(Float(f))) : v
        case .percent(let f):
            return buf.elementBits == 32 ? .percent(Double(Float(f))) : v
        default:
            return nil
        }
    }

    private static func intMath(_ I: Interpreter, _ op: Op, _ a: Int32, _ b: Int32) throws(Signal) -> Int32 {
        switch op {
        case .add: return a &+ b
        case .sub: return a &- b
        case .mul: return a &* b
        case .div:
            if b == 0 { throw I.error("math", "zero-divide") }
            return b == -1 ? 0 &- a : a / b
        case .rem:
            if b == 0 { throw I.error("math", "zero-divide") }
            return b == -1 ? 0 : a % b
        case .and: return a & b
        case .or: return a | b
        case .xor: return a ^ b
        }
    }

    private static func floatMath(_ I: Interpreter, _ op: Op, _ a: Double, _ b: Double) throws(Signal) -> Double {
        switch op {
        case .add: return a + b
        case .sub: return a - b
        case .mul: return a * b
        case .div:
            if b == 0 { throw I.error("math", "zero-divide") }
            return a / b
        case .rem:
            if b == 0 { throw I.error("math", "zero-divide") }
            return a.truncatingRemainder(dividingBy: b)
        case .and, .or, .xor:
            throw I.error("script", "invalid-type", .datatype(.float))
        }
    }

    private static func intOf(_ v: Value) -> Int32 {
        switch v {
        case .integer(let n): return n
        case .char(let c): return Int32(truncatingIfNeeded: c)
        default: return 0
        }
    }

    private static func store(_ buf: BlockBuffer, _ type: TypeID, int n: Int32) -> Value {
        // a char result stays a code point (the arithmetic wraps like upstream's, then is masked)
        let raw: Value = type == .char ? .char(UInt32(bitPattern: n) & 0x1F_FFFF) : .integer(n)
        return fit(buf, raw) ?? raw
    }

    private static func store(_ buf: BlockBuffer, _ type: TypeID, float f: Double) -> Value {
        let raw: Value = type == .percent ? .percent(f) : .float(f)
        return fit(buf, raw) ?? raw
    }

    static func math(_ I: Interpreter, _ op: Op, _ left: Series, _ right: Value) throws(Signal) -> Value {
        let type = left.buf.elementType ?? .integer
        let isFloat = type == .float || type == .percent
        if case .vector(let r) = right {
            guard r.buf.elementType == type else { throw I.error("script", "not-same-type") }
            let out = BlockBuffer()
            out.elementType = type
            out.elementBits = Swift.max(left.buf.elementBits, r.buf.elementBits)
            let n = Swift.min(left.length, r.length)
            out.cells.reserveCapacity(n)
            for i in 0..<n {
                let a = left.buf.cells[left.head + i], b = r.buf.cells[r.head + i]
                if isFloat {
                    out.cells.append(store(out, type, float: try floatMath(I, op, Numeric.double(a) ?? 0, Numeric.double(b) ?? 0)))
                } else {
                    out.cells.append(store(out, type, int: try intMath(I, op, intOf(a), intOf(b))))
                }
            }
            return .vector(Series(out))
        }
        // a scalar changes the vector in place
        let buf = left.buf
        if isFloat {
            guard let f2 = Numeric.double(right), right.type == .integer || right.type == .float || right.type == .percent else {
                throw I.error("script", "invalid-type", .datatype(right.type))
            }
            if (f2 == 0 && (op == .add || op == .sub)) || (f2 == 1 && (op == .mul || op == .div)) { return .vector(left) }
            var i = left.head
            while i < buf.cells.count {
                buf.cells[i] = store(buf, type, float: try floatMath(I, op, Numeric.double(buf.cells[i]) ?? 0, f2))
                i += 1
            }
        } else {
            let v2: Int32
            switch right {
            case .integer(let n): v2 = n
            case .float(let f), .percent(let f):
                guard f.isFinite, f > -2147483649, f < 2147483648 else { throw I.error("math", "overflow") }
                v2 = Int32(f)
            default: throw I.error("script", "invalid-type", .datatype(right.type))
            }
            if (v2 == 0 && (op == .add || op == .sub)) || (v2 == 1 && (op == .mul || op == .div)) { return .vector(left) }
            var i = left.head
            while i < buf.cells.count {
                buf.cells[i] = store(buf, type, int: try intMath(I, op, intOf(buf.cells[i]), v2))
                i += 1
            }
        }
        return .vector(left)
    }

    /// -1, 0 or 1, comparing element by element and then by length.
    static func order(_ x: Series, _ y: Series) -> Int? {
        guard x.buf.elementType == y.buf.elementType else { return nil }
        var i = x.head, j = y.head
        while i < x.buf.cells.count && j < y.buf.cells.count {
            if let c = Compare.order(x.buf.cells[i], y.buf.cells[j]), c != 0 { return c }
            i += 1
            j += 1
        }
        let l = x.buf.cells.count - i, r = y.buf.cells.count - j
        return l < r ? -1 : (l > r ? 1 : 0)
    }
}
