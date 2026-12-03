// Reference payloads for the aggregate datatypes. Most are filled in by later milestones;
// they are declared here so the `Value` enum is stable from the start.

/// `map!`: insertion-ordered key/value pairs.
public final class MapObject {
    /// Keys in insertion order. Any change made here directly drops the lookup index, which is
    /// rebuilt on the next lookup; `append(key:value:)` keeps it.
    public var keys: ContiguousArray<Value> = [] {
        didSet { if !keepIndex { index = nil } }
    }
    public var values: ContiguousArray<Value> = []
    public init() {}

    /// Hash of a key to the positions that may hold it.
    private var index: [Int: [Int32]]?
    private var keepIndex = false

    /// A hash that is the same for keys the map treats as equal, or nil for kinds of keys that
    /// are compared one by one (floats and other values with tolerant or structural equality).
    static func keyHash(_ key: Value) -> Int? {
        switch key {
        case .word(let w), .setWord(let w), .getWord(let w), .litWord(let w), .refinement(let w), .issue(let w):
            return Int(Symbols.canon(w.sym).hashValue) &* 31 &+ 1
        case .integer(let n): return Int(n) &* 31 &+ 2
        case .char(let c): return Int(c) &* 31 &+ 3
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            var h = 5381
            var i = s.head
            let chars = s.buf.s
            while i < chars.count {
                h = (h &* 33) ^ Int(Compare.foldCase(chars[i]))
                i += 1
            }
            return h &* 31 &+ 4
        case .binary(let b):
            var h = 5381
            for byte in b.buf.bytes[b.head...] { h = (h &* 33) ^ Int(byte) }
            return h &* 31 &+ 5
        case .pair(let x, let y): return (Int(x) &* 65599 &+ Int(y)) &* 31 &+ 6
        case .logic(let l): return l ? 7 : 8
        case .none: return 9
        default: return nil
        }
    }

    /// The positions whose key may equal `key`; nil when every key has to be looked at.
    func candidates(_ key: Value) -> [Int32]? {
        guard let h = MapObject.keyHash(key) else { return nil }
        if index == nil {
            var built: [Int: [Int32]] = [:]
            built.reserveCapacity(keys.count)
            for (i, k) in keys.enumerated() {
                if let kh = MapObject.keyHash(k) { built[kh, default: []].append(Int32(i)) }
            }
            index = built
        }
        return index![h] ?? []
    }

    /// Adds a pair at the end, keeping the lookup index.
    func append(key: Value, value: Value) {
        keepIndex = true
        keys.append(key)
        keepIndex = false
        values.append(value)
        if index != nil, let h = MapObject.keyHash(key) { index![h, default: []].append(Int32(keys.count - 1)) }
    }

    /// Word-like keys are all stored as set-words, as upstream does.
    public static func normalize(_ key: Value) -> Value {
        switch key {
        case .word(let w), .getWord(let w), .litWord(let w): return .setWord(w)
        default: return key
        }
    }

    /// Appends a pair without checking for an existing key (lookup arrives with the map actions).
    public func put(_ key: Value, _ value: Value) {
        keys.append(MapObject.normalize(key))
        values.append(value)
    }
}

/// `bitset!`: a set of code points, optionally complemented.
public final class BitsetObject {
    public var bytes: ContiguousArray<UInt8> = []
    public var complemented = false
    public init() {}
}

/// `function!`: a spec, a bound body and the context holding its arguments and locals.
public final class FunctionObject {
    public var spec: Series
    public var body: Series
    public var ctx: Context
    public var call: CallSpec
    public var name: Sym = -1
    public init(spec: Series, body: Series, ctx: Context, call: CallSpec) {
        self.spec = spec
        self.body = body
        self.ctx = ctx
        self.call = call
    }
}

public typealias NativeFn = (Interpreter, Int) throws(Signal) -> Value

/// `native!` or `action!`: a function implemented in Swift.
public final class NativeObject {
    public var name: Sym
    public var spec: Series
    public var isAction: Bool
    public var call: CallSpec
    public var fn: NativeFn?
    public init(name: Sym, spec: Series, isAction: Bool, call: CallSpec) {
        self.name = name
        self.spec = spec
        self.isAction = isAction
        self.call = call
    }
}

