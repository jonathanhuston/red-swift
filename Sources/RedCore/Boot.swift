import Foundation

/// Start-up: datatypes, native specs read from upstream's natives.red and actions.red, the Swift
/// implementations attached to them, then the Red-level environment files.
extension Interpreter {
    public static func booted() -> Interpreter {
        let I = Interpreter()
        I.boot()
        return I
    }

    public func boot() {
        Molder.errorFormatter = { [unowned self] e in self.formError(e) }
        // (weak: these outlive an interpreter that a test has let go of)
        Molder.moneyDigits = { [weak self] in
            if case .integer(let n)? = self?.systemValue(["options", "money-digits"]) { return Int(n) }
            return 2
        }
        MoneyOps.currencyKnown = { [weak self] code in self?.currencyKnown(code) ?? true }
        for t in TypeID.userTypes { setGlobal(t.name, .datatype(t)) }
        setGlobal("none", .none)
        setGlobal("true", .logic(true))
        setGlobal("false", .logic(false))
        loadNativeSpecs("environment/natives.red", isAction: false)
        loadNativeSpecs("environment/actions.red", isAction: true)
        Natives.registerAll(self)
        bootFile("environment/scalars.red")
        bootFile("environment/colors.red")
        bootFile("environment/functions.red")
        Natives.registerOverrides(self)
        bootFile("environment/system.red")
        finishSystemObject()
        bootFile("environment/reactivity.red")
        bootFile("environment/networking.red")
        bootFile("environment/console/help.red")
        bootFile("environment/tools.red")
        bootFile("environment/codecs/JSON.red")
        bootFile("environment/codecs/CSV.red")
        bootSource("codecs/images", Natives.imageCodecSource)
        // its rules also name the directives as data; those are left alone
        lenientDirectives = true
        bootFile("utils/preprocessor.r")
        lenientDirectives = false
        for hook in Interpreter.bootHooks { hook(self) }
    }

    /// Reads `name: make native! [[spec] #get-definition X]` forms and defines each name.
    func loadNativeSpecs(_ file: String, isAction: Bool) {
        guard let text = VendorLoader.source(file), let buf = try? Lexer.load(text) else {
            bootProblems.append("cannot load \(file)")
            return
        }
        bind(buf, to: global)
        let cells = buf.cells
        var i = 0
        while i + 3 < cells.count {
            if case .setWord(let w) = cells[i], case .word(let mk) = cells[i + 1], mk.name == "make",
                case .block(let def) = cells[i + 3], case .block(let spec)? = def.buf.cells.first
            {
                let n = NativeObject(name: w.sym, spec: spec, isAction: isAction, call: CallSpec(spec: spec))
                global.values[Int(global.add(w.sym))] = .native(n)
                i += 4
            } else {
                i += 1
            }
        }
    }

    /// Attaches a Swift implementation to a native declared upstream. `slots` lists the frame
    /// layout the implementation assumes; a mismatch with upstream's spec is reported at boot.
    public func def(_ name: String, _ slots: String, _ fn: @escaping NativeFn) {
        guard case .native(let n) = globalValue(name) else {
            bootProblems.append("\(name): no upstream spec")
            return
        }
        let expected = slots.split(separator: " ").map { $0.lowercased() }
        let actual = n.call.slots.map { Symbols.name($0).lowercased() }
        if expected != actual {
            bootProblems.append("\(name): implementation assumes [\(expected.joined(separator: " "))] but upstream has [\(actual.joined(separator: " "))]")
        }
        n.fn = fn
    }

    /// Defines a native that upstream implements as a routine or generates at compile time.
    public func defNew(_ name: String, _ spec: String, _ fn: @escaping NativeFn) {
        guard let outer = try? Lexer.load(spec), case .block(let s)? = outer.cells.first else {
            bootProblems.append("\(name): bad spec")
            return
        }
        bind(s.buf, to: global)
        let n = NativeObject(name: Symbols.intern(name), spec: s, isAction: false, call: CallSpec(spec: s))
        n.fn = fn
        setGlobal(name, .native(n))
    }

    func defOp(_ name: String, _ target: String) {
        let t = globalValue(target)
        switch t {
        case .native, .function:
            setGlobal(name, .op(OpObject(name: Symbols.intern(name), target: t)))
        default:
            bootProblems.append("op \(name): \(target) is not defined")
        }
    }

