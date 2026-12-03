/// Building functions and objects, and the object event hooks.
extension Interpreter {
    static let onChangeSym = Symbols.intern("on-change*")
    static let onDeepChangeSym = Symbols.intern("on-deep-change*")
    static let localSym = Symbols.intern("local")
    static let externSym = Symbols.intern("extern")

    // MARK: Functions

    public func makeFunction(spec: Series, body: Series) throws(Signal) -> Value {
        let specCopy = Series(SeriesOps.copy(spec.buf, from: spec.head, deep: false))
        try validateSpec(specCopy)
        let call = CallSpec(spec: specCopy)
        let ctx = Context(kind: .function, capacity: call.slotCount)
        for sym in call.slots {
            let before = ctx.count
            ctx.add(sym)
            if ctx.count == before { throw error("script", "dup-vars", .word(Word(sym))) }
        }
        guard case .block(let bodyCopy) = SeriesOps.deepCopy(.block(body), strings: false) else { return .none }
        bind(bodyCopy.buf, to: ctx)
        return .function(FunctionObject(spec: specCopy, body: bodyCopy, ctx: ctx, call: call))
    }

    /// Rejects malformed specs: only `return:` may be a set-word, it needs a type block, and after
    /// it only a doc string and `/local` words may follow.
    private func validateSpec(_ spec: Series) throws(Signal) {
        let cells = spec.buf.cells
        var afterReturn = false
        var inLocals = false
        var i = spec.head
        while i < cells.count {
            let cell = cells[i]
            switch cell {
            case .setWord(let w):
                guard w.name.lowercased() == "return", i + 1 < cells.count, case .block = cells[i + 1] else {
                    throw error("script", "bad-func-def", cell)
                }
                afterReturn = true
                i += 1
            case .refinement(let r):
                inLocals = Symbols.canon(r.sym) == Interpreter.localSym
                if afterReturn && !inLocals { throw error("script", "bad-func-def", cell) }
            case .word, .litWord, .getWord:
                if afterReturn && !inLocals { throw error("script", "bad-func-def", cell) }
            case .string, .block:
                break
            default:
                throw error("script", "bad-func-def", cell)
            }
            i += 1
        }
    }

    /// `function`: every set-word in the body (and loop words) becomes a local, except /extern ones.
    public func makeAutoLocalFunction(spec: Series, body: Series) throws(Signal) -> Value {
        let cells = spec.buf.cells
        var newSpec = ContiguousArray<Value>()
        var known = Set<Sym>()
        var hasLocal = false
        var i = spec.head
        while i < cells.count {
            let cell = cells[i]
            if case .refinement(let r) = cell, Symbols.canon(r.sym) == Interpreter.externSym {
                i += 1
                while i < cells.count, let w = cells[i].anyWord, !isRefinement(cells[i]) {
                    known.insert(Symbols.canon(w.sym))
                    i += 1
                }
                continue
            }
            if case .refinement(let r) = cell, Symbols.canon(r.sym) == Interpreter.localSym { hasLocal = true }
            switch cell {
            case .word(let w), .litWord(let w), .getWord(let w), .refinement(let w):
                known.insert(Symbols.canon(w.sym))
            default: break
            }
            newSpec.append(cell)
            i += 1
        }
        var locals: [Sym] = []
        collectLocals(body.buf, from: body.head, known: &known, into: &locals)
        if !locals.isEmpty {
            if !hasLocal { newSpec.append(.refinement(Word(Interpreter.localSym))) }
            for sym in locals { newSpec.append(.word(Word(sym))) }
        }
        return try makeFunction(spec: Series(BlockBuffer(newSpec)), body: body)
    }

    private func isRefinement(_ v: Value) -> Bool {
        if case .refinement = v { return true }
        return false
    }

    private static let loopWords: Set<Sym> = Set(["foreach", "remove-each", "repeat", "forall"].map { Symbols.intern($0) })

