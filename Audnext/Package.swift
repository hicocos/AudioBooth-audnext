// swift-tools-version: 6.0

import PackageDescription

// Xcode builds Core and App in the same iPhone target. SwiftPM also builds the
// exact Core sources on Linux so protocol changes can be checked without iOS.
let package = Package(
  name: "Audnext",
  platforms: [.iOS(.v17), .macOS(.v14)],
  targets: [
    .systemLibrary(name: "CSHA", path: "CSHA", providers: [.apt(["libssl-dev"])]),
    .target(
      name: "AudnextCore",
      dependencies: [.target(name: "CSHA", condition: .when(platforms: [.linux]))],
      path: "Core"
    ),
    .target(name: "AudnextDSP", path: "DSP", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("m")]),
    .testTarget(name: "AudnextTests", dependencies: ["AudnextCore", "AudnextDSP"], path: "Tests"),
  ]
)
