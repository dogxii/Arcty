// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Arcty",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Arcty", targets: ["Arcty"])
    ],
    targets: [
        .binaryTarget(
            name: "GhosttyKit",
            path: "Frameworks/GhosttyKit.xcframework"
        ),
        .executableTarget(
            name: "Arcty",
            dependencies: ["GhosttyKit"],
            path: "Sources",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreText"),
                .linkedFramework("Carbon"),
                .linkedFramework("Quartz"),
                .linkedFramework("PDFKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedLibrary("c++")
            ]
        )
    ]
)