/// `op!`: an infix wrapper around a two-argument function.
public final class OpObject {
    public var name: Sym
    public var target: Value
    public init(name: Sym, target: Value) {
        self.name = name
        self.target = target
    }
}

public final class ImageObject {
    public var width: Int
    public var height: Int
    /// RGBA, 4 bytes per pixel, row-major.
    public var pixels: ContiguousArray<UInt8>
    /// Bumped on every pixel change, so renderers can cache converted bitmaps.
    public var version = 0
    /// Most pixels an image may have (a bigger request is an error, not an allocation attempt).
    public static let maxPixels = 100_000_000

    public init(width: Int, height: Int) {
        self.width = Swift.max(0, width)
        self.height = Swift.max(0, height)
        pixels = ContiguousArray(repeating: 255, count: self.width * self.height * 4)
    }
}

/// `event!`: a GUI event as delivered to `system/view/awake` and to actors.
public final class EventObject {
    /// Modifier and button bits, as upstream's event flags.
    public static let away: UInt32 = 0x0400_0000
    public static let down: UInt32 = 0x0200_0000
    public static let midDown: UInt32 = 0x0100_0000
    public static let altDown: UInt32 = 0x0080_0000
    public static let auxDown: UInt32 = 0x0040_0000
    public static let control: UInt32 = 0x1000_0000
    public static let shift: UInt32 = 0x2000_0000
    public static let alt: UInt32 = 0x4000_0000
    public static let command: UInt32 = 0x0800_0000

    public var type: Sym
    public var face: Value = .none
    public var window: Value = .none
    public var offset: Value = .pair(0, 0)
    public var key: Value = .none
    public var picked: Value = .integer(0)
    public var orientation: Value = .none
    public var flags: UInt32 = 0

    public init(type: Sym) { self.type = type }

    public static let fields = [
        "type", "face", "window", "offset", "key", "picked", "flags", "away?", "down?", "mid-down?", "alt-down?",
        "aux-down?", "ctrl?", "shift?", "orientation",
    ]

    public func flagWords() -> [Value] {
        var out: [Value] = []
        let names: [(UInt32, String)] = [
            (EventObject.away, "away"), (EventObject.down, "down"), (EventObject.midDown, "mid-down"),
            (EventObject.altDown, "alt-down"), (EventObject.auxDown, "aux-down"), (EventObject.control, "control"),
            (EventObject.shift, "shift"), (EventObject.alt, "alt"), (EventObject.command, "command"),
        ]
        for (bit, name) in names where flags & bit != 0 { out.append(.word(name)) }
        return out
    }

    public func field(_ name: String) -> Value? {
        switch name {
        case "type": return .word(Word(type))
        case "face": return face
        case "window": return window
        case "offset": return offset
        case "key": return key
        case "picked": return picked
        case "flags": return .block(flagWords())
        case "away?": return .logic(flags & EventObject.away != 0)
        case "down?": return .logic(flags & EventObject.down != 0)
        case "mid-down?": return .logic(flags & EventObject.midDown != 0)
        case "alt-down?": return .logic(flags & EventObject.altDown != 0)
        case "aux-down?": return .logic(flags & EventObject.auxDown != 0)
        case "ctrl?": return .logic(flags & EventObject.control != 0)
        case "shift?": return .logic(flags & EventObject.shift != 0)
        case "orientation": return orientation
        default: return nil
        }
    }

    public func setFlags(from words: Value) {
        guard case .block(let b) = words else { return }
        for cell in b.buf.cells[b.head...] {
            guard let w = cell.anyWord else { continue }
            switch w.name.lowercased() {
            case "away": flags |= EventObject.away
            case "down": flags |= EventObject.down
            case "mid-down": flags |= EventObject.midDown
            case "alt-down": flags |= EventObject.altDown
            case "aux-down": flags |= EventObject.auxDown
            case "control", "ctrl": flags |= EventObject.control
            case "shift": flags |= EventObject.shift
            case "alt": flags |= EventObject.alt
            case "command": flags |= EventObject.command
            default: break
            }
        }
    }
}

public final class HandleObject {
    public var id: Int
    public init(id: Int) { self.id = id }
}
