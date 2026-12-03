// swift-tools-version: 6.0
import PackageDescription

/// Shared by Arcty (macOS) and Arcty Remote (iOS): protocol, crypto, models.
let package = Package(
    name: "ArctyRemoteKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "ArctyRemoteKit", targets: ["ArctyRemoteKit"]),
        // Dev tool: talk to a Mac from the terminal (pair, list, read a screen, type).
        .executable(name: "arcty-remote", targets: ["arcty-remote"])
    ],
    targets: [
        .target(name: "ArctyRemoteKit"),
        .executableTarget(name: "arcty-remote", dependencies: ["ArctyRemoteKit"]),
        .testTarget(name: "ArctyRemoteKitTests", dependencies: ["ArctyRemoteKit"])
    ]
)
