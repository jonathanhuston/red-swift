import Foundation

/// A syntax error found while scanning source text.
public struct LexError: Error, Sendable {
    public enum Kind: Sendable { case invalid, missing }
    public var kind: Kind
    public var line: Int
    /// For `.invalid`: the datatype being scanned. For `.missing`: the delimiter that is missing.
    public var what: String
    /// Source text at the point of failure.
    public var near: String
    public var pos: Int
}

/// Turns Red source text into values. Follows the token rules of upstream's lexer
/// (docs/lexer/lexer-states.txt), as a hand-written scanner rather than a state table.
public final class Lexer {
    public let src: ContiguousArray<UInt32>
    public private(set) var pos: Int
    public private(set) var line = 1
    private let end: Int
    /// True when a line break was seen since the last value (becomes the value's new-line marker).
    private var pendingNL = false

    public init(_ src: ContiguousArray<UInt32>, from: Int = 0) {
        self.src = src
        self.pos = from
        self.end = src.count
    }

    public convenience init(_ text: String) { self.init(scalars(text)) }

    // MARK: Entry points

    /// Scans everything, returning the values as one block.
    public func scanAll() throws(LexError) -> BlockBuffer {
        let buf = BlockBuffer()
        try scanInto(buf, closer: 0, openPos: 0)
        return buf
    }

    /// Scans one top-level value, or returns nil at the end of input.
    public func next() throws(LexError) -> Value? {
        skipBlank()
        guard pos < end, src[pos] != 0 else { return nil }
        pendingNL = false
        return try scanValue()
    }

    public static func load(_ text: String) throws(LexError) -> BlockBuffer {
        try Lexer(text).scanAll()
    }

    // MARK: Character classes

    @inline(__always) private func at(_ p: Int) -> UInt32 { p < end ? src[p] : 0 }
    @inline(__always) private var cur: UInt32 { pos < end ? src[pos] : 0 }

    /// ws [ ] ( ) { } " ; EOF: the delimiters common to every token.
    @inline(__always) private func isBase(_ c: UInt32) -> Bool {
        switch c {
        case 0, 32, 9, 13, 10, "[", "]", "(", ")", "{", "}", "\"", ";": return true
        default: return c >= 0x85 && Lexer.isUnicodeBlank(c)
        }
    }

