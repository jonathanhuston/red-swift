import Testing
@testable import RedCore

/// Lexes `src` and molds the values back, space separated on one line.
private func remold(_ src: String) throws -> String {
    let buf = try Lexer.load(src)
    return Molder.mold(.block(Series(buf)), only: true, flat: true)
}

private func kinds(_ src: String) throws -> [TypeID] {
    try Lexer.load(src).cells.map { $0.type }
}

@Test func scalars() throws {
    #expect(try remold("1 -5 +7 1'000 2147483647") == "1 -5 7 1000 2147483647")
    #expect(try remold("2147483648") == "2147483648.0")
    #expect(try remold("1.5 .5 1e3 1.5E-3 1,5 -0.25") == "1.5 0.5 1000.0 0.0015 1.5 -0.25")
    #expect(try remold("1e16 1e15 0.00001 1e-7") == "1.0e16 1000000000000000.0 1.0e-5 1.0e-7")
    #expect(try remold("50% 1.5%") == "50% 1.5%")
    #expect(try remold("100x200 -1x-2") == "100x200 -1x-2")
    #expect(try remold("38.38.38 255.0.0.128") == "38.38.38 255.0.0.128")
    #expect(try remold("0:0:1.0 1:30 0:00:01.5 -0:5") == "0:00:01 1:30:00 0:00:01.5 -0:05:00")
    #expect(try remold("FFh 0Ah 7FFFFFFFh FFFFFFFFh") == "255 10 2147483647 -1")
    #expect(try remold(#"#"a" #"^/" #"^(41)" #"^-""#) == ##"#"a" #"^/" #"A" #"^-""##)
    #expect(try remold("(1.5, 2) (1, 2, 3)") == "(1.5, 2) (1, 2, 3)")
    #expect(try remold("1.#INF -1.#INF 1.#NaN") == "1.#INF -1.#INF 1.#NaN")
}

@Test func dates() throws {
    #expect(try remold("2-Dec-2026 2026-12-02 2/12/2026") == "2-Dec-2026 2-Dec-2026 2-Dec-2026")
    #expect(try remold("2-Dec-2026/10:00") == "2-Dec-2026/10:00:00")
    #expect(try remold("2026-12-02T10:00:00+01:00") == "2-Dec-2026/10:00:00+01:00")
    #expect(try kinds("1-Jan-2000 10:30") == [.date, .time])
}

@Test func words() throws {
    #expect(try kinds("a a: :a 'a /a #a") == [.word, .setWord, .getWord, .litWord, .refinement, .issue])
    #expect(try remold("a a: :a 'a /a #a") == "a a: :a 'a /a #a")
    #expect(try kinds("+ - * / // % = <> == =? < > <= >= << >> >>> ** ->") == Array(repeating: .word, count: 19))
    #expect(try remold("a - 1 a -1") == "a - 1 a -1")
    #expect(try kinds("a - 1 a -1") == [.word, .word, .integer, .word, .integer])
    #expect(try remold("q' --test-- empty? to-set-word") == "q' --test-- empty? to-set-word")
    #expect(try kinds("Red [Title: {x}]") == [.word, .block])
}

@Test func paths() throws {
    #expect(try kinds("a/b a/b: :a/b 'a/b") == [.path, .setPath, .getPath, .litPath])
    #expect(try remold("board/:row/:col: player") == "board/:row/:col: player")
    #expect(try remold("a/1/(x + 1) pos/-1 obj/\"s\"") == "a/1/(x + 1) pos/-1 obj/\"s\"")
    #expect(try remold("append/only copy/part/deep f/:ref") == "append/only copy/part/deep f/:ref")
    #expect(try remold("now/time random/seed now/precise") == "now/time random/seed now/precise")
}

@Test func strings() throws {
    #expect(try remold(#""abc" "a^/b" "say ^"hi^"" {multi {nested} brace}"#)
        == #""abc" "a^/b" {say "hi"} "multi {nested} brace""#)
    #expect(try remold("%file.red %\"with space\" http://x.com/a?b=1 a@b.c @ref <a href=\"x\">")
        == "%file.red %with%20space http://x.com/a?b=1 a@b.c @ref <a href=\"x\">")
    #expect(try remold("%{raw ^ text}% %%{a}%b}%%") == #""raw ^^ text" "a}%b""#)
    #expect(try remold("#{DEADBEEF} 2#{00001111} 64#{QUJD}") == "#{DEADBEEF} #{0F} #{414243}")
    #expect(try remold("\"tab^-here^(esc)^M\"") == #""tab^-here^[^M""#)
}

@Test func containers() throws {
    #expect(try remold("[a [b (c d)] []]") == "[a [b (c d)] []]")
    #expect(try remold("#[a: 1 b: 2]") == "#[a: 1 b: 2]")
    #expect(try remold("#(true) #(none) #(integer!)") == "true none integer!")
    #expect(try remold("a ; comment\nb") == "a b")
    #expect(try remold("$1.50 -$2 USD$1'000.00") == "$1.50 -$2.00 USD$1000.00")
}

@Test func newLineMarkers() throws {
    let src = "[\n    a\n    b [\n        c\n    ]\n]"
    let buf = try Lexer.load(src)
    #expect(Molder.mold(buf.cells[0]) == src)
    #expect(Molder.mold(try Lexer.load("[a\n b]").cells[0]) == "[a\nb]")
}

@Test func errors() throws {
    func err(_ s: String) -> LexError? {
        do {
            _ = try Lexer.load(s)
            return nil
        } catch {
            return error
        }
    }
    #expect(err("[a b")?.kind == .missing)
    #expect(err("[a b")?.what == "]")
    #expect(err("a ]")?.what == "[")
    #expect(err("\"abc")?.what == "\"")
    #expect(err("12abc")?.what == "integer!")
    #expect(err("1-2")?.what == "date!")
    #expect(err("a/b:c")?.kind == .invalid)
    #expect(err("\n\n 1.2.300")?.line == 3)
}
