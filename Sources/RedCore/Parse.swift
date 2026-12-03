/// The `parse` dialect (runtime/parse.reds): a backtracking matcher over a series, driven by a
/// block of rules.
final class Parser {
    let I: Interpreter
    /// The series being parsed, by kind.
    enum Input {
        case block(BlockBuffer, TypeID)
        case text(StringBuffer, TypeID)
        case bin(BinaryBuffer)
    }
    var input: Input
    var caseSensitive: Bool
    /// End of the parsed region when `/part` is used.
    var partEnd: Int?
    var collecting: [BlockBuffer] = []
    /// The block built by a top-level `collect`, which becomes the result of `parse`.
    var topCollect: BlockBuffer?
    var breakFlag = false
    var rejectFlag = false
    var depth = 0

    init(_ I: Interpreter, input: Input, caseSensitive: Bool) {
        self.I = I
        self.input = input
        self.caseSensitive = caseSensitive
    }

    var end: Int {
        let n: Int
        switch input {
        case .block(let b, _): n = b.cells.count
        case .text(let s, _): n = s.s.count
        case .bin(let b): n = b.bytes.count
        }
        if let p = partEnd { return Swift.min(n, p) }
        return n
    }

    /// The input series positioned at `pos`.
    func series(at pos: Int) -> Value {
        switch input {
        case .block(let b, let t): return Value.list(t, Series(b, pos))
        case .text(let s, let t): return Value.text(t, Str(s, pos))
        case .bin(let b): return .binary(Bin(b, pos))
        }
    }

    func element(_ pos: Int) -> Value {
        switch input {
        case .block(let b, _): return b.cells[pos]
        case .text(let s, _): return .char(s.s[pos])
        case .bin(let b): return .int(Int(b.bytes[pos]))
        }
    }

    func copyRange(_ from: Int, _ to: Int) -> Value {
        let lo = Swift.min(from, to)
        let hi = Swift.max(from, to)
        switch input {
        case .block(let b, _): return .block(Series(BlockBuffer(ContiguousArray(b.cells[lo..<hi]))))
        case .text(let s, let t): return Value.text(t, Str(StringBuffer(ContiguousArray(s.s[lo..<hi]))))
        case .bin(let b): return .binary(Bin(BinaryBuffer(ContiguousArray(b.bytes[lo..<hi]))))
        }
    }

    private func ref() -> SeriesRef {
        switch input {
        case .block(let b, let t): return .block(t, Series(b))
        case .text(let s, let t): return .text(t, Str(s))
        case .bin(let b): return .bin(Bin(b))
        }
    }

    func bad(_ rule: Value) -> Signal { I.error("script", "parse-rule", rule) }

    // MARK: Keywords

    enum Keyword: String {
        case skip, end, none, fail, `break`, reject, opt, some, any, `while`, not, ahead, to, thru
        case set, copy, collect, keep, into, quote, `if`, remove, insert, change, `case`
    }

    private static let keywords: [Sym: Keyword] = {
        var d: [Sym: Keyword] = [:]
        for k in [
            Keyword.skip, .end, .none, .fail, .break, .reject, .opt, .some, .any, .while, .not, .ahead, .to, .thru,
            .set, .copy, .collect, .keep, .into, .quote, .if, .remove, .insert, .change, .case,
        ] {
            d[Symbols.intern(k.rawValue)] = k
        }
        return d
    }()

    private static let barSym = Symbols.intern("|")
    private static let onlySym = Symbols.intern("only")
    private static let pickSym = Symbols.intern("pick")
    private static let afterSym = Symbols.intern("after")

    @inline(__always) private func keyword(_ w: Word) -> Keyword? { Parser.keywords[Symbols.canon(w.sym)] }
    @inline(__always) private func isBar(_ v: Value) -> Bool {
        if case .word(let w) = v { return w.sym == Parser.barSym }
        return false
    }
    private func isWord(_ v: Value, _ sym: Sym) -> Bool {
        if case .word(let w) = v { return Symbols.canon(w.sym) == sym }
        return false
    }

    // MARK: Blocks of rules

    /// Matches a rule block (alternatives separated by `|`) at `pos`; returns the new position.
    func matchBlock(_ rules: BlockBuffer, _ from: Int, _ pos: Int) throws(Signal) -> Int? {
        depth += 1
        defer { depth -= 1 }
        if depth > 600 { throw I.error("internal", "stack-overflow") }
        var ri = from
        var p = pos
        while true {
            var ok = true
            while ri < rules.cells.count {
                if isBar(rules.cells[ri]) { return p }
                guard let np = try matchRule(rules, &ri, p) else {
                    ok = false
                    break
                }
                p = np
                if breakFlag { return p }
            }
            if rejectFlag { return nil }
            if ok { return p }
            // try the next alternative from the original position
            while ri < rules.cells.count, !isBar(rules.cells[ri]) { ri += 1 }
            if ri >= rules.cells.count { return nil }
            ri += 1
            p = pos
        }
    }

