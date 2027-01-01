# 2027-01-02 AASA 配置 PR とコールバック受け取り配線

- enludus.com の AASA は未配置（実URL 404）を確認。配信基盤は company-web（Vercel）で、
  `public/.well-known/apple-app-site-association` + `vercel.json` の
  `Content-Type: application/json` ヘッダとして company-web PR #53 を作成した。
  マージ・デプロイ後の実URL確認が残り。
- アプリ側のコールバック受け取りを配線した:
  App の `onOpenURL`（カスタムスキーム `wearablelifelog://`）と
  `onContinueUserActivity`（Universal link）から
  `MetaDATCallbackHandler`（Adapters/MetaDAT）経由で SDK の `handleUrl` へ渡す。
  公式サンプル CameraAccess の RegistrationView と同じ判定
  （`metaWearablesAction` クエリ）+ スキーム / パス判定を併用。
- アプリターゲットが Meta DAT SDK をリンクするようになったため、
  project.yml に MetaDATAdapter パッケージ依存を追加し、
  app-build CI を macos-26 へ移した（SDK が Xcode 26 系必須のため）。
- 未検証: 実機での登録・権限コールバック完了、Universal link の実機動作。
  Developer Mode 有効化とあわせて PR 09（docs/hardware-validation.md）で確認する。
