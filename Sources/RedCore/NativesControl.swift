/// Control flow, evaluation, function makers and word access.
extension Interpreter {
    @inline(__always) func on(_ b: Int, _ i: Int) -> Bool {
        if case .logic(true) = stack[b + i] { return true }
        return false
    }

    /// Runs a loop body once. Returns false when the body broke out of the loop.
    @inline(__always)
    func loopPass(_ body: Series, _ result: inout Value) throws(Signal) -> Bool {
        budget -= 1
        if budget <= 0 || Interpreter.haltRequested { throw .halt }
        loopDepth += 1
        defer { loopDepth -= 1 }
        continued = false
        do {
            result = try evalBlock(body.buf, body.index)
            return true
        } catch {
            switch error {
            case .breakLoop:
                result = returnValue
                returnValue = .unset
                return false
            case .continueLoop:
                continued = true
                return true
            default:
                throw error
            }
        }
    }

    func reduceBlock(_ s: Series) throws(Signal) -> BlockBuffer {
        let out = BlockBuffer()
        let buf = s.buf
        var pc = s.index
        let savedMode = compiledMode
        compiledMode = buf.compiled
        defer { compiledMode = savedMode }
        while pc < buf.cells.count {
            nearBuf = buf
            nearPos = pc
            out.cells.append(try evalExpr(buf, &pc))
        }
        return out
    }

    /// The text `print` shows for a value: blocks are reduced and their parts joined with spaces.
    func printForm(_ v: Value) throws(Signal) -> String {
        if case .block(let s) = v { return Molder.form(.block(Series(try reduceBlock(s)))) }
        return Molder.form(v)
    }

    func composeBlock(_ s: Series, deep: Bool, only: Bool, type: TypeID) throws(Signal) -> BlockBuffer {
        let out = BlockBuffer()
        let cells = s.buf.cells
        var i = s.head
        while i < cells.count {
            let cell = cells[i]
            let nl = s.buf.newLine(at: i)
            switch cell {
            case .paren(let p):
                let v = try evalBlock(p.buf, p.index)
                if case .unset = v {
                    break
                } else if !only, case .block(let b) = v {
                    out.cells.append(contentsOf: b.buf.cells[b.head...])
                } else {
                    out.cells.append(v)
                    if nl { out.setNewLine(at: out.cells.count - 1, true) }
                }
            case .block(let b) where deep:
                out.cells.append(.block(Series(try composeBlock(b, deep: true, only: only, type: .block))))
                if nl { out.setNewLine(at: out.cells.count - 1, true) }
            default:
                out.cells.append(cell)
                if nl { out.setNewLine(at: out.cells.count - 1, true) }
            }
            i += 1
        }
        return out
    }

    /// Converts a stray signal that reached the top level into the matching error.
    public func strayError(_ s: Signal) -> Signal {
        switch s {
        case .breakLoop: return error("throw", "break")
        case .continueLoop: return error("throw", "continue")
        case .returnFn, .exitFn: return error("throw", "return")
        case .thrown: return error("throw", "throw", thrownValue)
        default: return s
        }
    }

    func setWords(_ target: Value, _ value: Value, any: Bool, only: Bool, some: Bool) throws(Signal) {
        switch target {
        case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w):
            if case .unset = value, !any { throw error("script", "need-value", target) }
            try set(w, value)
        case .path(let p), .setPath(let p), .litPath(let p), .getPath(let p):
            try setPath(p, value)
        case .block(let words):
            // everything is checked before anything is assigned
            var source = value
            if !only, case .map(let m) = value {
                let flat = BlockBuffer()
                for i in 0..<m.keys.count {
                    flat.cells.append(m.keys[i])
                    flat.cells.append(m.values[i])
                }
                source = .block(Series(flat))
            }
            let cells = words.buf.cells
            var plan: [(Value, Value)] = []
            var k = 0
            var i = words.head
            while i < cells.count {
                var v = source
                if !only, case .block(let vs) = source {
                    let idx = vs.head + k
                    v = idx < vs.buf.cells.count ? vs.buf.cells[idx] : .none
                }
                guard cells[i].anyWord != nil || cells[i].anyPath != nil else { throw error("script", "invalid-arg", cells[i]) }
                if case .unset = v, !any { throw error("script", "need-value", cells[i]) }
                if !(some && v.isNone) { plan.append((cells[i], v)) }
                k += 1
                i += 1
            }
            for (cell, v) in plan {
                if let w = cell.anyWord {
                    try set(w, v)
                } else if let p = cell.anyPath {
                    try setPath(p, v)
                }
            }
        case .object(let c):
            var plan: [(Int, Value)] = []
            for i in 0..<c.count {
                var v = value
                switch value {
                case .block(let vs) where !only:
                    let idx = vs.head + i
                    v = idx < vs.buf.cells.count ? vs.buf.cells[idx] : .none
                    if idx >= vs.buf.cells.count && some { continue }
                case .object(let src) where !only:
                    let k = src.find(c.syms[i])
                    if k < 0 { continue }
                    v = src.values[Int(k)]
                default: break
                }
                if some && v.isNone { continue }
                if case .unset = v, !any { throw error("script", "need-value", .word(Word(c.syms[i]))) }
                plan.append((i, v))
            }
            for (i, v) in plan {
                try setObjectField(c, i, v, word: Word(c.syms[i], ctx: c, index: Int32(i)))
            }
        default:
            throw error("script", "invalid-arg", target)
        }
    }
}

