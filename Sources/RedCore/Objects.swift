// Reference payloads for the aggregate datatypes. Most are filled in by later milestones;
// they are declared here so the `Value` enum is stable from the start.

/// `map!`: insertion-ordered key/value pairs.
public final class MapObject {
    public var keys: ContiguousArray<Value> = []
    public var values: ContiguousArray<Value> = []
    public init() {}

    /// Word-like keys are all stored as set-words, as upstream does.
    public static func normalize(_ key: Value) -> Value {
        switch key {
        case .word(let w), .getWord(let w), .litWord(let w): return .setWord(w)
        default: return key
        }
    }

    /// Appends a pair without checking for an existing key (lookup arrives with the map actions).
    public func put(_ key: Value, _ value: Value) {
        keys.append(MapObject.normalize(key))
        values.append(value)
    }
}

/// `bitset!`: a set of code points, optionally complemented.
public final class BitsetObject {
    public var bytes: ContiguousArray<UInt8> = []
    public var complemented = false
    public init() {}
}

/// `function!`: a spec, a bound body and the context holding its arguments and locals.
public final class FunctionObject {
    public var spec: Series
    public var body: Series
    public var ctx: Context
    public var call: CallSpec
    public var name: Sym = -1
    public init(spec: Series, body: Series, ctx: Context, call: CallSpec) {
        self.spec = spec
        self.body = body
        self.ctx = ctx
        self.call = call
    }
}

public typealias NativeFn = (Interpreter, Int) throws(Signal) -> Value

/// `native!` or `action!`: a function implemented in Swift.
public final class NativeObject {
    public var name: Sym
    public var spec: Series
    public var isAction: Bool
    public var call: CallSpec
    public var fn: NativeFn?
    public init(name: Sym, spec: Series, isAction: Bool, call: CallSpec) {
        self.name = name
        self.spec = spec
        self.isAction = isAction
        self.call = call
    }
}

/// `op!`: an infix wrapper around a two-argument function.
public final class OpObject {
    public var name: Sym
    public var target: Value
    public init(name: Sym, target: Value) {
        self.name = name
        self.target = target
    }
}

public final class VectorObject {
    public init() {}
}

/// `money!`: an exact decimal amount with an optional three-letter currency.
public final class MoneyObject {
    public var negative: Bool
    public var currency: String
    /// Integral digits without leading zeros ("0" for zero).
    public var whole: String
    /// Exactly five fractional digits.
    public var fraction: String

    public init?(negative: Bool, currency: String, whole: String, fraction: String) {
        var w = String(whole.drop { $0 == "0" })
        if w.isEmpty { w = "0" }
        guard w.count <= 17, fraction.count <= 5 else { return nil }
        self.negative = negative
        self.currency = currency
        self.whole = w
        self.fraction = fraction + String(repeating: "0", count: 5 - fraction.count)
    }
}

public final class ImageObject {
    public var width: Int
    public var height: Int
    /// RGBA, 4 bytes per pixel, row-major.
    public var pixels: ContiguousArray<UInt8>
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = ContiguousArray(repeating: 255, count: Swift.max(0, width * height * 4))
    }
}

public final class EventObject {
    public init() {}
}

public final class HandleObject {
    public var id: Int
    public init(id: Int) { self.id = id }
}
