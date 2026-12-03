import Foundation

/// `make` and `to`.
extension Interpreter {
    func badMake(_ type: TypeID, _ spec: Value) -> Signal { error("script", "bad-make-arg", .datatype(type), spec) }
    func badTo(_ type: TypeID, _ spec: Value) -> Signal { error("script", "bad-to-arg", .datatype(type), spec) }

    /// Lexes text that should hold exactly one value.
    func loadOne(_ text: String) -> Value? {
        guard let buf = try? Lexer(text).scanAll(), buf.cells.count == 1 else { return nil }
        bind(buf, to: global)
        return buf.cells[0]
    }

    func blockFrom(_ spec: Value) throws(Signal) -> BlockBuffer {
        switch spec {
        case .block(let s), .paren(let s), .hash(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            return SeriesOps.copy(s.buf, from: s.head, deep: false)
        case .string(let s):
            return try load(s.string)
        case .object(let c), .error(let c):
            return objectBody(c)
        case .map(let m):
            let out = BlockBuffer()
            for i in 0..<m.keys.count {
                out.cells.append(m.keys[i])
                out.cells.append(m.values[i])
            }
            return out
        case .typeset(let ts):
            return BlockBuffer(ts.types.map { .datatype($0) })
        case .none:
            return BlockBuffer()
        default:
            return BlockBuffer([spec])
        }
    }

    /// `body-of` an object: set-word/value pairs, with words and paths quoted.
    func objectBody(_ c: Context) -> BlockBuffer {
        let out = BlockBuffer()
        for i in 0..<c.count {
            out.cells.append(.setWord(Word(c.syms[i], ctx: c, index: Int32(i))))
            out.setNewLine(at: out.cells.count - 1, true)
            switch c.values[i] {
            case .word(let w): out.cells.append(.litWord(w))
            case .path(let p): out.cells.append(.litPath(p))
            default: out.cells.append(c.values[i])
            }
        }
        return out
    }

    func to(_ type: TypeID, _ spec: Value) throws(Signal) -> Value {
        if spec.type == type {
            if SeriesRef(spec) != nil { return SeriesOps.deepCopy(spec, strings: true).shallowCopy(of: spec) }
            return spec
        }
        switch type {
        case .integer:
            switch spec {
            case .float(let f), .percent(let f):
                guard f.isFinite, f >= -2147483648.99, f <= 2147483647.99 else { throw error("script", "type-limit", .datatype(.integer)) }
                return .integer(Int32(f.rounded(.towardZero)))
            case .char(let c): return .integer(Int32(truncatingIfNeeded: c))
            case .time(let t): return .integer(Int32(clamping: safeInt(t.rounded(.towardZero))))
            case .logic(let l): return .integer(l ? 1 : 0)
            case .date(let d): return .integer(Int32(clamping: Int(DateOps.instant(d))))
            case .string(let s), .tag(let s), .file(let s), .url(let s), .email(let s), .ref(let s):
                let text = s.string.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty, let v = try? Lexer.classifyNumber(Array(text.utf8)) else { throw badTo(type, spec) }
                switch v {
                case .integer: return v
                case .float, .percent: return try to(.integer, v)
                default: throw badTo(type, spec)
                }
            case .binary(let b):
                var v: UInt32 = 0
                for byte in b.buf.bytes[b.head...].suffix(4) { v = v << 8 | UInt32(byte) }
                return .integer(Int32(bitPattern: v))
            case .issue(let w):
                guard let v = UInt32(w.name, radix: 16) else { throw badTo(type, spec) }
                return .integer(Int32(bitPattern: v))
            case .money(let m):
                let whole = m.units / MoneyObject.scale
                guard whole >= Int128(Int32.min), whole <= Int128(Int32.max) else { throw error("script", "type-limit", .datatype(.integer)) }
                return .integer(Int32(whole))
            default: throw badTo(type, spec)
            }
        case .float, .percent:
            var d: Double
            switch spec {
            case .integer(let i): d = Double(i)
            case .float(let f), .percent(let f): d = f
            case .char(let c): d = Double(c)
            case .time(let t): d = t
            case .money(let m): d = MoneyOps.double(m)
            case .string(let s), .tag(let s), .file(let s), .url(let s), .email(let s), .ref(let s):
                let text = s.string.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty, let v = try? Lexer.classifyNumber(Array(text.utf8)) else { throw badTo(type, spec) }
                switch v {
                case .integer(let i): d = Double(i)
                case .float(let f): d = f
                case .percent(let f): return type == .percent ? .percent(f) : .float(f)
                default: throw badTo(type, spec)
                }
            case .binary(let b):
                var bits: UInt64 = 0
                for byte in b.buf.bytes[b.head...].suffix(8) { bits = bits << 8 | UInt64(byte) }
                d = Double(bitPattern: bits)
            default: throw badTo(type, spec)
            }
            return type == .percent ? .percent(d) : .float(d)
        case .char:
            switch spec {
            case .integer(let i):
                guard i >= 0, i <= 0x10FFFF else { throw badTo(type, spec) }
                return .char(UInt32(i))
            case .float(let f):
                guard f >= 0, f <= 0x10FFFF else { throw badTo(type, spec) }
                return .char(UInt32(f))
            case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s):
                guard s.length >= 1 else { throw badTo(type, spec) }
                return .char(s.buf.s[s.head])
            case .binary(let b):
                guard let first = String(decoding: b.buf.bytes[b.head...], as: UTF8.self).unicodeScalars.first else {
                    throw badTo(type, spec)
                }
                return .char(first.value)
            default: throw badTo(type, spec)
            }
        case .logic:
            return .logic(spec.isTruthy)
        case .none:
            return .none
        case .unset:
            return .unset
        case .string, .file, .url, .tag, .email, .ref:
            var chars: ContiguousArray<UInt32>
            switch spec {
            case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
                chars = ContiguousArray(s.buf.s[s.head...])
            case .binary(let b):
                chars = scalars(String(decoding: b.buf.bytes[b.head...], as: UTF8.self))
            case .block(let blk), .paren(let blk), .hash(let blk):
                chars = []
                for (i, cell) in blk.buf.cells[blk.head...].enumerated() {
                    if type == .url && i == 1 { chars.append(contentsOf: scalars("://")) }
                    if type == .url && i > 1 { chars.append(0x2F) }
                    chars.append(contentsOf: scalars(Molder.form(cell)))
                }
            case .char(let c):
                chars = [c]
            case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w), .refinement(let w), .issue(let w):
                chars = scalars(w.name)
            case .money(let m):
                chars = scalars(MoneyOps.form(m, all: true, group: true, digits: 5))
            default:
                chars = scalars(Molder.form(spec))
            }
            return Value.text(type, Str(StringBuffer(chars)))
        case .binary:
            switch spec {
            case .integer(let i):
                let u = UInt32(bitPattern: i)
                return .binary(Bin(BinaryBuffer([UInt8(u >> 24), UInt8(u >> 16 & 255), UInt8(u >> 8 & 255), UInt8(u & 255)])))
            case .float(let f):
                let bits = f.bitPattern
                return .binary(Bin(BinaryBuffer((0..<8).map { UInt8(truncatingIfNeeded: bits >> UInt64(56 - $0 * 8)) })))
            case .tuple(let t):
                return .binary(Bin(BinaryBuffer(t.bytes)))
            case .bitset(let bs):
                return .binary(Bin(BinaryBuffer(bs.bytes)))
            case .issue(let w):
                // hex digits, as in #FF8800
                let hex = Array(w.name.unicodeScalars.map { $0.value })
                guard hex.count % 2 == 0, hex.allSatisfy(isHexDigit) else { throw badTo(type, spec) }
                var bytes = ContiguousArray<UInt8>()
                var i = 0
                while i < hex.count {
                    bytes.append(UInt8(hexValue(hex[i]) << 4 | hexValue(hex[i + 1])))
                    i += 2
                }
                return .binary(Bin(BinaryBuffer(bytes)))
            default:
                return .binary(Bin(BinaryBuffer(try bytesOf(spec))))
            }
        case .block, .paren, .hash, .path, .setPath, .getPath, .litPath:
            if case .vector(let v) = spec {
                return Value.list(type, Series(BlockBuffer(ContiguousArray(v.buf.cells[v.head...]))))
            }
            return Value.list(type, Series(try blockFrom(spec)))
        case .vector:
            return try makeVector(spec)
        case .word, .setWord, .getWord, .litWord, .refinement, .issue:
            switch spec {
            case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w), .refinement(let w), .issue(let w):
                return Value.wordLike(type, w)
            case .string(let s), .tag(let s), .file(let s), .url(let s), .email(let s), .ref(let s):
                let text = s.string
                if type == .issue || type == .refinement {
                    guard !text.isEmpty, !text.contains(where: { $0 == " " }) else { throw badTo(type, spec) }
                    return Value.wordLike(type, Word(Symbols.intern(text), ctx: global, index: global.add(Symbols.intern(text))))
                }
                guard let v = loadOne(text), let w = v.anyWord else { throw badTo(type, spec) }
                if case .issue = v { throw badTo(type, spec) }
                if case .refinement = v { throw badTo(type, spec) }
                return Value.wordLike(type, w)
            case .char(let c):
                guard let v = loadOne(String(Unicode.Scalar(c) ?? "?")), let w = v.anyWord else { throw badTo(type, spec) }
                return Value.wordLike(type, w)
            case .datatype(let t):
                return Value.wordLike(type, globalWord(t.name))
            case .logic(let l):
                return Value.wordLike(type, globalWord(l ? "true" : "false"))
            default: throw badTo(type, spec)
            }
        case .pair:
            switch spec {
            case .integer(let i): return .pair(i, i)
            case .float(let f): return .pair(Int32(clamping: safeInt(f)), Int32(clamping: safeInt(f)))
            case .point2D(let x, let y):
                guard x.isFinite, y.isFinite else { throw badTo(type, spec) }
                return .pair(Int32(clamping: safeInt(Double(x))), Int32(clamping: safeInt(Double(y))))
            case .block(let blk):
                guard blk.length == 2, let x = Numeric.double(blk.buf.cells[blk.head]),
                    let y = Numeric.double(blk.buf.cells[blk.head + 1])
                else { throw badTo(type, spec) }
                return .pair(Int32(clamping: safeInt(Double(x))), Int32(clamping: safeInt(Double(y))))
            case .string(let s):
                guard let v = loadOne(s.string), case .pair = v else { throw badTo(type, spec) }
                return v
            default: throw badTo(type, spec)
            }
        case .point3D:
            switch spec {
            case .point3D: return spec
            case .integer(let i): return .point3D(Float(i), Float(i), Float(i))
            case .float(let f): return .point3D(Float(f), Float(f), Float(f))
            case .block(let blk):
                guard blk.length == 3, let x = Numeric.double(blk.buf.cells[blk.head]),
                    let y = Numeric.double(blk.buf.cells[blk.head + 1]), let z = Numeric.double(blk.buf.cells[blk.head + 2])
                else { throw badTo(type, spec) }
                return .point3D(Float(x), Float(y), Float(z))
            default: throw badTo(type, spec)
            }
        case .point2D:
            switch spec {
            case .integer(let i): return .point2D(Float(i), Float(i))
            case .float(let f): return .point2D(Float(f), Float(f))
            case .pair(let x, let y): return .point2D(Float(x), Float(y))
            case .block(let blk):
                guard blk.length == 2, let x = Numeric.double(blk.buf.cells[blk.head]),
                    let y = Numeric.double(blk.buf.cells[blk.head + 1])
                else { throw badTo(type, spec) }
                return .point2D(Float(x), Float(y))
            default: throw badTo(type, spec)
            }
        case .tuple:
            switch spec {
            case .block(let blk):
                var bytes: [UInt8] = []
                for cell in blk.buf.cells[blk.head...] {
                    guard let n = Numeric.int32(cell), n >= 0, n <= 255 else { throw badTo(type, spec) }
                    bytes.append(UInt8(n))
                }
                guard bytes.count >= 3, bytes.count <= 12 else { throw badTo(type, spec) }
                return .tuple(Tuple(bytes))
            case .binary(let b):
                let bytes = Array(b.buf.bytes[b.head...].prefix(12))
                guard bytes.count >= 3 else { throw badTo(type, spec) }
                return .tuple(Tuple(bytes))
            case .issue(let w):
                let hex = Array(w.name.unicodeScalars.map { $0.value })
                guard hex.count == 6 || hex.count == 8 || hex.count == 3, hex.allSatisfy(isHexDigit) else {
                    throw badTo(type, spec)
                }
                var bytes: [UInt8] = []
                if hex.count == 3 {
                    for h in hex { bytes.append(UInt8(hexValue(h) * 17)) }
                } else {
                    var i = 0
                    while i < hex.count {
                        bytes.append(UInt8(hexValue(hex[i]) << 4 | hexValue(hex[i + 1])))
                        i += 2
                    }
                }
                return .tuple(Tuple(bytes))
            case .string(let s):
                guard let v = loadOne(s.string), case .tuple = v else { throw badTo(type, spec) }
                return v
            default: throw badTo(type, spec)
            }
        case .time:
            switch spec {
            case .integer(let i): return .time(Double(i))
            case .float(let f), .percent(let f): return .time(f)
            case .block(let blk):
                let c = blk.buf.cells[blk.head...].map { Numeric.double($0) }
                guard c.count >= 1, c.count <= 3, !c.contains(where: { $0 == nil }) else { throw badTo(type, spec) }
                var t = c[0]! * 3600
                if c.count > 1 { t += c[1]! * 60 }
                if c.count > 2 { t += c[2]! }
                return .time(t)
            case .string(let s):
                guard let v = loadOne(s.string), case .time = v else { throw badTo(type, spec) }
                return v
            case .date(let d): return .time(d.time)
            default: throw badTo(type, spec)
            }
        case .date:
            switch spec {
            case .integer(let i):
                let days = Int((Double(i) / 86400).rounded(.down))
                return .date(DateOps.make(days: days, time: Double(i) - Double(days) * 86400, zone: 0))
            case .block(let blk):
                // [day month year] or [year month day], then a time (or hour [minute [second]]),
                // then a zone (a time, or hours [minutes])
                let c = Array(blk.buf.cells[blk.head...])
                guard c.count >= 3, case .integer(let a) = c[0], case .integer(let m) = c[1], case .integer(let y) = c[2] else {
                    throw badTo(type, spec)
                }
                let (day, year) = a > 31 ? (Int(y), Int(a)) : (Int(a), Int(y))
                var rest = Array(c[3...])
                var time: Double?
                if let first = rest.first {
                    if case .time(let t) = first {
                        time = t
                        rest.removeFirst()
                    } else {
                        var parts: [Double] = []
                        while parts.count < 3, let v = rest.first {
                            if case .integer(let n) = v {
                                parts.append(Double(n))
                            } else if case .float(let f) = v, parts.count == 2 {
                                parts.append(f)
                            } else {
                                break
                            }
                            rest.removeFirst()
                        }
                        guard !parts.isEmpty else { throw badTo(type, spec) }
                        time = parts[0] * 3600 + (parts.count > 1 ? parts[1] * 60 : 0) + (parts.count > 2 ? parts[2] : 0)
                    }
                }
                var zone = 0
                if !rest.isEmpty {
                    switch rest[0] {
                    case .time(let z):
                        guard rest.count == 1 else { throw badTo(type, spec) }
                        zone = Int((z / 60).rounded())
                    case .integer(let h):
                        var minutes = 0
                        if rest.count == 2, case .integer(let mm) = rest[1] {
                            minutes = Int(mm)
                        } else if rest.count != 1 {
                            throw badTo(type, spec)
                        }
                        zone = Int(h) * 60 + (h < 0 ? -minutes : minutes)
                    default:
                        throw badTo(type, spec)
                    }
                }
                let days = DateMath.daysFromCivil(year, Int(m), 1) + day - 1
                return .date(DateOps.make(days: days, time: time, zone: zone))
            case .string(let s):
                guard let v = loadOne(s.string), case .date = v else { throw badTo(type, spec) }
                return v
            default: throw badTo(type, spec)
            }
        case .map:
            let cells = try blockFrom(spec).cells
            guard cells.count % 2 == 0 else { throw badTo(type, spec) }
            let m = MapObject()
            var i = 0
            while i < cells.count {
                mapPut(m, cells[i], cells[i + 1])
                i += 2
            }
            return .map(m)
        case .typeset:
            var ts = Typeset()
            guard case .block(let blk) = spec else { throw badTo(type, spec) }
            for cell in blk.buf.cells[blk.head...] {
                var v = cell
                if case .word(let w) = cell { v = try get(w) }
                switch v {
                case .datatype(let t): ts.insert(t)
                case .typeset(let other): ts.bits |= other.bits
                default: throw error("script", "invalid-arg", cell)
                }
            }
            return .typeset(ts)
        case .bitset:
            return .bitset(try BitsetOps.make(self, spec))
        case .datatype:
            if case .word(let w) = spec, let t = TypeID.named(w.name) { return .datatype(t) }
            throw badTo(type, spec)
        case .error:
            return try makeError(spec)
        case .object:
            if case .block(let b) = spec { return .object(try makeObject(spec: SeriesOps.copySeries(b), proto: nil)) }
            if case .object = spec { return spec }
            if case .map(let m) = spec {
                let out = BlockBuffer()
                for i in 0..<m.keys.count {
                    out.cells.append(m.keys[i])
                    out.cells.append(m.values[i])
                }
                return .object(try makeObject(spec: Series(out), proto: nil))
            }
            throw badTo(type, spec)
        case .money:
            switch spec {
            case .money: return spec
            case .integer(let n): return .money(MoneyObject(units: Int128(n) * MoneyObject.scale, currency: ""))
            case .float(let f): return .money(MoneyObject(units: try MoneyOps.fromFloat(self, f, strict: true), currency: ""))
            case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
                guard let m = MoneyOps.parse(s.string, dollar: false, known: { self.currencyKnown($0) }) else { throw badTo(type, spec) }
                return .money(m)
            default: throw badTo(type, spec)
            }
        default:
            if let hook = toHook, let v = try hook(self, type, spec) { return v }
            throw badTo(type, spec)
        }
    }

    /// make vector! [1 2 3] | make vector! 10 | make vector! [float! 64 [1.0 2.0]] | [integer! 16 5]
    func makeVector(_ spec: Value) throws(Signal) -> Value {
        let buf = BlockBuffer()
        buf.elementType = .integer
        buf.elementBits = 32
        func zero(_ t: TypeID) -> Value {
            switch t {
            case .float: return .float(0)
            case .percent: return .percent(0)
            case .char: return .char(0)
            default: return .integer(0)
            }
        }
        func fill(_ values: Series) throws(Signal) {
            let cells = values.buf.cells[values.head...]
            if let first = cells.first, buf.elementType == .integer, first.type != .integer {
                buf.elementType = first.type
                buf.elementBits = (first.type == .float || first.type == .percent) ? 64 : 32
            }
            guard [.integer, .float, .percent, .char].contains(buf.elementType!) else { throw badMake(.vector, spec) }
            for c in cells {
                guard let fitted = VectorOps.fit(buf, c) else { throw badMake(.vector, spec) }
                buf.cells.append(fitted)
            }
        }
        switch spec {
        case .integer(let n):
            guard n >= 0 else { throw badMake(.vector, spec) }
            if n > 268_435_456 { throw error("internal", "no-memory") }
            buf.cells = ContiguousArray(repeating: .integer(0), count: Int(n))
        case .float(let f):
            guard f >= 0 else { throw badMake(.vector, spec) }
            guard f.isFinite, f <= 268_435_456 else { throw f.isFinite ? error("internal", "no-memory") : badMake(.vector, spec) }
            buf.cells = ContiguousArray(repeating: .integer(0), count: Int(f))
        case .vector(let v):
            buf.elementType = v.buf.elementType
            buf.elementBits = v.buf.elementBits
            buf.cells = ContiguousArray(v.buf.cells[v.head...])
        case .block(let b):
            let cells = Array(b.buf.cells[b.head...])
            var typed: TypeID?
            if let first = cells.first {
                var f = first
                if case .word(let w) = f, let v = try? get(w) { f = v }
                if case .datatype(let t) = f { typed = t }
            }
            if let typed {
                guard cells.count >= 2, case .integer(let bits) = cells[1], [8, 16, 32, 64].contains(bits),
                    [.integer, .float, .percent, .char].contains(typed)
                else { throw badMake(.vector, spec) }
                buf.elementType = typed
                buf.elementBits = Int(bits)
                if cells.count >= 3 {
                    switch cells[2] {
                    case .integer(let n):
                        if n > 268_435_456 { throw error("internal", "no-memory") }
                        buf.cells = ContiguousArray(repeating: zero(typed), count: Swift.max(0, Int(n)))
                    case .block(let values):
                        for c in values.buf.cells[values.head...] {
                            guard let fitted = VectorOps.fit(buf, c) else { throw badMake(.vector, spec) }
                            buf.cells.append(fitted)
                        }
                    default: throw badMake(.vector, spec)
                    }
                }
            } else {
                try fill(b)
            }
        default:
            throw badMake(.vector, spec)
        }
        return .vector(Series(buf))
    }

    func makeError(_ spec: Value) throws(Signal) -> Value {
        switch spec {
        case .string:
            return .error(makeErrorObject(category: Symbols.intern("user"), id: Symbols.intern("message"), args: [spec]))
        case .integer(let code):
            for c in catalog.categories {
                let k = Int(code) - c.code
                if k >= 0 && k < c.ids.count && Int(code) / 100 == c.code / 100 {
                    return .error(makeErrorObject(category: c.name, id: c.ids[k].sym, args: []))
                }
            }
            throw error("script", "bad-make-arg", .datatype(.error), spec)
        case .block(let blk):
            // [type: 'script id: 'no-value arg1: ...]  or  [script no-value args...]
            let cells = blk.buf.cells
            var category: Sym?
            var id: Sym?
            var args: [Value] = [.none, .none, .none]
            var positional: [Value] = []
            var pc = blk.head
            while pc < cells.count {
                if case .setWord(let w) = cells[pc] {
                    pc += 1
                    guard pc < cells.count else { break }
                    let v = try evalExpr(blk.buf, &pc)
                    switch w.name.lowercased() {
                    case "type": category = v.anyWord?.sym
                    case "id": id = v.anyWord?.sym
                    case "arg1": args[0] = v
                    case "arg2": args[1] = v
                    case "arg3": args[2] = v
                    default: break
                    }
                } else {
                    positional.append(try evalExpr(blk.buf, &pc))
                }
            }
            if category == nil, positional.count >= 2 {
                category = positional[0].anyWord?.sym
                id = positional[1].anyWord?.sym
                for (i, v) in positional.dropFirst(2).prefix(3).enumerated() { args[i] = v }
            }
            guard let category, let id, catalog.lookup(category: category, id: id) != nil else {
                throw error("script", "bad-make-arg", .datatype(.error), spec)
            }
            return .error(makeErrorObject(category: category, id: id, args: args))
        case .error:
            return spec
        default:
            throw error("script", "bad-make-arg", .datatype(.error), spec)
        }
    }

    func make(_ typeArg: Value, _ spec: Value) throws(Signal) -> Value {
        // a prototype instead of a datatype: objects are cloned and extended
        switch typeArg {
        case .object(let proto):
            switch spec {
            case .block(let b): return .object(try makeObject(spec: SeriesOps.copySeries(b), proto: proto))
            case .object(let other):
                let merged = try makeObject(spec: nil, proto: proto)
                return .object(try makeObject(spec: Series(objectBody(other)), proto: merged))
            default: throw badMake(.object, spec)
            }
        case .error(let proto):
            _ = proto
            return try makeError(spec)
        case .datatype:
            break
        default:
            return try make(.datatype(typeArg.type), spec)
        }
        guard case .datatype(let type) = typeArg else { return .none }
        switch type {
        case .money:
            switch spec {
            case .word(let w):
                let code = w.name.uppercased()
                guard currencyKnown(code) else { throw badMake(type, spec) }
                return .money(MoneyObject(units: 0, currency: code))
            case .block(let b):
                // [currency] integral [fraction]
                var cells = Array(b.buf.cells[b.head...])
                guard cells.count >= 1, cells.count <= 3 else { throw badMake(type, spec) }
                var currency = ""
                if case .word(let w) = cells[0] {
                    currency = w.name.uppercased()
                    guard currencyKnown(currency) else { throw badMake(type, spec) }
                    cells.removeFirst()
                }
                guard let first = cells.first else { throw badMake(type, spec) }
                var units: Int128
                switch first {
                case .integer(let n): units = Int128(n) * MoneyObject.scale
                case .float(let f):
                    units = try MoneyOps.fromFloat(self, f, strict: true)
                    guard cells.count == 1 else { throw badMake(type, spec) }
                default: throw badMake(type, spec)
                }
                if cells.count == 2 {
                    guard case .integer(let frac) = cells[1], frac >= 0, frac <= 99999 else { throw badMake(type, spec) }
                    var negative = units < 0
                    if case .integer(let n) = first { negative = n < 0 }
                    units += negative ? -Int128(frac) : Int128(frac)
                } else if cells.count > 2 {
                    throw badMake(type, spec)
                }
                return .money(MoneyObject(units: units, currency: currency))
            default: return try to(type, spec)
            }
        case .object:
            switch spec {
            case .block(let b): return .object(try makeObject(spec: SeriesOps.copySeries(b), proto: nil))
            case .object(let c): return .object(try makeObject(spec: nil, proto: c))
            default: return try to(.object, spec)
            }
        case .block, .paren, .hash, .path, .setPath, .getPath, .litPath:
            switch spec {
            case .integer, .float: return Value.list(type, Series(BlockBuffer()))
            default: return try to(type, spec)
            }
        case .string, .file, .url, .tag, .email, .ref:
            switch spec {
            case .integer, .float: return Value.text(type, Str(StringBuffer()))
            default: return try to(type, spec)
            }
        case .binary:
            switch spec {
            case .integer, .float: return .binary(Bin(BinaryBuffer()))
            default: return try to(type, spec)
            }
        case .vector:
            return try makeVector(spec)
        case .map:
            switch spec {
            case .integer, .float: return .map(MapObject())
            default: return try to(.map, spec)
            }
        case .logic:
            switch spec {
            case .integer(let i): return .logic(i != 0)
            case .float(let f): return .logic(f != 0)
            default: return .logic(spec.isTruthy)
            }
        case .function:
            guard case .block(let b) = spec, b.length == 2, case .block(let fspec) = b.buf.cells[b.head],
                case .block(let body) = b.buf.cells[b.head + 1]
            else { throw badMake(type, spec) }
            return try makeFunction(spec: fspec, body: body)
        case .op:
            switch spec {
            case .function(let f):
                guard f.call.args.count == 2, f.call.args[0].mode == .eval else { throw error("script", "bad-op-spec") }
                return .op(OpObject(name: Interpreter.anonSym, target: spec))
            case .native(let n):
                guard n.call.args.count == 2 else { throw error("script", "bad-op-spec") }
                return .op(OpObject(name: n.name, target: spec))
            default: throw badMake(type, spec)
            }
        case .bitset:
            return .bitset(try BitsetOps.make(self, spec))
        case .char, .integer, .float, .percent:
            if case .logic(let l) = spec, type == .integer { return .integer(l ? 1 : 0) }
            return try to(type, spec)
        case .none:
            return .none
        case .unset:
            return .unset
        case .native, .action, .routine:
            throw badMake(type, spec)
        case .image:
            // make image! 40x40  |  [40x40 255.0.0]  |  [40x40 #{rgb...}]  |  [40x40 #{rgb...} #{alpha...}]
            var size: Value = spec
            var fill: Value = .none
            var alpha: Value = .none
            if case .block(let b) = spec {
                func item(_ i: Int) throws(Signal) -> Value {
                    guard b.head + i < b.buf.cells.count else { return .none }
                    let c = b.buf.cells[b.head + i]
                    if case .word(let w) = c { return try get(w) }
                    return c
                }
                if b.length == 0 { throw error("script", "invalid-arg", spec) }
                size = try item(0)
                fill = try item(1)
                alpha = try item(2)
                guard case .pair = size else { throw error("script", "invalid-arg", size) }
                switch fill {
                case .none, .tuple, .binary: break
                default: throw error("script", "invalid-arg", fill)
                }
                switch alpha {
                case .none, .binary: break
                default: throw error("script", "invalid-arg", alpha)
                }
            }
            if case .image(let src, let h) = spec { return .image(try ImageOps.copy(self, src, head: h, part: nil), 0) }
            guard case .pair(let pw, let ph) = size else {
                if let hook = toHook, let v = try hook(self, type, spec) { return v }
                throw badMake(type, spec)
            }
            if Int(Swift.max(0, pw)) * Int(Swift.max(0, ph)) > ImageObject.maxPixels { throw error("internal", "no-memory") }
            let img = ImageObject(width: Int(Swift.max(0, pw)), height: Int(Swift.max(0, ph)))
            switch fill {
            case .tuple, .binary: try ImageOps.setData(self, img, "rgb", fill)
            default: break
            }
            if case .tuple(let t) = fill, t.count > 3 { try ImageOps.setData(self, img, "alpha", .integer(Int32(t[3]))) }
            if case .binary = alpha { try ImageOps.setData(self, img, "alpha", alpha) }
            img.version = 0
            return .image(img, 0)
        case .event:
            // make event! [type: 'click face: f offset: 10x10 key: #"a" flags: [shift]]
            guard case .block(let b) = spec else { throw badMake(type, spec) }
            let e = EventObject(type: Symbols.intern("none"))
            var pc = b.head
            while pc < b.buf.cells.count {
                guard case .setWord(let w) = b.buf.cells[pc] else { throw badMake(type, spec) }
                pc += 1
                guard pc < b.buf.cells.count else { throw badMake(type, spec) }
                let v = try evalExpr(b.buf, &pc)
                _ = try pathSet(.event(e), .word(Word(w.sym)), v, path: Series(BlockBuffer()))
            }
            return .event(e)
        default:
            if let hook = makeHook, let v = try hook(self, type, spec) { return v }
            return try to(type, spec)
        }
    }
}

extension Value {
    /// `to` on a value already of the requested type returns a copy of a series, keeping nested
    /// series shared.
    fileprivate func shallowCopy(of original: Value) -> Value {
        if let s = original.anyBlock {
            return Value.list(original.type, Series(SeriesOps.copy(s.buf, from: s.head, deep: false)))
        }
        return self
    }
}

extension SeriesOps {
    static func copySeries(_ s: Series) -> Series { Series(copy(s.buf, from: s.head, deep: false)) }
}
