# 作業報告 — 処理の中での長い待ちをやめ、期限が来たジョブを再開する

- 日時: 2026年11月29日 03時07分04秒（JST、実測）
- 目的: `ProcessingPipeline` が最大 300 秒のバックオフを処理の中で待っていた。iOS はバックグラウンドのアプリを止めるため、
  待っている間に止められると、その試行が「中断」として数えられ、無駄に再試行の上限を使う。長い待ちは保存して一度抜ける形にする。

## 変更内容

- `ProcessingPipeline`
  - 処理の中で待つのは合計 `maxInlineWaitSeconds`（既定 10 秒）まで。超える再試行は retryScheduled と nextRetryAt を
    `onJobUpdate` で通知して抜ける。
  - `resume(job:input:)` を追加。同じジョブ ID と試行回数を引き継いで再開する。文字起こしが成功すれば要約も続けて実行する。
    入力が無ければ `inputMissing` で終端失敗。
  - 文字起こしを後回しにしたときは、要約ジョブを blocked で作らない（終端失敗のときだけ blocked）。
- `DueJobPlanner`（UseCases、新規）: retryScheduled で期限が来たジョブを選ぶ純粋関数。nextRetryAt が無いもの（キャンセル）はすぐ対象。
  同じ時刻なら 文字起こし → 要約 → 画像観測 の順。
- `DueJobRunner`（Infrastructure、新規）: 期限が来たジョブを、`loadInput` で読み直した区間入力で再開する。
  読み込みの一時失敗は今回見送り、入力が無ければ終端失敗。キャンセルされたら残りは次の機会に回す。
- `ProcessingBoundaries.swift`（新規）: `ProcessingPipeline.swift` が 400 行を超えるため、境界のプロトコルと Fake を
  そのまま移した（中身は変えていない）。
- `docs/hardware-validation.md` に「Background processing」を追加。`TODO.md` に完了と、アプリ側の配線（未着手）を追加。

## 判断

- 処理の中で待つ上限は 10 秒にした。短い一時失敗（2 秒・4 秒）はその場で直ることが多く、毎回保存して抜けるより速い。
  10 秒なら、バックグラウンドの短い実行時間の中でも収まる。
- アプリ側の配線（いつ `DueJobRunner` を呼ぶか、区間入力をどこから読むか）は、この PR では入れない。
  BGProcessingTask の登録と実行時間は実機で確かめる必要があるため。

## 検証

- Domain / UseCases と処理関連のソース・テストだけを取り出した一時パッケージで `swift test`（Swift 6.0.3、Linux）→ 51 件成功
  （既存の ProcessingPipelineTests を含む）。
- 上限での打ち切り・試行回数の引き継ぎ・要約の blocked 条件の 3 通りに実装を壊し、追加したテストが失敗することを確かめた（確かめた後は戻した）。
- `swift format lint --strict`（変更したファイル）→ 指摘 0 件。
- パッケージ全体とアプリのビルドは PR の CI（macos-15）で確認する。実機では未検証。
