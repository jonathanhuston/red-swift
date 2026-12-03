import Foundation
import Testing
@testable import RedCore

/// Evaluates code in a fresh interpreter and returns the molded result (or the error text).
private func red(_ code: String) -> String {
    let I = Interpreter.booted()
    var printed = ""
    I.output = { printed += $0 }
    switch I.execute(code) {
    case .value(let v): return printed + Molder.mold(v)
    case .failed(let text): return printed + text
    case .quit(let n): return "quit \(n)"
    case .halted: return "halted"
    }
}

@Test func environmentBootsCleanly() {
    let I = Interpreter.booted()
    #expect(I.bootProblems.isEmpty, "\(I.bootProblems.joined(separator: "\n"))")
}

@Test func infixIsLeftToRightWithNoPrecedence() {
    #expect(red("1 + 2 * 3") == "9")
    #expect(red("add 1 2 * 3") == "7")
    #expect(red("1 + add 2 3 * 4") == "15")
    #expect(red("not 1 = 2") == "true")
}

@Test func integerDivisionAndOverflow() {
    #expect(red("7 / 8") == "0.875")
    #expect(red("8 / 4") == "2")
    #expect(red("2147483647 + 1") == "2147483648.0")
    #expect(red("7 % 3") == "1")
    #expect(red("-7 // 3") == "2")
}

@Test func functionsAndLocals() {
    #expect(red("f: func [x] [x * 2] f 21") == "42")
    #expect(red("g: function [n] [if n < 2 [return 1] n * g n - 1] g 10") == "3628800")
    #expect(red("x: 1 f: function [] [x: 2] f x") == "1")
    #expect(red("x: 1 f: function [/extern x] [x: 2] f x") == "2")
    #expect(red("f: func [a /b c] [either b [a + c] [a]] reduce [f 1 f/b 1 2]") == "[1 3]")
    #expect(red("f: does [1] f + 2") == "3")
}

@Test func pathsReadAndWrite() {
    #expect(red(#"b: [["" ""] ["" ""]] r: 2 c: 1 b/:r/:c: "X" b"#) == #"[["" ""] ["X" ""]]"#)
    #expect(red("o: make object! [a: 1 b: does [a + 1]] o/a: 5 o/b") == "6")
    #expect(red("p: 1x2 p/x: 9 p") == "9x2")
    #expect(red("b: [a 1 b 2] b/b") == "2")
    #expect(red("b: [1 2 3] reduce [b/1 b/5 pick b 2]") == "[1 none 2]")
}

@Test func controlFlow() {
    #expect(red("r: copy [] repeat i 3 [append r i] r") == "[1 2 3]")
    #expect(red("r: 0 foreach [a b] [1 2 3 4] [r: r + (a * b)] r") == "14")
    #expect(red("catch [throw 42]") == "42")
    #expect(red("catch/name [throw/name 1 'a] 'a") == "1")
    #expect(red("f: does [loop 3 [return 7]] f") == "7")
    #expect(red("i: 0 while [i < 5] [i: i + 1 if i = 3 [break]] i") == "3")
    #expect(red("case [1 > 2 [1] true [2]]") == "2")
    #expect(red("switch 2 [1 [10] 2 [20]]") == "20")
}

@Test func errorsLookLikeRed() {
    #expect(red("undefined-word") == "*** Script Error: undefined-word has no value\n*** Near : undefined-word")
    #expect(red("1 / 0").hasPrefix("*** Math Error: attempt to divide by zero\n*** Where: /"))
    #expect(red("error? try [1 / 0]") == "true")
    #expect(red("e: try [1 / 0] e/id") == "zero-divide")
    #expect(red("break").hasPrefix("*** Throw Error: no loop to break"))
    #expect(red("f: func [a] [a] f").contains("f is missing its a argument"))
}

