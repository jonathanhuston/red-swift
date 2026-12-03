import Foundation
import Testing

/// Runs fixture scripts in the `red` binary, as a person would from a terminal.
private func runRed(_ arguments: [String], input: String = "", in directory: URL) throws -> (status: Int32, output: String) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let process = Process()
    process.executableURL = root.appendingPathComponent(".build/debug/red")
    process.arguments = arguments
    process.currentDirectoryURL = directory
    let out = Pipe()
    let stdin = Pipe()
    process.standardOutput = out
    process.standardInput = stdin
    try process.run()
    stdin.fileHandleForWriting.write(Data(input.utf8))
    stdin.fileHandleForWriting.closeFile()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, text)
}

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("fixtures")

@Test func commandLineScriptCoversArgsInputCallFilesAndCodecs() throws {
    // work in a copy, since the script writes files next to itself
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("red-swift-cli-\(getpid())")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixtures.appendingPathComponent("cli.red"), to: dir.appendingPathComponent("cli.red"))
    defer { try? FileManager.default.removeItem(at: dir) }

    let r = try runRed(["cli.red", "alpha", "beta gamma"], input: "World\n", in: dir)
    #expect(r.status == 7)
    let expected = [
        #"args: ["alpha" "beta gamma"] "alpha beta gamma""#,
        "Name? Hello World",
        #"call: 3 "from-shell^/""#,
        "stderr captured: true",
        #"pipe: "PIPE ME""#,
        #"json round trip: Red 42 3.14 ["a" "b"] true"#,
        #"csv: [["1" "two" "3.0"] ["4" "fi,ve" "6"]]"#,
        #"lines: ["one" "two" "three"] 14"#,
        "appended: four true 19",
        "dir: true []",
        "cleaned: true",
        "base64: aGVsbG8= #{68656C6C6F}",
        "gzip: hello hello hello",
        "env: true",
    ]
    for line in expected { #expect(r.output.contains(line), "missing: \(line)") }
    #expect(r.output.contains("2CF24DBA5FB0A30E26E83B2AC5B9E29E1B161E5C1FA7425E73043362938B9824"))
}

@Test func userScriptsGetUpstreamsPreprocessor() throws {
    let r = try runRed(["macro.red"], in: fixtures)
    #expect(r.status == 0)
    #expect(r.output == "49\n[5 5]\nmac\n")
}