    /// Loads one of the vendored Red files, resolves its directives and evaluates it. A failing
    /// top-level definition is reported and skipped rather than abandoning the whole file.
    public func bootFile(_ file: String, directives: Bool = true) {
        guard let raw = VendorLoader.source(file) else {
            bootProblems.append("missing vendored file \(file)")
            return
        }
        let (text, patchProblems) = VendorPatches.apply(file, raw)
        bootProblems.append(contentsOf: patchProblems)
        bootSource(file, text, directives: directives)
    }

    /// Evaluates boot-time Red source, reporting failures under `file`.
    public func bootSource(_ file: String, _ text: String, directives: Bool = true) {
        let buf: BlockBuffer
        do {
            buf = try Lexer(text).scanAll()
        } catch {
            bootProblems.append("\(file): line \(error.line): \(error.what) at \(error.near)")
            return
        }
        bind(buf, to: global)
        var start = 0
        if case .word(let w)? = buf.cells.first, w.name == "Red", buf.cells.count > 1, case .block = buf.cells[1] {
            start = 2
        }
        expandingVendor = true
        defer { expandingVendor = false }
        do {
            if directives { try preprocess(buf, file: file) }
        } catch {
            bootProblems.append("\(file): directive failed: \(pendingErrorText())")
            return
        }
        markCompiledBodies(buf)
        var pc = start
        while pc < buf.cells.count {
            let at = pc
            do {
                nearBuf = buf
                nearPos = pc
                _ = try evalExpr(buf, &pc)
            } catch {
                let near = Molder.mold(.block(Series(buf, at)), only: true, flat: true, limit: 50)
                bootProblems.append("\(file): \(pendingErrorText()) near \(near)")
                // resume at the next top-level definition
                pc = Swift.max(pc, at + 1)
                while pc < buf.cells.count {
                    if case .setWord = buf.cells[pc] { break }
                    pc += 1
                }
                sp = 0
                depth = 0
                loopDepth = 0
                fnDepth = 0
                catchDepth = 0
                callNames.removeAll()
            }
        }
    }

    /// Publishes the script's command-line arguments as `system/options/args` (a block of
    /// strings) and `system/script/args` (one string), as upstream does.
    public func setScriptArguments(_ args: [String]) {
        scriptArgs = args
        setGlobal("__args", args.isEmpty ? .none : .block(args.map { .str($0) }))
        setGlobal("__argline", args.isEmpty ? .none : .str(args.joined(separator: " ")))
        _ = execute("system/options/args: __args system/script/args: __argline unset [__args __argline]")
    }

    /// Fills in the parts of `system` that upstream sets from Red/System or at compile time.
    func finishSystemObject() {
        guard case .object(let sys) = globalValue("system") else {
            bootProblems.append("system object was not created")
            return
        }
        func field(_ obj: Context, _ name: String) -> Int? {
            let i = obj.find(Symbols.intern(name))
            return i >= 0 ? Int(i) : nil
        }
        func sub(_ obj: Context, _ name: String) -> Context? {
            if let i = field(obj, name), case .object(let c) = obj.values[i] { return c }
            return nil
        }
        if let i = field(sys, "words") { sys.values[i] = .object(global) }
        if let i = field(sys, "version") { sys.values[i] = .tuple(Tuple([0, 6, 6])) }
        if let build = sub(sys, "build"), let i = field(build, "date") {
            build.values[i] = .date(DateOps.now(utc: true, precise: false))
        }
        let args: Value = scriptArgs.isEmpty ? .none : .block(scriptArgs.map { .str($0) })
        if let options = sub(sys, "options") {
            if let i = field(options, "args") { options.values[i] = args }
            if let i = field(options, "path") {
                var cwd = FileManager.default.currentDirectoryPath
                if !cwd.hasSuffix("/") { cwd += "/" }
                options.values[i] = .file(Str(cwd))
            }
            if let i = field(options, "boot") { options.values[i] = .file(Str(CommandLine.arguments.first ?? "red")) }
        }
        if let script = sub(sys, "script"), let i = field(script, "args") {
            script.values[i] = scriptArgs.isEmpty ? .none : .str(scriptArgs.joined(separator: " "))
        }
    }

    private static let functionMakers: Set<String> = ["func", "function", "does", "has"]
    private static let interpretedCallers: Set<String> = ["do", "do-safe"]

    /// Flags the bodies of functions defined in vendored code as compiled code.
    /// Whether a currency code is in system/locale/currencies/list.
    func currencyKnown(_ code: String) -> Bool {
        // before system/locale is loaded any code passes (the list itself is read then)
        guard let list = systemValue(["locale", "currencies", "list"])?.anyBlock else { return true }
        let sym = Symbols.canon(Symbols.intern(code))
        return list.buf.cells.contains { $0.anyWord.map { Symbols.canon($0.sym) == sym } ?? false }
    }