    /// Advances `ri` past one complete rule without running it.
    func skipRule(_ rules: BlockBuffer, _ ri: inout Int) throws(Signal) {
        guard ri < rules.cells.count else { return }
        let cell = rules.cells[ri]
        ri += 1
        switch cell {
        case .integer:
            if ri < rules.cells.count, case .integer = rules.cells[ri] { ri += 1 }
            try skipRule(rules, &ri)
        case .word(let w):
            if let k = keyword(w) {
                switch k {
                case .opt, .some, .any, .while, .not, .ahead, .to, .thru, .remove, .into, .case:
                    try skipRule(rules, &ri)
                case .keep:
                    if ri < rules.cells.count, isWord(rules.cells[ri], Parser.pickSym) { ri += 1 }
                    try skipRule(rules, &ri)
                case .set, .copy:
                    ri += 1
                    try skipRule(rules, &ri)
                case .collect:
                    if ri < rules.cells.count, case .word(let m) = rules.cells[ri] {
                        let name = m.name.lowercased()
                        if name == "into" || name == "after" || name == "set" { ri += 2 }
                    }
                    try skipRule(rules, &ri)
                case .change:
                    if ri < rules.cells.count, isWord(rules.cells[ri], Parser.onlySym) { ri += 1 }
                    try skipRule(rules, &ri)
                    ri += 1
                case .insert:
                    if ri < rules.cells.count, isWord(rules.cells[ri], Parser.onlySym) { ri += 1 }
                    ri += 1
                case .quote, .if:
                    ri += 1
                case .skip, .end, .none, .fail, .break, .reject:
                    break
                }
            } else if case .integer = (try? I.get(w)) ?? .none {
                if ri < rules.cells.count, case .integer = rules.cells[ri] { ri += 1 }
                try skipRule(rules, &ri)
            }
        default:
            break
        }
    }

    /// Runs the rule at `ri` between `min` and `max` times (`max` < 0 means no limit).
    private func repeatRule(
        _ rules: BlockBuffer, _ ri: inout Int, _ pos: Int, min: Int, max: Int, needProgress: Bool
    ) throws(Signal) -> Int? {
        let start = ri
        var after = start
        try skipRule(rules, &after)
        ri = after
        var p = pos
        var count = 0
        while max < 0 || count < max {
            I.budget -= 1
            if I.budget <= 0 { throw .halt }
            var r = start
            let lengthBefore = end
            guard let np = try matchRule(rules, &r, p) else {
                if rejectFlag {
                    rejectFlag = false
                    return nil
                }
                break
            }
            count += 1
            if breakFlag {
                breakFlag = false
                return np
            }
            // a pass that neither advanced nor changed the input (as `remove` does) ends the loop
            let stalled = np == p && end == lengthBefore
            p = np
            if stalled && needProgress && max < 0 { break }
        }
        return count >= min ? p : nil
    }

    // MARK: One rule

    /// Matches one rule (with any prefix keywords) at `pos`. `ri` always ends up past the rule.
    func matchRule(_ rules: BlockBuffer, _ ri: inout Int, _ pos: Int) throws(Signal) -> Int? {
        guard ri < rules.cells.count else { return pos }
        let cell = rules.cells[ri]
        ri += 1
        switch cell {
        case .word(let w):
            if let k = keyword(w) { return try matchKeyword(k, rules, &ri, pos, cell) }
            let v = try I.get(w)
            switch v {
            case .unset: throw I.error("script", "no-value", cell)
            case .integer(let n): return try counted(Int(n), rules, &ri, pos)
            case .block(let b): return try matchBlock(b.buf, b.index, pos)
            case .word, .litWord: return matchLiteral(v, pos)
            default: return matchLiteral(v, pos)
            }
        case .integer(let n):
            return try counted(Int(n), rules, &ri, pos)
        case .block(let b):
            return try matchBlock(b.buf, b.index, pos)
        case .paren(let p):
            _ = try I.evalBlock(p.buf, p.index)
            return pos
        case .setWord(let w):
            try I.set(w, series(at: pos))
            return pos
        case .getWord(let w):
            let v = try I.get(w)
            guard let s = SeriesRef(v), s.sameBuffer(ref()) else { throw bad(cell) }
            return Swift.min(s.index, end)
        default:
            return matchLiteral(cell, pos)
        }
    }

