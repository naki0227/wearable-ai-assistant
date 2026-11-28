# 実機検証マトリクス — Ray-Ban Meta Wayfarer (Gen 2)

状態: **全項目 未検証**（実機は購入済み・到着待ち。注文 1115743366、入荷次第出荷）
計画書 第13節に基づく。到着後に実測で埋める。公称仕様や推測で合格扱いしない。

記録ルール: 各試験に開始時刻（JST）、OS / SDK / firmware、モード、開始・終了電池、実測時間、
結果、ログ（機密除去）を残す。初期基準は「15 分の合成セッションで欠落が検出できること、
重複なし、未承認送信なし」。

| 試験 | 確認すること | 結果 | 備考 |
|---|---|---|---|
| Pair / SDK registration | 日本のアカウント、firmware、iOS/SDK 版、Developer Mode・必要な権限 | 未検証 | |
| Camera | 1/5/15/30 分のストリーム、画質/FPS、電池低下、切断、発熱、フレーム欠落 | 未検証 | |
| Interval | 30/60/120 秒間隔、ストリーム停止/再開遅延、通常時との差 | 未検証 | |
| Audio | iPhone 内蔵、HFP、SDK 音声フレーム（対応時）の比較。聞き取り品質、ノイズ、ルート | 未検証 | |
| Inputs | 撮影ボタン短長押し・タッチ入力・システム競合、画面ロック時・セッション外の挙動 | 未検証 | |
| Lifecycle | 画面ロック、通話、音楽、Meta AI、Bluetooth/Wi-Fi 切断、OS 中断、アプリ終了、電池/容量不足 | 未検証 | |
| A/V Sync | 分割前後の欠落・音声/映像ずれを合図付きテスト素材で測定 | 未検証 | |
| TTS | グラス出力、音声ルート変更、録音への混入防止 | 未検証 | |
| Offline / Drive | 機内モード、再開、再認証、Wi-Fi 制約、ファイル破損・重複の有無 | 未検証 | |
| Background processing | 後回しにした処理ジョブ（retryScheduled）が、起動時・前面復帰時・BGProcessingTask で再開されるか。BGProcessingTask の実行時間内に 300 秒区間の文字起こしが終わるか | 未検証 | アプリ側の配線は実装済み（起動時・前面復帰時・BG 登録コード）。ただし BGProcessingTask の実行には Info.plist の BGTaskSchedulerPermittedIdentifiers と UIBackgroundModes(processing) の登録が必要で、署名設定時に有効化する |
| Drive background upload | background URLSession で区間ファイルを送れるか。チャンクごとに送るか残りを 1 回で送るか、Google の 308（Resume Incomplete）を URLSession がリダイレクトとして扱わないか、アプリ停止・再起動後にオフセット照会で再開できるか、実機のメモリ使用量 | 未検証 | 実 Google アカウント（OAuth）が必要。中身はファイルから範囲読み（`FileUploadSource`）済み |
| AI | 日本語/英語、無音、環境音、誤認識、根拠の欠落、長文、処理時間、熱/電池 | 未検証 | |

## 到着後、最初に行うテスト

1. Pair / SDK registration（Developer Mode 有効化、Meta AI アプリ登録、権限付与）
2. Camera 15 分ストリーム + Audio（iPhone 内蔵マイク）の合成セッション
3. Lifecycle のうち画面ロック・Bluetooth 切断・アプリ終了
