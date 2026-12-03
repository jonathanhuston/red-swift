import AppKit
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

/// Renders a one-line `view` script off screen under the given appearance and returns the
/// darkest and lightest luminance in the window (0...255) and that of its top-left corner.
private func rendered(_ layout: String, appearance: String) throws -> (darkest: Int, lightest: Int, corner: Int) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("red-swift-appearance-\(getpid())-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try "Red []\nview [\(layout)]\n".write(to: dir.appendingPathComponent("a.red"), atomically: true, encoding: .utf8)
    let png = dir.appendingPathComponent("a.png")
    let process = Process()
    process.executableURL = root.appendingPathComponent(".build/debug/red")
    process.currentDirectoryURL = dir
    process.arguments = ["--appearance", appearance, "--headless", "--snapshot", png.path, "--after", "0.4", "a.red"]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    guard let data = try? Data(contentsOf: png), let rep = NSBitmapImageRep(data: data) else {
        Issue.record("no snapshot for appearance \(appearance)")
        return (0, 0, 0)
    }
    func luminance(_ x: Int, _ y: Int) -> Int {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
        return Int((0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent) * 255)
    }
    var darkest = 255, lightest = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
            let l = luminance(x, y)
            darkest = min(darkest, l)
            lightest = max(lightest, l)
        }
    }
    return (darkest, lightest, luminance(2, 2))
}

@Test func windowsFollowTheRequestedAppearance() throws {
    let dark = try rendered(#"text "MMMM""#, appearance: "dark")
    #expect(dark.corner < 90, "dark window background, got \(dark.corner)")
    #expect(dark.lightest > 170, "light text on the dark window, got \(dark.lightest)")
    let light = try rendered(#"text "MMMM""#, appearance: "light")
    #expect(light.corner > 200, "light window background, got \(light.corner)")
    #expect(light.darkest < 90, "dark text on the light window, got \(light.darkest)")
}

/// A script's own colours win: where it paints a background, default text stays black as in Red.
@Test func textOnAScriptsOwnBackgroundStaysBlackInDarkMode() throws {
    let onBackdrop = try rendered(#"backdrop white text "MMMM""#, appearance: "dark")
    #expect(onBackdrop.corner > 240)
    #expect(onBackdrop.darkest < 90, "black text on the white backdrop, got \(onBackdrop.darkest)")
    let onBase = try rendered(#"base 80x40 white "MM""#, appearance: "dark")
    #expect(onBase.darkest < 40, "black text on the white base, got \(onBase.darkest)")
    // native controls on a painted background keep their light look too (black title, light bezel)
    let button = try rendered(#"backdrop silver button "MMMM""#, appearance: "dark")
    #expect(button.darkest < 60, "black title on a light button, got \(button.darkest)")
    let field = try rendered(#"field 80 white "MMMM""#, appearance: "dark")
    #expect(field.darkest < 40, "black text in the white field, got \(field.darkest)")
}

/// Draw's default pen is black in Red; on the system's dark background it follows the label colour.
@Test func defaultDrawPenIsVisibleInDarkMode() throws {
    let plain = try rendered(#"box 60x60 draw [line-width 6 line 5x5 55x55]"#, appearance: "dark")
    #expect(plain.lightest > 170, "light line on the dark window, got \(plain.lightest)")
    let coloured = try rendered(#"backdrop white box 60x60 draw [line-width 6 line 5x5 55x55]"#, appearance: "dark")
    #expect(coloured.darkest < 40, "black line on the white backdrop, got \(coloured.darkest)")
}
