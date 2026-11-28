// swift-tools-version: 6.0
import PackageDescription

// Meta Wearables DAT 実アダプタ（PR 04 本体）。
// ルートパッケージ（ツール 5.9 / macOS CI）とは分離し、Xcode 26 系の
// macos-26 CI ジョブ（dat-build）でのみビルドする。SDK は 1.1.0 に固定。
let package = Package(
  name: "MetaDATAdapter",
  platforms: [
    .iOS(.v17)
  ],
  products: [
    .library(name: "MetaDATAdapter", targets: ["MetaDATAdapter"])
  ],
  dependencies: [
    .package(url: "https://github.com/meta/meta-wearables-dat-ios", exact: "1.1.0"),
    .package(path: "../.."),
  ],
  targets: [
    .target(
      name: "MetaDATAdapter",
      dependencies: [
        .product(name: "MWDATCore", package: "meta-wearables-dat-ios"),
        .product(name: "MWDATCamera", package: "meta-wearables-dat-ios"),
        .product(name: "WearableLifeLogCore", package: "wearable-ai-assistant"),
      ]
    )
  ]
)
