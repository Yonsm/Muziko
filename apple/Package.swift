// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MuzikoApple",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v16),
        .macOS(.v14),
        .tvOS(.v16)
    ],
    products: [
        .library(
            name: "MuzikoCore",
            targets: ["MuzikoCore"]
        )
    ],
    targets: [
        .target(
            name: "MuzikoCore",
            path: "Sources/MuzikoCore"
        )
    ]
)
