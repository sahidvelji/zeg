// swift-tools-version: 6.2

import PackageDescription

// Opt in to language changes that later Swift versions make the default,
// and fail the build on any warning.
let swiftSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("ExistentialAny"),
  .treatAllWarnings(as: .error),
]

let package = Package(
  name: "zeg",
  platforms: [.macOS("26")],
  products: [
    .executable(name: "zeg", targets: ["zeg"])
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.6.0"),
    .package(url: "https://github.com/dduan/TOMLDecoder.git", from: "0.4.5"),
  ],
  targets: [
    .executableTarget(
      name: "zeg",
      dependencies: [
        "ZegCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "ZegCore",
      dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "ZegCoreTests",
      dependencies: ["ZegCore"],
      swiftSettings: swiftSettings
    ),
  ]
)
