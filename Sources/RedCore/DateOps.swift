import Foundation

/// `date!` accessors and arithmetic.
public enum DateOps {
    /// Seconds since 1970-01-01 UTC.
    public static func instant(_ d: DateValue) -> Double {
        let days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day))
        return Double(days) * 86400 + (d.hasTime ? d.time - Double(d.zone) * 60 : 0)
    }

    /// Builds a date from a day number and a time of day that may be out of the 0..<86400 range.
    public static func make(days: Int, time: Double?, zone: Int) -> DateValue {
        var days = days
        var time = time
        if let t = time {
            if t.isFinite {
                let extra = (t / 86400).rounded(.down)
                days = days &+ safeInt(extra)
                time = Swift.abs(extra) < 9.0e15 ? t - extra * 86400 : 0
            } else {
                time = 0  // not a time of day at all
            }
        }
        // far enough for any year arithmetic to wrap as upstream's does, never far enough to overflow
        days = Swift.max(-1_000_000_000_000, Swift.min(1_000_000_000_000, days))
        let (y, m, d) = DateMath.civilFromDays(days)
        return DateValue(year: y, month: m, day: d, time: time, zone: zone)
    }

    static let fields = [
        "date", "year", "month", "day", "zone", "time", "hour", "minute", "second", "weekday", "yearday",
        "timezone", "week", "isoweek", "julian",
    ]

    private static func fieldIndex(_ sel: Value) -> Int {
        switch sel {
        case .integer(let n): return (n >= 1 && Int(n) <= fields.count) ? Int(n) : 0
        case .word(let w): return (fields.firstIndex(of: w.name.lowercased()) ?? -1) + 1
        default: return 0
        }
    }

    public static func isoWeek(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let wd = DateMath.weekday(y, m, d)
        let yd = DateMath.yearday(y, m, d)
        var week = (yd - wd + 10) / 7
        if week < 1 {
            week = isoWeek(y - 1, 12, 31)
        } else if week == 53 {
            let jan1 = DateMath.weekday(y + 1, 1, 1)
            if jan1 <= 4 { week = 1 }
        }
        return week
    }

    public static func field(_ d: DateValue, _ sel: Value) -> Value? {
        let y = Int(d.year)
        let m = Int(d.month)
        let day = Int(d.day)
        let t = d.time
        let h = (t / 3600).rounded(.down)
        let mi = ((t - h * 3600) / 60).rounded(.down)
        switch fieldIndex(sel) {
        case 1: return .date(DateValue(year: y, month: m, day: day))
        case 2: return .int(y)
        case 3: return .int(m)
        case 4: return .int(day)
        case 5, 12: return .time(Double(d.zone) * 60)
        case 6: return d.hasTime ? .time(t) : .none
        case 7: return .int(Int(h))
        case 8: return .int(Int(mi))
        case 9: return .float(t - h * 3600 - mi * 60)
        case 10: return .int(DateMath.weekday(y, m, day))
        case 11, 15: return .int(DateMath.yearday(y, m, day))
        case 13:
            // week of year, weeks starting on Sunday, week 1 containing January 1st
            let jan1 = DateMath.weekday(y, 1, 1) % 7
            return .int((DateMath.yearday(y, m, day) + jan1 - 1) / 7 + 1)
        case 14: return .int(isoWeek(y, m, day))
        default: return nil
        }
    }

    public static func setField(_ d: DateValue, _ sel: Value, _ v: Value) -> DateValue? {
        var days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day))
        let time: Double? = d.hasTime ? d.time : nil
        let zone = Int(d.zone)
        let idx = fieldIndex(sel)
        switch idx {
        case 2, 3, 4:
            guard let n = Numeric.int32(v) else { return nil }
            var y = Int(d.year)
            var m = Int(d.month)
            var day = Int(d.day)
            if idx == 2 { y = Int(n) } else if idx == 3 { m = Int(n) } else { day = Int(n) }
            // months and days roll over into the next unit
            y += (m - 1) >= 0 ? (m - 1) / 12 : -((12 - m) / 12)
            m = ((m - 1) % 12 + 12) % 12 + 1
            days = DateMath.daysFromCivil(y, m, 1) + day - 1
            return make(days: days, time: time, zone: zone)
        case 5, 12:
            switch v {
            case .time(let z): return make(days: days, time: time ?? 0, zone: safeInt(z / 60))
            case .integer(let z): return make(days: days, time: time ?? 0, zone: Int(z) * 60)
            default: return nil
            }
        case 6:
            switch v {
            case .time(let t): return make(days: days, time: t, zone: zone)
            case .none: return make(days: days, time: nil, zone: 0)
            default:
                guard let s = Numeric.double(v) else { return nil }
                return make(days: days, time: s, zone: zone)
            }
        case 7, 8, 9:
            guard let n = Numeric.double(v) else { return nil }
            let t = time ?? 0
            let h = (t / 3600).rounded(.down)
            let mi = ((t - h * 3600) / 60).rounded(.down)
            let s = t - h * 3600 - mi * 60
            let nt = idx == 7 ? n * 3600 + mi * 60 + s : (idx == 8 ? h * 3600 + n * 60 + s : h * 3600 + mi * 60 + n)
            return make(days: days, time: nt, zone: zone)
        case 11, 15:
            guard let n = Numeric.int32(v) else { return nil }
            return make(days: DateMath.daysFromCivil(Int(d.year), 1, 1) + Int(n) - 1, time: time, zone: zone)
        case 10:
            // move within the week: 1 is Monday, 7 Sunday; other numbers run on into nearby weeks
            guard let n = Numeric.int32(v) else { return nil }
            let current = DateMath.weekday(Int(d.year), Int(d.month), Int(d.day))
            return make(days: days + Int(n) - current, time: time, zone: zone)
        case 13:
            // first day of week n, weeks starting on Sunday and week 1 starting on January 1st
            guard let n = Numeric.int32(v) else { return nil }
            let jan1 = DateMath.daysFromCivil(Int(d.year), 1, 1)
            if n <= 1 { return make(days: jan1, time: time, zone: zone) }
            let sundayOffset = DateMath.weekday(Int(d.year), 1, 1) % 7
            return make(days: jan1 - sundayOffset + (Int(n) - 1) * 7, time: time, zone: zone)
        case 14:
            // Monday of ISO week n
            guard let n = Numeric.int32(v) else { return nil }
            let jan4 = DateMath.daysFromCivil(Int(d.year), 1, 4)
            let monday = jan4 - (DateMath.weekday(Int(d.year), 1, 4) - 1)
            return make(days: monday + (Int(n) - 1) * 7, time: time, zone: zone)
        case 1:
            guard case .date(let nd) = v else { return nil }
            return DateValue(year: Int(nd.year), month: Int(nd.month), day: Int(nd.day), time: time, zone: zone)
        default:
            return nil
        }
    }

    public static func math(_ I: Interpreter, _ op: MathOp, _ a: Value, _ b: Value) throws(Signal) -> Value {
        guard op == .add || op == .sub else { throw I.error("script", "not-related", .word(op.word), .datatype(.date)) }
        let sign = op == .add ? 1.0 : -1.0
        switch (a, b) {
        case (.date(let d), .integer(let n)):
            let days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day)) + Int(sign) * Int(n)
            return .date(make(days: days, time: d.hasTime ? d.time : nil, zone: Int(d.zone)))
        case (.date(let d), .time(let t)):
            let days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day))
            return .date(make(days: days, time: d.time + sign * t, zone: Int(d.zone)))
        case (.date(let d), .float(let f)):
            let days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day))
            let whole = f.rounded(.towardZero)
            let frac = (f - whole) * 86400
            return .date(make(days: days + safeInt(sign * whole), time: (d.hasTime || frac != 0) ? d.time + sign * frac : nil, zone: Int(d.zone)))
        case (.date(let x), .date(let y)) where op == .sub:
            let dx = DateMath.daysFromCivil(Int(x.year), Int(x.month), Int(x.day))
            let dy = DateMath.daysFromCivil(Int(y.year), Int(y.month), Int(y.day))
            return .int(dx - dy)
        case (.integer(let n), .date(let d)) where op == .add:
            let days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day)) + Int(n)
            return .date(make(days: days, time: d.hasTime ? d.time : nil, zone: Int(d.zone)))
        case (.time(let t), .date(let d)) where op == .add:
            let days = DateMath.daysFromCivil(Int(d.year), Int(d.month), Int(d.day))
            return .date(make(days: days, time: d.time + t, zone: Int(d.zone)))
        default:
            throw I.error("script", "invalid-type", .datatype(a.type == .date ? b.type : a.type))
        }
    }

    /// The current moment. `utc` drops the local zone offset.
    public static func now(utc: Bool, precise: Bool) -> DateValue {
        var tv = timeval()
        gettimeofday(&tv, nil)
        let zone = utc ? 0 : TimeZone.current.secondsFromGMT() / 60
        var secs = Double(tv.tv_sec) + Double(zone) * 60
        if precise { secs += Double(tv.tv_usec) / 1e6 }
        let days = Int((secs / 86400).rounded(.down))
        return make(days: days, time: secs - Double(days) * 86400, zone: zone)
    }
}