    /// Non-ASCII characters the lexer treats as blanks (upstream issue #4624).
    nonisolated static func isUnicodeBlank(_ c: UInt32) -> Bool {
        switch c {
        case 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }
    /// End of a word: base + < \ #
    @inline(__always) private func isWordEnd(_ c: UInt32) -> Bool { isBase(c) || c == "<" || c == "\\" || c == "#" }

    private func fail(_ type: TypeID, at start: Int) -> LexError {
        LexError(kind: .invalid, line: line, what: type.name, near: nearText(start), pos: start)
    }

    private func missing(_ what: String, at start: Int) -> LexError {
        LexError(kind: .missing, line: line, what: what, near: nearText(start), pos: start)
    }

    private func nearText(_ start: Int) -> String {
        var e = start
        while e < end && e - start < 40 && src[e] != 10 { e += 1 }
        return string(src, start, e)
    }

    private func skipBlank() {
        while pos < end {
            let c = src[pos]
            if c == 10 {
                line += 1
                pendingNL = true
                pos += 1
            } else if c == 32 || c == 9 || c == 13 || (c >= 0x85 && Lexer.isUnicodeBlank(c)) {
                pos += 1
            } else if c == ";" {
                while pos < end && src[pos] != 10 { pos += 1 }
            } else {
                break
            }
        }
    }

    // MARK: Blocks

    private func scanInto(_ buf: BlockBuffer, closer: UInt32, openPos: Int) throws(LexError) {
        let openLine = line
        while true {
            skipBlank()
            let c = cur
            if c == 0 {
                if closer != 0 {
                    throw LexError(
                        kind: .missing, line: openLine, what: String(Unicode.Scalar(closer)!),
                        near: nearText(openPos), pos: openPos)
                }
                return
            }
            if c == closer {
                pos += 1
                pendingNL = false
                return
            }
            if c == "]" { throw missing("[", at: pos) }
            if c == ")" { throw missing("(", at: pos) }
            let nl = pendingNL
            pendingNL = false
            let v = try scanValue()
            buf.cells.append(v)
            if nl { buf.setNewLine(at: buf.cells.count - 1, true) }
        }
    }

    private func scanBlock(_ closer: UInt32) throws(LexError) -> BlockBuffer {
        let open = pos
        pos += 1
        let buf = BlockBuffer()
        let saved = pendingNL
        pendingNL = false
        try scanInto(buf, closer: closer, openPos: open)
        pendingNL = saved
        return buf
    }

    // MARK: Values

    private func scanValue() throws(LexError) -> Value {
        let c = src[pos]
        if isDigit(c) { return try scanNumber(inPath: false) }
        switch c {
        case "[": return .block(Series(try scanBlock(0x5D)))
        case "(":
            if let p = try scanPoint() { return p }
            return .paren(Series(try scanBlock(0x29)))
        case "{": return .string(Str(StringBuffer(try scanBraced())))
        case "\"": return .string(Str(StringBuffer(try scanQuoted())))
        case "#": return try scanSharp()
        case "%": return try scanPercent()
        case "<": return try scanLesser()
        case "/": return try scanSlash()
        case "@": return try scanRef()
        case "$": return try scanMoney(start: pos, currency: "", negative: false)
        case "'": return try scanPrefixed(.litWord)
        case ":": return try scanPrefixed(.getWord)
        case "+", "-":
            let n = at(pos + 1)
            if isDigit(n) { return try scanNumber(inPath: false) }
            if n == "$" {
                let start = pos
                pos += 1
                return try scanMoney(start: start, currency: "", negative: c == "-")
            }
            if n == "." && isDigit(at(pos + 2)) { return try scanNumber(inPath: false) }
            if n == "'" || n == "%" || n == "^" { throw fail(.word, at: pos) }
            return try scanWord(.word)
        case ".":
            if isDigit(at(pos + 1)) { return try scanNumber(inPath: false) }
            return try scanWord(.word)
        case "}": throw missing("{", at: pos)
        case "\\", ",", "^": throw fail(.value, at: pos)
        default: return try scanWord(.word)
        }
    }

    // MARK: Words, set-words, URLs, emails, paths

    @inline(__always) private func isWordChar(_ c: UInt32) -> Bool {
        if isWordEnd(c) { return false }
        switch c {
        case ":", "@", "/", "$", ",", "%": return false
        default: return true
        }
    }

    /// True for words made only of upper-case hex digits and a final `h`, e.g. `FFh`: hex integers.
    private func hexLiteral(_ start: Int, _ stop: Int) -> Value? {
        let n = stop - start
        guard n >= 2, n <= 9, src[stop - 1] == "h" else { return nil }
        var v: UInt32 = 0
        for i in start..<(stop - 1) {
            let c = src[i]
            guard isDigit(c) || (c >= 65 && c <= 70) else { return nil }
            v = v << 4 | hexValue(c)
        }
        return .integer(Int32(bitPattern: v))
    }

    private func scanWord(_ kind: TypeID) throws(LexError) -> Value {
        let start = pos
        // after a leading sign or "=", a "<" is part of the word (-<- and =<= are words)
        let first = cur
        if (first == "+" || first == "-" || first == "=") && at(pos + 1) == "<" { pos += 2 }
        while pos < end && isWordChar(src[pos]) { pos += 1 }
        if pos == start { throw fail(.word, at: start) }
        return try finishWord(kind, start: start)
    }

    /// Called with `pos` just past the word's characters; decides what the word turns out to be.
    private func finishWord(_ kind: TypeID, start: Int) throws(LexError) -> Value {
        let stop = pos
        switch cur {
        case ":":
            guard kind == .word else { throw fail(kind, at: start) }
            if isWordEnd(at(pos + 1)) {
                pos += 1
                return .setWord(Word(Symbols.intern(string(src, start, stop))))
            }
            // word:something is a URL
            while pos < end {
                let c = src[pos]
                if isBase(c) || c == "<" || c == "\\" { break }
                pos += 1
            }
            return .url(Str(StringBuffer(decodePercent(start, pos))))
        case "@":
            guard kind == .word else { throw fail(kind, at: start) }
            return try scanEmail(start: start)
        case "/":
            let first = Value.word(Word(Symbols.intern(string(src, start, stop))))
            return try scanPath(first: first, kind: kind, start: start)
        case "$":
            guard kind == .word else { throw fail(.money, at: start) }
            var from = start
            var negative = false
            if src[start] == "+" || src[start] == "-" {
                negative = src[start] == "-"
                from += 1
            }
            guard stop - from == 3 else { throw fail(.money, at: start) }
            let code = string(src, from, stop).uppercased()
            if let known = MoneyOps.currencyKnown, !known(code) { throw fail(.money, at: start) }
            return try scanMoney(start: start, currency: code, negative: negative)
        case ",", "%":
            throw fail(kind, at: start)
        default:
            if kind == .word, let hex = hexLiteral(start, stop) { return hex }
            return Value.wordLike(kind, Word(Symbols.intern(string(src, start, stop))))
        }
    }

    private func scanEmail(start: Int) throws(LexError) -> Value {
        pos += 1  // the @
        while pos < end {
            let c = src[pos]
            if isBase(c) || c == "<" || c == "\\" || c == "/" { break }
            if c == "@" || c == ">" || c == "=" || c == "," || c == "^" || c == "$" || c == ":" || c == "'" || c == "#" {
                throw fail(.email, at: start)
            }
            pos += 1
        }
        return .email(Str(StringBuffer(ContiguousArray(src[start..<pos]))))
    }

    /// `'word` and `:word`.
    private func scanPrefixed(_ kind: TypeID) throws(LexError) -> Value {
        let start = pos
        let n = at(pos + 1)
        pos += 1
        if n == "/" {
            while cur == "/" { pos += 1 }
            guard isBase(cur) || cur == "@" || cur == "#" else { throw fail(kind, at: start) }
            return Value.wordLike(kind, Word(Symbols.intern(string(src, start + 1, pos))))
        }
        if n == "%" {
            pos += 1
            guard isBase(cur) || cur == "<" else { throw fail(kind, at: start) }
            return Value.wordLike(kind, Word(Symbols.intern("%")))
        }
        if n == "<" {
            guard case .word(let w) = try scanLesser() else { throw fail(kind, at: start) }
            return Value.wordLike(kind, w)
        }
        if isDigit(n) || !isWordChar(n) { throw fail(kind, at: start) }
        return try scanWord(kind)
    }

    private func scanPath(first: Value, kind: TypeID, start: Int) throws(LexError) -> Value {
        let buf = BlockBuffer([first])
        while cur == "/" {
            pos += 1
            let c = cur
            let el: Value
            if c == "(" {
                el = .paren(Series(try scanBlock(0x29)))
            } else if c == "\"" {
                el = .string(Str(StringBuffer(try scanQuoted())))
            } else if c == "#" {
                if at(pos + 1) == "\"" {
                    el = try scanChar()
                } else {
                    let s = pos + 1
                    pos += 1
                    while pos < end, !isBase(src[pos]), src[pos] != "@", src[pos] != "/", src[pos] != ":" { pos += 1 }
                    guard pos > s else { throw fail(.path, at: start) }
                    el = .issue(Word(Symbols.intern(string(src, s, pos))))
                }
            } else if isDigit(c) || ((c == "+" || c == "-") && isDigit(at(pos + 1))) {
                el = try scanNumber(inPath: true)
            } else if c == "'" || c == ":" {
                pos += 1
                let s = pos
                scanPathWord()
                guard pos > s else { throw fail(.path, at: start) }
                el = Value.wordLike(c == "'" ? .litWord : .getWord, Word(Symbols.intern(string(src, s, pos))))
            } else if c == "<" {
                el = try scanLesser()
            } else if c == "@" {
                el = try scanRef()
            } else if c == "$" {
                el = try scanMoney(start: pos, currency: "", negative: false)
            } else {
                let s = pos
                scanPathWord()
                guard pos > s else { throw fail(.path, at: start) }
                el = .word(Word(Symbols.intern(string(src, s, pos))))
            }
            buf.cells.append(el)
        }
        if cur == ":" {
            guard kind == .word, isWordEnd(at(pos + 1)) else { throw fail(.path, at: start) }
            pos += 1
            return .setPath(Series(buf))
        }
        switch kind {
        case .litWord: return .litPath(Series(buf))
        case .getWord: return .getPath(Series(buf))
        default: return .path(Series(buf))
        }
    }

    private func scanPathWord() {
        while pos < end {
            let c = src[pos]
            if isBase(c) || c == ":" || c == "/" || c == "\\" { break }
            pos += 1
        }
    }

    // MARK: < forms (words and tags)

    private func scanLesser() throws(LexError) -> Value {
        let start = pos
        var p = pos + 1
        while at(p) == "<" { p += 1 }
        let n = at(p)
        if isBase(n) || n == ":" || n == "#" {
            pos = p
            if n == ":" && isWordEnd(at(p + 1)) {
                pos += 1
                return .setWord(Word(Symbols.intern(string(src, start, p))))
            }
            return .word(Word(Symbols.intern(string(src, start, p))))
        }
        if n == ">" || n == "=" {
            pos = p + 1
            while pos < end && isWordChar(src[pos]) { pos += 1 }
            return try finishWord(.word, start: start)
        }
        // tag
        pos = start + 1
        while true {
            let c = cur
            if c == 0 { throw missing(">", at: start) }
            if c == ">" { break }
            if c == "\"" || c == "'" {
                pos += 1
                while cur != c {
                    if cur == 0 { throw missing(">", at: start) }
                    if cur == 10 { line += 1 }
                    pos += 1
                }
            } else if c == 10 {
                line += 1
            }
            pos += 1
        }
        let content = ContiguousArray(src[(start + 1)..<pos])
        pos += 1
        return .tag(Str(StringBuffer(content)))
    }

    // MARK: / forms (refinements and the / // words)

    private func scanSlash() throws(LexError) -> Value {
        let start = pos
        let n = at(pos + 1)
        if isBase(n) || n == "@" || n == "#" {
            pos += 1
            return .word(Word(Symbols.intern("/")))
        }
        if n == "/" {
            while cur == "/" { pos += 1 }
            if isBase(cur) || cur == "@" || cur == "#" {
                return .word(Word(Symbols.intern(string(src, start, pos))))
            }
            while pos < end && isWordChar(src[pos]) { pos += 1 }
            return try finishWord(.word, start: start)
        }
        pos += 1
        let s = pos
        while pos < end {
            let c = src[pos]
            if isBase(c) || c == "@" || c == "/" { break }
            if c == ":" { throw fail(.refinement, at: start) }
            pos += 1
        }
        return .refinement(Word(Symbols.intern(string(src, s, pos))))
    }

    private func scanRef() throws(LexError) -> Value {
        let start = pos
        pos += 1
        while pos < end {
            let c = src[pos]
            if isBase(c) || c == "<" { break }
            if c == "#" || c == "'" || c == "\\" || c == ">" || c == "=" || c == "," || c == "@" || c == "$" || c == "^" {
                throw fail(.ref, at: start)
            }
            pos += 1
        }
        return .ref(Str(StringBuffer(ContiguousArray(src[(start + 1)..<pos]))))
    }

    // MARK: % forms (files, raw strings, the % word)

    private func scanPercent() throws(LexError) -> Value {
        let start = pos
        let n = at(pos + 1)
        if n == "\"" {
            pos += 2
            let s = pos
            while cur != "\"" {
                if cur == 0 || cur == 10 { throw missing("\"", at: start) }
                pos += 1
            }
            // a quoted file is taken literally (no %XX decoding)
            let v = ContiguousArray(src[s..<pos])
            pos += 1
            return .file(Str(StringBuffer(v)))
        }
        if n == "{" || n == "%" {
            var count = 0
            var p = pos
            while at(p) == "%" {
                count += 1
                p += 1
            }
            if at(p) == "{" { return try scanRawString(start: start, percents: count, bodyStart: p + 1) }
            if isBase(at(p)) || at(p) == "\\" {
                pos = p
                return .word(Word(Symbols.intern(string(src, start, p))))
            }
        }
        if n == ":" && isWordEnd(at(pos + 2)) {
            pos += 2
            return .setWord(Word(Symbols.intern("%")))
        }
        // ws [ ] ( ) } ; @ EOF: a lone percent sign is the remainder operator's word
        if n == 0 || isBlank(n) || n == "[" || n == "]" || n == "(" || n == ")" || n == "}" || n == ";" || n == "@" {
            pos += 1
            return .word(Word(Symbols.intern("%")))
        }
        pos += 1
        let s = pos
        while pos < end {
            let c = src[pos]
            if c == 0 || isBlank(c) || c == "[" || c == "]" || c == "(" || c == ")" || c == "{" || c == "}"
                || c == ";" || c == "@" || c == ":" { break }
            pos += 1
        }
        return .file(Str(StringBuffer(decodePercent(s, pos))))
    }

    /// Copies source text, turning `%XX` escapes into the bytes they name (as UTF-8).
    private func decodePercent(_ from: Int, _ to: Int) -> ContiguousArray<UInt32> {
        var hasEscape = false
        var i = from
        while i < to {
            if src[i] == "%" && i + 2 < to + 0 && isHexDigit(src[i + 1]) && isHexDigit(src[i + 2]) {
                hasEscape = true
                break
            }
            i += 1
        }
        if !hasEscape { return ContiguousArray(src[from..<to]) }
        var out = ContiguousArray<UInt32>()
        var bytes: [UInt8] = []
        func flush() {
            if bytes.isEmpty { return }
            out.append(contentsOf: String(decoding: bytes, as: UTF8.self).unicodeScalars.lazy.map { $0.value })
            bytes.removeAll(keepingCapacity: true)
        }
        i = from
        while i < to {
            if src[i] == "%" && i + 2 < to && isHexDigit(src[i + 1]) && isHexDigit(src[i + 2]) {
                bytes.append(UInt8(hexValue(src[i + 1]) << 4 | hexValue(src[i + 2])))
                i += 3
            } else {
                flush()
                out.append(src[i])
                i += 1
            }
        }
        flush()
        return out
    }

    private func scanRawString(start: Int, percents: Int, bodyStart: Int) throws(LexError) -> Value {
        var p = bodyStart
        while true {
            let c = at(p)
            if c == 0 { throw missing("}", at: start) }
            if c == 10 { line += 1 }
            if c == "}" {
                var k = 0
                while k < percents && at(p + 1 + k) == "%" { k += 1 }
                if k == percents {
                    let body = ContiguousArray(src[bodyStart..<p])
                    pos = p + 1 + percents
                    return .string(Str(StringBuffer(body)))
                }
            }
            p += 1
        }
    }

    // MARK: Strings and characters

    /// Decodes one `^` escape; `pos` is on the caret and ends just past the escape.
    private func scanEscape(_ type: TypeID, start: Int) throws(LexError) -> UInt32 {
        pos += 1
        let c = cur
        if c == 0 { throw fail(type, at: start) }
        pos += 1
        switch c {
        case "/": return 10
        case "-": return 9
        case "@": return 0
        case "~": return 127
        case "\"", "{", "}", "^": return c
        case "(":
            let s = pos
            while cur != ")" {
                if cur == 0 || cur == "\"" || pos - s > 8 { throw fail(type, at: start) }
                pos += 1
            }
            let name = string(src, s, pos).lowercased()
            pos += 1
            switch name {
            case "null": return 0
            case "back": return 8
            case "tab": return 9
            case "line": return 10
            case "page": return 12
            case "esc": return 27
            case "del": return 127
            default:
                guard !name.isEmpty, name.count <= 6, let v = UInt32(name, radix: 16), v <= 0x10FFFF else {
                    throw fail(type, at: start)
                }
                return v
            }
        default:
            if c >= 0x40 && c <= 0x5F { return c - 0x40 }
            if c >= 0x61 && c <= 0x7A { return c - 0x60 }
            return c
        }
    }

    private func scanQuoted() throws(LexError) -> ContiguousArray<UInt32> {
        let start = pos
        pos += 1
        var out = ContiguousArray<UInt32>()
        while true {
            let c = cur
            if c == 0 || c == 10 { throw missing("\"", at: start) }
            if c == "\"" {
                pos += 1
                return out
            }
            if c == "^" {
                out.append(try scanEscape(.string, start: start))
            } else {
                out.append(c)
                pos += 1
            }
        }
    }

    private func scanBraced() throws(LexError) -> ContiguousArray<UInt32> {
        let start = pos
        let startLine = line
        pos += 1
        var depth = 1
        var out = ContiguousArray<UInt32>()
        while true {
            let c = cur
            if c == 0 {
                line = startLine
                throw missing("}", at: start)
            }
            if c == "^" {
                out.append(try scanEscape(.string, start: start))
                continue
            }
            if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 {
                    pos += 1
                    return out
                }
            } else if c == 10 {
                line += 1
            }
            out.append(c)
            pos += 1
        }
    }

