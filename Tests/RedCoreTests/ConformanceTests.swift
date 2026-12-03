import Foundation
import Testing
@testable import RedCore

/// Pass rates for upstream unit files may only go up: each must stay at or above the figure
/// recorded in Tests/conformance/baseline.txt.
@Test(.enabled(if: FileManager.default.fileExists(atPath: redCheckout + "/tests/source/units/integer-test.red")))
func conformanceDoesNotRegress() throws {
    let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let baseline = try String(contentsOf: here.appendingPathComponent("conformance/baseline.txt"), encoding: .utf8)
    let cwd = FileManager.default.currentDirectoryPath
    defer { FileManager.default.changeCurrentDirectoryPath(cwd) }
    var report: [String] = []
    for line in baseline.split(separator: "\n") where !line.hasPrefix("#") {
        let parts = line.split(separator: " ")
        guard parts.count == 2, let floor = Double(parts[1]) else { continue }
        let r = Conformance.run(path: redCheckout + "/tests/source/units/" + parts[0], maxNotes: 0)
        let pct = (r.rate * 1000).rounded(.down) / 10
        if pct < floor { report.append("\(parts[0]): \(pct)% is below the baseline of \(floor)%") }
    }
    #expect(report.isEmpty, "\(report.joined(separator: "\n"))")
}
