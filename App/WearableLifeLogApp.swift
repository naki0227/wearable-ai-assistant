import SwiftUI

@main
struct WearableLifeLogApp: App {
  @StateObject private var processing = AppProcessingService()
  @Environment(\.scenePhase) private var scenePhase

  init() {
    AppProcessingService.registerBackgroundTask()
  }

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
      .environmentObject(processing)
      .task {
        // 起動時に期限が来たジョブを拾う。
        await processing.runDueJobs()
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active {
          Task { await processing.runDueJobs() }
        } else if phase == .background {
          AppProcessingService.scheduleBackgroundTask()
        }
      }
    }
  }
}
