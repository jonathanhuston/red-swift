import Foundation

/// The evaluator: a tree walker over loaded blocks, following runtime/interpreter.reds.
public final class Interpreter {
    public let global = Context(kind: .global, capacity: 4096)

    /// Value stack holding the frames of running functions and natives.
    public var stack = ContiguousArray<Value>(repeating: .none, count: 4096)
    public var sp = 0

    // Payloads of the signal being thrown.
    public var returnValue: Value = .unset
    public var thrownValue: Value = .unset
    public var thrownName: Value = .none
    public var errorValue: Value = .none
    public var quitStatus: Int32 = 0

    /// Names of the calls in progress (for `Where:` and `Stack:`).
    var callNames = ContiguousArray<Sym>()
    /// Position of the expression being evaluated (for `Near:`).
    var nearBuf: BlockBuffer?
    var nearPos = 0

    /// True while evaluating a block of vendored, upstream-compiled code.
    var compiledMode = false
    /// True while `do` is evaluating a block: such code is interpreted even when it comes from a
    /// compiled body (as in upstream, where a block handed to `do` or to a function is data).
    var forceInterpreted = false
    public var depth = 0
    /// How many loops, function bodies and `catch` blocks are running: `break`, `return` and
    /// `throw` outside of one raise an error on the spot, as upstream does.
    var loopDepth = 0
    var fnDepth = 0
    var catchDepth = 0
    /// Set by a loop pass that ended with `continue`.
    var continued = false
    public var maxDepth = 3000
    /// Counts down on every call and loop pass; reaching zero raises `halt` (test watchdog).
    public var budget = Int.max

    /// Where `print` and friends send text.
    public var output: (String) -> Void = { s in
        FileHandle.standardOutput.write(Data(s.utf8))
    }

    public var catalog = ErrorCatalog()
    public var bootProblems: [String] = []
    /// Arguments passed to the script (`system/options/args`).
    public var scriptArgs: [String] = []

    // Extension points for datatypes that live outside RedCore (events, faces, images).
    public var pathGetHook: ((Interpreter, Value, Value) throws(Signal) -> Value?)?
    public var pathSetHook: ((Interpreter, Value, Value, Value) throws(Signal) -> Bool)?
    public var mathHook: ((Interpreter, MathOp, Value, Value) throws(Signal) -> Value?)?
    public var foreachHook: ((Interpreter, Value, [Word], Series, inout Value) throws(Signal) -> Bool)?
    public var toHook: ((Interpreter, TypeID, Value) throws(Signal) -> Value?)?
    public var makeHook: ((Interpreter, TypeID, Value) throws(Signal) -> Value?)?
    public var reflectHook: ((Interpreter, Value, String) throws(Signal) -> Value?)?
    public var waitHook: ((Interpreter, Double) throws(Signal) -> Void)?
    public var readHook: ((Interpreter, Int) throws(Signal) -> Value)?
    public var writeHook: ((Interpreter, Int) throws(Signal) -> Value)?
    var rng = RandomSource()
    /// Supplies console lines for `ask`/`input` (the REPL installs one that uses its line editor).
    public var readLineHook: (() -> String?)?
    /// Set from a signal handler when Ctrl-C is pressed; checked wherever the step budget is.
    public nonisolated(unsafe) static var haltRequested = false

    /// Swift implementations of upstream routines, by lower-case name; a `name: routine [...]`
    /// definition in a vendored file becomes a native using its own spec and one of these.
    public var routines: [String: NativeFn] = [:]
    /// Holds the natives that stand in for upstream routines.
    let routineHolder = Context(kind: .object)
    /// Installed by RedView: loads the View module into an interpreter for a given GUI engine.
    public static var viewBooter: ((Interpreter, String) -> Void)?
    public var viewBooted = false
    /// Extra natives other modules add to every interpreter at the end of boot.
    public static var bootHooks: [(Interpreter) -> Void] = []

    /// Build configuration seen by preprocessor directives.
    var configCtx: Context?
    public var guiEngine = "native" {
        didSet { configCtx = nil }
    }
    /// True while directives are being resolved in a vendored boot file (as opposed to a user script).
    var expandingVendor = false
    /// Set while loading a vendored file whose own rules mention directives as data.
    var lenientDirectives = false
    /// The conformance runner supplies quick-test natively, so it leaves `#include` alone.
    var skipUserIncludes = false
    /// Path of the user script being run, for resolving its `#include`s.
    public var scriptFile: String?
    /// Included files that are deliberately left out (by file name).
    public var skippedIncludes: Set<String> = []

