import Foundation
import RedCore
import RedView

setvbuf(stdout, nil, _IOLBF, 0)
ViewBoot.install()

var args = Array(CommandLine.arguments.dropFirst())

// options that may come before a script: --headless, --snapshot file.png, --after seconds
var snapshotPath: String?
var snapshotAfter = 1.0
/// Scripted input: "click 170,210; wait 0.5; click 70,405"
var scriptedEvents: String?
while let first = args.first, first.hasPrefix("--") {
    if first == "--headless" {
        ViewBoot.headless = true
        args.removeFirst()
    } else if first == "--snapshot", args.count >= 2 {
        snapshotPath = args[1]
        args.removeFirst(2)
    } else if first == "--events", args.count >= 2 {
        scriptedEvents = args[1]
        args.removeFirst(2)
    } else if first == "--after", args.count >= 2 {
        snapshotAfter = Double(args[1]) ?? 1.0
        args.removeFirst(2)
    } else {
        break
    }
}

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
        if let script = scriptedEvents {
            // each step fires from a timer, so it arrives through the normal event loop
            var at = 0.3
            for step in script.split(separator: ";") {
                let parts = step.split(separator: " ")
                guard parts.count == 2 else { continue }
                if parts[0] == "wait" {
                    at += Double(parts[1]) ?? 0
                } else if parts[0] == "click" {
                    let xy = parts[1].split(separator: ",").compactMap { Double($0) }
                    guard xy.count == 2 else { continue }
                    let t = Timer(timeInterval: at, repeats: false) { _ in
                        MainActor.assumeIsolated { ViewBoot.appKit?.postClick(x: xy[0], y: xy[1]) }
                    }
                    RunLoop.main.add(t, forMode: .default)
                    at += 0.15
                }
            }
        }
        if let path = snapshotPath {
            // write a PNG of the first window after a delay, then leave
            let t = Timer(timeInterval: snapshotAfter, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let data = ViewBoot.appKit?.snapshot() {
                        try? data.write(to: URL(fileURLWithPath: path))
                        print("snapshot written to \(path)")
                    } else {
                        print("snapshot: no window to capture")
                    }
                    exit(0)
                }
            }
            RunLoop.main.add(t, forMode: .default)
        }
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
