import SwiftUI

@main
struct WearableLifeLogApp: App {
  var body: some Scene {
    WindowGroup {
      TabView {
        NavigationStack {
          RecordingView()
        }
        .tabItem {
          Label("記録", systemImage: "record.circle")
        }
        NavigationStack {
          HistoryView()
        }
        .tabItem {
          Label("履歴", systemImage: "clock")
        }
      }
    }
  }
}
