import Foundation
import RedCore
import RedView

// Milestone M0: lex a file and print it back, to exercise the lexer and `mold` from a terminal.
let args = CommandLine.arguments.dropFirst()
if args.first == "--roundtrip" {
    var failures = 0
    var files = 0
    for path in args.dropFirst() {
        guard let data = FileManager.default.contents(atPath: path) else { continue }
        files += 1
        let text = String(decoding: data, as: UTF8.self)
        if let problem = RoundTrip.check(text) {
            failures += 1
            print("\(path): \(problem)")
        }
    }
    print("\(files) files, \(failures) failures")
    exit(failures == 0 ? 0 : 1)
}
if args.first == "--spike" {
    let seconds = args.dropFirst().first.flatMap { Double($0) } ?? 1.5
    for line in Spike.run(seconds: seconds) { print(line) }
    exit(0)
}
guard let path = args.first else {
    print("usage: red <file.red>   (M0: lexes the file and prints it re-molded)")
    exit(0)
}
do {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    let buf = try Lexer.load(text)
    print(Molder.mold(.block(Series(buf)), only: true))
} catch let e as LexError {
    print("*** Syntax Error: (line \(e.line)) \(e.kind == .missing ? "missing" : "invalid") \(e.what) at \(e.near)")
    exit(1)
} catch {
    print("*** Access Error: cannot open: \(path)")
    exit(1)
}
