# TODO — Wearable LifeLog

状態の凡例: 未着手 / 進行中 / 完了 / 保留 / 要確認
計画の正本は `docs/development-plan.md`（第11節 PR 計画）。

## PR 計画

- [完了] PR 01: リポジトリ初期整備、Vault bootstrap、AGENTS、CI、最小 SwiftPM パッケージ、初期 docs / ADR（PR #1 マージ済み、CI 成功）
  - [完了] Vault bootstrap 導入と `--check` 通過（2026-11-28）
  - [完了] README / AGENTS / TODO / docs / ADR / CI / Package.swift
  - [完了] CI 初回成功の確認（run 46128551885）
  - [完了] main のブランチ保護: 必須チェック build-and-test、force push / 削除の禁止（2026-11-28 設定）
  - [未着手] swift-format lint の必須化（整形ベースライン確定後）
  - [保留] Xcode アプリプロジェクト作成（ローカル Xcode 環境が必要。ADR-006）
- [完了] PR 02: Domain / UseCase、Session / Segment、ローカル永続化、Fake、復旧（PR #2 マージ済み、CI 成功）
- [x] PR 03: iPhone 音声 / カメラ（フレームストリーム）、ファイル入力、区間 writer、履歴 / 記録 UI
- [進行中] PR 04: Meta DAT adapter、公式 Mock Device Kit、接続 / 入力 / ストリーム（SDK 1.1.0 の実アダプタを Adapters/MetaDAT に実装し macos-26 CI で検証中。公式 Mock と実機確認は残り）
- [x] PR 05: Speech / Vision / Foundation Models、要約、TTS、ローカル検索（境界・抽出型要約・パイプラインまで。実認識アダプタはコンパイル検証のみ、ローカル検索は PR 07 の日次レビュー側で扱う）
- [進行中] PR 06: Google 認証、Drive 同期、再開・重複排除、同期 UI（resumable upload は PR #3、フォルダ解決と同期コーディネータは Mock 検証済み。OAuth と実同期・同期 UI はアカウント設定待ち）
- [完了] Issue #9 レビュー指摘: 指摘 1〜6 は PR #11 / #10 で対応、軽微な項目は PR #17 で対応し、Issue は対応表を残してクローズ済み。指摘 7（ファイルベースのアップロード）は、中身をファイルから範囲読みする形まで対応（`UploadSource`）。background URLSession への接続は実アカウントでの検証待ち（`docs/hardware-validation.md` の Drive background upload）
- [x] PR 07: 日次レビュー出力・承認フロー（候補生成まで。Vault 取り込みは本人確認後）
  - [完了] 日次レビュー候補の共有ゲート・全文除外・素材のエスケープ（PR #18 でマージ済み。buildNote には policy が必須になり、未承認セッションは内容を出さない）
- [x] PR 08: ハードウェア到着前の E2E（Fake + Mock の通しテスト）
- [未着手] PR 09: Ray-Ban 実機到着後の検証と修正（`docs/hardware-validation.md`）

## ハードウェア待ち

- [保留] Ray-Ban Meta Wayfarer Gen 2 到着（注文 1115743366、入荷次第出荷・次回入荷未定）
- [保留] 到着後: Developer Mode 有効化、Meta AI アプリ登録、SDK registration を実機マトリクスの順で実施

## 人が行う設定（未実施）

- [完了] Apple Developer 署名 / Bundle ID の確定（2026-12-22。Bundle ID com.enludus.wearablelifelog、Team ID は StudyReel と同じチームを project.yml に設定）
- [未着手] Google Cloud OAuth クライアント作成・Drive API 有効化
- [完了] Meta Wearables Developer Center でのプロジェクト登録（2026-12-22。組織 Enludus、プロジェクト wearable_ai_assistant、MetaAppID/ClientToken 発行、Camera stream 有効化。アプリ側設定は docs/meta-developer-setup.md）
- [進行中] enludus.com への apple-app-site-association 配置（company-web PR #53 で配置用意済み。マージ後のデプロイと実URL確認が残り）
- [未着手] Config/Secrets.xcconfig への MetaAppID/ClientToken 注入（本番 attestation を試すとき。Developer Mode では不要）
- [未着手] CI の swift-format lint 必須化（整形ベースライン確定後）と actions/checkout の SHA ピン（レビュー指摘 #11、2026-11-28）
- [完了] 処理の中での長い待ちをやめる: 合計 10 秒を超える再試行は retryScheduled を保存して抜け、`DueJobRunner` が期限後に同じジョブとして再開する
  - [完了] アプリ側から `DueJobRunner` を呼ぶ配線（起動時・前面復帰時・BGProcessingTask）と、区間入力の読み込み（FileProcessingJobStore でジョブと文字起こしを永続化し、SegmentInputLoader が区間ファイルを読み直す。BGProcessingTask は登録コードまでで、Info.plist の識別子登録は署名設定時に有効化）
- [未着手] レビューフォローアップ残件: 状態照会自体の失敗時の扱い、音声変換バッファ容量のレート比計算、jitter の実注入、loadAllWithReport のプロトコル化（PR #17 レビュー由来）
- [未着手] Vision observer のアプリ配線: 現状 AppProcessingService は observer を渡していないため、SegmentInputLoader が読み直した frameDataList は消費されず vision ジョブは生成されない（PR #22 レビュー由来）。processSession の区間ごと loadAll 読み直し（O(n²)）の解消もあわせて行う
- [進行中] Meta DAT コールバック受け取り配線（onOpenURL / onContinueUserActivity → MetaDATCallbackHandler → SDK handleUrl）。実機での登録完了確認は PR 09
