import Testing

@testable import RedCore

/// The non-blank pieces of a line and what the highlighter takes each for.
private func kinds(_ text: String, _ words: WordClasses = .basic) -> [String] {
    let scalars = Array(text.unicodeScalars)
    return SyntaxHighlighter.tokens(text, words: words).map { t in
        var piece = String.UnicodeScalarView()
        piece.append(contentsOf: scalars[t.start..<t.end])
        return "\(String(piece))=\(t.kind)"
    }
}

private let sample = WordClasses(
    functions: ["print", "append", "func", "length?"], constants: ["true", "false", "none"], datatypes: ["integer!", "number!"])

@Test func wordFormsAreToldApart() {
    #expect(kinds("foo: :bar 'baz /only qux") == ["foo:=setWord", ":bar=getWord", "'baz=litWord", "/only=refinement", "qux=plain"])
    #expect(kinds("obj/field: 1") == ["obj/field:=setWord", "1=number"])
    #expect(kinds(":obj/x 'a/b") == [":obj/x=getWord", "'a/b=litWord"])
}

@Test func numbersOfEveryShape() {
    for n in ["42", "-3.5", "+7", "50%", "3x4", "1.2.3", "12:30", "1-Jan-2020", "1/2/2020", "$10", "USD$1.50", "-$5", "FFh", "1e3", ".5", "1,5", "1'000"] {
        #expect(kinds(n) == ["\(n)=number"], "\(n)")
    }
    // words that merely look a little like numbers
    #expect(kinds("- + h x1") == ["-=plain", "+=plain", "h=plain", "x1=plain"])
}

@Test func stringsAndTheirRelatives() {
    #expect(kinds(#""a ^" b" x"#) == [#""a ^" b"=string"#, "x=plain"])
    #expect(kinds("{multi {nested} line} x") == ["{multi {nested} line}=string", "x=plain"])
    #expect(kinds("{a ^} b} x") == ["{a ^} b}=string", "x=plain"])
    #expect(kinds(#"#"a" #"^/""#) == [#"#"a"=string"#, #"#"^/"=string"#])
    #expect(kinds("%{raw } text}% x") == ["%{raw } text}%=string", "x=plain"])
    #expect(kinds("#{DEADBEEF} 64#{aGk=} 2#{0101}") == ["#{DEADBEEF}=string", "64#{aGk=}=string", "2#{0101}=string"])
    #expect(kinds("#issue <a href=\"x\"> @ref") == ["#issue=string", "<a href=\"x\">=string", "@ref=string"])
}

@Test func unfinishedInputIsColouredNotRejected() {
    #expect(kinds(#"print "abc"#) == ["print=plain", #""abc=string"#])
    #expect(kinds("x: {abc") == ["x:=setWord", "{abc=string"])
    #expect(kinds("#{DE") == ["#{DE=string"])
    #expect(kinds(#"%"a b"#) == [#"%"a b=link"#])
    #expect(kinds("[a (b") == ["[=bracket", "a=plain", "(=bracket", "b=plain"])
}

@Test func filesUrlsAndEmails() {
    #expect(kinds(#"%file.red %"a b.txt" %dir/sub/"#) == ["%file.red=link", #"%"a b.txt"=link"#, "%dir/sub/=link"])
    #expect(kinds("http://red-lang.org/a?b=1 mailto:x@y.z") == ["http://red-lang.org/a?b=1=link", "mailto:x@y.z=link"])
    #expect(kinds("someone@example.com") == ["someone@example.com=link"])
    // a lone % is the remainder operator
    #expect(kinds("7 % 2") == ["7=number", "%=plain", "2=number"])
}

@Test func comments() {
    #expect(kinds("x ; the rest [of it") == ["x=plain", "; the rest [of it=comment"])
    #expect(kinds("a ; one\nb") == ["a=plain", "; one=comment", "b=plain"])
    #expect(kinds("comment {not {code} here} y") == ["comment {not {code} here}=comment", "y=plain"])
    #expect(kinds("comment [a [b] \"]\" c] y") == ["comment [a [b] \"]\" c]=comment", "y=plain"])
    // `comment` used as an ordinary word stays a word
    #expect(kinds("comment 5") == ["comment=plain", "5=number"])
}

