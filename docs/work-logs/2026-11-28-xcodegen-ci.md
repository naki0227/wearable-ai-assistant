# 作業報告 — XcodeGen による Xcode プロジェクトの CI 生成

- 日時: 2026年11月28日 18時台（JST）
- 目的: 「Xcode プロジェクトはローカルで作る」前提（ADR-006）を改め、
  プロジェクト自体を CI で生成・検証できるようにする。本人の指摘による。

## 変更内容

- `project.yml`（XcodeGen 定義）を追加。アプリターゲット WearableLifeLog は
  `App/` のソースと、リポジトリ直下の SwiftPM パッケージ（Domain / UseCases /
  Infrastructure）を参照する。iOS 17.2+、Bundle ID は暫定 com.enludus.wearablelifelog。
- CI に `app-build` ジョブを追加: XcodeGen で生成し、署名なしで iOS シミュレータ向け
  `xcodebuild build` を確認する。
- 生成物の `WearableLifeLog.xcodeproj/` を .gitignore に追加。
- ADR-006 に方式変更の追記。リポジトリは本人の指示で Public へ変更済み。

## 検証

- 本 PR の CI（build-and-test / app-build）で確認する。
- 署名・実機ビルド・DAT SDK 組み込みは対象外（SDK の前提は Xcode 26.4+ のため別途）。

## 次回

- この基盤の上で PR 03（iPhone 収録・区間 writer・記録 UI）と PR 05 のアプリ側実装を進める。
