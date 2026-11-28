// 参照ソース: Xcode プロジェクト作成後（ADR-006）にアプリターゲットへ取り込む。
// SwiftPM パッケージのビルド対象には含まれない。
// 最小の SwiftUI エントリとホーム画面のプレースホルダ。

import SwiftUI

@main
struct WearableLifeLogApp: App {
  var body: some Scene {
    WindowGroup {
      HomeView()
    }
  }
}

struct HomeView: View {
  var body: some View {
    NavigationStack {
      List {
        Section("接続") {
          Text("Ray-Ban Meta: 未接続（実機到着待ち）")
        }
        Section("記録") {
          Text("記録モードを選んで開始します")
          Text("外部送信: 無効（初期値）")
        }
      }
      .navigationTitle("Wearable LifeLog")
    }
  }
}