    private func scanChar() throws(LexError) -> Value {
        let start = pos
        pos += 2
        var cp: UInt32 = 0
        var n = 0
        while true {
            let c = cur
            if c == 0 || c == 10 { throw fail(.char, at: start) }
            if c == "\"" { break }
            if c == "^" {
                cp = try scanEscape(.char, start: start)
            } else {
                cp = c
                pos += 1
            }
            n += 1
        }
        pos += 1
        guard n == 1 else { throw fail(.char, at: start) }
        return .char(cp)
    }

    // MARK: # forms

    private func scanSharp() throws(LexError) -> Value {
        let start = pos
        let n = at(pos + 1)
        switch n {
        case "{":
            pos += 1
            return try scanBinary(base: 16, start: start)
        case "\"":
            return try scanChar()
        case "[":
            pos += 1
            let buf = try scanBlock(0x5D)
            guard buf.cells.count % 2 == 0 else { throw fail(.map, at: start) }
            let map = MapObject()
            var i = 0
            while i < buf.cells.count {
                map.put(buf.cells[i], buf.cells[i + 1])
                i += 2
            }
            return .map(map)
        case "(":
            pos += 2
            let s = pos
            while cur != ")" {
                if cur == 0 { throw missing(")", at: start) }
                pos += 1
            }
            let name = string(src, s, pos).trimmingCharacters(in: .whitespaces).lowercased()
            pos += 1
            switch name {
            case "true": return .logic(true)
            case "false": return .logic(false)
            case "none": return .none
            case "unset": return .unset
            default:
                if let t = TypeID.named(name) { return .datatype(t) }
                throw fail(.value, at: start)
            }
        default:
            // ws ] ) } : < > , cannot start an issue
            if n == 0 || isBlank(n) || n == "]" || n == ")" || n == "}" || n == ":" || n == "<" || n == ">" || n == "," {
                throw fail(.issue, at: start)
            }
            pos += 1
            let s = pos
            while pos < end {
                let c = src[pos]
                if isBase(c) || c == "@" { break }
                if c == "/" || c == ":" { throw fail(.issue, at: start) }
                pos += 1
            }
            return .issue(Word(Symbols.intern(string(src, s, pos))))
        }
    }

