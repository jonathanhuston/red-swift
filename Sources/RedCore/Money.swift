import Foundation

/// `money!`: an exact decimal amount (17 integral and 5 fractional digits) with an optional
/// three-letter currency. The amount is kept as a whole number of 1/100000 units.
public final class MoneyObject {
    public static let scale: Int128 = 100_000
    /// Largest magnitude: 99999999999999999.99999
    public static let limit: Int128 = 9_999_999_999_999_999_999_999

    public let units: Int128
    /// Upper-case code, or "" for the generic currency.
    public let currency: String

    public init(units: Int128, currency: String) {
        self.units = units
        self.currency = currency
    }

    /// From scanned text: integral digits and up to five fractional digits.
    public convenience init?(negative: Bool, currency: String, whole: String, fraction: String) {
        let w = whole.drop { $0 == "0" }
        guard w.count <= 17, fraction.count <= 5, let hi = Int128(w.isEmpty ? "0" : String(w)),
            let lo = Int128(fraction + String(repeating: "0", count: 5 - fraction.count))
        else { return nil }
        let v = hi * MoneyObject.scale + lo
        self.init(units: negative ? -v : v, currency: currency)
    }

    public var negative: Bool { units < 0 }
    public var magnitude: Int128 { units < 0 ? -units : units }
    public var whole: String { String(magnitude / MoneyObject.scale) }
    public var fraction: String {
        let f = String(magnitude % MoneyObject.scale)
        return String(repeating: "0", count: 5 - f.count) + f
    }
}

extension Natives {
    static func registerMoney(_ I: Interpreter) {
        I.def("as-money", "currency amount") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let w = I.stack[b].anyWord, I.currencyKnown(w.name.uppercased()) else { throw I.error("script", "bad-denom", I.stack[b]) }
            let (units, _) = try MoneyOps.units(I, I.stack[b + 1], strict: true)
            return .money(MoneyObject(units: units, currency: w.name.uppercased()))
        }
        I.defNew("set-slot-quiet", "[\"Set a value in series without triggering eventual owner's events\" series [any-type!] value [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyBlock else { throw I.error("script", "invalid-arg", I.stack[b]) }
            if s.head < s.buf.cells.count { s.buf.cells[s.head] = I.stack[b + 1] }
            return .unset
        }
    }
}

/// Follows upstream's runtime/datatypes/money.reds.
public enum MoneyOps {
    /// Whether a currency code is valid (installed by the interpreter; any code before it boots).
    public static var currencyKnown: ((String) -> Bool)?

    public static func double(_ m: MoneyObject) -> Double {
        let v = Double(m.whole + "." + m.fraction) ?? 0
        return m.negative ? -v : v
    }

    /// Sign, currency, `$`, digits grouped with `'`, and digits after `.` or `,`.
    public static func form(_ m: MoneyObject, all: Bool, group: Bool, digits: Int) -> String {
        var out = m.negative ? "-" : ""
        out += m.currency + "$"
        let whole = Array(m.whole)
        for (i, ch) in whole.enumerated() {
            out.append(ch)
            let left = whole.count - 1 - i
            if group && left > 0 && left % 3 == 0 { out.append("'") }
        }
        let times = all ? 5 : Swift.min(digits, 5)
        if times > 0 { out += "." + m.fraction.prefix(times) }
        return out
    }

    /// Parses money text. `dollar`: whether the `$` sign is required.
    public static func parse(_ text: String, dollar: Bool, known: (String) -> Bool) -> MoneyObject? {
        let s = Array(text.unicodeScalars)
        var i = 0
        var negative = false
        if i < s.count, s[i] == "+" || s[i] == "-" {
            negative = s[i] == "-"
            i += 1
        }
        var currency = ""
        func isLetter(_ c: Unicode.Scalar) -> Bool { (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") }
        func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }
        if i < s.count, isLetter(s[i]) {
            guard i + 3 < s.count, isLetter(s[i + 1]), isLetter(s[i + 2]), s[i + 3] == "$" else { return nil }
            currency = String(String.UnicodeScalarView(s[i..<(i + 3)])).uppercased()
            guard known(currency) else { return nil }
            i += 3
        }
        if i < s.count, s[i] == "$" {
            i += 1
        } else if dollar || !currency.isEmpty {
            return nil
        }
        var whole = ""
        guard i < s.count, isDigit(s[i]) else { return nil }
        while i < s.count, isDigit(s[i]) || s[i] == "'" {
            if s[i] == "'" {
                // a separator sits between two digits
                guard i + 1 < s.count, isDigit(s[i + 1]) else { return nil }
            } else {
                whole.unicodeScalars.append(s[i])
            }
            i += 1
        }
        var fraction = ""
        if i < s.count, s[i] == "." || s[i] == "," {
            i += 1
            guard i < s.count, isDigit(s[i]) else { return nil }
            while i < s.count, isDigit(s[i]) {
                fraction.unicodeScalars.append(s[i])
                i += 1
            }
        }
        guard i == s.count else { return nil }
        return MoneyObject(negative: negative, currency: currency, whole: whole, fraction: fraction)
    }

    /// The decimal digits of a finite non-negative float, from its shortest round-trip form.
    static func decimal(_ f: Double) -> (whole: String, fraction: String) {
        var text = "\(f)"
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            text = String(text[..<e])
        }
        var digits = ""
        var point = text.count
        for (i, ch) in text.enumerated() {
            if ch == "." { point = i } else { digits.append(ch) }
        }
        point += exponent
        if point <= 0 {
            digits = String(repeating: "0", count: 1 - point) + digits
            point = 1
        }
        if point > digits.count { digits += String(repeating: "0", count: point - digits.count) }
        let whole = String(digits.prefix(point))
        var fraction = String(digits.dropFirst(point))
        while fraction.hasSuffix("0") { fraction.removeLast() }
        return (whole, fraction)
    }

