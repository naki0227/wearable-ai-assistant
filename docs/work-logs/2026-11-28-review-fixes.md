# 作業報告 — コードレビュー指摘（main）の修正

- 日時: 2026年11月28日 18時台（JST）
- 目的: 独立レビュー（PR #1〜#7 相当の main コード）の指摘11件のうち、
  実害のあるものを修正する。指摘の全文は PR 本文とレビュー報告に残す。

## 修正内容

- Drive 308: サーバ提示オフセットが前進しない場合はオフセット照会を行い、
  それでも進まなければ DriveUploadError.noProgress で終了する（無限ループと欠落の防止）。
- Drive: 既定 sleep を実スリープにした。検索・開始リクエストにも再試行を適用し、
  403 のレート制限（rateLimitExceeded 等）は再試行対象に振り分けた。
- Drive: 照合クエリに trashed = false を追加し、複数件は duplicateEntries エラーにした。
- Drive: uploadFile に ShareGate を組み込んだ（ポリシー許可 AND 共有承認が必須。
  未承認時はリクエスト自体を送らない）。
- RecoveryPlanner: now を受け取り、可能な遷移は状態機械を通し、終了時刻を埋める。
  再試行ジョブには nextRetryAt を設定する。
- SessionStateMachine: .starting / .recording への遷移で endedAtUTC をクリアする
  （中断→再開で終了時刻が残る問題）。
- RetryPolicy: jitter を 0〜1.5 に丸め、適用後も cap でクランプする。
- 並行性: InMemory / File の各ストアと FakeCaptureAdapter にロックを入れ、
  プロトコルにスレッド安全性の要求を明記した。
- テスト: 上記の回帰ケースを追加（308 停滞・照会フォールバック、503 再試行、
  レート制限 403、重複検出、ゲート未承認、jitter cap、再開時の endedAtUTC、
  復旧時の nextRetryAt / endedAtUTC）。

## 対象外

- CI lint の必須化と checkout の SHA ピンは TODO に切り出した（指摘 #11）。
