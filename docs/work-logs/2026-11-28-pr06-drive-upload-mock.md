# 作業報告 — PR 06 先行分: Drive resumable upload（Mock HTTP）

- 日時: 2026年11月28日 18時台（JST）
- 目的: 計画書 第11節 PR 06 のうち、認証なしで検証できるアップロード手順と異常系を
  Mock HTTP で先に固める。OAuth・実フォルダ同期・同期 UI は未実装（アカウント設定待ち）。

## 変更内容

- `HTTPTransport` プロトコルと最小の `HTTPRequest` / `HTTPResponse` を定義（URLSession 実装は後続）。
- `DriveUploadClient`:
  - appProperties の一意キー（lifelog_artifact_id）で既存ファイルを照合し、重複作成を防ぐ。
  - resumable upload の開始（session URI 取得）→ チャンク PUT（Content-Range）。
  - 308 + Range ヘッダでサーバ提示オフセットから再開する。
  - 429 / 5xx は RetryPolicy のバックオフで再試行（sleep は注入可能、テストでは実 sleep なし）。
  - 401 は unauthorized、403 は forbidden として再試行しない。
- Tests（ScriptedTransport）: 単一チャンク成功、重複検出でアップロード省略、
  308 再開のオフセット、429 後の再試行と遅延値、401 / 403 の非再試行。

## 検証

- 実行検証は CI で行う（ローカルに Swift ツールチェーンなし）。
- 実 Drive・実アカウントでの同期は未検証。テストフォルダでの実同期は PR 06 本体で行う。

## 次回

- Google Cloud OAuth クライアント作成（本人の作業）後に認証と実同期を接続する。
