import Foundation
import Testing
@testable import RedCore

/// Pass rates for upstream unit files may only go up: each must stay at or above the figure
/// recorded in Tests/conformance/baseline.txt. The files run in the `red` binary rather than in
/// the test process, because some of them recurse deeper than a test runner's stack allows.
@Test(.enabled(if: FileManager.default.fileExists(atPath: redCheckout + "/tests/source/units/integer-test.red")))
func conformanceDoesNotRegress() throws {
    try checkBaseline("baseline.txt", directory: "tests/source/units")
}

/// Upstream's headless View tests, run on the test backend.
@Test(.enabled(if: FileManager.default.fileExists(atPath: redCheckout + "/tests/source/view/vid-window-test.red")))
func viewConformanceDoesNotRegress() throws {
    try checkBaseline("baseline-view.txt", directory: "tests/source/view")
}

private func checkBaseline(_ baselineName: String, directory: String) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let binary = root.appendingPathComponent(".build/debug/red")
    guard FileManager.default.isExecutableFile(atPath: binary.path) else {
        Issue.record("build the red executable first (swift build)")
        return
    }
    let baseline = try String(
        contentsOf: root.appendingPathComponent("Tests/conformance/" + baselineName), encoding: .utf8)
    var floors: [String: Double] = [:]
    var files: [String] = []
    for line in baseline.split(separator: "\n") where !line.hasPrefix("#") {
        let parts = line.split(separator: " ")
        guard parts.count == 2, let floor = Double(parts[1]) else { continue }
        floors[String(parts[0])] = floor
        files.append(redCheckout + "/" + directory + "/" + parts[0])
    }
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--conform"] + files
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()

    var seen = Set<String>()
    var report: [String] = []
    for line in output.split(separator: "\n") {
        let parts = line.split(separator: " ")
        guard let name = parts.last.map(String.init), let floor = floors[name],
            let pct = Double(parts[0].replacingOccurrences(of: "%", with: ""))
        else { continue }
        seen.insert(name)
        if pct < floor { report.append("\(name): \(pct)% is below the baseline of \(floor)%") }
    }
    for name in floors.keys where !seen.contains(name) { report.append("\(name): did not run (crash?)") }
    #expect(report.isEmpty, "\(report.sorted().joined(separator: "\n"))")
}
