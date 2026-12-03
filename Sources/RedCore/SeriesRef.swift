/// A uniform view over the three kinds of series buffer, for actions that treat them alike.
enum SeriesRef {
    case block(TypeID, Series)
    case text(TypeID, Str)
    case bin(Bin)

    init?(_ v: Value) {
        if let s = v.anyBlock {
            self = .block(v.type, s)
        } else if case .vector(let s) = v {
            self = .block(.vector, s)
        } else if let s = v.anyString {
            self = .text(v.type, s)
        } else if case .binary(let b) = v {
            self = .bin(b)
        } else {
            return nil
        }
    }

    /// Current position, clamped to the buffer.
    var index: Int {
        switch self {
        case .block(_, let s): return s.head
        case .text(_, let s): return s.head
        case .bin(let b): return b.head
        }
    }

    /// Length of the whole buffer.
    var count: Int {
        switch self {
        case .block(_, let s): return s.buf.cells.count
        case .text(_, let s): return s.buf.s.count
        case .bin(let b): return b.buf.bytes.count
        }
    }

    var length: Int { count - index }

    /// The same series at another (clamped) position.
    func at(_ i: Int) -> Value {
        let k = Swift.max(0, Swift.min(i, count))
        switch self {
        case .block(let t, let s): return Value.list(t, Series(s.buf, k))
        case .text(let t, let s): return Value.text(t, Str(s.buf, k))
        case .bin(let b): return .binary(Bin(b.buf, k))
        }
    }

    func element(_ i: Int) -> Value {
        switch self {
        case .block(_, let s): return s.buf.cells[i]
        case .text(_, let s): return .char(s.buf.s[i])
        case .bin(let b): return .int(Int(b.buf.bytes[i]))
        }
    }

    func sameBuffer(_ other: SeriesRef) -> Bool {
        switch (self, other) {
        case (.block(_, let a), .block(_, let b)): return a.buf === b.buf
        case (.text(_, let a), .text(_, let b)): return a.buf === b.buf
        case (.bin(let a), .bin(let b)): return a.buf === b.buf
        default: return false
        }
    }
}

extension Interpreter {
    /// Resolves a `/part` argument (a count, or a position in the same series) to an element count
    /// starting at the series' index. Negative counts are returned as given.
    func partCount(_ s: SeriesRef, _ part: Value) throws(Signal) -> Int {
        switch part {
        case .integer(let n): return Int(n)
        case .float(let f): return safeInt(f)
        default:
            guard let other = SeriesRef(part), other.sameBuffer(s) else { throw error("script", "invalid-part", part) }
            return other.index - s.index
        }
    }

    /// The scalars a value contributes when it is added to a string.
    func textOf(_ v: Value, for type: TypeID) -> ContiguousArray<UInt32> {
        switch v {
        case .char(let c): return [c]
        case .string(let s), .file(let s), .url(let s), .email(let s), .ref(let s):
            return ContiguousArray(s.buf.s[s.head...])
        case .tag(let s):
            if type == .tag { return ContiguousArray(s.buf.s[s.head...]) }
            return scalars(Molder.mold(v))
        case .block(let b), .paren(let b), .hash(let b), .path(let b), .setPath(let b), .getPath(let b), .litPath(let b):
            var out = ContiguousArray<UInt32>()
            for cell in b.buf.cells[b.head...] { out.append(contentsOf: textOf(cell, for: type)) }
            return out
        case .binary(let b):
            return scalars(String(decoding: b.buf.bytes[b.head...], as: UTF8.self))
        default:
            return scalars(Molder.form(v))
        }
    }

    /// The bytes a value contributes when it is added to a binary.
    func bytesOf(_ v: Value) throws(Signal) -> ContiguousArray<UInt8> {
        switch v {
        case .integer(let i): return [UInt8(truncatingIfNeeded: i)]
        case .char(let c): return ContiguousArray(String(Unicode.Scalar(c) ?? "\u{FFFD}").utf8)
        case .binary(let b): return ContiguousArray(b.buf.bytes[b.head...])
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            return ContiguousArray(s.string.utf8)
        case .tuple(let t): return ContiguousArray(t.bytes)
        case .block(let b):
            var out = ContiguousArray<UInt8>()
            for cell in b.buf.cells[b.head...] { out.append(contentsOf: try bytesOf(cell)) }
            return out
        default:
            throw error("script", "invalid-arg", v)
        }
    }
}
