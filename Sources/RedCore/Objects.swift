// Reference payloads for the aggregate datatypes. Most are filled in by later milestones;
// they are declared here so the `Value` enum is stable from the start.

/// `map!`: insertion-ordered key/value pairs.
public final class MapObject {
    public var keys: ContiguousArray<Value> = []
    public var values: ContiguousArray<Value> = []
    public init() {}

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

/// `money!`: an exact decimal amount with an optional three-letter currency.
public final class MoneyObject {
    public var negative: Bool
    public var currency: String
    /// Integral digits without leading zeros ("0" for zero).
    public var whole: String
    /// Exactly five fractional digits.
    public var fraction: String

    public init?(negative: Bool, currency: String, whole: String, fraction: String) {
        var w = String(whole.drop { $0 == "0" })
        if w.isEmpty { w = "0" }
        guard w.count <= 17, fraction.count <= 5 else { return nil }
        self.negative = negative
        self.currency = currency
        self.whole = w
        self.fraction = fraction + String(repeating: "0", count: 5 - fraction.count)
    }
}

public final class ImageObject {
    public var width: Int
    public var height: Int
    /// RGBA, 4 bytes per pixel, row-major.
    public var pixels: ContiguousArray<UInt8>
    /// Bumped on every pixel change, so renderers can cache converted bitmaps.
    public var version = 0
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = ContiguousArray(repeating: 255, count: Swift.max(0, width * height * 4))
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