    /// `#{...}`, `2#{...}`, `16#{...}`, `64#{...}`; `pos` is on the opening brace.
    private func scanBinary(base: Int, start: Int) throws(LexError) -> Value {
        pos += 1
        var digits = ContiguousArray<UInt32>()
        while true {
            let c = cur
            if c == 0 { throw missing("}", at: start) }
            if c == "}" { break }
            if c == 10 { line += 1 }
            if c == ";" {
                while cur != 10 && cur != 0 { pos += 1 }
                continue
            }
            if !isBlank(c) { digits.append(c) }
            pos += 1
        }
        pos += 1
        var bytes = ContiguousArray<UInt8>()
        switch base {
        case 16:
            guard digits.count % 2 == 0 else { throw fail(.binary, at: start) }
            var i = 0
            while i < digits.count {
                guard isHexDigit(digits[i]), isHexDigit(digits[i + 1]) else { throw fail(.binary, at: start) }
                bytes.append(UInt8(hexValue(digits[i]) << 4 | hexValue(digits[i + 1])))
                i += 2
            }
        case 2:
            guard digits.count % 8 == 0 else { throw fail(.binary, at: start) }
            var i = 0
            while i < digits.count {
                var b: UInt8 = 0
                for k in 0..<8 {
                    let d = digits[i + k]
                    guard d == "0" || d == "1" else { throw fail(.binary, at: start) }
                    b = b << 1 | UInt8(d - 48)
                }
                bytes.append(b)
                i += 8
            }
        case 64:
            guard let data = Data(base64Encoded: string(digits, 0, digits.count)) else { throw fail(.binary, at: start) }
            bytes = ContiguousArray(data)
        default:
            throw fail(.binary, at: start)
        }
        return .binary(Bin(BinaryBuffer(bytes)))
    }

