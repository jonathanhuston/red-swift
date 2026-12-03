/// How an argument is fetched from the calling code.
public enum ArgMode: UInt8, Sendable {
    /// `arg`: evaluate one expression.
    case eval
    /// `'arg`: take the next value literally (parens and get-words are still evaluated).
    case lit
    /// `:arg`: take the next value as it is.
    case get
}

public struct ArgDesc {
    public var sym: Sym
    public var mode: ArgMode
    public var slot: Int
    /// The type block from the spec, if any.
    public var types: Series?
    /// Allowed datatypes; filled in on first call, when typeset words can be looked up.
    public var mask: UInt64 = ~0
}

public final class RefDesc {
    public var sym: Sym
    public var slot: Int
    public var args: [ArgDesc] = []
    init(sym: Sym, slot: Int) {
        self.sym = sym
        self.slot = slot
    }
}

/// A function spec compiled once into what a call needs: positional arguments, refinements and
/// the frame layout `[args, refinement, its args, ..., locals]`.
public final class CallSpec {
    public var args: [ArgDesc] = []
    public var refs: [RefDesc] = []
    /// Every slot's word, in frame order.
    public var slots: [Sym] = []
    /// True for slots that hold a refinement flag (they start as `false`, the others as `none`).
    public var isRefSlot: [Bool] = []
    public var typesResolved = false
    public var slotCount: Int { slots.count }

    public init() {}

    private static let localSym = Symbols.intern("local")
    private static let externSym = Symbols.intern("extern")

    public init(spec: Series) {
        let cells = spec.buf.cells
        var i = spec.head
        var current: RefDesc?
        var inLocals = false

        func addSlot(_ sym: Sym, ref: Bool) -> Int {
            slots.append(sym)
            isRefSlot.append(ref)
            return slots.count - 1
        }
        func typeBlock(after i: Int) -> Series? {
            var j = i + 1
            // an optional doc string may come before or after the type block
            if j < cells.count, case .string = cells[j] { j += 1 }
            if j < cells.count, case .block(let b) = cells[j] { return b }
            return nil
        }

        while i < cells.count {
            let cell = cells[i]
            switch cell {
            case .word(let w), .litWord(let w), .getWord(let w):
                let slot = addSlot(w.sym, ref: false)
                if !inLocals {
                    var mode = ArgMode.eval
                    if case .litWord = cell { mode = .lit }
                    if case .getWord = cell { mode = .get }
                    let desc = ArgDesc(sym: w.sym, mode: mode, slot: slot, types: typeBlock(after: i))
                    if let current { current.args.append(desc) } else { args.append(desc) }
                }
            case .refinement(let w):
                let canon = Symbols.canon(w.sym)
                if canon == CallSpec.localSym {
                    inLocals = true
                    current = nil
                } else if canon == CallSpec.externSym {
                    // words after /extern are not part of the frame
                    while i + 1 < cells.count, case .word = cells[i + 1] { i += 1 }
                } else {
                    inLocals = false
                    let r = RefDesc(sym: canon, slot: addSlot(w.sym, ref: true))
                    refs.append(r)
                    current = r
                }
            default:
                break  // doc strings, type blocks, attribute block, return: spec
            }
            if case .setWord = cell {
                // `return: [types]`: skip the type block
                if i + 1 < cells.count, case .block = cells[i + 1] { i += 1 }
            }
            i += 1
        }
    }

    public func ref(_ sym: Sym) -> RefDesc? {
        let canon = Symbols.canon(sym)
        for r in refs where r.sym == canon { return r }
        return nil
    }

    /// Frame slot of a named word (argument, refinement or local), or -1.
    public func slot(named name: String) -> Int {
        let canon = Symbols.canon(Symbols.intern(name))
        for (i, s) in slots.enumerated() where Symbols.canon(s) == canon { return i }
        return -1
    }
}
