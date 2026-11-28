// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ExeHarborCore",
    platforms: [.macOS("26.4")],
    products: [
        .library(name: "ExeHarborCore", targets: ["ExeHarborCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(name: "ExeHarborCore", dependencies: [
            .product(name: "GRDB", package: "GRDB.swift"),
        ]),
        .testTarget(name: "ExeHarborCoreTests", dependencies: ["ExeHarborCore"]),
    ]
)
