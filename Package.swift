// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClaudeDeck",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0")
    ],
    targets: [
        .executableTarget(
            name: "ClaudeDeck",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/ClaudeDeck",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "ClaudeDeckTests",
            dependencies: ["ClaudeDeck"],
            path: "Tests/ClaudeDeckTests"
        )
    ]
)
