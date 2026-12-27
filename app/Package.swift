// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "CloudVitals",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "CloudVitalsCore", targets: ["CloudVitalsCore"]),
    .executable(name: "cloudvitals", targets: ["cloudvitals"]),
    .executable(name: "cloudvitals-menubar", targets: ["cloudvitals-menubar"]),
  ],
  dependencies: [.package(path: "../menubar_kit/swift")],
  targets: [
    .target(
      name: "CloudVitalsCore",
      dependencies: [.product(name: "MenubarKitCore", package: "swift")]),
    .target(
      name: "CloudVitalsLive",
      dependencies: [
        "CloudVitalsCore",
        .product(name: "MenubarKitCore", package: "swift"),
        .product(name: "MenubarKitViews", package: "swift"),
      ]),
    .executableTarget(
      name: "cloudvitals",
      dependencies: ["CloudVitalsCore", "CloudVitalsLive"]),
    .executableTarget(
      name: "cloudvitals-menubar",
      dependencies: [
        "CloudVitalsCore",
        "CloudVitalsLive",
        .product(name: "MenubarKitCore", package: "swift"),
        .product(name: "MenubarKitViews", package: "swift"),
      ]),
    .testTarget(
      name: "CloudVitalsCoreTests",
      dependencies: ["CloudVitalsCore"],
      exclude: ["Fixtures"]),
    .testTarget(
      name: "CloudVitalsLiveTests",
      dependencies: ["CloudVitalsCore", "CloudVitalsLive"]),
  ]
)
