import Foundation

/// Console, file and process natives, plus the routines from environment/routines.red.
extension Natives {
    static func registerIO(_ I: Interpreter) {
        I.defNew("quit-return", "[\"Stops evaluation and exits the program with a given status\" status [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if case .integer(let s) = I.stack[b] { I.quitStatus = s }
            throw Signal.quit
        }
        I.defNew("set-quiet", "[\"Set an object's field to a value without triggering object's events\" word [word! set-word!] value [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let w = I.stack[b].anyWord, let c = w.ctx else { return I.stack[b + 1] }
            if c.kind == .function {
                if c.frameBase >= 0 { I.stack[c.frameBase + Int(w.index)] = I.stack[b + 1] }
            } else if w.index >= 0 {
                c.values[Int(w.index)] = I.stack[b + 1]
            }
            return I.stack[b + 1]
        }
        I.defNew("write-stdout", "[\"Write data to STDOUT\" data [any-type!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            I.output(Molder.form(I.stack[b]))
            return .unset
        }
        I.defNew("exists?", "[\"Returns TRUE if the file exists\" path [file!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { return .logic(false) }
            return .logic(FileManager.default.fileExists(atPath: I.localPath(s.string)))
        }
        I.defNew("get-current-dir", "[]") { (I: Interpreter, _: Int) throws(Signal) -> Value in
            var path = FileManager.default.currentDirectoryPath
            if !path.hasSuffix("/") { path += "/" }
            return .file(Str(path))
        }
        I.defNew("set-current-dir", "[path [string! file!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { return .logic(false) }
            return .logic(FileManager.default.changeCurrentDirectoryPath(I.localPath(s.string)))
        }
        I.defNew("create-dir", "[path [file!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { return .unset }
            try? FileManager.default.createDirectory(atPath: I.localPath(s.string), withIntermediateDirectories: true)
            return .unset
        }
        I.defNew("as-color", "[r [integer!] g [integer!] b [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .integer(let r) = I.stack[b], case .integer(let g) = I.stack[b + 1], case .integer(let bl) = I.stack[b + 2]
            else { return .none }
            return .tuple(Tuple(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: bl)))
        }
        I.defNew("as-rgba", "[r [integer!] g [integer!] b [integer!] a [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            var bytes: [UInt8] = []
            for k in 0..<4 {
                guard case .integer(let v) = I.stack[b + k] else { return .none }
                bytes.append(UInt8(clamping: v))
            }
            return .tuple(Tuple(bytes))
        }
        I.defNew("as-ipv4", "[a [integer!] b [integer!] c [integer!] d [integer!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            var bytes: [UInt8] = []
            for k in 0..<4 {
                guard case .integer(let v) = I.stack[b + k] else { return .none }
                bytes.append(UInt8(clamping: v))
            }
            return .tuple(Tuple(bytes))
        }
        I.defNew("expand-directives", "[\"Expands preprocessor directives in a block\" code [block! paren!] /clean]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            if let s = I.stack[b].anyBlock { try I.preprocessUser(s.buf, file: I.scriptFile ?? "script.red") }
            return I.stack[b]
        }
        I.defNew("last-lf?", "[]") { (_: Interpreter, _: Int) throws(Signal) -> Value in .logic(true) }

