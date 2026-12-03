/// Red datatype ids, in upstream order (runtime/macros.reds). The order is visible to programs:
/// it is the fallback ordering when values of different types are sorted.
public enum TypeID: UInt8, CaseIterable, Sendable {
    case value = 0, datatype, unset, none, logic, block, paren, string, file, url
    case char, integer, float, symbol, context, word, setWord, litWord, getWord, refinement
    case issue, native, action, op, function, path, litPath, setPath, getPath, routine
    case bitset, triple, object, typeset, error, vector, hash, pair, percent, tuple
    case map, binary, series, time, tag, email, handle, date, port, money
    case ref, point2D, point3D, image, event

    private static let names: [String] = [
        "value!", "datatype!", "unset!", "none!", "logic!", "block!", "paren!", "string!", "file!", "url!",
        "char!", "integer!", "float!", "symbol!", "context!", "word!", "set-word!", "lit-word!", "get-word!", "refinement!",
        "issue!", "native!", "action!", "op!", "function!", "path!", "lit-path!", "set-path!", "get-path!", "routine!",
        "bitset!", "triple!", "object!", "typeset!", "error!", "vector!", "hash!", "pair!", "percent!", "tuple!",
        "map!", "binary!", "series!", "time!", "tag!", "email!", "handle!", "date!", "port!", "money!",
        "ref!", "point2D!", "point3D!", "image!", "event!",
    ]

    /// The datatype's word, e.g. `integer!`.
    public var name: String { TypeID.names[Int(rawValue)] }

    /// Datatypes a program can name (excludes the internal placeholders).
    public static let userTypes: [TypeID] = allCases.filter {
        ![.value, .symbol, .context, .triple, .series].contains($0)
    }

    private static let byName: [String: TypeID] = {
        var d: [String: TypeID] = [:]
        for t in allCases { d[t.name.lowercased()] = t }
        return d
    }()

    public static func named(_ s: String) -> TypeID? { byName[s.lowercased()] }
}

/// A set of datatypes (`typeset!`), one bit per `TypeID`.
public struct Typeset: Equatable, Sendable {
    public var bits: UInt64
    public init(bits: UInt64 = 0) { self.bits = bits }
    public init(_ types: [TypeID]) {
        bits = 0
        for t in types { bits |= 1 << UInt64(t.rawValue) }
    }
    @inline(__always) public func contains(_ t: TypeID) -> Bool { bits & (1 << UInt64(t.rawValue)) != 0 }
    public mutating func insert(_ t: TypeID) { bits |= 1 << UInt64(t.rawValue) }
    public var types: [TypeID] { TypeID.allCases.filter { contains($0) } }
}

/// A word occurrence: its spelling plus where it is bound (`ctx` nil means not yet bound).
public struct Word {
    public var sym: Sym
    public var index: Int32
    public var ctx: Context?

    @inline(__always) public init(_ sym: Sym, ctx: Context? = nil, index: Int32 = -1) {
        self.sym = sym
        self.ctx = ctx
        self.index = index
    }
    public init(_ name: String) { self.init(Symbols.intern(name)) }
    public var name: String { Symbols.name(sym) }
}

/// A position in a block-like buffer. `index` is 0-based; several values can share one buffer.
public struct Series {
    public var buf: BlockBuffer
    public var index: Int
    @inline(__always) public init(_ buf: BlockBuffer, _ index: Int = 0) {
        self.buf = buf
        self.index = index
    }
    /// Position clamped to the buffer's current length (a buffer may shrink under a stale index).
    @inline(__always) public var head: Int { Swift.min(index, buf.cells.count) }
    @inline(__always) public var length: Int { Swift.max(0, buf.cells.count - index) }
}

/// A position in a string-like buffer.
public struct Str {
    public var buf: StringBuffer
    public var index: Int
    @inline(__always) public init(_ buf: StringBuffer, _ index: Int = 0) {
        self.buf = buf
        self.index = index
    }
    public init(_ s: String) { self.init(StringBuffer(s)) }
    @inline(__always) public var head: Int { Swift.min(index, buf.s.count) }
    @inline(__always) public var length: Int { Swift.max(0, buf.s.count - index) }
    /// Text from the current position to the tail.
    public var string: String { buf.substring(head, buf.s.count) }
}

/// A position in a binary buffer.
public struct Bin {
    public var buf: BinaryBuffer
    public var index: Int
    @inline(__always) public init(_ buf: BinaryBuffer, _ index: Int = 0) {
        self.buf = buf
        self.index = index
    }
    @inline(__always) public var head: Int { Swift.min(index, buf.bytes.count) }
    @inline(__always) public var length: Int { Swift.max(0, buf.bytes.count - index) }
}