    private func collectLocals(_ buf: BlockBuffer, from: Int, known: inout Set<Sym>, into out: inout [Sym]) {
        func add(_ sym: Sym) {
            let c = Symbols.canon(sym)
            if known.insert(c).inserted { out.append(sym) }
        }
        let cells = buf.cells
        var i = from
        while i < cells.count {
            switch cells[i] {
            case .setWord(let w):
                add(w.sym)
            case .word(let w):
                if Interpreter.loopWords.contains(Symbols.canon(w.sym)), i + 1 < cells.count {
                    switch cells[i + 1] {
                    case .word(let lw): add(lw.sym)
                    case .block(let b):
                        for c in b.buf.cells[b.head...] {
                            if case .word(let lw) = c { add(lw.sym) }
                        }
                        i += 1
                    default: break
                    }
                }
            case .block(let s), .paren(let s):
                collectLocals(s.buf, from: s.head, known: &known, into: &out)
            default:
                break
            }
            i += 1
        }
    }

    // MARK: Objects

    /// Moves every word bound to `from` over to `to` (same slot), in the block and nested blocks.
    func rebind(_ buf: BlockBuffer, from: Context, to: Context) {
        for i in buf.cells.indices {
            switch buf.cells[i] {
            case .word(let w): if w.ctx === from { buf.cells[i] = .word(Word(w.sym, ctx: to, index: w.index)) }
            case .setWord(let w): if w.ctx === from { buf.cells[i] = .setWord(Word(w.sym, ctx: to, index: w.index)) }
            case .getWord(let w): if w.ctx === from { buf.cells[i] = .getWord(Word(w.sym, ctx: to, index: w.index)) }
            case .litWord(let w): if w.ctx === from { buf.cells[i] = .litWord(Word(w.sym, ctx: to, index: w.index)) }
            case .block(let s), .paren(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s), .hash(let s):
                rebind(s.buf, from: from, to: to)
            default: break
            }
        }
    }

    /// A copy of a function whose body refers to `to` wherever the original referred to `from`.
    func cloneFunction(_ f: FunctionObject, from: Context, to: Context) -> FunctionObject {
        let ctx = Context(kind: .function, capacity: f.ctx.count)
        for sym in f.ctx.syms { ctx.add(sym) }
        guard case .block(let body) = SeriesOps.deepCopy(.block(f.body), strings: false) else { return f }
        rebind(body.buf, from: from, to: to)
        rebind(body.buf, from: f.ctx, to: ctx)
        let clone = FunctionObject(spec: f.spec, body: body, ctx: ctx, call: f.call)
        clone.name = f.name
        return clone
    }

    /// `make object! spec` and `make proto spec`.
    public func makeObject(spec: Series?, proto: Context?) throws(Signal) -> Context {
        let ctx = Context(kind: .object, capacity: (proto?.count ?? 0) + 8)
        if let proto {
            for sym in proto.syms { ctx.add(sym) }
            for i in 0..<proto.count {
                let v = proto.values[i]
                switch v {
                case .function(let f):
                    ctx.values[i] = .function(cloneFunction(f, from: proto, to: ctx))
                case .block, .paren, .hash, .path, .setPath, .getPath, .litPath, .string, .file, .url, .tag, .email,
                    .ref, .binary:
                    let copy = SeriesOps.deepCopy(v, strings: true)
                    if let s = copy.anyBlock { rebind(s.buf, from: proto, to: ctx) }
                    ctx.values[i] = copy
                default:
                    ctx.values[i] = v
                }
            }
            ctx.classID = proto.classID
            registerEvents(ctx)
        }
        if let spec {
            var added = false
            for cell in spec.buf.cells[spec.head...] {
                if case .setWord(let w) = cell, ctx.find(w.sym) < 0 {
                    ctx.add(w.sym)
                    added = true
                }
            }
            if added || proto == nil { ctx.classID = Context.newClassID() }
            bind(spec.buf, to: ctx)
            try evalBlock(spec.buf, spec.head)
        }
        registerEvents(ctx)
        if ctx.onDeepChange >= 0 { ownSeries(ctx) }
        return ctx
    }

