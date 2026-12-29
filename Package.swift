// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "menubots",
  // The panel is drawn with Liquid Glass.
  platforms: [.macOS(.v26)],
  products: [.executable(name: "menubots", targets: ["menubots"])],
  targets: [
    .target(name: "MenuBotsPanel"),
    .executableTarget(name: "menubots", dependencies: ["MenuBotsPanel"]),
    .testTarget(name: "MenuBotsPanelTests", dependencies: ["MenuBotsPanel"]),
  ]
)
