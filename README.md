# Wearable LifeLog（wearable-ai-assistant）

Ray-Ban Meta Wayfarer (Gen 2) と iPhone を使った、自分専用のウェアラブル記録アシスタント。
自分の視界・会話・作業を明示的に開始・停止する形で記録し、iPhone 内で文字起こし・要約・画像認識を行い、
Google Drive へ保存、Obsidian Vault（personal-knowledge）へレビュー可能な形で知識を反映する。

## 状態（2026-11-28）

- Ray-Ban Meta Wayfarer Gen 2: 購入済み・到着待ち（ビックカメラ、入荷次第出荷）
- 実装: PR 01（リポジトリ整備・CI・最小パッケージ）進行中
- 実機検証: 未実施。到着後の検証項目は `docs/hardware-validation.md` に管理する
- Mock / iPhone 単体 / 合成データで検証できる機能から先に完成させる方針

## 設計の正本

- 開発計画・初期仕様: `docs/development-plan.md`
- アーキテクチャ: `docs/design.md`
- テスト方針: `docs/test-plan.md`
- セキュリティ・プライバシー: `docs/security-and-privacy.md`
- 判断記録: `docs/adr/`
- 作業状況: `TODO.md`、作業報告: `docs/work-logs/`

## 構成

```text
Package.swift            # SwiftPM パッケージ（CI でビルド・テストできる単位）
Sources/
  LifeLogDomain/         # SDK・DB に依存しないドメインモデルとポリシー
  LifeLogUseCases/       # 記録・処理・同期のユースケース（PR 02 以降）
Tests/
  LifeLogDomainTests/
App/                     # SwiftUI アプリの参照ソース（Xcode プロジェクト作成後に取り込む）
docs/
.github/workflows/ci.yml # macOS ランナーで swift build / swift test / swift-format
```

## 方針の要点

- 初期段階では有料 AI API・専用バックエンドを導入しない（オンデバイス処理を優先）
- 外部送信は初期値で無効。撮影・録音・外部送信の許可はそれぞれ分離する
- Mock の成功を実機の成功として報告しない。未検証は未検証と明示する
- 日次整理は ChatGPT 定期実行 + Vault への PR（自動 main マージはしない）

## CI

GitHub Actions（macos-15）で `swift build` / `swift test` を実行する。
swift-format lint は PR 01 では情報表示として実行し、整形ベースライン確定後に必須化する（TODO 参照）。
このリポジトリの開発環境には Swift ツールチェーンが無いため、コンパイルとテストの検証は CI が担う。
