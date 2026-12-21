// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "RecapLedger", platforms: [.macOS(.v14)],
  targets: [
    .executableTarget(name: "RecapLedger"),
    .testTarget(name: "RecapLedgerTests", dependencies: ["RecapLedger"]),
  ])
