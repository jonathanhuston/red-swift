import Foundation

/// The subset of Red's compile-time directives needed to load the vendored environment files:
/// `#system` blocks are dropped, routines give way to same-named natives, and `#if`, `#either`,
/// `#switch` and `#include` are resolved against a fixed build configuration.
extension Interpreter {
    static let routineSym = Symbols.intern("routine")
    static let configSym = Symbols.intern("config")

    /// The build configuration directives see: macOS, native GUI engine, View module present.
    func configContext() -> Context {
        if let c = configCtx { return c }
        let c = Context(kind: .object, capacity: 1)
        c.add(Interpreter.configSym)
        let m = MapObject()
        m.put(.word("OS"), .word("macOS"))
        m.put(.word("GUI-engine"), .word(guiEngine))
        m.put(.word("draw-engine"), .none)
        m.put(.word("modules"), .block([.word("View")]))
        m.put(.word("type"), .word("exe"))
        m.put(.word("target"), .word("macOS"))
        m.put(.word("gui-console?"), .logic(false))
        m.put(.word("debug?"), .logic(false))
        c.values[0] = .map(m)
        configCtx = c
        return c
    }

    private func bindConfig(_ buf: BlockBuffer, _ ctx: Context) {
        for i in buf.cells.indices {
            switch buf.cells[i] {
            case .word(let w):
                if Symbols.canon(w.sym) == Interpreter.configSym { buf.cells[i] = .word(Word(w.sym, ctx: ctx, index: 0)) }
            case .block(let s), .paren(let s), .path(let s), .getPath(let s):
                bindConfig(s.buf, ctx)
            default: break
            }
        }
    }

    public func preprocess(_ buf: BlockBuffer, file: String) throws(Signal) {
        bindConfig(buf, configContext())
        try expand(buf, file: file)
    }

    /// True when the block contains anything that looks like a directive (cheap pre-check).
    func hasDirectives(_ buf: BlockBuffer) -> Bool {
        for cell in buf.cells {
            if case .issue(let w) = cell {
                switch w.name.lowercased() {
                case "if", "either", "switch", "include", "do", "system", "system-global": return true
                default: break
                }
            }
            if let b = cell.anyBlock, hasDirectives(b.buf) { return true }
        }
        return false
    }

    /// Resolves directives in a user script (`file` is its path, for includes).
    public func preprocessUser(_ buf: BlockBuffer, file: String) throws(Signal) {
        // upstream's own preprocessor (macros included) once it is loaded
        let upstream = globalValue("expand-directives")
        if case .function = upstream, !skipUserIncludes {
            _ = try apply(upstream, [.block(Series(buf))], name: Symbols.intern("expand-directives"))
            return
        }
        guard hasDirectives(buf) else { return }
        let saved = expandingVendor
        expandingVendor = false
        defer { expandingVendor = saved }
        try preprocess(buf, file: file)
    }

    private func replace(_ buf: BlockBuffer, _ range: Range<Int>, with cells: ContiguousArray<Value>) {
        buf.cells.replaceSubrange(range, with: cells)
        if buf.nl != nil {
            let lo = Swift.min(range.lowerBound, buf.nl!.count)
            let hi = Swift.min(range.upperBound, buf.nl!.count)
            var flags = ContiguousArray(repeating: false, count: cells.count)
            if !flags.isEmpty { flags[0] = true }
            buf.nl!.replaceSubrange(lo..<hi, with: flags)
        }
    }

    private func isValuePosition(_ buf: BlockBuffer, _ i: Int) -> Bool {
        if i > 0, case .setWord = buf.cells[i - 1] { return true }
        return false
    }

    private func expand(_ buf: BlockBuffer, file: String) throws(Signal) {
        var i = 0
        while i < buf.cells.count {
            if lenientDirectives, case .issue = buf.cells[i] {
                // in a file that also names directives as data, one that does not resolve is left alone
                let before = buf.cells.count
                do {
                    try expandOne(buf, &i, file: file)
                } catch {
                    errorValue = .none
                    if buf.cells.count == before { i += 1 }
                }
                continue
            }
            try expandOne(buf, &i, file: file)
        }
    }

