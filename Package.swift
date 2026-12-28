// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "chatlet",
  // The panel is drawn with Liquid Glass.
  platforms: [.macOS(.v26)],
  products: [.executable(name: "chatlet", targets: ["chatlet"])],
  targets: [
    .target(name: "ChatletPanel"),
    .executableTarget(name: "chatlet", dependencies: ["ChatletPanel"]),
    .testTarget(name: "ChatletPanelTests", dependencies: ["ChatletPanel"]),
  ]
)
