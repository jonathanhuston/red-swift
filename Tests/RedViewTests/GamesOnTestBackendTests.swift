import Foundation
import Testing
@testable import RedCore
@testable import RedView

nonisolated let samplesRoot: String = {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().path
}()

/// An interpreter with Red's View module loaded on the headless test backend.
private func viewInterpreter() -> (Interpreter, () -> String) {
    let I = Interpreter.booted()
    var printed = ""
    I.output = { printed += $0 }
    ViewBoot.boot(I, engine: "test")
    return (I, { printed })
}

private func eval(_ I: Interpreter, _ code: String) -> String {
    switch I.execute(code) {
    case .value(let v): return Molder.mold(v)
    case .failed(let e): return e
    default: return "stopped"
    }
}

@Test func viewModuleBootsOnTheTestBackend() {
    let (I, _) = viewInterpreter()
    #expect(I.bootProblems.isEmpty, "\(I.bootProblems.joined(separator: "\n"))")
    #expect(eval(I, "object? system/view/VID") == "true")
    #expect(eval(I, "w: layout [text {Hello} button {OK} [] return field 120] reduce [w/type length? w/pane]") == "[window 3]")
    #expect(eval(I, "w/pane/1/offset") == "10x10")
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: samplesRoot + "/tictactoe-red/tictactoe.red")))
func ticTacToeWindowBuildsAndPlays() throws {
    let text = try String(contentsOfFile: samplesRoot + "/tictactoe-red/tictactoe.red", encoding: .utf8)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    let (I, _) = viewInterpreter()
    // everything except the final game loop, which would open the window
    guard case .value = I.execute(lines[7..<222].joined(separator: "\n")) else {
        Issue.record("definitions did not load")
        return
    }
    _ = eval(I, "board: copy/deep empty-board player: FIRST-PLAYER count: 0 ttt: layout init-ttt")
    #expect(eval(I, "reduce [ttt/text length? ttt/pane dialogue/text]") == #"["Tic Tac Toe" 13 "Player O's turn"]"#)
    // the nine squares form a 3x3 grid of 100x100 buttons
    #expect(eval(I, "reduce [square1/offset square5/offset square9/offset square5/size]") == "[10x50 120x160 230x270 100x100]")
    _ = eval(I, "do-actor square5 none 'click")
    #expect(eval(I, "reduce [square5/text board/2/2 dialogue/text count]") == #"["O" "O" "Player X's turn" 1]"#)
    // O completes the middle row
    _ = eval(I, "foreach s reduce [square1 square4 square2 square6] [do-actor s none 'click]")
    #expect(eval(I, "reduce [dialogue/text again/enabled? square4/font/color computer-move/enabled?]") == #"["Player O won!" true 255.0.0 false]"#)
    // clicks after the game is over are ignored
    _ = eval(I, "do-actor square9 none 'click")
    #expect(eval(I, "square9/text") == #""""#)
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: samplesRoot + "/othello/othello.red")))
func othelloWindowBuildsAndReacts() throws {
    let text = try String(contentsOfFile: samplesRoot + "/othello/othello.red", encoding: .utf8)
    guard let marker = text.range(of: "; ---- main ----") else { return }
    let (I, _) = viewInterpreter()
    I.setGlobal("src", .str(String(text[..<marker.lowerBound])))
    guard case .value = I.execute("do src") else {
        Issue.record("definitions did not load")
        return
    }
    _ = eval(I, """
        new-game win: layout init-window
        bases: copy [] foreach f win/pane [if all [f/type = 'base f/size = as-pair SQUARE-SIZE SQUARE-SIZE] [append bases f]]
        """)
    #expect(eval(I, "reduce [win/text length? bases win/pane/1/text win/pane/2/text win/pane/3/text]")
        == #"["Othello" 64 "White's turn" "White: 2" "Red: 2"]"#)
    // the four starting stones are drawn; an empty square has an empty draw block
    #expect(eval(I, "reduce [empty? bases/1/draw bases/28/draw/7 bases/29/draw/7]") == "[true circle circle]")
    #expect(eval(I, "bases/28/draw/4") == "225.45.45")
    // White clicks square 20, which flips the red stone on 28
    _ = eval(I, "do-actor bases/20 none 'down")
    #expect(eval(I, "reduce [win/pane/2/text win/pane/3/text bases/28/draw/4 win/pane/1/text]")
        == #"["White: 4" "Red: 1" 240.240.240 "Red is thinking..."]"#)
    // the button row follows the `kinds` reactor
    _ = eval(I, "btns: copy [] foreach f win/pane [if all [f/type = 'base f/size/y = 36] [append btns f]] do-actor btns/1 none 'down")
    #expect(eval(I, "reduce [length? btns btns/1/text btns/3/rate]") == #"[4 "White: Computer" 10]"#)
}
