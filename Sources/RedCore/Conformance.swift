import Foundation

/// Runs upstream quick-test files (tests/source/units/*.red) against this interpreter.
/// The quick-test words are provided natively and each file is evaluated one expression at a
/// time, so an error only costs the test it happens in.
public enum Conformance {
    public struct Report {
        public var file: String
        public var passed = 0
        public var failed = 0
        public var errors = 0
        /// Assertions written in the file, counted lexically.
        public var total = 0
        /// Assertions that never ran because an error cut their test short.
        public var skipped = 0
        public var notes: [String] = []
        /// Passed assertions out of those that ran or should have run.
        public var rate: Double {
            let n = passed + failed + skipped
            return n == 0 ? 0 : Double(passed) / Double(n)
        }
    }

    private static func countAsserts(_ buf: BlockBuffer) -> Int {
        var n = 0
        for cell in buf.cells {
            if case .word(let w) = cell, w.name.hasPrefix("--assert") { n += 1 }
            if let b = cell.anyBlock { n += countAsserts(b.buf) }
        }
        return n
    }

    public static func run(path: String, maxNotes: Int = 12) -> Report {
        var report = Report(file: (path as NSString).lastPathComponent)
        guard let data = FileManager.default.contents(atPath: path) else {
            report.notes.append("cannot read file")
            return report
        }
        let I = Interpreter.booted()
        I.output = { _ in }
        I.maxDepth = 800
        // GUI test files name their engine in the header: Config: [GUI-engine: 'test]
        let head = String(decoding: data.prefix(1500), as: UTF8.self)
        // (a few unit files use View without naming it: they look at system/view first)
        let needsView = head.contains("Needs:") && head.range(of: "View", options: .caseInsensitive) != nil
        if needsView || data.range(of: Data("system/view".utf8)) != nil {
            let engine = head.contains("GUI-engine: 'test") ? "test" : "native"
            Interpreter.viewBooter?(I, engine)
        }
        var current = ""
        // RED_CONFORM_PROGRESS=1 names each test on stderr as it starts (to find one that hangs)
        let progress = ProcessInfo.processInfo.environment["RED_CONFORM_PROGRESS"] != nil
        var asserts = 0

        func note(_ s: String) {
            if report.notes.count < maxNotes { report.notes.append(s) }
        }
        I.defNew("~~~start-file~~~", "[title]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.defNew("~~~end-file~~~", "[]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.defNew("===start-group===", "[title]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.defNew("===end-group===", "[]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.defNew("--test--", "[title]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            current = Molder.form(I.stack[b])
            if progress { FileHandle.standardError.write(Data((current + "\n").utf8)) }
            asserts = 0
            return .unset
        }
        I.defNew("--assert", "[value]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            asserts += 1
            if I.stack[b].isTruthy {
                report.passed += 1
            } else {
                report.failed += 1
                note("FAIL \(current) #\(asserts)")
            }
            return .unset
        }
        I.defNew("--assertf~=", "[x y e]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            asserts += 1
            var ok = false
            if let x = Numeric.double(I.stack[b]), let y = Numeric.double(I.stack[b + 1]), let e = Numeric.double(I.stack[b + 2]) {
                let diff = abs(x - y)
                ok = diff <= e || diff <= e * Swift.max(abs(x), abs(y))
            }
            if ok {
                report.passed += 1
            } else {
                report.failed += 1
                note("FAIL \(current) #\(asserts)")
            }
            return .unset
        }
        I.defNew("--assert-printed?", "[msg]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.defNew("--assert-red-printed?", "[msg]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .unset }
        I.setGlobal("qt-file-name", .none)
        // quick-test's scratch folder for files the tests write
        let tmp = NSTemporaryDirectory() + "red-swift-qt/"
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        I.setGlobal("qt-tmp-dir", .file(Str(StringBuffer(tmp))))
        I.setGlobal("qt-tmp-file", .file(Str(StringBuffer(tmp + "testfile.txt"))))

        let text = String(decoding: data, as: UTF8.self)
        guard let header = Interpreter.headerRange(in: text) else {
            report.notes.append("no Red header")
            return report
        }
        let buf: BlockBuffer
        do {
            buf = try Lexer(String(text[header.lowerBound...])).scanAll()
        } catch {
            report.notes.append("lex error line \(error.line): \(error.what) at \(error.near)")
            return report
        }
        I.bind(buf, to: I.global)
        I.scriptFile = path
        // resolve #if / #do / #switch in the test file; quick-test's own include is skipped below
        var k = 0
        while k + 1 < buf.cells.count {
            if case .issue(let w) = buf.cells[k], w.name.lowercased() == "include", case .file(let f) = buf.cells[k + 1],
                f.string.hasSuffix("quick-test.red")
            {
                buf.cells.removeSubrange(k..<(k + 2))
                buf.nl = nil
                break
            }
            k += 1
        }
        FileManager.default.changeCurrentDirectoryPath((path as NSString).deletingLastPathComponent)
        try? I.preprocessUser(buf, file: path)
        report.total = countAsserts(buf)
        let dir = (path as NSString).deletingLastPathComponent
        FileManager.default.changeCurrentDirectoryPath(dir)

        var pc = 2
        while pc < buf.cells.count {
            // quick-test's own include is replaced by the native words above
            if case .issue(let w) = buf.cells[pc], w.name.lowercased() == "include", pc + 1 < buf.cells.count {
                pc += 2
                continue
            }
            let at = pc
            I.budget = 30_000_000
            do {
                I.nearBuf = buf
                I.nearPos = pc
                _ = try I.evalExpr(buf, &pc)
            } catch {
                report.errors += 1
                switch I.outcome(of: error) {
                case .failed(let msg):
                    note("ERROR \(current): \(msg.split(separator: "\n").first ?? "")")
                case .halted:
                    note("ERROR \(current): did not finish (step budget)")
                case .quit:
                    note("ERROR \(current): quit")
                    return report
                default: break
                }
                // resume at the next test or group marker; assertions passed over count as skipped
                if case .word(let w) = buf.cells[at], w.name.hasPrefix("--assert") { report.skipped += 1 }
                pc = Swift.max(pc, at + 1)
                while pc < buf.cells.count {
                    if case .word(let w) = buf.cells[pc] {
                        if w.name == "--test--" || w.name.hasPrefix("===") || w.name.hasPrefix("~~~") { break }
                        if w.name.hasPrefix("--assert") { report.skipped += 1 }
                    }
                    pc += 1
                }
            }
        }
        return report
    }

    /// `red --conform [--notes] file...`; prints one line per file and returns a process status.
    public static func runCLI(_ args: [String]) -> Int32 {
        var notes = false
        var files: [String] = []
        for a in args {
            if a == "--notes" {
                notes = true
            } else {
                // absolute, because each run changes into the test's own folder
                files.append(URL(fileURLWithPath: a).standardizedFileURL.path)
            }
        }
        var passed = 0
        var total = 0
        for f in files {
            let r = run(path: f, maxNotes: notes ? 400 : 0)
            passed += r.passed
            total += r.passed + r.failed + r.skipped
            let pct = String(format: "%5.1f%%", r.rate * 100)
            print("\(pct)  \(r.passed)/\(r.passed + r.failed + r.skipped)  failed \(r.failed)  skipped \(r.skipped)  errors \(r.errors)  \(r.file)")
            if notes { for n in r.notes { print("    " + n) } }
        }
        if files.count > 1 {
            print(String(format: "%5.1f%%  %d/%d  overall", total == 0 ? 0 : Double(passed) / Double(total) * 100, passed, total))
        }
        return 0
    }
}
