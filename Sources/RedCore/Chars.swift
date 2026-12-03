// Text is held as arrays of Unicode scalar values (UInt32). These helpers let scanning code
// compare them against character literals: `c == "["` and `case "[":`.

@inline(__always) func == (l: UInt32, r: Unicode.Scalar) -> Bool { l == r.value }
@inline(__always) func != (l: UInt32, r: Unicode.Scalar) -> Bool { l != r.value }
@inline(__always) func ~= (pattern: Unicode.Scalar, value: UInt32) -> Bool { pattern.value == value }

@inline(__always) func isDigit(_ c: UInt32) -> Bool { c >= 48 && c <= 57 }
@inline(__always) func isBlank(_ c: UInt32) -> Bool { c == 32 || c == 9 || c == 13 || c == 10 }
@inline(__always) func isHexDigit(_ c: UInt32) -> Bool {
    (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
}
@inline(__always) func hexValue(_ c: UInt32) -> UInt32 {
    if c >= 48 && c <= 57 { return c - 48 }
    if c >= 65 && c <= 70 { return c - 55 }
    return c - 87
}

func scalars(_ s: String) -> ContiguousArray<UInt32> {
    ContiguousArray(s.unicodeScalars.lazy.map { $0.value })
}

func string(_ s: ContiguousArray<UInt32>, _ from: Int, _ to: Int) -> String {
    var out = String.UnicodeScalarView()
    var i = from
    while i < to {
        out.append(Unicode.Scalar(s[i]) ?? "\u{FFFD}")
        i += 1
    }
    return String(out)
}
