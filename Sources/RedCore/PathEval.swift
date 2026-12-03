/// Path evaluation: `obj/field`, `block/1`, `block/:idx`, `append/only`, `obj/x: 1`, `pair/x: 5`.
extension Interpreter {
    func evalPath(_ p: Series, _ buf: BlockBuffer, _ pc: inout Int, getOnly: Bool) throws(Signal) -> Value {
        let cells = p.buf.cells
        var i = p.head
        guard i < cells.count, case .word(let w) = cells[i] else { throw error("script", "word-first", .path(p)) }
        var v = try get(w)
        if case .unset = v { throw error("script", "no-value", .word(w)) }
        var name = w.sym
        // do/trace: a path that is walked (not a plain function call) reports its own steps
        var entered = false
        if tracing {
            switch v {
            case .function, .native: break
            default:
                entered = true
                try pathEvent(p, Interpreter.evEnter, i, .none)
                try pathEvent(p, Interpreter.evFetch, i, cells[i])
                try pathEvent(p, Interpreter.evPush, i, v)
            }
        }
        i += 1
        while i < cells.count {
            switch v {
            case .function, .native:
                if getOnly { throw error("script", "invalid-path-get", .path(p)) }
                if entered { try pathEvent(p, Interpreter.evExit, i, v) }
                return try invoke(v, name: name, buf, &pc, path: p.buf, pathIndex: i)
            default:
                break
            }
            if entered { try pathEvent(p, Interpreter.evFetch, i, cells[i]) }
            let sel = try selector(cells[i])
            if case .unset = sel { throw error("script", "invalid-path", .path(p), cells[i]) }
            if entered { try pathEvent(p, Interpreter.evPush, i, sel) }
            v = try pathGet(v, sel, path: p)
            if case .word(let sw) = cells[i] { name = sw.sym }
            i += 1
        }
        if entered { try pathEvent(p, Interpreter.evExit, i, v) }
        if !getOnly {
            switch v {
            case .function, .native:
                return try invoke(v, name: name, buf, &pc, path: nil, pathIndex: 0)
            default:
                break
            }
        }
        return v
    }

    /// One trace event whose code is the path itself.
    private func pathEvent(_ p: Series, _ event: Sym, _ at: Int, _ value: Value) throws(Signal) {
        let savedCode = traceCode, savedOrigin = traceOrigin
        traceCode = .path(p)
        traceOrigin = p.head
        defer {
            traceCode = savedCode
            traceOrigin = savedOrigin
        }
        try trace(event, at, value: value)
    }

    /// A path element as a selector: get-words are fetched, parens evaluated, the rest used as is.
    func selector(_ cell: Value) throws(Signal) -> Value {
        switch cell {
        case .getWord(let w): return try get(w)
        case .paren(let s): return try evalBlock(s.buf, s.index)
        default: return cell
        }
    }

    /// Absolute buffer index for a 1-based relative position (`pick` semantics), or nil.
    @inline(__always)
    func position(_ head: Int, _ n: Int, _ count: Int) -> Int? {
        if n == 0 { return nil }
        let i = n > 0 ? head + n - 1 : head + n
        return (i >= 0 && i < count) ? i : nil
    }

