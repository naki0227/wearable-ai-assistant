# 作業報告 — PR 02 Domain / UseCase・永続化・復旧

- 日時: 2026年11月28日 18時台（JST）
- 目的: 計画書 第11節 PR 02。状態遷移・分割・失敗・復旧をテスト可能な形で実装する。

## 変更内容

- Domain: `LifeLogError`（型付きエラー）、`SessionRecord`（永続化単位）を追加。
- UseCases:
  - `SessionStateMachine` — 許可遷移の定義、二重開始/停止の拒否、開始前の権限検証、
    終了遷移での endedAtUTC 設定。中断からの再開は利用者操作としてのみ許可。
  - `SegmentPlanner` — 300 秒区間の純粋関数。0 秒は空、境界ちょうどでは空区間を作らない。
  - `RetryPolicy` — 指数バックオフ（2 秒起点・300 秒 cap・jitter 注入可能）、
    再試行可否（429 / 5xx のみ。401 / 403 は分岐用に false）。
  - `ShareGate` — 外部送信許可と共有承認の両方が必要（未承認送信を型付きエラーで拒否）。
  - `RecoveryPlanner` — 起動時復旧。記録中セッション/区間を interrupted に確定し、
    実行中ジョブを再試行予定または上限到達で failed にする。変更内容は actions に残す。
- Infrastructure: `SessionStoring` プロトコル、Fake 用 `InMemorySessionStore`、
  atomic 書き込みの `FileSessionStore`（壊れたファイルは読み飛ばす）。
  本番の SwiftData 化は後続 PR で差し替える前提の境界だけ先に固定した。
- Tests: 状態遷移（正常系・二重開始・権限拒否）、区間境界（0 / 299999 / 300000 / 300001 / 900000）、
  バックオフと cap、再試行対象ステータス、共有ゲート行列、復旧（中断確定・上限到達）、
  ストアの往復・順序・破損ファイル耐性。

## 検証

- ローカルに Swift ツールチェーンが無いため、実行検証は CI（PR の GitHub Actions）で行う。
- PR 01 の push が gh の workflow スコープ不足で保留中のため、本 PR はローカルコミットまで。
  スコープ承認後に PR 01 → PR 02 の順で push し、CI 結果を確認する。

## 次回

- 次に読むファイル: 本書、TODO.md、docs/test-plan.md。
- 次コマンド: `gh run list`（push 後）。
