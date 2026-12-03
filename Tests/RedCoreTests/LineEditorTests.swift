import Testing

@testable import RedCore

/// A terminal just big enough to check the editor against: it keeps a grid of cells and a
/// cursor, and understands the handful of control sequences the editor writes.
private final class Screen {
    let columns: Int
    var rows: [[Character?]] = [[]]
    var row = 0
    var col = 0
    var unknown: [String] = []

    init(columns: Int) { self.columns = columns }

    func feed(_ text: String) {
        var chars = Array(text)[...]
        while let c = chars.popFirst() {
            if c == "\u{1B}" {
                guard chars.popFirst() == "[" else {
                    unknown.append("ESC without [")
                    continue
                }
                var params = ""
                while let p = chars.first, p.isNumber || p == ";" || p == "?" {
                    params.append(p)
                    chars.removeFirst()
                }
                let final = chars.popFirst() ?? "?"
                let n = Int(params) ?? 1
                switch final {
                case "A": row = max(0, row - n)
                case "B": move(toRow: row + n)
                case "C": col = min(columns - 1, min(col, columns - 1) + n)
                case "D": col = max(0, min(col, columns - 1) - n)
                case "J":
                    if params == "2" {
                        rows = [[]]
                    } else {
                        clearLine(from: col)
                        if row + 1 < rows.count { rows.removeSubrange((row + 1)...) }
                    }
                case "K": clearLine(from: col)
                case "H": (row, col) = (0, 0)
                case "m": break
                default: unknown.append("ESC[\(params)\(final)")
                }
            } else if c == "\r\n" {
                col = 0
                move(toRow: row + 1)
            } else if c == "\r" {
                col = 0
            } else if c == "\n" {
                move(toRow: row + 1)
            } else if c == "\u{7}" {
                continue
            } else {
                let w = LineEditor.width(c)
                if col + w > columns {
                    col = 0
                    move(toRow: row + 1)
                }
                while rows[row].count < col + w { rows[row].append(" ") }
                rows[row][col] = c
                if w == 2 { rows[row][col + 1] = nil }
                col += w
            }
        }
    }

    private func move(toRow r: Int) {
        row = r
        while rows.count <= row { rows.append([]) }
    }

    private func clearLine(from c: Int) {
        if rows[row].count > c { rows[row].removeSubrange(c...) }
    }

    /// What is on screen, one string per row, without trailing blanks.
    var lines: [String] {
        rows.map { cells in
            var s = String(cells.compactMap { $0 })
            while s.hasSuffix(" ") { s.removeLast() }
            return s
        }
    }

    /// The cursor as the next character would land (a full row means the start of the next).
    var cursor: [Int] { col >= columns ? [row + 1, 0] : [row, col] }
}

/// Runs the editor over scripted key presses and returns what it gave back and what it drew.
private struct Session {
    let editor: LineEditor
    let screen: Screen
    let keys = KeyQueue()

    init(columns: Int = 80, history: [String] = []) {
        let screen = Screen(columns: columns)
        let keys = self.keys
        self.screen = screen
        editor = LineEditor(
            io: LineEditor.IO(
                read: { keys.bytes.isEmpty ? nil : keys.bytes.removeFirst() },
                pending: { false },
                write: { screen.feed($0) },
                columns: { columns },
                suspend: {}))
        editor.history = history
    }

    func type(_ keys: String, prompt: String = ">> ", paint: ((String) -> String)? = nil) -> LineEditor.Result {
        self.keys.bytes.append(contentsOf: Array(keys.utf8))
        return editor.readLine(prompt: prompt, paint: paint)
    }
}

private final class KeyQueue {
    var bytes: [UInt8] = []
}

private let esc = "\u{1B}"
private let left = "\u{1B}[D", right = "\u{1B}[C", up = "\u{1B}[A", down = "\u{1B}[B"
private func ctrl(_ c: Character) -> String { String(UnicodeScalar(c.asciiValue! & 0x1F)) }

