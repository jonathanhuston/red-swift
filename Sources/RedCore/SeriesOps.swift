/// The few primitives through which every series mutation goes. Keeping them in one place lets
/// new-line markers stay in step with cells, and (from M2) lets ownership events fire for
/// every action built on top of them.
public enum SeriesOps {
    // MARK: Blocks

    public static func poke(_ I: Interpreter, _ buf: BlockBuffer, _ i: Int, _ v: Value) throws(Signal) {
        if buf.owner != nil {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: "poke", new: v, index: i, part: 1)
            // (the owner's handler may have shrunk the series meanwhile)
            if i < buf.cells.count { buf.cells[i] = v }
            try I.deepChange(buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: "poked", new: v, index: i, part: 1)
        } else {
            buf.cells[i] = v
        }
    }

    public static func insert(
        _ I: Interpreter, _ buf: BlockBuffer, at i: Int, _ values: ContiguousArray<Value>, action: String = "insert",
        new original: Value? = nil
    ) throws(Signal) {
        if values.isEmpty { return }
        let owned = buf.owner != nil
        let done = action == "append" ? "appended" : "inserted"
        // as upstream, the owner is handed the value that was given to the action
        let newValue = original ?? .block(Series(BlockBuffer(values)))
        if owned {
            try I.deepChange(
                buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: action,
                new: newValue, index: i, part: values.count)
        }
        if i >= buf.cells.count {
            buf.cells.append(contentsOf: values)
        } else {
            buf.cells.insert(contentsOf: values, at: i)
        }
        if buf.nl != nil {
            let at = Swift.min(i, buf.nl!.count)
            buf.nl!.insert(contentsOf: repeatElement(false, count: values.count), at: at)
        }
        if owned {
            try I.deepChange(
                buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: done,
                new: newValue, index: i, part: values.count)
        }
    }

    public static func remove(
        _ I: Interpreter, _ buf: BlockBuffer, at i: Int, count: Int, action: String = "remove"
    ) throws(Signal) {
        let n = Swift.min(count, buf.cells.count - i)
        if n <= 0 { return }
        let owned = buf.owner != nil
        let done: String
        switch action {
        case "clear": done = "cleared"
        case "take": done = "taken"
        default: done = "removed"
        }
        if owned {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: action, new: .none, index: i, part: n)
        }
        // (the owner's handler may have shrunk the series meanwhile)
        let lo0 = Swift.min(i, buf.cells.count), hi0 = Swift.min(i + n, buf.cells.count)
        buf.cells.removeSubrange(lo0..<hi0)
        if buf.nl != nil {
            let lo = Swift.min(i, buf.nl!.count)
            let hi = Swift.min(i + n, buf.nl!.count)
            buf.nl!.removeSubrange(lo..<hi)
        }
        if owned {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: done, new: .none, index: i, part: n)
        }
    }

    /// Announces an in-place rearrangement (sort, reverse, swap, random, move) around `body`.
    public static func rearrange(
        _ I: Interpreter, _ buf: BlockBuffer, action: String, done: String, index: Int, part: Int, _ body: () throws(Signal) -> Void
    ) throws(Signal) {
        if buf.owner != nil {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: action, new: .none, index: index, part: part)
            try body()
            try I.deepChange(buf.owner!, buf.ownerWord, target: .block(Series(buf)), action: done, new: .none, index: index, part: part)
        } else {
            try body()
        }
    }

    // MARK: Strings

    public static func pokeChar(_ I: Interpreter, _ buf: StringBuffer, _ i: Int, _ c: UInt32) throws(Signal) {
        if buf.owner != nil {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .string(Str(buf)), action: "poke", new: .char(c), index: i, part: 1)
            if i < buf.s.count { buf.s[i] = c }
            try I.deepChange(buf.owner!, buf.ownerWord, target: .string(Str(buf)), action: "poked", new: .char(c), index: i, part: 1)
        } else {
            buf.s[i] = c
        }
    }

    public static func insertText(
        _ I: Interpreter, _ buf: StringBuffer, at i: Int, _ text: ContiguousArray<UInt32>, action: String = "insert"
    ) throws(Signal) {
        if text.isEmpty { return }
        let owned = buf.owner != nil
        let done = action == "append" ? "appended" : "inserted"
        if owned {
            try I.deepChange(
                buf.owner!, buf.ownerWord, target: .string(Str(buf)), action: action,
                new: .string(Str(StringBuffer(text))), index: i, part: text.count)
        }
        if i >= buf.s.count {
            buf.s.append(contentsOf: text)
        } else {
            buf.s.insert(contentsOf: text, at: i)
        }
        if owned {
            try I.deepChange(
                buf.owner!, buf.ownerWord, target: .string(Str(buf)), action: done,
                new: .string(Str(StringBuffer(text))), index: i, part: text.count)
        }
    }

    public static func removeText(
        _ I: Interpreter, _ buf: StringBuffer, at i: Int, count: Int, action: String = "remove"
    ) throws(Signal) {
        let n = Swift.min(count, buf.s.count - i)
        if n <= 0 { return }
        let owned = buf.owner != nil
        let done: String
        switch action {
        case "clear": done = "cleared"
        case "take": done = "taken"
        default: done = "removed"
        }
        if owned {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .string(Str(buf)), action: action, new: .none, index: i, part: n)
        }
        buf.s.removeSubrange(Swift.min(i, buf.s.count)..<Swift.min(i + n, buf.s.count))
        if owned {
            try I.deepChange(buf.owner!, buf.ownerWord, target: .string(Str(buf)), action: done, new: .none, index: i, part: n)
        }
    }

    // MARK: Copies

    public static func copy(_ buf: BlockBuffer, from: Int, count: Int? = nil, deep: Bool) -> BlockBuffer {
        let lo = Swift.min(from, buf.cells.count)
        let hi = count.map { Swift.min(lo + Swift.max(0, $0), buf.cells.count) } ?? buf.cells.count
        let out = BlockBuffer(ContiguousArray(buf.cells[lo..<hi]))
        out.compiled = buf.compiled
        out.elementType = buf.elementType
        out.elementBits = buf.elementBits
        if let nl = buf.nl, lo < nl.count {
            out.nl = ContiguousArray(nl[lo..<Swift.min(hi, nl.count)])
            while out.nl!.count < out.cells.count { out.nl!.append(false) }
        }
        if deep {
            copying.append(ObjectIdentifier(buf))
            defer { copying.removeLast() }
            for i in out.cells.indices { out.cells[i] = deepCopy(out.cells[i], strings: true) }
        }
        return out
    }

    /// Copies nested series. `strings` false copies only block-like values (what `func` does to a
    /// body, which is why literal strings in a function are shared between calls).
    /// Buffers being deep-copied, to stop at cycles.
    private static var copying: [ObjectIdentifier] = []
    /// Set when a deep copy met a cycle (checked by `copy/deep`, which reports `no-cycle`).
    static var cycleFound = false

    public static func deepCopy(_ v: Value, strings: Bool) -> Value {
        switch v {
        case .block(let s), .paren(let s), .hash(let s), .path(let s), .setPath(let s), .getPath(let s), .litPath(let s):
            let id = ObjectIdentifier(s.buf)
            if copying.contains(id) {
                cycleFound = true
                return v
            }
            copying.append(id)
            defer { copying.removeLast() }
            let out = BlockBuffer(ContiguousArray(s.buf.cells[s.head...]))
            out.compiled = s.buf.compiled
            if let nl = s.buf.nl, s.head < nl.count {
                out.nl = ContiguousArray(nl[s.head...])
                while out.nl!.count < out.cells.count { out.nl!.append(false) }
            }
            for i in out.cells.indices { out.cells[i] = deepCopy(out.cells[i], strings: strings) }
            return Value.list(v.type, Series(out))
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            if !strings { return v }
            return Value.text(v.type, Str(StringBuffer(ContiguousArray(s.buf.s[s.head...]))))
        case .binary(let b):
            if !strings { return v }
            return .binary(Bin(BinaryBuffer(ContiguousArray(b.buf.bytes[b.head...]))))
        default:
            return v
        }
    }
}