    private func counted(_ n: Int, _ rules: BlockBuffer, _ ri: inout Int, _ pos: Int) throws(Signal) -> Int? {
        var lo = n
        var hi = n
        if ri < rules.cells.count {
            if case .integer(let m) = rules.cells[ri] {
                hi = Int(m)
                ri += 1
            } else if case .word(let w) = rules.cells[ri], keyword(w) == nil, case .integer(let m)? = try? I.get(w) {
                hi = Int(m)
                ri += 1
            }
        }
        if lo < 0 || hi < lo { throw bad(.int(n)) }
        if ri >= rules.cells.count { throw bad(.int(n)) }
        lo = Swift.max(0, lo)
        return try repeatRule(rules, &ri, pos, min: lo, max: hi, needProgress: false)
    }

    /// The value a rule argument stands for: parens are evaluated, words fetched.
    private func argValue(_ cell: Value) throws(Signal) -> Value {
        switch cell {
        case .paren(let p): return try I.evalBlock(p.buf, p.index)
        case .word(let w), .getWord(let w): return try I.get(w)
        case .litWord(let w): return .word(w)
        default: return cell
        }
    }

    private func matchKeyword(
        _ k: Keyword, _ rules: BlockBuffer, _ ri: inout Int, _ pos: Int, _ cell: Value
    ) throws(Signal) -> Int? {
        switch k {
        case .skip:
            return pos < end ? pos + 1 : nil
        case .end:
            return pos >= end ? pos : nil
        case .none:
            return pos
        case .fail:
            return nil
        case .break:
            breakFlag = true
            return pos
        case .reject:
            rejectFlag = true
            return nil
        case .opt:
            return try repeatRule(rules, &ri, pos, min: 0, max: 1, needProgress: false)
        case .some:
            return try repeatRule(rules, &ri, pos, min: 1, max: -1, needProgress: true)
        case .any:
            return try repeatRule(rules, &ri, pos, min: 0, max: -1, needProgress: true)
        case .while:
            // like `any`, but an iteration that matches without advancing does not end the loop
            let start = ri
            var after = start
            try skipRule(rules, &after)
            ri = after
            var p = pos
            while true {
                I.budget -= 1
                if I.budget <= 0 { throw .halt }
                var r = start
                guard let np = try matchRule(rules, &r, p) else {
                    if rejectFlag {
                        rejectFlag = false
                        return nil
                    }
                    break
                }
                p = np
                if breakFlag {
                    breakFlag = false
                    break
                }
            }
            return p
        case .not:
            let np = try matchRule(rules, &ri, pos)
            return np == nil ? pos : nil
        case .ahead:
            let np = try matchRule(rules, &ri, pos)
            return np == nil ? nil : pos
        case .to, .thru:
            let start = ri
            var after = start
            try skipRule(rules, &after)
            ri = after
            // `to end` / `thru end`
            if start < rules.cells.count, case .word(let w) = rules.cells[start], keyword(w) == .end { return end }
            var p = pos
            while p <= end {
                var r = start
                if let np = try matchRule(rules, &r, p) { return k == .to ? p : np }
                p += 1
            }
            return nil
        case .set, .copy:
            guard ri < rules.cells.count, let w = rules.cells[ri].anyWord else { throw bad(cell) }
            ri += 1
            guard let np = try matchRule(rules, &ri, pos) else { return nil }
            if k == .copy {
                try I.set(w, copyRange(pos, np))
            } else {
                try I.set(w, np > pos && pos < end ? element(pos) : .none)
            }
            return np
        case .collect:
            var mode = ""
            var target: Word?
            if ri < rules.cells.count, case .word(let m) = rules.cells[ri] {
                let name = m.name.lowercased()
                if name == "into" || name == "after" || name == "set" {
                    mode = name
                    guard ri + 1 < rules.cells.count, let w = rules.cells[ri + 1].anyWord else { throw bad(cell) }
                    target = w
                    ri += 2
                }
            }
            let block = BlockBuffer()
            collecting.append(block)
            let np = try matchRule(rules, &ri, pos)
            collecting.removeLast()
            guard let np else { return nil }
            if let target {
                if mode == "set" {
                    try I.set(target, .block(Series(block)))
                } else {
                    let dest = try I.get(target)
                    guard let s = SeriesRef(dest) else { throw bad(cell) }
                    let n = try I.insertValue(
                        s, at: mode == "into" ? s.index : s.index, .block(Series(block)), part: nil, only: false, dup: nil,
                        action: "insert")
                    if mode == "after" { try I.set(target, s.at(s.index + n)) }
                }
            } else if let parent = collecting.last {
                parent.cells.append(.block(Series(block)))
            } else {
                topCollect = block
            }
            return np
        case .keep:
            guard let dest = collecting.last else { throw bad(cell) }
            var pick = false
            if ri < rules.cells.count, isWord(rules.cells[ri], Parser.pickSym) {
                pick = true
                ri += 1
            }
            if ri < rules.cells.count, case .paren(let p) = rules.cells[ri] {
                ri += 1
                let v = try I.evalBlock(p.buf, p.index)
                if pick, let b = v.anyBlock {
                    dest.cells.append(contentsOf: b.buf.cells[b.head...])
                } else {
                    dest.cells.append(v)
                }
                return pos
            }
            // `keep copy x rule` keeps what was copied: a series even for one element
            var copied = false
            if ri < rules.cells.count, case .word(let w) = rules.cells[ri], w.name.lowercased() == "copy" { copied = true }
            guard let np = try matchRule(rules, &ri, pos) else { return nil }
            let n = np - pos
            if copied && !pick {
                dest.cells.append(copyRange(pos, np))
            } else if n == 1 {
                dest.cells.append(element(pos))
            } else if n > 1 {
                if pick {
                    for i in pos..<np { dest.cells.append(element(i)) }
                } else {
                    dest.cells.append(copyRange(pos, np))
                }
            }
            return np
        case .into:
            guard case .block(let b, _) = input, pos < end else {
                try skipRule(rules, &ri)
                return nil
            }
            guard ri < rules.cells.count else { throw bad(cell) }
            var ruleCell = rules.cells[ri]
            ri += 1
            if case .word(let w) = ruleCell { ruleCell = try I.get(w) }
            guard case .block(let sub) = ruleCell else { throw bad(cell) }
            let target = b.cells[pos]
            let inner: Input
            var start = 0
            if let s = target.anyBlock {
                inner = .block(s.buf, target.type)
                start = s.head
            } else if let s = target.anyString {
                inner = .text(s.buf, target.type)
                start = s.head
            } else if case .binary(let bin) = target {
                inner = .bin(bin.buf)
                start = bin.head
            } else {
                return nil
            }
            let saved = (input, partEnd)
            input = inner
            partEnd = nil
            defer {
                input = saved.0
                partEnd = saved.1
            }
            guard let np = try matchBlock(sub.buf, sub.index, start), np >= end else { return nil }
            return pos + 1
        case .quote:
            guard ri < rules.cells.count else { throw bad(cell) }
            let v = rules.cells[ri]
            ri += 1
            guard pos < end else { return nil }
            return equalElement(element(pos), v) ? pos + 1 : nil
        case .if:
            guard ri < rules.cells.count, case .paren(let p) = rules.cells[ri] else { throw bad(cell) }
            ri += 1
            return try I.evalBlock(p.buf, p.index).isTruthy ? pos : nil
        case .remove:
            guard let np = try matchRule(rules, &ri, pos) else { return nil }
            if np > pos { try I.removeRange(ref(), at: pos, count: np - pos) }
            return pos
        case .insert:
            var only = false
            if ri < rules.cells.count, isWord(rules.cells[ri], Parser.onlySym) {
                only = true
                ri += 1
            }
            guard ri < rules.cells.count else { throw bad(cell) }
            let v = try argValue(rules.cells[ri])
            ri += 1
            let n = try I.insertValue(ref(), at: pos, v, part: nil, only: only, dup: nil, action: "insert")
            if partEnd != nil { partEnd! += n }
            return pos + n
        case .change:
            var only = false
            if ri < rules.cells.count, isWord(rules.cells[ri], Parser.onlySym) {
                only = true
                ri += 1
            }
            let np = try matchRule(rules, &ri, pos)
            guard ri < rules.cells.count else { throw bad(cell) }
            let valueCell = rules.cells[ri]
            ri += 1
            guard let np else { return nil }
            let v = try argValue(valueCell)
            if np > pos { try I.removeRange(ref(), at: pos, count: np - pos) }
            let n = try I.insertValue(ref(), at: pos, v, part: nil, only: only, dup: nil, action: "insert")
            if partEnd != nil { partEnd! += n - (np - pos) }
            return pos + n
        case .case:
            let saved = caseSensitive
            caseSensitive = true
            defer { caseSensitive = saved }
            return try matchRule(rules, &ri, pos)
        }
    }

