// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EirPrint",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "EirPrintCore", targets: ["EirPrintCore"]),
        .executable(name: "eirprint-backend", targets: ["eirprint-backend"]),
        .executable(name: "EirPrint", targets: ["EirPrint"]),
    ],
    targets: [
        .target(name: "EirPrintCore"),
        .executableTarget(name: "eirprint-backend", dependencies: ["EirPrintCore"]),
        .executableTarget(name: "EirPrint", dependencies: ["EirPrintCore"]),
        .testTarget(name: "EirPrintCoreTests", dependencies: ["EirPrintCore"]),
    ]
)
