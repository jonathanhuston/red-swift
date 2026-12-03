import Foundation

/// make/to/form/mold, reflection, sets, string case, and the definitions upstream generates at
/// compile time (type predicates, `to-*` wrappers, operators).
extension Natives {
    static func registerAll(_ I: Interpreter) {
        registerControl(I)
        registerSeries(I)
        registerMath(I)
        registerData(I)
        registerGenerated(I)
        registerIO(I)
        registerParse(I)
        registerCodecs(I)
        registerImages(I)
        registerMoney(I)
        registerProcess(I)
    }

    /// Definitions that must win over what the Red-level files define.
    static func registerOverrides(_ I: Interpreter) {
        // upstream implements these with Red/System bodies
        func alias(_ name: String, _ spec: String, _ target: String, radians: Bool) {
            I.defNew(name, spec) { (I: Interpreter, b: Int) throws(Signal) -> Value in
                guard let x = Numeric.double(I.stack[b]) else { throw I.error("script", "invalid-arg", I.stack[b]) }
                switch target {
                case "cos": return .float(cos(x))
                case "sin": return .float(sin(x))
                case "tan": return .float(tan(x))
                case "acos": return .float(acos(x))
                case "asin": return .float(asin(x))
                case "atan": return .float(atan(x))
                default: return .float(sqrt(x))
                }
            }
        }
        alias("cos", "[\"Returns the trigonometric cosine\" angle [float!]]", "cos", radians: true)
        alias("sin", "[\"Returns the trigonometric sine\" angle [float!]]", "sin", radians: true)
        alias("tan", "[\"Returns the trigonometric tangent\" angle [float!]]", "tan", radians: true)
        alias("acos", "[\"Returns the trigonometric arccosine\" cosine [float!]]", "acos", radians: true)
        alias("asin", "[\"Returns the trigonometric arcsine\" sine [float!]]", "asin", radians: true)
        alias("atan", "[\"Returns the trigonometric arctangent\" tangent [float!]]", "atan", radians: true)
        alias("sqrt", "[\"Returns the square root of a number\" number [number!]]", "sqrt", radians: true)
        I.defNew("atan2", "[\"Returns the smallest angle between the vectors (1,0) and (x,y)\" y [number!] x [number!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let y = Numeric.double(I.stack[b]), let x = Numeric.double(I.stack[b + 1]) else {
                throw I.error("script", "invalid-arg", I.stack[b])
            }
            return .float(atan2(y, x))
        }
        I.defOp("//", "modulo")
        I.setGlobal("null-handle", .handle(HandleObject(id: 0)))
        // hot mezzanines: native versions of first/second/last/empty?
        func nth(_ name: String, _ n: Int) {
            I.defNew(name, "[\"Returns the \(name) value in a series\" s [series! tuple! pair! any-point! date! time!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                let v = I.stack[b]
                if let s = SeriesRef(v) {
                    let i = s.index + n - 1
                    return i < s.count ? s.element(i) : .none
                }
                return try I.pathGet(v, .int(n), path: Series(BlockBuffer([v])))
            }
        }
        nth("first", 1)
        nth("second", 2)
        nth("third", 3)
        nth("fourth", 4)
        nth("fifth", 5)
        I.defNew("last", "[\"Returns the last value in a series\" s [series! tuple!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if let s = SeriesRef(v) { return s.length > 0 ? s.element(s.count - 1) : .none }
            if case .tuple(let t) = v { return .int(Int(t[Int(t.count) - 1])) }
            throw I.error("script", "invalid-arg", v)
        }
        I.defNew("empty?", "[\"Returns true if data is a series at its tail or an empty map\" data [series! none! map!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if let s = SeriesRef(v) { return .logic(s.length <= 0) }
            if case .map(let m) = v { return .logic(m.keys.isEmpty) }
            if case .none = v { return .logic(true) }
            throw I.error("script", "invalid-arg", v)
        }
    }

    static func registerData(_ I: Interpreter) {
        I.def("make", "type spec") { (I: Interpreter, b: Int) throws(Signal) -> Value in try I.make(I.stack[b], I.stack[b + 1]) }
        I.def("to", "type spec") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .datatype(let t): return try I.to(t, I.stack[b + 1])
            default: return try I.to(I.stack[b].type, I.stack[b + 1])
            }
        }
        I.def("as", "type spec") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let t: TypeID
            if case .datatype(let dt) = I.stack[b] { t = dt } else { t = I.stack[b].type }
            let v = I.stack[b + 1]
            if let s = v.anyBlock { return Value.list(t, s) }
            if let s = v.anyString { return Value.text(t, s) }
            throw I.error("script", "invalid-arg", v)
        }
        I.def("form", "value part limit") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let limit: Int? = I.on(b, 1) ? Numeric.int32(I.stack[b + 2]).map { Int($0) } : nil
            return .str(Molder.form(I.stack[b], limit: limit))
        }
        I.def("mold", "value only all flat part limit") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let limit: Int? = I.on(b, 4) ? Numeric.int32(I.stack[b + 5]).map { Int($0) } : nil
            return .str(Molder.mold(I.stack[b], only: I.on(b, 1), all: I.on(b, 2), flat: I.on(b, 3), limit: limit))
        }
        I.def("reflect", "value field") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let field = I.stack[b + 1].anyWord?.name.lowercased() else { return .none }
            return try I.reflect(I.stack[b], field)
        }
        I.def("modify", "target field value case") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let field = I.stack[b + 1].anyWord?.name.lowercased() else { return I.stack[b] }
            if field == "owned" {
                switch I.stack[b + 2] {
                case .none:
                    I.own(I.stack[b], owner: nil, word: -1)
                case .block(let spec):
                    if spec.length >= 2, case .object(let owner) = spec.buf.cells[spec.head],
                        let w = spec.buf.cells[spec.head + 1].anyWord
                    {
                        I.own(I.stack[b], owner: owner, word: w.sym)
                    }
                default: break
                }
            }
            return I.stack[b]
        }
        func changeCase(_ name: String, upper: Bool) {
            I.def(name, "string part limit") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                let v = I.stack[b]
                if case .char(let c) = v {
                    guard let u = Unicode.Scalar(c) else { return v }
                    let m = (upper ? u.properties.uppercaseMapping : u.properties.lowercaseMapping).unicodeScalars
                    return m.count == 1 ? .char(m.first!.value) : v
                }
                guard let s = v.anyString else { throw I.error("script", "invalid-arg", v) }
                var end = s.buf.s.count
                if I.on(b, 1) { end = Swift.min(end, s.head + Swift.max(0, try I.partCount(SeriesRef(v)!, I.stack[b + 2]))) }
                var i = s.head
                while i < end {
                    if let u = Unicode.Scalar(s.buf.s[i]) {
                        let m = (upper ? u.properties.uppercaseMapping : u.properties.lowercaseMapping).unicodeScalars
                        if m.count == 1 { s.buf.s[i] = m.first!.value }
                    }
                    i += 1
                }
                return v
            }
        }
        changeCase("uppercase", upper: true)
        changeCase("lowercase", upper: false)

        // set operations
        func setOp(_ name: String, _ slots: String, _ pick: @escaping (Bool, Bool) -> Bool, both: Bool) {
            I.def(name, slots) { (I: Interpreter, b: Int) throws(Signal) -> Value in
                let a = I.stack[b]
                let c = both ? I.stack[b + 1] : Value.none
                let caseIdx = both ? 2 : 1
                let strict = I.on(b, caseIdx)
                var skip = 1
                if I.on(b, caseIdx + 1), let n = Numeric.int32(I.stack[b + caseIdx + 2]) { skip = Swift.max(1, Int(n)) }
                switch (a, c) {
                case (.date(let x), .date(let y)) where name == "difference":
                    return .time(DateOps.instant(x) - DateOps.instant(y))
                case (.typeset(let x), .typeset(let y)):
                    switch name {
                    case "union": return .typeset(Typeset(bits: x.bits | y.bits))
                    case "intersect": return .typeset(Typeset(bits: x.bits & y.bits))
                    case "difference": return .typeset(Typeset(bits: x.bits ^ y.bits))
                    default: return .typeset(Typeset(bits: x.bits & ~y.bits))
                    }
                case (.bitset(let x), .bitset(let y)):
                    switch name {
                    case "union": return .bitset(BitsetOps.combine(x, y, .or))
                    case "intersect": return .bitset(BitsetOps.combine(x, y, .and))
                    case "difference": return .bitset(BitsetOps.combine(x, y, .xor))
                    default: return .bitset(BitsetOps.combine(x, y, .exclude))
                    }
                default: break
                }
                guard let sa = SeriesRef(a) else { throw I.error("script", "invalid-arg", a) }
                let sb = SeriesRef(c)
                if both && sb == nil { throw I.error("script", "invalid-arg", c) }
                @MainActor func items(_ s: SeriesRef) -> [Value] { (s.index..<s.count).map { s.element($0) } }
                var textual = false
                if case .text = sa { textual = true }
                @MainActor func eq(_ x: Value, _ y: Value) -> Bool {
                    if strict { return Compare.strictEqual(x, y) }
                    // the characters of a string compare without regard to case
                    if textual, case .char(let p) = x, case .char(let q) = y { return Compare.foldCase(p) == Compare.foldCase(q) }
                    return Compare.equal(x, y)
                }
                /// A set of record keys with hashed lookup where the value allows it.
                final class Keys {
                    var hashed: [Int: [Value]] = [:]
                    var plain: [Value] = []
                }
                @MainActor func hash(_ v: Value) -> Int? {
                    if case .char(let ch) = v { return Int(strict ? ch : Compare.foldCase(ch)) }
                    return MapObject.keyHash(v)
                }
                @MainActor func insert(_ keys: Keys, _ v: Value) {
                    if let h = hash(v) { keys.hashed[h, default: []].append(v) } else { keys.plain.append(v) }
                }
                @MainActor func contains(_ keys: Keys, _ v: Value) -> Bool {
                    if let h = hash(v) {
                        guard let bucket = keys.hashed[h] else { return false }
                        for k in bucket where eq(k, v) { return true }
                        return false
                    }
                    for k in keys.plain where eq(k, v) { return true }
                    return false
                }
                @MainActor func keys(of list: [Value]) -> Keys {
                    let k = Keys()
                    var i = 0
                    while i < list.count {
                        insert(k, list[i])
                        i += skip
                    }
                    return k
                }
                let la = items(sa)
                let lb = sb.map(items) ?? []
                var out: [Value] = []
                let seen = Keys()
                @MainActor func add(_ list: [Value], inOther: Keys?, want: (Bool) -> Bool) {
                    var i = 0
                    while i < list.count {
                        let v = list[i]
                        if want(inOther.map { contains($0, v) } ?? false) && !contains(seen, v) {
                            insert(seen, v)
                            out.append(contentsOf: list[i..<Swift.min(i + skip, list.count)])
                        }
                        i += skip
                    }
                }
                switch name {
                case "unique": add(la, inOther: nil, want: { _ in true })
                case "union":
                    add(la, inOther: nil, want: { _ in true })
                    add(lb, inOther: nil, want: { _ in true })
                case "intersect": add(la, inOther: keys(of: lb), want: { $0 })
                case "difference":
                    add(la, inOther: keys(of: lb), want: { !$0 })
                    add(lb, inOther: keys(of: la), want: { !$0 })
                default: add(la, inOther: keys(of: lb), want: { !$0 })
                }
                _ = pick
                switch sa {
                case .block(let t, _): return Value.list(t, Series(BlockBuffer(out)))
                case .text(let t, _):
                    return Value.text(t, Str(StringBuffer(ContiguousArray(out.compactMap { v -> UInt32? in
                        if case .char(let ch) = v { return ch }
                        return nil
                    }))))
                case .bin:
                    return .binary(Bin(BinaryBuffer(out.compactMap { Numeric.int32($0).map { UInt8(truncatingIfNeeded: $0) } })))
                }
            }
        }
        setOp("union", "set1 set2 case skip size", { $0 || $1 }, both: true)
        setOp("intersect", "set1 set2 case skip size", { $0 && $1 }, both: true)
        setOp("difference", "set1 set2 case skip size", { $0 != $1 }, both: true)
        setOp("exclude", "set1 set2 case skip size", { a, c in a && !c }, both: true)
        setOp("unique", "set case skip size", { a, _ in a }, both: false)

        I.def("new-line", "position value all skip size") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyBlock else { throw I.error("script", "invalid-arg", I.stack[b]) }
            let on = I.stack[b + 1].isTruthy
            if I.on(b, 2) || I.on(b, 3) {
                var step = 1
                if I.on(b, 3), let n = Numeric.int32(I.stack[b + 4]) { step = Swift.max(1, Int(n)) }
                var i = s.head
                while i < s.buf.cells.count {
                    s.buf.setNewLine(at: i, on)
                    if step > 1 {
                        for k in 1..<step where i + k < s.buf.cells.count { s.buf.setNewLine(at: i + k, false) }
                    }
                    i += step
                }
            } else if s.head < s.buf.cells.count {
                s.buf.setNewLine(at: s.head, on)
            }
            return I.stack[b]
        }
        I.def("new-line?", "position") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyBlock else { return .logic(false) }
            return .logic(s.buf.newLine(at: s.head))
        }
        I.def("now", "year month day time zone date weekday yearday precise utc") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let d = DateOps.now(utc: I.on(b, 9), precise: I.on(b, 8))
            let names = ["year", "month", "day", "time", "zone", "date", "weekday", "yearday"]
            // one field at a time, and /precise only goes with /time (or none)
            let asked = names.indices.filter { I.on(b, $0) }
            if asked.count > 1 || (I.on(b, 8) && !asked.isEmpty && asked[0] != 3) { throw I.error("script", "bad-refines") }
            for (i, name) in names.enumerated() where I.on(b, i) {
                return DateOps.field(d, .word(name)) ?? .none
            }
            return .date(d)
        }
        I.def("wait", "value all") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            var secs = 0.0
            switch I.stack[b] {
            case .integer(let i): secs = Double(i)
            case .float(let f), .time(let f): secs = f
            default: break
            }
            if let hook = I.waitHook {
                try hook(I, secs)
            } else if secs > 0 {
                Thread.sleep(forTimeInterval: secs)
            }
            return .none
        }
        I.def("stats", "show info") { (_: Interpreter, _: Int) throws(Signal) -> Value in .int(0) }
        I.def("recycle", "on off") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.def("construct", "block with object only") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let blk) = I.stack[b] else { return .none }
            var proto: Context?
            if I.on(b, 1), case .object(let c) = I.stack[b + 2] { proto = c }
            let ctx = try I.makeObject(spec: nil, proto: proto)
            let cells = blk.buf.cells
            var i = blk.head
            // collect words first, then assign literal values without evaluating
            for cell in cells[blk.head...] {
                if case .setWord(let w) = cell { ctx.add(w.sym) }
            }
            let only = I.on(b, 3)
            while i < cells.count {
                guard case .setWord(let w) = cells[i] else {
                    i += 1
                    continue
                }
                var k = i + 1
                var targets = [w]
                while k < cells.count, case .setWord(let more) = cells[k] {
                    targets.append(more)
                    k += 1
                }
                var v: Value = k < cells.count ? cells[k] : .none
                if !only, case .word(let vw) = v {
                    switch vw.name.lowercased() {
                    case "true", "yes", "on": v = .logic(true)
                    case "false", "no", "off": v = .logic(false)
                    case "none": v = .none
                    default: break
                    }
                }
                if !only, case .litWord(let lw) = v { v = .word(lw) }
                for t in targets { ctx.values[Int(ctx.find(t.sym))] = v }
                i = k + 1
            }
            ctx.classID = Context.newClassID()
            return .object(ctx)
        }
        I.def("extend", "obj spec case") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let target = I.stack[b]
            guard case .block(let spec) = I.stack[b + 1] else {
                if case .map(let m) = target, case .map(let src) = I.stack[b + 1] {
                    for i in 0..<src.keys.count { I.mapPut(m, src.keys[i], src.values[i]) }
                }
                return target
            }
            let cells = spec.buf.cells
            var i = spec.head
            while i + 1 < cells.count {
                switch target {
                case .map(let m): I.mapPut(m, cells[i], cells[i + 1], caseSensitive: I.on(b, 2))
                case .object(let c):
                    if let w = cells[i].anyWord {
                        let idx = c.add(w.sym)
                        c.values[Int(idx)] = cells[i + 1]
                    }
                default: throw I.error("script", "invalid-arg", target)
                }
                i += 2
            }
            return target
        }
        I.def("to-hex", "value size length") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .integer(let v) = I.stack[b] else { throw I.error("script", "invalid-arg", I.stack[b]) }
            var s = String(UInt32(bitPattern: v), radix: 16, uppercase: true)
            var n = 8
            if I.on(b, 1), let k = Numeric.int32(I.stack[b + 2]) { n = Swift.max(1, Int(k)) }
            if s.count < n { s = String(repeating: "0", count: n - s.count) + s }
            if s.count > n { s = String(s.suffix(n)) }
            return .issue(Word(s))
        }
        I.def("dehex", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { throw I.error("script", "invalid-arg", I.stack[b]) }
            let text = s.string
            return Value.text(I.stack[b].type, Str(text.removingPercentEncoding ?? text))
        }
        I.def("enhex", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { throw I.error("script", "invalid-arg", I.stack[b]) }
            // ASCII letters, digits and URL punctuation stay; everything else becomes %XX of its UTF-8
            var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
            allowed.insert(charactersIn: "-._~!*'();:@&=+$,/?#[]%")
            let text = s.string
            return .str(text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text)
        }
        I.def("transcode", "src next one prescan scan part length into dst trace callback") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let src = I.stack[b]
            var chars: ContiguousArray<UInt32>
            var offset = 0
            switch src {
            case .string(let s):
                chars = s.buf.s
                offset = s.head
            case .binary(let bin):
                chars = scalars(String(decoding: bin.buf.bytes[bin.head...], as: UTF8.self))
            default: throw I.error("script", "invalid-arg", src)
            }
            if I.on(b, 5), let n = Numeric.int32(I.stack[b + 6]) {
                chars = ContiguousArray(chars[0..<Swift.min(chars.count, offset + Swift.max(0, Int(n)))])
            }
            let lexer = Lexer(chars, from: offset)
            let next = I.on(b, 1)
            let one = I.on(b, 2)
            let scanOnly = I.on(b, 3) || I.on(b, 4)
            do {
                if next || one || scanOnly {
                    let v = try lexer.next()
                    if scanOnly {
                        // /scan and /prescan report the datatype of the next value (none at the end)
                        guard let v else { return .none }
                        if next {
                            let rest: Value = { if case .string(let s) = src { return .string(Str(s.buf, lexer.pos)) } else { return src } }()
                            return .block([.datatype(v.type), rest])
                        }
                        return .datatype(v.type)
                    }
                    if one {
                        guard var v else { return .block([]) }
                        if let w = v.anyWord { v = Value.wordLike(v.type, I.bindWord(w, to: I.global)) }
                        if let blk = v.anyBlock { I.bind(blk.buf, to: I.global) }
                        return v
                    }
                    let rest: Value = { if case .string(let s) = src { return .string(Str(s.buf, lexer.pos)) } else { return src } }()
                    guard var v else { return .block([.block([]), rest]) }
                    if let w = v.anyWord { v = Value.wordLike(v.type, I.bindWord(w, to: I.global)) }
                    if let blk = v.anyBlock { I.bind(blk.buf, to: I.global) }
                    return .block([v, rest])
                }
                let buf = try lexer.scanAll()
                I.bind(buf, to: I.global)
                if I.on(b, 7), let dst = I.stack[b + 8].anyBlock {
                    try SeriesOps.insert(I, dst.buf, at: dst.buf.cells.count, buf.cells, action: "append")
                    return I.stack[b + 8]
                }
                return .block(Series(buf))
            } catch let e as LexError {
                if scanOnly { return .datatype(.error) }
                throw I.syntaxError(e)
            } catch {
                throw Signal.halt
            }
        }
    }

    // MARK: Compile-time generated definitions

    static func registerGenerated(_ I: Interpreter) {
        // operators (environment/operators.red)
        let ops: [(String, String)] = [
            ("+", "add"), ("-", "subtract"), ("*", "multiply"), ("/", "divide"), ("%", "remainder"),
            ("=", "equal?"), ("<>", "not-equal?"), ("==", "strict-equal?"), ("=?", "same?"),
            ("<", "lesser?"), (">", "greater?"), ("<=", "lesser-or-equal?"), (">=", "greater-or-equal?"),
            ("**", "power"), ("and", "and~"), ("or", "or~"), ("xor", "xor~"),
        ]
        for (name, target) in ops { I.defOp(name, target) }
        I.defNew("shift-left", "[data [integer!] bits [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .integer(let x) = I.stack[b], case .integer(let n) = I.stack[b + 1] else { return .none }
            return .integer(x << Int32(n & 31))
        }
        I.defNew("shift-right", "[data [integer!] bits [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .integer(let x) = I.stack[b], case .integer(let n) = I.stack[b + 1] else { return .none }
            return .integer(x >> Int32(n & 31))
        }
        I.defNew("shift-logical", "[data [integer!] bits [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .integer(let x) = I.stack[b], case .integer(let n) = I.stack[b + 1] else { return .none }
            return .integer(Int32(bitPattern: UInt32(bitPattern: x) >> UInt32(n & 31)))
        }
        I.defOp("<<", "shift-left")
        I.defOp(">>", "shift-right")
        I.defOp(">>>", "shift-logical")

        // reflectors
        for field in ["spec", "body", "words", "class", "values"] {
            I.defNew("\(field)-of", "[value]") { (I: Interpreter, b: Int) throws(Signal) -> Value in try I.reflect(I.stack[b], field) }
        }
        // one predicate per datatype
        for t in TypeID.userTypes {
            let name = String(t.name.dropLast()) + "?"
            I.defNew(name, "[\"Returns true if the value is this type\" value [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                .logic(I.stack[b].type == t)
            }
        }
        // typeset predicates: resolved through the typeset words scalars.red defines
        let families = [
            "any-list", "any-block", "any-function", "any-object", "any-path", "any-string", "any-word", "series",
            "number", "immediate", "scalar", "all-word", "any-point", "planar",
        ]
        for family in families {
            let word = I.globalWord(family + "!")
            I.defNew(family + "?", "[\"Returns true if the value is any type of \(family)\" value [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                guard case .typeset(let ts) = try I.get(word) else { return .logic(false) }
                return .logic(ts.contains(I.stack[b].type))
            }
        }
        // to-<type> wrappers
        let convertible: [TypeID] = [
            .bitset, .binary, .block, .char, .email, .file, .float, .getPath, .getWord, .hash, .integer, .issue,
            .litPath, .litWord, .logic, .map, .none, .pair, .paren, .path, .percent, .refinement, .setPath, .setWord,
            .string, .tag, .time, .typeset, .tuple, .unset, .url, .word, .image, .date, .money, .ref, .point2D, .point3D,
        ]
        for t in convertible {
            let name = "to-" + String(t.name.dropLast())
            I.defNew(name, "[\"Convert to \(t.name) value\" value]") { (I: Interpreter, b: Int) throws(Signal) -> Value in try I.to(t, I.stack[b]) }
        }
    }
}

