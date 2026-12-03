import Foundation

/// Console input, child processes, HTTP and the remaining file natives.
extension Natives {
    static func registerProcess(_ I: Interpreter) {
        I.defNew("ask", "[\"Prompt the user for input\" question [string!] /hide /history blk [block!] return: [string!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let question = I.stack[b].anyString?.string ?? ""
            if I.on(b, 1) {
                // no echo
                guard let p = getpass(question) else { return .str("") }
                return .str(String(cString: p))
            }
            I.output(question)
            fflush(stdout)
            guard let line = I.readLineHook?() ?? readLine(strippingNewline: true) else { return .none }
            return .str(line)
        }
        I.defNew("input", "[\"Wait for console user input\"]") { (I: Interpreter, _: Int) throws(Signal) -> Value in
            fflush(stdout)
            guard let line = I.readLineHook?() ?? readLine(strippingNewline: true) else { return .none }
            return .str(line)
        }

        I.def("call", "cmd wait show console shell input in output out error err") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let cmd = I.stack[b].anyString?.string else { throw I.error("script", "invalid-arg", I.stack[b]) }
            let wantsOutput = I.on(b, 7)
            let wantsError = I.on(b, 9)
            let wait = I.on(b, 1) || wantsOutput || wantsError
            let process = Process()
            if I.on(b, 4) {
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", cmd]
            } else {
                // As upstream: without /shell the command is split into words (quotes, ~ and $VAR
                // understood) and run directly; shell operators and command substitution are refused.
                var words = wordexp_t()
                let status = wordexp(cmd, &words, WRDE_NOCMD)
                defer { if status == 0 { wordfree(&words) } }
                var argv: [String] = []
                if status == 0, let list = words.we_wordv {
                    for i in 0..<Int(words.we_wordc) {
                        if let w = list[i] { argv.append(String(cString: w)) }
                    }
                }
                var executable: String?
                if let first = argv.first {
                    if first.contains("/") {
                        executable = first
                    } else {
                        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
                        for dir in path.split(separator: ":") {
                            let candidate = String(dir) + "/" + first
                            if FileManager.default.isExecutableFile(atPath: candidate) {
                                executable = candidate
                                break
                            }
                        }
                    }
                }
                guard let executable, FileManager.default.isExecutableFile(atPath: executable) else {
                    // upstream's child reports the problem and exits with -1
                    let reason = status == 0 ? "command not found" : "cannot parse the command without /shell (shell operators need call/shell)"
                    FileHandle.standardError.write(Data("call: \(reason): \(cmd)\n".utf8))
                    return .integer(255)
                }
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = Array(argv.dropFirst())
            }
            let outPipe = Pipe()
            let errPipe = Pipe()
            if wantsOutput { process.standardOutput = outPipe } else if !I.on(b, 3) && !wait { process.standardOutput = FileHandle.nullDevice }
            if wantsError { process.standardError = errPipe }
            var inputData: Data?
            if I.on(b, 5) {
                switch I.stack[b + 6] {
                case .binary(let bin): inputData = Data(bin.buf.bytes[bin.head...])
                case .file(let f): inputData = FileManager.default.contents(atPath: I.localPath(f.string))
                default: inputData = Data(Molder.form(I.stack[b + 6]).utf8)
                }
            }
            let inPipe = Pipe()
            if inputData != nil { process.standardInput = inPipe }
            do {
                try process.run()
            } catch {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            if let inputData {
                // fed from another thread, so a child that answers before it has read everything cannot block us
                let writer = inPipe.fileHandleForWriting
                DispatchQueue.global().async {
                    try? writer.write(contentsOf: inputData)
                    try? writer.close()
                }
            }
            if !wait { return .integer(process.processIdentifier) }
            // drain both pipes on other threads before waiting, so a chatty child cannot block on a full pipe
            final class Collected: @unchecked Sendable {
                var out = Data()
                var err = Data()
            }
            let collected = Collected()
            let group = DispatchGroup()
            if wantsOutput {
                group.enter()
                DispatchQueue.global().async {
                    collected.out = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
            }
            if wantsError {
                group.enter()
                DispatchQueue.global().async {
                    collected.err = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
            }
            process.waitUntilExit()
            group.wait()
            let outData = collected.out
            let errData = collected.err
            @MainActor func deliver(_ data: Data, to target: Value) throws(Signal) {
                switch target {
                case .string(let s):
                    try SeriesOps.insertText(I, s.buf, at: s.buf.s.count, scalars(String(decoding: data, as: UTF8.self)), action: "append")
                case .binary(let bin):
                    bin.buf.bytes.append(contentsOf: data)
                case .file(let f):
                    FileManager.default.createFile(atPath: I.localPath(f.string), contents: data)
                default: break
                }
            }
            if wantsOutput { try deliver(outData, to: I.stack[b + 8]) }
            if wantsError { try deliver(errData, to: I.stack[b + 10]) }
            return .integer(process.terminationStatus)
        }

        I.def("browse", "url") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString?.string else { return .unset }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = [s]
            try? p.run()
            return .unset
        }
        I.def("query", "target") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString?.string,
                let attrs = try? FileManager.default.attributesOfItem(atPath: I.localPath(s)),
                let date = attrs[.modificationDate] as? Date
            else { return .none }
            let secs = date.timeIntervalSince1970
            let days = Int((secs / 86400).rounded(.down))
            return .date(DateOps.make(days: days, time: secs - Double(days) * 86400, zone: 0))
        }
        I.def("rename", "from to") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let from = I.stack[b].anyString?.string, let to = I.stack[b + 1].anyString?.string else { return .none }
            do {
                try FileManager.default.moveItem(atPath: I.localPath(from), toPath: I.localPath(to))
            } catch {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            return I.stack[b + 1]
        }

        // read and write on http(s) URLs
        I.readHook = { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .url(let u) = I.stack[b], let url = URL(string: Molder.mold(.url(u))) else {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            let (status, headers, data) = try Natives.http(I, URLRequest(url: url), source: I.stack[b])
            return Natives.httpResult(I, status: status, headers: headers, data: data, binary: I.on(b, 5), lines: I.on(b, 6), info: I.on(b, 7))
        }
        I.writeHook = { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .url(let u) = I.stack[b], let url = URL(string: Molder.mold(.url(u))) else {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            @MainActor func body(_ v: Value) -> Data {
                switch v {
                case .binary(let bin): return Data(bin.buf.bytes[bin.head...])
                case .none: return Data()
                default: return Data(Molder.form(v).utf8)
                }
            }
            if case .block(let spec) = I.stack[b + 1] {
                // [METHOD [Header: "value" ...] body]
                let cells = Array(spec.buf.cells[spec.head...])
                if let m = cells.first?.anyWord { request.httpMethod = m.name.uppercased() }
                if cells.count > 1, case .block(let hs) = cells[1] {
                    let h = Array(hs.buf.cells[hs.head...])
                    var k = 0
                    while k + 1 < h.count {
                        if let name = h[k].anyWord?.name { request.setValue(Molder.form(h[k + 1]), forHTTPHeaderField: name) }
                        k += 2
                    }
                }
                if cells.count > 2 { request.httpBody = body(cells[2]) }
            } else {
                request.httpBody = body(I.stack[b + 1])
            }
            let (status, headers, data) = try Natives.http(I, request, source: I.stack[b])
            return Natives.httpResult(I, status: status, headers: headers, data: data, binary: I.on(b, 2), lines: I.on(b, 3), info: I.on(b, 4))
        }
    }

    /// Runs a request to completion (the caller is synchronous Red code).
    static func http(_ I: Interpreter, _ request: URLRequest, source: Value) throws(Signal) -> (Int, [String: String], Data) {
        final class Box: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
            var failed = false
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.failed = error != nil
            done.signal()
        }.resume()
        done.wait()
        guard !box.failed, let http = box.response as? HTTPURLResponse else {
            throw I.error("access", "no-connect", source)
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields { headers["\(k)"] = "\(v)" }
        return (http.statusCode, headers, box.data ?? Data())
    }

    static func httpResult(_ I: Interpreter, status: Int, headers: [String: String], data: Data, binary: Bool, lines: Bool, info: Bool) -> Value {
        var payload: Value
        if binary {
            payload = .binary(Bin(BinaryBuffer(ContiguousArray(data))))
        } else {
            let text = String(decoding: data, as: UTF8.self)
            if lines {
                var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map { Value.str(String($0)) }
                if text.hasSuffix("\n") { parts.removeLast() }
                payload = .block(parts)
            } else {
                payload = .str(text)
            }
        }
        guard info else { return payload }
        let m = MapObject()
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { m.put(.word(Word(k)), .str(v)) }
        return .block([.int(status), .map(m), payload])
    }
}
