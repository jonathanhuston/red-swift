import Foundation
import Testing

/// Regression tests for the defects found by the whole-branch review. Each snippet runs in its
/// own `red` process, because most of these used to end in a Swift runtime trap.
private func runSnippet(_ code: String, in directory: URL? = nil) throws -> (status: Int32, output: String) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let process = Process()
    process.executableURL = root.appendingPathComponent(".build/debug/red")
    process.arguments = ["-e", code]
    if let directory { process.currentDirectoryURL = directory }
    let out = Pipe()
    process.standardOutput = out
    process.standardError = Pipe()
    process.standardInput = FileHandle.nullDevice
    try process.run()
    // a snippet that hangs must fail the test, not stall it
    let deadline = DispatchTime.now() + 30
    DispatchQueue.global().asyncAfter(deadline: deadline) { if process.isRunning { process.terminate() } }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, text)
}

/// The printed lines of a snippet (without the console's `== value` echo).
private func printed(_ code: String, in directory: URL? = nil) throws -> String {
    let r = try runSnippet(code, in: directory)
    let lines = r.output.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("== ") }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + (r.status == 0 || r.status == 1 ? "" : " [exit \(r.status)]")
}

private func scratch(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("red-swift-review-\(name)-\(getpid())")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func deleteRefusesANonEmptyFolder() throws {
    let dir = try scratch("delete")
    defer { try? FileManager.default.removeItem(at: dir) }
    let code = "make-dir/deep %t/sub/ write %t/sub/a.txt {x} print delete %t/ print exists? %t/sub/a.txt print delete %t/sub/a.txt print delete %t/sub/ print delete %t/ print exists? %t/"
    #expect(try printed(code, in: dir) == "false\ntrue\ntrue\ntrue\ntrue\nfalse")
}

@Test func cyclicObjectsAndMapsCompare() throws {
    #expect(try printed("a: object [n: 1 link: none] b: object [n: 1 link: none] a/link: b b/link: a print a = b print a == b") == "true\ntrue")
    #expect(try printed("m: #[] m/a: m n: #[] n/a: n print m = n") == "true")
}

@Test func writeLinesEndsASingleValueWithANewline() throws {
    let dir = try scratch("lines")
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try printed("write/lines/append %log.txt {first} write/lines/append %log.txt {second} print mold read %log.txt", in: dir) == #""first^/second^/""#)
}

@Test func userErrorsShowTheirMessage() throws {
    #expect(try printed(#"do make error! "boom""#).hasPrefix("*** User Error: boom"))
}

@Test func traceCallbackErrorsAndThrowsKeepTheirPayload() throws {
    #expect(try printed("print error? try [do/trace [1 + 2] func [event code offset value ref frame][1 / 0]]") == "true")
    #expect(try printed("print catch [do/trace [1 + 2] func [event code offset value ref frame][throw 42]]") == "42")
    #expect(
        try printed("catch [do/trace [throw 9] func [e c o v r f][]] catch [do/trace [throw 8] func [e c o v r f][if e = 'throw [print {throw seen}]]]")
            == "throw seen")
}

@Test func callWithoutShellDoesNotInterpretShellSyntaxAndTakesLargeInput() throws {
    // without /shell, shell operators are refused (exit status 255, as upstream's child) and words are passed as they are
    #expect(try printed("out: copy {} print call/wait/output {echo hi; echo there} out print mold out") == "255\n\"\"")
    #expect(try printed(#"out: copy {} call/wait/output {echo "a b" c} out print mold out"#) == #""a b c^/""#)
    #expect(try printed("out: copy {} call/wait/shell/output {echo hi; echo there} out print mold out") == #""hi^/there^/""#)
    #expect(try printed("s: append/dup copy {} {x} 500000 out: copy {} call/wait/input/output {cat} s out print length? out") == "500000")
}

@Test func seriesSurviveBeingShrunkByUserCodeMidOperation() throws {
    #expect(try printed("b: {hgfedcba} sort/compare b func [x y][clear b true] print mold b") == #""""#)
    #expect(try printed("b: #{0807060504030201} sort/compare b func [x y][clear b true] print mold b") == "#{}")
    let owned = "o: object [s: [1 2 3 4 5 6] done?: no on-deep-change*: func [owner word target action new index part][unless done? [done?: yes clear s]]] "
    #expect(try printed(owned + "reverse o/s print mold o/s") == "[]")
    #expect(try printed(owned + "random o/s print mold o/s") == "[]")
}

@Test func changeWithTheSeriesItselfKeepsTheData() throws {
    #expect(try printed("s: [1 2 3] change s s print mold s") == "[1 2 3]")
    #expect(try printed("s: [1 2 3 4] change next s s print mold s") == "[1 1 2 3 4]")
    #expect(try printed("s: {abc} change s s print mold s") == #""abc""#)
    #expect(try printed("v: make vector! [1 2 3] try [change v [9.5]] print mold v") == "make vector! [1 2 3]")
}

@Test func binaryMapKeysAreCopied() throws {
    #expect(try printed("b: #{01} m: make map! [] put m b 1 append b 2 print mold select m #{01}") == "1")
}

@Test func forallAndRemoveEachTakeEverySeries() throws {
    #expect(try printed("b: #{010203} forall b [prin b/1] print {}") == "123")
    #expect(try printed("b: #{010203} remove-each x b [x = 2] print mold b") == "#{0103}")
    #expect(try printed("v: make vector! [1 2 3] forall v [prin v/1] remove-each x v [x = 2] print mold v") == "123make vector! [1 3]")
}

@Test func outOfRangeNumbersRaiseErrorsInsteadOfTrapping() throws {
    for code in [
        "print even? 1e300", "print odd? 1.#INF", "print even? 1.#NaN",
        "t: 1e300 * 0:0:1 print t/hour", "t: 1.#NaN * 0:0:1 print t/hour",
        "d: 1-Jan-2000/10:00 print d + 1.#INF", "d: 1-Jan-2000/10:00 print d - 1.#NaN",
        "d: 1-Jan-2000/10:00 print d + (1e300 * 0:0:1)", "d: 1-Jan-2000/10:00 d/second: 1.#NaN print d",
        "d: 1-Jan-2000/10:00 d/hour: 1e300 print d", "print make date! [2000 1 1 10 20 1.#NaN]",
        "print absolute -2147483648x0",
        "v: make vector! [#\"a\" #\"b\"] v + 2147483647 print pick [1 2] v/1",
        "v: make vector! [char! 32 [#\"a\"]] v - 200 print to integer! v/1",
        "print to vector! 1e300", "print make vector! 1.#INF",
        "print make image! 2147483647x2147483647",
    ] {
        let r = try runSnippet(code + " print {alive}")
        // an error is fine, a dead process is not (traps exit with a signal status)
        #expect(r.status == 0 || r.status == 1, "\(code) -> exit \(r.status)")
    }
}

@Test func imageChangeWithAnEmptyImageStaysInRange() throws {
    #expect(try printed("i: make image! 2x2 e: make image! 0x0 j: change i e print index? j print length? copy j") == "1\n4")
}
