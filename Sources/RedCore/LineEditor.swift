import Foundation

/// A one-line editor for a terminal in raw mode: cursor keys, the usual Ctrl shortcuts, history
/// with search, and a redraw on every change so the line can be shown in colour.
///
/// It only talks to the terminal through `IO`, so it can be driven by tests. Nothing here
/// touches the interpreter; the console runs it on its terminal thread.
public nonisolated final class LineEditor {
    public enum Result: Equatable, Sendable {
        case line(String)
        /// Ctrl-C: the line was abandoned.
        case interrupted
        /// Ctrl-D on an empty line, or the terminal went away.
        case endOfInput
    }

    public struct IO {
        /// The next byte typed, waiting for it; nil when there will be no more.
        public var read: () -> UInt8?
        /// True when more bytes are already waiting (a paste), so drawing can wait too.
        public var pending: () -> Bool
        public var write: (String) -> Void
        /// The terminal's width.
        public var columns: () -> Int
        /// Ctrl-Z: stop the process until the shell continues it.
        public var suspend: () -> Void

        public init(
            read: @escaping () -> UInt8?, pending: @escaping () -> Bool, write: @escaping (String) -> Void,
            columns: @escaping () -> Int, suspend: @escaping () -> Void
        ) {
            self.read = read
            self.pending = pending
            self.write = write
            self.columns = columns
            self.suspend = suspend
        }
    }

    /// Earlier lines, oldest first.
    public var history: [String] = []
    public var historyLimit = 1000

    private let io: IO
    private var prompt: [Character] = []
    private var text: [Character] = []
    private var cursor = 0
    private var paint: ((String) -> String)?
    /// The row the terminal's cursor is on, counted from the row the prompt starts on.
    private var row = 0
    /// What Ctrl-K, Ctrl-U and Ctrl-W last removed, for Ctrl-Y.
    private var killed: [Character] = []
    private var historyIndex = 0
    private var draft: [Character] = []
    private var pushedBack: UInt8?

    public init(io: IO) { self.io = io }

    // MARK: Reading a line

    public func readLine(prompt: String, paint: ((String) -> String)? = nil) -> Result {
        self.prompt = Array(prompt)
        self.paint = paint
        text = []
        cursor = 0
        row = 0
        historyIndex = history.count
        draft = []
        startOnFreshRow()
        refresh()
        while true {
            guard let key = nextKey() else { return .endOfInput }
            switch key {
            case .enter:
                return .line(finish())
            case .ctrl(3):
                cursor = text.count
                refresh()
                io.write("^C\r\n")
                return .interrupted
            case .ctrl(4) where text.isEmpty:
                return .endOfInput
            case .ctrl(18):
                if let result = search() { return result }
            default:
                handle(key)
            }
            if !io.pending() { refresh() }
        }
    }

    /// Leaves the finished line on screen with the cursor on the row below, and remembers it.
    private func finish() -> String {
        cursor = text.count
        let endsOnFreshRow = refresh()
        if !endsOnFreshRow { io.write("\r\n") }
        let line = String(text)
        if !line.allSatisfy(\.isWhitespace), history.last != line {
            history.append(line)
            if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }
        }
        return line
    }

    // MARK: Keys

    enum Key: Equatable {
        case character(Unicode.Scalar)
        case ctrl(UInt8)
        case enter, backspace, delete
        case up, down, left, right, home, end
        case wordLeft, wordRight, deleteWordBack, deleteWordForward
        case ignored
    }

    private func readByte() -> UInt8? {
        if let b = pushedBack {
            pushedBack = nil
            return b
        }
        return io.read()
    }

    /// Decodes the next key press from the terminal's bytes; nil at the end of input.
    private func nextKey() -> Key? {
        guard let b = readByte() else { return nil }
        switch b {
        case 0x0D, 0x0A: return .enter
        case 0x7F, 0x08: return .backspace
        case 0x1B: return escape()
        case 0x09: return .ctrl(9)
        case 0..<0x20: return .ctrl(b)
        case 0x20..<0x7F: return .character(Unicode.Scalar(b))
        default: return utf8(b)
        }
    }

    /// The rest of a multi-byte character. Bytes that are not UTF-8 are dropped.
    private func utf8(_ first: UInt8) -> Key? {
        let extra: Int
        switch first {
        case 0xC2...0xDF: extra = 1
        case 0xE0...0xEF: extra = 2
        case 0xF0...0xF4: extra = 3
        default: return .ignored
        }
        var bytes = [first]
        for _ in 0..<extra {
            guard let next = readByte() else { return nil }
            guard next & 0xC0 == 0x80 else {
                pushedBack = next
                return .ignored
            }
            bytes.append(next)
        }
        let decoded = String(decoding: bytes, as: UTF8.self).unicodeScalars
        guard decoded.count == 1, let scalar = decoded.first, scalar != "\u{FFFD}" else { return .ignored }
        return .character(scalar)
    }

    /// What follows an ESC: an arrow or function key, or Alt with a letter.
    private func escape() -> Key? {
        guard let b = readByte() else { return nil }
        switch b {
        case UInt8(ascii: "["):
            var params = ""
            while true {
                guard let c = readByte() else { return nil }
                if (0x40...0x7E).contains(c) {
                    let modified = params.contains(";")
                    switch c {
                    case UInt8(ascii: "A"): return .up
                    case UInt8(ascii: "B"): return .down
                    case UInt8(ascii: "C"): return modified ? .wordRight : .right
                    case UInt8(ascii: "D"): return modified ? .wordLeft : .left
                    case UInt8(ascii: "H"): return .home
                    case UInt8(ascii: "F"): return .end
                    case UInt8(ascii: "~"):
                        switch params {
                        case "1", "7": return .home
                        case "4", "8": return .end
                        case "3": return .delete
                        default: return .ignored
                        }
                    default: return .ignored
                    }
                }
                params.append(Character(Unicode.Scalar(c)))
                if params.count > 16 { return .ignored }
            }
        case UInt8(ascii: "O"):
            guard let c = readByte() else { return nil }
            switch c {
            case UInt8(ascii: "A"): return .up
            case UInt8(ascii: "B"): return .down
            case UInt8(ascii: "C"): return .right
            case UInt8(ascii: "D"): return .left
            case UInt8(ascii: "H"): return .home
            case UInt8(ascii: "F"): return .end
            default: return .ignored
            }
        case UInt8(ascii: "b"): return .wordLeft
        case UInt8(ascii: "f"): return .wordRight
        case UInt8(ascii: "d"): return .deleteWordForward
        case 0x7F, 0x08: return .deleteWordBack
        default: return .ignored
        }
    }

    // MARK: Editing

    private func handle(_ key: Key) {
        switch key {
        case .character(let scalar): insert(scalar)
        case .backspace:
            if cursor > 0 {
                cursor -= 1
                text.remove(at: cursor)
            }
        case .delete, .ctrl(4):
            if cursor < text.count { text.remove(at: cursor) }
        case .left, .ctrl(2): cursor = max(0, cursor - 1)
        case .right, .ctrl(6): cursor = min(text.count, cursor + 1)
        case .home, .ctrl(1): cursor = 0
        case .end, .ctrl(5): cursor = text.count
        case .up, .ctrl(16): recall(historyIndex - 1)
        case .down, .ctrl(14): recall(historyIndex + 1)
        case .wordLeft: cursor = wordStart(before: cursor)
        case .wordRight: cursor = wordEnd(after: cursor)
        case .deleteWordBack: kill(wordStart(before: cursor)..<cursor)
        case .deleteWordForward: kill(cursor..<wordEnd(after: cursor))
        case .ctrl(9): for _ in 0..<4 { insert(" ") }
        case .ctrl(11): kill(cursor..<text.count)
        case .ctrl(21): kill(0..<cursor)
        case .ctrl(23):
            // back over blanks, then to the blank before the word
            var p = cursor
            while p > 0, text[p - 1].isWhitespace { p -= 1 }
            while p > 0, !text[p - 1].isWhitespace { p -= 1 }
            kill(p..<cursor)
        case .ctrl(25):
            text.insert(contentsOf: killed, at: cursor)
            cursor += killed.count
        case .ctrl(20):
            if text.count >= 2, cursor > 0 {
                let at = cursor == text.count ? cursor - 1 : cursor
                text.swapAt(at - 1, at)
                cursor = at + 1
            }
        case .ctrl(12):
            io.write("\u{1B}[H\u{1B}[2J")
            row = 0
        case .ctrl(26):
            cursor = text.count
            refresh()
            io.write("\r\n")
            io.suspend()
            row = 0
        default: break
        }
    }

    /// Adds a code point at the cursor. One that belongs to the character before it (an accent,
    /// a skin tone, the second half of a flag) joins that character instead of standing alone.
    private func insert(_ scalar: Unicode.Scalar) {
        if cursor > 0 {
            let joined = String(text[cursor - 1]) + String(Character(scalar))
            if joined.count == 1 {
                text[cursor - 1] = Character(joined)
                return
            }
        }
        text.insert(Character(scalar), at: cursor)
        cursor += 1
    }

    private func kill(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        killed = Array(text[range])
        text.removeSubrange(range)
        cursor = range.lowerBound
    }

    /// Blanks and brackets separate words, as they do in Red.
    private static func inWord(_ c: Character) -> Bool {
        !c.isWhitespace && !"[](){}\"".contains(c)
    }

    private func wordStart(before position: Int) -> Int {
        var p = position
        while p > 0, !LineEditor.inWord(text[p - 1]) { p -= 1 }
        while p > 0, LineEditor.inWord(text[p - 1]) { p -= 1 }
        return p
    }

    private func wordEnd(after position: Int) -> Int {
        var p = position
        while p < text.count, !LineEditor.inWord(text[p]) { p += 1 }
        while p < text.count, LineEditor.inWord(text[p]) { p += 1 }
        return p
    }

    /// Shows history entry `index`; one past the newest is the line that was being typed.
    private func recall(_ index: Int) {
        guard index >= 0, index <= history.count, index != historyIndex else { return }
        if historyIndex == history.count { draft = text }
        historyIndex = index
        text = index == history.count ? draft : Array(history[index])
        cursor = text.count
    }

    // MARK: History search (Ctrl-R)

    /// Runs an incremental backwards search. Returns a result when the search itself ends the
    /// line (Return, Ctrl-C, end of input); nil when editing goes on.
    private func search() -> Result? {
        let savedPrompt = prompt
        let savedText = text
        let savedCursor = cursor
        var query = ""
        var found = history.count
        func show() {
            prompt = Array("(reverse-i-search)`\(query)': ")
            text = found < history.count ? Array(history[found]) : []
            cursor = text.count
            refresh()
        }
        func look(from start: Int) {
            guard !query.isEmpty else { return }
            var k = start
            while k >= 0 {
                if k < history.count, history[k].contains(query) {
                    found = k
                    return
                }
                k -= 1
            }
        }
        show()
        while true {
            guard let key = nextKey() else { return .endOfInput }
            switch key {
            case .character(let scalar):
                query.unicodeScalars.append(scalar)
                look(from: Swift.min(found, history.count - 1))
            case .backspace:
                if !query.isEmpty { query.removeLast() }
                found = history.count
                look(from: history.count - 1)
            case .ctrl(18):
                look(from: found - 1)
            case .ctrl(7), .ctrl(3):
                prompt = savedPrompt
                text = savedText
                cursor = savedCursor
                if key == .ctrl(3) {
                    cursor = text.count
                    refresh()
                    io.write("^C\r\n")
                    return .interrupted
                }
                return nil
            case .ignored:
                break
            default:
                // any other key takes the match into the line and then does its own job
                prompt = savedPrompt
                if found == history.count {
                    text = savedText
                    cursor = savedCursor
                }
                if key == .enter { return .line(finish()) }
                handle(key)
                return nil
            }
            show()
        }
    }

    // MARK: Drawing

    /// The line is drawn from the left margin, so output that ended without a newline (`prin`)
    /// would be painted over. This writes a mark and then a row's width of blanks: at the
    /// margin they stay on this row and the mark is erased by the first draw; anywhere else
    /// they run on to the next row, the prompt starts there, and the mark stays to show the
    /// missing newline (the same device zsh uses).
    private func startOnFreshRow() {
        let columns = Swift.max(io.columns(), 8)
        io.write("\u{1B}[7m%\u{1B}[0m" + String(repeating: " ", count: columns - 1) + "\r")
    }

    /// Redraws the prompt and the line and puts the cursor in place. Returns true when the text
    /// ends exactly at the right margin, which leaves the terminal on a fresh row.
    @discardableResult
    private func refresh() -> Bool {
        let columns = Swift.max(io.columns(), 8)
        var out = ""
        if row > 0 { out += "\u{1B}[\(row)A" }
        out += "\r\u{1B}[J"
        out += String(prompt)
        let line = String(text)
        out += paint?(line) ?? line

        // where the text ends and where the cursor belongs, wrapping as the terminal does
        var r = 0
        var c = 0
        var target = (row: 0, col: 0)
        func step(_ ch: Character) {
            let w = LineEditor.width(ch)
            if c + w > columns {
                r += 1
                c = 0
            }
            c += w
        }
        for ch in prompt { step(ch) }
        for (k, ch) in text.enumerated() {
            // a character that does not fit on this row is drawn at the start of the next
            if k == cursor { target = c + LineEditor.width(ch) > columns ? (r + 1, 0) : (r, c) }
            step(ch)
        }
        let full = c >= columns
        if full {
            // the terminal is holding the cursor at the margin; move it on for real
            out += "\r\n"
            r += 1
            c = 0
        }
        if cursor >= text.count { target = (r, c) }
        if r > target.row { out += "\u{1B}[\(r - target.row)A" }
        out += "\r"
        if target.col > 0 { out += "\u{1B}[\(target.col)C" }
        row = target.row
        io.write(out)
        return full && cursor >= text.count
    }

    /// How many terminal columns a character takes: 2 for East Asian wide characters and
    /// emoji, 0 for invisible ones, otherwise 1.
    public static func width(_ ch: Character) -> Int {
        guard let first = ch.unicodeScalars.first else { return 0 }
        let v = first.value
        if v < 0x7F { return v < 0x20 ? 0 : 1 }
        if ch.unicodeScalars.contains(where: { $0.value == 0xFE0F }) || first.properties.isEmojiPresentation { return 2 }
        switch first.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control: return 0
        default: break
        }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
            0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1F64F,
            0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}
