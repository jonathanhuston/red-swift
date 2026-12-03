import CryptoKit
import Foundation
import zlib

/// checksum, enbase/debase and compress/decompress.
enum Codecs {
    static func bytes(_ I: Interpreter, _ v: Value) throws(Signal) -> [UInt8] {
        switch v {
        case .binary(let b): return Array(b.buf.bytes[b.head...])
        case .string(let s), .file(let s), .url(let s), .tag(let s), .email(let s), .ref(let s):
            return Array(s.string.utf8)
        default: throw I.error("script", "invalid-arg", v)
        }
    }

    static func binary(_ bytes: [UInt8]) -> Value { .binary(Bin(BinaryBuffer(bytes))) }

    static func crc32(_ data: [UInt8]) -> UInt32 {
        data.withUnsafeBufferPointer { p in UInt32(zlib.crc32(0, p.baseAddress, uInt(p.count))) }
    }

    /// The Internet checksum (RFC 1071).
    static func tcp(_ data: [UInt8]) -> Int32 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count {
            sum &+= UInt32(data[i]) << 8 | UInt32(data[i + 1])
            i += 2
        }
        if i < data.count { sum &+= UInt32(data[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return Int32(~sum & 0xFFFF)
    }

    static func digest(_ method: String, _ data: [UInt8]) -> [UInt8]? {
        switch method {
        case "md5": return Array(Insecure.MD5.hash(data: data))
        case "sha1": return Array(Insecure.SHA1.hash(data: data))
        case "sha256": return Array(SHA256.hash(data: data))
        case "sha384": return Array(SHA384.hash(data: data))
        case "sha512": return Array(SHA512.hash(data: data))
        default: return nil
        }
    }

    static func hmac(_ method: String, _ data: [UInt8], key: [UInt8]) -> [UInt8]? {
        let k = SymmetricKey(data: key)
        switch method {
        case "md5": return Array(HMAC<Insecure.MD5>.authenticationCode(for: data, using: k))
        case "sha1": return Array(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: k))
        case "sha256": return Array(HMAC<SHA256>.authenticationCode(for: data, using: k))
        case "sha384": return Array(HMAC<SHA384>.authenticationCode(for: data, using: k))
        case "sha512": return Array(HMAC<SHA512>.authenticationCode(for: data, using: k))
        default: return nil
        }
    }

    // MARK: Bases

    private static let base58Alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8)

    static func enbase(_ data: [UInt8], base: Int) -> String? {
        switch base {
        case 64: return Data(data).base64EncodedString()
        case 16: return data.map { String(format: "%02X", $0) }.joined()
        case 2: return data.map { b in (0..<8).map { b & (0x80 >> UInt8($0)) != 0 ? "1" : "0" }.joined() }.joined()
        case 58:
            var digits: [UInt8] = []
            var zeros = 0
            for b in data {
                var carry = Int(b)
                for i in digits.indices {
                    carry += Int(digits[i]) << 8
                    digits[i] = UInt8(carry % 58)
                    carry /= 58
                }
                while carry > 0 {
                    digits.append(UInt8(carry % 58))
                    carry /= 58
                }
            }
            zeros = data.prefix(while: { $0 == 0 }).count
            let out = Array(repeating: base58Alphabet[0], count: zeros) + digits.reversed().map { base58Alphabet[Int($0)] }
            return String(decoding: out, as: UTF8.self)
        default: return nil
        }
    }

    static func debase(_ text: String, base: Int) -> [UInt8]? {
        // whitespace and ; comments are allowed inside the text
        var clean = ""
        var inComment = false
        for ch in text {
            if ch == ";" { inComment = true }
            if ch == "\n" { inComment = false }
            if !inComment && !ch.isWhitespace { clean.append(ch) }
        }
        switch base {
        case 64:
            var padded = clean
            while padded.count % 4 != 0 { padded += "=" }
            guard let d = Data(base64Encoded: padded) else { return nil }
            return Array(d)
        case 16:
            let u = Array(clean.utf8)
            guard u.count % 2 == 0 else { return nil }
            var out: [UInt8] = []
            var i = 0
            while i < u.count {
                guard let v = UInt8(String(decoding: u[i..<(i + 2)], as: UTF8.self), radix: 16) else { return nil }
                out.append(v)
                i += 2
            }
            return out
        case 2:
            let u = Array(clean.utf8)
            guard u.count % 8 == 0 else { return nil }
            var out: [UInt8] = []
            var i = 0
            while i < u.count {
                guard let v = UInt8(String(decoding: u[i..<(i + 8)], as: UTF8.self), radix: 2) else { return nil }
                out.append(v)
                i += 8
            }
            return out
        case 58:
            var bytes: [UInt8] = []
            for c in clean.utf8 {
                guard let d = base58Alphabet.firstIndex(of: c) else { return nil }
                var carry = d
                for i in bytes.indices {
                    carry += Int(bytes[i]) * 58
                    bytes[i] = UInt8(carry & 0xFF)
                    carry >>= 8
                }
                while carry > 0 {
                    bytes.append(UInt8(carry & 0xFF))
                    carry >>= 8
                }
            }
            let zeros = clean.utf8.prefix(while: { $0 == base58Alphabet[0] }).count
            return Array(repeating: 0, count: zeros) + bytes.reversed()
        default: return nil
        }
    }

    // MARK: Compression