    /// upstream from-float. strict: more than five fractional digits is an error; otherwise they are cut.
    static func fromFloat(_ I: Interpreter, _ f: Double, strict: Bool) throws(Signal) -> Int128 {
        let a = Swift.abs(f)
        guard f.isFinite, a < 1e17, !(a > 0 && a < 1e-5) else { throw I.error("script", "bad-make-arg", .datatype(.money), .float(f)) }
        let d = decimal(a)
        if strict && d.fraction.count > 5 { throw I.error("script", "bad-make-arg", .datatype(.money), .float(f)) }
        guard let m = MoneyObject(negative: f < 0, currency: "", whole: d.whole, fraction: String(d.fraction.prefix(5))) else {
            throw I.error("script", "bad-make-arg", .datatype(.money), .float(f))
        }
        return m.units
    }

    static func units(_ I: Interpreter, _ v: Value, strict: Bool) throws(Signal) -> (Int128, String) {
        switch v {
        case .money(let m): return (m.units, m.currency)
        case .integer(let n): return (Int128(n) * MoneyObject.scale, "")
        case .float(let f), .percent(let f): return (try fromFloat(I, f, strict: strict), "")
        default: throw I.error("script", "invalid-type", .datatype(v.type))
        }
    }

    static func make(_ I: Interpreter, _ units: Int128, _ currency: String) throws(Signal) -> Value {
        guard units <= MoneyObject.limit, units >= -MoneyObject.limit else { throw I.error("math", "overflow") }
        return .money(MoneyObject(units: units, currency: currency))
    }

    public static func math(_ I: Interpreter, _ op: MathOp, _ a: Value, _ b: Value) throws(Signal) -> Value {
        let aMoney = a.type == .money, bMoney = b.type == .money
        if (op == .mul && aMoney && bMoney) || ((op == .div || op == .rem) && !aMoney && bMoney) {
            throw I.error("script", "invalid-type", .datatype(a.type))
        }
        let (x, c1) = try units(I, a, strict: false)
        let (y, c2) = try units(I, b, strict: false)
        if !c1.isEmpty && !c2.isEmpty && c1 != c2 { throw I.error("script", "wrong-denom", a, b) }
        let currency = c2.isEmpty ? c1 : c2
        let scale = MoneyObject.scale
        switch op {
        case .add: return try make(I, x + y, currency)
        case .sub: return try make(I, x - y, currency)
        case .mul:
            if x == 0 || y == 0 { return try make(I, 0, currency) }
            let ux = UInt128(x < 0 ? -x : x), uy = UInt128(y < 0 ? -y : y)
            let (hi, lo) = ux.multipliedFullWidth(by: uy)
            guard hi < UInt128(scale) else { throw I.error("math", "overflow") }
            let (q, _) = UInt128(scale).dividingFullWidth((hi, lo))
            // a zero product from non-zero factors is an error too
            guard q != 0, q <= UInt128(MoneyObject.limit) else { throw I.error("math", "overflow") }
            let r = Int128(q)
            return try make(I, (x < 0) != (y < 0) ? -r : r, currency)
        case .div:
            if y == 0 { throw I.error("math", "zero-divide") }
            if x == 0 { return aMoney && bMoney ? .float(0) : try make(I, 0, currency) }
            let q = x * scale / y
            guard q != 0, q <= MoneyObject.limit, q >= -MoneyObject.limit else { throw I.error("math", "overflow") }
            if aMoney && bMoney { return .float(double(MoneyObject(units: q, currency: ""))) }
            return try make(I, q, currency)
        case .rem:
            if y == 0 { throw I.error("math", "zero-divide") }
            return try make(I, x % y, currency)
        }
    }