    public init() {}

    // MARK: Words

    @inline(__always)
    public func get(_ w: Word) throws(Signal) -> Value {
        guard let c = w.ctx else { throw error("script", "not-defined", .word(w)) }
        if c.kind == .function {
            let b = c.frameBase
            if b < 0 { throw error("script", "not-in-context", .word(w)) }
            return stack[b + Int(w.index)]
        }
        if w.index < 0 { return .object(c) }  // self
        return c.values[Int(w.index)]
    }

    @inline(__always)
    public func set(_ w: Word, _ v: Value) throws(Signal) {
        guard let c = w.ctx else { throw error("script", "not-defined", .word(w)) }
        if c.kind == .function {
            let b = c.frameBase
            if b < 0 { throw error("script", "not-defined", .word(w)) }
            stack[b + Int(w.index)] = v
            return
        }
        if w.index < 0 { throw error("script", "invalid-arg", .word(w)) }
        if c.onChange >= 0 {
            try setObjectField(c, Int(w.index), v, word: w)
        } else {
            c.values[Int(w.index)] = v
        }
    }

    /// Looks a word up in the global context by name (for boot code and natives).
    public func globalValue(_ name: String) -> Value {
        let i = global.find(Symbols.intern(name))
        return i < 0 ? .unset : global.values[Int(i)]
    }

    public func setGlobal(_ name: String, _ v: Value) {
        let i = global.add(Symbols.intern(name))
        global.values[Int(i)] = v
    }

    public func globalWord(_ name: String) -> Word {
        let sym = Symbols.intern(name)
        return Word(sym, ctx: global, index: global.add(sym))
    }

    // MARK: Binding and loading

    static let selfSym = Symbols.intern("self")

    /// Binds every word in the block (and nested blocks) that the context knows. For the global
    /// context, unknown words are added.
    public func bind(_ buf: BlockBuffer, to ctx: Context) {
        var i = 0
        let n = buf.cells.count
        while i < n {
            switch buf.cells[i] {
            case .word(let w): if let b = rebound(w, ctx) { buf.cells[i] = .word(b) }
            case .setWord(let w): if let b = rebound(w, ctx) { buf.cells[i] = .setWord(b) }
            case .getWord(let w): if let b = rebound(w, ctx) { buf.cells[i] = .getWord(b) }
            case .litWord(let w): if let b = rebound(w, ctx) { buf.cells[i] = .litWord(b) }
            case .block(let s), .paren(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s), .hash(let s):
                bind(s.buf, to: ctx)
            case .map(let m):
                // loaded code binds everything it contains, map literals included
                if ctx.kind == .global { bindMap(m, to: ctx) }
            default: break
            }
            i += 1
        }
    }

    private func bindMap(_ m: MapObject, to ctx: Context) {
        for i in m.values.indices {
            let v = m.values[i]
            if let s = v.anyBlock {
                bind(s.buf, to: ctx)
            } else if case .map(let inner) = v {
                bindMap(inner, to: ctx)
            } else if let w = v.anyWord, w.ctx == nil, !(v.type == .refinement || v.type == .issue) {
                m.values[i] = Value.wordLike(v.type, rebound(w, ctx) ?? w)
            }
        }
    }

    @inline(__always)
    private func rebound(_ w: Word, _ ctx: Context) -> Word? {
        if ctx.kind == .global { return Word(w.sym, ctx: ctx, index: ctx.add(w.sym)) }
        let i = ctx.find(w.sym)
        if i >= 0 { return Word(w.sym, ctx: ctx, index: i) }
        if ctx.kind == .object && Symbols.canon(w.sym) == Interpreter.selfSym { return Word(w.sym, ctx: ctx, index: -1) }
        return nil
    }

    public func bindWord(_ w: Word, to ctx: Context) -> Word { rebound(w, ctx) ?? w }

    /// Lexes source text and binds it to the global context.
    public func load(_ text: String) throws(Signal) -> BlockBuffer {
        do {
            let buf = try Lexer(text).scanAll()
            bind(buf, to: global)
            return buf
        } catch {
            throw syntaxError(error)
        }
    }

    public func syntaxError(_ e: LexError) -> Signal {
        error(
            "syntax", e.kind == .missing ? "missing" : "invalid",
            .str("(line \(e.line))"), e.kind == .missing ? .str(e.what) : .datatypeOrWord(e.what), .str(e.near))
    }

