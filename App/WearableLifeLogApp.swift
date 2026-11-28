// アプリのエントリ。ホームは記録画面（PR 03）。
// 履歴・設定などの画面は後続 PR で追加する。

import SwiftUI

@main
struct WearableLifeLogApp: App {
  var body: some Scene {
    WindowGroup {
      NavigationStack {
        RecordingView()
      }
    }
  }
}