    /// windowBits: 15 zlib, 31 gzip, -15 raw deflate.
    static func deflate(_ data: [UInt8], windowBits: Int32, level: Int32 = Z_DEFAULT_COMPRESSION) -> [UInt8]? {
        var stream = z_stream()
        guard deflateInit2_(&stream, level, Z_DEFLATED, windowBits, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { return nil }
        defer { deflateEnd(&stream) }
        var input = data
        var out = [UInt8](repeating: 0, count: Int(deflateBound(&stream, uLong(data.count))) + 32)
        let outCount = out.count
        let status: Int32 = input.withUnsafeMutableBufferPointer { ip in
            out.withUnsafeMutableBufferPointer { op in
                stream.next_in = ip.baseAddress
                stream.avail_in = uInt(ip.count)
                stream.next_out = op.baseAddress
                stream.avail_out = uInt(outCount)
                return zlib.deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        return Array(out[0..<Int(stream.total_out)])
    }

    static func inflate(_ data: [UInt8], windowBits: Int32) -> [UInt8]? {
        var stream = z_stream()
        guard inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var input = data
        var result: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 65536)
        var failed = false
        input.withUnsafeMutableBufferPointer { ip in
            stream.next_in = ip.baseAddress
            stream.avail_in = uInt(ip.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { op in
                    stream.next_out = op.baseAddress
                    stream.avail_out = uInt(op.count)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                let produced = 65536 - Int(stream.avail_out)
                result.append(contentsOf: chunk[0..<produced])
                if status == Z_STREAM_END { break }
                if status != Z_OK || (produced == 0 && stream.avail_in == 0) {
                    failed = true
                    break
                }
            }
        }
        return failed ? nil : result
    }
}

extension Natives {
    static func registerCodecs(_ I: Interpreter) {
        // JSON.red's one routine
        func routine(_ name: String, _ fn: @escaping NativeFn) { I.routines[name] = fn }
        routine("unescape") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let v = I.stack[b]
            return try I.jsonUnescape(v)
        }
        // tools.red: the debugger's view of the call stack, and whether a tracer is running
        I.defNew("collect-calls", "[blk [block!]]") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard case .block(let out) = I.stack[b] else { return .unset }
            for (i, name) in I.callNames.enumerated() {
                out.buf.cells.append(.word(I.globalWord(Symbols.name(name))))
                out.buf.cells.append(.integer(Int32(i)))
            }
            return .unset
        }
        I.defNew("tracing?", "[]") { (I: Interpreter, _: Int) throws(Signal) -> Value in .logic(I.tracer != nil) }
        I.def("checksum", "data method with spec") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let data = try Codecs.bytes(I, I.stack[b])
            guard let method = I.stack[b + 1].anyWord?.name.lowercased() else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
            let with = I.on(b, 2)
            switch method {
            case "crc32": return .integer(Int32(bitPattern: Codecs.crc32(data)))
            case "tcp": return .integer(Codecs.tcp(data))
            case "adler32":
                let v = data.withUnsafeBufferPointer { p in UInt32(zlib.adler32(1, p.baseAddress, uInt(p.count))) }
                return .integer(Int32(bitPattern: v))
            case "hash":
                // a simple string hash folded into a table size given by /with
                guard with, case .integer(let size) = I.stack[b + 3], size > 0 else { throw I.error("script", "invalid-refine-arg", .word("with"), I.stack[b + 3]) }
                var h: UInt32 = 0
                for byte in data { h = (h &* 31) &+ UInt32(byte) }
                return .integer(Int32(h % UInt32(size)))
            default:
                if with {
                    let key = try Codecs.bytes(I, I.stack[b + 3])
                    guard let mac = Codecs.hmac(method, data, key: key) else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
                    return Codecs.binary(mac)
                }
                guard let d = Codecs.digest(method, data) else { throw I.error("script", "invalid-arg", I.stack[b + 1]) }
                return Codecs.binary(d)
            }
        }
        I.def("enbase", "value base base-value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let data = try Codecs.bytes(I, I.stack[b])
            var base = 64
            if I.on(b, 1), case .integer(let n) = I.stack[b + 2] { base = Int(n) }
            guard let s = Codecs.enbase(data, base: base) else { throw I.error("script", "invalid-arg", I.stack[b + 2]) }
            return .str(s)
        }
        I.def("debase", "value base base-value") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            guard let s = I.stack[b].anyString else { throw I.error("script", "invalid-arg", I.stack[b]) }
            var base = 64
            if I.on(b, 1), case .integer(let n) = I.stack[b + 2] { base = Int(n) }
            guard [64, 58, 16, 2].contains(base) else { throw I.error("script", "invalid-arg", I.stack[b + 2]) }
            guard let bytes = Codecs.debase(s.string, base: base) else { throw I.error("script", "invalid-data", I.stack[b]) }
            return Codecs.binary(bytes)
        }
        func windowBits(_ I: Interpreter, _ v: Value) throws(Signal) -> Int32 {
            switch v.anyWord?.name.lowercased() ?? "" {
            case "zlib": return 15
            case "gzip": return 31
            case "deflate": return -15
            default: throw I.error("script", "invalid-arg", v)
            }
        }
        I.def("compress", "data method level lvl") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let data = try Codecs.bytes(I, I.stack[b])
            let bits = try windowBits(I, I.stack[b + 1])
            var level = Z_DEFAULT_COMPRESSION
            if I.on(b, 2), case .integer(let n) = I.stack[b + 3] { level = Int32(Swift.max(0, Swift.min(9, n))) }
            guard let out = Codecs.deflate(data, windowBits: bits, level: level) else { throw I.error("script", "invalid-data", I.stack[b]) }
            return Codecs.binary(out)
        }
        I.def("decompress", "data method size sz") { (I: Interpreter, b: Int) throws(Signal) -> Value in
            let data = try Codecs.bytes(I, I.stack[b])
            let bits = try windowBits(I, I.stack[b + 1])
            guard let out = Codecs.inflate(data, windowBits: bits) else { throw I.error("script", "invalid-data", I.stack[b]) }
            return Codecs.binary(out)
        }
    }
}