@Test func seriesBasics() {
    #expect(red("a: [1 2] append a 3 a") == "[1 2 3]")
    #expect(red("copy/part \"hello\" 2") == "\"he\"")
    #expect(red("find [1 2 3] 2") == "[2 3]")
    #expect(red("sort [3 1 2]") == "[1 2 3]")
    #expect(red("sort/compare [1 3 2] func [a b] [a > b]") == "[3 2 1]")
    #expect(red(#"rejoin ["a" 1 "b"]"#) == #""a1b""#)
    #expect(red("to-set-word \"square1:\"") == "square1:")
    #expect(red("insert next [1 3] 2") == "[3]")
    #expect(red("b: [1 2 3] take b b") == "[2 3]")
    #expect(red("length? skip [1 2 3] 1") == "2")
    #expect(red("append/dup copy [] 1 3") == "[1 1 1]")
}

@Test func printing() {
    #expect(red(#"print ["a" 1 + 1] 0"#) == "a 2\n0")
    #expect(red("prin 1 prin 2 0") == "120")
    #expect(red("probe [a b]") == "[a b]\n[a b]")
}

/// The tic-tac-toe sample's AI, run without its GUI (the functions above its `init-ttt`).
@Test(.enabled(if: FileManager.default.fileExists(atPath: redCheckout + "/../tictactoe-red/tictactoe.red")))
func ticTacToeAIPlaysSensibly() throws {
    let text = try String(contentsOfFile: redCheckout + "/../tictactoe-red/tictactoe.red", encoding: .utf8)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let core = lines[7..<152].joined(separator: "\n")
    let I = Interpreter.booted()
    guard case .value = I.execute(core) else {
        Issue.record("the game's definitions did not load")
        return
    }
    func eval(_ code: String) -> String {
        if case .value(let v) = I.execute(code) { return Molder.mold(v) }
        return "error"
    }
    // X threatens to complete the top row: O must take square 3
    #expect(eval(#"first minimax [["X" "X" ""] ["" "O" ""] ["" "" ""]] "O" 3"#) == "3")
    // O can win at square 3 and should prefer that to blocking
    #expect(eval(#"first minimax [["O" "O" ""] ["X" "X" ""] ["" "" ""]] "O" 4"#) == "3")
    #expect(eval(#"winner? [["X" "X" "X"] ["" "O" ""] ["" "" ""]] "X""#) == "[1 2 3]")
    #expect(eval(#"find-empty-squares [["X" "" ""] ["" "O" ""] ["" "" ""]]"#) == "[2 3 4 6 7 8 9]")
}

/// The Othello sample's rules and AI, run without its window (everything above "; ---- main ----").
@Test(.enabled(if: FileManager.default.fileExists(atPath: redCheckout + "/../othello/othello.red")))
func othelloPlaysAFullGameHeadlessly() throws {
    let text = try String(contentsOfFile: redCheckout + "/../othello/othello.red", encoding: .utf8)
    guard let marker = text.range(of: "; ---- main ----") else {
        Issue.record("main marker not found")
        return
    }
    let I = Interpreter.booted()
    var printed = ""
    I.output = { printed += $0 }
    // as in the game's own notes: `do` the text, header included (the word Red is a colour)
    I.setGlobal("src", .str(String(text[..<marker.lowerBound])))
    guard case .value = I.execute("do src") else {
        Issue.record("the game's definitions did not load")
        return
    }
    func eval(_ code: String) -> String {
        switch I.execute(code) {
        case .value(let v): return Molder.mold(v)
        case .failed(let e): return e
        default: return "stopped"
        }
    }
    #expect(eval("valid-moves INIT-BOARD 1") == "[20 27 38 45]")
    #expect(eval("flips-for INIT-BOARD 1 20") == "[28]")
    let game = """
        THINK-TIME: 0:0:0.01 MOVE-DELAY: 0:0:0 PASS-DELAY: 0:0:0
        kinds/kind-1: "Computer" kinds/kind-2: "Computer"
        random/seed 42 new-game n: 0
        until [resume-at: now/precise - 0:0:1 tick n: n + 1 any [status/over? n > 300]]
        reduce [status/over? status/count-1 + status/count-2 + count-stones board/square 3 n <= 300]
        """
    #expect(eval(game) == "[true 64 true]")
    #expect(eval("find status/text \"wins\"") != "none" || eval("find status/text \"tie\"") != "none")
}
