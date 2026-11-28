# 2026-11-28 レビュー・フォローアップ（Issue #9 残件 / PR #13 追記）

Claude Code の Issue #9 と PR #13 追記レビューの残件への対応。

- サンプルレート整合: iPhone 音声アダプタの出力を 16 kHz / mono / Int16 に
  統一し、文字起こし側の想定（16 kHz）と一致させた（PR #13 追記の最重要指摘）。
- 再試行不可エラー: NonRetryableError を導入。認識器が使えない等の失敗は
  パイプラインが即座に失敗にする。音声認識アダプタは専用エラー型を使う。
- キャンセル扱い: キャンセルされたジョブは failed でなく retryScheduled に
  戻し、試行回数も増やさない（PR #13 追記）。
- errorCode: CaptureError.streamFailed は理由まで含む安定コードにした。
- 通信エラーの再試行（Issue #9 指摘3の残り）: sendWithRetry とチャンク送信で
  transport が投げるエラーも再試行対象にした。チャンク送信時は状態照会で
  サーバ位置に合わせてから再開する。jitter 係数を注入可能にした。
- chunkSize 検証（Issue #9 軽微）: 256 KiB 以上の指定は倍数へ切り上げる。
- FileSessionStore.loadAllWithReport（Issue #9 軽微）: 読み飛ばした
  ファイル名を返す版を追加した。
- CaptureAdapter の契約に「突然の切断では streamingStopped が先行するとは
  限らない」を明記した（Issue #9 軽微）。

残す判断:
- 指摘7（ファイルベースのアップロード API）は、実 Drive 接続と background
  URLSession の検証に合わせて PR 06 本体で扱う。
- PermissionPolicy の quickCapture 判定（モード単位か成果物単位か）は
  設計判断として TODO に残す。
- 処理中の待機（最大300秒）は、onJobUpdate による途中状態の永続化と
  RecoveryPlanner の再スケジュールで受ける設計とし、パイプライン内に
  留める（PR #13 追記への回答）。
- Data Protection の適用可否は実機段階（PR 09）で確認する。
