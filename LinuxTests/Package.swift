// swift-tools-version:5.9
import PackageDescription

// run.sh fills Sources and Tests with copies; see the comment there.
let package = Package(
    name: "TrioLinux",
    defaultLocalization: "en",
    targets: [
        .target(name: "Trio", path: "Sources", swiftSettings: [.define("TRIO_ALGORITHM_PACKAGE")]),
        .testTarget(
            name: "LinuxTests",
            dependencies: ["Trio"],
            path: "Tests",
            exclude: ["OpenAPSSwiftTests/Parity/goldens"],
            resources: [.copy("OpenAPSSwiftTests/json")],
            swiftSettings: [.define("TRIO_ALGORITHM_PACKAGE")]
        )
    ]
)
