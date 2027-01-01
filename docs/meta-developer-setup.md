# Meta Wearables Developer Center 登録とアプリ側設定

- 登録完了: 2026-12-22
- 組織: Enludus（管理対象 Meta アカウント、二段階認証設定済み）
- プロジェクト: `wearable_ai_assistant`（ハイフン不可のためアンダースコア）
- Camera stream: 有効化済み
- Bundle ID: `com.enludus.wearablelifelog`
- Apple Team ID: `X97ZJZ42VZ`（StudyReel と同じチーム）
- Universal link: `https://enludus.com/wearablelifelog/callback`
- MetaAppID / ClientToken: 発行済み。値は Developer Center の
  Configuration 画面「Application ID」欄にのみ表示される。
  **ClientToken をリポジトリに置かない。**

## アプリ側設定（project.yml が正本）

XcodeGen の `info.properties` / `entitlements.properties` から
`App/Info.plist` と `App/WearableLifeLog.entitlements` を生成する
（生成ファイルは gitignore 済み）。内容は公式
`meta/meta-wearables-dat-ios` の getting-started（CameraAccess サンプル準拠）に合わせた。

- `CFBundleURLTypes`: スキーム `wearablelifelog`（Meta AI からのコールバック用）
- `MWDAT` ディクショナリ:
  - `AppLinkURLScheme`: `wearablelifelog://`
    （公式ガイドではカスタムスキーム形式で `CFBundleURLTypes` と一致させる。
    Developer Center に登録した Universal link は下記の Associated Domains 側で受ける）
  - `MetaAppID`: `$(META_APP_ID)` / `ClientToken`: `$(CLIENT_TOKEN)`
  - `TeamID`: `$(DEVELOPMENT_TEAM)`
  - `Analytics > OptOut`: `true`（解析とクラッシュ報告を無効化）
- `UIBackgroundModes`: processing / bluetooth-central / bluetooth-peripheral / audio
- `BGTaskSchedulerPermittedIdentifiers`: `com.enludus.wearablelifelog.processing`
  （これで BGProcessingTask の登録が有効になる）
- `NSBluetoothAlwaysUsageDescription`（Bluetooth LE 接続に必須）
- `NSLocalNetworkUsageDescription` + `NSBonjourServices: [_bonjour._tcp]`
  （Wi-Fi カメラストリームに必須。無いと `StreamError.deviceNotConnected`）
- Entitlements:
  - `com.apple.developer.associated-domains: [applinks:enludus.com]`
  - `com.apple.developer.networking.HotspotConfiguration: true`
    （グラスがホストする Wi-Fi への参加）
  - `com.apple.developer.networking.wifi-info: true`
- `DEVELOPMENT_TEAM: X97ZJZ42VZ` / `CODE_SIGN_STYLE: Automatic`

Bluetooth Classic 用の `external-accessory` と
`UISupportedExternalAccessoryProtocols (com.meta.ar.wearable)` は入れていない。
公式ガイドが、MFi PPID を求められる App Review リスクのため
意図的に使う場合以外は外すよう案内しているため。

## MetaAppID / ClientToken の注入

既定値は `Config/Base.xcconfig`（`META_APP_ID = 0`、`CLIENT_TOKEN` 空）。
Developer Mode では MetaAppID が空・0・未展開プレースホルダのいずれでも
SDK が attestation をスキップするので、値が無くてもビルドと開発はできる
（CI もこの状態で通る）。

本番値を使うときは:

```sh
cp Config/Secrets.xcconfig.example Config/Secrets.xcconfig
# Config/Secrets.xcconfig に Developer Center の値を書く（gitignore 済み）
xcodegen generate
```

`Base.xcconfig` が `#include? "Secrets.xcconfig"` で任意読み込みし、
既定値を上書きする。リリースチャネル配布（本番 attestation）では
MetaAppID / ClientToken / TeamID の3点が揃っている必要がある。

## apple-app-site-association の配置（PR 作成済み・デプロイ待ち）

Universal link を有効化するには、enludus.com に AASA ファイルを置く。
用意済みの内容は
`docs/deploy/enludus.com/.well-known/apple-app-site-association`
（appID `X97ZJZ42VZ.com.enludus.wearablelifelog`、パス `/wearablelifelog/*`）。

配置手順:

1. 上記ファイルを `https://enludus.com/.well-known/apple-app-site-association`
   で配信する（拡張子なし、`Content-Type: application/json`、リダイレクトなし）。
2. `curl -i https://enludus.com/.well-known/apple-app-site-association` で
   200 と JSON 本文を確認する。
3. 実機にアプリを入れ直し、Universal link がアプリで開くか確認する
   （iOS はインストール時に AASA を取得する）。

配置は company-web（enludus.com、Vercel 配信）の `public/.well-known/apple-app-site-association` + `vercel.json` の Content-Type ヘッダとして PR #53 を作成済み（2027-01-02）。マージ後にデプロイされ、上記手順2で確認する。

## 残作業

- [ ] enludus.com への AASA 配置（company-web PR #53 のマージとデプロイ確認）
- [ ] `Config/Secrets.xcconfig` への値注入（本番 attestation を試すとき）
- [ ] Meta AI アプリの Developer Mode 有効化と実機検証（PR 09、
      `docs/hardware-validation.md`）
- [x] コールバック URL の受け取り配線（App の `onOpenURL` /
      `onContinueUserActivity` → `MetaDATCallbackHandler` → SDK の
      `handleUrl`。実機での登録完了は未検証）
