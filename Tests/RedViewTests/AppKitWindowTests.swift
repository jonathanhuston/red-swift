import Foundation
import Testing

/// Runs the unmodified tic-tac-toe sample in the `red` binary with real AppKit views (kept off
/// screen) and checks that a window was rendered to a PNG.
@Test(.enabled(if: FileManager.default.fileExists(atPath: samplesRoot + "/tictactoe-red/tictactoe.red")))
func ticTacToeRendersARealWindow() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let binary = root.appendingPathComponent(".build/debug/red")
    guard FileManager.default.isExecutableFile(atPath: binary.path) else {
        Issue.record("build the red executable first (swift build)")
        return
    }
    let png = FileManager.default.temporaryDirectory.appendingPathComponent("red-swift-ttt-\(getpid()).png")
    try? FileManager.default.removeItem(at: png)
    let process = Process()
    process.executableURL = binary
    process.currentDirectoryURL = URL(fileURLWithPath: samplesRoot + "/tictactoe-red")
    process.arguments = ["--headless", "--snapshot", png.path, "--after", "0.6", "tictactoe.red"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    #expect(output.contains("snapshot written"))
    let size = (try? FileManager.default.attributesOfItem(atPath: png.path)[.size] as? Int) ?? 0
    // the board is 353x413 points; an empty or missing image would be far smaller
    #expect(size > 10_000, "snapshot is \(size) bytes")
    try? FileManager.default.removeItem(at: png)
}
