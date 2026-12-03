import Foundation

/// Access to the upstream Red sources this interpreter boots from. They are compiled into the
/// binary; set RED_BOOT_DIR to a Red checkout (or Vendor/red) to read them from disk instead.
public enum VendorLoader {
    private static let bootDir: String? = ProcessInfo.processInfo.environment["RED_BOOT_DIR"]

    public static func source(_ name: String) -> String? {
        if let dir = bootDir, let data = FileManager.default.contents(atPath: dir + "/" + name) {
            return String(decoding: data, as: UTF8.self)
        }
        return VendoredSources.files[name]
    }
}
