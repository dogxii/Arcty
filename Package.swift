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
    dependencies: [
        .package(path: "RemoteKit")
    ],
    targets: [
        .binaryTarget(
            name: "GhosttyKit",
            path: "Frameworks/GhosttyKit.xcframework"
        ),
        .executableTarget(
            name: "Arcty",
            dependencies: ["GhosttyKit", .product(name: "ArctyRemoteKit", package: "RemoteKit")],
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
                .linkedFramework("Network"),
                .linkedFramework("CoreImage"),
                .linkedFramework("SystemConfiguration"),
                .linkedLibrary("c++")
            ]
        )
    ]
)
