/// The few places where a vendored Red file needs a textual change before it can be loaded here
/// (everything else is handled mechanically by the preprocessor). Each anchor must occur exactly
/// once in its file; anything else is reported as a boot problem, which is how drift in the
/// upstream sources gets noticed.
enum VendorPatches {
    struct Patch {
        let file: String
        let anchor: String
        let replacement: String
    }

    static let patches: [Patch] = [
        Patch(
            file: "environment/system.red",
            anchor: "version: #do keep [form load-cache %encapper/version.r]",
            replacement: "version: \"0.6.6\""),
        Patch(
            file: "environment/system.red",
            anchor: "config: context #do keep [reduce [load find mold config to-char 91]]",
            replacement: "config: context [OS: 'macOS OS-version: 0 target: 'macOS GUI-engine: 'native modules: [View] type: 'exe debug?: no dev-mode?: no cpu-version: 8.0 ABI: none]"),
        Patch(
            file: "environment/system.red",
            anchor: "platform: #do keep [to-lit-word config/OS]",
            replacement: "platform: 'macOS"),
        Patch(
            file: "environment/system.red",
            anchor: "#system [logic/box stack/eval? null no]",
            replacement: "true"),
        // the native start-up of the GUI backend: metrics, fonts, version
        Patch(
            file: "modules/view/backends/platform.red",
            anchor: "#system [gui/init]",
            replacement: "gui-init self"),
    ]

    /// Applies the patches for one file; returns the patched text and any anchors that did not
    /// match exactly once.
    static func apply(_ file: String, _ text: String) -> (String, [String]) {
        var out = text
        var problems: [String] = []
        for p in patches where p.file == file {
            let count = out.components(separatedBy: p.anchor).count - 1
            if count != 1 {
                problems.append("\(file): patch anchor found \(count) times: \(p.anchor.prefix(50))")
                continue
            }
            out = out.replacingOccurrences(of: p.anchor, with: p.replacement)
        }
        return (out, problems)
    }
}

import Foundation
