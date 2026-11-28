// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "zeg",
  platforms: [.macOS("26")],
  products: [
    .executable(name: "zeg", targets: ["zeg"])
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.6.0")
  ],
  targets: [
    .executableTarget(
      name: "zeg",
      dependencies: [
        "ZegCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    .target(name: "ZegCore"),
    .testTarget(name: "ZegCoreTests", dependencies: ["ZegCore"]),
  ]
)