extension Natives {
    static func registerControl(_ I: Interpreter) {
        I.def("if", "cond then-blk") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard I.stack[b].isTruthy, case .block(let s) = I.stack[b + 1] else { return .none }
            return try I.evalBlock(s.buf, s.index)
        }
        I.def("unless", "cond then-blk") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard !I.stack[b].isTruthy, case .block(let s) = I.stack[b + 1] else { return .none }
            return try I.evalBlock(s.buf, s.index)
        }
        I.def("either", "cond true-blk false-blk") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let s) = I.stack[b].isTruthy ? I.stack[b + 1] : I.stack[b + 2] else { return .none }
            return try I.evalBlock(s.buf, s.index)
        }
        I.def("any", "conds") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let s) = I.stack[b] else { return .none }
            var pc = s.index
            let savedMode = I.compiledMode
            I.compiledMode = s.buf.compiled
            defer { I.compiledMode = savedMode }
            while pc < s.buf.cells.count {
                let v = try I.evalExpr(s.buf, &pc)
                if v.isTruthy { return v }
            }
            return .none
        }
        I.def("all", "conds") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let s) = I.stack[b] else { return .none }
            var pc = s.index
            var v = Value.logic(true)
            let savedMode = I.compiledMode
            I.compiledMode = s.buf.compiled
            defer { I.compiledMode = savedMode }
            while pc < s.buf.cells.count {
                v = try I.evalExpr(s.buf, &pc)
                if !v.isTruthy { return .none }
            }
            return v
        }
        I.def("while", "cond body") { (I: Interpreter, b: Int) throws(Signal) -> Value in try I.nativeWhile(b) }
        I.def("until", "body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let body) = I.stack[b] else { return .none }
            var result = Value.unset
            while true {
                if !(try I.loopPass(body, &result)) { return result }
                if I.continued { continue }
                if case .unset = result { throw I.error("script", "no-return") }
                if result.isTruthy { return result }
            }
        }
        I.def("loop", "count body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let body) = I.stack[b + 1] else { return .none }
            var n: Int
            switch I.stack[b] {
            case .integer(let i): n = Int(i)
            case .float(let f): n = safeInt(f)
            default: n = 0
            }
            var result = Value.none
            while n > 0 {
                if !(try I.loopPass(body, &result)) { return result }
                n -= 1
            }
            return result
        }
        I.def("repeat", "word value body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .word(let w) = I.stack[b], case .block(let body) = I.stack[b + 2] else { return .none }
            var n: Int
            switch I.stack[b + 1] {
            case .integer(let i): n = Int(i)
            case .float(let f): n = safeInt(f)
            default: n = 0
            }
            var result = Value.none
            var i = 1
            while i <= n {
                try I.set(w, .int(i))
                if !(try I.loopPass(body, &result)) { return result }
                i += 1
            }
            return result
        }
        I.def("forever", "body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let body) = I.stack[b] else { return .none }
            var result = Value.unset
            while true {
                if !(try I.loopPass(body, &result)) { return result }
            }
        }
        I.def("foreach", "word series body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let body) = I.stack[b + 2] else { return .none }
            var words: [Word] = []
            switch I.stack[b] {
            case .word(let w): words = [w]
            case .block(let ws):
                for c in ws.buf.cells[ws.head...] {
                    guard let w = c.anyWord else { throw I.error("script", "invalid-arg", c) }
                    words.append(w)
                }
            default: throw I.error("script", "invalid-arg", I.stack[b])
            }
            if words.isEmpty { throw I.error("script", "invalid-arg", I.stack[b]) }
            var result = Value.none
            let series = I.stack[b + 1]
            switch series {
            case .block(let s), .paren(let s), .hash(let s), .vector(let s), .path(let s), .setPath(let s), .getPath(let s),
                .litPath(let s):
                var i = s.index
                while i < s.buf.cells.count {
                    for w in words {
                        try I.set(w, i < s.buf.cells.count ? s.buf.cells[i] : .none)
                        i += 1
                    }
                    if !(try I.loopPass(body, &result)) { return result }
                }
            case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
                var i = s.index
                while i < s.buf.s.count {
                    for w in words {
                        try I.set(w, i < s.buf.s.count ? .char(s.buf.s[i]) : .none)
                        i += 1
                    }
                    if !(try I.loopPass(body, &result)) { return result }
                }
            case .binary(let s):
                var i = s.index
                while i < s.buf.bytes.count {
                    for w in words {
                        try I.set(w, i < s.buf.bytes.count ? .int(Int(s.buf.bytes[i])) : .none)
                        i += 1
                    }
                    if !(try I.loopPass(body, &result)) { return result }
                }
            case .map(let m):
                var i = 0
                while i < m.keys.count {
                    var k = m.keys[i]
                    if case .setWord(let kw) = k { k = .word(kw) }
                    try I.set(words[0], k)
                    if words.count > 1 { try I.set(words[1], m.values[i]) }
                    if !(try I.loopPass(body, &result)) { return result }
                    i += 1
                }
            case .image(let img, let h):
                var i = h
                let total = img.width * img.height
                while i < total {
                    for w in words {
                        try I.set(w, i < total ? ImageOps.pixel(img, i) : .none)
                        i += 1
                    }
                    if !(try I.loopPass(body, &result)) { return result }
                }
            case .none:
                break
            default:
                if let hook = I.foreachHook, try hook(I, series, words, body, &result) { return result }
                throw I.error("script", "invalid-arg", series)
            }
            return result
        }
        I.def("forall", "word body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .word(let w) = I.stack[b], case .block(let body) = I.stack[b + 1] else { return .none }
            let start = try I.get(w)
            var result = Value.none
            var broke = false
            if let s = start.anyBlock {
                var i = s.index
                while i < s.buf.cells.count {
                    try I.set(w, Value.list(start.type, Series(s.buf, i)))
                    if !(try I.loopPass(body, &result)) {
                        broke = true
                        break
                    }
                    // the body may have moved the word
                    if let now = try I.get(w).anyBlock { i = now.index }
                    i += 1
                }
            } else if let s = start.anyString {
                var i = s.index
                while i < s.buf.s.count {
                    try I.set(w, Value.text(start.type, Str(s.buf, i)))
                    if !(try I.loopPass(body, &result)) {
                        broke = true
                        break
                    }
                    if let now = try I.get(w).anyString { i = now.index }
                    i += 1
                }
            } else if case .binary(let s) = start {
                var i = s.index
                while i < s.buf.bytes.count {
                    try I.set(w, .binary(Bin(s.buf, i)))
                    if !(try I.loopPass(body, &result)) {
                        broke = true
                        break
                    }
                    if case .binary(let now) = try I.get(w) { i = now.index }
                    i += 1
                }
            } else if case .vector(let s) = start {
                var i = s.index
                while i < s.buf.cells.count {
                    try I.set(w, .vector(Series(s.buf, i)))
                    if !(try I.loopPass(body, &result)) {
                        broke = true
                        break
                    }
                    if case .vector(let now) = try I.get(w) { i = now.index }
                    i += 1
                }
            } else if case .image(let img, let head) = start {
                var i = head
                while i < img.width * img.height {
                    try I.set(w, .image(img, i))
                    if !(try I.loopPass(body, &result)) {
                        broke = true
                        break
                    }
                    if case .image(_, let now) = try I.get(w) { i = now }
                    i += 1
                }
            } else {
                throw I.error("script", "invalid-arg", start)
            }
            if !broke { try I.set(w, start) }
            return result
        }
        I.def("remove-each", "word data body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let body) = I.stack[b + 2] else { return .none }
            var words: [Word] = []
            switch I.stack[b] {
            case .word(let w): words = [w]
            case .block(let ws): words = ws.buf.cells[ws.head...].compactMap { $0.anyWord }
            default: break
            }
            if words.isEmpty { throw I.error("script", "invalid-arg", I.stack[b]) }
            var result = Value.none
            let data = I.stack[b + 1]
            if let s = data.anyBlock {
                var i = s.index
                while i < s.buf.cells.count {
                    for (k, w) in words.enumerated() {
                        try I.set(w, i + k < s.buf.cells.count ? s.buf.cells[i + k] : .none)
                    }
                    let keepGoing = try I.loopPass(body, &result)
                    if result.isTruthy && keepGoing {
                        try SeriesOps.remove(I, s.buf, at: i, count: words.count)
                    } else {
                        i += words.count
                    }
                    if !keepGoing { break }
                }
            } else if let s = data.anyString {
                var i = s.index
                while i < s.buf.s.count {
                    for (k, w) in words.enumerated() {
                        try I.set(w, i + k < s.buf.s.count ? .char(s.buf.s[i + k]) : .none)
                    }
                    let keepGoing = try I.loopPass(body, &result)
                    if result.isTruthy && keepGoing {
                        try SeriesOps.removeText(I, s.buf, at: i, count: words.count)
                    } else {
                        i += words.count
                    }
                    if !keepGoing { break }
                }
            } else if case .binary(let s) = data {
                var i = s.index
                while i < s.buf.bytes.count {
                    for (k, w) in words.enumerated() {
                        try I.set(w, i + k < s.buf.bytes.count ? .integer(Int32(s.buf.bytes[i + k])) : .none)
                    }
                    let keepGoing = try I.loopPass(body, &result)
                    if result.isTruthy && keepGoing {
                        let hi = Swift.min(i + words.count, s.buf.bytes.count)
                        if i < hi { s.buf.bytes.removeSubrange(i..<hi) }
                    } else {
                        i += words.count
                    }
                    if !keepGoing { break }
                }
            } else if case .vector(let s) = data {
                var i = s.index
                while i < s.buf.cells.count {
                    for (k, w) in words.enumerated() {
                        try I.set(w, i + k < s.buf.cells.count ? s.buf.cells[i + k] : .none)
                    }
                    let keepGoing = try I.loopPass(body, &result)
                    if result.isTruthy && keepGoing {
                        try SeriesOps.remove(I, s.buf, at: i, count: words.count)
                    } else {
                        i += words.count
                    }
                    if !keepGoing { break }
                }
            } else if case .map(let m) = data {
                var i = 0
                while i < m.keys.count {
                    var k = m.keys[i]
                    if case .setWord(let kw) = k { k = .word(kw) }
                    try I.set(words[0], k)
                    if words.count > 1 { try I.set(words[1], m.values[i]) }
                    let keepGoing = try I.loopPass(body, &result)
                    if result.isTruthy && keepGoing {
                        m.keys.remove(at: i)
                        m.values.remove(at: i)
                    } else {
                        i += 1
                    }
                    if !keepGoing { break }
                }
            } else {
                throw I.error("script", "invalid-arg", data)
            }
            // as upstream now: the series it worked on
            return data
        }
        I.def("switch", "value cases default case") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let cases) = I.stack[b + 1] else { return .none }
            let value = I.stack[b]
            let cells = cases.buf.cells
            var i = cases.index
            while i < cells.count {
                if case .block = cells[i] {
                    i += 1
                    continue
                }
                if cells[i].type == value.type && Compare.equal(cells[i], value) {
                    var k = i + 1
                    while k < cells.count {
                        if case .block(let body) = cells[k] { return try I.evalBlock(body.buf, body.index) }
                        k += 1
                    }
                    return .none
                }
                i += 1
            }
            if I.on(b, 2), case .block(let d) = I.stack[b + 3] { return try I.evalBlock(d.buf, d.index) }
            return .none
        }
        I.def("case", "cases all") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let cases) = I.stack[b] else { return .none }
            let all = I.on(b, 1)
            let buf = cases.buf
            var pc = cases.index
            var result = Value.none
            let savedMode = I.compiledMode
            I.compiledMode = buf.compiled
            defer { I.compiledMode = savedMode }
            while pc < buf.cells.count {
                let cond = try I.evalExpr(buf, &pc)
                if pc >= buf.cells.count {
                    if cond.isTruthy { throw I.error("script", "invalid-arg", I.stack[b]) }
                    break
                }
                let branch = buf.cells[pc]
                pc += 1
                if cond.isTruthy {
                    if case .block(let body) = branch {
                        result = try I.evalBlock(body.buf, body.index)
                    } else {
                        // a branch that is not a block is evaluated as it stands
                        pc -= 1
                        result = try I.evalExpr(buf, &pc)
                    }
                    if !all { return result }
                } else if all {
                    result = .none
                }
            }
            return result
        }
        I.def("break", "return value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if I.loopDepth == 0 { throw I.error("throw", "break") }
            I.returnValue = I.on(b, 0) ? I.stack[b + 1] : .unset
            throw Signal.breakLoop
        }
        I.def("continue", "") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if I.loopDepth == 0 { throw I.error("throw", "continue") }
            throw Signal.continueLoop
        }
        I.def("exit", "") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if I.fnDepth == 0 { throw I.error("throw", "return") }
            throw Signal.exitFn
        }
        I.def("return", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if I.fnDepth == 0 { throw I.error("throw", "return") }
            I.returnValue = I.stack[b]
            throw Signal.returnFn
        }
        I.def("throw", "value name word") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if I.catchDepth == 0 { throw I.error("throw", "throw", I.stack[b]) }
            I.thrownValue = I.stack[b]
            I.thrownName = I.on(b, 1) ? I.stack[b + 2] : .none
            throw Signal.thrown
        }
        I.def("catch", "block name word") { (I: Interpreter, b: Int) throws(Signal) -> Value in try I.nativeCatch(b) }
        I.def("try", "block all keep") { (I: Interpreter, b: Int) throws(Signal) -> Value in try I.nativeTry(b) }
        I.def("do", "value expand args arg next position trace callback") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            if I.on(b, 6), case .function = I.stack[b + 7] {
                // do/trace: evaluate with the callback told of every step
                let savedTracer = I.tracer, savedOn = I.traceOn, savedTracing = I.tracing, savedDepth = I.traceDepth
                I.tracer = I.stack[b + 7]
                I.traceOn = true
                I.tracing = false
                I.traceDepth = 0
                I.traceThrowReported = false
                I.traceReported = nil
                defer {
                    I.tracer = savedTracer
                    I.traceOn = savedOn
                    I.tracing = savedTracing
                    I.traceDepth = savedDepth
                    I.traceThrowReported = false
                    I.traceReported = nil
                }
                try I.trace(Interpreter.evInit, -1)
                var result = v
                switch v {
                case .block(let s), .paren(let s):
                    let savedForce = I.forceInterpreted
                    I.forceInterpreted = true
                    defer { I.forceInterpreted = savedForce }
                    result = try I.evalBlock(s.buf, s.index)
                case .string(let s):
                    result = try I.evalBlock(try I.load(s.string), 0)
                default: break
                }
                try I.trace(Interpreter.evEnd, -1)
                return result
            }
            switch v {
            case .block(let s), .paren(let s), .hash(let s):
                if I.on(b, 4) {
                    var pc = s.index
                    var result = Value.unset
                    if pc < s.buf.cells.count { result = try I.evalExpr(s.buf, &pc) }
                    var rest = Value.list(v.type, Series(s.buf, pc))
                    if case .hash = v { rest = .hash(Series(s.buf, pc)) }
                    if let w = I.stack[b + 5].anyWord { try I.set(w, rest) }
                    return result
                }
                let savedForce = I.forceInterpreted
                I.forceInterpreted = true
                defer { I.forceInterpreted = savedForce }
                return try I.evalBlock(s.buf, s.index)
            case .string(let s):
                let buf = try I.load(s.string)
                return try I.evalBlock(buf, 0)
            case .path(let p), .getPath(let p):
                var pc = 0
                return try I.evalPath(p, BlockBuffer(), &pc, getOnly: false)
            case .error:
                I.errorValue = v
                throw Signal.error
            case .file, .url:
                if case .function = I.globalValue("do-file") {
                    return try I.apply(I.globalValue("do-file"), [v, .none], name: Symbols.intern("do-file"))
                }
                return try I.doFile(v)
            default:
                return v
            }
        }
        I.def("reduce", "value into out") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let s) = I.stack[b] else {
                // a single value: itself, or inserted into the /into target
                if I.on(b, 1), let target = I.stack[b + 2].anyBlock {
                    try SeriesOps.insert(I, target.buf, at: target.head, [I.stack[b]])
                    return Value.list(I.stack[b + 2].type, Series(target.buf, target.head + 1))
                }
                return I.stack[b]
            }
            let out = try I.reduceBlock(s)
            if I.on(b, 1), let target = I.stack[b + 2].anyBlock {
                try SeriesOps.insert(I, target.buf, at: target.head, out.cells)
                return Value.list(I.stack[b + 2].type, Series(target.buf, target.head + out.cells.count))
            }
            return .block(Series(out))
        }
        I.def("compose", "value deep only into out") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let s) = I.stack[b] else { return I.stack[b] }
            let out = try I.composeBlock(s, deep: I.on(b, 1), only: I.on(b, 2), type: .block)
            if I.on(b, 3), let target = I.stack[b + 4].anyBlock {
                try SeriesOps.insert(I, target.buf, at: target.head, out.cells)
                return Value.list(I.stack[b + 4].type, Series(target.buf, target.head + out.cells.count))
            }
            return .block(Series(out))
        }
        I.def("func", "spec body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let spec) = I.stack[b], case .block(let body) = I.stack[b + 1] else { return .none }
            return try I.makeFunction(spec: spec, body: body)
        }
        I.def("function", "spec body extern") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let spec) = I.stack[b], case .block(let body) = I.stack[b + 1] else { return .none }
            return try I.makeAutoLocalFunction(spec: spec, body: body)
        }
        I.def("does", "body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let body) = I.stack[b] else { return .none }
            return try I.makeFunction(spec: Series(BlockBuffer()), body: body)
        }
        I.def("has", "vars body") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let vars) = I.stack[b], case .block(let body) = I.stack[b + 1] else { return .none }
            var spec = ContiguousArray<Value>([.refinement(Word(Interpreter.localSym))])
            spec.append(contentsOf: vars.buf.cells[vars.head...])
            return try I.makeFunction(spec: Series(BlockBuffer(spec)), body: body)
        }
        I.def("get", "word any case") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            switch v {
            case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w), .refinement(let w):
                let val = try I.get(w)
                if case .unset = val, !I.on(b, 1) { throw I.error("script", "no-value", .word(w)) }
                return val
            case .path(let p), .getPath(let p), .litPath(let p), .setPath(let p):
                var pc = 0
                return try I.evalPath(p, BlockBuffer(), &pc, getOnly: true)
            case .object(let c):
                return .block(Series(BlockBuffer(c.values)))
            default:
                return v
            }
        }
        I.def("set", "word value any case only some") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            try I.setWords(I.stack[b], I.stack[b + 1], any: I.on(b, 2), only: I.on(b, 4), some: I.on(b, 5))
            return I.stack[b + 1]
        }
        I.def("print", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            I.output(try I.printForm(I.stack[b]) + "\n")
            return .unset
        }
        I.def("prin", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            I.output(try I.printForm(I.stack[b]))
            return .unset
        }
        I.def("not", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in .logic(!I.stack[b].isTruthy) }
        I.def("type?", "value word") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let t = I.stack[b].type
            return I.on(b, 1) ? .word(I.globalWord(t.name)) : .datatype(t)
        }
        I.def("equal?", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in .logic(Compare.equal(I.stack[b], I.stack[b + 1])) }
        I.def("not-equal?", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in .logic(!Compare.equal(I.stack[b], I.stack[b + 1])) }
        I.def("strict-equal?", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in .logic(Compare.strictEqual(I.stack[b], I.stack[b + 1])) }
        I.def("same?", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in .logic(Compare.same(I.stack[b], I.stack[b + 1])) }
        func ordering(_ name: String, _ test: @escaping (Int) -> Bool) {
            I.def(name, "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in
                guard let c = Compare.order(I.stack[b], I.stack[b + 1]) else {
                    if case .float(let f) = I.stack[b], f.isNaN { return .logic(false) }
                    if case .float(let f) = I.stack[b + 1], f.isNaN { return .logic(false) }
                    throw I.error("script", "invalid-compare", I.stack[b], I.stack[b + 1])
                }
                return .logic(test(c))
            }
        }
        ordering("lesser?") { $0 < 0 }
        ordering("greater?") { $0 > 0 }
        ordering("lesser-or-equal?") { $0 <= 0 }
        ordering("greater-or-equal?") { $0 >= 0 }
        I.def("max", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Natives.minMax(I, I.stack[b], I.stack[b + 1], max: true) }
        I.def("min", "value1 value2") { (I: Interpreter, b: Int) throws(Signal) -> Value in try Natives.minMax(I, I.stack[b], I.stack[b + 1], max: false) }
        I.def("value?", "value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if let w = I.stack[b].anyWord {
                guard let c = w.ctx else { return .logic(false) }
                if c.kind == .function { return .logic(c.frameBase >= 0) }
                if w.index < 0 { return .logic(true) }
                return .logic(!c.values[Int(w.index)].isUnset)
            }
            return .logic(true)
        }
        I.def("unset", "word") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            switch I.stack[b] {
            case .word(let w), .litWord(let w), .setWord(let w), .getWord(let w):
                try I.setUnset(w)
            case .block(let ws):
                for c in ws.buf.cells[ws.head...] {
                    if let w = c.anyWord { try I.setUnset(w) }
                }
            default: break
            }
            return .unset
        }
        I.def("bind", "word context copy") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let target: Context?
            switch I.stack[b + 1] {
            case .object(let c), .error(let c): target = c
            case .function(let f): target = f.ctx
            case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w): target = w.ctx
            default: target = nil
            }
            guard let ctx = target else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
            let v = I.stack[b]
            if let w = v.anyWord {
                return Value.wordLike(v.type, I.bindWord(w, to: ctx))
            }
            if let s = v.anyBlock {
                if I.on(b, 2) {
                    let copy = SeriesOps.copy(s.buf, from: s.head, deep: true)
                    I.bind(copy, to: ctx)
                    return Value.list(v.type, Series(copy))
                }
                I.bind(s.buf, to: ctx)
            }
            return v
        }
        I.def("in", "object word") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let ctx: Context
            switch I.stack[b] {
            case .object(let c), .error(let c): ctx = c
            case .function(let f): ctx = f.ctx
            default: return .none
            }
            let v = I.stack[b + 1]
            if let w = v.anyWord {
                let i = ctx.find(w.sym)
                if i < 0 { return .none }
                return Value.wordLike(v.type, Word(w.sym, ctx: ctx, index: i))
            }
            if let s = v.anyBlock {
                I.bind(s.buf, to: ctx)
                return v
            }
            return .none
        }
        I.def("context?", "word") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let w = I.stack[b].anyWord, let c = w.ctx else { return .none }
            switch c.kind {
            case .object: return .object(c)
            case .global: return I.systemWordsObject()
            case .function: return I.functionOwning(c) ?? .none
            }
        }
        I.def("apply", "func args all safer") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let args) = I.stack[b + 1] else { return .none }
            var fn = I.stack[b]
            var path: BlockBuffer?
            var pathIndex = 0
            var name = Interpreter.anonSym
            if let w = fn.anyWord {
                name = w.sym
                fn = try I.get(w)
            } else if let p = fn.anyPath, case .word(let w)? = p.buf.cells.first {
                name = w.sym
                fn = try I.get(w)
                var i = p.head + 1
                // walk object fields until a function is reached; the rest are refinements
                while i < p.buf.cells.count {
                    switch fn {
                    case .function, .native: break
                    default:
                        fn = try I.pathGet(fn, try I.selector(p.buf.cells[i]), path: p)
                        i += 1
                        continue
                    }
                    break
                }
                path = p.buf
                pathIndex = i
            }
            if case .op(let o) = fn { fn = o.target }
            return try I.applyDialect(
                fn, name: name, args, path: path, pathIndex: pathIndex, all: I.on(b, 2), safer: I.on(b, 3))
        }
    }

    static func minMax(_ I: Interpreter, _ a: Value, _ b: Value, max: Bool) throws(Signal) -> Value {
        // a NaN on either side is the answer
        if case .float(let f) = a, f.isNaN, Numeric.double(b) != nil { return a }
        if case .float(let f) = b, f.isNaN, Numeric.double(a) != nil { return b }
        @inline(__always) func pick(_ x: Float, _ y: Float) -> Float {
            if x.isNaN || y.isNaN { return .nan }
            return max ? Swift.max(x, y) : Swift.min(x, y)
        }
        switch (a, b) {
        case (.point2D(let x1, let y1), .point2D(let x2, let y2)) where x1.isNaN || y1.isNaN || x2.isNaN || y2.isNaN:
            return .point2D(pick(x1, x2), pick(y1, y2))
        case (.pair(let x1, let y1), .pair(let x2, let y2)):
            return max ? .pair(Swift.max(x1, x2), Swift.max(y1, y2)) : .pair(Swift.min(x1, x2), Swift.min(y1, y2))
        case (.point2D(let x1, let y1), .point2D(let x2, let y2)):
            return max ? .point2D(Swift.max(x1, x2), Swift.max(y1, y2)) : .point2D(Swift.min(x1, x2), Swift.min(y1, y2))
        case (.pair(let x1, let y1), .point2D(let x2, let y2)), (.point2D(let x2, let y2), .pair(let x1, let y1)):
            let fx = Float(x1)
            let fy = Float(y1)
            return max ? .point2D(Swift.max(fx, x2), Swift.max(fy, y2)) : .point2D(Swift.min(fx, x2), Swift.min(fy, y2))
        case (.point3D(let x1, let y1, let z1), .point3D(let x2, let y2, let z2)):
            return max
                ? .point3D(Swift.max(x1, x2), Swift.max(y1, y2), Swift.max(z1, z2))
                : .point3D(Swift.min(x1, x2), Swift.min(y1, y2), Swift.min(z1, z2))
        default:
            guard let c = Compare.order(a, b) else { throw I.error("script", "invalid-compare", a, b) }
            if max { return c >= 0 ? a : b }
            return c <= 0 ? a : b
        }
    }
}

