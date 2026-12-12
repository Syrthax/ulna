// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "UlnaKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "UlnaCore", targets: ["UlnaCore"]),
        .library(name: "UlnaLSP", targets: ["UlnaLSP"]),
        .library(name: "UlnaHost", targets: ["UlnaHost"]),
    ],
    targets: [
        .target(name: "UlnaCore"),
        .target(name: "UlnaLSP", dependencies: ["UlnaCore"]),
        .target(name: "UlnaHost", dependencies: ["UlnaCore", "UlnaLSP"]),
        .testTarget(name: "UlnaCoreTests", dependencies: ["UlnaCore"]),
        .testTarget(name: "UlnaLSPTests", dependencies: ["UlnaLSP"]),
        .testTarget(name: "UlnaHostTests", dependencies: ["UlnaHost"]),
    ]
)
