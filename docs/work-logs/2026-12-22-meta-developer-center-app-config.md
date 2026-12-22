# 2026-12-22 Meta Developer Center 登録を受けたアプリ側設定

## やったこと
- Meta Wearables Developer Center 登録完了（2026-12-22、組織 Enludus、
  プロジェクト wearable_ai_assistant、MetaAppID/ClientToken 発行、
  Camera stream 有効化、Universal link
  https://enludus.com/wearablelifelog/callback 登録）を受けて、
  アプリ側設定を project.yml（XcodeGen 正本）に実装した。
- Info.plist を GENERATE_INFOPLIST_FILE + INFOPLIST_KEY 方式から
  XcodeGen `info.properties` 方式へ移し、MWDAT ディクショナリ
  （AppLinkURLScheme / MetaAppID / ClientToken / TeamID /
  Analytics OptOut）、CFBundleURLTypes、UIBackgroundModes、
  BGTaskSchedulerPermittedIdentifiers、Bluetooth / Local Network の
  用途説明、NSBonjourServices を追加した。
- Entitlements を `entitlements.properties` で生成し、Associated Domains
  （applinks:enludus.com）、Hotspot Configuration、Access Wi-Fi
  Information を有効化した。DEVELOPMENT_TEAM を設定した。
- MetaAppID / ClientToken は Config/Base.xcconfig の既定値
  （0 / 空）+ gitignore 済み Config/Secrets.xcconfig の任意読み込みで
  注入する形にし、サンプルと手順を docs/meta-developer-setup.md に書いた。
- enludus.com 用 apple-app-site-association の内容を docs/deploy/ に
  用意し、配置手順を書いた（デプロイは未実施）。

## 判断
- AppLinkURLScheme は Developer Center の案内（Universal link を設定）と
  公式 SDK ガイド（カスタムスキーム形式で CFBundleURLTypes と一致）が
  食い違う。SDK が実際に使うのは後者のため `wearablelifelog://` とし、
  Universal link は Associated Domains + AASA で受ける両立形にした。
- Bluetooth Classic 用の external-accessory /
  UISupportedExternalAccessoryProtocols は公式ガイドの App Review
  リスク指摘に従い入れていない。
- BGTaskSchedulerPermittedIdentifiers を入れたことで、保留だった
  BGProcessingTask 登録が有効になる（実機での実行は未検証）。

## 検証
- project.yml の YAML 妥当性と AASA の JSON 妥当性をローカルで確認。
- この環境には Xcode / XcodeGen / Swift が無いため、生成とビルドは
  CI（app-build）で確認する。実機・AASA 配置・値注入は未検証。
