// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AICodeDeck",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        // The remote protocol, shared with the iPhone app.
        .library(name: "RemoteKit", targets: ["RemoteKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0")
    ],
    targets: [
        .target(
            name: "RemoteKit",
            path: "Sources/RemoteKit"
        ),
        .executableTarget(
            name: "AICodeDeck",
            dependencies: ["RemoteKit", .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/AICodeDeck",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "AICodeDeckTests",
            dependencies: ["AICodeDeck", "RemoteKit"],
            path: "Tests/AICodeDeckTests"
        ),
        .testTarget(
            name: "RemoteKitTests",
            dependencies: ["RemoteKit"],
            path: "Tests/RemoteKitTests"
        ),
    ]
)