    /// Runs source text: the entry point for scripts and the REPL.
    @discardableResult
    public func run(_ text: String) throws(Signal) -> Value {
        let buf = try load(text)
        return try evalBlock(buf, 0)
    }

    // MARK: Evaluation

    @discardableResult
    public func evalBlock(_ buf: BlockBuffer, _ from: Int = 0) throws(Signal) -> Value {
        var pc = from
        var result = Value.unset
        let savedBuf = nearBuf
        let savedPos = nearPos
        let savedMode = compiledMode
        compiledMode = buf.compiled && !forceInterpreted
        defer { compiledMode = savedMode }
        while pc < buf.cells.count {
            nearBuf = buf
            nearPos = pc
            result = try evalExpr(buf, &pc)
        }
        nearBuf = savedBuf
        nearPos = savedPos
        return result
    }

    @inline(__always)
    public func eval(_ s: Series) throws(Signal) -> Value { try evalBlock(s.buf, s.index) }

    /// One full expression: a primary value followed by any chain of infix operators.
    public func evalExpr(_ buf: BlockBuffer, _ pc: inout Int) throws(Signal) -> Value {
        var left = try evalPrimary(buf, &pc)
        while pc < buf.cells.count, case .word(let w) = buf.cells[pc], let op = opValue(w) {
            pc += 1
            if pc >= buf.cells.count { throw error("script", "no-op-arg", .word(w)) }
            let right = try opRightOperand(op, buf, &pc)
            left = try callOp(op, left, right)
        }
        return left
    }

    /// The value of a word if it is an operator, without raising on unset or unbound words.
    @inline(__always)
    private func opValue(_ w: Word) -> OpObject? {
        guard let c = w.ctx else { return nil }
        let v: Value
        if c.kind == .function {
            let b = c.frameBase
            if b < 0 { return nil }
            v = stack[b + Int(w.index)]
        } else {
            if w.index < 0 { return nil }
            v = c.values[Int(w.index)]
        }
        if case .op(let o) = v { return o }
        return nil
    }

    /// The right operand of an operator: one primary value, not absorbing further operators
    /// (unless it is a function call, whose own arguments do).
    private func opRightOperand(_ op: OpObject, _ buf: BlockBuffer, _ pc: inout Int) throws(Signal) -> Value {
        let spec = callSpec(of: op.target)
        if let spec, spec.args.count > 1, spec.args[1].mode != .eval {
            return try fetchArg(spec.args[1], buf, &pc, name: op.name)
        }
        return try evalPrimary(buf, &pc)
    }

    private func evalPrimary(_ buf: BlockBuffer, _ pc: inout Int) throws(Signal) -> Value {
        let v = buf.cells[pc]
        pc += 1
        switch v {
        case .word(let w):
            let val = try get(w)
            switch val {
            case .function, .native:
                if compiledMode, let c = w.ctx, c.kind == .function { return val }
                return try invoke(val, name: w.sym, buf, &pc, path: nil, pathIndex: 0)
            case .unset:
                throw error("script", "no-value", .word(w))
            case .op:
                throw error("script", "no-op-arg", .word(w))
            default:
                return val
            }
        case .setWord(let w):
            if pc >= buf.cells.count { throw error("script", "need-value", v) }
            let val = try evalExpr(buf, &pc)
            if case .unset = val { throw error("script", "need-value", v) }
            try set(w, val)
            return val
        case .getWord(let w):
            return try get(w)
        case .litWord(let w):
            return .word(w)
        case .paren(let s):
            return try evalBlock(s.buf, s.index)
        case .path(let s):
            return try evalPath(s, buf, &pc, getOnly: false)
        case .getPath(let s):
            return try evalPath(s, buf, &pc, getOnly: true)
        case .setPath(let s):
            if pc >= buf.cells.count { throw error("script", "need-value", v) }
            let val = try evalExpr(buf, &pc)
            try setPath(s, val)
            return val
        case .litPath(let s):
            return .path(s)
        case .function, .native:
            return try invoke(v, name: Interpreter.anonSym, buf, &pc, path: nil, pathIndex: 0)
        default:
            return v
        }
    }

    public static let anonSym = Symbols.intern("<anon>")

    // MARK: Calls

