# テスト方針 — Wearable LifeLog

計画書 第12節の要約。CI で自動化できるものを先に固め、実機項目は `hardware-validation.md` で別管理する。

## CI（GitHub Actions, macos-15）

- `swift build` / `swift test`（SwiftPM パッケージ）
- swift-format lint: PR 01 では情報表示。整形ベースライン確定後に必須化する
- Xcode プロジェクト作成後は `xcodebuild analyze` / build / test を追加する

## Unit（実装済み・予定）

- 実装済み（PR 01）: manifest の JSON ラウンドトリップ、不正 JSON の拒否、
  PermissionPolicy 既定値（外部送信は無効）、モード別の許可判定、RecordingMode が 5 ケースであること
- PR 02 以降: 二重開始/停止、権限拒否、300 秒境界、空データ、時刻変更、フレーム欠落、キャンセル、
  DB 状態、再試行上限・バックオフ・重複、AI unavailable / context 超過 / 不正構造、共有未承認の送信拒否

## Integration（予定）

- メディア writer と再生、永続化の復旧・移行、公式 DAT Mock、
  HTTP mock（401/403/429/5xx/308、アップロード途中切断・応答消失）、テストフォルダでの OAuth / 同期
- 成功条件に出力ファイル・ハッシュ・状態を含める

## E2E（予定）

- iPhone または fixture / Mock で 記録 → 区間分割 → 文字起こし / OCR → 要約 → レビュー → Drive 同期 → 日報入力
- 合成データからの日次整理は別途試す

## 到着前完了の定義

自動化可能な機能・テストが成功し、未検証のハードウェア項目と必要なアカウント設定が明示されている状態。
実機機能全体の完了ではない。
