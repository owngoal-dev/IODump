// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "IODumpKit",
    platforms: [
        .iOS(.v15),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "IODumpKit",
            targets: ["IODumpKit"]
        ),
    ],
    targets: [
        .target(
            name: "CIOKitBridge",
            path: "Sources/CIOKitBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "IODumpKit",
            dependencies: ["CIOKitBridge"],
            path: "Sources/IODumpKit"
        ),
        .testTarget(
            name: "IODumpKitTests",
            dependencies: ["IODumpKit"],
            path: "Tests/IODumpKitTests"
        ),
    ]
)