    // MARK: Literals

    private func equalElement(_ a: Value, _ b: Value) -> Bool {
        caseSensitive ? Compare.strictEqual(a, b) : (a.type == b.type || (a.anyWord == nil)) && Compare.equal(a, b)
    }

    @inline(__always) private func fold(_ c: UInt32) -> UInt32 { caseSensitive ? c : Compare.foldCase(c) }

    /// Matches a literal rule value at `pos`.
    func matchLiteral(_ v: Value, _ pos: Int) -> Int? {
        switch input {
        case .block(let b, _):
            guard pos < end else { return nil }
            let el = b.cells[pos]
            switch v {
            case .datatype(let t):
                return el.type == t ? pos + 1 : nil
            case .typeset(let ts):
                return ts.contains(el.type) ? pos + 1 : nil
            case .litWord(let w):
                if case .word(let ew) = el { return same(ew.sym, w.sym) ? pos + 1 : nil }
                return nil
            case .litPath(let p):
                if case .path(let ep) = el { return Compare.blocksEqual(ep, p, strict: caseSensitive) ? pos + 1 : nil }
                return nil
            case .word(let w):
                // a word fetched from a variable matches the same word
                if case .word(let ew) = el { return same(ew.sym, w.sym) ? pos + 1 : nil }
                return nil
            default:
                guard el.type == v.type else { return nil }
                return (caseSensitive ? Compare.strictEqual(el, v) : Compare.equal(el, v)) ? pos + 1 : nil
            }
        case .text(let s, let type):
            switch v {
            case .char(let c):
                return pos < end && fold(s.s[pos]) == fold(c) ? pos + 1 : nil
            case .bitset(let bs):
                return pos < end && BitsetOps.contains(bs, s.s[pos]) ? pos + 1 : nil
            case .string(let t), .file(let t), .url(let t), .email(let t), .ref(let t):
                return matchText(s, pos, t.buf.s, t.head)
            case .tag(let t):
                if type == .tag { return matchText(s, pos, t.buf.s, t.head) }
                let m = scalars(Molder.mold(v))
                return matchText(s, pos, m, 0)
            case .none:
                return pos
            default:
                let m = scalars(Molder.form(v))
                return matchText(s, pos, m, 0)
            }
        case .bin(let b):
            switch v {
            case .integer(let n):
                return pos < end && b.bytes[pos] == UInt8(truncatingIfNeeded: n) ? pos + 1 : nil
            case .char(let c):
                let bytes = Array(String(Unicode.Scalar(c) ?? "?").utf8)
                return matchBytes(b, pos, bytes)
            case .bitset(let bs):
                return pos < end && BitsetOps.contains(bs, UInt32(b.bytes[pos])) ? pos + 1 : nil
            case .binary(let t):
                return matchBytes(b, pos, Array(t.buf.bytes[t.head...]))
            case .string(let t):
                return matchBytes(b, pos, Array(t.string.utf8))
            default:
                return nil
            }
        }
    }