    // MARK: Points and money

    /// `(1, 2)` and `(1, 2, 3)`: a paren holding only numbers and at least one comma is a point.
    private func scanPoint() throws(LexError) -> Value? {
        var p = pos + 1
        var commas = 0
        while true {
            let c = at(p)
            if c == ")" { break }
            if c == "," { commas += 1 }
            let ok = isDigit(c) || c == 32 || c == 9 || c == "#" || c == "." || c == "," || c == "+" || c == "-"
                || (c >= 65 && c <= 70) || (c >= 97 && c <= 102) || c == "N" || c == "I" || c == "n" || c == "i"
            if !ok { return nil }
            p += 1
        }
        guard commas > 0 else { return nil }
        let start = pos
        let parts = string(src, pos + 1, p).split(separator: ",", omittingEmptySubsequences: false)
        var nums: [Float] = []
        for part in parts {
            let t = part.trimmingCharacters(in: .whitespaces)
            guard let d = Lexer.parseFloat(Array(t.utf8)) else { throw fail(.point2D, at: start) }
            nums.append(Float(d))
        }
        pos = p + 1
        if nums.count == 2 { return .point2D(nums[0], nums[1]) }
        if nums.count == 3 { return .point3D(nums[0], nums[1], nums[2]) }
        throw fail(.point2D, at: start)
    }

