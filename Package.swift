// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Bud",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Bud", path: "Sources/Bud"),
        .testTarget(name: "BudTests", dependencies: ["Bud"], path: "Tests/BudTests"),
    ]
)
