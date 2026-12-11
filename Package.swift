// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Decanter",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Decanter", path: "Sources/Decanter"),
        // Shows a spinner next to the pointer while a launcher opens a Windows program.
        .executableTarget(name: "DecanterSpinner", path: "Sources/DecanterSpinner"),
        .testTarget(name: "DecanterTests", dependencies: ["Decanter"], path: "Tests/DecanterTests"),
    ]
)