    func registerEvents(_ ctx: Context) {
        let a = ctx.find(Interpreter.onChangeSym)
        ctx.onChange = -1
        if a >= 0, case .function = ctx.values[Int(a)] { ctx.onChange = a }
        let b = ctx.find(Interpreter.onDeepChangeSym)
        ctx.onDeepChange = -1
        if b >= 0, case .function = ctx.values[Int(b)] { ctx.onDeepChange = b }
    }

    /// Makes the object the owner of every series it holds, so their changes reach `on-deep-change*`.
    func ownSeries(_ ctx: Context) {
        for i in 0..<ctx.count { own(ctx.values[i], owner: ctx, word: ctx.syms[i]) }
    }

    func own(_ v: Value, owner: Context?, word: Sym) {
        switch v {
        case .block(let s), .paren(let s), .hash(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            if owner != nil && s.buf.owner != nil { return }  // first owner wins
            s.buf.owner = owner
            s.buf.ownerWord = word
            for cell in s.buf.cells { own(cell, owner: owner, word: word) }
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            if owner != nil && s.buf.owner != nil { return }
            s.buf.owner = owner
            s.buf.ownerWord = word
        case .binary(let b):
            if owner != nil && b.buf.owner != nil { return }
            b.buf.owner = owner
            b.buf.ownerWord = word
        default:
            break
        }
    }

    func fireOnChange(_ c: Context, _ index: Int, old: Value, new: Value, word: Word) throws(Signal) {
        let fn = c.values[Int(c.onChange)]
        guard case .function = fn else { return }
        let w = Word(c.syms[index], ctx: c, index: Int32(index))
        _ = try apply(fn, [.word(w), old, new], name: Interpreter.onChangeSym)
    }

    /// Calls the owner's `on-deep-change*` for a series mutation.
    func deepChange(
        _ owner: Context, _ word: Sym, target: Value, action: String, new: Value, index: Int, part: Int
    ) throws(Signal) {
        guard owner.onDeepChange >= 0 else { return }
        let fn = owner.values[Int(owner.onDeepChange)]
        guard case .function = fn else { return }
        let slot = owner.find(word)
        let w = Word(word, ctx: owner, index: slot)
        _ = try apply(
            fn, [.object(owner), .word(w), target, .word(Word(action)), new, .int(index), .int(part)],
            name: Interpreter.onDeepChangeSym)
    }

    // MARK: Maps

    /// Map keys compare case-insensitively; word-like keys are one family.
    func mapIndex(_ m: MapObject, _ key: Value, caseSensitive: Bool = false) -> Int? {
        let k = MapObject.normalize(key)
        @inline(__always) func matches(_ existing: Value) -> Bool {
            if caseSensitive ? Compare.strictEqual(existing, k) : Compare.strictKeyEqual(existing, k) {
                return existing.type == k.type || (existing.anyWord != nil && k.anyWord != nil)
            }
            return false
        }
        if let candidates = m.candidates(k) {
            for i in candidates where matches(m.keys[Int(i)]) { return Int(i) }
            return nil
        }
        for (i, existing) in m.keys.enumerated() where matches(existing) { return i }
        return nil
    }

    public func mapRemove(_ m: MapObject, _ key: Value) {
        if let i = mapIndex(m, key) {
            m.keys.remove(at: i)
            m.values.remove(at: i)
        }
    }

    public func mapGet(_ m: MapObject, _ key: Value) -> Value? {
        mapIndex(m, key).map { m.values[$0] }
    }

    /// Stores a value under a key (a key set to `none` stays in the map; `remove/key` deletes).
    public func mapPut(_ m: MapObject, _ key: Value, _ value: Value, caseSensitive: Bool = false) {
        if let i = mapIndex(m, key, caseSensitive: caseSensitive) {
            m.values[i] = value
        } else {
            var k = MapObject.normalize(key)
            // series keys are copied so later changes to the original do not disturb the map
            if k.anyString != nil || k.anyBlock != nil { k = SeriesOps.deepCopy(k, strings: true) }
            if case .binary(let bin) = k { k = .binary(Bin(BinaryBuffer(ContiguousArray(bin.buf.bytes[bin.head...])))) }
            m.append(key: k, value: value)
        }
    }
}