    /// `pos` is on the `$`.
    private func scanMoney(start: Int, currency: String, negative: Bool) throws(LexError) -> Value {
        pos += 1
        var whole = ""
        var frac = ""
        guard isDigit(cur) else { throw fail(.money, at: start) }
        while isDigit(cur) || cur == "'" {
            if cur == "'" {
                // a separator sits between two digits
                guard pos + 1 < src.count, isDigit(src[pos + 1]) else { throw fail(.money, at: start) }
            } else {
                whole.unicodeScalars.append(Unicode.Scalar(cur)!)
            }
            pos += 1
        }
        if cur == "." || cur == "," {
            pos += 1
            guard isDigit(cur) else { throw fail(.money, at: start) }
            while isDigit(cur) {
                frac.unicodeScalars.append(Unicode.Scalar(cur)!)
                pos += 1
            }
        }
        let c = cur
        guard isBase(c) || c == "<" || c == "#" || c == ":" || c == "/" else { throw fail(.money, at: start) }
        guard let m = MoneyObject(negative: negative, currency: currency, whole: whole, fraction: frac) else {
            throw fail(.money, at: start)
        }
        return .money(m)
    }

    // MARK: Numbers, pairs, tuples, times, dates

    private func scanNumber(inPath: Bool) throws(LexError) -> Value {
        let start = pos
        var p = pos
        while p < end {
            let c = src[p]
            if isBase(c) || c == "<" { break }
            if inPath && (c == "/" || c == ":") { break }
            p += 1
        }
        // 2#{...} 16#{...} 64#{...}
        if p > start + 1, src[p - 1] == "#", at(p) == "{" {
            guard let base = Int(string(src, start, p - 1)) else { throw fail(.binary, at: start) }
            pos = p
            return try scanBinary(base: base, start: start)
        }
        pos = p
        var tok: [UInt8] = []
        tok.reserveCapacity(p - start)
        var ascii = true
        for i in start..<p {
            if src[i] > 127 {
                ascii = false
                break
            }
            tok.append(UInt8(src[i]))
        }
        if !ascii || tok.contains(UInt8(ascii: "@")) {
            // digits can start an email address
            for i in start..<p where src[i] == "@" {
                pos = i
                return try scanEmail(start: start)
            }
            throw fail(.integer, at: start)
        }
        do {
            return try Lexer.classifyNumber(tok)
        } catch {
            throw fail(error.type, at: start)
        }
    }

    struct NumberError: Error { var type: TypeID }

    static func classifyNumber(_ t: [UInt8]) throws(NumberError) -> Value {
        let n = t.count
        func ch(_ s: Unicode.Scalar) -> UInt8 { UInt8(s.value) }
        func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        var i = 0
        if t[0] == ch("+") || t[0] == ch("-") { i = 1 }
        let digitsStart = i
        while i < n && (digit(t[i]) || t[i] == ch("'")) { i += 1 }

        // hex: upper-case hex digits and a final h
        if digitsStart == 0, n >= 2, n <= 9, t[n - 1] == ch("h") {
            var v: UInt32 = 0
            var ok = true
            for k in 0..<(n - 1) {
                let c = t[k]
                if digit(c) {
                    v = v << 4 | UInt32(c - 48)
                } else if c >= 65 && c <= 70 {
                    v = v << 4 | UInt32(c - 55)
                } else {
                    ok = false
                    break
                }
            }
            if ok { return .integer(Int32(bitPattern: v)) }
        }

        if i == n {
            guard i > digitsStart else { throw NumberError(type: .integer) }
            return integerOrFloat(t)
        }

        let c = t[i]
        if i > digitsStart {
            if c == ch("/") || c == ch("-") || c == ch("T") {
                guard digitsStart == 0, let d = parseDate(t) else { throw NumberError(type: .date) }
                return .date(d)
            }
            if c == ch(":") {
                guard let s = parseTime(t[...]) else { throw NumberError(type: .time) }
                return .time(s)
            }
        }
        if t.contains(ch(":")) {
            guard let s = parseTime(t[...]) else { throw NumberError(type: .time) }
            return .time(s)
        }
        if let x = t.firstIndex(where: { $0 == ch("x") || $0 == ch("X") }) {
            guard let a = parseInt32(t[..<x]), let b = parseInt32(t[(x + 1)...]) else { throw NumberError(type: .pair) }
            return .pair(a, b)
        }
        if t[n - 1] == ch("%") {
            guard let d = parseFloat(Array(t[..<(n - 1)])) else { throw NumberError(type: .percent) }
            return .percent(d / 100)
        }
        let hasExp = t.contains(ch("e")) || t.contains(ch("E"))
        let dots = t.reduce(0) { $0 + ($1 == ch(".") ? 1 : 0) }
        if dots >= 2 && !hasExp && !t.contains(ch("#")) {
            let parts = t.split(separator: ch("."), omittingEmptySubsequences: false)
            guard parts.count >= 3, parts.count <= 12 else { throw NumberError(type: .tuple) }
            var bytes: [UInt8] = []
            for part in parts {
                guard !part.isEmpty, part.count <= 3, part.allSatisfy(digit),
                    let v = Int(String(decoding: part, as: UTF8.self)), v <= 255
                else { throw NumberError(type: .tuple) }
                bytes.append(UInt8(v))
            }
            return .tuple(Tuple(bytes))
        }
        guard let d = parseFloat(t) else {
            throw NumberError(type: (dots > 0 || hasExp) ? .float : .integer)
        }
        return .float(d)
    }

