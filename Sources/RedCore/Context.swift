/// A table of words and their values: the global context, an object, or a function's locals.
public final class Context {
    public enum Kind: Sendable { case global, object, function }

    public let kind: Kind
    /// Spelling of each word as first declared (kept for `words-of` and `mold`).
    public private(set) var syms: ContiguousArray<Sym> = []
    /// Slot storage for global and object contexts. Function contexts keep values on the call stack.
    public var values: ContiguousArray<Value> = []
    private var lookup: [Sym: Int32] = [:]

    /// Function contexts: where the current call's slots start on the interpreter stack (-1 when
    /// the function is not running).
    public var frameBase = -1
    /// Object contexts: slot of `on-change*` / `on-deep-change*`, or -1.
    public var onChange: Int32 = -1
    public var onDeepChange: Int32 = -1
    /// Objects made from the same prototype without adding words share a class id.
    public var classID = 0
    private static var nextClassID = 1
    public static func newClassID() -> Int {
        nextClassID += 1
        return nextClassID
    }

    public init(kind: Kind, capacity: Int = 0) {
        self.kind = kind
        if capacity > 0 {
            syms.reserveCapacity(capacity)
            values.reserveCapacity(capacity)
            lookup.reserveCapacity(capacity)
        }
    }

    public var count: Int { syms.count }

    /// Slot index of a word, ignoring case, or -1.
    @inline(__always) public func find(_ sym: Sym) -> Int32 {
        lookup[Symbols.canon(sym)] ?? -1
    }

    /// Slot index of a word, adding it (as `unset`) when missing.
    @discardableResult
    public func add(_ sym: Sym) -> Int32 {
        let key = Symbols.canon(sym)
        if let i = lookup[key] { return i }
        let i = Int32(syms.count)
        syms.append(sym)
        if kind != .function { values.append(.unset) }
        lookup[key] = i
        return i
    }

    public func symbol(at index: Int32) -> Sym { syms[Int(index)] }
}