@Test func wordsAreColouredByWhatTheyAreBoundTo() {
    #expect(
        kinds("print true integer! none foo PRINT", sample)
            == ["print=function", "true=constant", "integer!=datatype", "none=constant", "foo=plain", "PRINT=function"])
    // a word ending in ! reads as a datatype even before it is defined
    #expect(kinds("thing!", sample) == ["thing!=datatype"])
    #expect(kinds("append/only x length? y", sample) == ["append=function", "/only=refinement", "x=plain", "length?=function", "y=plain"])
    #expect(kinds("system/view/metrics", sample) == ["system=plain", "/view=refinement", "/metrics=refinement"])
    #expect(kinds("b/1", sample) == ["b=plain", "/1=refinement"])
}

@Test func operatorsAreNotMistakenForOtherThings() {
    #expect(kinds("a < b") == ["a=plain", "<=plain", "b=plain"])
    #expect(kinds("a <= b <> c << d") == ["a=plain", "<==plain", "b=plain", "<>=plain", "c=plain", "<<=plain", "d=plain"])
    #expect(kinds("1 / 2 // 3") == ["1=number", "/=plain", "2=number", "//=plain", "3=number"])
    #expect(kinds("a: b") == ["a:=setWord", "b=plain"])
}

@Test func bracketsAndStrayClosers() {
    #expect(kinds("[a (b)]") == ["[=bracket", "a=plain", "(=bracket", "b=plain", ")=bracket", "]=bracket"])
    #expect(kinds("[a] ]") == ["[=bracket", "a=plain", "]=bracket", "]=error"])
    #expect(kinds("(a]") == ["(=bracket", "a=plain", "]=error"])
    #expect(kinds("a }") == ["a=plain", "}=error"])
    #expect(kinds("#(a: 1)") == ["#(=bracket", "a:=setWord", "1=number", ")=bracket"])
    #expect(kinds("#[true]", sample) == ["#[=bracket", "true=constant", "]=bracket"])
    #expect(kinds("a , b") == ["a=plain", ",=error", "b=plain"])
}

@Test func scriptHeader() {
    #expect(kinds("Red [title: \"x\"]") == ["Red=header", "[=bracket", "title:=setWord", "\"x\"=string", "]=bracket"])
    #expect(kinds("Red/System []") == ["Red/System=header", "[=bracket", "]=bracket"])
    // not a header without its block
    #expect(kinds("Red 1") == ["Red=plain", "1=number"])
}

@Test func offsetsCountCharactersNotBytes() {
    #expect(kinds(#""héllo" π: 3 "😀" x"#) == [#""héllo"=string"#, "π:=setWord", "3=number", #""😀"=string"#, "x=plain"])
}

@Test func paintingWrapsPiecesInTerminalColours() {
    let esc = "\u{1B}["
    #expect(SyntaxHighlighter.paint("plain words only") == "plain words only")
    #expect(SyntaxHighlighter.paint(#"print "hi" ; c"#, words: sample) == "\(esc)34mprint\(esc)0m \(esc)32m\"hi\"\(esc)0m \(esc)2m; c\(esc)0m")
    #expect(SyntaxHighlighter.paint("x: 5") == "\(esc)33mx:\(esc)0m \(esc)35m5\(esc)0m")
    // stripping the colour codes gives back exactly what was typed
    let line = #"foo: func [a /local b][append/only a %f.red] ; "q" {"#
    let painted = SyntaxHighlighter.paint(line, words: sample)
    #expect(painted.replacing(/\u{1B}\[[0-9;]*m/, with: "") == line)
    #expect(painted != line)
}

@Test func aContinuationLineKnowsWhatIsStillOpen() {
    let esc = "\u{1B}["
    // the second line of a two-line string is all string
    #expect(SyntaxHighlighter.paint("still inside} x", after: "s: {open") == "\(esc)32mstill inside}\(esc)0m x")
    // a closing bracket that matches one on an earlier line is not an error
    #expect(SyntaxHighlighter.paint("]", after: "b: [1 2") == "]")
    #expect(SyntaxHighlighter.paint("]") == "\(esc)31m]\(esc)0m")
}