@Test func typingALineAndPressingReturn() {
    let s = Session()
    #expect(s.type("print 1 + 2\r") == .line("print 1 + 2"))
    #expect(s.screen.lines == [">> print 1 + 2", ""])
    #expect(s.screen.cursor == [1, 0])
    #expect(s.screen.unknown.isEmpty)
}

@Test func movingAndEditingInsideTheLine() {
    #expect(Session().type("helo\(left)l\r") == .line("hello"))
    #expect(Session().type("bc\(ctrl("a"))a\(ctrl("e"))d\r") == .line("abcd"))
    #expect(Session().type("abc\(esc)[Hx\(esc)[Fy\r") == .line("xabcy"))
    #expect(Session().type("abc\(esc)OHx\(esc)OFy\r") == .line("xabcy"))
    #expect(Session().type("abc\(left)\(left)\(ctrl("f"))\(ctrl("b"))X\r") == .line("aXbc"))
    // backspace (both codes terminals send), forward delete, Ctrl-D inside text
    #expect(Session().type("abcd\u{7F}\u{8}\r") == .line("ab"))
    #expect(Session().type("abcd\(left)\(left)\(esc)[3~\r") == .line("abd"))
    #expect(Session().type("abcd\(ctrl("a"))\(ctrl("d"))\r") == .line("bcd"))
    // nothing happens at either end
    #expect(Session().type("ab\(right)\(right)\(ctrl("a"))\(left)\u{7F}c\r") == .line("cab"))
}

@Test func killingYankingAndTransposing() {
    #expect(Session().type("one two three\(ctrl("w"))\r") == .line("one two "))
    #expect(Session().type("one two\(ctrl("a"))\(ctrl("k"))\r") == .line(""))
    #expect(Session().type("one two\(left)\(left)\(left)\(ctrl("u"))\r") == .line("two"))
    #expect(Session().type("one two\(ctrl("w"))\(ctrl("a"))\(ctrl("y"))\r") == .line("twoone "))
    #expect(Session().type("ab\(ctrl("t"))\r") == .line("ba"))
    #expect(Session().type("abc\(left)\(ctrl("t"))\r") == .line("acb"))
}

@Test func movingByWords() {
    #expect(Session().type("one two three\(esc)bX\r") == .line("one two Xthree"))
    #expect(Session().type("one two three\(esc)b\(esc)bX\r") == .line("one Xtwo three"))
    #expect(Session().type("one two\(ctrl("a"))\(esc)fX\r") == .line("oneX two"))
    #expect(Session().type("one two\(esc)[1;5DX\r") == .line("one Xtwo"))
    #expect(Session().type("one two\(ctrl("a"))\(esc)[1;3CX\r") == .line("oneX two"))
    #expect(Session().type("one two\(esc)\u{7F}\r") == .line("one "))
    #expect(Session().type("one two\(ctrl("a"))\(esc)d\r") == .line(" two"))
    // brackets end a word, as they do in Red
    #expect(Session().type("[foo bar]\(esc)bX\r") == .line("[foo Xbar]"))
}

@Test func historyWithTheArrowKeys() {
    let s = Session(history: ["first", "second"])
    #expect(s.type("\(up)\r") == .line("second"))
    #expect(s.editor.history == ["first", "second"])  // repeating the last line adds nothing
    #expect(s.type("\(up)\(up)\r") == .line("first"))
    #expect(s.editor.history == ["first", "second", "first"])
    // going past the newest entry brings back what was being typed
    #expect(s.type("draft\(up)\(up)\(down)\(down)!\r") == .line("draft!"))
    #expect(s.type("\(up)\(up)\(up)\(up)\(up)\(up)\(up)x\r") == .line("firstx"))
    #expect(s.type("\(ctrl("p"))\(ctrl("p"))\(ctrl("n"))\r") == .line("firstx"))
    // blank lines are not remembered
    let count = s.editor.history.count
    #expect(s.type("   \r") == .line("   "))
    #expect(s.editor.history.count == count)
}

@Test func recalledHistoryIsShownAndEditable() {
    let s = Session(history: ["print 12345"])
    #expect(s.type("\(up)\u{7F}\u{7F}\(left)X\r") == .line("print 12X3"))
    #expect(s.screen.lines.first == ">> print 12X3")
}