    /// Handles the cell at `i` (expanding a directive there if it is one) and advances `i`.
    private func expandOne(_ buf: BlockBuffer, _ i: inout Int, file: String) throws(Signal) {
        do {
            switch buf.cells[i] {
            case .issue(let w):
                let n = buf.cells.count
                switch w.name.lowercased() {
                case "system", "system-global":
                    if i + 1 < n, case .block = buf.cells[i + 1] {
                        replace(buf, i..<(i + 2), with: isValuePosition(buf, i) ? [.none] : [])
                        return
                    }
                case "do":
                    var j = i + 1
                    var keep = false
                    if j < n, case .word(let k) = buf.cells[j], k.name == "keep" {
                        keep = true
                        j += 1
                    }
                    if j < n, case .block(let code) = buf.cells[j] {
                        if expandingVendor {
                            // upstream runs these at compile time with Rebol; their results are supplied natively
                            replace(buf, i..<(j + 1), with: isValuePosition(buf, i) ? [.none] : [])
                        } else {
                            let result = try evalBlock(code.buf, code.index)
                            replace(buf, i..<(j + 1), with: keep ? [result] : [])
                        }
                        return
                    }
                case "if":
                    var pc = i + 1
                    let cond = try evalExpr(buf, &pc)
                    guard pc < buf.cells.count, case .block(let body) = buf.cells[pc] else {
                        throw error("script", "invalid-arg", buf.cells[i])
                    }
                    replace(buf, i..<(pc + 1), with: cond.isTruthy ? ContiguousArray(body.buf.cells) : [])
                    return
                case "either":
                    var pc = i + 1
                    let cond = try evalExpr(buf, &pc)
                    guard pc + 1 < buf.cells.count, case .block(let a) = buf.cells[pc], case .block(let b) = buf.cells[pc + 1]
                    else { throw error("script", "invalid-arg", buf.cells[i]) }
                    replace(buf, i..<(pc + 2), with: ContiguousArray((cond.isTruthy ? a : b).buf.cells))
                    return
                case "switch":
                    var pc = i + 1
                    let value = try evalExpr(buf, &pc)
                    guard pc < buf.cells.count, case .block(let cases) = buf.cells[pc] else {
                        throw error("script", "invalid-arg", buf.cells[i])
                    }
                    var chosen = ContiguousArray<Value>()
                    let c = cases.buf.cells
                    var k = 0
                    var matched = false
                    while k < c.count {
                        if case .block(let body) = c[k] {
                            if matched {
                                chosen = ContiguousArray(body.buf.cells)
                                break
                            }
                        } else if case .issue(let d) = c[k], d.name.lowercased() == "default" {
                            matched = true
                        } else if Compare.equal(c[k], value) {
                            matched = true
                        }
                        k += 1
                    }
                    replace(buf, i..<(pc + 1), with: chosen)
                    return
                case "include":
                    if !expandingVendor && skipUserIncludes { break }
                    if i + 1 < n, case .file(let f) = buf.cells[i + 1] {
                        let path = resolveInclude(f.string, from: file)
                        var included = ContiguousArray<Value>()
                        var source: String?
                        if expandingVendor {
                            if !skippedIncludes.contains(path.split(separator: "/").last.map(String.init) ?? path),
                                let raw = VendorLoader.source(path)
                            {
                                source = patched(path, raw)
                            }
                        } else {
                            // a user script's include is read from disk, relative to the including file
                            let disk = f.string.hasPrefix("/") ? f.string : (file.hasPrefix("/") ? path.hasPrefix("/") ? path : "/" + path : path)
                            guard let data = FileManager.default.contents(atPath: disk) else {
                                throw error("access", "cannot-open", buf.cells[i + 1])
                            }
                            source = String(decoding: data, as: UTF8.self)
                        }
                        if let source, let inc = try? Lexer(source).scanAll() {
                            bind(inc, to: global)
                            try preprocess(inc, file: path)
                            var start = 0
                            if case .word(let h)? = inc.cells.first, h.name.lowercased() == "red", inc.cells.count > 1,
                                case .block = inc.cells[1]
                            {
                                start = 2
                            }
                            included = ContiguousArray(inc.cells[start...])
                        }
                        replace(buf, i..<(i + 2), with: included)
                        i += included.count
                        return
                    }
                default:
                    break
                }
            case .setWord:
                // name: routine [spec] [body]  ->  name: <native built from that spec>
                let n = buf.cells.count
                if expandingVendor, i + 3 < n, case .setWord(let name) = buf.cells[i], case .word(let r) = buf.cells[i + 1],
                    Symbols.canon(r.sym) == Interpreter.routineSym, case .block(let spec) = buf.cells[i + 2],
                    case .block = buf.cells[i + 3]
                {
                    let key = name.name.lowercased()
                    let native = NativeObject(name: name.sym, spec: spec, isAction: false, call: CallSpec(spec: spec))
                    if let fn = routines[key] {
                        native.fn = fn
                    } else {
                        native.fn = { (I: Interpreter, _: Int) throws(Signal) -> Value in
                            throw I.error("internal", "not-done", .word(key))
                        }
                    }
                    // a native written inline would be called, so it is reached through a get-word
                    let holder = routineHolder
                    let slot = holder.add(Symbols.intern("routine-\(holder.count)"))
                    holder.values[Int(slot)] = .native(native)
                    replace(buf, (i + 1)..<(i + 4), with: [.getWord(Word(holder.syms[Int(slot)], ctx: holder, index: slot))])
                    i += 2
                    return
                }
            case .block(let s), .paren(let s):
                try expand(s.buf, file: file)
            default:
                break
            }
            i += 1
        }
    }

    private func patched(_ file: String, _ raw: String) -> String {
        let (text, problems) = VendorPatches.apply(file, raw)
        bootProblems.append(contentsOf: problems)
        return text
    }

    /// Path of an included file relative to the file that includes it, with `..` resolved.
    func resolveInclude(_ target: String, from file: String) -> String {
        var parts = file.split(separator: "/").map(String.init)
        if !parts.isEmpty { parts.removeLast() }
        for seg in target.split(separator: "/") {
            if seg == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if seg != "." {
                parts.append(String(seg))
            }
        }
        return parts.joined(separator: "/")
    }
}
