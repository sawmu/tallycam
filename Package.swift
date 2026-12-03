// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TallyCam",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    .library(name: "OperatorCore", targets: ["OperatorCore"]),
    .library(name: "DirectorHost", targets: ["DirectorHost"]),
    .library(name: "TallyProtocol", targets: ["TallyProtocol"]),
    .library(name: "TallyDomain", targets: ["TallyDomain"]),
    .library(name: "SwitcherAdapters", targets: ["SwitcherAdapters"]),
    .library(name: "ATEMAdapter", targets: ["ATEMAdapter"]),
    .library(name: "VMixAdapter", targets: ["VMixAdapter"]),
    .executable(name: "tallycam-switcher", targets: ["tallycam-switcher"]),
    .executable(name: "tallycam-sim", targets: ["tallycam-sim"]),
    .executable(name: "wss-smoke", targets: ["wss-smoke"]),
  ],
  targets: [
    .target(
      name: "TallyProtocol", path: "protocol/v1", exclude: ["fixtures", "README.md"],
      resources: [.copy("schema.json")]),
    .target(name: "TallyDomain"),
    .target(name: "SwitcherAdapters", dependencies: ["TallyDomain"]),
    .target(
      name: "CATEMBridge",
      linkerSettings: [.linkedFramework("CoreFoundation"), .linkedFramework("Foundation")]),
    .target(name: "ATEMAdapter", dependencies: ["CATEMBridge", "SwitcherAdapters", "TallyDomain"]),
    .target(name: "VMixAdapter", dependencies: ["SwitcherAdapters", "TallyDomain"]),
    .executableTarget(
      name: "tallycam-switcher", dependencies: ["VMixAdapter", "ATEMAdapter", "SwitcherAdapters"]),
    .testTarget(
      name: "SwitcherTests",
      dependencies: [
        "SwitcherAdapters", "VMixAdapter", "ATEMAdapter", "Simulation", "TallyDomain",
        "TallyProtocol",
      ], resources: [.copy("Fixtures")]),
    .target(
      name: "OperatorTransport", dependencies: ["OperatorCore", "TallyProtocol"],
      path: "Apps/iPhoneOperator", exclude: ["Phone.swift", "TabletDirector.swift", "WatchBridge.swift", "Info.plist"]),
    .target(name: "OperatorCore", dependencies: ["TallyDomain", "TallyProtocol"]),
    .target(name: "SessionCore", dependencies: ["TallyDomain", "TallyProtocol"]),
    .target(
      name: "DirectorHost",
      dependencies: [
        "SessionCore", "TallyProtocol", "SwitcherAdapters", "ATEMAdapter", "VMixAdapter",
        "TallyDomain",
      ], linkerSettings: [.linkedLibrary("sqlite3")]),
    .target(
      name: "Simulation",
      dependencies: ["OperatorCore", "SessionCore", "TallyDomain", "TallyProtocol"]),
    .testTarget(
      name: "DirectorHostTests",
      dependencies: ["OperatorTransport", "DirectorHost", "SessionCore", "TallyProtocol"],
      resources: [.copy("Fixtures")]),
    .executableTarget(name: "tallycam-sim", dependencies: ["Simulation"]),
    .executableTarget(name: "wss-smoke", dependencies: ["TallyProtocol"]),
    .testTarget(
      name: "TallyCamTests",
      dependencies: ["Simulation", "SessionCore", "TallyDomain", "TallyProtocol"]),
  ],
  cxxLanguageStandard: .cxx17
)