extension Interpreter {
    // These three contain do/catch, which only keeps the typed error inside a function.
    func nativeWhile(_ b: Int) throws(Signal) -> Value {
        guard case .block(let cond) = stack[b], case .block(let body) = stack[b + 1] else { return .none }
        var result = Value.unset
        while true {
            let c: Value
            do {
                c = try evalBlock(cond.buf, cond.index)
            } catch {
                if error == .breakLoop || error == .continueLoop { throw self.error("throw", "while-cond") }
                throw error
            }
            if !c.isTruthy { break }
            if !(try loopPass(body, &result)) { return result }
        }
        return .unset
    }

    func nativeCatch(_ b: Int) throws(Signal) -> Value {
        guard case .block(let s) = stack[b] else { return .none }
        let named = on(b, 1)
        let names = stack[b + 2]
        catchDepth += 1
        defer { catchDepth -= 1 }
        do {
            return try evalBlock(s.buf, s.index)
        } catch {
            guard error == .thrown else { throw error }
            if named {
                var match = false
                if let tn = thrownName.anyWord {
                    if let w = names.anyWord {
                        match = Symbols.same(w.sym, tn.sym)
                    } else if case .block(let list) = names {
                        for cell in list.buf.cells[list.head...] {
                            if let w = cell.anyWord, Symbols.same(w.sym, tn.sym) { match = true }
                        }
                    }
                }
                if !match { throw error }
            }
            let v = thrownValue
            thrownValue = .unset
            thrownName = .none
            return v
        }
    }

