# AGENTS.md — このリポジトリで作業する AI 向け

- 作業前に `CLAUDE.md`（Vault bootstrap）と `docs/development-plan.md`（初期仕様の正本）を読む。
- 共通知識基盤は Private リポジトリ `naki0227/personal-knowledge`（隣接 clone は `../personal-knowledge`）。
  開始時・終了時の Vault 手順は `CLAUDE.md` に従う。
- 秘密情報・トークン・個人データ・実記録メディアをこのリポジトリに置かない。テスト素材は合成データのみ。
- 未確認の API は推測で実装しない。公式 SDK の固定バージョンとサンプルを調査してから接続部を書く。
- Mock / Fake の成功を実機の成功として報告しない。実機未検証の機能は `docs/hardware-validation.md` に残す。
- 機能と対応するテストは同じコミット単位にする。CI 整備と機能実装はコミットを分ける。
- 外部送信（Drive・Vault）は本人の承認範囲だけ。自動で main へマージしない。
- 変更後は `TODO.md` と `docs/work-logs/` の作業報告を更新する。
