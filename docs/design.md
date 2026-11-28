# 設計概要 — Wearable LifeLog

計画書 `docs/development-plan.md` 第5節・第7節の実装向け要約。判断の正本は計画書と ADR。

## レイヤ構成

```text
App / Features (SwiftUI)   状態表示とユーザー操作のみ。SDK・Drive を直接呼ばない
UseCases                   開始・停止・分割・復旧・処理・同期・読み上げ。副作用は protocol 境界へ
Domain                     セッション、区間、記録モード、処理・同期状態、権限ポリシー。SDK・DB 非依存
Infrastructure             Meta DAT、iPhone 入力、ファイル、DB、AI、OAuth、Drive。Mock/Fake は分離
```

- 記録状態とキューは actor 等で直列化し、UI 更新は MainActor。
- 映像キューは有界にし、処理が遅い場合は欠落を manifest に記録する。
- 終了時はタスク、SDK listener、audio session、ファイルを解放する。

## データ契約（Domain 実装済み）

- `RecordingSession(id, startedAtUTC, endedAtUTC, mode, captureSource, state, policyVersion)`
- `Segment(id, sessionID, sequence, startOffsetMs, durationMs, status, gapReason)` — 一意性は sessionID + sequence
- `Artifact(id, segmentID, kind, relativePath, sha256, sizeBytes, mimeType)`
- `ProcessingJob(id, segmentID, stage, status, attempts, nextRetryAt, errorCode)`
- `UploadJob(id, artifactID, remoteID, status, attempts, nextRetryAt)`
- 状態: 記録は `idle -> starting -> recording -> stopping -> finalized`、中断/失敗は `interrupted` / `failed`。
  処理・同期は `pending / running / succeeded / failed / retryScheduled / blocked` を別管理する。

## manifest

`SessionManifest`（schemaVersion、sessionID、captureSource、mode、開始終了 UTC、timeZoneIdentifier、
区間ごとの時刻・成果物ハッシュ・欠落理由、sharingApproved）を `manifest.json` として保存する。
UTC と JST 日付は分けて扱い、ファイル名に人物名や会話内容を含めない。

## Drive レイアウト

```text
LifeLog/<JST日付>/session-<UUID>/
  manifest.json
  segments/000001/ (video.mp4 / audio.m4a / frames/ / transcript.json / observations.json / summary.md)
  review/daily-input.md   # 外部送信を承認した情報だけ
```

- フォルダはアプリが作成する非公開の通常フォルダ（appDataFolder は日次整理に使わない）。
- Resumable upload（session URI、PUT、Content-Range、308、オフセット照会）を実装し、
  重複作成は appProperties の一意キーとサーバ照合で防ぐ。リモート確認までローカルは削除しない。
- エラー方針: 429/5xx/通信断は指数バックオフ + jitter、401 は認証更新、403 は権限再確認、容量超過は利用者通知。

## 記録仕様の要点

- 区間は 300 秒ごとに確定。単調時計とメディア PTS を基準にし、壁時計変更で区間時間を壊さない。
- 音声の既定は iPhone 内蔵マイク。実際の `currentRoute` を確認し、意図しない入力変化は警告・中断する。
- 自動停止・中断時は区間を可能な限り確定し、失われた時間を manifest に記録する。勝手に再開しない。
