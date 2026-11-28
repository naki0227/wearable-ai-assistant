# 作業報告 — PR 04 先行分: DAT SDK 調査と CaptureAdapter 境界

- 日時: 2026年11月28日 18時台（JST）
- 目的: 計画書 第11節 PR 04 のうち、実機・Xcode なしで可能な範囲を進める。

## 調査（一次情報）

- `meta/meta-wearables-dat-ios`（旧 facebook 配下から移転）の README / CHANGELOG /
  getting-started ルール / CameraAccess サンプルを実読した。詳細は `docs/research/meta-dat-sdk.md`。
- 採用候補は 1.1.0（2026-11-20）。前提は Xcode 26.4+ / Swift 6.3+ / iOS 17.2+、
  Meta AI アプリと Developer Mode。
- 登録 → セッション（createSession + AutoDeviceSelector）→ 権限（checkPermissionStatus /
  requestPermission）→ addCamera + StreamConfiguration → stream.start / capturePhoto の流れと、
  Info.plist の MWDAT 設定、Mock Device Kit の存在を確認した。

## 変更内容

- `CaptureAdapter` プロトコルと `CaptureEvent` / `CaptureError` / `CapturePermission` を
  Infrastructure に定義。SDK 固有の型を境界の外へ漏らさない形にした。
- `FakeCaptureAdapter` を実装し、接続・二重接続の拒否・権限拒否・ストリーム失敗理由
  （thermalHot の模擬）・途中切断・フレーム列・写真のテストを CI で回せるようにした。
- 実アダプタの雛形を `App/Adapters/MetaDATCaptureAdapter.swift` に参照実装として配置。
  コンパイル対象外であり未検証であることをファイル冒頭に明記した。

## 未実施（理由）

- 公式 Mock Device Kit の実接続と実アダプタのコンパイル確認は、Xcode プロジェクトと
  SDK の実物が必要（ADR-006 の環境待ち）。Fake の成功を公式 Mock の成功として扱わない。
- 入力イベント（MWDATInputs、実験的モジュール）の対応範囲確認は実アダプタ側で行う。

## 次回

- Xcode プロジェクト作成時に、本 PR の境界へ実アダプタを接続し、Mock Device Kit で
  接続・権限拒否・切断・フレーム受信を検証する（計画書 PR 04 の完了条件）。