@Test func interruptAndEndOfInput() {
    let s = Session()
    #expect(s.type("half typed\(ctrl("c"))") == .interrupted)
    #expect(s.screen.lines == [">> half typed^C", ""])
    #expect(Session().type(ctrl("d")) == .endOfInput)
    // with nothing more to read (the terminal went away) that is the end, typed text or not
    #expect(Session().type("abc") == .endOfInput)
}

@Test func charactersOutsideAscii() {
    #expect(Session().type("π: 3.14 ; café ☕️\r") == .line("π: 3.14 ; café ☕️"))
    // one press of backspace removes a whole character, however many code points it has
    #expect(Session().type("a👍🏽\u{7F}b\r") == .line("ab"))
    #expect(Session().type("e\u{301}x\(left)\u{7F}\r") == .line("x"))
    #expect(Session().type("日本語\(left)\(left)X\r") == .line("日X本語"))
    // bytes that are not UTF-8 are dropped, and the key after them still counts
    let broken = Session()
    broken.keys.bytes = [0x61, 0xFF, 0xC3, 0x62, 0xE2, 0x82, 0x0D]
    #expect(broken.type("") == .line("ab"))
}

@Test func wideCharactersKeepTheCursorInStep() {
    let s = Session(columns: 20)
    _ = s.type("日本語\(left)\(left)", prompt: ">> ")
    // ">> " is 3 columns, 日 is 2: the cursor sits on 本, at column 5
    #expect(s.screen.lines == [">> 日本語"])
    #expect(s.screen.cursor == [0, 5])
}

@Test func tabsBecomeSpacesAndStrayControlKeysAreIgnored() {
    #expect(Session().type("a\tb\r") == .line("a    b"))
    #expect(Session().type("a\u{1}\u{2}\u{2}\u{1C}\u{1D}\u{0}b\(esc)[99~\(esc)[200~c\(esc)[201~\(esc)Zd\r") == .line("bcda"))
}

@Test func longLinesWrapAndStayEditable() {
    let s = Session(columns: 20)
    let text = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGH"  // 44 characters + a 3-column prompt
    _ = s.type(text)
    #expect(s.screen.lines == [">> abcdefghijklmnopq", "rstuvwxyz0123456789A", "BCDEFGH"])
    #expect(s.screen.cursor == [2, 7])

    // back to the very start, insert there: everything shifts along three rows
    let t = Session(columns: 20)
    _ = t.type(text + ctrl("a") + "__")
    #expect(t.screen.lines == [">> __abcdefghijklmno", "pqrstuvwxyz012345678", "9ABCDEFGH"])
    #expect(t.screen.cursor == [0, 5])

    // delete back to one row: the rows below are cleared
    let u = Session(columns: 20)
    _ = u.type(text + ctrl("a") + String(repeating: right, count: 5) + ctrl("k"))
    #expect(u.screen.lines == [">> abcde"])
    #expect(u.screen.cursor == [0, 8])

    // moving up through the rows with the arrow keys only
    let v = Session(columns: 20)
    _ = v.type(text + String(repeating: left, count: 30) + "#")
    #expect(v.screen.lines == [">> abcdefghijklmn#op", "qrstuvwxyz0123456789", "ABCDEFGH"])
    #expect(v.screen.cursor == [0, 18])
}

@Test func aLineThatExactlyFillsTheRow() {
    let s = Session(columns: 10)
    #expect(s.type("1234567") == .endOfInput)  // prompt 3 + 7 = 10 columns
    #expect(s.screen.lines == [">> 1234567", ""])
    #expect(s.screen.cursor == [1, 0])

    // Return then puts what follows directly below, with no blank row between
    let t = Session(columns: 10)
    #expect(t.type("1234567\r") == .line("1234567"))
    t.screen.feed("== 1234567\n")
    #expect(t.screen.lines == [">> 1234567", "== 1234567", ""])

    // and a cursor moved back into the full row is drawn on that row
    let u = Session(columns: 10)
    _ = u.type("1234567\(left)")
    #expect(u.screen.cursor == [0, 9])
}

