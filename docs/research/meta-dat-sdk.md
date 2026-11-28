# 調査レポート — Meta Wearables Device Access Toolkit (iOS)

- 調査日: 2026-11-28（JST）
- 対象: `meta/meta-wearables-dat-ios`（旧 `facebook/meta-wearables-dat-ios` から移転）
- 採用候補バージョン: **1.1.0**（2026-11-20 リリース、タグで固定する）
- 一次情報: 同リポジトリの README / CHANGELOG / `.cursor/rules/getting-started.mdc` /
  `samples/CameraAccess`（WearablesViewModel / CameraViewModel / Info.plist）を実読した。
  推測で補った箇所は「未確認」と明示する。

## 前提・要件（公式 getting-started）

- Xcode 26.4+、Swift 6.3+、iOS 17.2+ デプロイメントターゲット
- テスト端末に Meta AI アプリがインストールされていること
- Meta AI アプリで Developer Mode を有効化（Settings > Your glasses > Developer Mode）
- SDK は開発者プレビューの位置づけ。一般公開は選定パートナーのみ、リリースチャネル経由のテスター配布は可

## 導入（SPM）

- URL: `https://github.com/meta/meta-wearables-dat-ios`、バージョンはタグ（1.1.0）で固定し Package.resolved を残す
- 主要モジュール: `MWDATCore`（接続・登録・権限）、`MWDATCamera`（ストリーム・写真）、
  Mock 用の MockDeviceKit 系モジュール、実験的モジュール `MWDATInputs` / `MWDATMotion` / `MWDATSpeech`

## Info.plist / プロジェクト設定（CameraAccess サンプル準拠）

- URL スキーム: Meta AI からのコールバック用に自アプリのスキームを `CFBundleURLTypes` に登録
- `MWDAT` ディクショナリ: `AppLinkURLScheme`（必須）、`MetaAppID` / `ClientToken`（Wearables Developer Center で
  登録したアプリの値。Developer Mode では不要とサンプルコメントにある）、`TeamID`（Apple Developer Team ID）
- `UIBackgroundModes`: processing / bluetooth-central / audio / bluetooth-peripheral
- Bluetooth の用途説明（NSBluetoothAlwaysUsageDescription 等）
- プライバシー配慮として `MWDAT > Analytics > OptOut = YES` を推奨（解析とクラッシュ報告の両方が無効になる。
  本プロジェクトの「外部送信は最小限」方針に合う）

## API の流れ（CameraAccess サンプルで確認した実在の呼び出し）

1. `Wearables.shared`（`WearablesInterface`）を使う。
   `registrationStateStream()` / `devicesStream()` で登録状態とデバイスを購読する。
2. 登録: `Wearables.shared.startRegistration()`（Meta AI を開く。1.1.0 で未認可時は
   `RegistrationError.unauthorized`）。コールバックは URL スキーム経由で `Wearables.handleUrl(_:onRegistrationRequest:)`。
3. セッション: `try wearables.createSession(deviceSelector: AutoDeviceSelector(wearables:))`
   → `session.start()` / `session.stop()`。状態は observer で追う。
   未登録で作ると 1.1.0 から `DeviceSessionError.notRegistered` が投げられる。
   1.1.0 で `DeviceSession.pause()` / `resume()` が追加された。
4. 権限: `try await wearables.checkPermissionStatus(.camera)` が `.granted` でなければ
   `try await wearables.requestPermission(.camera)`（Meta AI への遷移を伴う場合があるため、
   サンプルは確認ダイアログを挟んでいる）。
5. ストリーム: `session.addCamera(config:)` に
   `StreamConfiguration(videoCodec: .hvc1, resolution: .low, frameRate: 24)` を渡し、
   `camera.stream.start()`。停止は `camera.stop()`（セッションは維持され、再開始は新しい addCamera）。
