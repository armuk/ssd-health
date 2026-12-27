// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ssd-health",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SSDHealth", targets: ["SSDHealth"]),
        .executable(name: "drive-probe", targets: ["drive-probe"]),
    ],
    targets: [
        .target(
            name: "CNVMeSMART",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .target(name: "DriveHealthCore", dependencies: ["CNVMeSMART"]),
        .target(name: "DriveHealthUI", dependencies: ["DriveHealthCore"]),
        .executableTarget(name: "SSDHealth", dependencies: ["DriveHealthUI"]),
        .executableTarget(name: "drive-probe", dependencies: ["DriveHealthCore"]),
        .testTarget(name: "DriveHealthCoreTests", dependencies: ["DriveHealthCore"]),
        .testTarget(name: "DriveHealthUITests", dependencies: ["DriveHealthUI"]),
    ]
)