    private func same(_ a: Sym, _ b: Sym) -> Bool { caseSensitive ? a == b : Symbols.same(a, b) }

    private func matchText(_ s: StringBuffer, _ pos: Int, _ needle: ContiguousArray<UInt32>, _ from: Int) -> Int? {
        let n = needle.count - from
        if n < 0 || pos + n > end { return nil }
        var i = 0
        while i < n {
            if fold(s.s[pos + i]) != fold(needle[from + i]) { return nil }
            i += 1
        }
        return pos + n
    }

    private func matchBytes(_ b: BinaryBuffer, _ pos: Int, _ needle: [UInt8]) -> Int? {
        if pos + needle.count > end { return nil }
        for (i, byte) in needle.enumerated() where b.bytes[pos + i] != byte { return nil }
        return pos + needle.count
    }
}

extension Natives {
    static func registerParse(_ I: Interpreter) {
        I.def("parse", "input rules case part length trace callback") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            guard case .block(let rules) = I.stack[b + 1] else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
            let input: Parser.Input
            var start = 0
            if let s = v.anyBlock {
                input = .block(s.buf, v.type)
                start = s.head
            } else if let s = v.anyString {
                input = .text(s.buf, v.type)
                start = s.head
            } else if case .binary(let bin) = v {
                input = .bin(bin.buf)
                start = bin.head
            } else {
                throw I.error("script", "invalid-arg", v)
            }
            let p = Parser(I, input: input, caseSensitive: I.on(b, 2))
            if I.on(b, 3) {
                let n = try I.partCount(SeriesRef(v)!, I.stack[b + 4])
                p.partEnd = start + Swift.max(0, n)
            }
            let result = try p.matchBlock(rules.buf, rules.index, start)
            if let collected = p.topCollect { return .block(Series(collected)) }
            guard let np = result else { return .logic(false) }
            return .logic(np >= p.end)
        }
    }
}