    func nativeTry(_ b: Int) throws(Signal) -> Value {
        guard case .block(let s) = stack[b] else { return .none }
        let all = on(b, 1)
        do {
            return try evalBlock(s.buf, s.index)
        } catch {
            switch error {
            case .error:
                let e = errorValue
                errorValue = .none
                return e
            case .halt, .quit:
                throw error
            default:
                if !all { throw error }
                _ = strayError(error)
                let e = errorValue
                errorValue = .none
                return e
            }
        }
    }

    func setUnset(_ w: Word) throws(Signal) {
        guard let c = w.ctx else { return }
        if c.kind == .function {
            if c.frameBase >= 0 { stack[c.frameBase + Int(w.index)] = .unset }
        } else if w.index >= 0 {
            c.values[Int(w.index)] = .unset
        }
    }

    /// `system/words`: the global context seen as an object.
    func systemWordsObject() -> Value { .object(global) }

    func functionOwning(_ ctx: Context) -> Value? { nil }

    /// Fallback `do %file` used before the Red-level `do-file` is available.
    func doFile(_ file: Value) throws(Signal) -> Value {
        guard let path = file.anyString?.string else { return .none }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw error("access", "cannot-open", file)
        }
        var text = String(decoding: data, as: UTF8.self)
        if let r = text.range(of: "Red [") ?? text.range(of: "Red[") {
            text = String(text[r.lowerBound...])
        } else {
            throw error("syntax", "no-header", file)
        }
        let buf = try load(text)
        return try evalBlock(buf, 2)
    }
}

import Foundation
