// swift-tools-version: 6.0
import PackageDescription
import Foundation

let pinsURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("NATIVE-PINS.json")
let pins = try JSONSerialization.jsonObject(with: Data(contentsOf: pinsURL)) as! [String: Any]
let ios = pins["ios"] as! [String: Any]

let package = Package(
  name: "NuxieGodotBridge",
  platforms: [
    .iOS(.v15),
  ],
  products: [
    .library(
      name: "NuxieGodotBridge",
      type: .dynamic,
      targets: ["NuxieGodotBridge"]
    )
  ],
  dependencies: [
    .package(
      url: ios["repository"] as! String,
      revision: ios["revision"] as! String
    )
  ],
  targets: [
    .target(
      name: "NuxieGodotBridge",
      dependencies: [
        .product(name: "Nux", package: "nuxie-ios"),
        .product(name: "Nuxie", package: "nuxie-ios"),
      ]
    ),
    .testTarget(
      name: "NuxieGodotBridgeTests",
      dependencies: [
        "NuxieGodotBridge",
        .product(name: "Nux", package: "nuxie-ios"),
        .product(name: "Nuxie", package: "nuxie-ios"),
      ]
    )
  ],
  swiftLanguageModes: [.v5]
)