extension Interpreter {
    func reflect(_ v: Value, _ field: String) throws(Signal) -> Value {
        switch (v, field) {
        case (.function(let f), "spec"): return .block(Series(SeriesOps.copy(f.spec.buf, from: f.spec.head, deep: true)))
        case (.function(let f), "body"): return .block(f.body)
        case (.function(let f), "words"):
            return .block(Series(BlockBuffer(f.call.slots.enumerated().map { i, s in
                f.call.isRefSlot[i] ? Value.refinement(Word(s)) : Value.word(Word(s))
            })))
        case (.native(let n), "spec"): return .block(Series(SeriesOps.copy(n.spec.buf, from: n.spec.head, deep: true)))
        case (.native, "body"): return .none
        case (.native(let n), "words"):
            return .block(Series(BlockBuffer(n.call.slots.map { Value.word(Word($0)) })))
        case (.op(let o), _): return try reflect(o.target, field)
        case (.object(let c), "words"), (.error(let c), "words"):
            return .block(Series(BlockBuffer((0..<c.count).map { Value.word(Word(c.syms[$0], ctx: c, index: Int32($0))) })))
        case (.object(let c), "values"), (.error(let c), "values"):
            return .block(Series(BlockBuffer(c.values)))
        case (.object(let c), "body"), (.error(let c), "body"):
            return .block(Series(objectBody(c)))
        case (.object(let c), "class"): return .int(c.classID)
        case (.object(let c), "events?"): return .logic(c.onChange >= 0 || c.onDeepChange >= 0)
        case (.object(let c), "owner"), (.object(let c), "changed"):
            _ = c
            return .none
        case (.map(let m), "words"):
            return .block(Series(BlockBuffer(m.keys.map { k -> Value in
                if case .setWord(let w) = k { return .word(w) }
                return k
            })))
        case (.map(let m), "values"): return .block(Series(BlockBuffer(m.values)))
        case (.map, "body"): return .block(Series(try blockFrom(v)))
        default:
            if let hook = reflectHook, let r = try hook(self, v, field) { return r }
            throw error("script", "invalid-arg", .word(Word(field)))
        }
    }
}
