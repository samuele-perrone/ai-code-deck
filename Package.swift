// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AICodeDeck",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.2.0")
    ],
    targets: [
        .executableTarget(
            name: "AICodeDeck",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/AICodeDeck",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "AICodeDeckTests",
            dependencies: ["AICodeDeck"],
            path: "Tests/AICodeDeckTests"
        )
    ]
)