    /// Ordering for `<` and friends: nil when the currencies differ.
    public static func order(_ a: Value, _ b: Value) -> Int? {
        func cmp(_ x: Int128, _ y: Int128) -> Int { x < y ? -1 : (x > y ? 1 : 0) }
        switch (a, b) {
        case (.money(let x), .money(let y)):
            if !x.currency.isEmpty && !y.currency.isEmpty && x.currency != y.currency { return nil }
            return cmp(x.units, y.units)
        case (.money(let x), .integer(let n)): return cmp(x.units, Int128(n) * MoneyObject.scale)
        case (.integer(let n), .money(let y)): return cmp(Int128(n) * MoneyObject.scale, y.units)
        case (.money(let x), .float(let f)), (.money(let x), .percent(let f)): return orderFloat(x, f)
        case (.float(let f), .money(let y)), (.percent(let f), .money(let y)): return orderFloat(y, f).map { -$0 }
        default: return nil
        }
    }

    private static func orderFloat(_ m: MoneyObject, _ f: Double) -> Int? {
        if f.isNaN { return nil }
        let a = Swift.abs(f)
        if a > 0 && a < 1e-5 { return m.units == 0 ? (f > 0 ? -1 : 1) : (m.units > 0 ? 1 : -1) }
        if a >= 1e17 { return f > 0 ? -1 : 1 }
        let d = decimal(a)
        guard let v = MoneyObject(negative: f < 0, currency: "", whole: d.whole, fraction: String(d.fraction.prefix(5))) else { return nil }
        if m.units != v.units { return m.units < v.units ? -1 : 1 }
        // equal to five digits: any further digit of the float decides
        if d.fraction.count > 5 { return f > 0 ? -1 : 1 }
        return 0
    }

    public static func equal(_ a: Value, _ b: Value) -> Bool {
        if case .money(let x) = a, case .money(let y) = b {
            return (x.currency.isEmpty || y.currency.isEmpty || x.currency == y.currency) && x.units == y.units
        }
        return order(a, b) == 0
    }

    public static func strictEqual(_ a: Value, _ b: Value) -> Bool {
        guard case .money(let x) = a, case .money(let y) = b else { return false }
        return x.currency == y.currency && x.units == y.units
    }

    /// `find`: types must match; a needle with a currency only matches that currency.
    public static func findEqual(_ cell: Value, _ needle: Value) -> Bool {
        guard case .money(let x) = cell, case .money(let y) = needle else { return false }
        if !y.currency.isEmpty && x.currency != y.currency { return false }
        return x.units == y.units
    }

    /// `sort`: generic money first, then by currency code, then by amount.
    public static func sortOrder(_ x: MoneyObject, _ y: MoneyObject) -> Int {
        if x.currency != y.currency {
            if x.currency.isEmpty { return -1 }
            if y.currency.isEmpty { return 1 }
            return x.currency < y.currency ? -1 : 1
        }
        return x.units < y.units ? -1 : (x.units > y.units ? 1 : 0)
    }

    /// upstream money/round. mode: 0 half away, 1 even, 2 down, 3 half-down, 4 floor, 5 ceiling, 6 half-ceiling.
    static func round(_ I: Interpreter, _ m: MoneyObject, scale: Value?, mode: Int) throws(Signal) -> Value {
        if m.units == 0 { return .money(m) }
        var s: Int128 = MoneyObject.scale
        if let scale {
            switch scale {
            case .money(let sm): s = sm.magnitude
            case .integer(let n): s = Int128(n < 0 ? -Int64(n) : Int64(n)) * MoneyObject.scale
            case .float(let f):
                let u = try fromFloat(I, f, strict: true)
                s = u < 0 ? -u : u
            default: throw I.error("script", "not-related", .word("round"), .datatype(scale.type))
            }
        }
        if s == 0 { return .money(m) }
        let negative = m.units < 0
        let value = m.magnitude
        let lower = value % s
        let upper = s - lower
        let half = lower * 2 == s
        let up = value + upper, down = value - lower
        let away = lower < upper ? down : up
        var r: Int128
        switch mode {
        case 2: r = down
        case 4: r = negative ? up : down
        case 5: r = negative ? down : up
        case 1: r = (half && (value / MoneyObject.scale) % 2 == 0) ? down : away
        case 3: r = half ? down : away
        case 6: r = half ? (negative ? down : up) : away
        default: r = away
        }
        if lower == 0 { r = value }
        return try make(I, negative ? -r : r, m.currency)
    }
}