    public func callSpec(of fn: Value) -> CallSpec? {
        switch fn {
        case .function(let f): return f.call
        case .native(let n): return n.call
        case .op(let o): return callSpec(of: o.target)
        default: return nil
        }
    }

    @inline(__always)
    func ensureStack(_ n: Int) {
        if sp + n > stack.count {
            stack.append(contentsOf: repeatElement(.none, count: Swift.max(n, stack.count)))
        }
    }

    /// Reserves a frame of `n` slots and returns its base.
    @inline(__always)
    func pushFrame(_ spec: CallSpec) -> Int {
        let n = spec.slotCount
        ensureStack(n)
        let base = sp
        var i = 0
        while i < n {
            stack[base + i] = spec.isRefSlot[i] ? .logic(false) : .none
            i += 1
        }
        sp = base + n
        return base
    }

    @inline(__always)
    func popFrame(_ base: Int) {
        var i = base
        while i < sp {
            stack[i] = .none
            i += 1
        }
        sp = base
    }

    func resolveTypes(_ spec: CallSpec) {
        // a type word that is not defined yet (early boot) leaves the spec unresolved, so it is
        // looked at again on the next call
        var complete = true
        func mask(_ types: Series) -> UInt64 {
            var m: UInt64 = 0
            for cell in types.buf.cells[types.head...] {
                switch cell {
                case .word(let w):
                    let v = (try? get(w)) ?? .unset
                    switch v {
                    case .datatype(let t): m |= 1 << UInt64(t.rawValue)
                    case .typeset(let ts): m |= ts.bits
                    default: complete = false
                    }
                case .block(let b):
                    m |= mask(b)
                default: break
                }
            }
            return m == 0 ? ~0 : m
        }
        for i in spec.args.indices {
            if let t = spec.args[i].types { spec.args[i].mask = mask(t) }
        }
        for r in spec.refs {
            for i in r.args.indices {
                if let t = r.args[i].types { r.args[i].mask = mask(t) }
            }
        }
        if complete {
            spec.typesResolved = true
        } else {
            for i in spec.args.indices { spec.args[i].mask = ~0 }
            for r in spec.refs {
                for i in r.args.indices { r.args[i].mask = ~0 }
            }
        }
    }

    private func fetchArg(_ a: ArgDesc, _ buf: BlockBuffer, _ pc: inout Int, name: Sym) throws(Signal) -> Value {
        if pc >= buf.cells.count {
            // a lit-arg that accepts unset! may be omitted at the end of the input
            if a.mode != .eval && a.mask & (1 << UInt64(TypeID.unset.rawValue)) != 0 && a.types != nil { return .unset }
            throw error("script", "no-arg", .word(Word(name)), .word(Word(a.sym)))
        }
        var v: Value
        switch a.mode {
        case .eval:
            v = try evalExpr(buf, &pc)
        case .get:
            v = buf.cells[pc]
            pc += 1
        case .lit:
            v = buf.cells[pc]
            pc += 1
            switch v {
            case .paren(let s): v = try evalBlock(s.buf, s.index)
            case .getWord(let w): v = try get(w)
            case .getPath(let s): v = try evalPath(s, buf, &pc, getOnly: true)
            default: break
            }
        }
        if a.mask != ~0 && a.mask & (1 << UInt64(v.type.rawValue)) == 0 {
            throw error("script", "expect-arg", .word(Word(name)), .datatype(v.type), .word(Word(a.sym)))
        }
        return v
    }

    /// Calls a function or native, collecting its arguments from the code at `pc`. `path` holds
    /// the refinements when the call was written as a path.
    func invoke(
        _ fv: Value, name: Sym, _ buf: BlockBuffer, _ pc: inout Int, path: BlockBuffer?, pathIndex: Int
    ) throws(Signal) -> Value {
        let spec: CallSpec
        switch fv {
        case .function(let f): spec = f.call
        case .native(let n): spec = n.call
        default: throw error("script", "invalid-arg", fv)
        }
        if !spec.typesResolved { resolveTypes(spec) }
        depth += 1
        if depth > maxDepth {
            depth -= 1
            throw error("internal", "stack-overflow")
        }
        budget -= 1
        if budget <= 0 || Interpreter.haltRequested {
            depth -= 1
            throw .halt
        }
        let base = pushFrame(spec)
        callNames.append(name)
        defer {
            popFrame(base)
            callNames.removeLast()
            depth -= 1
        }
        for a in spec.args {
            let v = try fetchArg(a, buf, &pc, name: name)
            stack[base + a.slot] = v
        }
        if let path {
            var k = pathIndex
            while k < path.cells.count {
                let item = path.cells[k]
                var on = true
                let refSym: Sym
                switch item {
                case .word(let w):
                    refSym = w.sym
                case .getWord(let w):
                    refSym = w.sym
                    on = try get(w).isTruthy
                default:
                    throw error("script", "no-refine", .word(Word(name)), item)
                }
                guard let r = spec.ref(refSym) else {
                    throw error("script", "no-refine", .word(Word(name)), .word(Word(refSym)))
                }
                if on {
                    if case .logic(true) = stack[base + r.slot] {
                        throw error("script", "dup-refine", .path(Series(path)))
                    }
                    stack[base + r.slot] = .logic(true)
                }
                for a in r.args {
                    let v = try fetchArg(a, buf, &pc, name: name)
                    if on { stack[base + a.slot] = v }
                }
                k += 1
            }
        }
        return try run(fv, base)
    }

