// Meta AI アプリからの登録・権限コールバック URL の受け取り配線。
//
// 公式サンプル CameraAccess の RegistrationView と同じ形で、
// DAT に関係する URL だけを SDK の handleUrl へ渡す。
// 受け口は2つある:
// - カスタムスキーム wearablelifelog://（Info.plist の CFBundleURLTypes /
//   MWDAT > AppLinkURLScheme）
// - Universal link https://enludus.com/wearablelifelog/callback
//   （Associated Domains + enludus.com の AASA。docs/meta-developer-setup.md）
// 実機での登録完了は未検証（docs/hardware-validation.md）。

import Foundation
import MWDATCore

public enum MetaDATCallbackHandler {
  /// DAT SDK のコールバックとして扱う URL かどうか。
  /// 公式サンプルは metaWearablesAction クエリの有無で判定している。
  /// スキーム / Universal link のパスでも受けられるよう併用する。
  public static func isCallbackURL(_ url: URL) -> Bool {
    if url.scheme == "wearablelifelog" {
      return true
    }
    if url.host == "enludus.com", url.path.hasPrefix("/wearablelifelog/") {
      return true
    }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    return components?.queryItems?.contains { $0.name == "metaWearablesAction" } == true
  }

  /// コールバック URL を SDK へ渡す。DAT に関係ない URL は false を返して何もしない。
  @discardableResult
  public static func handle(_ url: URL) async throws -> Bool {
    guard isCallbackURL(url) else { return false }
    return try await Wearables.shared.handleUrl(url)
  }
}
