/// Self-check used by tests and `red --roundtrip`: lexing, molding, lexing again and molding again
/// must give the same text both times.
public enum RoundTrip {
    /// Returns nil when the text round-trips, otherwise a description of the problem.
    public static func check(_ text: String) -> String? {
        // money is molded with all five fractional digits here, so nothing is lost on the way back
        let savedDigits = Molder.moneyDigits
        Molder.moneyDigits = { 5 }
        defer { Molder.moneyDigits = savedDigits }
        let first: BlockBuffer
        do {
            first = try Lexer.load(text)
        } catch {
            return "line \(error.line): \(error.kind == .missing ? "missing" : "invalid") \(error.what) at \(error.near)"
        }
        let molded = Molder.mold(.block(Series(first)), only: true)
        let second: BlockBuffer
        do {
            second = try Lexer.load(molded)
        } catch {
            let lines = molded.split(separator: "\n", omittingEmptySubsequences: false)
            let ctx = error.line - 1 < lines.count ? String(lines[error.line - 1].prefix(100)) : ""
            return "re-lex line \(error.line): \(error.kind == .missing ? "missing" : "invalid") \(error.what) at \(error.near) | \(ctx)"
        }
        let again = Molder.mold(.block(Series(second)), only: true)
        if again == molded { return nil }
        let a = molded.split(separator: "\n", omittingEmptySubsequences: false)
        let b = again.split(separator: "\n", omittingEmptySubsequences: false)
        for i in 0..<Swift.min(a.count, b.count) where a[i] != b[i] {
            return "differs at molded line \(i + 1): \(a[i].prefix(80)) | \(b[i].prefix(80))"
        }
        return "differs in length: \(a.count) vs \(b.count) lines"
    }
}
