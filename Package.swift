// swift-tools-version:5.9
// Builds the platform-independent core and the `mlx` command line tool.
// The iOS app compiles the same `Core` folder directly (see MellorsGridOS.xcodeproj).
import PackageDescription

let package = Package(
    name: "mlx",
    platforms: [.macOS(.v13), .iOS(.v16)],
    targets: [
        .executableTarget(name: "mlx", path: ".", exclude: ["App", "Config", "SystemApps", "Kernel", "Manager", "Store", "docs", "scripts", "Tests", "UITests", "README.md", "MellorsGridOS.xcodeproj"],
                          sources: ["Core", "CLI"]),
        .testTarget(name: "CoreTests", dependencies: ["mlx"], path: "Tests"),
    ]
)