@Test func wideCharactersThatDoNotFitWrapEarly() {
    let s = Session(columns: 10)
    _ = s.type("abcdef日本")  // 3 + 6 = 9 columns used; 日 needs 2, so it starts the next row
    #expect(s.screen.lines == [">> abcdef", "日本"])
    #expect(s.screen.cursor == [1, 4])
    let t = Session(columns: 10)
    _ = t.type("abcdef日本\(left)\(left)\(left)")
    #expect(t.screen.cursor == [0, 8])
}

@Test func colourCodesDoNotDisturbTheLayout() {
    let s = Session(columns: 20)
    let paint: (String) -> String = { SyntaxHighlighter.paint($0) }
    #expect(s.type("x: \"abcdefghijklmnopqrstuvwxyz\" 42\(left)\(left)\(left)!\r", paint: paint) == .line("x: \"abcdefghijklmnopqrstuvwxyz\"! 42"))
    #expect(s.screen.lines == [">> x: \"abcdefghijklm", "nopqrstuvwxyz\"! 42", ""])
    #expect(s.screen.unknown.isEmpty)
}

@Test func theLineIsPaintedOnEveryChange() {
    var seen: [String] = []
    let s = Session()
    _ = s.type("ab\r", paint: { seen.append($0); return $0 })
    #expect(seen.contains("a") && seen.contains("ab"))
}

@Test func searchingHistoryBackwards() {
    let history = ["print 1", "foo: 2", "print 3", "bar"]
    #expect(Session(history: history).type("\(ctrl("r"))pri\r") == .line("print 3"))
    #expect(Session(history: history).type("\(ctrl("r"))pri\(ctrl("r"))\r") == .line("print 1"))
    // a key that is not part of the search takes the match into the line for editing
    #expect(Session(history: history).type("\(ctrl("r"))foo\(ctrl("e"))!\r") == .line("foo: 2!"))
    #expect(Session(history: history).type("\(ctrl("r"))foo\(left)!\r") == .line("foo: !2"))
    // Ctrl-G gives the search up and brings back what was there
    #expect(Session(history: history).type("mine\(ctrl("r"))pri\(ctrl("g"))!\r") == .line("mine!"))
    // no match: the last one found stays, and backspace widens the search again
    #expect(Session(history: history).type("\(ctrl("r"))prz\u{7F}\r") == .line("print 3"))
    let s = Session(history: history)
    _ = s.type("\(ctrl("r"))fo")
    #expect(s.screen.lines == ["(reverse-i-search)`fo': foo: 2"])
}

@Test func clearingTheScreenRedrawsTheLine() {
    let s = Session()
    _ = s.type("abc\(left)\(ctrl("l"))")
    #expect(s.screen.lines == [">> abc"])
    #expect(s.screen.cursor == [0, 5])
}

@Test func widthsOfCharacters() {
    #expect(LineEditor.width("a") == 1)
    #expect(LineEditor.width("é") == 1)
    #expect(LineEditor.width("e\u{301}") == 1)
    #expect(LineEditor.width("日") == 2)
    #expect(LineEditor.width("😀") == 2)
    #expect(LineEditor.width("👍🏽") == 2)
    #expect(LineEditor.width("☕️") == 2)
    #expect(LineEditor.width("\u{200B}") == 0)
}

@Test func outputLeftWithoutANewlineIsNotOverwritten() {
    // `prin "abc"` leaves the cursor mid-row: the prompt goes on the next row, and a mark shows why
    let s = Session(columns: 20)
    s.screen.feed("abc")
    #expect(s.type("x\r") == .line("x"))
    #expect(s.screen.lines == ["abc%", ">> x", ""])
    // at the start of a row nothing extra appears
    let t = Session(columns: 20)
    t.screen.feed("abc\r\n")
    #expect(t.type("x\r") == .line("x"))
    #expect(t.screen.lines == ["abc", ">> x", ""])
}
