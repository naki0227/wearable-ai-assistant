// swift-tools-version: 5.9
import PackageDescription

// Wearable LifeLog のビルド可能な中核（ドメイン・ユースケース・基盤）。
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
      targets: ["LifeLogDomain", "LifeLogUseCases", "LifeLogInfrastructure"]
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
    .target(
      name: "LifeLogInfrastructure",
      dependencies: ["LifeLogDomain", "LifeLogUseCases"],
      path: "Sources/LifeLogInfrastructure"
    ),
    .testTarget(
      name: "LifeLogDomainTests",
      dependencies: ["LifeLogDomain"],
      path: "Tests/LifeLogDomainTests"
    ),
    .testTarget(
      name: "LifeLogUseCasesTests",
      dependencies: ["LifeLogDomain", "LifeLogUseCases"],
      path: "Tests/LifeLogUseCasesTests"
    ),
    .testTarget(
      name: "LifeLogInfrastructureTests",
      dependencies: ["LifeLogDomain", "LifeLogUseCases", "LifeLogInfrastructure"],
      path: "Tests/LifeLogInfrastructureTests"
    ),
  ]
)