public final class BlockBuffer {
    public var cells: ContiguousArray<Value>
    /// "New line before this cell" markers, kept only for blocks that have any (used by `mold`).
    public var nl: ContiguousArray<Bool>?
    /// For `vector!` buffers: the datatype every element must have (nil for ordinary blocks).
    public var elementType: TypeID?
    /// For `vector!` buffers: bits per element (8, 16, 32 or 64).
    public var elementBits = 32
    /// True for code from the vendored (upstream-compiled) function bodies. In such code a local
    /// word that holds a function is a plain value, as it is in compiled Red.
    public var compiled = false
    /// Owner for `on-deep-change*` events (set by `modify x 'owned`).
    public var owner: Context?
    public var ownerWord: Sym = -1

    public init(_ cells: ContiguousArray<Value> = []) { self.cells = cells }
    public init(_ cells: [Value]) { self.cells = ContiguousArray(cells) }

    public func newLine(at i: Int) -> Bool {
        guard let nl, i < nl.count else { return false }
        return nl[i]
    }

    public func setNewLine(at i: Int, _ on: Bool) {
        if nl == nil {
            if !on { return }
            nl = ContiguousArray(repeating: false, count: cells.count)
        }
        while nl!.count < cells.count { nl!.append(false) }
        if i < nl!.count { nl![i] = on }
    }
}

public final class StringBuffer {
    /// Unicode scalar values, so indexing and `poke` are O(1).
    public var s: ContiguousArray<UInt32>
    public var owner: Context?
    public var ownerWord: Sym = -1

    public init(_ s: ContiguousArray<UInt32> = []) { self.s = s }
    public init(_ str: String) {
        s = ContiguousArray(str.unicodeScalars.lazy.map { $0.value })
    }

    public func substring(_ from: Int, _ to: Int) -> String {
        var out = String.UnicodeScalarView()
        var i = Swift.max(0, from)
        let end = Swift.min(to, s.count)
        while i < end {
            out.append(Unicode.Scalar(s[i]) ?? "\u{FFFD}")
            i += 1
        }
        return String(out)
    }
    public var string: String { substring(0, s.count) }
}

public final class BinaryBuffer {
    public var bytes: ContiguousArray<UInt8>
    public var owner: Context?
    public var ownerWord: Sym = -1
    public init(_ bytes: ContiguousArray<UInt8> = []) { self.bytes = bytes }
    public init(_ bytes: [UInt8]) { self.bytes = ContiguousArray(bytes) }
}

/// `tuple!`: 3 to 12 bytes (colours, versions, IP addresses).
public struct Tuple: Equatable, Sendable {
    public var lo: UInt64 = 0
    public var hi: UInt32 = 0
    public var count: UInt8 = 0

    public init(_ bytes: [UInt8]) {
        count = UInt8(Swift.min(bytes.count, 12))
        for i in 0..<Int(count) { self[i] = bytes[i] }
    }
    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.init([r, g, b]) }

    public subscript(i: Int) -> UInt8 {
        get {
            i < 8 ? UInt8(truncatingIfNeeded: lo >> UInt64(i * 8)) : UInt8(truncatingIfNeeded: hi >> UInt32((i - 8) * 8))
        }
        set {
            if i < 8 {
                let sh = UInt64(i * 8)
                lo = (lo & ~(0xFF << sh)) | (UInt64(newValue) << sh)
            } else {
                let sh = UInt32((i - 8) * 8)
                hi = (hi & ~(0xFF << sh)) | (UInt32(newValue) << sh)
            }
        }
    }
    public var bytes: [UInt8] { (0..<Int(count)).map { self[$0] } }
}

/// `date!`: a calendar date, optionally with a time of day and a zone offset.
public struct DateValue: Equatable, Sendable {
    public var year: Int16
    public var month: UInt8
    public var day: UInt8
    /// Zone offset from UTC in minutes.
    public var zone: Int16
    public var hasTime: Bool
    /// Seconds since midnight, in the date's own zone.
    public var time: Double

    public init(year: Int, month: Int, day: Int, time: Double? = nil, zone: Int = 0) {
        self.year = Int16(truncatingIfNeeded: year)
        self.month = UInt8(truncatingIfNeeded: month)
        self.day = UInt8(truncatingIfNeeded: day)
        self.zone = Int16(truncatingIfNeeded: zone)
        self.hasTime = time != nil
        self.time = time ?? 0
    }
}

/// A Red value. Scalars are stored inline; series and other aggregates are references.
public enum Value {
    case unset
    case none
    case logic(Bool)
    case integer(Int32)
    case float(Double)
    case percent(Double)
    case char(UInt32)
    case pair(Int32, Int32)
    case point2D(Float, Float)
    case point3D(Float, Float, Float)
    case tuple(Tuple)
    case time(Double)
    case date(DateValue)
    case datatype(TypeID)
    case typeset(Typeset)

