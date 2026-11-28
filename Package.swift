// swift-tools-version: 5.9
import PackageDescription

// Wearable LifeLog のビルド可能な中核（ドメイン・ユースケース）。
// iOS アプリ本体は Xcode プロジェクト側でこのパッケージを参照する（ADR-006）。
let package = Package(
  name: "WearableLifeLogCore",
  platforms: [
    .iOS(.v17),
    .macOS(.v14),
  ],
  products: [
    .library(
      name: "WearableLifeLogCore",
      targets: ["LifeLogDomain", "LifeLogUseCases"]
    )
  ],
  targets: [
    .target(
      name: "LifeLogDomain",
      path: "Sources/LifeLogDomain"
    ),
    .target(
      name: "LifeLogUseCases",
      dependencies: ["LifeLogDomain"],
      path: "Sources/LifeLogUseCases"
    ),
    .testTarget(
      name: "LifeLogDomainTests",
      dependencies: ["LifeLogDomain"],
      path: "Tests/LifeLogDomainTests"
    ),
    .testTarget(
      name: "LifeLogUseCasesTests",
      dependencies: ["LifeLogUseCases"],
      path: "Tests/LifeLogUseCasesTests"
    ),
  ]
)
