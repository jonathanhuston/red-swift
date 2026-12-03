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
if let wanted = ProcessInfo.processInfo.environment["RED_APPEARANCE"], wanted == "light" || wanted == "dark" {
    ViewBoot.appearance = wanted
}
while let first = args.first, first.hasPrefix("--") {
    if first == "--appearance", args.count >= 2, ["light", "dark", "auto"].contains(args[1]) {
        ViewBoot.appearance = args[1] == "auto" ? nil : args[1]
        args.removeFirst(2)
    } else if first == "--headless" {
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
               red --appearance light|dark  force light or dark windows (default: follow the system;
                                            RED_APPEARANCE=light|dark does the same)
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
    I.setScriptArguments(Array(args.dropFirst()))
    I.scriptFile = URL(fileURLWithPath: path).standardizedFileURL.path
    // as upstream's do-file: a script runs with its own folder as the current directory
    let scriptDir = URL(fileURLWithPath: I.scriptFile!).deletingLastPathComponent().path
    FileManager.default.changeCurrentDirectoryPath(scriptDir)
    _ = I.execute("change-dir to-file " + Molder.mold(.str(scriptDir + "/")))
    // As in upstream's console, View is always there for a script, with or without `Needs: View`
    // (loading it takes about 20 ms; no window system is touched until a window is shown).
    let head = String(decoding: data.prefix(2000), as: UTF8.self)
    do {
        ViewBoot.boot(I, engine: head.contains("GUI-engine: 'test") ? "test" : "native")
        for p in I.bootProblems { print("boot: \(p)") }
        if let script = scriptedEvents {
            // each step fires from a timer, so it arrives through the normal event loop
            var at = 0.3
            for step in script.split(separator: ";") {
                let parts = step.split(separator: " ")
                guard parts.count >= 2 else { continue }
                if parts[0] == "wait" {
                    at += Double(parts[1]) ?? 0
                } else if parts[0] == "menu" {
                    let id = String(parts[1])
                    let t = Timer(timeInterval: at, repeats: false) { _ in
                        MainActor.assumeIsolated {
                            if ViewBoot.appKit?.pickMenu(id) != true { print("menu item not found: \(id)") }
                        }
                    }
                    RunLoop.main.add(t, forMode: .default)
                    at += 0.2
                } else if parts[0] == "type" {
                    // "type hello" or "type hello\n" (a trailing \n presses Return)
                    let text = String(parts[1]).replacingOccurrences(of: "\\n", with: "\n")
                    let t = Timer(timeInterval: at, repeats: false) { _ in
                        MainActor.assumeIsolated { ViewBoot.appKit?.postKeys(text) }
                    }
                    RunLoop.main.add(t, forMode: .default)
                    at += 0.3
                } else if parts[0] == "drag", parts.count == 3 {
                    // "drag 30,30 120,80"
                    let a = parts[1].split(separator: ",").compactMap { Double($0) }
                    let b = parts[2].split(separator: ",").compactMap { Double($0) }
                    guard a.count == 2, b.count == 2 else { continue }
                    let t = Timer(timeInterval: at, repeats: false) { _ in
                        MainActor.assumeIsolated { ViewBoot.appKit?.postDrag(fromX: a[0], fromY: a[1], toX: b[0], toY: b[1]) }
                    }
                    RunLoop.main.add(t, forMode: .default)
                    at += 0.3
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
ViewBoot.boot(I, engine: "native")
for p in I.bootProblems { print("boot: \(p)") }
// console-only words, as in upstream's console
I.bootSource("console", """
    q: :quit
    pwd: does [prin mold system/options/path: what-dir print ""]
    cd: func ['dir [file! word! path! unset!]][
        if unset? :dir [exit]
        change-dir to file! form dir
        system/options/path: what-dir
    ]
    ls: dir: func ['dir [any-type!] /local list][
        list: read either any [unset? :dir not file? :dir] [%./] [dir]
        foreach f list [prin [mold f "  "]]
        print ""
    ]
    """)
REPL(I).run()
