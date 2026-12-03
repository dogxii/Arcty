// swift-tools-version: 6.0
import PackageDescription

/// Shared by Arcty (macOS) and Arcty Remote (iOS): protocol, crypto, models.
let package = Package(
    name: "ArctyRemoteKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ArctyRemoteKit", targets: ["ArctyRemoteKit"])
    ],
    targets: [
        .target(name: "ArctyRemoteKit"),
        .testTarget(name: "ArctyRemoteKitTests", dependencies: ["ArctyRemoteKit"])
    ]
)
