import MetaDATAdapter
import SwiftUI
import os

@main
struct WearableLifeLogApp: App {
  private static let logger = Logger(
    subsystem: "com.enludus.wearablelifelog", category: "MetaDATCallback")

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
      // Meta AI アプリからの登録・権限コールバック（カスタムスキーム）。
      .onOpenURL { url in
        handleMetaDATCallback(url)
      }
      // Universal link（https://enludus.com/wearablelifelog/callback）経由。
      .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
        guard let url = activity.webpageURL else { return }
        handleMetaDATCallback(url)
      }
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

  private func handleMetaDATCallback(_ url: URL) {
    Task {
      do {
        let handled = try await MetaDATCallbackHandler.handle(url)
        if handled {
          Self.logger.info("Meta DAT callback handled")
        }
      } catch {
        // 登録・権限フローの失敗は実機検証で拾う。URL の中身はログに残さない。
        Self.logger.error("Meta DAT callback failed: \(error.localizedDescription)")
      }
    }
  }
}
