/// Error categories and message templates, read from upstream's `system/catalog/errors`
/// (environment/system.red) so messages match real Red.
public struct ErrorCatalog {
    public struct Category {
        public var name: Sym
        public var code: Int
        public var type: String
        public var ids: [(sym: Sym, template: Value)]
    }

    public private(set) var categories: [Category] = []

    public init() {
        guard let text = VendorLoader.source("environment/system.red"), let buf = try? Lexer.load(text) else { return }
        if let errors = ErrorCatalog.find(buf, "errors") { parse(errors) }
    }

    /// Finds `name: context [...]` (or `object [...]`) anywhere in the block.
    private static func find(_ buf: BlockBuffer, _ name: String) -> BlockBuffer? {
        let sym = Symbols.intern(name)
        let cells = buf.cells
        for (i, cell) in cells.enumerated() {
            if case .setWord(let w) = cell, Symbols.same(w.sym, sym), i + 2 < cells.count, case .block(let b) = cells[i + 2] {
                return b.buf
            }
            if case .block(let b) = cell, let found = find(b.buf, name) { return found }
        }
        return nil
    }

    private mutating func parse(_ buf: BlockBuffer) {
        let cells = buf.cells
        var i = 0
        while i + 2 < cells.count {
            if case .setWord(let cat) = cells[i], case .block(let defs) = cells[i + 2] {
                var c = Category(name: cat.sym, code: 0, type: "", ids: [])
                let d = defs.buf.cells
                var k = 0
                while k + 1 < d.count {
                    if case .setWord(let w) = d[k] {
                        switch (w.name.lowercased(), d[k + 1]) {
                        case ("code", .integer(let n)): c.code = Int(n)
                        case ("type", .string(let s)): c.type = s.string
                        default: c.ids.append((w.sym, d[k + 1]))
                        }
                    }
                    k += 2
                }
                categories.append(c)
            }
            i += 3
        }
    }

    public func category(_ name: Sym) -> Category? {
        categories.first { Symbols.same($0.name, name) }
    }

    /// The category and position of an error id, searching one category or all of them.
    public func lookup(category: Sym?, id: Sym) -> (Category, Int)? {
        for c in categories {
            if let category, !Symbols.same(c.name, category) { continue }
            if let k = c.ids.firstIndex(where: { Symbols.same($0.sym, id) }) { return (c, k) }
        }
        return nil
    }
}

extension Interpreter {
    static let errorFields = ["code", "type", "id", "arg1", "arg2", "arg3", "near", "where", "stack"].map { Symbols.intern($0) }
    static let errorClassID = Context.newClassID()

    public func makeErrorObject(category: Sym, id: Sym, args: [Value]) -> Context {
        let ctx = Context(kind: .object, capacity: 9)
        for f in Interpreter.errorFields { ctx.add(f) }
        ctx.classID = Interpreter.errorClassID
        for i in 0..<9 { ctx.values[i] = .none }
        if let (cat, k) = catalog.lookup(category: category, id: id) {
            ctx.values[0] = .int(cat.code + k)
        }
        ctx.values[1] = .word(Word(category))
        ctx.values[2] = .word(Word(id))
        for (i, a) in args.prefix(3).enumerated() { ctx.values[3 + i] = a }
        if let buf = nearBuf {
            let from = Swift.min(nearPos, buf.cells.count)
            ctx.values[6] = .block(Series(BlockBuffer(ContiguousArray(buf.cells[from...]))))
        }
        if let name = callNames.last(where: { $0 != Interpreter.anonSym }) {
            ctx.values[7] = .word(Word(name))
        }
        return ctx
    }

    /// Builds an error object, parks it as the pending error and returns the signal to throw.
    public func error(_ category: String, _ id: String, _ args: Value...) -> Signal {
        errorValue = .error(makeErrorObject(category: Symbols.intern(category), id: Symbols.intern(id), args: args))
        return .error
    }

    /// The message line of an error, e.g. `x has no value`.
    public func errorMessage(_ e: Context) -> String {
        guard case .word(let cat) = e.values[1], case .word(let id) = e.values[2],
            let (c, k) = catalog.lookup(category: cat.sym, id: id.sym)
        else {
            var parts: [String] = []
            for i in 3...5 where !e.values[i].isNone { parts.append(Molder.form(e.values[i])) }
            return parts.joined(separator: " ")
        }
        // syntax errors show their arguments formed; every other category molds them
        let syntax = c.name == Symbols.intern("syntax")
        var template = c.ids[k].template
        // a word names the error's own field that holds the message (user errors: 'arg1)
        if let w = template.anyWord {
            let idx = e.find(w.sym)
            template = idx >= 0 ? e.values[Int(idx)] : .none
            if template.anyString == nil, template.anyBlock == nil, !template.isNone { return Molder.form(template) }
        }
        switch template {
        case .string(let s):
            return s.string
        case .block(let b):
            var parts: [String] = []
            for item in b.buf.cells {
                switch item {
                case .getWord(let w), .word(let w):
                    let idx = e.find(w.sym)
                    let v = idx >= 0 ? e.values[Int(idx)] : .none
                    parts.append(syntax ? Molder.form(v, limit: 80) : Molder.mold(v, flat: true, limit: 80))
                case .string(let s):
                    parts.append(s.string)
                default:
                    parts.append(Molder.form(item))
                }
            }
            return parts.joined(separator: " ")
        default:
            return ""
        }
    }

    /// The console form of an error:
    ///     *** Script Error: x has no value
    ///     *** Where: foo
    ///     *** Near : [print x]
    public func formError(_ e: Context) -> String {
        var typeText = "Error"
        if case .word(let cat) = e.values[1], let c = catalog.category(cat.sym) { typeText = c.type }
        var out = "*** \(typeText): \(errorMessage(e))"
        if !e.values[7].isNone { out += "\n*** Where: " + Molder.form(e.values[7]) }
        if case .block(let near) = e.values[6] {
            out += "\n*** Near : " + Molder.mold(.block(near), only: true, flat: true, limit: 40)
        }
        if case .block(let st) = e.values[8], st.length > 0 { out += "\n*** Stack: " + Molder.form(e.values[8]) }
        return out
    }
}
