import Foundation

/// What a piece of source text is, for colouring. The categories follow the TextMate grammar of
/// Red's VS Code extension, folded into the handful of colours a terminal has.
public nonisolated enum SyntaxKind: Sendable, Equatable {
    case plain, comment, string, link, number, constant
    case setWord, getWord, litWord, refinement
    case function, datatype, header, bracket, error
}

/// A coloured span, in Unicode-scalar offsets into the text.
public nonisolated struct SyntaxToken: Sendable, Equatable {
    public let start: Int
    public let end: Int
    public let kind: SyntaxKind
}

/// The words the console knows to be functions, constants or datatypes right now (lower-case
/// spellings). A snapshot, so the terminal thread can colour without touching the interpreter.
public nonisolated struct WordClasses: Sendable {
    public var functions: Set<String>
    public var constants: Set<String>
    public var datatypes: Set<String>

    public init(functions: Set<String>, constants: Set<String>, datatypes: Set<String>) {
        self.functions = functions
        self.constants = constants
        self.datatypes = datatypes
    }

    /// What can be said without an interpreter.
    public static let basic = WordClasses(
        functions: [], constants: ["true", "false", "on", "off", "yes", "no", "none"], datatypes: [])
}

/// Splits Red source into coloured spans. Unlike the real lexer it never fails: half-typed
/// input (an open string, a missing bracket) is coloured as far as it goes.
public nonisolated enum SyntaxHighlighter {
    public static func tokens(_ text: String, words: WordClasses = .basic) -> [SyntaxToken] {
        var scanner = Scanner(Array(text.unicodeScalars), words)
        scanner.run()
        return scanner.out
    }

    /// `line` with terminal colour codes around its pieces. `context` is the input typed on
    /// earlier lines of the same expression, so an open string or bracket carries over.
    public static func paint(_ line: String, after context: String = "", words: WordClasses = .basic) -> String {
        let scalars = Array(line.unicodeScalars)
        let base = context.isEmpty ? 0 : context.unicodeScalars.count + 1
        let all = tokens(context.isEmpty ? line : context + "\n" + line, words: words)
        var out = String.UnicodeScalarView()
        var pos = 0
        for t in all where t.end > base {
            guard let code = colour(t.kind) else { continue }
            let from = Swift.max(t.start, base) - base
            let to = t.end - base
            guard from >= pos, to <= scalars.count, from < to else { continue }
            out.append(contentsOf: scalars[pos..<from])
            out.append(contentsOf: "\u{1B}[\(code)m".unicodeScalars)
            out.append(contentsOf: scalars[from..<to])
            out.append(contentsOf: "\u{1B}[0m".unicodeScalars)
            pos = to
        }
        out.append(contentsOf: scalars[pos...])
        return String(out)
    }

    /// The terminal's own palette (so the user's theme decides the actual shades), using only
    /// the eight basic colours: the "bright" ones are greys in some popular themes.
    static func colour(_ kind: SyntaxKind) -> String? {
        switch kind {
        case .plain, .bracket: return nil
        case .comment: return "2"  // faint
        case .string: return "32"
        case .link: return "32;4"
        case .number, .constant, .litWord: return "35"
        case .setWord: return "33"
        case .getWord, .refinement: return "36"
        case .function, .datatype: return "34"
        case .header: return "1"
        case .error: return "31"
        }
    }
}

