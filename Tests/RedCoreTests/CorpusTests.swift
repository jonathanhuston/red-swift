import Foundation
import Testing
@testable import RedCore

/// Where the upstream Red checkout lives (override with RED_CHECKOUT).
nonisolated let redCheckout: String = {
    if let p = ProcessInfo.processInfo.environment["RED_CHECKOUT"] { return p }
    let here = URL(fileURLWithPath: #filePath)
    return here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("red").path
}()

private func redFiles(_ dir: String, ext: String = ".red") -> [String] {
    let full = redCheckout + "/" + dir
    let names = (try? FileManager.default.contentsOfDirectory(atPath: full)) ?? []
    return names.filter { $0.hasSuffix(ext) }.sorted().map { full + "/" + $0 }
}

/// Every Red source file we care about must lex, and its molded form must lex back to the same thing.
@Test(.enabled(if: FileManager.default.fileExists(atPath: redCheckout + "/environment/functions.red")))
func corpusRoundTrips() {
    var files: [String] = []
    for dir in [
        "environment", "environment/console", "environment/codecs", "modules/view",
        "modules/view/backends/macOS", "modules/view/backends/test", "tests/source/units",
        "tests/source/view", "tests/source/environment", "tests", "quick-test",
    ] {
        files += redFiles(dir)
    }
    files.append(redCheckout + "/modules/view/backends/platform.red")
    files.append(redCheckout + "/utils/preprocessor.r")
    let games = URL(fileURLWithPath: redCheckout).deletingLastPathComponent()
    files.append(games.appendingPathComponent("tictactoe-red/tictactoe.red").path)
    files.append(games.appendingPathComponent("othello/othello.red").path)

    // These hold the largest double, which `mold` prints with 16 digits (as upstream does)
    // and so reads back as infinity.
    let lossy: Set<String> = ["float-test.red", "lexer-test.red"]
    var problems: [String] = []
    var checked = 0
    for path in files {
        guard let data = FileManager.default.contents(atPath: path) else { continue }
        checked += 1
        let name = (path as NSString).lastPathComponent
        if let problem = RoundTrip.check(String(decoding: data, as: UTF8.self)), !lossy.contains(name) {
            problems.append("\(name): \(problem)")
        }
    }
    #expect(checked > 150)
    #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
}