    case word(Word)
    case setWord(Word)
    case getWord(Word)
    case litWord(Word)
    case refinement(Word)
    case issue(Word)

    case block(Series)
    case paren(Series)
    case hash(Series)
    case path(Series)
    case setPath(Series)
    case getPath(Series)
    case litPath(Series)

    case string(Str)
    case file(Str)
    case url(Str)
    case tag(Str)
    case email(Str)
    case ref(Str)
    case binary(Bin)

    case map(MapObject)
    case bitset(BitsetObject)
    case object(Context)
    case error(Context)
    case function(FunctionObject)
    case native(NativeObject)
    case op(OpObject)

    case vector(Series)
    case money(MoneyObject)
    /// An image and a 0-based pixel position in it (images are series).
    case image(ImageObject, Int)
    case event(EventObject)
    case handle(HandleObject)
}

extension Value {
    public var type: TypeID {
        switch self {
        case .unset: return .unset
        case .none: return .none
        case .logic: return .logic
        case .integer: return .integer
        case .float: return .float
        case .percent: return .percent
        case .char: return .char
        case .pair: return .pair
        case .point2D: return .point2D
        case .point3D: return .point3D
        case .tuple: return .tuple
        case .time: return .time
        case .date: return .date
        case .datatype: return .datatype
        case .typeset: return .typeset
        case .word: return .word
        case .setWord: return .setWord
        case .getWord: return .getWord
        case .litWord: return .litWord
        case .refinement: return .refinement
        case .issue: return .issue
        case .block: return .block
        case .paren: return .paren
        case .hash: return .hash
        case .path: return .path
        case .setPath: return .setPath
        case .getPath: return .getPath
        case .litPath: return .litPath
        case .string: return .string
        case .file: return .file
        case .url: return .url
        case .tag: return .tag
        case .email: return .email
        case .ref: return .ref
        case .binary: return .binary
        case .map: return .map
        case .bitset: return .bitset
        case .object: return .object
        case .error: return .error
        case .function: return .function
        case .native(let n): return n.isAction ? .action : .native
        case .op: return .op
        case .vector: return .vector
        case .money: return .money
        case .image: return .image
        case .event: return .event
        case .handle: return .handle
        }
    }

    /// Everything is true except `none` and `false`.
    @inline(__always) public var isTruthy: Bool {
        switch self {
        case .none: return false
        case .logic(let b): return b
        default: return true
        }
    }

    public var isUnset: Bool { if case .unset = self { return true } else { return false } }
    public var isNone: Bool { if case .none = self { return true } else { return false } }

    /// The word payload of any word-like value (`all-word!`).
    public var anyWord: Word? {
        switch self {
        case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w), .refinement(let w), .issue(let w):
            return w
        default: return nil
        }
    }

    /// The series payload of any block-like value (`any-list!` and `any-path!`).
    public var anyBlock: Series? {
        switch self {
        case .block(let s), .paren(let s), .hash(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            return s
        default: return nil
        }
    }

    public var anyPath: Series? {
        switch self {
        case .path(let s), .setPath(let s), .getPath(let s), .litPath(let s): return s
        default: return nil
        }
    }

    /// The string payload of any string-like value (`any-string!`).
    public var anyString: Str? {
        switch self {
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s): return s
        default: return nil
        }
    }

    /// Rebuilds a block-like value of the given type around a series position.
    public static func list(_ type: TypeID, _ s: Series) -> Value {
        switch type {
        case .paren: return .paren(s)
        case .hash: return .hash(s)
        case .path: return .path(s)
        case .setPath: return .setPath(s)
        case .getPath: return .getPath(s)
        case .litPath: return .litPath(s)
        case .vector: return .vector(s)
        default: return .block(s)
        }
    }

    /// Rebuilds a string-like value of the given type around a string position.
    public static func text(_ type: TypeID, _ s: Str) -> Value {
        switch type {
        case .file: return .file(s)
        case .url: return .url(s)
        case .tag: return .tag(s)
        case .email: return .email(s)
        case .ref: return .ref(s)
        default: return .string(s)
        }
    }

    /// Rebuilds a word-like value of the given type.
    public static func wordLike(_ type: TypeID, _ w: Word) -> Value {
        switch type {
        case .setWord: return .setWord(w)
        case .getWord: return .getWord(w)
        case .litWord: return .litWord(w)
        case .refinement: return .refinement(w)
        case .issue: return .issue(w)
        default: return .word(w)
        }
    }

    public static func str(_ s: String) -> Value { .string(Str(s)) }
    public static func block(_ cells: [Value]) -> Value { .block(Series(BlockBuffer(cells))) }
    public static func int(_ i: Int) -> Value { .integer(Int32(truncatingIfNeeded: i)) }
    public static func word(_ name: String) -> Value { .word(Word(name)) }
    public static let `true` = Value.logic(true)
    public static let `false` = Value.logic(false)
}
