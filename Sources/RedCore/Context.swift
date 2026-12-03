/// A table of words and their values: the global context, an object, or a function's locals.
public final class Context {
    public enum Kind: Sendable { case global, object, function }

    public let kind: Kind
    /// Spelling of each word as first declared (kept for `words-of` and `mold`).
    public private(set) var syms: ContiguousArray<Sym> = []
    /// Slot storage for global and object contexts. Function contexts keep values on the call stack.
    public var values: ContiguousArray<Value> = []
    private var lookup: [Sym: Int32] = [:]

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