        I.def("get-env", "var") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let name = Molder.form(I.stack[b])
            guard let v = ProcessInfo.processInfo.environment[name] else { return .none }
            return .str(v)
        }
        I.def("set-env", "var value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let name = Molder.form(I.stack[b])
            if case .none = I.stack[b + 1] {
                unsetenv(name)
            } else {
                setenv(name, Molder.form(I.stack[b + 1]), 1)
            }
            return I.stack[b + 1]
        }
        I.def("list-env", "") { (I: Interpreter, _: Int) throws(Signal) -> Value in
            let m = MapObject()
            for (k, v) in ProcessInfo.processInfo.environment.sorted(by: { $0.key < $1.key }) { m.put(.str(k), .str(v)) }
            return .map(m)
        }
        I.def("read", "source part length seek index binary lines info as encoding") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .file(let f) = I.stack[b] else {
                if let hook = I.readHook { return try hook(I, b) }
                throw I.error("access", "cannot-open", I.stack[b])
            }
            let path = I.localPath(f.string)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            if isDir.boolValue {
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
                return .block(names.map { name -> Value in
                    var d: ObjCBool = false
                    FileManager.default.fileExists(atPath: path + "/" + name, isDirectory: &d)
                    return .file(Str(d.boolValue ? name + "/" : name))
                })
            }
            guard var data = FileManager.default.contents(atPath: path) else {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            // /seek skips that many bytes, /part keeps that many
            if I.on(b, 3), let n = Numeric.int32(I.stack[b + 4]) { data = data.dropFirst(Swift.max(0, Int(n))) }
            if I.on(b, 1), let n = Numeric.int32(I.stack[b + 2]) { data = data.prefix(Swift.max(0, Int(n))) }
            if I.on(b, 5) { return .binary(Bin(BinaryBuffer(ContiguousArray(data)))) }
            let text = String(decoding: data, as: UTF8.self)
            if I.on(b, 6) {
                var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Value in
                    var l = String(line)
                    if l.hasSuffix("\r") { l.removeLast() }
                    return .str(l)
                }
                if text.hasSuffix("\n") { lines.removeLast() }
                return .block(lines)
            }
            return .str(text)
        }
        I.def("write", "destination data binary lines info append part length seek index allow access as encoding") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .file(let f) = I.stack[b] else {
                if let hook = I.writeHook { return try hook(I, b) }
                throw I.error("access", "cannot-open", I.stack[b])
            }
            let path = I.localPath(f.string)
            let data = I.stack[b + 1]
            var bytes: Data
            switch data {
            case .binary(let bin): bytes = Data(bin.buf.bytes[bin.head...])
            case .block(let blk) where I.on(b, 3):
                var text = ""
                for cell in blk.buf.cells[blk.head...] { text += Molder.form(cell) + "\n" }
                bytes = Data(text.utf8)
            case .string, .file, .url, .tag, .email, .ref, .char:
                bytes = Data(Molder.form(data).utf8)
            default:
                bytes = Data(Molder.mold(data).utf8)
            }
            // /lines ends a single value with a line break too
            if I.on(b, 3), data.anyBlock == nil, data.type != .binary { bytes.append(10) }
            if I.on(b, 6), let n = Numeric.int32(I.stack[b + 7]) { bytes = bytes.prefix(Swift.max(0, Int(n))) }
            if I.on(b, 8), let at = Numeric.int32(I.stack[b + 9]) {
                // /seek writes in place, keeping what is around it
                if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
                guard let h = FileHandle(forWritingAtPath: path) else { throw I.error("access", "cannot-open", I.stack[b]) }
                h.seek(toFileOffset: UInt64(Swift.max(0, Int(at))))
                h.write(bytes)
                h.closeFile()
                return .unset
            }
            if I.on(b, 5) {
                if let h = FileHandle(forWritingAtPath: path) {
                    h.seekToEndOfFile()
                    h.write(bytes)
                    h.closeFile()
                    return .unset
                }
            }
            guard FileManager.default.createFile(atPath: path, contents: bytes) else {
                throw I.error("access", "cannot-open", I.stack[b])
            }
            return .unset
        }
        I.def("delete", "file") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { return .logic(false) }
            // one file, or one empty folder: never a tree (as upstream's C remove())
            let path = I.localPath(s.string)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return .logic(false) }
            return .logic((isDir.boolValue ? rmdir(path) : unlink(path)) == 0)
        }
        I.def("size?", "file") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString,
                let attrs = try? FileManager.default.attributesOfItem(atPath: I.localPath(s.string)),
                let size = attrs[.size] as? Int
            else { return .none }
            return .int(size)
        }
        I.def("to-local-file", "path full") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { return .none }
            var path = I.localPath(s.string)
            if I.on(b, 1) && !path.hasPrefix("/") { path = FileManager.default.currentDirectoryPath + "/" + path }
            return .str(path)
        }
    }
}

extension Interpreter {
    /// Red file paths use `/` and are otherwise taken as they are; `~` expands to the home folder.
    func localPath(_ p: String) -> String {
        if p.hasPrefix("~") { return NSString(string: p).expandingTildeInPath }
        return p
    }
}
