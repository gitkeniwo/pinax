// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Pinax",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    .library(name: "CatalogCore", targets: ["CatalogCore"]),
    .library(name: "PinaxUI", targets: ["PinaxUI"]),
    .executable(name: "pinax", targets: ["pinax"]),
  ],
  dependencies: [
    .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
  ],
  targets: [
    .target(
      name: "CatalogCore",
      dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
      name: "PinaxUI",
      dependencies: ["CatalogCore"],
      // Xcode compiles the shader into the bundle's default.metallib; a
      // command-line build only copies it, and the drop zone draws its
      // edges without the blur.
      resources: [.process("DropZone/DropZoneEdgeBlur.metal")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "pinax",
      dependencies: [
        "CatalogCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "CatalogCoreTests",
      dependencies: [
        "CatalogCore",
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      path: "Tests",
      exclude: ["PinaxUITests", "PinaxCLITests"],
      sources: ["CatalogCoreTests"],
      resources: [.copy("Fixtures")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "PinaxUITests",
      dependencies: [
        "PinaxUI",
        "CatalogCore",
        "pinax",
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      path: "Tests",
      exclude: ["CatalogCoreTests", "PinaxCLITests", "Fixtures"],
      sources: ["PinaxUITests"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "PinaxCLITests",
      dependencies: [
        "CatalogCore",
        "pinax",
        .product(name: "GRDB", package: "GRDB.swift"),
      ],
      path: "Tests",
      exclude: ["CatalogCoreTests", "PinaxUITests", "Fixtures"],
      sources: ["PinaxCLITests"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)

// CI's `test` job sets this. It never runs the UI tests, and nothing else in it
// imports PinaxUI. `--skip` and `--filter` only choose what runs, and
// `swift build --build-tests` compiles every target in the package, so leaving
// out both the UI test target and PinaxUI itself is what saves compiling them.
if Context.environment["PINAX_SKIP_UI_TESTS"] == "1" {
  package.products.removeAll { $0.name == "PinaxUI" }
  package.targets.removeAll { ["PinaxUI", "PinaxUITests"].contains($0.name) }
}