    private static func integerOrFloat(_ t: [UInt8]) -> Value {
        var s = String(decoding: t, as: UTF8.self)
        s.removeAll { $0 == "'" }
        if let v = Int32(s) { return .integer(v) }
        return .float(Double(s) ?? 0)
    }

    static func parseInt32(_ t: ArraySlice<UInt8>) -> Int32? {
        guard !t.isEmpty else { return nil }
        var s = String(decoding: t, as: UTF8.self)
        s.removeAll { $0 == "'" }
        if s.hasPrefix("+") { s.removeFirst() }
        return Int32(s)
    }

    /// Red float syntax: optional sign, digits with `'` separators, `.` or `,` as the decimal mark,
    /// an optional exponent, and the special forms `1.#INF` and `1.#NaN`.
    static func parseFloat(_ t: [UInt8]) -> Double? {
        guard !t.isEmpty else { return nil }
        var s = String(decoding: t, as: UTF8.self)
        let low = s.lowercased()
        if low.hasSuffix(".#inf") {
            let head = low.dropLast(5)
            if head == "1" || head == "+1" { return .infinity }
            if head == "-1" { return -.infinity }
            return nil
        }
        if low.hasSuffix(".#nan") {
            let head = low.dropLast(5)
            return (head == "1" || head == "+1" || head == "-1") ? .nan : nil
        }
        var seenMark = false
        var seenExp = false
        var seenDigit = false
        var out = ""
        var prev: Character = " "
        for ch in s {
            switch ch {
            case "0"..."9":
                seenDigit = true
                out.append(ch)
            case "'":
                guard seenDigit, !seenExp else { return nil }
            case ".", ",":
                guard !seenMark, !seenExp else { return nil }
                seenMark = true
                if !seenDigit { out.append("0") }
                out.append(".")
            case "e", "E":
                guard seenDigit, !seenExp else { return nil }
                seenExp = true
                if out.hasSuffix(".") { out.append("0") }
                out.append("e")
            case "+", "-":
                guard out.isEmpty || prev == "e" || prev == "E" else { return nil }
                out.append(ch)
            default:
                return nil
            }
            prev = ch
        }
        guard seenDigit else { return nil }
        if out.hasSuffix(".") { out.append("0") }
        if out.hasSuffix("e") || out.hasSuffix("+") || out.hasSuffix("-") { return nil }
        s = out
        return Double(s)
    }

