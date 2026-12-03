// swift-tools-version: 6.2
import PackageDescription

// The interpreter and AppKit share the main thread, so every target is MainActor by default.
let isolation: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "red-swift",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "red", targets: ["red"]),
        .library(name: "RedCore", targets: ["RedCore"]),
        .library(name: "RedView", targets: ["RedView"]),
    ],
    targets: [
        .target(
            name: "RedCore",
            swiftSettings: isolation + [
                // the evaluator indexes its value stack constantly; dynamic exclusivity checks cost a lot there
                .unsafeFlags(["-enforce-exclusivity=unchecked"], .when(configuration: .release))
            ],
            linkerSettings: [.linkedLibrary("z")]),
        .target(name: "RedView", dependencies: ["RedCore"], swiftSettings: isolation),
        .systemLibrary(name: "CEditLine"),
        .executableTarget(
            name: "red",
            dependencies: ["RedCore", "RedView", "CEditLine"],
            swiftSettings: isolation,
            linkerSettings: [.unsafeFlags(["-Xlinker", "-stack_size", "-Xlinker", "0x4000000"])]
        ),
        .testTarget(name: "RedCoreTests", dependencies: ["RedCore"], swiftSettings: isolation),
        .testTarget(name: "RedViewTests", dependencies: ["RedCore", "RedView"], swiftSettings: isolation),
    ]
)