    /// Index of the cell after the first word-like cell with this spelling, or nil.
    func selectWord(_ s: Series, _ sym: Sym) -> Int? {
        let cells = s.buf.cells
        let canon = Symbols.canon(sym)
        var i = s.head
        while i < cells.count {
            switch cells[i] {
            case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w):
                if Symbols.canon(w.sym) == canon { return i + 1 }
            default: break
            }
            i += 1
        }
        return nil
    }

    func pathGet(_ parent: Value, _ sel: Value, path: Series) throws(Signal) -> Value {
        switch parent {
        case .money(let m):
            var index = 0
            switch sel {
            case .integer(let n): index = Int(n)
            case .word(let w):
                switch w.name.lowercased() {
                case "code": index = 1
                case "amount": index = 2
                default: break
                }
            default: break
            }
            switch index {
            case 1: return m.currency.isEmpty ? .none : .word(Word(m.currency))
            case 2: return .money(MoneyObject(units: m.units, currency: ""))
            default:
                if path.length == 0 { throw error("script", "out-of-range", sel) }
                throw error("script", "invalid-path", .path(path), sel)
            }
        case .vector(let s):
            guard case .integer(let n) = sel else { throw error("script", "invalid-path", .path(path), sel) }
            guard let i = position(s.head, Int(n), s.buf.cells.count) else { return .none }
            return s.buf.cells[i]
        case .block(let s), .paren(let s), .hash(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            switch sel {
            case .integer(let n):
                guard let i = position(s.head, Int(n), s.buf.cells.count) else { return .none }
                return s.buf.cells[i]
            case .word(let w):
                guard let i = selectWord(s, w.sym), i < s.buf.cells.count else { return .none }
                return s.buf.cells[i]
            default:
                let cells = s.buf.cells
                var i = s.head
                while i < cells.count {
                    if Compare.equal(cells[i], sel) { return i + 1 < cells.count ? cells[i + 1] : .none }
                    i += 1
                }
                return .none
            }
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            switch sel {
            case .integer(let n):
                guard let i = position(s.head, Int(n), s.buf.s.count) else { return .none }
                return .char(s.buf.s[i])
            default:
                if parent.type == .file || parent.type == .url {
                    // file/part and url/part append a path segment, with exactly one slash between
                    var joined = ContiguousArray(s.buf.s[s.head...])
                    var part = scalars(Molder.form(sel))
                    if !joined.isEmpty {
                        if joined.last != 0x2F { joined.append(0x2F) }
                        if part.first == 0x2F { part.removeFirst() }
                    }
                    joined.append(contentsOf: part)
                    return Value.text(parent.type, Str(StringBuffer(joined)))
                }
                // any other selector is looked up like `select`: the character after the match
                var needle: ContiguousArray<UInt32>?
                if case .char(let c) = sel { needle = [c] } else if let t = sel.anyString { needle = ContiguousArray(t.buf.s[t.head...]) }
                if let needle, !needle.isEmpty {
                    let chars = s.buf.s
                    var i = s.head
                    while i + needle.count <= chars.count {
                        var k = 0
                        while k < needle.count, Compare.foldCase(chars[i + k]) == Compare.foldCase(needle[k]) { k += 1 }
                        if k == needle.count { return i + k < chars.count ? .char(chars[i + k]) : .none }
                        i += 1
                    }
                    return .none
                }
                throw error("script", "invalid-path", .path(path), sel)
            }
        case .binary(let b):
            guard case .integer(let n) = sel else { throw error("script", "invalid-path", .path(path), sel) }
            guard let i = position(b.head, Int(n), b.buf.bytes.count) else { return .none }
            return .int(Int(b.buf.bytes[i]))
        case .object(let c), .error(let c):
            guard let w = sel.anyWord else { throw error("script", "invalid-path", .path(path), sel) }
            let i = c.find(w.sym)
            if i < 0 {
                if Symbols.canon(w.sym) == Interpreter.selfSym { return parent }
                throw error("script", "invalid-path", .path(path), sel)
            }
            return c.values[Int(i)]
        case .map(let m):
            return mapGet(m, sel) ?? .none
        case .pair(let x, let y):
            switch accessor(sel, ["x", "y"]) {
            case 1: return .integer(x)
            case 2: return .integer(y)
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .point2D(let x, let y):
            switch accessor(sel, ["x", "y"]) {
            case 1: return .float(Double(x))
            case 2: return .float(Double(y))
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .point3D(let x, let y, let z):
            switch accessor(sel, ["x", "y", "z"]) {
            case 1: return .float(Double(x))
            case 2: return .float(Double(y))
            case 3: return .float(Double(z))
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .tuple(let t):
            guard case .integer(let n) = sel else { throw error("script", "invalid-path", .path(path), sel) }
            if n < 1 || Int(n) > Int(t.count) { return .none }
            return .int(Int(t[Int(n) - 1]))
        case .time(let t):
            let a = abs(t)
            let h = (a / 3600).rounded(.down)
            let m = ((a - h * 3600) / 60).rounded(.down)
            switch accessor(sel, ["hour", "minute", "second"]) {
            case 1: return .integer(Int32(clamping: safeInt(t < 0 ? -h : h)))
            case 2: return .integer(Int32(clamping: safeInt(m)))
            case 3: return .float(a - h * 3600 - m * 60)
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .date(let d):
            guard let v = DateOps.field(d, sel) else { throw error("script", "invalid-path", .path(path), sel) }
            return v
        case .image(let img, let head):
            switch sel {
            case .word(let w):
                switch w.name.lowercased() {
                case "size": return .pair(Int32(img.width), Int32(img.height))
                case "rgb", "alpha", "argb": return ImageOps.extract(img, w.name.lowercased())
                default: throw error("script", "invalid-path", .path(path), sel)
                }
            case .integer, .pair:
                return try ImageOps.pick(self, img, head: head, sel)
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .event(let e):
            var name = sel.anyWord?.name.lowercased() ?? ""
            if case .integer(let n) = sel, n >= 1, Int(n) <= EventObject.fields.count { name = EventObject.fields[Int(n) - 1] }
            guard let v = e.field(name) else { throw error("script", "invalid-path", .path(path), sel) }
            return v
        case .bitset(let bs):
            switch sel {
            case .integer(let n): return .logic(n >= 0 && BitsetOps.contains(bs, UInt32(n)))
            case .char(let c): return .logic(BitsetOps.contains(bs, c))
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        default:
            if let hook = pathGetHook, let v = try hook(self, parent, sel) { return v }
            throw error("script", "bad-path-type", sel, .datatype(parent.type), .path(path))
        }
    }

    /// 1-based position of an accessor named by word or integer, or 0.
    func accessor(_ sel: Value, _ names: [String]) -> Int {
        switch sel {
        case .integer(let n):
            return (n >= 1 && Int(n) <= names.count) ? Int(n) : 0
        case .word(let w):
            let name = w.name.lowercased()
            return (names.firstIndex(of: name) ?? -1) + 1
        default:
            return 0
        }
    }

    // MARK: Setting

    func setPath(_ p: Series, _ value: Value) throws(Signal) {
        let cells = p.buf.cells
        let i = p.head
        guard i < cells.count, case .word(let w) = cells[i] else { throw error("script", "word-first", .path(p)) }
        if cells.count - i == 1 {
            try set(w, value)
            return
        }
        let root = try get(w)
        if case .unset = root { throw error("script", "no-value", .word(w)) }
        if let updated = try setIn(root, cells, i + 1, value, path: p) { try set(w, updated) }
    }

    /// Sets `cells[i...]` inside `parent`. Returns a replacement for `parent` when it is a scalar
    /// (pair, tuple, time, date) that had to be rebuilt, so the caller can store it back.
    private func setIn(
        _ parent: Value, _ cells: ContiguousArray<Value>, _ i: Int, _ value: Value, path: Series
    ) throws(Signal) -> Value? {
        let sel = try selector(cells[i])
        if i == cells.count - 1 { return try pathSet(parent, sel, value, path: path) }
        let child = try pathGet(parent, sel, path: path)
        switch child {
        case .function, .native:
            throw error("script", "invalid-path-set", .path(path))
        default:
            break
        }
        if let updated = try setIn(child, cells, i + 1, value, path: path) {
            return try pathSet(parent, sel, updated, path: path)
        }
        return nil
    }

    func pathSet(_ parent: Value, _ sel: Value, _ value: Value, path: Series) throws(Signal) -> Value? {
        switch parent {
        case .vector(let s):
            guard case .integer(let n) = sel, let i = position(s.head, Int(n), s.buf.cells.count) else {
                throw error("script", "bad-path-set", .path(path), sel)
            }
            guard let fitted = VectorOps.fit(s.buf, value) else { throw error("script", "invalid-arg", value) }
            try SeriesOps.poke(self, s.buf, i, fitted)
            return nil
        case .image(let img, let head):
            switch sel {
            case .integer, .pair:
                try ImageOps.poke(self, img, head: head, sel, value)
            case .word(let w):
                let name = w.name.lowercased()
                guard name == "rgb" || name == "alpha" || name == "argb" else { throw error("script", "invalid-path", .path(path), sel) }
                try ImageOps.setData(self, img, name, value)
            default:
                throw error("script", "invalid-path", .path(path), sel)
            }
            return nil
        case .block(let s), .paren(let s), .hash(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            var target: Int?
            switch sel {
            case .integer(let n):
                target = position(s.head, Int(n), s.buf.cells.count)
            case .word(let w):
                if let i = selectWord(s, w.sym), i < s.buf.cells.count { target = i }
            default:
                let cells = s.buf.cells
                var i = s.head
                while i + 1 < cells.count {
                    if Compare.equal(cells[i], sel) {
                        target = i + 1
                        break
                    }
                    i += 1
                }
            }
            guard let target else { throw error("script", "bad-path-set", .path(path), sel) }
            try SeriesOps.poke(self, s.buf, target, value)
            return nil
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            guard case .integer(let n) = sel, let i = position(s.head, Int(n), s.buf.s.count) else {
                throw error("script", "bad-path-set", .path(path), sel)
            }
            guard case .char(let c) = value else { throw error("script", "invalid-arg", value) }
            try SeriesOps.pokeChar(self, s.buf, i, c)
            return nil
        case .binary(let b):
            guard case .integer(let n) = sel, let i = position(b.head, Int(n), b.buf.bytes.count) else {
                throw error("script", "bad-path-set", .path(path), sel)
            }
            switch value {
            case .integer(let v) where v >= 0 && v <= 255: b.buf.bytes[i] = UInt8(v)
            case .char(let c) where c <= 255: b.buf.bytes[i] = UInt8(c)
            case .integer, .char: throw error("script", "out-of-range", value)
            default: throw error("script", "invalid-arg", value)
            }
            return nil
        case .object(let c), .error(let c):
            guard let w = sel.anyWord else { throw error("script", "invalid-path", .path(path), sel) }
            let i = c.find(w.sym)
            if i < 0 { throw error("script", "invalid-path", .path(path), sel) }
            try setObjectField(c, Int(i), value, word: Word(w.sym, ctx: c, index: i))
            return nil
        case .map(let m):
            mapPut(m, sel, value)
            return nil
        case .pair(let x, let y):
            guard let n = Numeric.int32(value) else { throw error("script", "invalid-arg", value) }
            switch accessor(sel, ["x", "y"]) {
            case 1: return .pair(n, y)
            case 2: return .pair(x, n)
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .point2D(let x, let y):
            guard let n = Numeric.double(value) else { throw error("script", "invalid-arg", value) }
            switch accessor(sel, ["x", "y"]) {
            case 1: return .point2D(Float(n), y)
            case 2: return .point2D(x, Float(n))
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .point3D(let x, let y, let z):
            guard let n = Numeric.double(value) else { throw error("script", "invalid-arg", value) }
            switch accessor(sel, ["x", "y", "z"]) {
            case 1: return .point3D(Float(n), y, z)
            case 2: return .point3D(x, Float(n), z)
            case 3: return .point3D(x, y, Float(n))
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .tuple(var t):
            guard case .integer(let n) = sel, n >= 1, Int(n) <= Int(t.count), case .integer(let v) = value else {
                throw error("script", "invalid-path", .path(path), sel)
            }
            t[Int(n) - 1] = UInt8(clamping: v)
            return .tuple(t)
        case .time(let t):
            guard let n = Numeric.double(value) else { throw error("script", "invalid-arg", value) }
            let a = abs(t)
            let h = (a / 3600).rounded(.down)
            let m = ((a - h * 3600) / 60).rounded(.down)
            let s = a - h * 3600 - m * 60
            switch accessor(sel, ["hour", "minute", "second"]) {
            case 1: return .time(n * 3600 + m * 60 + s)
            case 2: return .time(h * 3600 + n * 60 + s)
            case 3: return .time(h * 3600 + m * 60 + n)
            default: throw error("script", "invalid-path", .path(path), sel)
            }
        case .date(let d):
            guard let updated = DateOps.setField(d, sel, value) else {
                throw error("script", "invalid-path", .path(path), sel)
            }
            return .date(updated)
        case .bitset(let bs):
            try BitsetOps.apply(self, bs, sel, on: value.isTruthy)
            return nil
        case .event(let e):
            switch sel.anyWord?.name.lowercased() ?? "" {
            case "type":
                guard let w = value.anyWord else { throw error("script", "invalid-arg", value) }
                e.type = w.sym
            case "face": e.face = value
            case "window": e.window = value
            case "offset": e.offset = value
            case "key": e.key = value
            case "picked": e.picked = value
            case "flags": e.setFlags(from: value)
            default: throw error("script", "invalid-path", .path(path), sel)
            }
            return nil
        default:
            if let hook = pathSetHook, try hook(self, parent, sel, value) { return nil }
            throw error("script", "bad-path-type", sel, .datatype(parent.type), .path(path))
        }
    }

    /// Assigns an object field, firing `on-change*` when the object has one.
    func setObjectField(_ c: Context, _ index: Int, _ value: Value, word: Word) throws(Signal) {
        let old = c.values[index]
        c.values[index] = value
        if c.onChange >= 0 { try fireOnChange(c, index, old: old, new: value, word: word) }
    }
}