    /// `h:m`, `h:m:s`, `m:s.f`; returns seconds.
    static func parseTime(_ t: ArraySlice<UInt8>) -> Double? {
        var body = t
        var negative = false
        if let f = body.first, f == UInt8(ascii: "-") || f == UInt8(ascii: "+") {
            negative = f == UInt8(ascii: "-")
            body = body.dropFirst()
        }
        let parts = body.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        func int(_ p: ArraySlice<UInt8>) -> Double? {
            guard !p.isEmpty, p.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
            return Double(String(decoding: p, as: UTF8.self))
        }
        func secs(_ p: ArraySlice<UInt8>) -> Double? {
            guard !p.isEmpty, p.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: ",") })
            else { return nil }
            return parseFloat(Array(p))
        }
        var total: Double
        if parts.count == 3 {
            guard let h = int(parts[0]), let m = int(parts[1]), let s = secs(parts[2]) else { return nil }
            total = h * 3600 + m * 60 + s
        } else if parts[1].contains(UInt8(ascii: ".")) || parts[1].contains(UInt8(ascii: ",")) {
            guard let m = int(parts[0]), let s = secs(parts[1]) else { return nil }
            total = m * 60 + s
        } else {
            guard let h = int(parts[0]), let m = int(parts[1]) else { return nil }
            total = h * 3600 + m * 60
        }
        return negative ? -total : total
    }

    static func parseDate(_ t: [UInt8]) -> DateValue? {
        let n = t.count
        var i = 0
        func ch(_ s: Unicode.Scalar) -> UInt8 { UInt8(s.value) }
        func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
        func alpha(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        func readInt() -> (Int, Int)? {
            let s = i
            var v = 0
            while i < n && digit(t[i]) {
                v = v * 10 + Int(t[i] - 48)
                i += 1
                if i - s > 9 { return nil }
            }
            return i > s ? (v, i - s) : nil
        }

        guard let (a, alen) = readInt(), i < n else { return nil }
        var year = 0
        var month = 0
        var day = 0
        let sep = t[i]

        if sep == ch("T") {
            // compact ISO: yyyymmddT...
            guard alen == 8 else { return nil }
            year = a / 10000
            month = (a / 100) % 100
            day = a % 100
        } else {
            guard sep == ch("-") || sep == ch("/") else { return nil }
            i += 1
            guard i < n else { return nil }
            var b = 0
            var blen = 0
            var week = -1
            if alpha(t[i]) {
                let s = i
                while i < n && alpha(t[i]) { i += 1 }
                let name = String(decoding: t[s..<i], as: UTF8.self)
                if alen >= 3, name == "W" || name == "w", let (w, wlen) = readInt(), wlen == 2 {
                    week = w
                } else {
                    guard let m = DateMath.month(named: name) else { return nil }
                    b = m
                    blen = 2
                }
            } else {
                guard let (v, len) = readInt() else { return nil }
                b = v
                blen = len
            }

            if week >= 0 {
                // yyyy-Www[-d]
                var wd = 1
                if i < n && t[i] == sep {
                    i += 1
                    guard let (d, dlen) = readInt(), dlen == 1, d >= 1, d <= 7 else { return nil }
                    wd = d
                }
                guard week >= 1, week <= 53 else { return nil }
                let jan4 = DateMath.daysFromCivil(a, 1, 4)
                let jan4wd = DateMath.weekday(a, 1, 4)
                let days = jan4 - (jan4wd - 1) + (week - 1) * 7 + (wd - 1)
                (year, month, day) = DateMath.civilFromDays(days)
            } else if i < n && t[i] == sep {
                i += 1
                var negYear = false
                if alen < 3, i < n, t[i] == ch("-") {
                    negYear = true
                    i += 1
                }
                guard let (c, clen) = readInt() else { return nil }
                if alen >= 3 {
                    year = a
                    month = b
                    day = c
                } else {
                    day = a
                    month = b
                    year = negYear ? -c : c
                    // short yy forms (upstream: 0 <= year < 100 written with at most two digits)
                    if year >= 0, year < 100, clen <= 2 { year += year < 50 ? 2000 : 1900 }
                }
            } else if alen >= 3 && blen == 3 {
                // yyyy-ddd
                guard b >= 1, b <= (DateMath.isLeap(a) ? 366 : 365) else { return nil }
                (year, month, day) = DateMath.civilFromDays(DateMath.daysFromCivil(a, 1, 1) + b - 1)
            } else {
                return nil
            }
        }

        guard year >= -9999, year <= 9999, month >= 1, month <= 12, day >= 1, day <= DateMath.daysInMonth(year, month)
        else { return nil }
        if i == n { return DateValue(year: year, month: month, day: day) }

        // time of day
        guard t[i] == ch("/") || t[i] == ch("T") else { return nil }
        i += 1
        let ts = i
        while i < n && (digit(t[i]) || t[i] == ch(":") || t[i] == ch(".") || t[i] == ch(",")) { i += 1 }
        guard i > ts else { return nil }
        var time: Double
        let slice = t[ts..<i]
        if slice.contains(ch(":")) {
            guard let s = parseTime(slice) else { return nil }
            time = s
        } else {
            // compact: hhmm or hhmmss[.f]
            let whole = slice.prefix { digit($0) }
            guard whole.count == 4 || whole.count == 6 else { return nil }
            let d = whole.map { Int($0 - 48) }
            time = Double((d[0] * 10 + d[1]) * 3600 + (d[2] * 10 + d[3]) * 60)
            if whole.count == 6 { time += Double(d[4] * 10 + d[5]) }
            let rest = slice.dropFirst(whole.count)
            if !rest.isEmpty {
                guard let f = parseFloat([ch("0")] + Array(rest)) else { return nil }
                time += f
            }
        }
        guard time >= 0, time < 86400 else { return nil }

        // zone
        var zone = 0
        if i < n {
            if t[i] == ch("Z") {
                i += 1
            } else if t[i] == ch("+") || t[i] == ch("-") {
                let neg = t[i] == ch("-")
                i += 1
                guard let (h, hlen) = readInt() else { return nil }
                var hours = h
                var mins = 0
                if hlen == 4 {
                    hours = h / 100
                    mins = h % 100
                } else if i < n && t[i] == ch(":") {
                    i += 1
                    guard let (m, _) = readInt() else { return nil }
                    mins = m
                }
                guard hours <= 15, mins < 60 else { return nil }
                zone = hours * 60 + mins
                if neg { zone = -zone }
            }
        }
        guard i == n else { return nil }
        return DateValue(year: year, month: month, day: day, time: time, zone: zone)
    }
}
