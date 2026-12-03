import Foundation
import RedCore
import RedView

setvbuf(stdout, nil, _IOLBF, 0)
ViewBoot.install()

var args = Array(CommandLine.arguments.dropFirst())

func usage() {
    print("""
        usage: red [file.red [args...]]     run a script, or start the console with no file
               red -e "code"                evaluate code and print the result
               red --boot-report            list problems found while loading the environment
               red --conform file...        run upstream quick-test files and report pass rates
        """)
}

switch args.first {
case "--help", "-h":
    usage()
    exit(0)
case "--roundtrip":
    var failures = 0
    var files = 0
    for path in args.dropFirst() {
        guard let data = FileManager.default.contents(atPath: path) else { continue }
        files += 1
        if let problem = RoundTrip.check(String(decoding: data, as: UTF8.self)) {
            failures += 1
            print("\(path): \(problem)")
        }
    }
    print("\(files) files, \(failures) failures")
    exit(failures == 0 ? 0 : 1)
case "--specs":
    let I = Interpreter()
    I.loadSpecsOnly()
    for (name, slots) in I.nativeSlotTable() { print("\(name): \(slots)") }
    exit(0)
case "--spike":
    let seconds = args.dropFirst().first.flatMap { Double($0) } ?? 1.5
    for line in Spike.run(seconds: seconds) { print(line) }
    exit(0)
case "--boot-report":
    let I = Interpreter.booted()
    if args.count > 1 { ViewBoot.boot(I, engine: args[1]) }
    for p in I.bootProblems { print(p) }
    print("\(I.bootProblems.count) boot problems")
    exit(I.bootProblems.isEmpty ? 0 : 1)
case "--conform":
    exit(Conformance.runCLI(Array(args.dropFirst())))
default:
    break
}

let I = Interpreter.booted()

func finish(_ outcome: Outcome, echo: Bool) -> Int32? {
    switch outcome {
    case .value(let v):
        if echo, let line = I.resultLine(v) { print(line) }
        return nil
    case .failed(let text):
        print(text)
        return 1
    case .quit(let status):
        exit(status)
    case .halted:
        print("(halted)")
        return 1
    }
}

if args.first == "-e" {
    let code = args.dropFirst().joined(separator: " ")
    exit(finish(I.execute(code), echo: true) ?? 0)
}

if let path = args.first {
    guard let data = FileManager.default.contents(atPath: path) else {
        print("*** Access Error: cannot open: \(path)")
        exit(1)
    }
    I.scriptArgs = Array(args.dropFirst())
    // a script that names the View module in its header gets the GUI loaded first
    let head = String(decoding: data.prefix(2000), as: UTF8.self)
    if head.contains("Needs:") && head.range(of: "View", options: .caseInsensitive) != nil {
        ViewBoot.boot(I, engine: head.contains("GUI-engine: 'test") ? "test" : "native")
        for p in I.bootProblems { print("boot: \(p)") }
    }
    exit(finish(I.execute(String(decoding: data, as: UTF8.self), isScript: true), echo: false) ?? 0)
}

// console
print("--== Red (red-swift) ==--")
print("Type HELP for starting information.\n")
var pending = ""
while true {
    print(pending.isEmpty ? ">> " : "    ", terminator: "")
    fflush(stdout)
    guard let line = readLine(strippingNewline: true) else {
        print("")
        break
    }
    pending += pending.isEmpty ? line : "\n" + line
    // keep reading while a bracket or string is still open
    do {
        _ = try Lexer(pending).scanAll()
    } catch {
        if error.kind == .missing && error.what != "[" && error.what != "(" && error.what != "{" && error.what != "\"" {
            continue
        }
    }
    let code = pending
    pending = ""
    if code.trimmingCharacters(in: .whitespaces).isEmpty { continue }
    _ = finish(I.execute(code), echo: true)
}