private nonisolated struct Scanner {
    let s: [Unicode.Scalar]
    let words: WordClasses
    var i = 0
    var out: [SyntaxToken] = []
    /// The closing brackets still owed, innermost last.
    var open: [Unicode.Scalar] = []
    /// A `comment [...]` in progress: its first token and the bracket depth it ends at.
    var commentBlock: (token: Int, depth: Int)?

    init(_ s: [Unicode.Scalar], _ words: WordClasses) {
        self.s = s
        self.words = words
    }

    func at(_ p: Int) -> Unicode.Scalar { p < s.count ? s[p] : "\0" }

    static func isBlank(_ c: Unicode.Scalar) -> Bool {
        switch c {
        case " ", "\t", "\n", "\r": return true
        default: return c.value >= 0x85 && Lexer.isUnicodeBlank(c.value)
        }
    }

    static func isDelimiter(_ c: Unicode.Scalar) -> Bool {
        switch c {
        case "[", "]", "(", ")", "{", "}", "\"", ";": return true
        default: return isBlank(c)
        }
    }

    mutating func emit(_ start: Int, _ kind: SyntaxKind) {
        out.append(SyntaxToken(start: start, end: i, kind: kind))
    }

    mutating func run() {
        while i < s.count {
            let c = s[i]
            if Scanner.isBlank(c) {
                i += 1
                continue
            }
            let start = i
            switch c {
            case ";":
                while i < s.count, s[i] != "\n" { i += 1 }
                emit(start, .comment)
            case "[", "(":
                open.append(c == "[" ? "]" : ")")
                i += 1
                emit(start, .bracket)
            case "]", ")":
                i += 1
                if open.last == c {
                    open.removeLast()
                    emit(start, .bracket)
                    if let block = commentBlock, open.count == block.depth { closeComment(block.token) }
                } else {
                    emit(start, .error)
                }
            case "}":
                i += 1
                emit(start, .error)
            case "\"":
                quoted()
                emit(start, .string)
            case "{":
                braces()
                emit(start, .string)
            case "#":
                switch at(i + 1) {
                case "\"":
                    i += 1
                    quoted()
                    emit(start, .string)
                case "{":
                    binary()
                    emit(start, .string)
                case "(", "[":
                    open.append(at(i + 1) == "[" ? "]" : ")")
                    i += 2
                    emit(start, .bracket)
                default:
                    token()
                    emit(start, i - start > 1 ? .string : .plain)
                }
            case "%":
                var run = i
                while at(run) == "%" { run += 1 }
                if at(i + 1) == "\"" {
                    i += 1
                    quoted()
                    emit(start, .link)
                } else if at(run) == "{" {
                    raw(marks: run - i)
                    emit(start, .string)
                } else {
                    token()
                    emit(start, i - start > 1 ? .link : .plain)
                }
            case "<":
                if tag() {
                    emit(start, .string)
                } else {
                    token()
                    classify(start)
                }
            case "@":
                token()
                emit(start, i - start > 1 ? .string : .plain)
            default:
                token()
                classify(start)
            }
        }
        if let block = commentBlock { closeComment(block.token) }
    }

    /// Folds everything from a `comment [` on into one comment span.
    mutating func closeComment(_ first: Int) {
        guard first < out.count, let last = out.last else { return }
        let span = SyntaxToken(start: out[first].start, end: last.end, kind: .comment)
        out.removeSubrange(first...)
        out.append(span)
        commentBlock = nil
    }

    // MARK: Pieces with their own ends

    /// A `"..."` piece, from its opening quote; it cannot run past the end of its line.
    mutating func quoted() {
        i += 1
        while i < s.count {
            let c = s[i]
            if c == "\n" { return }
            if c == "^" {
                i += 2
            } else {
                i += 1
                if c == "\"" { break }
            }
        }
        i = Swift.min(i, s.count)
    }

    /// A `{...}` string, which nests and may span lines.
    mutating func braces() {
        var depth = 0
        while i < s.count {
            let c = s[i]
            if c == "^" {
                i += 2
                continue
            }
            i += 1
            if c == "{" { depth += 1 }
            if c == "}" {
                depth -= 1
                if depth == 0 { break }
            }
        }
        i = Swift.min(i, s.count)
    }

    /// `#{...}`, from the `#`.
    mutating func binary() {
        while i < s.count, s[i] != "}" { i += 1 }
        if i < s.count { i += 1 }
    }

    /// A raw string `%{...}%` (with as many `%` at the end as at the start).
    mutating func raw(marks: Int) {
        i += marks + 1
        while i < s.count {
            if s[i] == "}" {
                var k = 0
                while k < marks, at(i + 1 + k) == "%" { k += 1 }
                if k == marks {
                    i += 1 + marks
                    return
                }
            }
            i += 1
        }
    }

    /// `<tag ...>`: a `<` that starts a name and is closed on the same line. Anything else
    /// starting with `<` is an operator word.
    mutating func tag() -> Bool {
        let first = at(i + 1)
        guard first.properties.isAlphabetic || first == "/" || first == "!" || first == "?" else { return false }
        var p = i + 1
        var quote: Unicode.Scalar?
        while p < s.count, s[p] != "\n" {
            let c = s[p]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ">" {
                i = p + 1
                return true
            }
            p += 1
        }
        return false
    }

    /// Everything up to the next delimiter.
    mutating func token() {
        i += 1
        while i < s.count, !Scanner.isDelimiter(s[i]) { i += 1 }
    }

    // MARK: Telling tokens apart

    mutating func classify(_ start: Int) {
        let piece = s[start..<i]
        var view = String.UnicodeScalarView()
        view.append(contentsOf: piece)
        let text = String(view)
        let first = piece[start]
        let second = piece.count > 1 ? piece[start + 1] : "\0"

        // 64#{...}: the base prefix of a binary
        if s[i - 1] == "#", at(i) == "{", piece.dropLast().allSatisfy({ ("0"..."9").contains($0) }), piece.count > 1 {
            binary()
            return emit(start, .string)
        }
        if text == "," { return emit(start, .error) }
        if first == ":", piece.count > 1 { return emit(start, .getWord) }
        if first == "'", piece.count > 1 { return emit(start, .litWord) }
        if first == "/" { return emit(start, piece.count > 1 && second != "/" ? .refinement : .plain) }
        if let at = piece.firstIndex(of: "@"), at > start { return emit(start, .link) }
        if text.contains("://") { return emit(start, .link) }
        if Scanner.looksNumeric(piece) { return emit(start, .number) }
        if let colon = piece.firstIndex(of: ":"), colon > start, colon < i - 1,
            piece[start..<colon].allSatisfy({ $0.properties.isAlphabetic || $0 == "+" || $0 == "-" || $0 == "." })
        {
            return emit(start, .link)  // scheme:rest
        }
        if text.wholeMatch(of: #/[+-]?[A-Za-z]{0,3}\$[0-9].*/#) != nil { return emit(start, .number) }
        if piece.last == ":" { return emit(start, .setWord) }

        if text == "Red" || text == "Red/System" {
            var p = i
            while p < s.count, Scanner.isBlank(s[p]) { p += 1 }
            if at(p) == "[" { return emit(start, .header) }
        }
        if text.lowercased() == "comment" {
            var p = i
            while p < s.count, Scanner.isBlank(s[p]) { p += 1 }
            if at(p) == "{" {
                i = p
                braces()
                return emit(start, .comment)
            }
            if at(p) == "[", commentBlock == nil { commentBlock = (out.count, open.count) }
        }

        // a word, or a path: the head by what it is bound to, each /part after it as a refinement
        let end = i
        var from = start
        var p = start
        while p <= end {
            if p == end || s[p] == "/" {
                if p > from || from > start {
                    let saved = i
                    i = p
                    if from == start {
                        var head = String.UnicodeScalarView()
                        head.append(contentsOf: s[from..<p])
                        emit(from, word(String(head)))
                    } else {
                        emit(from - 1, .refinement)
                    }
                    i = saved
                }
                from = p + 1
            }
            p += 1
        }
    }

    func word(_ text: String) -> SyntaxKind {
        let lower = text.lowercased()
        if words.constants.contains(lower) { return .constant }
        if words.functions.contains(lower) { return .function }
        if words.datatypes.contains(lower) || (lower.count > 1 && lower.hasSuffix("!")) { return .datatype }
        return .plain
    }

    static func looksNumeric(_ piece: ArraySlice<Unicode.Scalar>) -> Bool {
        func digit(_ k: Int) -> Bool {
            let p = piece.startIndex + k
            return p < piece.endIndex && ("0"..."9").contains(piece[p])
        }
        guard let first = piece.first else { return false }
        if digit(0) { return true }
        if first == "+" || first == "-" {
            if digit(1) { return true }
            if piece.count > 2, piece[piece.startIndex + 1] == ".", digit(2) { return true }
        }
        if first == ".", digit(1) { return true }
        // hexadecimal: FFh
        if piece.count > 2, piece.last == "h",
            piece.dropLast().allSatisfy({ ("0"..."9").contains($0) || ("A"..."F").contains($0) })
        {
            return true
        }
        return false
    }
}