    /// Runs a function or native whose frame is already filled in.
    @inline(__always)
    func run(_ fv: Value, _ base: Int) throws(Signal) -> Value {
        switch fv {
        case .native(let n):
            guard let fn = n.fn else {
                throw error("internal", "not-done", .word(Word(n.name)))
            }
            return try fn(self, base)
        case .function(let f):
            let ctx = f.ctx
            let saved = ctx.frameBase
            ctx.frameBase = base
            fnDepth += 1
            let savedForce = forceInterpreted
            forceInterpreted = false
            defer {
                ctx.frameBase = saved
                fnDepth -= 1
                forceInterpreted = savedForce
            }
            do {
                return try evalBlock(f.body.buf, f.body.index)
            } catch {
                switch error {
                case .returnFn:
                    let v = returnValue
                    returnValue = .unset
                    return v
                case .exitFn:
                    return .unset
                default:
                    throw error
                }
            }
        default:
            throw error("script", "invalid-arg", fv)
        }
    }

    /// Calls a function value with ready-made arguments (used by natives such as `sort/compare`).
    public func apply(_ fv: Value, _ args: [Value], name: Sym = Interpreter.anonSym) throws(Signal) -> Value {
        var target = fv
        if case .op(let o) = fv { target = o.target }
        guard let spec = callSpec(of: target) else { throw error("script", "invalid-arg", fv) }
        if !spec.typesResolved { resolveTypes(spec) }
        depth += 1
        if depth > maxDepth {
            depth -= 1
            throw error("internal", "stack-overflow")
        }
        let base = pushFrame(spec)
        callNames.append(name)
        defer {
            popFrame(base)
            callNames.removeLast()
            depth -= 1
        }
        for (i, a) in spec.args.enumerated() where i < args.count {
            stack[base + a.slot] = args[i]
        }
        return try run(target, base)
    }

    @inline(__always)
    func callOp(_ op: OpObject, _ left: Value, _ right: Value) throws(Signal) -> Value {
        let target = op.target
        guard let spec = callSpec(of: target), spec.args.count >= 2 else {
            throw error("script", "invalid-op", .word(Word(op.name)))
        }
        if !spec.typesResolved { resolveTypes(spec) }
        let a0 = spec.args[0]
        if a0.mask != ~0 && a0.mask & (1 << UInt64(left.type.rawValue)) == 0 {
            throw error("script", "expect-arg", .word(Word(op.name)), .datatype(left.type), .word(Word(a0.sym)))
        }
        let a1 = spec.args[1]
        if a1.mask != ~0 && a1.mask & (1 << UInt64(right.type.rawValue)) == 0 {
            throw error("script", "expect-arg", .word(Word(op.name)), .datatype(right.type), .word(Word(a1.sym)))
        }
        depth += 1
        if depth > maxDepth {
            depth -= 1
            throw error("internal", "stack-overflow")
        }
        let base = pushFrame(spec)
        callNames.append(op.name)
        defer {
            popFrame(base)
            callNames.removeLast()
            depth -= 1
        }
        stack[base + a0.slot] = left
        stack[base + a1.slot] = right
        return try run(target, base)
    }
}

extension Value {
    /// A datatype value when the text names one, otherwise a word (used for syntax error args).
    static func datatypeOrWord(_ s: String) -> Value {
        if let t = TypeID.named(s) { return .datatype(t) }
        return .word(Word(s))
    }
}
