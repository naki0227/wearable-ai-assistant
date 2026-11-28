# 作業報告 — Drive アップロードの中身をファイルから範囲読みする（Issue #9 指摘 7）

- 日時: 2026年11月29日 03時03分04秒（JST、実測）
- 目的: アップロードの中身を `Data` で丸ごと受け取る形をやめ、ファイルの必要な範囲だけを読む形にする。
  300 秒の映像区間をメモリに載せないため、また background URLSession（ファイルからのアップロードしか受け付けない）へ移れるようにするため。

## 変更内容

- `Sources/LifeLogInfrastructure/UploadSource.swift`（新規）
  - `UploadSource`: 総バイト数と「offset から length バイト読む」だけの境界。
  - `FileUploadSource`: サイズを作成時に固定し、読むたびに `FileHandle` で必要な範囲だけ読む。読めた量が足りなければ `DriveUploadError.sourceChanged`。
  - `DataUploadSource`: manifest のような小さな中身とテスト用。
- `DriveUploadClient.uploadFile(source:)` を本体にし、`uploadFile(data:)` は `DataUploadSource` で包むだけの入口として残した（既存の呼び出しとテストはそのまま）。
- `DriveSyncCoordinator.ArtifactPayload` は `source` を持つ形にし、`init(data:)` に加えて `init(fileURL:)` を足した。
- `DriveUploadError.sourceChanged` を追加。
- `docs/hardware-validation.md` に「Drive background upload」の検証項目を追加。

## 判断

- resumable の手順（セッション URI、Content-Range、308、オフセット照会）は変えていない。変えたのは中身の読み方だけ。
- background URLSession への接続（チャンクごとか、残りを 1 回で送るか）は、実アカウントで 308 の扱いを確かめるまで決めない。
- アップロード中のファイルの変化は、黙って送らず失敗にする。Drive へ申告した総バイト数と中身が食い違うため。

## 検証

- Domain / UseCases と Drive 関連のソース・テストだけを取り出した一時パッケージで `swift test`（Swift 6.0.3、Linux）→ 32 件成功（DriveUpload 19、DriveSync 8、UploadSource 5）。
- `FileUploadSource` の seek を外す・読めた量の確認を外す、の 2 通りで実装を壊し、追加したテストが失敗することを確かめた（確かめた後は戻した）。
- `swift format lint --strict`（変更したファイル）→ 指摘 0 件。
- パッケージ全体とアプリのビルドは PR の CI（macos-15）で確認する。実 Drive・実機では未検証。