    /// A value reached from `system` through object fields, or nil.
    func systemValue(_ path: [String]) -> Value? {
        guard var v = try? get(globalWord("system")) else { return nil }
        for name in path {
            guard case .object(let c) = v else { return nil }
            let i = c.find(Symbols.intern(name))
            guard i >= 0 else { return nil }
            v = c.values[Int(i)]
        }
        return v
    }

    func markCompiledBodies(_ buf: BlockBuffer) {
        let cells = buf.cells
        for (i, cell) in cells.enumerated() {
            if case .word(let w) = cell, Interpreter.functionMakers.contains(w.name.lowercased()) {
                // the body is the last block argument: `does [body]`, `func [spec] [body]`
                var k = i + 1
                var body: BlockBuffer?
                while k < cells.count, k <= i + 2, case .block(let b) = cells[k] {
                    body = b.buf
                    k += 1
                }
                if w.name.lowercased() != "does", k != i + 3 { body = nil }
                if let body { markCompiled(body) }
            }
            if let b = cell.anyBlock {
                // everything inside a block handed to `do` is interpreted, function bodies included
                if i > 0, case .word(let w) = cells[i - 1], Interpreter.interpretedCallers.contains(w.name.lowercased()) { continue }
                markCompiledBodies(b.buf)
            }
        }
    }

    private func markCompiled(_ buf: BlockBuffer) {
        buf.compiled = true
        let cells = buf.cells
        for (i, cell) in cells.enumerated() {
            switch cell {
            case .block(let b), .paren(let b):
                // blocks handed to `do` are evaluated by the interpreter even in compiled Red
                if i > 0, case .word(let w) = cells[i - 1], Interpreter.interpretedCallers.contains(w.name.lowercased()) {
                    continue
                }
                markCompiled(b.buf)
            default: break
            }
        }
    }

    /// Decodes JSON backslash escapes in a string, in place (upstream's `unescape` routine).
    func jsonUnescape(_ v: Value) throws(Signal) -> Value {
        guard case .string(let str) = v else { throw error("script", "invalid-arg", v) }
        let src = Array(str.buf.s[str.head...])
        var out = ContiguousArray<UInt32>()
        var i = 0
        func hex4(_ at: Int) -> UInt32? {
            guard at + 4 <= src.count else { return nil }
            var v: UInt32 = 0
            for k in 0..<4 {
                guard isHexDigit(src[at + k]) else { return nil }
                v = v << 4 | hexValue(src[at + k])
            }
            return v
        }
        while i < src.count {
            let c = src[i]
            if c != 0x5C || i + 1 >= src.count {
                out.append(c)
                i += 1
                continue
            }
            let e = src[i + 1]
            i += 2
            switch e {
            case 0x62: out.append(8)
            case 0x66: out.append(12)
            case 0x6E: out.append(10)
            case 0x72: out.append(13)
            case 0x74: out.append(9)
            case 0x75:
                guard var cp = hex4(i) else { throw error("script", "invalid-data", v) }
                i += 4
                // a surrogate pair written as two \u escapes
                if cp >= 0xD800 && cp <= 0xDBFF, i + 1 < src.count, src[i] == 0x5C, src[i + 1] == 0x75,
                    let low = hex4(i + 2), low >= 0xDC00, low <= 0xDFFF
                {
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00)
                    i += 6
                }
                out.append(cp)
            default: out.append(e)
            }
        }
        str.buf.s.replaceSubrange(str.head..., with: out)
        return v
    }

    func pendingErrorText() -> String {
        if case .error(let e) = errorValue {
            return "\(errorMessage(e))"
        }
        return "interrupted"
    }

    /// For tooling: declares the upstream natives without attaching implementations.
    public func loadSpecsOnly() {
        for t in TypeID.userTypes { setGlobal(t.name, .datatype(t)) }
        loadNativeSpecs("environment/natives.red", isAction: false)
        loadNativeSpecs("environment/actions.red", isAction: true)
    }

    public func nativeSlotTable() -> [(String, String)] {
        var out: [(String, String)] = []
        for i in 0..<global.count {
            if case .native(let n) = global.values[i] {
                var parts: [String] = []
                for (k, sym) in n.call.slots.enumerated() {
                    parts.append((n.call.isRefSlot[k] ? "/" : "") + Symbols.name(sym))
                }
                var modes = ""
                for a in n.call.args where a.mode != .eval { modes += " [\(Symbols.name(a.sym)):\(a.mode)]" }
                out.append((Symbols.name(n.name), parts.joined(separator: " ") + modes))
            }
        }
        return out
    }
}
