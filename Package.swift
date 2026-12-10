// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "CodefolioMac",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "CodefolioMac", targets: ["CodefolioMac"]),
    .executable(name: "codefolio-release", targets: ["CodefolioRelease"]),
    .executable(name: "codefolio", targets: ["CodefolioCLI"]),
  ],
  dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")],
  targets: [
    .target(name: "CodefolioData", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]),
    .binaryTarget(
      name: "Sparkle",
      url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
      checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
    ),
    .executableTarget(
      name: "CodefolioMac",
      dependencies: ["CodefolioData", "Sparkle"],
      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
    ),
    .executableTarget(name: "CodefolioRelease", dependencies: ["CodefolioData"]),
    .executableTarget(name: "CodefolioCLI", dependencies: ["CodefolioData"]),
    .testTarget(name: "CodefolioDataTests", dependencies: ["CodefolioData", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
  ]
)