6. 写真: `stream.capturePhoto(format: .jpeg) -> Bool`。10 秒で来なければ `StreamError.photoCaptureFailed`（1.1.0 で 30 秒から短縮）。
7. 音声: ストリームへの音声同梱は実験的機能（`StreamConfiguration.audioCodec` + `Stream.audioFramePublisher`）。
   サンプルはグラスのマイク音声を Bluetooth HFP でアプリ側に捕捉する方式を採用している。
   本プロジェクトの「音声の既定は iPhone 内蔵マイク」方針とは競合しない。
8. デバイス状態: `Device.batteryLevel` / `chargingState` / `donState` / `hingeState` / `thermalLevel`、
   `addDeviceStateListener` が使える（ホーム画面の電池表示に使える）。
9. ストリーム開始失敗の理由が型で返る: `StreamError.thermalHot` / `batteryLow` / `peakPowerLimit`（1.1.0）。
   記録の中断理由として manifest の gapReason に写像できる。

## Mock Device Kit

- 実機なしで模擬グラスを動かす公式の仕組み。`MockDeviceKit.shared.startTestServer` でアプリ内に
  テストサーバを立て、UI テスト側は `MockDeviceTestClient.kit`（`pairGlasses(model:)` → `powerOn()` / `don()`）で操作する。
- 権限の付け替え、ファームウェア更新要求の模擬なども可能（1.1.0 の MockGlassesServices）。
- AI 向けの MockDevice MCP も同梱される（ローカル完結、Python 3.8+ 標準ライブラリのみ）。

## 制約・未確認事項

- 撮影ボタン等の入力は実験的モジュール `MWDATInputs` の範囲。標準撮影との競合報告
  （計画書が参照する issue #312）は公式保証ではないため、計画どおり必須条件にしない。
- フレーム受け取りの正確な Publisher 名・型は、Xcode 上で SDK 1.1.0 の実物と CameraAccess の
  `VideoCaptureHandler` を突き合わせて確定する（本レポートでは断定しない）。
- 長時間ストリームの電池・発熱・画質は実機マトリクス（`docs/hardware-validation.md`）で実測する。
- 配布はプレビューの条件に従う。一般公開が前提の設計にしない。

## 本プロジェクトへの反映

- 接続部は `CaptureAdapter` プロトコル境界の後ろに置き、実アダプタは Xcode プロジェクト作成後に
  `App/Adapters/` の参照実装を実体化する（PR 04）。
- SDK の失敗理由（thermalHot 等）は Domain の中断理由へ写像する。
- バージョンは 1.1.0 に固定し、更新時は CHANGELOG を確認してから上げる。

## 追記（2026-11-28）: 1.1.0 の実物インターフェースで確定した API

SDK はソースではなく xcframework（バイナリ）配布で、`.swiftinterface` を実読して確定した。

- フレーム受け取り: `Stream.videoFramePublisher: any Announcer<VideoFrame>`。
  `Announcer.listen(@Sendable (T) -> Void) -> any AnyListenerToken`（cancel は async）。
  `VideoFrame.sampleBuffer: CMSampleBuffer` と `makeUIImage() -> UIImage?`。
- 写真: `Stream.capturePhoto(format: .jpeg) -> Bool` は要求の受理のみで、
  実バイトは `Stream.photoDataPublisher: Announcer<PhotoData>`（`PhotoData.data`）で届く。
- `DeviceSession.addCamera(config:) throws -> Camera?`、`Camera.stream` / `Camera.photo` /
  `Camera.stop()`、`Stream.start()` / `stop()` はいずれも同期 API。
- 権限: `checkPermissionStatus(.camera)` / `requestPermission(.camera)` は async。
- `Wearables.configure() throws` が初期化に必要。`AutoDeviceSelector(wearables:filter:)`。
- セッション状態は `DeviceSession.stateStream()`（AsyncStream）でも追える。
- 実アダプタは `Adapters/MetaDAT/` の独立パッケージに実装した（PR 04 本体）。
  ルートパッケージとは分離し、macos-26 の CI ジョブ dat-build でビルド検証する。
